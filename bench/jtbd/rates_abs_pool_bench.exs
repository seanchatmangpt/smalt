# JTBD-Armstrong-07: Structured-Finance ABS Pool x Reference Rates Benchmark
# Self-contained Elixir script compiling lib/smalt/rates/{ny_fed,abs_pool}.ex directly.

root = "/Users/sac/smalt"
Code.compile_file(Path.join(root, "lib/smalt/rates/ny_fed.ex"))
Code.compile_file(Path.join(root, "lib/smalt/rates/abs_pool.ex"))

alias Smalt.Rates.AbsPool
alias Smalt.Rates.NyFed

defmodule BenchAssert do
  def init, do: :counters.new(1, [:atomics])
  def count(c), do: :counters.get(c, 1)

  def assert_true(c, cond_val, msg) do
    :counters.add(c, 1, 1)
    unless cond_val, do: raise("ASSERTION FAILED: #{msg}")
  end

  def assert_eq(c, actual, expected, msg) do
    :counters.add(c, 1, 1)

    unless actual === expected do
      raise("ASSERTION FAILED: #{msg} (expected=#{inspect(expected)}, actual=#{inspect(actual)})")
    end
  end

  def assert_raises(c, exc_mod, fun, msg) do
    :counters.add(c, 1, 1)

    try do
      result = fun.()
      raise("ASSERTION FAILED: #{msg} (expected #{inspect(exc_mod)}, got #{inspect(result)})")
    rescue
      e ->
        unless e.__struct__ == exc_mod do
          raise(
            "ASSERTION FAILED: #{msg} (expected #{inspect(exc_mod)}, got #{inspect(e.__struct__)}: #{Exception.message(e)})"
          )
        end
    end
  end
end

defmodule BenchStats do
  def percentile(sorted, p) when is_list(sorted) and sorted != [] do
    n = length(sorted)
    idx = min(n - 1, max(0, ceil(p / 100.0 * n) - 1))
    Enum.at(sorted, idx)
  end

  def fmt_us(ns), do: :io_lib.format("~.2f", [ns / 1000.0]) |> IO.iodata_to_binary()
  def fmt_rate(ops), do: ops |> round() |> Integer.to_string()
end

c = BenchAssert.init()

# ---------------------------------------------------------------------------
# 1. NyFed.latest_bps/1 & ref_rates/1 guard verification
# ---------------------------------------------------------------------------
sofr_bps = NyFed.latest_bps(:sofr)
effr_bps = NyFed.latest_bps(:effr)

BenchAssert.assert_true(c, is_integer(sofr_bps) and sofr_bps >= 0, "latest_bps(:sofr) must be non-neg integer")
BenchAssert.assert_true(c, is_integer(effr_bps) and effr_bps >= 0, "latest_bps(:effr) must be non-neg integer")
BenchAssert.assert_eq(c, sofr_bps, 430, "latest_bps(:sofr) expected 430 bps")
BenchAssert.assert_eq(c, effr_bps, 433, "latest_bps(:effr) expected 433 bps")

sofr_rates = NyFed.ref_rates(:sofr)
effr_rates = NyFed.ref_rates(:effr)
BenchAssert.assert_true(c, is_list(sofr_rates["refRates"]) and length(sofr_rates["refRates"]) == 4, "ref_rates(:sofr) shape")
BenchAssert.assert_true(c, is_list(effr_rates["refRates"]) and length(effr_rates["refRates"]) == 4, "ref_rates(:effr) shape")

for bad_type <- [:libor, :prime, :sonia, :unknown, :SOFR, "sofr", nil, 430] do
  BenchAssert.assert_raises(
    c,
    FunctionClauseError,
    fn -> NyFed.latest_bps(bad_type) end,
    "NyFed.latest_bps(#{inspect(bad_type)}) must raise FunctionClauseError"
  )

  BenchAssert.assert_raises(
    c,
    FunctionClauseError,
    fn -> NyFed.ref_rates(bad_type) end,
    "NyFed.ref_rates(#{inspect(bad_type)}) must raise FunctionClauseError"
  )
end

# ---------------------------------------------------------------------------
# 2. Negative / rejection contract tests for AbsPool.price/3
# ---------------------------------------------------------------------------
valid_tranches = [{"AAA", 7_000, 110}, {"BBB", 2_000, 240}, {"EQ", 1_000, 600}]
valid_pool = AbsPool.pool("NEG", 10_000_000, 4)

# Float / nil / negative / non-map principal
for {label, bad_pool} <- [
      {"float principal 100.5", %{"principal_cents" => 100.5}},
      {"float principal 1000.0", %{"principal_cents" => 1_000.0}},
      {"nil principal", %{"principal_cents" => nil}},
      {"missing principal", %{}},
      {"non-map pool nil", nil},
      {"non-map pool int", 10_000_000},
      {"negative principal -1", %{"principal_cents" => -1}},
      {"negative principal -100000", %{"principal_cents" => -100_000}}
    ] do
  BenchAssert.assert_raises(
    c,
    ArgumentError,
    fn -> AbsPool.price(bad_pool, valid_tranches, sofr_bps) end,
    "AbsPool.price must reject #{label}"
  )
end

# Non-integer sofr_bps
for bad_sofr <- [430.5, 430.0, "430", nil, :sofr] do
  BenchAssert.assert_raises(
    c,
    ArgumentError,
    fn -> AbsPool.price(valid_pool, valid_tranches, bad_sofr) end,
    "AbsPool.price must reject non-integer sofr_bps=#{inspect(bad_sofr)}"
  )
end

# Negative tranche share & invalid tranche structures / sums
for {label, bad_tranches} <- [
      {"negative share -100", [{"A", -100, 100}, {"B", 10_100, 200}]},
      {"negative share last", [{"A", 10_500, 100}, {"B", -500, 200}]},
      {"sum < 10000", [{"A", 6_000, 100}, {"B", 3_999, 200}]},
      {"sum > 10000", [{"A", 6_000, 100}, {"B", 4_001, 200}]},
      {"empty tranches", []},
      {"float share", [{"A", 5_000.0, 100}, {"B", 5_000, 200}]},
      {"float spread", [{"A", 5_000, 100.5}, {"B", 5_000, 200}]},
      {"malformed tuple", [{"A", 10_000}]}
    ] do
  BenchAssert.assert_raises(
    c,
    ArgumentError,
    fn -> AbsPool.price(valid_pool, bad_tranches, sofr_bps) end,
    "AbsPool.price must reject #{label}"
  )
end

# balanced?/1 rejects invalid inputs
BenchAssert.assert_true(c, AbsPool.balanced?(valid_pool), "valid pool is balanced")
BenchAssert.assert_true(c, not AbsPool.balanced?(%{"principal_cents" => 100, "receivables" => [%{"principal_cents" => 99}]}), "unbalanced pool rejected")
BenchAssert.assert_true(c, not AbsPool.balanced?(%{"principal_cents" => 100.0, "receivables" => []}), "float principal balanced? false")
BenchAssert.assert_true(c, not AbsPool.balanced?(nil), "nil balanced? false")

# ---------------------------------------------------------------------------
# 3. Build 2,500-case ABS Pool x Reference Rates workload
# ---------------------------------------------------------------------------
tranche_schedules = [
  [{"AAA", 10_000, 85}],
  [{"Senior", 7_500, 120}, {"Sub", 2_500, 425}],
  [{"AAA", 6_500, 110}, {"BBB", 2_300, 260}, {"Equity", 1_200, 650}],
  [{"A", 5_200, 95}, {"B", 2_100, 185}, {"C", 1_700, 310}, {"R", 1_000, 540}],
  [{"A1", 4_000, 90}, {"A2", 2_777, 130}, {"M1", 1_333, 215}, {"M2", 1_111, 345}, {"EQ", 779, 725}],
  [{"Zero", 0, 500}, {"AAA", 8_000, 100}, {"Sub", 2_000, 350}]
]

rates = [sofr_bps, effr_bps, 0, 125, 550, 1_050]
n_runs = 2_500

# Pre-build deterministic pools so we benchmark both pool+price and pure price
workloads =
  for i <- 0..(n_runs - 1) do
    principal_cents =
      case rem(i, 7) do
        0 -> 0
        1 -> 1
        2 -> 100_003 + i * 37
        3 -> 9_999_999 + i * 1_013
        4 -> 250_000_007 + i * 7_919
        5 -> 1_234_567_891 + i * 13
        6 -> 50_000_000_000 + i * 97
      end

    n_rec = rem(i, 12) + 1
    pool = if principal_cents > 0, do: AbsPool.pool("P#{i}", principal_cents, n_rec), else: %{"type" => "PoolBackedSecurity", "pool_id" => "P#{i}", "principal_cents" => 0, "receivables" => []}
    tranches = Enum.at(tranche_schedules, rem(i, length(tranche_schedules)))
    rate = Enum.at(rates, rem(i, length(rates)))
    {pool, tranches, rate}
  end

# Verify pool balancing for all positive pools before timing
for {pool, _, _} <- workloads do
  BenchAssert.assert_true(c, AbsPool.balanced?(pool), "pool #{pool["pool_id"]} must be balanced")
end

# Warmup (200 iterations)
for {pool, tranches, rate} <- Enum.take(workloads, 200) do
  _ = AbsPool.price(pool, tranches, rate)
end

# Timed waterfall pricing + exact reconciliation loop
t_start = :erlang.monotonic_time(:nanosecond)

latencies_ns =
  for {pool, tranches, rate} <- workloads do
    t0 = :erlang.monotonic_time(:nanosecond)
    rows = AbsPool.price(pool, tranches, rate)
    t1 = :erlang.monotonic_time(:nanosecond)

    p = pool["principal_cents"]
    principal_sum = Enum.sum(for r <- rows, do: r["principal_cents"])
    BenchAssert.assert_eq(c, principal_sum, p, "principal reconciliation #{pool["pool_id"]}")

    expected_pool_interest =
      div(Enum.sum(for r <- rows, do: r["principal_cents"] * r["coupon_bps"]), 120_000)

    interest_sum = Enum.sum(for r <- rows, do: r["monthly_interest_cents"])
    BenchAssert.assert_eq(c, interest_sum, expected_pool_interest, "interest reconciliation #{pool["pool_id"]}")

    # Verify coupon math & non-negative integer principal
    Enum.zip(rows, tranches)
    |> Enum.each(fn {r, {name, _share, spread}} ->
      BenchAssert.assert_eq(c, r["tranche"], name, "tranche name #{pool["pool_id"]}")
      BenchAssert.assert_true(c, is_integer(r["principal_cents"]) and r["principal_cents"] >= 0, "tranche principal non-neg int")
      BenchAssert.assert_true(c, is_integer(r["monthly_interest_cents"]), "tranche interest int")
      BenchAssert.assert_eq(c, r["coupon_bps"], rate + spread, "coupon_bps #{pool["pool_id"]}/#{name}")
    end)

    t1 - t0
  end

t_end = :erlang.monotonic_time(:nanosecond)

# Also verify default argument path uses NyFed.latest_bps(:sofr)
default_rows = AbsPool.price(valid_pool, valid_tranches)
explicit_rows = AbsPool.price(valid_pool, valid_tranches, NyFed.latest_bps(:sofr))
BenchAssert.assert_eq(c, default_rows, explicit_rows, "default sofr_bps uses NyFed.latest_bps(:sofr)")

# Pure pricing throughput (without assertion overhead inside timed window)
t_pure_start = :erlang.monotonic_time(:nanosecond)

pure_latencies_ns =
  for {pool, tranches, rate} <- workloads do
    t0 = :erlang.monotonic_time(:nanosecond)
    _rows = AbsPool.price(pool, tranches, rate)
    :erlang.monotonic_time(:nanosecond) - t0
  end

t_pure_end = :erlang.monotonic_time(:nanosecond)

# Compute stats
sorted_pure = Enum.sort(pure_latencies_ns)
total_pure_ns = Enum.sum(pure_latencies_ns)
wall_pure_s = (t_pure_end - t_pure_start) / 1_000_000_000.0
ops_per_sec_pure = n_runs / wall_pure_s

sorted_checked = Enum.sort(latencies_ns)
wall_checked_s = (t_end - t_start) / 1_000_000_000.0
ops_per_sec_checked = n_runs / wall_checked_s

IO.puts("=================================================================")
IO.puts("JTBD-Armstrong-07: ABS Pool x Reference Rates Benchmark")
IO.puts("=================================================================")
IO.puts("Runs (waterfall pricing):   #{n_runs}")
IO.puts("NyFed.latest_bps(:sofr):    #{sofr_bps} bps")
IO.puts("NyFed.latest_bps(:effr):    #{effr_bps} bps")
IO.puts("Total assertions passed:    #{BenchAssert.count(c)}")
IO.puts("-----------------------------------------------------------------")
IO.puts("Pure AbsPool.price/3 (timed, no per-run assertions):")
IO.puts("  Wall time:  #{:io_lib.format("~.3f", [wall_pure_s * 1000.0])} ms (sum call time: #{BenchStats.fmt_us(total_pure_ns)} us)")
IO.puts("  Throughput: #{BenchStats.fmt_rate(ops_per_sec_pure)} ops/sec")
IO.puts("  min:        #{BenchStats.fmt_us(hd(sorted_pure))} us")
IO.puts("  p50:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_pure, 50))} us")
IO.puts("  p95:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_pure, 95))} us")
IO.puts("  p99:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_pure, 99))} us")
IO.puts("  max:        #{BenchStats.fmt_us(List.last(sorted_pure))} us")
IO.puts("-----------------------------------------------------------------")
IO.puts("AbsPool.price/3 (call latency inside full reconciliation pass):")
IO.puts("  Wall time:  #{:io_lib.format("~.3f", [wall_checked_s * 1000.0])} ms (incl. assertions)")
IO.puts("  Throughput: #{BenchStats.fmt_rate(ops_per_sec_checked)} ops/sec (incl. assertions)")
IO.puts("  p50:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_checked, 50))} us")
IO.puts("  p95:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_checked, 95))} us")
IO.puts("  p99:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_checked, 99))} us")
IO.puts("=================================================================")
