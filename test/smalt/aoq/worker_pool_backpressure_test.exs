defmodule Smalt.Aoq.WorkerPoolBackpressureTest do
  use ExUnit.Case, async: false

  alias Smalt.Aoq.WorkerPool

  setup do
    :persistent_term.erase({WorkerPool, :counters})
    :persistent_term.erase({WorkerPool, :dispatch})
    :ok
  end

  test "exposes rho_max = 0.80 and beta = 0.50 policy constants" do
    assert WorkerPool.rho_max() == 0.80
    assert WorkerPool.beta() == 0.50
  end

  test "overload RW: sheds frames with :backpressure when lambda > 0.80 * mu" do
    # mu = 10 => threshold is 0.80 * 10 = 8 in-flight frames
    mu = 10
    start_supervised!({WorkerPool, workers: 1, mu: mu})

    results =
      for i <- 1..12 do
        WorkerPool.submit("frame-#{i}")
      end

    accepted = Enum.count(results, &match?({:ok, _}, &1))
    shed = Enum.count(results, &(&1 == {:error, {0xE210, :backpressure}}))

    assert accepted == 8
    assert shed == 4

    stats = WorkerPool.stats()
    assert stats.in_flight == 8
    assert stats.accepted == 8
    assert stats.shed == 4
    assert stats.mu == 10
    assert stats.rho == 0.80
    assert stats.rho_max == 0.80
    assert stats.beta == 0.50

    # Draining restores capacity
    assert :ok = WorkerPool.record_completed(4)
    assert {:ok, _} = WorkerPool.submit("frame-after-drain")
    assert WorkerPool.stats().in_flight == 5
  end

  test "counters are restart-safe across WorkerPool restarts" do
    pid1 = start_supervised!({WorkerPool, workers: 1, mu: 10})
    assert {:ok, _} = WorkerPool.submit("before-restart")
    stats_before = WorkerPool.stats()
    assert stats_before.accepted == 1

    # Simulate supervisor restart by stopping and restarting the pool
    :ok = stop_supervised(WorkerPool)
    pid2 = start_supervised!({WorkerPool, workers: 1, mu: 10})
    assert pid1 != pid2

    stats_after = WorkerPool.stats()
    assert stats_after.accepted >= 1
    # Graceful stop drains the worker tail batch and decrements in_flight.
    assert stats_after.in_flight == 0
  end
end
