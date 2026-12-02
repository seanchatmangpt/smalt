defmodule Smalt.Raid.SovereignRaid do
  @moduledoc """
  4-Cloud Sovereign RAID (AWS + Azure + GCP + OCI) erasure-coded stripe
  encoder/decoder (k=3 data shards, m=1 XOR parity shard).

  Any single cloud outage (AWS, Azure, GCP, or OCI) reconstructs 100% of
  the original payload losslessly, verified against the SHA-256 checksum.

  Also provides a GenServer store (`start_link/1`, `put/3`, `get/2`, `get/3`,
  `repair_key/2`, `delete/2`, `list/1`, `set_offline_clouds/2`) for local
  RAID-backed operations such as `Smalt.FFB.Shim`.

  The "cloud" slots are shard labels. Storage is pluggable via the
  `Smalt.Raid.L14StripeBackend` behaviour: `start_link(backend: mod,
  backend_opts: kw)` or ergonomically via `start_link(root: dir)` (or the
  `:smalt, :raid_root` application env). When neither `:root`, `:raid_root`, nor
  `:backend` is configured, the default `Smalt.Raid.L14MemoryBackend` keeps
  stripes in process memory (lost on crash). `Smalt.Raid.L14FileBackend` writes
  each shard atomically to local disk and reads the index from disk, so a
  restarted store loses nothing. It is a single-filesystem backend, NOT
  placement across independent cloud providers.
  """

  use GenServer

  @clouds [:aws, :azure, :gcp, :oci]
  @data_clouds [:aws, :azure, :gcp]
  @parity_cloud :oci

  @type cloud :: :aws | :azure | :gcp | :oci
  @type stripe :: %{
          k: 3,
          m: 1,
          original_size: non_neg_integer(),
          shard_size: non_neg_integer(),
          checksum: binary(),
          shards: %{optional(cloud()) => binary()}
        }

  @doc "Returns the ordered list of the 4 sovereign cloud shard targets."
  @spec clouds() :: [cloud()]
  def clouds, do: @clouds

  @doc """
  Encodes a binary payload into a 4-cloud (k=3, m=1) XOR erasure-coded stripe.
  """
  @spec encode(binary()) :: {:ok, stripe()} | {:error, :invalid_payload}
  def encode(payload) when is_binary(payload) do
    orig_len = byte_size(payload)
    shard_size = if orig_len == 0, do: 0, else: div(orig_len + 2, 3)
    padded_len = shard_size * 3
    pad_len = padded_len - orig_len
    padded = payload <> :binary.copy(<<0>>, pad_len)

    <<d0::binary-size(^shard_size), d1::binary-size(^shard_size), d2::binary-size(^shard_size)>> =
      padded

    parity = xor3(d0, d1, d2)

    {:ok,
     %{
       k: 3,
       m: 1,
       original_size: orig_len,
       shard_size: shard_size,
       checksum: :crypto.hash(:sha256, payload),
       shards: %{
         aws: d0,
         azure: d1,
         gcp: d2,
         oci: parity
       }
     }}
  end

  def encode(_), do: {:error, :invalid_payload}

  @doc """
  Decodes a stripe back into the exact original binary payload.

  Tolerates any 1 missing cloud shard (AWS, Azure, GCP, or OCI).
  Returns `{:error, :insufficient_shards}` if 2 or more clouds are unavailable,
  or `{:error, :checksum_mismatch}` if a shard is corrupted.
  """
  @spec decode(stripe()) ::
          {:ok, binary()} | {:error, :insufficient_shards | :checksum_mismatch | :invalid_stripe}
  def decode(%{
        original_size: orig_len,
        shard_size: shard_size,
        checksum: checksum,
        shards: shards
      })
      when is_integer(orig_len) and orig_len >= 0 and is_integer(shard_size) and shard_size >= 0 and
             is_binary(checksum) and is_map(shards) do
    valid =
      for cloud <- @clouds,
          shard = Map.get(shards, cloud),
          is_binary(shard) and byte_size(shard) == shard_size,
          into: %{} do
        {cloud, shard}
      end

    case map_size(valid) do
      n when n < 3 ->
        {:error, :insufficient_shards}

      _ ->
        case decode_subset(valid, orig_len, checksum) do
          {:error, :checksum_mismatch} when map_size(valid) == 4 ->
            # One corrupt-but-correctly-sized shard: retry over every 3-shard subset.
            Enum.find_value(
              @clouds,
              {:error, :checksum_mismatch},
              fn drop ->
                case decode_subset(Map.delete(valid, drop), orig_len, checksum) do
                  {:ok, _} = ok -> ok
                  _ -> nil
                end
              end
            )

          other ->
            other
        end
    end
  end

  def decode(_), do: {:error, :invalid_stripe}

  defp decode_subset(valid, orig_len, checksum) do
    with {:ok, d0, d1, d2} <- reconstruct_data_shards(valid) do
      raw = d0 <> d1 <> d2

      if byte_size(raw) < orig_len do
        {:error, :invalid_stripe}
      else
        payload = binary_part(raw, 0, orig_len)
        digest = :crypto.hash(:sha256, payload)

        if byte_size(digest) == byte_size(checksum) and :crypto.hash_equals(digest, checksum) do
          {:ok, payload}
        else
          {:error, :checksum_mismatch}
        end
      end
    end
  end

  @doc """
  Simulates an outage of one or more clouds by dropping their shards from the stripe.
  """
  @spec simulate_outage(stripe(), cloud() | [cloud()]) :: stripe()
  def simulate_outage(%{shards: shards} = stripe, cloud) when is_atom(cloud) do
    %{stripe | shards: Map.delete(shards, cloud)}
  end

  def simulate_outage(%{shards: shards} = stripe, clouds) when is_list(clouds) do
    %{stripe | shards: Map.drop(shards, clouds)}
  end

  @doc """
  Verifies checksum/parity and repairs a degraded or single-shard-corrupt stripe
  by reconstructing the missing/corrupt shard via XOR parity.
  Fails closed with `{:error, :checksum_mismatch}` if 2+ shards are corrupt.
  """
  @spec repair(stripe()) ::
          {:ok, stripe()}
          | {:error, :insufficient_shards | :checksum_mismatch | :invalid_stripe}
  def repair(stripe) do
    case repair_verified(stripe) do
      {:ok, _status, repaired} -> {:ok, repaired}
      {:error, _} = err -> err
    end
  end

  defp reconstruct_missing_shard(%{shard_size: shard_size, shards: shards} = stripe)
       when is_integer(shard_size) and is_map(shards) do
    valid =
      for cloud <- @clouds,
          shard = Map.get(shards, cloud),
          is_binary(shard) and byte_size(shard) == shard_size,
          into: %{} do
        {cloud, shard}
      end

    case map_size(valid) do
      4 ->
        {:ok, stripe}

      3 ->
        [missing] = @clouds -- Map.keys(valid)
        [s1, s2, s3] = Map.values(valid)
        rebuilt = xor3(s1, s2, s3)
        {:ok, %{stripe | shards: Map.put(valid, missing, rebuilt)}}

      _ ->
        {:error, :insufficient_shards}
    end
  end

  defp reconstruct_missing_shard(_), do: {:error, :invalid_stripe}

  # --- Local GenServer Store ---

  @doc """
  Returns a supervision child specification keyed by `:name`, `{__MODULE__, expanded_root}`, or `__MODULE__`.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) when is_list(opts) do
    id =
      case {Keyword.get(opts, :name), Keyword.get(opts, :root)} do
        {name, _} when not is_nil(name) -> name
        {nil, root} when is_binary(root) -> {__MODULE__, Path.expand(root)}
        _ -> __MODULE__
      end

    %{
      id: id,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      shutdown: 5_000,
      type: :worker
    }
  end

  @doc "Starts a local Sovereign RAID store process."
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  @doc "Encodes and stores a binary payload under `key` across all 4 cloud shards."
  @spec put(GenServer.server(), String.t(), binary()) :: {:ok, stripe()} | {:error, term()}
  def put(server, key, payload) when is_binary(key) and is_binary(payload) do
    GenServer.call(server, {:put, key, payload})
  end

  @doc "Retrieves and decodes the payload for `key`, respecting any simulated offline clouds."
  @spec get(GenServer.server(), String.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  def get(server, key, opts \\ []) when is_binary(key) do
    GenServer.call(server, {:get, key, opts})
  end

  @doc """
  Verifies and repairs a degraded or single-shard-corrupt stripe for `key`,
  persisting the repaired 4-shard stripe atomically to the backend.
  """
  @spec repair_key(GenServer.server(), String.t()) ::
          {:ok, stripe()}
          | {:error,
             :not_found | :insufficient_shards | :checksum_mismatch | :invalid_stripe | term()}
  def repair_key(server, key) when is_binary(key) do
    GenServer.call(server, {:repair_key, key})
  end

  @doc "Deletes the stripe for `key`."
  @spec delete(GenServer.server(), String.t()) ::
          :ok | {:error, :not_found | {:partial_delete, [cloud()]} | term()}
  def delete(server, key) when is_binary(key) do
    GenServer.call(server, {:delete, key})
  end

  @doc "Lists keys currently stored in the RAID store, optionally filtered by prefix."
  @spec list(GenServer.server(), String.t()) :: [String.t()]
  def list(server, prefix \\ "") when is_binary(prefix) do
    GenServer.call(server, {:list, prefix})
  end

  @doc "Sets the list of simulated offline clouds on the store."
  @spec set_offline_clouds(GenServer.server(), [cloud()]) :: :ok
  def set_offline_clouds(server, clouds) when is_list(clouds) do
    GenServer.call(server, {:set_offline_clouds, clouds})
  end

  @doc "Atomically encodes and stores multiple `{key, payload}` entries in a single GenServer transaction."
  @spec put_many(GenServer.server(), [{String.t(), binary()}]) ::
          {:ok, [stripe()]} | {:error, term()}
  def put_many(server, entries) when is_list(entries) do
    GenServer.call(server, {:put_many, entries})
  end

  @doc """
Deletes multiple keys in a single GenServer call. NOT atomic across clouds: every key is
attempted (best-effort); missing keys are ignored (`:ok`); failures are reported as
`{:error, {:partial_delete, clouds}}`, another backend error, or
`{:error, {:delete_failed_mixed, %{partial_delete: clouds, errors: errors}}}`. State changes from
the successful deletions are retained, so a retry after recovery completes the delete.
"""
  @spec delete_many(GenServer.server(), [String.t()]) :: :ok | {:error, term()}
  def delete_many(server, keys) when is_list(keys) do
    GenServer.call(server, {:delete_many, keys})
  end

  @doc """
  Atomically evaluates `predicate_fn` against the current decoded value of `key`
  (`:not_found | {:ok, binary()}`) inside the `SovereignRaid` mailbox and, on `:ok`
  (or `{:ok, extra_puts, extra_deletes}`), writes `key` (and extras) atomically.
  """
  @spec put_if(
          GenServer.server(),
          String.t(),
          binary(),
          (:not_found | {:ok, binary()} ->
             :ok
             | {:ok, [{String.t(), binary()}], [String.t()]}
             | {:error, term()})
        ) :: {:ok, stripe()} | {:error, term()}
  def put_if(server, key, payload, predicate_fn)
      when is_binary(key) and is_binary(payload) and is_function(predicate_fn, 1) do
    GenServer.call(server, {:put_if, key, payload, predicate_fn})
  end

  @doc """
  Atomically evaluates `predicate_fn` against the current decoded value of `key`
  (`:not_found | {:ok, binary()}`) inside the `SovereignRaid` mailbox and, on `:ok`
  (or `{:ok, extra_puts, extra_deletes}`), applies `extra_puts` first, then deletes `key` and
  `extra_deletes` (best-effort across clouds, like `delete_many/2`). An absent key returns
  `{:error, :not_found}` without applying any extras. A failed extra put aborts before any
  delete; a partial delete returns a typed error and a retry completes it.
  """
  @spec delete_if(
          GenServer.server(),
          String.t(),
          (:not_found | {:ok, binary()} ->
             :ok
             | {:ok, [{String.t(), binary()}], [String.t()]}
             | {:error, term()})
        ) :: :ok | {:error, term()}
  def delete_if(server, key, predicate_fn)
      when is_binary(key) and is_function(predicate_fn, 1) do
    GenServer.call(server, {:delete_if, key, predicate_fn})
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    offline = Keyword.get(opts, :offline_clouds, [])

    with {:ok, {backend, backend_opts}} <- resolve_backend(opts),
         {:ok, bstate} <- backend.init(backend_opts) do
      {:ok, %{backend: backend, bstate: bstate, offline_clouds: offline}}
    else
      {:error, reason} ->
        {:stop, {:backend_init_failed, reason}}
    end
  end

  @impl true
  def handle_call({:put, key, payload}, _from, %{backend: be} = state) do
    with {:ok, stripe} <- encode(payload),
         {:ok, bstate} <- store_stripe(be, state.bstate, key, stripe) do
      {:reply, {:ok, stripe}, %{state | bstate: bstate}}
    else
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:get, key, opts}, _from, %{backend: be} = state) do
    case load_stripe(be, state.bstate, key) do
      :error ->
        {:reply, {:error, :not_found}, state}

      {:ok, stripe} ->
        offline = Keyword.get(opts, :offline_clouds, state.offline_clouds)
        degraded = simulate_outage(stripe, offline)
        {:reply, decode(degraded), state}
    end
  end

  def handle_call({:repair_key, key}, _from, %{backend: be} = state) do
    case load_stripe(be, state.bstate, key) do
      :error ->
        {:reply, {:error, :not_found}, state}

      {:ok, stripe} ->
        case repair_verified(stripe) do
          {:ok, :healthy, healthy_stripe} ->
            {:reply, {:ok, healthy_stripe}, state}

          {:ok, :repaired, repaired} ->
            case store_stripe(be, state.bstate, key, repaired) do
              {:ok, bstate} -> {:reply, {:ok, repaired}, %{state | bstate: bstate}}
              {:error, _} = err -> {:reply, err, state}
            end

          {:error, _} = err ->
            {:reply, err, state}
        end
    end
  end

  def handle_call({:delete, key}, _from, %{backend: be} = state) do
    # delete_key always runs so a meta-less leftover (failed first put) is cleaned too.
    found? = match?({:ok, _}, be.get_meta(state.bstate, key))

    case be.delete_key(state.bstate, key) do
      {:ok, bstate} when found? -> {:reply, :ok, %{state | bstate: bstate}}
      {:ok, bstate} -> {:reply, {:error, :not_found}, %{state | bstate: bstate}}
      # Typed partial failure: some clouds still hold shards; never :not_found, never :ok.
      {:error, {:partial_delete, failed}} -> {:reply, {:error, {:partial_delete, failed}}, state}
      {:error, _} = err -> {:reply, err, state}
      other -> {:reply, {:error, {:delete_failed, other}}, state}
    end
  end

  def handle_call({:list, prefix}, _from, %{backend: be} = state) do
    keys =
      be.list_keys(state.bstate)
      |> Enum.filter(&String.starts_with?(&1, prefix))
      |> Enum.sort()

    {:reply, keys, state}
  end

  def handle_call({:set_offline_clouds, clouds}, _from, state) do
    {:reply, :ok, %{state | offline_clouds: clouds}}
  end

  def handle_call({:put_many, entries}, _from, %{backend: be} = state) do
    with {:ok, encoded} <- encode_many(entries, []),
         {:ok, bstate} <- apply_puts(be, state.bstate, encoded) do
      {:reply, {:ok, Enum.map(encoded, &elem(&1, 1))}, %{state | bstate: bstate}}
    else
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:delete_many, keys}, _from, %{backend: be} = state) do
    case apply_deletes(be, state.bstate, keys) do
      {:ok, bstate} -> {:reply, :ok, %{state | bstate: bstate}}
      {:error, bstate, err} -> {:reply, {:error, err}, %{state | bstate: bstate}}
    end
  end

  def handle_call({:put_if, key, payload, predicate_fn}, _from, %{backend: be} = state) do
    with {:ok, existing} <- load_decoded(be, state, key),
         {:ok, extra_puts, extra_deletes} <- run_predicate(predicate_fn, existing),
         {:ok, main_stripe} <- encode(payload),
         {:ok, extra_encoded} <- encode_many(extra_puts, []),
         {:ok, bstate} <- apply_puts(be, state.bstate, [{key, main_stripe} | extra_encoded]) do
      case apply_deletes(be, bstate, extra_deletes) do
        {:ok, bstate} -> {:reply, {:ok, main_stripe}, %{state | bstate: bstate}}
        {:error, bstate, err} -> {:reply, {:error, err}, %{state | bstate: bstate}}
      end
    else
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:delete_if, key, predicate_fn}, _from, %{backend: be} = state) do
    with {:ok, existing} <- load_decoded(be, state, key),
         {:ok, extra_puts, extra_deletes} <- run_predicate(predicate_fn, existing),
         :ok <- require_existing(existing),
         {:ok, extra_encoded} <- encode_many(extra_puts, []),
         # Puts first (as put_if): an encode/put failure aborts before any delete.
         {:ok, bstate} <- apply_puts(be, state.bstate, extra_encoded) do
      case apply_deletes(be, bstate, [key | extra_deletes]) do
        {:ok, bstate} -> {:reply, :ok, %{state | bstate: bstate}}
        {:error, bstate, err} -> {:reply, {:error, err}, %{state | bstate: bstate}}
      end
    else
      {:error, _} = err -> {:reply, err, state}
    end
  end

  @impl true
  def terminate(_reason, %{backend: be, bstate: bstate}) do
    if function_exported?(be, :terminate, 1) do
      be.terminate(bstate)
    end

    :ok
  end

  # --- Helpers ---

  # Backend selection precedence (see Smalt.Raid.WireHttpBackend moduledoc):
  #   SMALT_RAID_BACKEND=wire_http_4cloud outranks :root and the :raid_root app env, and
  #   REFUSES (0xE501) any :root opt or non-wire :backend (the in-memory L14 map included).
  #   Unset/empty env: legacy rules (:backend, :root, app env). Any other value: refused.
  defp resolve_backend(opts) do
    case System.get_env("SMALT_RAID_BACKEND") do
      v when v in [nil, ""] ->
        resolve_backend_local(opts)

      "wire_http_4cloud" ->
        cond do
          Keyword.get(opts, :backend, Smalt.Raid.WireHttpBackend) != Smalt.Raid.WireHttpBackend ->
            {:error,
             {:refused, 0xE501, {:backend_conflicts_with_env, Keyword.fetch!(opts, :backend)}}}

          Keyword.has_key?(opts, :root) ->
            {:error, {:refused, 0xE501, :root_conflicts_with_env}}

          true ->
            {:ok, {Smalt.Raid.WireHttpBackend, Keyword.get(opts, :backend_opts, [])}}
        end

      other ->
        {:error, {:refused, 0xE501, {:unknown_backend_selector, other}}}
    end
  end

  @doc """
  MDS scrub/rebuild of a `Smalt.Raid.MdsCodec` stripe: detects silently corrupted
  shards (SHA-256 per shard, typed `0xE503` via `Smalt.Raid.MdsCodec.verify/1`) and
  rebuilds missing/corrupt shards from any `k` clean ones.
  """
  @spec scrub(Smalt.Raid.MdsCodec.stripe()) ::
          {:ok, Smalt.Raid.MdsCodec.stripe(), [0..3]} | {:error, term()}
  defdelegate scrub(stripe), to: Smalt.Raid.MdsCodec

  defp resolve_backend_local(opts) do
    cond do
      Keyword.has_key?(opts, :backend) ->
        backend = Keyword.fetch!(opts, :backend)

        backend_opts =
          case Keyword.fetch(opts, :backend_opts) do
            {:ok, bo} ->
              bo

            :error when backend == Smalt.Raid.L14FileBackend ->
              case Keyword.get(opts, :root) do
                root when is_binary(root) -> [root: root]
                _ -> []
              end

            :error ->
              []
          end

        {:ok, {backend, backend_opts}}

      Keyword.has_key?(opts, :root) ->
        case Keyword.fetch!(opts, :root) do
          nil ->
            {:ok, {Smalt.Raid.L14MemoryBackend, Keyword.get(opts, :backend_opts, [])}}

          :ephemeral ->
            {:ok,
             {Smalt.Raid.L14FileBackend,
              Keyword.merge(
                [root: ephemeral_raid_dir(), ephemeral?: true],
                Keyword.get(opts, :backend_opts, [])
              )}}

          root when is_binary(root) and root != "" ->
            {:ok,
             {Smalt.Raid.L14FileBackend,
              Keyword.merge([root: root], Keyword.get(opts, :backend_opts, []))}}

          other ->
            {:error, {:invalid_root, other}}
        end

      true ->
        case Application.get_env(:smalt, :raid_root, :unconfigured) do
          nil ->
            {:ok, {Smalt.Raid.L14MemoryBackend, Keyword.get(opts, :backend_opts, [])}}

          :ephemeral ->
            {:ok,
             {Smalt.Raid.L14FileBackend,
              Keyword.merge(
                [root: ephemeral_raid_dir(), ephemeral?: true],
                Keyword.get(opts, :backend_opts, [])
              )}}

          root when is_binary(root) and root != "" ->
            {:ok,
             {Smalt.Raid.L14FileBackend,
              Keyword.merge([root: root], Keyword.get(opts, :backend_opts, []))}}

          :unconfigured ->
            default_root = Path.expand("var/raid", File.cwd!())

            {:ok,
             {Smalt.Raid.L14FileBackend,
              Keyword.merge([root: default_root], Keyword.get(opts, :backend_opts, []))}}

          other ->
            {:error, {:invalid_root, other}}
        end
    end
  end

  defp ephemeral_raid_dir do
    Path.join(
      System.tmp_dir!(),
      "smalt_raid_ephemeral_#{System.pid()}_#{System.unique_integer([:positive, :monotonic])}"
    )
  end

  defp repair_verified(
         %{
           original_size: orig_len,
           shard_size: shard_size,
           checksum: checksum,
           shards: shards
         } = stripe
       )
       when is_integer(orig_len) and orig_len >= 0 and is_integer(shard_size) and shard_size >= 0 and
              is_binary(checksum) and is_map(shards) do
    valid =
      for cloud <- @clouds,
          shard = Map.get(shards, cloud),
          is_binary(shard) and byte_size(shard) == shard_size,
          into: %{} do
        {cloud, shard}
      end

    case map_size(valid) do
      n when n < 3 ->
        {:error, :insufficient_shards}

      4 ->
        case decode_subset(valid, orig_len, checksum) do
          {:ok, _payload} ->
            expected_parity = xor3(valid.aws, valid.azure, valid.gcp)

            if byte_size(valid.oci) == byte_size(expected_parity) and
                 :crypto.hash_equals(valid.oci, expected_parity) do
              {:ok, :healthy, %{stripe | shards: valid}}
            else
              with {:ok, repaired} <-
                     reconstruct_missing_shard(%{stripe | shards: Map.delete(valid, :oci)}) do
                {:ok, :repaired, repaired}
              end
            end

          {:error, :checksum_mismatch} ->
            with {:ok, healthy_three} <- find_healthy_subset(valid, orig_len, checksum),
                 {:ok, repaired} <- reconstruct_missing_shard(%{stripe | shards: healthy_three}) do
              {:ok, :repaired, repaired}
            end

          {:error, _} = err ->
            err
        end

      3 ->
        with {:ok, _payload} <- decode_subset(valid, orig_len, checksum),
             {:ok, repaired} <- reconstruct_missing_shard(%{stripe | shards: valid}) do
          {:ok, :repaired, repaired}
        end
    end
  end

  defp repair_verified(_), do: {:error, :invalid_stripe}

  defp load_decoded(be, state, key) do
    case load_stripe(be, state.bstate, key) do
      :error ->
        {:ok, :not_found}

      {:ok, stripe} ->
        degraded = simulate_outage(stripe, state.offline_clouds)

        case decode(degraded) do
          {:ok, payload} -> {:ok, {:ok, payload}}
          {:error, _} = err -> err
        end
    end
  end

  defp run_predicate(predicate_fn, existing) do
    try do
      case predicate_fn.(existing) do
        :ok ->
          {:ok, [], []}

        {:ok, extra_puts, extra_deletes} when is_list(extra_puts) and is_list(extra_deletes) ->
          {:ok, extra_puts, extra_deletes}

        {:error, _} = err ->
          err

        other ->
          {:error, {:invalid_predicate_return, other}}
      end
    rescue
      e -> {:error, {:predicate_failed, Exception.message(e)}}
    catch
      kind, val -> {:error, {:predicate_failed, {kind, val}}}
    end
  end

  defp encode_many([], acc), do: {:ok, Enum.reverse(acc)}

  defp encode_many([{key, payload} | rest], acc) when is_binary(key) and is_binary(payload) do
    with {:ok, stripe} <- encode(payload) do
      encode_many(rest, [{key, stripe} | acc])
    end
  end

  defp encode_many(_, _), do: {:error, :invalid_payload}

  defp apply_puts(_be, bstate, []), do: {:ok, bstate}

  defp apply_puts(be, bstate, entries) do
    Enum.reduce_while(entries, {:ok, bstate}, fn {key, stripe}, {:ok, bs} ->
      case store_stripe(be, bs, key, stripe) do
        {:ok, bs2} -> {:cont, {:ok, bs2}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp apply_deletes(_be, bstate, []), do: {:ok, bstate}

  # Best-effort: every key is attempted. Returns `{:ok, bstate}` or
  # `{:error, bstate, err}` where `err` is `{:partial_delete, sorted_failed_clouds}`
  # (union over all keys) or, absent any partial failure, the first other backend error.
  defp apply_deletes(be, bstate, keys) do
    {bs, clouds, others} =
      Enum.reduce(keys, {bstate, [], []}, fn key, {bs, clouds, others} ->
        case be.delete_key(bs, key) do
          {:ok, bs2} -> {bs2, clouds, others}
          {:error, {:partial_delete, failed}} when is_list(failed) -> {bs, failed ++ clouds, others}
          {:error, reason} -> {bs, clouds, [reason | others]}
          other -> {bs, clouds, [{:delete_failed, other} | others]}
        end
      end)

    cond do
      clouds != [] and others != [] ->
        {:error, bs,
         {:delete_failed_mixed,
          %{partial_delete: clouds |> Enum.uniq() |> Enum.sort(), errors: Enum.reverse(others)}}}

      clouds != [] -> {:error, bs, {:partial_delete, clouds |> Enum.uniq() |> Enum.sort()}}
      others != [] -> {:error, bs, List.last(others)}
      true -> {:ok, bs}
    end
  end

  # delete_if on an absent key is `{:error, :not_found}` with NO mutation
  # (extra_puts/extra_deletes from the predicate are discarded).
  defp require_existing(:not_found), do: {:error, :not_found}
  defp require_existing({:ok, _}), do: :ok

  defp find_healthy_subset(valid, orig_len, checksum) do
    Enum.find_value(
      @clouds,
      {:error, :checksum_mismatch},
      fn drop ->
        subset = Map.delete(valid, drop)

        case decode_subset(subset, orig_len, checksum) do
          {:ok, _payload} -> {:ok, subset}
          _ -> nil
        end
      end
    )
  end

  defp store_stripe(be, bstate, key, stripe) do
    # Attempt every cloud (no untyped halt on the first error). A single failed
    # shard is reconstructable (k=3,m=1); two or more is a typed partition refusal.
    existed? = match?({:ok, _}, be.get_meta(bstate, key))

    {bs, failed} =
      Enum.reduce(@clouds, {bstate, []}, fn cloud, {bs, failed} ->
        case be.put_shard(bs, key, cloud, Map.fetch!(stripe.shards, cloud)) do
          {:ok, bs2} -> {bs2, failed}
          {:error, reason} -> {bs, [{cloud, reason} | failed]}
          _ -> {bs, [{cloud, :put_failed} | failed]}
        end
      end)

    if length(failed) > 1 do
      # Roll back shards that did land, unless the key already had metadata.
      unless existed?, do: be.delete_key(bs, key)
      # Failed-cloud detail is intentionally not in the error shape (matches MdsStore).
      {:error, {:partition_refused, 0xE50A}}
    else
      meta =
        stripe
        |> Map.take([:original_size, :shard_size, :checksum])
        |> Map.put(:version, System.os_time(:nanosecond))

      be.put_meta(bs, key, meta)
    end
  end

  defp load_stripe(be, bstate, key) do
    with {:ok, meta} <- be.get_meta(bstate, key) do
      shards =
        for cloud <- @clouds,
            {:ok, bin} <- [be.get_shard(bstate, key, cloud)],
            into: %{},
            do: {cloud, bin}

      {:ok,
       %{
         k: 3,
         m: 1,
         original_size: meta.original_size,
         shard_size: meta.shard_size,
         checksum: meta.checksum,
         shards: shards
       }}
    end
  end

  defp reconstruct_data_shards(%{aws: d0, azure: d1, gcp: d2}), do: {:ok, d0, d1, d2}

  defp reconstruct_data_shards(%{azure: d1, gcp: d2, oci: p}) do
    {:ok, xor3(d1, d2, p), d1, d2}
  end

  defp reconstruct_data_shards(%{aws: d0, gcp: d2, oci: p}) do
    {:ok, d0, xor3(d0, d2, p), d2}
  end

  defp reconstruct_data_shards(%{aws: d0, azure: d1, oci: p}) do
    {:ok, d0, d1, xor3(d0, d1, p)}
  end

  defp reconstruct_data_shards(_), do: {:error, :insufficient_shards}

  defp xor3(<<>>, <<>>, <<>>), do: <<>>

  defp xor3(a, b, c) do
    :crypto.exor(:crypto.exor(a, b), c)
  end

  @doc false
  def data_clouds, do: @data_clouds

  @doc false
  def parity_cloud, do: @parity_cloud
end
