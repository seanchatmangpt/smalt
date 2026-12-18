defmodule Smalt.Store.Heir do
  @moduledoc """
  TTV-5 reference architecture, component (1): the quiet heir.

  A zero-business-logic GenServer that exists to hold Store ETS tables whose
  owner (a `Smalt.Store.Partition` worker) has died, so a partition crash
  no longer deletes data tables. Trap-exit, permanent under
  `Smalt.Store`'s ensemble supervisor; boots FIRST (before the replay Boot
  child and the 16 partitions).

  Mechanics:

    * tables are created by their OWNING partition at cold boot with this
      Heir as the creation heir ({:heir, heir_pid, []} — the reference
      contract; there is NO `:init` fallback heir — store.ex forbids it,
      because :ets.give_away does not reset the heir option, so a `:init`
      heir would make every warm give-away impossible);
    * when a partition dies, ownership of its tables transfers here; the
      `:"ETS-TRANSFER"` message is logged (the hold is observable, never
      silent);
    * when this Heir dies while partitions still OWN their tables, ownership
      does not move: the ensemble respawns the Heir and every partition
      re-arms the new heir option via `:ets.setopts(t, {:heir, new_pid, []})`
      (Smalt.Store.Partition DOWN handler, W52) — the table survives a
      subsequent partition death;
    * the residual, documented and court-pinned: a Heir death while a table
      is HELD here (its owner partition already died) DELETES that table —
      the heir is not alive at the transfer — and the sealed journal replays
      it on next boot when `:journal_sink_dir` is set;
    * a respawned partition reclaims its tables via `reclaim_table/2` — a
      real `:ets.give_away/3` executed BY the owner (give_away from a
      non-owner is a documented no-op, so a reclaim that arrives when the
      table is not held is a logged no-op, never an error).
  """

  use GenServer

  require Logger

  # -- API ----------------------------------------------------------------------

  @doc "Heir name for a Store ensemble rooted at `base`."
  def name_for(base), do: Module.concat(base, Heir)

  def start_link(opts) do
    base = Keyword.get(opts, :name, Smalt.Store)
    name = name_for(base)

    case GenServer.start_link(__MODULE__, opts, name: name) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, orphan}} ->
        # TTV-5 orphan takeover: a :kill'd ensemble supervisor dies without
        # stopping its trapping children — a surviving heir keeps its name
        # and the respawned ensemble cannot start. Take over: kill the
        # orphan (tables it holds have heir = this dead lineage and are
        # deleted; the sealed journal replays them — court leg3), retry.
        ref = Process.monitor(orphan)
        Process.exit(orphan, :kill)

        receive do
          {:DOWN, ^ref, :process, ^orphan, _reason} -> :ok
        after
          5_000 -> Process.demonitor(ref, [:flush])
        end

        GenServer.start_link(__MODULE__, opts, name: name)
    end
  end

  @doc """
  Owner-side reclaim: if this process owns `table`, hand it to `pid` via a
  real `:ets.give_away/3`. No-op (with a log line) when the table is not
  currently held — e.g. the table belongs to another ensemble, or its owner
  is neither this Heir nor the calling partition.
  """
  def reclaim_table(heir \\ __MODULE__, table, pid) do
    GenServer.call(heir, {:reclaim, table, pid}, 5_000)
  end

  @doc "Which registry tables does partition `i` own? (striped phash2(table, 16).)"
  def tables_for_partition(i, tables \\ Smalt.StoreTables.table_names()) do
    Enum.filter(tables, &(:erlang.phash2(Atom.to_string(&1), 16) == i))
  end

  # -- Server -------------------------------------------------------------------

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    # The Heir creates NOTHING. Cold-boot table creation belongs to the
    # partitions: each table is created by its owning partition with
    # {:heir, heir_pid, []} — the reference contract — so when a partition
    # dies its tables come HERE (logged hold), and the respawned worker
    # reclaims them via a real give_away. NOTE: :ets.give_away does NOT
    # reset the heir option, so heir=:init at creation would make every
    # warm give-away impossible (courted: owner stayed #PID<0.0.0> after a
    # partition kill). Residual: if the Heir itself dies while holding a
    # dead partition's tables, those tables are deleted (heir not alive at
    # transfer); the Heir is quiet/trap_exit/permanent — the residual is
    # bounded to tables already orphaned by a live partition crash, and the
    # sealed journal replays them on next boot.
    parent =
      case Keyword.get(opts, :parent) do
        pid when is_pid(pid) ->
          pid

        _ ->
          case Process.get(:"$ancestors") do
            [pid | _] when is_pid(pid) -> pid
            [name | _] when is_atom(name) -> Process.whereis(name)
            _ -> nil
          end
      end

    {:ok, %{base: Keyword.get(opts, :name, Smalt.Store), parent: parent}}
  end

  @impl true
  def handle_call({:reclaim, table, pid}, _from, state) do
    case :ets.info(table) do
      :undefined ->
        Logger.warning("Smalt.Store.Heir: reclaim of missing table #{inspect(table)}")
        {:reply, {:error, :undefined}, state}

      info ->
        if info[:owner] == self() do
          # Real give-away — the reference mechanism. The gift lands as an
          # ETS-TRANSFER message in the receiver's inbox.
          :ets.give_away(table, pid, [])
          {:reply, :ok, state}
        else
          # Not held here (e.g. another ensemble's table, or a table whose
          # owner re-armed onto the respawned Heir after a Heir death):
          # documented no-op, never an error.
          Logger.info(
            "Smalt.Store.Heir: reclaim no-op for #{inspect(table)} (owner #{inspect(info[:owner])})"
          )

          {:reply, :ok, state}
        end
    end
  end

  @impl true
  def handle_info({:"ETS-TRANSFER", table, _from, _gift}, state) do
    # The hold is observable: a table arriving here means a partition died
    # and its data is safe until the respawned worker reclaims it.
    Logger.warning("Smalt.Store.Heir: holding table #{inspect(table)} (owner partition died)")

    {:noreply, state}
  end

  # BK-69 reconciliation: the Heir MUST die with its ensemble. trap_exit
  # otherwise orphans it when the ensemble supervisor is brutally killed
  # (witnessed: leg3 of the TTV-5 court — the orphan Heir answered
  # {:error, {:already_started, pid}} to every restart attempt of
  # Smalt.Store.start_link/1, a permanent restart loop under
  # DataSupervisor). Any non-normal EXIT from the ensemble supervisor
  # terminates the Heir with it. Table consequences, W52 contract: tables
  # still OWNED by partitions keep serving and re-arm the respawned Heir
  # via :ets.setopts (partition DOWN handler); tables HELD here at Heir
  # death are DELETED (heir not alive at transfer) and the sealed journal
  # replays them on next boot (:journal_sink_dir set). No :init fallback
  # heir exists — store.ex forbids it (give_away does not reset the heir
  # option).
  def handle_info({:EXIT, parent, reason}, %{parent: parent} = state)
      when is_pid(parent) and reason != :normal do
    Logger.warning(
      "Smalt.Store.Heir: ensemble supervisor #{inspect(parent)} down (#{inspect(reason)}); terminating with it"
    )

    {:stop, :shutdown, state}
  end

  def handle_info({:EXIT, pid, reason}, state) do
    # trap_exit is on: unrelated linked exits (or normal parent exits) must
    # not tear down the Heir and drop held ETS tables.
    Logger.warning(
      "Smalt.Store.Heir: ignoring non-parent EXIT from #{inspect(pid)} (reason=#{inspect(reason)})"
    )

    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}
end
