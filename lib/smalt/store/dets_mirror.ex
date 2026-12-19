defmodule Smalt.Store.DetsMirror do
  @moduledoc """
  Opt-in poll-based :dets persistence mirror beside `Smalt.Store`.

  On a configurable interval the mirror reads each configured ETS table
  (read-only, `:ets.tab2list/1`) and upserts every `{key, value}` row into a
  per-table `:dets` file under `dir`. `restore/0` replays mirrored rows back
  into ETS, skipping keys already present — while the store is hot, ETS is the
  source of truth.

  **Drift window (honest limits)**: this is poll-based, not subscribe-based.
  Writes made within one sync interval before a crash are NOT mirrored and are
  lost on restore (up to `interval` of writes, plus rows deleted from ETS are
  never removed from the mirror — a restored table is a union, not a snapshot).
  Start `Smalt.Store` before the mirror: a mirror tick against a missing table
  is skipped and logged until the table appears.

  Usage:

      {:ok, pid} = Smalt.Store.DetsMirror.start_link(dir: "tmp/dets")
      Smalt.Store.DetsMirror.restore()

  Options:

    * `:dir` — directory for `.dets` files (default `"tmp/dets"`, created on start)
    * `:tables` — ETS tables to mirror (default:
      `Smalt.StoreTables.persisted_tables/0`)
    * `:interval` — sync tick in ms (default `5_000`)
    * `:repair` — open mirror files with `repair: true` (default `false`). A
      mirror rebooted after a `kill -9` (un-closed `:dets` files) must open
      with repair; a file synced by `sync_write/2` survives the repair
      byte-exact (AZB-06 durability leg).

  AZB-14 recovery vocabulary (SIGKILL storm / DETS needs_repair):

    * on boot each mirror file is probed with `repair: false` FIRST; a
      `{:error, {:needs_repair, _}}` result is the un-clean-shutdown signal.
      When `:repair` is requested the file is reopened `repair: true` and the
      repair is witnessed by telemetry `[:smalt, :store, :dets_repaired]`
      (one event per repaired table).
    * corruption that repair cannot heal (flipped header, `:not_a_dets_file`)
      is a TYPED refusal: `open_all/3` fails with
      `{:error, {:store_corrupt, table, path, reason}}` — the mirror GenServer
      stops with that reason; it is never an untyped crash loop.
    * with `repair: false` a torn file stays a typed
      `{:error, {:corrupt_mirror, table, path, reason}}` refusal (the
      anti-vacuity surface: DETS_UNREPAIRED condition).
  """

  use GenServer
  require Logger

  # W1b projection: the mirror set is the generated registry (persisted rows,
  # lib/smalt/store_tables.ex). Equivalent to the hand-written list it
  # replaced; ledger_meta stays mirrored so a restore that replays
  # transactions does not 404 on enforce-existence meta rows. DO NOT
  # re-introduce a local list — regenerate with `mix smalt.gen`.
  @default_tables Smalt.StoreTables.persisted_tables()

  @default_interval 5_000
  @default_dir "tmp/dets"

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    map = Map.new(opts)

    GenServer.start_link(__MODULE__, Map.put(map, :name, name), name: name)
  end

  @doc """
  Re-inserts mirrored rows into their ETS tables, skipping keys already
  present (idempotent; ETS wins while hot). Returns `{:ok, counts}` where
  counts maps table atom -> rows restored by this call.
  """
  @spec restore(GenServer.server()) :: {:ok, %{atom() => non_neg_integer()}}
  def restore(server \\ __MODULE__) do
    GenServer.call(server, :restore, 30_000)
  end

  @doc """
  AZB-06 write-through hook. When the `:blob_storage` profile selects
  `persistence: :dets_mirrored` with `sync_interval_ms: 0`, an acknowledged
  blob write is fsynced to the mirror BEFORE the write returns to the caller
  (durability for chaos AZB-14). Any other profile state — including the
  default (no profile, `:all` boot) and a running poll mirror — is a no-op,
  so the default boot stays byte-identical (AZB-04 falsifier).

  Called from the blob write path after the `Smalt.Store` write is committed.
  If no mirror process is running the write is simply not mirrored (the
  mirror is opt-in infrastructure).
  """
  @spec sync_write(atom(), GenServer.server()) :: :ok
  def sync_write(table, server \\ __MODULE__) do
    profile = Smalt.Config.blob_storage()

    if Keyword.get(profile, :persistence) == :dets_mirrored and
         Keyword.get(profile, :sync_interval_ms) == 0 and
         :erlang.whereis(server) != :undefined do
      GenServer.call(server, {:sync_table, table}, 30_000)
    else
      :ok
    end
  end

  @doc """
  Forces an immediate sync of all mirrored tables to disk. Returns `:ok`.
  """
  @spec sync(GenServer.server()) :: :ok
  def sync(server \\ __MODULE__) do
    # v26.10.17 contention fix (witnessed 2/2 under 16-core load,
    # receipts/i20b-contention-mechanism.md): :sync does tab2list +
    # :dets.match_object + fsync per table — quiet ~12ms but a 350x fat
    # tail under full-core saturation (measured 4008ms), inside the
    # default 5s GenServer.call cliff. Timer slack, not a lost update.
    GenServer.call(server, :sync, 30_000)
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    parent = resolve_parent(opts)
    dir = Map.get(opts, :dir, @default_dir)
    tables = Map.get(opts, :tables, @default_tables)
    interval = Map.get(opts, :interval, @default_interval)
    repair = Map.get(opts, :repair, false)
    File.mkdir_p!(dir)

    case open_all(tables, dir, repair) do
      {:ok, dets} ->
        Process.send_after(self(), :tick, interval)
        {:ok, %{dets: dets, interval: interval, parent: parent}}

      {:error, _} = err ->
        {:stop, err}
    end
  end

  defp resolve_parent(opts) do
    case Map.get(opts, :parent) do
      pid when is_pid(pid) ->
        pid

      _ ->
        case Process.get(:"$ancestors") do
          [pid | _] when is_pid(pid) -> pid
          [name | _] when is_atom(name) -> Process.whereis(name)
          _ -> nil
        end
    end
  end

  defp open_all(tables, dir, repair) do
    Enum.reduce_while(tables, {:ok, %{}}, fn table, {:ok, acc} ->
      path = Path.join(dir, "#{table}.dets")

      case open_typed(table, path, repair) do
        {:ok, dets} ->
          {:cont, {:ok, Map.put(acc, table, dets)}}

        {:error, _reason} = err ->
          Enum.each(acc, fn {_t, d} -> :dets.close(d) end)
          {:halt, err}
      end
    end)
  end

  # AZB-14 typed open: probe the file with `repair: false` first so a
  # `:needs_repair` file (un-closed after kill -9) is detected explicitly,
  # repaired when allowed (telemetry `[:smalt, :store, :dets_repaired]`
  # witnesses the repair), or refused with a typed `:store_corrupt` /
  # `:corrupt_mirror` outcome when it cannot be healed (or repair is not
  # requested). Never an untyped crash loop.
  @dets_repaired_event [:smalt, :store, :dets_repaired]
  defp open_typed(table, path, repair) do
    probe =
      case :dets.open_file(make_ref(), file: to_charlist(path), repair: false) do
        {:ok, d} ->
          :dets.close(d)
          :clean

        {:error, {:needs_repair, _} = nr} ->
          {:torn, nr}

        {:error, other} ->
          {:torn, other}
      end

    case probe do
      :clean ->
        case :dets.open_file(table, file: to_charlist(path), repair: false) do
          {:ok, dets} ->
            {:ok, dets}

          {:error, r} ->
            Logger.error(
              "DetsMirror: failed to open clean mirror file for #{inspect(table)} " <>
                "at #{path}: #{inspect(r)}"
            )

            {:error, {:store_corrupt, table, path, r}}
        end

      {:torn, torn_reason} when repair ->
        case :dets.open_file(table, file: to_charlist(path), repair: true) do
          {:ok, dets} ->
            Logger.warning(
              "DetsMirror: repaired mirror file for #{inspect(table)} at #{path} " <>
                "(reason=#{inspect(torn_reason)})"
            )

            :telemetry.execute(@dets_repaired_event, %{count: 1}, %{
              table: table,
              path: path,
              torn_reason: torn_reason
            })

            {:ok, dets}

          {:error, r} ->
            Logger.error(
              "DetsMirror: repair failed for #{inspect(table)} at #{path} " <>
                "(torn=#{inspect(torn_reason)}, error=#{inspect(r)})"
            )

            {:error, {:store_corrupt, table, path, r}}
        end

      {:torn, torn_reason} ->
        Logger.error(
          "DetsMirror: mirror file for #{inspect(table)} at #{path} requires repair " <>
            "(repair: false): #{inspect(torn_reason)}"
        )

        {:error, {:corrupt_mirror, table, path, torn_reason}}
    end
  end

  @impl true
  def handle_info(:tick, state) do
    sync_all(state.dets)
    Process.send_after(self(), :tick, state.interval)
    {:noreply, state}
  end

  # Parent supervisor exits must stop the mirror cleanly so OTP shuts down
  # and terminates (syncing/closing DETS files). Unrelated linked exits are
  # logged and ignored.
  def handle_info({:EXIT, parent, reason}, %{parent: parent} = state) when is_pid(parent) do
    Logger.warning(
      "DetsMirror: parent supervisor #{inspect(parent)} exited (reason=#{inspect(reason)}); stopping"
    )

    {:stop, reason, state}
  end

  def handle_info({:EXIT, from, reason}, state) do
    Logger.warning(
      "DetsMirror: ignoring non-parent EXIT from #{inspect(from)} (reason=#{inspect(reason)})"
    )

    {:noreply, state}
  end

  def handle_info(unexpected, state) do
    Logger.warning("DetsMirror: unexpected message #{inspect(unexpected)}")
    {:noreply, state}
  end

  @impl true
  def handle_call(:sync, _from, state) do
    sync_all(state.dets)
    {:reply, :ok, state}
  end

  @impl true
  def handle_call({:sync_table, table}, _from, state) do
    reply =
      case Map.fetch(state.dets, table) do
        {:ok, dets_file} ->
          sync_table(dets_file, table)
          :ok

        :error ->
          Logger.warning(
            "DetsMirror: table #{inspect(table)} not mirrored, sync_write skipped"
          )

          :ok
      end

    {:reply, reply, state}
  end

  @impl true
  def handle_call(:restore, _from, state) do
    counts =
      Map.new(state.dets, fn {table, dets} ->
        {table, restore_table(table, dets)}
      end)

    {:reply, {:ok, counts}, state}
  end

  @impl true
  def terminate(_reason, state) do
    Enum.each(state.dets, fn {_table, dets} ->
      :ok = :dets.sync(dets)
      :dets.close(dets)
    end)

    :ok
  end

  defp sync_all(dets) do
    Enum.each(dets, fn {table, dets_file} ->
      sync_table(dets_file, table)
    end)

    :ok
  end

  # One-table body of the old sync_all — shared by the poll tick, the
  # full `sync/1` call, and the AZB-06 per-write `sync_write/2` path.
  defp sync_table(dets_file, table) do
    case :ets.info(table) do
      :undefined ->
        Logger.warning("DetsMirror: ETS table #{inspect(table)} missing, skipping sync")

      _ ->
        rows = :ets.tab2list(table)

        # Bounded-growth fence (SHIM-COURT census: test/store_dets_growth_test.exs):
        # the mirror is a PROJECTION of the live ETS table, not a historical
        # union — keys deleted from ETS are deleted from the mirror on the
        # next sync, so mirror size tracks live size and restore never
        # resurrects deleted rows. A bare :dets.insert upsert-union leaked
        # 100/200 stale rows in the census falsifier.
        live_keys = MapSet.new(rows, fn {key, _val} -> key end)

        stale =
          dets_file
          |> :dets.match_object(:_)
          |> Enum.map(fn {key, _val} -> key end)
          |> Enum.reject(&MapSet.member?(live_keys, &1))

        Enum.each(stale, fn key -> :ok = :dets.delete(dets_file, key) end)
        :ok = :dets.insert(dets_file, rows)
        :ok = :dets.sync(dets_file)
    end

    :ok
  end

  defp restore_table(table, dets_file) do
    if :ets.info(table) == :undefined do
      Logger.warning("DetsMirror: ETS table #{inspect(table)} missing, cannot restore")
      0
    else
      dets_file
      |> :dets.match_object(:_)
      |> Enum.reduce(0, fn {key, val}, n ->
        # Idempotent: ETS is source of truth while hot; never clobber a live
        # row. The exists-check AND the insert must run as ONE Store
        # handle_call — a bare :ets.lookup-then-:ets.insert here raced with a
        # concurrent Smalt.Store.insert_new/3 and could clobber the fresh
        # value with a stale mirror value (lens-3 cycle-4 court kills that
        # interleaving; the old non-atomic form failed the court).
        case Smalt.Store.insert_new(table, key, restore_transform(table, val)) do
          :ok -> n + 1
          {:error, :exists} -> n
        end
      end)
    end
  end

  # EH checkpoint restore transform: a mirrored :smalt_eh_checkpoints row
  # carries the processing-lease claim that was live at mirror time. That
  # lease's owner died with the beam — restoring it verbatim would fence
  # every live consumer out of the partition until TTL expiry (the checkpoint
  # value is claim-blind CAS'd, but reserve_processing would see a
  # live-looking claim from a dead owner). restore/0 strips the "claim"
  # field so the restored partition is lease-free; checkpoint offsets
  # themselves restore intact. All other tables restore verbatim (identity
  # transform).
  @claim_stripped_tables [:smalt_eh_checkpoints]

  defp restore_transform(table, val) when is_map(val) and table in @claim_stripped_tables do
    Map.delete(val, "claim")
  end

  defp restore_transform(_table, val), do: val
end
