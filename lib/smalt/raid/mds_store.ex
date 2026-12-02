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
