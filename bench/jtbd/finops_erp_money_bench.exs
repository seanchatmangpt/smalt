# JTBD-Armstrong-04: FinOps Avoided-Spend x ERP Money Exact-Integer Benchmark
#
# Self-contained benchmark compiling Smalt.FinOps.Calculator and Smalt.Erp.Money
# directly via Code.compile_file. Run with:
#
#   elixir /Users/sac/smalt/bench/jtbd/finops_erp_money_bench.exs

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

  defp measure(name, warmup, iterations, fun) do
    for i <- 0..(warmup - 1), do: fun.(i)

    t0 = :erlang.monotonic_time(:nanosecond)

    samples_ns =
      for i <- 0..(iterations - 1) do
        s0 = :erlang.monotonic_time(:nanosecond)
        fun.(i)
        :erlang.monotonic_time(:nanosecond) - s0
      end

    total_ns = :erlang.monotonic_time(:nanosecond) - t0
    sorted = Enum.sort(samples_ns)
    n = length(sorted)

    p50_us = Enum.at(sorted, div(n * 50, 100)) / 1_000.0
    p95_us = Enum.at(sorted, div(n * 95, 100)) / 1_000.0
    p99_us = Enum.at(sorted, div(n * 99, 100)) / 1_000.0
    ops_sec = iterations / (total_ns / 1_000_000_000.0)

    %{
      name: name,
      iterations: iterations,
      total_ms: total_ns / 1_000_000.0,
      ops_sec: ops_sec,
      p50_us: p50_us,
      p95_us: p95_us,
      p99_us: p99_us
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

  defp expected_tariff_cents(rt, region, qty, hours) do
    t = Map.fetch!(Calculator.retail_tariffs(), rt)
    mult = Calculator.region_multiplier_bps(region)

    num =
      qty *
        ((t.micro_usd_per_month + t.micro_usd_per_hour * 730) * hours +
           t.micro_usd_per_unit * 730) * mult

    den = 730 * 10_000 * 10_000
    div(num + div(den, 2), den)
  end

  def run do
    Process.put(:assert_count, 0)

    IO.puts("====================================================================================")
    IO.puts("JTBD-Armstrong-04: FinOps Avoided-Spend x ERP Money Exact-Integer Benchmark")
    IO.puts("Elixir #{System.version()} | OTP #{System.otp_release()}")
    IO.puts("====================================================================================")

    # Pre-build cross-product grid (6 resource types x 4 regions = 24 cells)
    grid =
      for rt <- @resource_types, region <- @regions do
        {rt, region, expected_tariff_cents(rt, region, 1, 1)}
      end
      |> List.to_tuple()

    grid_size = tuple_size(grid)

    # ------------------------------------------------------------------
    # 1. avoided_tariff_cents/3 across all resource types & regions
    # ------------------------------------------------------------------
    r1 =
      measure("avoided_tariff_cents/3 (grid 6x4)", 240, 6_000, fn i ->
        {rt, region, exp} = elem(grid, rem(i, grid_size))
        {:ok, cents} = Calculator.avoided_tariff_cents(rt, 1, region: region, hours: 1)
        assert_eq!(cents, exp, "tariff #{rt}/#{region}")
      end)

    # Verify eastus baseline & bang variant
    for {rt, exp} <- @expected_eastus_1u_1h do
      assert_eq!(
        Calculator.avoided_tariff_cents!(rt, 1),
        exp,
        "avoided_tariff_cents! #{rt} eastus 1u 1h"
      )
    end

    # ------------------------------------------------------------------
    # 2. avoided_spend_cents/2 across representative manifests
    # ------------------------------------------------------------------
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

    manifest_count = tuple_size(manifests)

    r2 =
      measure("avoided_spend_cents/2 (manifests)", 200, 6_000, fn i ->
        {resources, opts, exp} = elem(manifests, rem(i, manifest_count))
        {:ok, cents} = Calculator.avoided_spend_cents(resources, opts)
        assert_eq!(cents, exp, "spend manifest idx=#{rem(i, manifest_count)}")
      end)

    # Cross-check equivalence: avoided_spend_cents == avoided_tariff_cents (eastus)
    for rt <- @resource_types, hours <- [0, 1, 24, 730] do
      {:ok, t_cents} = Calculator.avoided_tariff_cents(rt, 3, region: :eastus, hours: hours)

      {:ok, s_cents} =
        Calculator.avoided_spend_cents([%{type: rt, count: 3}],
          cycles: 1,
          durations_ms: hours * 3_600_000
        )

      assert_eq!(s_cents, t_cents, "equivalence #{rt} hours=#{hours}")
    end

    # ------------------------------------------------------------------
    # 3. Half-up rounding boundaries (exact .5 vs .5 - epsilon)
    # ------------------------------------------------------------------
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

    boundary_count = tuple_size(boundary_cases)

    r3 =
      measure("half-up rounding boundaries", 220, 5_500, fn i ->
        case elem(boundary_cases, rem(i, boundary_count)) do
          {:tariff, rt, qty, opts, exp} ->
            assert_eq!(Calculator.avoided_tariff_cents(rt, qty, opts), {:ok, exp}, "half-up tariff")

          {:spend, res, opts, exp} ->
            assert_eq!(Calculator.avoided_spend_cents(res, opts), {:ok, exp}, "half-up spend")
        end
      end)

    # ------------------------------------------------------------------
    # 4. Money.to_cents/1 + fmt/1 round-trip (cross-product with FinOps)
    # ------------------------------------------------------------------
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

    money_count = tuple_size(money_samples)

    r4 =
      measure("Money.to_cents/1 + fmt/1 round-trip", 200, 6_000, fn i ->
        {input, exp_cents, exp_fmt} = elem(money_samples, rem(i, money_count))
        {:ok, c} = Money.to_cents(input)
        assert_eq!(c, exp_cents, "to_cents #{inspect(input)}")
        formatted = Money.fmt(c)
        assert_eq!(formatted, exp_fmt, "fmt #{exp_cents}")
        {:ok, c2} = Money.to_cents(formatted)
        assert_eq!(c2, c, "round-trip #{inspect(formatted)}")
      end)

    # Integer & nil inputs
    assert_eq!(Money.to_cents(nil), {:ok, 0}, "to_cents(nil)")
    assert_eq!(Money.to_cents(0), {:ok, 0}, "to_cents(0)")
    assert_eq!(Money.to_cents(42), {:ok, 4200}, "to_cents(42)")
    assert_eq!(Money.to_cents(-7), {:ok, -700}, "to_cents(-7)")

    # Cross-product: avoided_tariff_cents -> Money.fmt -> Money.to_cents
    for rt <- @resource_types, region <- @regions do
      {:ok, cents} = Calculator.avoided_tariff_cents(rt, 17, region: region, hours: 73)
      s = Money.fmt(cents)
      assert_eq!(Money.to_cents(s), {:ok, cents}, "cross-product #{rt}/#{region} fmt=#{s}")
    end

    # ------------------------------------------------------------------
    # 5. Negative zero, 64-byte cap, malformed strings, bad types
    # ------------------------------------------------------------------
    s64 = String.duplicate("9", 64)
    s65 = String.duplicate("9", 65)
    s64_ws = "  " <> s64 <> "  "
    exp_s64 = String.to_integer(s64) * 100

    r5 =
      measure("Money neg-zero & 64B cap guards", 200, 5_000, fn i ->
        case rem(i, 10) do
          0 ->
            assert_eq!(Money.to_cents("-0"), {:ok, 0}, "neg zero int")
            assert_eq!(Money.fmt(0), "0.00", "fmt zero")

          1 ->
            assert_eq!(Money.to_cents("-0.0"), {:ok, 0}, "neg zero .0")

          2 ->
            assert_eq!(Money.to_cents("-0.00"), {:ok, 0}, "neg zero .00")

          3 ->
            assert_eq!(Money.to_cents("  -0.00  "), {:ok, 0}, "neg zero ws")

          4 ->
            assert_eq!(Money.to_cents(s64), {:ok, exp_s64}, "64B exact ok")

          5 ->
            assert_eq!(Money.to_cents(s65), {:error, :bad_amount}, "65B refused")

          6 ->
            assert_eq!(Money.to_cents(s64_ws), {:ok, exp_s64}, "64B trimmed ok")

          7 ->
            assert_eq!(Money.to_cents("1.234"), {:error, :bad_amount}, "3 decimals refused")

          8 ->
            assert_eq!(Money.to_cents(""), {:error, :bad_amount}, "empty refused")

          9 ->
            assert_eq!(Money.to_cents(:atom), {:error, :bad_amount}, "atom refused")
        end
      end)

    # Extra malformed string assertions
    for bad <- ["abc", "+1.00", "1e2", "$1.00", "-1.234", "1.", ".50", "12 34", "--1", []] do
      assert_eq!(Money.to_cents(bad), {:error, :bad_amount}, "bad amount #{inspect(bad)}")
    end

    # ------------------------------------------------------------------
    # 6. Float refusal (:binary_float_forbidden) across both modules
    # ------------------------------------------------------------------
    r6 =
      measure("float refusal (both modules)", 200, 5_000, fn i ->
        case rem(i, 8) do
          0 ->
            assert_eq!(Money.to_cents(1.5), {:error, :binary_float_forbidden}, "money 1.5")

          1 ->
            assert_eq!(Money.to_cents(0.0), {:error, :binary_float_forbidden}, "money 0.0")

          2 ->
            assert_eq!(Money.to_cents(-0.0), {:error, :binary_float_forbidden}, "money -0.0")

          3 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:key_vault, 1.0),
              {:error, :binary_float_forbidden},
              "tariff float qty"
            )

          4 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:key_vault, 1, hours: 1.5),
              {:error, :binary_float_forbidden},
              "tariff float hours"
            )

          5 ->
            assert_eq!(
              Calculator.avoided_spend_cents([%{type: :key_vault, count: 1.0}]),
              {:error, :binary_float_forbidden},
              "spend float count"
            )

          6 ->
            assert_eq!(
              Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], cycles: 1.0),
              {:error, :binary_float_forbidden},
              "spend float cycles"
            )

          7 ->
            assert_eq!(
              Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], durations_ms: 1.0),
              {:error, :binary_float_forbidden},
              "spend float durations_ms"
            )
        end
      end)

    # ------------------------------------------------------------------
    # 7. Negative quantity / hours / cycles / durations_ms / count
    #    & unknown resource / region refusal
    # ------------------------------------------------------------------
    r7 =
      measure("negative & unknown input refusal", 200, 5_000, fn i ->
        case rem(i, 10) do
          0 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:key_vault, -1),
              {:error, :invalid_quantity},
              "neg qty"
            )

          1 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:key_vault, "1"),
              {:error, :invalid_quantity},
              "str qty"
            )

          2 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:key_vault, 1, hours: -1),
              {:error, :invalid_hours},
              "neg hours"
            )

          3 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:key_vault, 1, hours: "1"),
              {:error, :invalid_hours},
              "str hours"
            )

          4 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:bogus, 1),
              {:error, :unknown_resource},
              "unknown resource"
            )

          5 ->
            assert_eq!(
              Calculator.avoided_tariff_cents(:key_vault, 1, region: :mars),
              {:error, :unknown_region},
              "unknown region"
            )

          6 ->
            assert_eq!(
              Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], cycles: -1),
              {:error, :invalid_cycles},
              "neg cycles"
            )

          7 ->
            assert_eq!(
              Calculator.avoided_spend_cents([%{type: :key_vault, count: 1}], durations_ms: -1),
              {:error, :invalid_durations_ms},
              "neg durations_ms"
            )

          8 ->
            assert_eq!(
              Calculator.avoided_spend_cents([%{type: :key_vault, count: -1}]),
              {:error, :invalid_count},
              "neg count"
            )

          9 ->
            assert_eq!(
              Calculator.avoided_spend_cents([%{type: :bogus, count: 1}]),
              {:error, :unknown_resource},
              "spend unknown resource"
            )
        end
      end)

    # Bang variant raises ArgumentError on invalid input
    raised =
      try do
        Calculator.avoided_tariff_cents!(:bogus, 1)
        false
      rescue
        ArgumentError -> true
      end

    assert!(raised, "avoided_tariff_cents! raises ArgumentError on unknown resource")

    # ------------------------------------------------------------------
    # Report
    # ------------------------------------------------------------------
    IO.puts("")
    IO.puts("  Benchmark                                  Iters       ops/sec    p50 us    p95 us    p99 us")
    IO.puts("  --------------------------------------  -------  ------------  --------  --------  --------")

    results = [r1, r2, r3, r4, r5, r6, r7]
    Enum.each(results, &print_row/1)

    total_iters = Enum.reduce(results, 0, &(&1.iterations + &2))
    assert_count = Process.get(:assert_count)

    IO.puts("  --------------------------------------  -------  ------------  --------  --------  --------")
    IO.puts("  TOTAL ITERATIONS : #{total_iters}")
    IO.puts("  TOTAL ASSERTIONS : #{assert_count}")
    IO.puts("  STATUS           : PASS")
    IO.puts("====================================================================================")
  end
end

FinOpsErpMoneyBench.run()
