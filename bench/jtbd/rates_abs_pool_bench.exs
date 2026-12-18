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

  def median(sorted) when is_list(sorted) and sorted != [] do
    n = length(sorted)
    mid = div(n, 2)
    if rem(n, 2) == 1, do: Enum.at(sorted, mid), else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2.0
  end

  def fmt_us(ns), do: :io_lib.format("~.2f", [ns / 1000.0]) |> IO.iodata_to_binary()
  def fmt_ns(ns), do: :io_lib.format("~.1f", [ns * 1.0]) |> IO.iodata_to_binary()
  def fmt_rate(ops), do: ops |> round() |> Integer.to_string()
end

defmodule IndependentOracle do
  @moduledoc """
  Independent input-only reference calculation for AbsPool.price/3.
  Never reads AbsPool.price's output maps to derive expected values.
  Uses Integer.floor_div/2 to match the documented floor(...) rule for all signs.
  """
  @denom 120_000

  def verify_price!(c, pool_id, principal_cents, tranches, rate_bps, rows) do
    BenchAssert.assert_eq(c, length(rows), length(tranches), "row count #{pool_id}")

    n = length(tranches)

    # Compute expected tranche principal allocations from raw inputs only
    {expected_items, total_alloc, total_num} =
      tranches
      |> Enum.with_index()
      |> Enum.reduce({[], 0, 0}, fn {{name, share, spread}, idx}, {acc, allocated, num_sum} ->
        amt =
          if idx == n - 1 do
            principal_cents - allocated
          else
            div(principal_cents * share, 10_000)
          end

        coupon = rate_bps + spread
        num = amt * coupon
        {[{name, amt, coupon, num} | acc], allocated + amt, num_sum + num}
      end)

    expected_items = Enum.reverse(expected_items)
    BenchAssert.assert_eq(c, total_alloc, principal_cents, "input principal allocation sum #{pool_id}")

    expected_pool_interest = Integer.floor_div(total_num, @denom)

    # Verify exact floor-rounding invariant: 0 <= total_num - floor_div * 120_000 < 120_000
    floor_rem = total_num - expected_pool_interest * @denom
    BenchAssert.assert_true(c, floor_rem >= 0 and floor_rem < @denom, "floor remainder bounds #{pool_id} (rem=#{floor_rem})")

    # Verify each non-final tranche individually against raw inputs, and final tranche gets exact remainder
    non_final_expected_interest =
      expected_items
      |> Enum.take(n - 1)
      |> Enum.reduce(0, fn {_name, _amt, _coupon, num}, s -> s + Integer.floor_div(num, @denom) end)

    Enum.zip(rows, expected_items)
    |> Enum.with_index()
    |> Enum.each(fn {{row, {exp_name, exp_amt, exp_coupon, exp_num}}, idx} ->
      BenchAssert.assert_eq(c, row["tranche"], exp_name, "tranche name #{pool_id}[#{idx}]")
      BenchAssert.assert_true(c, is_integer(row["principal_cents"]) and row["principal_cents"] >= 0, "tranche principal non-neg int #{pool_id}[#{idx}]")
      BenchAssert.assert_eq(c, row["principal_cents"], exp_amt, "tranche principal #{pool_id}/#{exp_name}")
      BenchAssert.assert_eq(c, row["coupon_bps"], exp_coupon, "coupon_bps #{pool_id}/#{exp_name}")
      BenchAssert.assert_true(c, is_integer(row["monthly_interest_cents"]), "tranche interest int #{pool_id}[#{idx}]")

      exp_interest =
        if idx == n - 1 do
          expected_pool_interest - non_final_expected_interest
        else
          Integer.floor_div(exp_num, @denom)
        end

      BenchAssert.assert_eq(c, row["monthly_interest_cents"], exp_interest, "tranche interest #{pool_id}/#{exp_name}")
    end)

    # Also verify total principal & total interest against input-derived totals
    BenchAssert.assert_eq(c, Enum.sum(for r <- rows, do: r["principal_cents"]), principal_cents, "principal reconciliation #{pool_id}")
    BenchAssert.assert_eq(c, Enum.sum(for r <- rows, do: r["monthly_interest_cents"]), expected_pool_interest, "interest reconciliation #{pool_id}")
  end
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

for {label, rates_map, exp_type, exp_latest_bps} <- [
      {:sofr, sofr_rates, "SOFR", sofr_bps},
      {:effr, effr_rates, "EFFR", effr_bps}
    ] do
  rows = rates_map["refRates"]
  BenchAssert.assert_true(c, is_list(rows) and length(rows) == 4, "ref_rates(#{inspect(label)}) shape")
  dates = Enum.map(rows, & &1["effectiveDate"])
  BenchAssert.assert_eq(c, dates, Enum.sort(dates, :desc), "ref_rates(#{inspect(label)}) descending effectiveDate order")
  BenchAssert.assert_true(c, length(Enum.uniq(dates)) == 4, "ref_rates(#{inspect(label)}) unique dates")
  BenchAssert.assert_eq(c, round(hd(rows)["percentRate"] * 100), exp_latest_bps, "ref_rates(#{inspect(label)}) latest matches latest_bps")

  for r <- rows do
    BenchAssert.assert_eq(c, r["type"], exp_type, "ref_rates(#{inspect(label)}) type")
    BenchAssert.assert_true(
      c,
      r["percentPercentile1"] < r["percentRate"] and r["percentRate"] < r["percentPercentile99"],
      "ref_rates(#{inspect(label)}) percentile ordering"
    )
  end
end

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

# Float / nil / negative / non-map / struct principal
for {label, bad_pool} <- [
      {"float principal 100.5", %{"principal_cents" => 100.5}},
      {"float principal 1000.0", %{"principal_cents" => 1_000.0}},
      {"neg zero principal -0.0", %{"principal_cents" => -0.0}},
      {"nil principal", %{"principal_cents" => nil}},
      {"missing principal", %{}},
      {"struct pool Date", Date.utc_today()},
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
for bad_sofr <- [430.5, 430.0, -0.0, "430", nil, :sofr] do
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
      {"neg zero share", [{"A", -0.0, 100}, {"B", 10_000, 200}]},
      {"float spread", [{"A", 5_000, 100.5}, {"B", 5_000, 200}]},
      {"whole float spread 100.0", [{"A", 5_000, 100.0}, {"B", 5_000, 200}]},
      {"neg zero spread", [{"A", 5_000, -0.0}, {"B", 5_000, 200}]},
      {"improper tranche list", [{"A", 10_000, 100} | :bad]},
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
BenchAssert.assert_true(c, not AbsPool.balanced?(%{"principal_cents" => -10, "receivables" => [%{"principal_cents" => -10}]}), "negative pool principal balanced? false")
BenchAssert.assert_true(c, not AbsPool.balanced?(%{"principal_cents" => 100, "receivables" => [%{"principal_cents" => 150}, %{"principal_cents" => -50}]}), "negative receivable balanced? false")
BenchAssert.assert_true(c, not AbsPool.balanced?(%{"principal_cents" => 100, "receivables" => [Date.utc_today()]}), "struct receivable balanced? false")
BenchAssert.assert_true(c, not AbsPool.balanced?(%{"principal_cents" => 100, "receivables" => [%{"principal_cents" => 100} | :bad]}), "improper receivables list balanced? false")
BenchAssert.assert_true(c, not AbsPool.balanced?(nil), "nil balanced? false")

# ---------------------------------------------------------------------------
# 2b. Adversarial edge-case verification (independent oracle)
# ---------------------------------------------------------------------------
# Edge 1: principal = 1 cent across 5 equal tranches
one_cent_pool = AbsPool.pool("ONE-CENT", 1, 5)
BenchAssert.assert_true(c, AbsPool.balanced?(one_cent_pool), "1-cent 5-receivable pool is balanced")
BenchAssert.assert_eq(c, Enum.map(one_cent_pool["receivables"], & &1["principal_cents"]), [1, 0, 0, 0, 0], "1-cent 5-receivable split")
one_cent_tranches = [{"A1", 2_000, 100}, {"A2", 2_000, 150}, {"A3", 2_000, 200}, {"A4", 2_000, 250}, {"EQ", 2_000, 300}]
one_cent_rows = AbsPool.price(one_cent_pool, one_cent_tranches, sofr_bps)
IndependentOracle.verify_price!(c, "ONE-CENT", 1, one_cent_tranches, sofr_bps, one_cent_rows)
BenchAssert.assert_eq(c, Enum.map(one_cent_rows, & &1["principal_cents"]), [0, 0, 0, 0, 1], "1-cent goes entirely to final tranche")

# Edge 2: extreme spreads & negative coupons (exposes div/2 vs Integer.floor_div/2)
neg_coupon_pool = %{"principal_cents" => 100}
neg_coupon_tranches = [{"A", 5_000, -431}, {"B", 5_000, 100}]
neg_coupon_rows = AbsPool.price(neg_coupon_pool, neg_coupon_tranches, 430)
IndependentOracle.verify_price!(c, "NEG-COUPON-1", 100, neg_coupon_tranches, 430, neg_coupon_rows)
# First tranche has amt*coupon = 50 * (-1) = -50; floor(-50 / 120_000) == -1 (NOT div == 0)
BenchAssert.assert_eq(c, hd(neg_coupon_rows)["monthly_interest_cents"], -1, "floor(-50/120000) must be -1 for negative coupon")

all_neg_tranches = [{"A", 5_000, -500}, {"B", 5_000, -500}]
all_neg_rows = AbsPool.price(neg_coupon_pool, all_neg_tranches, 430)
IndependentOracle.verify_price!(c, "ALL-NEG-COUPON", 100, all_neg_tranches, 430, all_neg_rows)
BenchAssert.assert_eq(c, Enum.map(all_neg_rows, & &1["monthly_interest_cents"]), [-1, 0], "all-neg floor split sums to pool floor(-7000/120000) == -1")

mixed_neg_tranches = [{"A", 3_333, -431}, {"B", 3_333, -431}, {"C", 3_334, 100}]
mixed_neg_rows = AbsPool.price(neg_coupon_pool, mixed_neg_tranches, 430)
IndependentOracle.verify_price!(c, "MIXED-NEG-REMAINDER", 100, mixed_neg_tranches, 430, mixed_neg_rows)
BenchAssert.assert_eq(c, Enum.map(mixed_neg_rows, & &1["monthly_interest_cents"]), [-1, -1, 2], "mixed-neg floor_div shifts +2 remainder to final tranche")

# Term-ordering check: last tranche gets principal & interest remainders
perm_fwd = AbsPool.price(%{"principal_cents" => 100}, mixed_neg_tranches, 430)
perm_rev = AbsPool.price(%{"principal_cents" => 100}, Enum.reverse(mixed_neg_tranches), 430)
BenchAssert.assert_eq(c, Enum.sum(for r <- perm_fwd, do: r["principal_cents"]), Enum.sum(for r <- perm_rev, do: r["principal_cents"]), "total principal invariant under tranche permutation")
BenchAssert.assert_eq(c, List.last(perm_fwd)["monthly_interest_cents"], 2, "forward ordering gives +2 remainder to C")
BenchAssert.assert_eq(c, List.last(perm_rev)["monthly_interest_cents"], 1, "reversed ordering gives +1 remainder to A")

extreme_spread_tranches = [{"A", 4_000, -10_000}, {"B", 4_000, 100_000}, {"C", 2_000, -430}]
extreme_spread_rows = AbsPool.price(valid_pool, extreme_spread_tranches, 430)
IndependentOracle.verify_price!(c, "EXTREME-SPREAD", valid_pool["principal_cents"], extreme_spread_tranches, 430, extreme_spread_rows)

huge_signed_tranches = [{"A", 5_000, Integer.pow(10, 50)}, {"B", 5_000, -Integer.pow(10, 50)}]
huge_signed_rows = AbsPool.price(valid_pool, huge_signed_tranches, 430)
IndependentOracle.verify_price!(c, "HUGE-SIGNED-SPREAD", valid_pool["principal_cents"], huge_signed_tranches, 430, huge_signed_rows)

neg_sofr_rows = AbsPool.price(valid_pool, valid_tranches, -500)
IndependentOracle.verify_price!(c, "NEG-SOFR", valid_pool["principal_cents"], valid_tranches, -500, neg_sofr_rows)

# Edge 3: duplicate tranche names (currently accepted as distinct positional rows)
dup_tranches = [{"AAA", 5_000, 100}, {"AAA", 5_000, 200}]
dup_rows = AbsPool.price(%{"principal_cents" => 1_000}, dup_tranches, 430)
IndependentOracle.verify_price!(c, "DUP-NAMES", 1_000, dup_tranches, 430, dup_rows)

# Edge 4: huge institutional pools (arbitrary-precision integer math, $100T and 10^20 cents)
for {label, huge_p} <- [{"HUGE-100T", 10_000_000_000_000_000}, {"HUGE-1E20", 100_000_000_000_000_000_000}] do
  huge_tranches = [{"AAA", 7_000, 110}, {"BBB", 2_000, 240}, {"EQ", 1_000, 600}]
  huge_rows = AbsPool.price(%{"principal_cents" => huge_p}, huge_tranches, sofr_bps)
  IndependentOracle.verify_price!(c, label, huge_p, huge_tranches, sofr_bps, huge_rows)
end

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
    sched_idx = rem(i, length(tranche_schedules))
    rate_idx = rem(div(i, length(tranche_schedules)), length(rates))
    tranches = Enum.at(tranche_schedules, sched_idx)
    rate = Enum.at(rates, rate_idx)
    {pool, tranches, rate}
  end

# Verify all 36 (schedule, rate) pairs are exercised (no co-periodicity blind spot)
covered_pairs =
  for i <- 0..(n_runs - 1), into: MapSet.new() do
    {rem(i, length(tranche_schedules)), rem(div(i, length(tranche_schedules)), length(rates))}
  end

BenchAssert.assert_eq(
  c,
  MapSet.size(covered_pairs),
  length(tranche_schedules) * length(rates),
  "workload must cover full (schedule x rate) cartesian grid"
)

# Verify pool balancing for all positive pools before timing
for {pool, _, _} <- workloads do
  BenchAssert.assert_true(c, AbsPool.balanced?(pool), "pool #{pool["pool_id"]} must be balanced")
end

# Warmup (200 iterations)
for {pool, tranches, rate} <- Enum.take(workloads, 200) do
  _ = AbsPool.price(pool, tranches, rate)
end

# Timed waterfall pricing + independent input-only reconciliation loop
t_start = :erlang.monotonic_time(:nanosecond)

checked_latencies_ns =
  for {pool, tranches, rate} <- workloads do
    t0 = :erlang.monotonic_time(:nanosecond)
    rows = AbsPool.price(pool, tranches, rate)
    t1 = :erlang.monotonic_time(:nanosecond)

    IndependentOracle.verify_price!(c, pool["pool_id"], pool["principal_cents"], tranches, rate, rows)

    t1 - t0
  end

t_end = :erlang.monotonic_time(:nanosecond)

# Also verify default argument path uses NyFed.latest_bps(:sofr)
default_rows = AbsPool.price(valid_pool, valid_tranches)
explicit_rows = AbsPool.price(valid_pool, valid_tranches, NyFed.latest_bps(:sofr))
BenchAssert.assert_eq(c, default_rows, explicit_rows, "default sofr_bps uses NyFed.latest_bps(:sofr)")

# Measure monotonic clock overhead & minimum positive tick
clock_probes =
  for _ <- 1..1_000 do
    t0 = :erlang.monotonic_time(:nanosecond)
    :erlang.monotonic_time(:nanosecond) - t0
  end

clock_overhead_ns = clock_probes |> Enum.sort() |> BenchStats.median()
min_pos_tick_ns = clock_probes |> Enum.filter(&(&1 > 0)) |> Enum.min()

# Batch-timed pure pricing throughput (NO per-call clock reads, NO list allocation inside timed region)
n_batches = 20

batch_ops_per_sec =
  for _ <- 1..n_batches do
    t0 = :erlang.monotonic_time(:nanosecond)
    Enum.each(workloads, fn {pool, tranches, rate} -> AbsPool.price(pool, tranches, rate) end)
    elapsed_ns = :erlang.monotonic_time(:nanosecond) - t0
    BenchAssert.assert_true(c, elapsed_ns > 0, "batch elapsed_ns must be > 0")
    n_runs / (elapsed_ns / 1_000_000_000.0)
  end

sorted_batch_ops = Enum.sort(batch_ops_per_sec)
median_batch_ops = BenchStats.median(sorted_batch_ops)
mean_ns_per_call = 1_000_000_000.0 / median_batch_ops

# Single-call sampled latency (explicitly labeled as INCLUDING per-call timer overhead)
pure_latencies_ns =
  for {pool, tranches, rate} <- workloads do
    t0 = :erlang.monotonic_time(:nanosecond)
    _rows = AbsPool.price(pool, tranches, rate)
    :erlang.monotonic_time(:nanosecond) - t0
  end

sorted_pure = Enum.sort(pure_latencies_ns)
sorted_checked = Enum.sort(checked_latencies_ns)
wall_checked_s = (t_end - t_start) / 1_000_000_000.0
ops_per_sec_checked = n_runs / wall_checked_s

IO.puts("=================================================================")
IO.puts("JTBD-Armstrong-07: ABS Pool x Reference Rates Benchmark")
IO.puts("=================================================================")
IO.puts("Runs (waterfall pricing):   #{n_runs} (batch: #{n_batches}x#{n_runs} = #{n_batches * n_runs} calls)")
IO.puts("NyFed.latest_bps(:sofr):    #{sofr_bps} bps")
IO.puts("NyFed.latest_bps(:effr):    #{effr_bps} bps")
IO.puts("Total assertions passed:    #{BenchAssert.count(c)}")
IO.puts("Timer probe (back-to-back): median #{BenchStats.fmt_ns(clock_overhead_ns)} ns, min positive tick #{min_pos_tick_ns} ns")
IO.puts("-----------------------------------------------------------------")
IO.puts("Batch-timed pure AbsPool.price/3 (no per-call timer, no list build):")
IO.puts("  Median throughput: #{BenchStats.fmt_rate(median_batch_ops)} ops/sec (#{BenchStats.fmt_ns(mean_ns_per_call)} ns/call)")
IO.puts("  Min batch ops/sec: #{BenchStats.fmt_rate(hd(sorted_batch_ops))} ops/sec")
IO.puts("  Max batch ops/sec: #{BenchStats.fmt_rate(List.last(sorted_batch_ops))} ops/sec")
IO.puts("-----------------------------------------------------------------")
IO.puts("Single-call sampled latency (INCLUDES ~#{BenchStats.fmt_ns(clock_overhead_ns)} ns timer overhead):")
IO.puts("  min:        #{BenchStats.fmt_us(hd(sorted_pure))} us")
IO.puts("  p50:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_pure, 50))} us")
IO.puts("  p95:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_pure, 95))} us")
IO.puts("  p99:        #{BenchStats.fmt_us(BenchStats.percentile(sorted_pure, 99))} us")
IO.puts("  max:        #{BenchStats.fmt_us(List.last(sorted_pure))} us")
IO.puts("-----------------------------------------------------------------")
IO.puts("Full reconciliation pass (incl. IndependentOracle assertions):")
IO.puts("  Wall time:  #{:io_lib.format("~.3f", [wall_checked_s * 1000.0])} ms")
IO.puts("  Throughput: #{BenchStats.fmt_rate(ops_per_sec_checked)} ops/sec")
IO.puts("  Inner price/3 call (incl. timer overhead): p50 #{BenchStats.fmt_us(BenchStats.percentile(sorted_checked, 50))} us, p95 #{BenchStats.fmt_us(BenchStats.percentile(sorted_checked, 95))} us, p99 #{BenchStats.fmt_us(BenchStats.percentile(sorted_checked, 99))} us")
IO.puts("Note: duplicate tranche names are currently accepted by AbsPool.price/3 as positional rows.")
IO.puts("=================================================================")
