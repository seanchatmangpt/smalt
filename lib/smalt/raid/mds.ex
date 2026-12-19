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

defmodule Smalt.Raid.MdsStore do
  @moduledoc """
  MDS (`Smalt.Raid.MdsCodec`) stripe storage over any `Smalt.Raid.L14StripeBackend`.

  Shard index `i` lives in cloud slot `Enum.at([:aws, :azure, :gcp, :oci], i)` under
  the stripe `key`; the metadata map (`k`, `original_size`, `shard_size`, `checksum`,
  `shard_hashes`) is written with `put_meta/3`. Backend state is threaded
  functionally.

  Typed errors: `{:partition_refused, 0xE50A}` when fewer than `:quorum` clouds
  acknowledge a write (partial shards are rolled back when the key did not exist
  before), `{:shard_corrupt, 0xE503, indices}` from `verify/3`.
  """

  require Logger

  alias Smalt.Raid.MdsCodec

  @clouds [:aws, :azure, :gcp, :oci]
  @e_partition 0xE50A

  @doc "Typed error code for a refused (sub-quorum / partitioned) write."
  @spec partition_code() :: 0xE50A
  def partition_code, do: @e_partition

  @doc """
  Stores `payload` under `key`. Options: `:k` (2 or 3, default 2), `:quorum`
  (acknowledged shard writes required, default 3), `:skip` (clouds not attempted),
  `:check_existing` (default true; controls rollback safety on refusal).
  """
  @spec put(module(), term(), String.t(), binary(), keyword()) ::
          {:ok, term(), MdsCodec.stripe()} | {:error, term()}
  def put(be, bs, key, payload, opts \\ []) do
    with {:ok, bs, stripe, _acked} <- put_acked(be, bs, key, payload, opts), do: {:ok, bs, stripe}
  end

  @doc """
  Like `put/5` but also returns the clouds that acknowledged their shard, so callers
  can detect under-replicated stripes (`length(acked) < 4`) even when no cloud was
  signalled down. Refuses `:quorum < :k` with `{:error, {:invalid_quorum, 0xE50A}}`.
  """
  @spec put_acked(module(), term(), String.t(), binary(), keyword()) ::
          {:ok, term(), MdsCodec.stripe(), [atom()]} | {:error, term()}
  def put_acked(be, bs, key, payload, opts \\ []) do
    k = Keyword.get(opts, :k, 2)
    quorum = Keyword.get(opts, :quorum, 3)

    cond do
      k not in [2, 3] -> {:error, :invalid_k}
      not is_integer(quorum) or quorum < k or quorum > length(@clouds) -> {:error, {:invalid_quorum, @e_partition}}
      true -> do_put(be, bs, key, payload, k, quorum, opts)
    end
  end

  defp do_put(be, bs, key, payload, k, quorum, opts) do
    skip = Keyword.get(opts, :skip, [])
    existed? = Keyword.get(opts, :check_existing, true) and match?({:ok, _}, be.get_meta(bs, key))

    with {:ok, stripe} <- MdsCodec.encode(payload, k) do
      {bs, acked, failed} =
        @clouds
        |> Enum.with_index()
        |> Enum.reduce({bs, [], []}, fn {cloud, i}, {bs, acked, failed} ->
          if cloud in skip do
            {bs, acked, failed}
          else
            case be.put_shard(bs, key, cloud, Map.fetch!(stripe.shards, i)) do
              {:ok, bs2} -> {bs2, [cloud | acked], failed}
              {:error, reason} -> {bs, acked, [{cloud, reason} | failed]}
            end
          end
        end)

      if failed != [] do
        Logger.warning("mds put #{inspect(key)}: shard writes failed #{inspect(Enum.reverse(failed))}")
      end

      if length(acked) < quorum do
        case rollback(be, bs, key, {existed?, acked}) do
          :ok -> {:error, {:partition_refused, @e_partition}}
          {:error, reason} -> {:error, {:partition_refused, @e_partition, {:rollback_failed, reason}}}
        end
      else
        case put_meta(be, bs, key, meta_of(stripe), opts, existed?) do
          {:ok, bs} -> {:ok, bs, stripe, Enum.reverse(acked)}
          {:error, reason} -> meta_failed(be, bs, key, existed?, acked, reason)
        end
      end
    end
  end

  # Undoes the shards this put wrote. A key that already existed is never touched
  # (the old stripe must survive); otherwise only the clouds that acked a shard are
  # deleted when the backend supports scoped deletes (`delete_key/3`), so a cloud that
  # never accepted a write cannot turn a clean refusal into a rollback failure.
  @spec rollback(module(), term(), String.t(), {boolean(), [atom()]}) :: :ok | {:error, term()}
  defp rollback(_be, _bs, _key, {true, _acked}), do: :ok

  defp rollback(be, bs, key, {false, acked}) do
    result =
      if Code.ensure_loaded?(be) and function_exported?(be, :delete_key, 3),
        do: be.delete_key(bs, key, clouds: acked),
        else: be.delete_key(bs, key)

    case result do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # Passes the already-computed `existed?` to backends whose `put_meta/4` accepts it,
  # avoiding a redundant 4-cloud metadata read on every write.
  defp put_meta(be, bs, key, meta, opts, existed?) do
    if Keyword.get(opts, :check_existing, true) and Code.ensure_loaded?(be) and
         function_exported?(be, :put_meta, 4),
       do: be.put_meta(bs, key, meta, existed?: existed?),
       else: be.put_meta(bs, key, meta)
  end

  # Quorum was met but the metadata write failed: the shards just written are orphans.
  # Roll back like the sub-quorum path (unless the key pre-existed, where the old stripe
  # must not be deleted); a failed rollback is surfaced as a typed orphan error.
  defp meta_failed(_be, _bs, _key, true, _acked, reason), do: {:error, reason}

  defp meta_failed(be, bs, key, false, acked, reason) do
    case rollback(be, bs, key, {false, acked}) do
      :ok -> {:error, reason}
      {:error, rb} -> {:error, {:orphaned_shards, reason, {:rollback_failed, rb}}}
    end
  end

  @doc "Loads the stripe (missing shards simply absent)."
  @spec load(module(), term(), String.t()) :: {:ok, MdsCodec.stripe()} | {:error, term()}
  def load(be, bs, key) do
    case be.get_meta(bs, key) do
      {:ok, %{k: k, shard_hashes: _} = meta} ->
        shards =
          for {cloud, i} <- Enum.with_index(@clouds),
              {:ok, bin} <- [be.get_shard(bs, key, cloud)],
              into: %{},
              do: {i, bin}

        {:ok, Map.merge(meta, %{k: k, m: 4 - k, n: 4, shards: shards})}

      {:ok, _} ->
        {:error, :not_mds_stripe}

      :error ->
        {:error, :not_found}
    end
  end

  @doc "Reads `key`, tolerating missing and corrupt shards (any `k` clean shards)."
  @spec get(module(), term(), String.t()) :: {:ok, binary()} | {:error, term()}
  def get(be, bs, key) do
    with {:ok, stripe} <- load(be, bs, key), do: MdsCodec.decode(stripe)
  end

  @doc "Typed integrity check; see `Smalt.Raid.MdsCodec.verify/1`."
  @spec verify(module(), term(), String.t()) :: {:ok, :healthy | {:degraded, [integer()]}} | {:error, term()}
  def verify(be, bs, key) do
    with {:ok, stripe} <- load(be, bs, key), do: MdsCodec.verify(stripe)
  end

  @doc """
  Scrubs `key`: rebuilds missing/corrupt shards from the clean ones and rewrites
  them. Returns `{:ok, bs, healed_indices}`.
  """
  @spec scrub(module(), term(), String.t()) :: {:ok, term(), [integer()]} | {:error, term()}
  def scrub(be, bs, key) do
    with {:ok, stripe} <- load(be, bs, key),
         {:ok, healed_stripe, healed} <- MdsCodec.scrub(stripe),
         {:ok, bs} <- write_healed(be, bs, key, healed_stripe, healed) do
      if healed == [], do: {:ok, bs, []}, else: refresh_meta(be, bs, key, healed_stripe, healed)
    end
  end

  @doc "Per-cloud lowercase-hex SHA-256 of the stored shard (`:missing` when absent)."
  @spec digest(module(), term(), String.t()) :: %{atom() => String.t() | :missing}
  def digest(be, bs, key) do
    Map.new(@clouds, fn cloud ->
      case be.get_shard(bs, key, cloud) do
        {:ok, bin} -> {cloud, Base.encode16(:crypto.hash(:sha256, bin), case: :lower)}
        :error -> {cloud, :missing}
      end
    end)
  end

  defp write_healed(be, bs, key, stripe, healed) do
    Enum.reduce_while(healed, {:ok, bs}, fn i, {:ok, bs} ->
      cloud = Enum.at(@clouds, i)

      case be.put_shard(bs, key, cloud, Map.fetch!(stripe.shards, i)) do
        {:ok, bs2} -> {:cont, {:ok, bs2}}
        {:error, reason} -> {:halt, {:error, {:heal_write_failed, cloud, reason}}}
      end
    end)
  end

  defp refresh_meta(be, bs, key, stripe, healed) do
    case be.put_meta(bs, key, meta_of(stripe)) do
      {:ok, bs2} -> {:ok, bs2, healed}
      {:error, reason} -> {:error, {:meta_refresh_failed, reason}}
    end
  end

  defp meta_of(stripe),
    do:
      stripe
      |> Map.take([:k, :original_size, :shard_size, :checksum, :shard_hashes])
      |> Map.put(:version, System.os_time(:nanosecond))
end

defmodule Smalt.Raid.ReedSolomon do
  @moduledoc """
  General systematic Reed-Solomon (Cauchy) erasure code over GF(2^8), primitive
  polynomial 0x11D, for `k` data shards plus `m` parity shards (`n = k + m <= 255`).

  Any `k` of the `n` shards recover the data (MDS). Shards `0..k-1` are the data
  shards verbatim; shards `k..n-1` are parity. Parity row `r`, data column `j` has
  coefficient `1 / ((k + r) XOR j)`; the two index sets are disjoint so every
  coefficient is defined and every `k x k` submatrix of the generator is invertible.

  This generalises `Smalt.Raid.MdsCodec` (fixed `n = 4`, stripe metadata, hashes);
  it reuses that module's GF(256) `gf_mul/2` and `gf_inv/1`. All functions are
  pure; bad input returns `{:error, atom}`, never raises.

  Errors: `:invalid_k`, `:invalid_parity_count`, `:too_many_shards`,
  `:invalid_shard`, `:empty_shard`, `:shard_size_mismatch`,
  `:shard_count_mismatch`, `:insufficient_shards`, `:singular_matrix`.

  ## Examples

      iex> alias Smalt.Raid.ReedSolomon, as: RS
      iex> {:ok, [d0, d1, p0, p1]} = RS.encode(["abcd", "efgh"], 2)
      iex> {:ok, data} = RS.reconstruct([nil, nil, p0, p1], 2, 2)
      iex> data
      ["abcd", "efgh"]
      iex> d0 == "abcd" and d1 == "efgh"
      true

      iex> alias Smalt.Raid.ReedSolomon, as: RS
      iex> {:ok, [d0, d1, d2, p0]} = RS.encode(["aa", "bb", "cc"], 1)
      iex> RS.reconstruct([d0, nil, d2, p0], 3, 1)
      {:ok, ["aa", "bb", "cc"]}

      iex> Smalt.Raid.ReedSolomon.encode(["ab", "c"], 2)
      {:error, :shard_size_mismatch}

      iex> Smalt.Raid.ReedSolomon.reconstruct([nil, nil, "ab", nil], 2, 2)
      {:error, :insufficient_shards}

      iex> Smalt.Raid.ReedSolomon.encode([], 2)
      {:error, :invalid_k}
  """

  import Bitwise

  alias Smalt.Raid.MdsCodec

  @max_shards 255

  @type shard :: binary()

  @doc """
  Encodes `data_shards` (equal-size, non-empty binaries; `k = length`) with
  `parity_count` parity shards. Returns all `k + parity_count` shards, data first.
  """
  @spec encode([shard()], pos_integer()) :: {:ok, [shard()]} | {:error, atom()}
  def encode(data_shards, parity_count) when is_integer(parity_count) do
    with true <- proper_list?(data_shards) or {:error, :invalid_shard},
         k = length(data_shards),
         :ok <- check_dims(k, parity_count),
         {:ok, size} <- uniform_size(data_shards) do
      zero = :binary.copy(<<0>>, size)

      parity =
        for r <- 0..(parity_count - 1) do
          data_shards
          |> Enum.with_index()
          |> Enum.reduce(zero, fn {d, j}, acc -> xor_bin(acc, mul_bin(coeff(k, r, j), d)) end)
        end

      {:ok, data_shards ++ parity}
    end
  end

  def encode(_, _), do: {:error, :invalid_shard}

  @doc """
  Recovers the `k` data shards from a list of `k + m` entries where missing shards
  are `nil`. Needs at least `k` present, equal-size shards.
  """
  @spec reconstruct([shard() | nil], pos_integer(), pos_integer()) ::
          {:ok, [shard()]} | {:error, atom()}
  def reconstruct(shards, k, m) when is_integer(k) and is_integer(m) do
    with true <- proper_list?(shards) or {:error, :invalid_shard},
         :ok <- check_dims(k, m),
         :ok <- check_count(shards, k + m),
         present = for({s, i} <- Enum.with_index(shards), s != nil, do: {i, s}),
         {:ok, size} <- uniform_size(Enum.map(present, &elem(&1, 1))),
         :ok <- check_enough(present, k) do
      chosen = Enum.take(present, k)
      idxs = Enum.map(chosen, &elem(&1, 0))

      if idxs == Enum.to_list(0..(k - 1)) do
        {:ok, Enum.map(chosen, &elem(&1, 1))}
      else
        solve(k, chosen, size)
      end
    end
  end

  def reconstruct(_, _, _), do: {:error, :invalid_shard}

  # --- validation ---

  # Non-raising proper-list check (is_list/1 accepts improper lists; length/1 raises on them).
  defp proper_list?([]), do: true
  defp proper_list?([_ | t]), do: proper_list?(t)
  defp proper_list?(_), do: false

  defp check_dims(k, _m) when k < 1, do: {:error, :invalid_k}
  defp check_dims(_k, m) when m < 1, do: {:error, :invalid_parity_count}
  defp check_dims(k, m) when k + m > @max_shards, do: {:error, :too_many_shards}
  defp check_dims(_, _), do: :ok

  defp check_count(shards, n), do: if(length(shards) == n, do: :ok, else: {:error, :shard_count_mismatch})

  defp check_enough(present, k),
    do: if(length(present) >= k, do: :ok, else: {:error, :insufficient_shards})

  defp uniform_size([]), do: {:error, :insufficient_shards}

  defp uniform_size(shards) do
    cond do
      not Enum.all?(shards, &is_binary/1) -> {:error, :invalid_shard}
      Enum.any?(shards, &(byte_size(&1) == 0)) -> {:error, :empty_shard}
      true ->
        case shards |> Enum.map(&byte_size/1) |> Enum.uniq() do
          [size] -> {:ok, size}
          _ -> {:error, :shard_size_mismatch}
        end
    end
  end

  # --- algebra ---

  defp coeff(k, r, j), do: MdsCodec.gf_inv(bxor(k + r, j))

  defp gen_row(k, s) when s < k, do: for(j <- 0..(k - 1), do: if(j == s, do: 1, else: 0))
  defp gen_row(k, s), do: for(j <- 0..(k - 1), do: coeff(k, s - k, j))

  defp solve(k, chosen, size) do
    zero = :binary.copy(<<0>>, size)

    with {:ok, inv} <- invert(for {i, _} <- chosen, do: gen_row(k, i)) do
      shards = Enum.map(chosen, &elem(&1, 1))

      {:ok,
       for row <- inv do
         row
         |> Enum.zip(shards)
         |> Enum.reduce(zero, fn {c, s}, acc -> xor_bin(acc, mul_bin(c, s)) end)
       end}
    end
  end

  defp invert(rows) do
    k = length(rows)

    aug =
      for {row, i} <- Enum.with_index(rows) do
        row ++ for(j <- 0..(k - 1), do: if(i == j, do: 1, else: 0))
      end

    gauss_jordan(aug, 0, k)
  end

  defp gauss_jordan(rows, k, k), do: {:ok, Enum.map(rows, &Enum.drop(&1, k))}

  defp gauss_jordan(rows, col, k) do
    {top, rest} = Enum.split(rows, col)

    case Enum.split_while(rest, &(Enum.at(&1, col) == 0)) do
      {_, []} ->
        {:error, :singular_matrix}

      {zeros, [pivot | others]} ->
        pinv = MdsCodec.gf_inv(Enum.at(pivot, col))
        pivot = Enum.map(pivot, &MdsCodec.gf_mul(&1, pinv))

        elim = fn r ->
          f = Enum.at(r, col)

          if f == 0,
            do: r,
            else: Enum.zip_with(r, pivot, fn a, b -> bxor(a, MdsCodec.gf_mul(f, b)) end)
        end

        gauss_jordan(Enum.map(top, elim) ++ [pivot] ++ Enum.map(zeros ++ others, elim), col + 1, k)
    end
  end

  defp mul_bin(0, bin), do: :binary.copy(<<0>>, byte_size(bin))
  defp mul_bin(1, bin), do: bin
  defp mul_bin(c, bin), do: for(<<b <- bin>>, into: <<>>, do: <<MdsCodec.gf_mul(c, b)>>)

  defp xor_bin(a, b), do: :crypto.exor(a, b)
end
