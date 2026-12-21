defmodule Smalt.Aoq.KingmanRhoBoundTest do
  use ExUnit.Case, async: false

  alias Smalt.Aoq.WorkerPool

  @backpressure_refusal_code 0xE210

  defp kingman_factor(rho) when is_number(rho) and rho >= 0.0 and rho < 1.0 do
    rho / (1.0 - rho)
  end

  setup do
    :persistent_term.erase({WorkerPool, :counters})
    :persistent_term.erase({WorkerPool, :dispatch})
    :ok
  end

  test "rho_max = 0.80 yields Kingman factor 4.00 (vs 9.00 at 0.90 and 19.00 at 0.95)" do
    rho_max = WorkerPool.rho_max()
    assert rho_max == 0.80

    f_80 = kingman_factor(rho_max)
    f_90 = kingman_factor(0.90)
    f_95 = kingman_factor(0.95)

    assert_in_delta f_80, 4.00, 1.0e-12
    assert_in_delta f_90, 9.00, 1.0e-12
    assert_in_delta f_95, 19.00, 1.0e-12

    assert f_80 < f_90
    assert f_90 < f_95
    assert_in_delta f_90 / f_80, 2.25, 1.0e-12
    assert_in_delta f_95 / f_80, 4.75, 1.0e-12
  end

  test "WorkerPool enforces rho_max = 0.80 and emits 0xE210 backpressure refusal" do
    mu = 10
    start_supervised!({WorkerPool, workers: 1, mu: mu})

    for i <- 1..8 do
      assert {:ok, _seq} = WorkerPool.submit("frame-#{i}")
    end

    stats_at_bound = WorkerPool.stats()
    assert stats_at_bound.in_flight == 8
    assert stats_at_bound.mu == 10
    assert stats_at_bound.rho == 0.80
    assert_in_delta kingman_factor(stats_at_bound.rho), 4.00, 1.0e-12

    assert {:error, {@backpressure_refusal_code, :backpressure}} =
             WorkerPool.submit("frame-over-bound")

    assert WorkerPool.stats().shed == 1
    assert WorkerPool.stats().in_flight == 8
  end
end
