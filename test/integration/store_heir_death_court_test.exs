# W52 falsifier court: Heir death vs partition-owned Store tables (the BK-82
# residual class). Three legs:
#
#   Leg A (bite proof, RED on pre-fix HEAD): kill the Heir -> poll the
#     respawned Heir -> WITHOUT the W52 partition re-arm the table's heir
#     option names a DEAD pid, so killing the owning partition DELETES the
#     table (dead heir at transfer) and the row is lost. With the re-arm the
#     table and its row survive. The re-arm observable is the heir option
#     itself (:ets.info(t, :heir) == respawned pid — raw-pid shape, OTP 29
#     probe-pinned).
#
#   Leg B (regression control): the same partition kill WITHOUT a Heir kill —
#     the TTV-5 transfer-and-reclaim path must stay GREEN.
#
#   Leg C (residual pin): partition kill puts the table in Heir HOLD (the
#     "holding table" observable, heir.ex); Heir death while HOLDING deletes
#     the table — pinned here, never silent; the sealed journal replays it
#     on next boot when :journal_sink_dir is set (unset under test, so the
#     row stays gone in-process).
#
# Chicago discipline: real ensemble processes, real untrappable kills
# (Process.exit(pid, :kill)), bounded polls on observables
# (SmaltTest.AssertEventually), no sleeps. Leg C stops the owning partition
# DELIBERATELY via Supervisor.terminate_child (no auto-restart) so no
# respawned partition can reclaim the table out of the Heir hold before the
# Heir dies — a real kill would race that reclaim and could un-pin the
# residual; the real-kill restart path is Leg A/B.
defmodule Smalt.Integration.StoreHeirDeathCourtTest do
  use ExUnit.Case, async: false

  import SmaltTest.AssertEventually, only: [assert_eventually: 1, assert_eventually: 2]

  @table :smalt_resources

  test "leg A bite proof: Heir death then owning-partition death loses no row (W52 re-arm)" do
    key = court_key("leg-a")
    value = %{"leg" => "a"}
    assert :ok = Smalt.Store.put(@table, key, value)

    heir_before = Process.whereis(Smalt.Store.Heir)
    assert is_pid(heir_before)

    # The bite: kill the Heir ALONE (untrappable :kill). Partitions survive;
    # the ensemble supervisor respawns the Heir (one_for_one, permanent).
    Process.exit(heir_before, :kill)

    heir_after = wait_new_heir(heir_before)

    # W52 re-arm observable: the table's heir option names the RESPAWNED
    # Heir. Pre-fix (no partition DOWN handler) the option keeps the dead
    # pid and this poll is the RED site.
    assert_eventually(fn -> heir_option?(@table, heir_after) end, timeout: 10_000)

    # Now kill the OWNING partition — with the option re-armed the transfer
    # lands on the LIVE respawned Heir and the table survives; pre-fix the
    # dead-heir chain deletes it outright.
    owner_before = Smalt.Store.Partition.whereis_owner(Smalt.Store, @table)
    assert is_pid(owner_before)
    Process.exit(owner_before, :kill)

    wait_new_partition(owner_before)

    # Table defined AND row retrievable through the whole cascade.
    assert_eventually(fn ->
      cond do
        :ets.info(@table) == :undefined -> false
        Smalt.Store.get(@table, key) != {:ok, value} -> false
        true -> true
      end
    end)

    assert {:ok, ^value} = Smalt.Store.get(@table, key)
  end

  test "leg B regression: partition death alone loses no row (heir transfer + reclaim)" do
    key = court_key("leg-b")
    value = %{"leg" => "b"}
    assert :ok = Smalt.Store.put(@table, key, value)

    owner_before = Smalt.Store.Partition.whereis_owner(Smalt.Store, @table)
    assert is_pid(owner_before)
    Process.exit(owner_before, :kill)

    wait_new_partition(owner_before)

    assert_eventually(fn ->
      cond do
        :ets.info(@table) == :undefined -> false
        Smalt.Store.get(@table, key) != {:ok, value} -> false
        true -> true
      end
    end)

    assert {:ok, ^value} = Smalt.Store.get(@table, key)
  end

  test "leg C residual pin: Heir death while HOLDING deletes the table (documented contract)" do
    key = court_key("leg-c")
    value = %{"leg" => "c"}
    assert :ok = Smalt.Store.put(@table, key, value)

    stripe = Smalt.Store.partition_of(@table)
    child_id = {Smalt.Store.Partition, stripe}

    # Deliberate stop (NO auto-restart): the table lands in the Heir hold
    # and STAYS held — a real kill would race the respawned partition's
    # reclaim (init adopt) and could hand the table back before the Heir
    # dies, un-pinning the residual. terminate_child/restart_child is the
    # deterministic form; the real-kill restart path is Leg A/B.
    :ok = Supervisor.terminate_child(Smalt.Store, child_id)

    heir = Process.whereis(Smalt.Store.Heir)
    assert is_pid(heir)

    # The hold is observable: owner == Heir (the heir.ex "holding table"
    # law — the hold is logged AND structurally visible in :ets.info).
    assert_eventually(
      fn ->
        case :ets.info(@table) do
          :undefined -> false
          info -> info[:owner] == heir
        end
      end,
      timeout: 10_000
    )

    # The residual, pinned: Heir death while HOLDING deletes the table.
    Process.exit(heir, :kill)

    assert_eventually(fn -> :ets.info(@table) == :undefined end, timeout: 10_000)

    # Restore the ensemble: poll the respawned Heir, restart the stripe
    # partition; its init re-creates the table heir'd to the new Heir
    # (creation-heir contract) with the row GONE — the residual's cost.
    heir_after = wait_new_heir(heir)

    assert {:ok, _pid} = Supervisor.restart_child(Smalt.Store, child_id)

    assert_eventually(
      fn -> :ets.info(@table) != :undefined and heir_option?(@table, heir_after) end,
      timeout: 10_000
    )

    # In-process nothing restores the row (journal replay is a REBOOT
    # mechanism; :journal_sink_dir is unset under test).
    assert Smalt.Store.get(@table, key) == :error
  end

  # -- helpers ------------------------------------------------------------------

  defp court_key(leg), do: "w52-heir-court/#{leg}-#{System.unique_integer([:positive])}"

  defp wait_new_heir(old_heir) do
    assert_eventually(
      fn ->
        case Process.whereis(Smalt.Store.Heir) do
          pid when is_pid(pid) and pid != old_heir -> pid
          _ -> false
        end
      end,
      timeout: 10_000
    )
  end

  defp wait_new_partition(old_owner) do
    assert_eventually(
      fn ->
        case Smalt.Store.Partition.whereis_owner(Smalt.Store, @table) do
          pid when is_pid(pid) and pid != old_owner -> pid
          _ -> false
        end
      end,
      timeout: 10_000
    )
  end

  # The heir option reads back the RAW PID on OTP 29 (probe-pinned); the
  # {pid, data} shape is tolerated so the pin survives an OTP shape change.
  defp heir_option?(table, heir_pid) do
    case :ets.info(table, :heir) do
      {^heir_pid, _data} -> true
      ^heir_pid -> true
      _ -> false
    end
  end
end
