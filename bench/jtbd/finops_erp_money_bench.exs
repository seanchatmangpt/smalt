# JTBD-Armstrong-04: FinOps Avoided-Spend x ERP Money Exact-Integer Benchmark
#
# Self-contained benchmark compiling Smalt.FinOps.Calculator and Smalt.Erp.Money
# directly via Code.compile_file. Run with:
#
#   elixir /Users/sac/smalt/bench/jtbd/finops_erp_money_bench.exs
#
# Design notes (post Lie-Hunter-04 audit):
# - Correctness verification uses independently hardcoded reference values
#   (never calling Calculator.retail_tariffs/0 or mirroring its formula).
# - Correctness assertions run ONCE in a dedicated verification phase so
#   TOTAL ASSERTIONS reflects distinct checks, not repeated loop hits.
# - Throughput (ops/sec) uses a clean outer bracket (no per-iteration
#   monotonic_time, no list consing, no Process.put inside the loop).
# - Latency percentiles (p50/p95/p99) run in a separate sampled pass with
#   nearest-rank indexing; empty-loop overhead is printed for honesty.

root = Path.expand("../..", __DIR__)
Code.compile_file(Path.join(root, "lib/smalt/fin_ops/calculator.ex"))
Code.compile_file(Path.join(root, "lib/smalt/erp/money.ex"))

defmodule FinOpsErpMoneyBench do
  alias Smalt.Erp.Money
  alias Smalt.FinOps.Calculator

  @resource_types [
    :resource_group,
    :storage_account,
    :key_vault,
    :cosmos_serverless,
    :eventhub_standard,
    :servicebus_standard
  ]

  @regions [:eastus, :westus2, :northeurope, :southeastasia]

  # Independently hand-computed reference grid for qty=1, hours=1 (cents).
  # Tariffs:
  #   resource_group:      $0/mo,    $0/hr,    $0/unit
  #   storage_account:     $0.02/mo, $0/hr,    $0.05/unit  (1h = 5.0027397...c)
  #   key_vault:           $0/mo,    $0/hr,    $0.03/unit  (1h = 3.00c)
  #   cosmos_serverless:   $0.25/mo, $0/hr,    $0.25/unit  (1h = 25.0342466...c)
  #   eventhub_standard:   $0/mo,    $0.03/hr, $0/unit     (1h = 3.00c)
  #   servicebus_standard: $0/mo,    $0.05/hr, $0/unit     (1h = 5.00c)
  # Region multipliers: eastus=1.00, westus2=1.08, northeurope=1.10, southeastasia=1.16
  @expected_grid_1u_1h [
    {:resource_group, :eastus, 0},
    {:resource_group, :westus2, 0},
    {:resource_group, :northeurope, 0},
    {:resource_group, :southeastasia, 0},
    {:storage_account, :eastus, 5},
    {:storage_account, :westus2, 5},
    {:storage_account, :northeurope, 6},
    {:storage_account, :southeastasia, 6},
    {:key_vault, :eastus, 3},
    {:key_vault, :westus2, 3},
    {:key_vault, :northeurope, 3},
    {:key_vault, :southeastasia, 3},
    {:cosmos_serverless, :eastus, 25},
    {:cosmos_serverless, :westus2, 27},
    {:cosmos_serverless, :northeurope, 28},
    {:cosmos_serverless, :southeastasia, 29},
    {:eventhub_standard, :eastus, 3},
    {:eventhub_standard, :westus2, 3},
    {:eventhub_standard, :northeurope, 3},
    {:eventhub_standard, :southeastasia, 3},
    {:servicebus_standard, :eastus, 5},
    {:servicebus_standard, :westus2, 5},
    {:servicebus_standard, :northeurope, 6},
    {:servicebus_standard, :southeastasia, 6}
  ]

  @expected_eastus_1u_1h %{
    resource_group: 0,
    storage_account: 5,
    key_vault: 3,
    cosmos_serverless: 25,
    eventhub_standard: 3,
    servicebus_standard: 5
  }

  defp assert!(true, _msg) do
    Process.put(:assert_count, (Process.get(:assert_count) || 0) + 1)
    :ok
  end

  defp assert!(false, msg) do
    raise "ASSERTION FAILED: #{msg}"
  end

  defp assert_eq!(actual, expected, msg) do
    assert!(
      actual === expected,
      "#{msg} — expected #{inspect(expected)}, got #{inspect(actual)}"
    )
  end

  # Nearest-rank percentile on a non-empty sorted list.
  defp percentile(sorted, n, pct) do
    idx = max(0, div(n * pct + 99, 100) - 1)
    Enum.at(sorted, idx) / 1_000.0
  end

  defp run_loop(0, _i, _fun), do: :ok

  defp run_loop(remaining, i, fun) do
    fun.(i)
    run_loop(remaining - 1, i + 1, fun)
  end

  defp measure(name, warmup, iterations, fun) do
    # Warmup
    run_loop(warmup, 0, fun)

    # Pass 1: clean throughput measurement (single outer bracket, no per-call timing/consing)
    t0 = :erlang.monotonic_time(:nanosecond)
    run_loop(iterations, 0, fun)
    total_ns = :erlang.monotonic_time(:nanosecond) - t0
    ops_sec = iterations / (max(total_ns, 1) / 1_000_000_000.0)

    # Pass 2: per-call latency distribution (separate from throughput)
    samples_ns =
      for i <- 0..(iterations - 1) do
        s0 = :erlang.monotonic_time(:nanosecond)
        fun.(i)
        :erlang.monotonic_time(:nanosecond) - s0
      end

    sorted = Enum.sort(samples_ns)
    n = length(sorted)

    %{
      name: name,
      iterations: iterations,
      total_ms: total_ns / 1_000_000.0,
      ops_sec: ops_sec,
      p50_us: percentile(sorted, n, 50),
      p95_us: percentile(sorted, n, 95),
      p99_us: percentile(sorted, n, 99)
    }
  end

  defp print_row(r) do
    IO.puts(
      :io_lib.format(
        "  ~-38s  ~7B  ~12.1f  ~8.3f  ~8.3f  ~8.3f",
        [r.name, r.iterations, r.ops_sec, r.p50_us, r.p95_us, r.p99_us]
      )
    )
  end

  def run do
    Process.put(:assert_count, 0)

    IO.puts("====================================================================================")
    IO.puts("JTBD-Armstrong-04: FinOps Avoided-Spend x ERP Money Exact-Integer Benchmark")
    IO.puts("Elixir #{System.version()} | OTP #{System.otp_release()} | native_unit=#{:erlang.convert_time_unit(1, :second, :native)}/s")
    IO.puts("====================================================================================")

    # ==================================================================
    # Phase 1: Independent Correctness & Edge-Case Verification
    # ==================================================================

    # 1a. All 24 (resource_type x region) cells against hardcoded table
    for {rt, region, exp} <- @expected_grid_1u_1h do
      assert_eq!(
        Calculator.avoided_tariff_cents(rt, 1, region: region, hours: 1),
        {:ok, exp},
        "grid 1u 1h #{rt}/#{region}"
      )
    end

    # 1b. Bang variant eastus baseline
    for {rt, exp} <- @expected_eastus_1u_1h do
      assert_eq!(
        Calculator.avoided_tariff_cents!(rt, 1),
        exp,
        "avoided_tariff_cents! #{rt} eastus 1u 1h"
      )
    end

    # 1c. Multi-unit, multi-hour independent checks across all 4 regions
    # storage_account: 730h = 2c/mo + 5c/unit = 7c exact/unit; x3 = 21c * mult
    assert_eq!(Calculator.avoided_tariff_cents(:storage_account, 3, region: :eastus, hours: 730), {:ok, 21}, "storage 3u 730h eastus")
    assert_eq!(Calculator.avoided_tariff_cents(:storage_account, 3, region: :westus2, hours: 730), {:ok, 23}, "storage 3u 730h westus2 (22.68)")
    assert_eq!(Calculator.avoided_tariff_cents(:storage_account, 3, region: :northeurope, hours: 730), {:ok, 23}, "storage 3u 730h northeurope (23.10)")
    assert_eq!(Calculator.avoided_tariff_cents(:storage_account, 3, region: :southeastasia, hours: 730), {:ok, 24}, "storage 3u 730h southeastasia (24.36)")

    # 1d. avoided_spend_cents/2 manifests (hardcoded expected values)
    manifests =
      {
        {[%{type: :resource_group, count: 2}], [cycles: 1, durations_ms: 3_600_000], 0},
        {[%{type: :storage_account, count: 3}], [cycles: 1, durations_ms: 0], 15},
        {[%{type: :key_vault, count: 4}], [cycles: 2, durations_ms: 3_600_000], 24},
        {[%{type: :eventhub_standard, count: 2}, %{type: :servicebus_standard, count: 1}],
         [cycles: 1, durations_ms: 3_600_000], 11},
        {[
           %{type: :resource_group, count: 1},
           %{type: :storage_account, count: 1},
           %{type: :key_vault, count: 1},
           %{type: :cosmos_serverless, count: 1},
           %{type: :eventhub_standard, count: 1},
           %{type: :servicebus_standard, count: 1}
         ], [cycles: 1, durations_ms: 3_600_000], 41},
        {[%{type: :cosmos_serverless, count: 1}, %{type: :storage_account, count: 1}],
         [cycles: 1, durations_ms: 730 * 3_600_000], 57}
      }

    for idx <- 0..(tuple_size(manifests) - 1) do
      {resources, opts, exp} = elem(manifests, idx)
      assert_eq!(Calculator.avoided_spend_cents(resources, opts), {:ok, exp}, "spend manifest idx=#{idx}")
    end

    # 1e. Equivalence: avoided_spend_cents == avoided_tariff_cents (eastus)
    for rt <- @resource_types, hours <- [0, 1, 24, 730] do
      {:ok, t_cents} = Calculator.avoided_tariff_cents(rt, 3, region: :eastus, hours: hours)

      {:ok, s_cents} =
        Calculator.avoided_spend_cents([%{type: rt, count: 3}],
          cycles: 1,
          durations_ms: hours * 3_600_000
        )

      assert_eq!(s_cents, t_cents, "equivalence #{rt} hours=#{hours}")
    end

    # 1f. Half-up rounding boundaries (exact .5 vs .5 - epsilon)
    boundary_cases =
      {
        # servicebus_standard ($0.05/hr) * northeurope (1.10) * 1h = 5.5c exact -> 6
        {:tariff, :servicebus_standard, 1, [region: :northeurope, hours: 1], 6},
        # servicebus_standard ($0.05/hr) * northeurope (1.10) * 3h = 16.5c exact -> 17
        {:tariff, :servicebus_standard, 1, [region: :northeurope, hours: 3], 17},
        # servicebus_standard ($0.05/hr) * westus2 (1.08) * 1h = 5.4c -> 5
        {:tariff, :servicebus_standard, 1, [region: :westus2, hours: 1], 5},
        # cosmos_serverless ($0.25/mo + $0.25/GB) * westus2 (1.08) * 365h = 37.5 * 1.08 = 40.5c exact -> 41
        {:tariff, :cosmos_serverless, 1, [region: :westus2, hours: 365], 41},
        # eventhub_standard ($0.03/hr) * northeurope (1.10) * 1h = 3.3c -> 3
        {:tariff, :eventhub_standard, 1, [region: :northeurope, hours: 1], 3},
        # servicebus_standard in avoided_spend_cents: 0.1h (360_000 ms) = 0.5c exact -> 1
        {:spend, [%{type: :servicebus_standard, count: 1}], [cycles: 1, durations_ms: 360_000], 1},
        # servicebus_standard: 359_999 ms (< 0.5c) -> 0
        {:spend, [%{type: :servicebus_standard, count: 1}], [cycles: 1, durations_ms: 359_999], 0},
        # servicebus_standard: 0.3h (1_080_000 ms) = 1.5c exact -> 2
        {:spend, [%{type: :servicebus_standard, count: 1}], [cycles: 1, durations_ms: 1_080_000], 2},
        # servicebus_standard: 1_079_999 ms (< 1.5c) -> 1
        {:spend, [%{type: :servicebus_standard, count: 1}], [cycles: 1, durations_ms: 1_079_999], 1},
        # cosmos_serverless: 365h exact (12.5c + 25c = 37.5c exact -> 38)
        {:spend, [%{type: :cosmos_serverless, count: 1}],
         [cycles: 1, durations_ms: 365 * 3_600_000], 38},
        # cosmos_serverless: 365h - 1ms (< 37.5c) -> 37
        {:spend, [%{type: :cosmos_serverless, count: 1}],
         [cycles: 1, durations_ms: 365 * 3_600_000 - 1], 37}
      }

    for idx <- 0..(tuple_size(boundary_cases) - 1) do
      case elem(boundary_cases, idx) do
        {:tariff, rt, qty, opts, exp} ->
          assert_eq!(Calculator.avoided_tariff_cents(rt, qty, opts), {:ok, exp}, "half-up tariff #{idx}")

        {:spend, res, opts, exp} ->
          assert_eq!(Calculator.avoided_spend_cents(res, opts), {:ok, exp}, "half-up spend #{idx}")
      end
    end

    # 1g. Bignum / huge-quantity exactness (where IEEE-754 float64 silently loses bits)
    huge_q = 1_000_000_000_000_000_001
    assert_eq!(
      Calculator.avoided_tariff_cents(:key_vault, huge_q, region: :eastus, hours: 1),
      {:ok, 3 * huge_q},
      "bignum key_vault 10^18+1 exact"
    )

    big40 = Integer.pow(10, 40)
    assert_eq!(
      Calculator.avoided_tariff_cents(:servicebus_standard, big40, region: :eastus, hours: big40),
      {:ok, 5 * big40 * big40},
      "bignum servicebus 10^40 * 10^40 exact"
    )

    assert_eq!(
      Calculator.avoided_spend_cents([%{type: :key_vault, count: big40}], cycles: 7, durations_ms: 0),
      {:ok, 21 * big40},
      "bignum spend key_vault 10^40 * 7 cycles exact"
    )

    # 1h. Money.to_cents/1 + fmt/1 round-trip & edge cases
    money_samples =
      {
        {"0.00", 0, "0.00"},
        {"0", 0, "0.00"},
        {"12.34", 1234, "12.34"},
        {"-12.34", -1234, "-12.34"},
        {"100", 10_000, "100.00"},
        {"100.5", 10_050, "100.50"},
        {"  42.09  ", 4209, "42.09"},
        {"0.05", 5, "0.05"},
        {"-0.01", -1, "-0.01"},
        {"999999.99", 99_999_999, "999999.99"}
      }

    for idx <- 0..(tuple_size(money_samples) - 1) do
      {input, exp_cents, exp_fmt} = elem(money_samples, idx)
      assert_eq!(Money.to_cents(input), {:ok, exp_cents}, "to_cents #{inspect(input)}")
      formatted = Money.fmt(exp_cents)
      assert_eq!(formatted, exp_fmt, "fmt #{exp_cents}")
      assert_eq!(Money.to_cents(formatted), {:ok, exp_cents}, "round-trip #{inspect(formatted)}")
    end

    # Integer & nil inputs
    assert_eq!(Money.to_cents(nil), {:ok, 0}, "to_cents(nil)")
    assert_eq!(Money.to_cents(0), {:ok, 0}, "to_cents(0)")
    assert_eq!(Money.to_cents(42), {:ok, 4200}, "to_cents(42)")
    assert_eq!(Money.to_cents(-7), {:ok, -700}, "to_cents(-7)")

    # Trailing whitespace/newlines (documents actual String.trim/1 contract)
    for ws_input <- ["12.50\n", "12.50\r\n", "\t12.50\n", " 12.50\n\n"] do
      assert_eq!(Money.to_cents(ws_input), {:ok, 1250}, "trimmed ws #{inspect(ws_input)}")
    end

    # Cross-product: avoided_tariff_cents -> Money.fmt -> Money.to_cents
    for rt <- @resource_types, region <- @regions do
      {:ok, cents} = Calculator.avoided_tariff_cents(rt, 17, region: region, hours: 73)
      s = Money.fmt(cents)
      assert_eq!(Money.to_cents(s), {:ok, cents}, "cross-product #{rt}/#{region} fmt=#{s}")
    end

    # Negative zero & 64-byte cap + round-trip at 64 digits
    s64 = String.duplicate("9", 64)
    s65 = String.duplicate("9", 65)
    s64_ws = "  " <> s64 <> "  "
    exp_s64 = String.to_integer(s64) * 100

    assert_eq!(Money.to_cents("-0"), {:ok, 0}, "neg zero int")
    assert_eq!(Money.to_cents("-0.0"), {:ok, 0}, "neg zero .0")
    assert_eq!(Money.to_cents("-0.00"), {:ok, 0}, "neg zero .00")
    assert_eq!(Money.to_cents("  -0.00  "), {:ok, 0}, "neg zero ws")
    assert_eq!(Money.fmt(0), "0.00", "fmt zero")
    assert_eq!(Money.to_cents(s64), {:ok, exp_s64}, "64B exact ok")
    assert_eq!(Money.fmt(exp_s64), s64 <> ".00", "64B fmt round-trip")
    assert_eq!(Money.to_cents(s65), {:error, :bad_amount}, "65B refused")
    assert_eq!(Money.to_cents(s64_ws), {:ok, exp_s64}, "64B trimmed ok")
    # Impl-02: raw byte_size cap (128B) checked BEFORE String.trim/1 (O(1) DoS guard)
    pad128 = String.duplicate(" ", 62) <> "1.00" <> String.duplicate(" ", 62)
    pad129 = String.duplicate(" ", 63) <> "1.00" <> String.duplicate(" ", 62)
    huge_ws = String.duplicate(" ", 1_000_000) <> "1.00"

    assert_eq!(byte_size(pad128), 128, "pad128 fixture size")
    assert_eq!(byte_size(pad129), 129, "pad129 fixture size")
    assert_eq!(Money.to_cents(pad128), {:ok, 100}, "128B padded valid input ok")
    assert_eq!(Money.to_cents(pad129), {:error, :bad_amount}, "129B padded input refused")

    t_ws0 = :erlang.monotonic_time(:nanosecond)
    huge_ws_res = Money.to_cents(huge_ws)
    huge_ws_ns = :erlang.monotonic_time(:nanosecond) - t_ws0
    assert_eq!(huge_ws_res, {:error, :bad_amount}, "1MB leading spaces refused pre-trim")
    assert!(huge_ws_ns < 1_000_000, "1MB leading spaces rejected in <1ms (got #{huge_ws_ns}ns)")

    # Malformed strings & bad types (leading +, trailing dot, leading dot, 3 decimals, etc.)
    for bad <- [
          "",
          :atom,
          [],
          "abc",
          "+1.00",
          "+12.50",
          "+0",
          "1e2",
          "$1.00",
          "1.234",
          "12.505",
          "-1.234",
          "1.",
          "12.",
          ".50",
          "12 34",
          "--1"
        ] do
      assert_eq!(Money.to_cents(bad), {:error, :bad_amount}, "bad amount #{inspect(bad)}")
    end

    # Float refusal (:binary_float_forbidden) across both modules
    assert_eq!(Money.to_cents(1.5), {:error, :binary_float_forbidden}, "money 1.5")
    assert_eq!(Money.to_cents(0.0), {:error, :binary_float_forbidden}, "money 0.0")
    assert_eq!(Money.to_cents(-0.0), {:error, :binary_float_forbidden}, "money -0.0")
    assert_eq!(Calculator.avoided_tariff_cents(:key_vault, 1.0), {:error, :binary_float_forbidden}, "tariff float qty")
    assert_eq!(Calculator.avoided_tariff_cents(:key_vault, 1, hours: 1.5), {:error, :binary_float_forbidden}, "tariff float hours")
    assert_eq!(Calculator.avoided_spend_cents([%{type: :key_vault, count: 1.0}]), {:error, :binary_float_forbidden}, "spend float count")
    assert_eq!(Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], cycles: 1.0), {:error, :binary_float_forbidden}, "spend float cycles")
    assert_eq!(Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], durations_ms: 1.0), {:error, :binary_float_forbidden}, "spend float durations_ms")

    # Negative & unknown input refusal
    assert_eq!(Calculator.avoided_tariff_cents(:key_vault, -1), {:error, :invalid_quantity}, "neg qty")
    assert_eq!(Calculator.avoided_tariff_cents(:key_vault, "1"), {:error, :invalid_quantity}, "str qty")
    assert_eq!(Calculator.avoided_tariff_cents(:key_vault, 1, hours: -1), {:error, :invalid_hours}, "neg hours")
    assert_eq!(Calculator.avoided_tariff_cents(:key_vault, 1, hours: "1"), {:error, :invalid_hours}, "str hours")
    assert_eq!(Calculator.avoided_tariff_cents(:bogus, 1), {:error, :unknown_resource}, "unknown resource")
    assert_eq!(Calculator.avoided_tariff_cents(:key_vault, 1, region: :mars), {:error, :unknown_region}, "unknown region")
    assert_eq!(Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], cycles: -1), {:error, :invalid_cycles}, "neg cycles")
    assert_eq!(Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], durations_ms: -1), {:error, :invalid_durations_ms}, "neg durations_ms")
    assert_eq!(Calculator.avoided_spend_cents([%{type: :key_vault, count: -1}]), {:error, :invalid_count}, "neg count")
    assert_eq!(Calculator.avoided_spend_cents([%{type: :bogus, count: 1}]), {:error, :unknown_resource}, "spend unknown resource")

    # Bang variant raises ArgumentError on invalid input
    raised =
      try do
        Calculator.avoided_tariff_cents!(:bogus, 1)
        false
      rescue
        ArgumentError -> true
      end

    assert!(raised, "avoided_tariff_cents! raises ArgumentError on unknown resource")

    assert_count = Process.get(:assert_count)

    # ==================================================================
    # Phase 2: Clean Timing Benchmarks (no Process.put inside loop)
    # ==================================================================
    grid = List.to_tuple(@expected_grid_1u_1h)
    grid_size = tuple_size(grid)
    manifest_count = tuple_size(manifests)
    boundary_count = tuple_size(boundary_cases)
    money_count = tuple_size(money_samples)

    r0 = measure("baseline (empty loop + rem)", 500, 10_000, fn i -> rem(i, 24) end)

    r1 =
      measure("avoided_tariff_cents/3 (grid 6x4)", 240, 6_000, fn i ->
        {rt, region, exp} = elem(grid, rem(i, grid_size))
        {:ok, ^exp} = Calculator.avoided_tariff_cents(rt, 1, region: region, hours: 1)
      end)

    r2 =
      measure("avoided_spend_cents/2 (manifests)", 200, 6_000, fn i ->
        {resources, opts, exp} = elem(manifests, rem(i, manifest_count))
        {:ok, ^exp} = Calculator.avoided_spend_cents(resources, opts)
      end)

    r3 =
      measure("half-up rounding boundaries", 220, 5_500, fn i ->
        case elem(boundary_cases, rem(i, boundary_count)) do
          {:tariff, rt, qty, opts, exp} ->
            {:ok, ^exp} = Calculator.avoided_tariff_cents(rt, qty, opts)

          {:spend, res, opts, exp} ->
            {:ok, ^exp} = Calculator.avoided_spend_cents(res, opts)
        end
      end)

    r4 =
      measure("Money.to_cents/1 + fmt/1 round-trip", 200, 6_000, fn i ->
        {input, exp_cents, exp_fmt} = elem(money_samples, rem(i, money_count))
        {:ok, ^exp_cents} = Money.to_cents(input)
        ^exp_fmt = Money.fmt(exp_cents)
        {:ok, ^exp_cents} = Money.to_cents(exp_fmt)
      end)

    r5 =
      measure("Money neg-zero & 64B cap guards", 200, 5_000, fn i ->
        case rem(i, 10) do
          0 -> {:ok, 0} = Money.to_cents("-0")
          1 -> {:ok, 0} = Money.to_cents("-0.0")
          2 -> {:ok, 0} = Money.to_cents("-0.00")
          3 -> {:ok, 0} = Money.to_cents("  -0.00  ")
          4 -> {:ok, ^exp_s64} = Money.to_cents(s64)
          5 -> {:error, :bad_amount} = Money.to_cents(s65)
          6 -> {:ok, ^exp_s64} = Money.to_cents(s64_ws)
          7 -> {:error, :bad_amount} = Money.to_cents("1.234")
          8 -> {:error, :bad_amount} = Money.to_cents("")
          9 -> {:error, :bad_amount} = Money.to_cents(:atom)
        end
      end)

    r6 =
      measure("float refusal (both modules)", 200, 5_000, fn i ->
        case rem(i, 8) do
          0 -> {:error, :binary_float_forbidden} = Money.to_cents(1.5)
          1 -> {:error, :binary_float_forbidden} = Money.to_cents(0.0)
          2 -> {:error, :binary_float_forbidden} = Money.to_cents(-0.0)
          3 -> {:error, :binary_float_forbidden} = Calculator.avoided_tariff_cents(:key_vault, 1.0)
          4 -> {:error, :binary_float_forbidden} = Calculator.avoided_tariff_cents(:key_vault, 1, hours: 1.5)
          5 -> {:error, :binary_float_forbidden} = Calculator.avoided_spend_cents([%{type: :key_vault, count: 1.0}])
          6 -> {:error, :binary_float_forbidden} = Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], cycles: 1.0)
          7 -> {:error, :binary_float_forbidden} = Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], durations_ms: 1.0)
        end
      end)

    r7 =
      measure("negative & unknown input refusal", 200, 5_000, fn i ->
        case rem(i, 10) do
          0 -> {:error, :invalid_quantity} = Calculator.avoided_tariff_cents(:key_vault, -1)
          1 -> {:error, :invalid_quantity} = Calculator.avoided_tariff_cents(:key_vault, "1")
          2 -> {:error, :invalid_hours} = Calculator.avoided_tariff_cents(:key_vault, 1, hours: -1)
          3 -> {:error, :invalid_hours} = Calculator.avoided_tariff_cents(:key_vault, 1, hours: "1")
          4 -> {:error, :unknown_resource} = Calculator.avoided_tariff_cents(:bogus, 1)
          5 -> {:error, :unknown_region} = Calculator.avoided_tariff_cents(:key_vault, 1, region: :mars)
          6 -> {:error, :invalid_cycles} = Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], cycles: -1)
          7 -> {:error, :invalid_durations_ms} = Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], durations_ms: -1)
          8 -> {:error, :invalid_count} = Calculator.avoided_spend_cents([%{type: :key_vault, count: -1}])
          9 -> {:error, :unknown_resource} = Calculator.avoided_spend_cents([%{type: :bogus, count: 1}])
        end
      end)

    # ------------------------------------------------------------------
    # Report
    # ------------------------------------------------------------------
    IO.puts("")
    IO.puts("  Benchmark                                  Iters       ops/sec    p50 us    p95 us    p99 us")
    IO.puts("  --------------------------------------  -------  ------------  --------  --------  --------")

    results = [r0, r1, r2, r3, r4, r5, r6, r7]
    Enum.each(results, &print_row/1)

    total_iters = Enum.reduce([r1, r2, r3, r4, r5, r6, r7], 0, &(&1.iterations + &2))

    IO.puts("  --------------------------------------  -------  ------------  --------  --------  --------")
    IO.puts("  1MB WS REJECT    : #{huge_ws_ns} ns (< 1_000_000 ns O(1) pre-trim guard)")
    IO.puts("  BENCH ITERATIONS : #{total_iters} (excludes baseline row)")
    IO.puts("  UNIQUE ASSERTIONS: #{assert_count}")
    IO.puts("  STATUS           : PASS")
    IO.puts("====================================================================================")
  end
end

FinOpsErpMoneyBench.run()
