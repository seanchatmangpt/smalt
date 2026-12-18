defmodule Smalt.Store.Partition do
  @moduledoc """
  TTV-5 reference architecture, component (2): partition workers.

  16 permanent GenServer workers under the `Smalt.Store` ensemble
  supervisor. The 35 registry tables are striped at the TABLE level:
  table `t` belongs to partition `:erlang.phash2(t, 16)`. All SERIALIZED
  write operations for table `t` (compare_and_swap, compare_and_swap_delete,
  insert_new, next_seq) route via that hash to the owning worker's
  handle_call — the same one-at-a-time guarantee the pre-partition single
  Store GenServer gave table `t`.

  Reads bypass the processes entirely (public tables). put/delete stay
  caller-side journaled direct-ETS.

  Init adopts: a table that already exists (Heir-held from a dead prior
  owner) is RECLAIMED via `Smalt.Store.Heir.reclaim_table/2` — a real
  give-away; a missing table (defensive only) is created heir'd to the Heir.
  """

  use GenServer

  require Logger

  @partitions 16

  # W52 heir re-arm pacing: after a Heir death the partition re-arms
  # {:heir, pid, []} on its owned tables via :ets.setopts once the ensemble
  # respawns the Heir. 250ms x 20 = 5s retry budget; the respawn is
  # supervisor-paced (one_for_one, immediate), so exhaustion means the Heir
  # is genuinely absent — typed Logger.error, never silent (BK-82 class).
  @heir_rearm_interval_ms 250
  @heir_rearm_max_retries 20

  def partitions, do: @partitions

  @doc "Partition worker name for ensemble `base`, stripe `i`."
  def name_for(base, i), do: Module.concat(base, :"Partition#{i}")

  @doc "The owning partition for a table (facade routing)."
  def owner_of(table), do: :erlang.phash2(Atom.to_string(table), @partitions)

  @doc "pid of the owning partition worker (ensemble `base`)."
  def whereis_owner(base, table), do: Process.whereis(name_for(base, owner_of(table)))

  def start_link(arg) do
    {base, i} = arg
    name = name_for(base, i)

    case GenServer.start_link(__MODULE__, {base, i}, name: name) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, orphan}} ->
        # TTV-5 orphan takeover (see Smalt.Store.Heir): a :kill'd ensemble
        # supervisor can leave a child momentarily registered; the respawned
        # ensemble kills the orphan and starts fresh. (Tables heir'd to the
        # dead lineage are deleted and replay restores them.)
        ref = Process.monitor(orphan)
        Process.exit(orphan, :kill)

        receive do
          {:DOWN, ^ref, :process, ^orphan, _reason} -> :ok
        after
          5_000 -> Process.demonitor(ref, [:flush])
        end

        GenServer.start_link(__MODULE__, {base, i}, name: name)
    end
  end

  @impl true
  def init({base, i}) do
    heir = Smalt.Store.Heir.name_for(base)
    assigned = Smalt.Store.Heir.tables_for_partition(i)

    Enum.each(assigned, fn table ->
      case :ets.info(table) do
        :undefined ->
          # Cold boot: the OWNING partition creates the table with
          # {:heir, heir_pid, []} (reference contract) — a later partition
          # crash hands the table to the Heir for the respawn to reclaim.
          # BK-82 unblock fix (compile-freeze SLA, disclosed in bk82 receipt):
          # whereis can return nil under boot-order race with the Heir —
          # {:heir, nil, []} is an invalid :ets option (ArgumentError).
          heir_opts =
            case Process.whereis(heir) do
              pid when is_pid(pid) ->
                [{:heir, pid, []}]

              _ ->
                # BK-82 (W52): the nil branch used to fall back SILENTLY to a
                # heir-less table — partition death would then delete it with
                # no trace. Loud now; the table is still created (the boot-
                # order race unblock SLA is unchanged) so the ensemble boots on.
                Logger.error(
                  "Smalt.Store.Partition #{i}: table #{inspect(table)} created WITHOUT heir " <>
                    "(expected #{inspect(heir)}); partition death will delete it"
                )

                []
            end

          :ets.new(
            table,
            [
              :ordered_set,
              :public,
              :named_table
            ] ++
              heir_opts ++
              [
                read_concurrency: true,
                write_concurrency: true
              ]
          )

        _info ->
          :ok = Smalt.Store.Heir.reclaim_table(heir, table, self())
      end
    end)

    Logger.info("Smalt.Store.Partition #{i}: adopted #{length(assigned)} table(s)")

    # W52 heir re-arm: monitor the Heir BY NAME — a Heir death delivers DOWN
    # to the handler below, which re-arms {:heir, new_pid, []} on every table
    # this partition still owns (before W52 the option silently named a dead
    # pid, so the next partition crash deleted the table — BK-82 residual).
    heir_pid = Process.whereis(heir)
    heir_ref = Process.monitor(heir)

    {:ok, %{index: i, base: base, heir_pid: heir_pid, heir_ref: heir_ref, rearm_gen: nil}}
  end

  @impl true
  def handle_info({:"ETS-TRANSFER", _table, _from, _gift}, state) do
    # Reclaim gifts from the Heir arrive here after init returned.
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, dead, reason}, %{heir_ref: ref} = state) do
    # The Heir died (individual kill, or the BK-69 ensemble-kill face). Every
    # table this partition still owns keeps serving reads/writes, but its
    # {:heir, pid, []} option now names a DEAD pid — the next owner crash
    # would delete the table (dead heir at transfer). Re-arm each owned table
    # onto the respawned Heir (BK-82: the fallback must never re-become
    # silent). NOTE: by-name monitors deliver {name, node} (not a pid) in
    # `dead` — the REF is the match key, never the pid.
    Logger.warning(
      "Smalt.Store.Partition #{state.index}: heir down (#{inspect(dead)}, #{inspect(reason)}); " <>
        "re-arming heir option on owned tables"
    )

    gen = make_ref()
    arm_heir_or_retry(%{state | heir_pid: nil, heir_ref: nil, rearm_gen: gen}, 1, gen)
  end

  @impl true
  def handle_info({:rearm_heir, attempt, gen}, %{rearm_gen: gen} = state)
      when is_reference(gen) do
    arm_heir_or_retry(state, attempt, gen)
  end

  @impl true
  def handle_info({:rearm_heir, _attempt, _stale_gen}, state) do
    Logger.debug("Smalt.Store.Partition #{state.index}: ignoring stale :rearm_heir timer")
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, obj, reason}, state) do
    Logger.warning(
      "Smalt.Store.Partition #{state.index}: ignoring stale/unexpected DOWN " <>
        "(ref=#{inspect(ref)}, obj=#{inspect(obj)}, reason=#{inspect(reason)})"
    )

    {:noreply, state}
  end

  @impl true
  def handle_info(msg, state) do
    Logger.warning("Smalt.Store.Partition #{state.index}: unexpected message #{inspect(msg)}")
    {:noreply, state}
  end

  defp owned_partition_tables(state) do
    Smalt.Store.Heir.tables_for_partition(state.index)
    |> Enum.filter(fn table ->
      case :ets.info(table) do
        :undefined -> false
        info -> info[:owner] == self()
      end
    end)
  end

  # SLEEP-CLASS: SCHEDULING — send_after paces the heir-respawn retry loop:
  # the partition genuinely has nothing to do until the ensemble's
  # one_for_one respawn registers the Heir; readiness is the whereis
  # observable, never a clock expiry (docs/NO_SLEEP_DOCTRINE.md).
  defp arm_heir_or_retry(state, attempt, _gen) when attempt > @heir_rearm_max_retries do
    Logger.error(
      "Smalt.Store.Partition #{state.index}: heir re-arm exhausted " <>
        "(#{@heir_rearm_max_retries} retries); owned tables keep a DEAD heir option — " <>
        "partition death will delete them until the Heir respawns"
    )

    {:noreply, %{state | rearm_gen: nil}}
  end

  defp arm_heir_or_retry(state, attempt, gen) do
    heir = Smalt.Store.Heir.name_for(state.base)

    case Process.whereis(heir) do
      pid when is_pid(pid) ->
        # New Heir registered: point every owned table's heir option at it
        # (owner-side :ets.setopts; setopts accepts only an ALIVE heir pid —
        # a dead pid reads back :none, OTP 29 probe-pinned) and re-monitor
        # THE PID so the next DOWN keys on the exact ref.
        Enum.each(owned_partition_tables(state), fn table ->
          :ets.setopts(table, {:heir, pid, []})
        end)

        if is_reference(state.heir_ref) do
          Process.demonitor(state.heir_ref, [:flush])
        end

        {:noreply, %{state | heir_pid: pid, heir_ref: Process.monitor(pid), rearm_gen: nil}}

      _ ->
        Process.send_after(self(), {:rearm_heir, attempt + 1, gen}, @heir_rearm_interval_ms)
        {:noreply, state}
    end
  end

  # The four serialized ops; the facade routed the message here via
  # phash2(table, 16), so all ops for table t serialize on this worker.
  #
  # WAL ordering (TTV-4/TTV-5): every successful mutation journals BEFORE
  # applying to ETS (matching Smalt.Store.put/3 and delete/2). The lookup
  # precondition is checked first so rejected :conflict / :exists calls never
  # journal, and journal_mutation/4 is fail-safe (always returns :ok), making
  # journal-before-ETS rollback-free.

  @impl true
  def handle_call({:next_seq, table, key, seed_fun}, _from, state) do
    {:reply, bump_seq(table, key, seed_fun), state}
  end

  def handle_call({:cas, table, key, expect, new}, _from, state) do
    look = :ets.lookup(table, key)

    maybe_forensic({:cas, table, key, expect, new, look})

    reply =
      case look do
        [{^key, ^expect}] ->
          Smalt.Store.journal_mutation(
            Smalt.Store.journal_evt_put(),
            table,
            key,
            :erlang.term_to_binary(new)
          )

          :ets.insert(table, {key, new})

          :ok

        _ ->
          {:error, :conflict}
      end

    {:reply, reply, state}
  end

  def handle_call({:insert_new, table, key, value}, _from, state) do
    reply =
      case :ets.lookup(table, key) do
        [] ->
          Smalt.Store.journal_mutation(
            Smalt.Store.journal_evt_put(),
            table,
            key,
            :erlang.term_to_binary(value)
          )

          :ets.insert(table, {key, value})

          :ok

        _ ->
          {:error, :exists}
      end

    {:reply, reply, state}
  end

  def handle_call({:cas_delete, table, check_key, expect}, _from, state) do
    reply =
      case :ets.lookup(table, check_key) do
        [{^check_key, ^expect}] ->
          Smalt.Store.journal_mutation(Smalt.Store.journal_evt_delete(), table, check_key, <<>>)
          :ets.delete(table, check_key)
          :ok

        _ ->
          {:error, :conflict}
      end

    {:reply, reply, state}
  end

  defp bump_seq(table, key, seed_fun) do
    case :ets.lookup(table, key) do
      [{^key, n}] when is_integer(n) ->
        seq = n + 1

        Smalt.Store.journal_mutation(
          Smalt.Store.journal_evt_put(),
          table,
          key,
          :erlang.term_to_binary(seq)
        )

        :ets.insert(table, {key, seq})

        seq

      _ ->
        seq = seed_fun.() + 1

        Smalt.Store.journal_mutation(
          Smalt.Store.journal_evt_put(),
          table,
          key,
          :erlang.term_to_binary(seq)
        )

        :ets.insert(table, {key, seq})

        seq
    end
  end

  defp maybe_forensic(entry) do
    if Application.get_env(:smalt, :sentinel_forensic, false) do
      case :ets.info(:smalt_sentinel_forensic) do
        :undefined ->
          :ok

        _ ->
          :ets.insert(
            :smalt_sentinel_forensic,
            {System.unique_integer([:monotonic, :positive]), entry, self()}
          )
      end
    end
  end
end
