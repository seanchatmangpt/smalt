defmodule Smalt.Raid.MdsCodec do
  @moduledoc """
  Systematic Reed-Solomon (Cauchy) MDS erasure codec over GF(256), n = 4 shards.

  Supported `(k, n)`: `(2, 4)` (any 2 of 4 shards reconstruct; survives any 2 cloud
  blackouts) and `(3, 4)` (any 3 of 4; survives any 1). Shards `0..k-1` are the
  data chunks of the zero-padded payload; shards `k..3` are parity. Shard index to
  cloud mapping is `Smalt.Raid.SovereignRaid.clouds/0` order
  (`0 = :aws, 1 = :azure, 2 = :gcp, 3 = :oci`).

  This is separate from the legacy XOR 3+1 stripe in `Smalt.Raid.SovereignRaid`
  (kept for compatibility).

  Every shard carries a SHA-256 checksum in `shard_hashes`. A shard whose size or
  hash disagrees is *corrupt*: `verify/1` reports it as the typed error
  `{:error, {:shard_corrupt, 0xE503, [index]}}`, `decode/1` ignores it (using any
  `k` clean shards), and `scrub/1` rebuilds it from the remaining shards.

  Field: GF(2^8), primitive polynomial 0x11D. Parity row `r` coefficient for data
  column `j` is `1 / (r XOR (k + j))` (Cauchy matrix; every k x k submatrix of the
  generator is invertible).
  """

  import Bitwise

  @n 4
  @e_shard_corrupt 0xE503

  {exp_list, _} =
    Enum.map_reduce(0..254, 1, fn _, x ->
      nx = x <<< 1
      nx = if nx > 255, do: bxor(nx, 0x11D), else: nx
      {x, nx}
    end)

  exp_t = List.to_tuple(exp_list ++ exp_list)
  log_map = exp_list |> Enum.with_index() |> Map.new()
  log_t = List.to_tuple(for v <- 0..255, do: Map.get(log_map, v, 0))

  @exp exp_t
  @log log_t
  @mul_tables List.to_tuple(
                for c <- 0..255 do
                  List.to_tuple(
                    for x <- 0..255 do
                      if c == 0 or x == 0,
                        do: 0,
                        else: elem(exp_t, elem(log_t, c) + elem(log_t, x))
                    end
                  )
                end
              )

  @type index :: 0..3
  @type stripe :: %{
          k: 2 | 3,
          m: 1 | 2,
          n: 4,
          original_size: non_neg_integer(),
          shard_size: non_neg_integer(),
          checksum: binary(),
          shard_hashes: %{index() => binary()},
          shards: %{index() => binary()}
        }

  @doc "Typed error code for a hash-mismatching (silently corrupted) shard."
  @spec shard_corrupt_code() :: 0xE503
  def shard_corrupt_code, do: @e_shard_corrupt

  @doc "GF(256) multiply."
  @spec gf_mul(0..255, 0..255) :: 0..255
  def gf_mul(a, b), do: elem(elem(@mul_tables, a), b)

  @doc "GF(256) multiplicative inverse (`a` in 1..255)."
  @spec gf_inv(1..255) :: 1..255
  def gf_inv(a) when a in 1..255, do: elem(@exp, 255 - elem(@log, a))

  @doc """
  Encodes `payload` into 4 shards with `k` data shards (`k` in `[2, 3]`).
  """
  @spec encode(binary(), 2 | 3) :: {:ok, stripe()} | {:error, :invalid_payload | :invalid_k}
  def encode(payload, k) when is_binary(payload) and k in [2, 3] do
    len = byte_size(payload)
    shard_size = div(len + k - 1, k)
    padded = payload <> :binary.copy(<<0>>, shard_size * k - len)
    data = for j <- 0..(k - 1), do: binary_part(padded, j * shard_size, shard_size)
    zero = :binary.copy(<<0>>, shard_size)

    parity =
      for r <- 0..(@n - k - 1) do
        data
        |> Enum.with_index()
        |> Enum.reduce(zero, fn {d, j}, acc -> xor_bin(acc, mul_bin(coeff(k, r, j), d)) end)
      end

    shards = Enum.with_index(data ++ parity) |> Map.new(fn {s, i} -> {i, s} end)

    {:ok,
     %{
       k: k,
       m: @n - k,
       n: @n,
       original_size: len,
       shard_size: shard_size,
       checksum: :crypto.hash(:sha256, payload),
       shard_hashes: Map.new(shards, fn {i, s} -> {i, :crypto.hash(:sha256, s)} end),
       shards: shards
     }}
  end

  def encode(payload, k) when is_binary(payload) and is_integer(k), do: {:error, :invalid_k}
  def encode(_, _), do: {:error, :invalid_payload}

  @doc "Shards present with the right size and a matching SHA-256 (`index => shard`)."
  @spec valid_shards(stripe()) :: %{index() => binary()}
  def valid_shards(%{shards: shards, shard_size: size, shard_hashes: hashes}) do
    for {i, bin} <- shards,
        i in 0..3,
        is_binary(bin),
        byte_size(bin) == size,
        Map.get(hashes, i) == :crypto.hash(:sha256, bin),
        into: %{},
        do: {i, bin}
  end

  @doc "Indices of shards that are present but fail the size or hash check."
  @spec corrupt_indices(stripe()) :: [index()]
  def corrupt_indices(%{shards: shards} = stripe) do
    valid = valid_shards(stripe)

    shards
    |> Map.keys()
    |> Enum.filter(&(&1 in 0..3 and not Map.has_key?(valid, &1)))
    |> Enum.sort()
  end

  @doc """
  Detects silent corruption. Returns `{:ok, :healthy}` (all 4 shards clean),
  `{:ok, {:degraded, missing_indices}}` (clean but some shards absent), or
  `{:error, {:shard_corrupt, 0xE503, indices}}`.
  """
  @spec verify(stripe()) ::
          {:ok, :healthy | {:degraded, [index()]}} | {:error, {:shard_corrupt, 0xE503, [index()]}}
  def verify(stripe) do
    case corrupt_indices(stripe) do
      [] ->
        case Enum.reject(0..3, &Map.has_key?(stripe.shards, &1)) do
          [] -> {:ok, :healthy}
          missing -> {:ok, {:degraded, missing}}
        end

      bad ->
        {:error, {:shard_corrupt, @e_shard_corrupt, bad}}
    end
  end

  @doc """
  Reconstructs the payload from any `k` clean shards (corrupt or missing shards are
  ignored). Verifies the payload SHA-256.
  """
  @spec decode(stripe()) ::
          {:ok, binary()} | {:error, :insufficient_shards | :checksum_mismatch | :invalid_stripe}
  def decode(
        %{
          k: k,
          original_size: len,
          checksum: checksum,
          shards: shards,
          shard_size: size,
          shard_hashes: hashes
        } = stripe
      )
      when k in [2, 3] and is_integer(len) and is_binary(checksum) and is_map(shards) and
             is_integer(size) and size >= 0 and is_map(hashes) do
    valid = valid_shards(stripe)

    cond do
      not well_formed_hashes?(hashes) ->
        {:error, :invalid_stripe}

      map_size(valid) < k ->
        {:error, :insufficient_shards}

      true ->
        decode_valid(k, len, checksum, valid)
    end
  end

  def decode(_), do: {:error, :invalid_stripe}

  # Every hash entry must be `index => 32-byte binary` (index an integer).
  defp well_formed_hashes?(hashes),
    do: Enum.all?(hashes, fn {i, h} -> is_integer(i) and is_binary(h) and byte_size(h) == 32 end)

  defp decode_valid(k, len, checksum, valid) do
    with {:ok, data} <- recover_data(k, valid) do
      joined = IO.iodata_to_binary(data)

      if len < 0 or len > byte_size(joined) do
        {:error, :invalid_stripe}
      else
        payload = binary_part(joined, 0, len)

        if :crypto.hash(:sha256, payload) == checksum,
          do: {:ok, payload},
          else: {:error, :checksum_mismatch}
      end
    end
  end

  @doc """
  MDS scrub/rebuild: reconstructs the payload from the clean shards, re-derives all 4
  shards, and returns `{:ok, healed_stripe, healed_indices}` where `healed_indices`
  are the shards that were missing or corrupt. Fails closed with
  `{:error, :insufficient_shards}` when fewer than `k` clean shards remain.
  """
  @spec scrub(stripe()) ::
          {:ok, stripe(), [index()]}
          | {:error,
             :insufficient_shards
             | :checksum_mismatch
             | :invalid_stripe
             | :incomplete_shard_hashes}
  def scrub(%{k: k} = stripe) do
    with {:ok, payload} <- decode(stripe),
         {:ok, fresh} <- encode(payload, k) do
      valid = valid_shards(stripe)
      healed = Enum.reject(0..3, &Map.has_key?(valid, &1))

      hashes = Map.get(stripe, :shard_hashes)

      cond do
        not is_map(hashes) or not Enum.all?(0..3, &Map.has_key?(hashes, &1)) ->
          {:error, :incomplete_shard_hashes}

        fresh.shard_hashes == hashes ->
          {:ok, %{stripe | shards: fresh.shards}, healed}

        true ->
          {:error, :checksum_mismatch}
      end
    end
  end

  def scrub(_), do: {:error, :invalid_stripe}

  # --- internals ---

  defp coeff(k, r, j), do: gf_inv(bxor(r, k + j))

  defp gen_row(k, s) when s < k, do: for(j <- 0..(k - 1), do: if(j == s, do: 1, else: 0))
  defp gen_row(k, s), do: for(j <- 0..(k - 1), do: coeff(k, s - k, j))

  defp recover_data(k, valid) do
    idxs = valid |> Map.keys() |> Enum.sort() |> Enum.take(k)
    shards = for i <- idxs, do: Map.fetch!(valid, i)

    if idxs == Enum.to_list(0..(k - 1)) do
      {:ok, shards}
    else
      zero = :binary.copy(<<0>>, byte_size(hd(shards)))

      with {:ok, inv} <- invert(for i <- idxs, do: gen_row(k, i)) do
        {:ok,
         for row <- inv do
           row
           |> Enum.zip(shards)
           |> Enum.reduce(zero, fn {c, s}, acc -> xor_bin(acc, mul_bin(c, s)) end)
         end}
      end
    end
  end

  defp invert(m) do
    k = length(m)

    aug =
      for {row, i} <- Enum.with_index(m) do
        row ++ for(j <- 0..(k - 1), do: if(i == j, do: 1, else: 0))
      end

    gauss_jordan(aug, 0, k)
  end

  defp gauss_jordan(rows, col, k) when col == k do
    {:ok, Enum.map(rows, &Enum.drop(&1, k))}
  end

  defp gauss_jordan(rows, col, k) do
    {top, rest} = Enum.split(rows, col)

    case Enum.split_while(rest, fn r -> Enum.at(r, col) == 0 end) do
      {_, []} ->
        {:error, :invalid_stripe}

      {zeros, [pivot | others]} ->
        pinv = gf_inv(Enum.at(pivot, col))
        pivot = Enum.map(pivot, &gf_mul(&1, pinv))

        elim = fn r ->
          f = Enum.at(r, col)

          if f == 0,
            do: r,
            else: Enum.zip_with(r, pivot, fn a, b -> bxor(a, gf_mul(f, b)) end)
        end

        gauss_jordan(Enum.map(top, elim) ++ [pivot] ++ Enum.map(zeros ++ others, elim), col + 1, k)
    end
  end

  defp mul_bin(0, bin), do: :binary.copy(<<0>>, byte_size(bin))
  defp mul_bin(1, bin), do: bin

  defp mul_bin(c, bin) do
    t = elem(@mul_tables, c)
    for <<b <- bin>>, into: <<>>, do: <<elem(t, b)>>
  end

  defp xor_bin(<<>>, <<>>), do: <<>>
  defp xor_bin(a, b), do: :crypto.exor(a, b)
end
