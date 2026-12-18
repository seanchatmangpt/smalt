# Enterprise Tax & Sanctions Compliance JTBD Benchmark (JTBD-Armstrong-06)
# Self-contained Elixir benchmark compiling target modules directly via Code.compile_file.
# Run: elixir /Users/sac/smalt/bench/jtbd/tax_sanctions_bench.exs

root = Path.expand("../..", __DIR__)

Enum.each(
  [
    "lib/smalt/taxsanctions/tin_match.ex",
    "lib/smalt/taxsanctions/backup_withholding.ex",
    "lib/smalt/taxsanctions/form1099.ex",
    "lib/smalt/taxsanctions/screening.ex",
    "lib/smalt/taxsanctions/w8ben_e.ex"
  ],
  fn rel ->
    Code.compile_file(Path.join(root, rel))
  end
)

alias Smalt.TaxSanctions.{BackupWithholding, Form1099, Screening, TinMatch, W8BenE}

defmodule TaxSanctionsBench do
  def init_counter do
    :counters.new(1, [:atomics])
  end

  def check(counter, true, _msg) do
    :counters.add(counter, 1, 1)
    :ok
  end

  def check(_counter, false, msg) do
    raise "Assertion failed: #{msg}"
  end

  def percentile(sorted, p) do
    n = length(sorted)
    idx = min(n - 1, max(0, ceil(n * p / 100.0) - 1))
    Enum.at(sorted, idx)
  end

  def bench(name, target_samples, fun, opts \\ []) do
    # Calibrate inner_reps so each timed sample spans >= min_sample_ns
    # (avoids coarse clock quantization such as 42ns ticks on Apple Silicon CLOCK_UPTIME_RAW).
    min_sample_ns = Keyword.get(opts, :min_sample_ns, 50_000)
    fixed_inner = Keyword.get(opts, :inner_reps, nil)

    # Warmup
    run_n(min(200, max(10, target_samples)), 1, fun)

    inner_reps =
      fixed_inner ||
        calibrate_inner(1, min_sample_ns, fun)

    :erlang.garbage_collect()

    samples_ns_per_op =
      for s <- 1..target_samples do
        base = s * inner_reps
        t0 = System.monotonic_time(:nanosecond)
        run_loop(base, inner_reps, fun)
        elapsed = System.monotonic_time(:nanosecond) - t0
        elapsed / inner_reps
      end

    total_ops = target_samples * inner_reps
    total_ms = Enum.sum(samples_ns_per_op) * inner_reps / 1.0e6
    sorted_us = samples_ns_per_op |> Enum.sort() |> Enum.map(&(&1 / 1000.0))

    # Separate clean batch throughput run (no per-sample list overhead, no timer inside loop)
    :erlang.garbage_collect()
    bt0 = System.monotonic_time(:nanosecond)
    run_loop(0, total_ops, fun)
    btotal_ns = max(1, System.monotonic_time(:nanosecond) - bt0)
    batch_ops_per_sec = total_ops / (btotal_ns / 1.0e9)

    p50 = percentile(sorted_us, 50)
    p95 = percentile(sorted_us, 95)
    p99 = percentile(sorted_us, 99)

    %{
      name: name,
      samples: target_samples,
      inner_reps: inner_reps,
      total_ops: total_ops,
      total_ms: total_ms,
      batch_ops_per_sec: batch_ops_per_sec,
      p50_us: p50,
      p95_us: p95,
      p99_us: p99
    }
  end

  defp calibrate_inner(reps, min_sample_ns, fun) do
    t0 = System.monotonic_time(:nanosecond)
    run_loop(0, reps, fun)
    elapsed = System.monotonic_time(:nanosecond) - t0

    cond do
      elapsed >= min_sample_ns -> reps
      reps >= 100_000 -> reps
      true -> calibrate_inner(reps * 4, min_sample_ns, fun)
    end
  end

  defp run_n(n, _offset, fun), do: run_loop(0, n, fun)

  defp run_loop(_i, 0, _fun), do: :ok

  defp run_loop(i, rem, fun) do
    fun.(i)
    run_loop(i + 1, rem - 1, fun)
  end

  def print_result(r) do
    mode = if r.inner_reps > 1, do: "batch(#{r.inner_reps}x)", else: "single"

    IO.puts(
      String.pad_trailing(r.name, 34) <>
        " | " <> String.pad_trailing(mode, 13) <>
        " | n=" <> String.pad_leading("#{r.total_ops}", 7) <>
        " | " <> String.pad_leading(:erlang.float_to_binary(r.total_ms, decimals: 1), 6) <> "ms" <>
        " | ops/s=" <> String.pad_leading(:erlang.float_to_binary(r.batch_ops_per_sec, decimals: 0), 9) <>
        " | p50=" <> String.pad_leading(:erlang.float_to_binary(r.p50_us, decimals: 3), 8) <> "us" <>
        " | p95=" <> String.pad_leading(:erlang.float_to_binary(r.p95_us, decimals: 3), 8) <> "us" <>
        " | p99=" <> String.pad_leading(:erlang.float_to_binary(r.p99_us, decimals: 3), 8) <> "us"
    )
  end
end

c = TaxSanctionsBench.init_counter()

# --- Shared fixtures ---
registry = %{
  "123456789" => %{name: "Acme Holdings LLC", type: :ein},
  "987654321" => %{name: "Jane Doe", type: :ssn},
  "111223333" => %{name: "Bad Type Corp", type: :unknown}
}

sdn_list =
  for i <- 1..100 do
    %{
      id: "SDN-#{i}",
      name: "Sanctioned Entity #{i} Global Trading",
      aliases: ["SE#{i} Trading", "Entity #{i} Holdings", nil],
      program: "SDGT"
    }
  end ++
    [
      %{id: "SDN-ACC", name: "José García Enterprises", aliases: ["Jose Garcia", nil], program: "SDNTK"},
      %{id: "SDN-NIL", name: nil, aliases: nil, program: "CYBER2"},
      %{id: "SDN-NOALIAS", name: "Vortex Logistics Ltd", program: "IRGC"},
      %{id: "SDN-EMPTY", name: "", aliases: [], program: "UKRAINE-EO13662"},
      %{id: "SDN-CYR", name: "Владимир Путин", aliases: [], program: "RUSSIA"}
    ]

clk = :erlang.system_info(:os_monotonic_time_source)
tick_ns = Float.round(1.0e9 / clk[:resolution], 1)

IO.puts("=== JTBD-Armstrong-06: Enterprise Tax & Sanctions Compliance Benchmark ===")
IO.puts("Elixir #{System.version()} / OTP #{System.otp_release()}")
IO.puts("Monotonic clock: #{clk[:clock_id]} @ #{clk[:resolution]} Hz (~#{tick_ns}ns/tick)")
IO.puts("")

# =====================================================================
# 1. BackupWithholding: conservation across 1,500+ amounts & half-up rounding
# =====================================================================
amounts = Enum.to_list(0..1500) ++ [9_999_999_999, 123_456_789_012]
codes = [0, 1, 2, 3, 4, 5, 6, 7, 8]

for amt <- amounts do
  for code <- codes do
    res = BackupWithholding.divert(amt, code)
    TaxSanctionsBench.check(c, res.code == code, "code echo amt=#{amt} code=#{code}")
    TaxSanctionsBench.check(c, res.withheld_cents + res.payee_cents == amt, "conservation amt=#{amt} code=#{code}")
    TaxSanctionsBench.check(c, res.withheld_cents >= 0 and res.payee_cents >= 0, "non-negative amt=#{amt} code=#{code}")

    if TinMatch.matched?(code) do
      TaxSanctionsBench.check(c, res.withhold? == false and res.withheld_cents == 0 and res.payee_cents == amt, "matched no withhold code=#{code}")
    else
      expected = div(amt * 2400 + 5000, 10_000)
      TaxSanctionsBench.check(c, res.withhold? == true and res.withheld_cents == expected, "half-up amt=#{amt} code=#{code}")
    end
  end
end

# Explicit half-up boundary checks independent of implementation formula
# (24% = 6/25; 2 -> 0.48 rounds down to 0, 3 -> 0.72 rounds up to 1,
# 23 -> 5.52 rounds up to 6, 22 -> 5.28 rounds down to 5, 100 -> 24 exact)
half_up_cases = [
  {0, 0},
  {1, 0},
  {2, 0},
  {3, 1},
  {22, 5},
  {23, 6},
  {25, 6},
  {100, 24},
  {102, 24},
  {103, 25},
  {60_000, 14_400},
  {9_999_999_999, 2_400_000_000},
  {123_456_789_012, 29_629_629_363}
]

for {amt, exp_w} <- half_up_cases do
  res = BackupWithholding.divert(amt, 3)
  TaxSanctionsBench.check(c, res.withheld_cents == exp_w, "half-up boundary #{amt} -> #{exp_w}, got #{res.withheld_cents}")
  TaxSanctionsBench.check(c, res.payee_cents == amt - exp_w, "boundary payee_cents #{amt}")
  TaxSanctionsBench.check(c, res.withheld_cents + res.payee_cents == amt, "boundary conservation #{amt}")
end

# Negative / float amounts must fail closed via FunctionClauseError
for bad_amt <- [-1, -100, 100.0, 0.5] do
  raised =
    try do
      BackupWithholding.divert(bad_amt, 3)
      false
    rescue
      FunctionClauseError -> true
    end

  TaxSanctionsBench.check(c, raised, "BW rejects bad amount #{inspect(bad_amt)}")
end

TaxSanctionsBench.check(c, BackupWithholding.rate_bps() == 2400, "rate_bps == 2400")

codes_tuple = List.to_tuple(codes)

r_bw =
  TaxSanctionsBench.bench("BackupWithholding.divert", 200, fn i ->
    amt = rem(i * 37, 100_000)
    code = elem(codes_tuple, rem(i, 9))
    res = BackupWithholding.divert(amt, code)
    ^amt = res.withheld_cents + res.payee_cents
  end)

# =====================================================================
# 2. Form1099: valid / invalid / non-binary TIN handling (NEC + K)
# =====================================================================
valid_nec = %{
  payer_tin: "123456789",
  payee_tin: "987654321",
  payee_name: "Acme Holdings LLC",
  tax_year: 2026,
  nonemployee_comp_cents: 60_000,
  federal_withheld_cents: 14_400
}

{:ok, nec_ok} = Form1099.nec(valid_nec)
TaxSanctionsBench.check(c, nec_ok.form == "1099-NEC", "NEC form tag")
TaxSanctionsBench.check(c, nec_ok.tax_year == 2026, "NEC tax_year")
TaxSanctionsBench.check(c, nec_ok.payer_tin == "123456789", "NEC payer_tin")
TaxSanctionsBench.check(c, nec_ok.recipient_tin == "987654321", "NEC recipient_tin")
TaxSanctionsBench.check(c, nec_ok.recipient_name == "Acme Holdings LLC", "NEC recipient_name")
TaxSanctionsBench.check(c, nec_ok.box1_nonemployee_compensation_cents == 60_000, "NEC box1")
TaxSanctionsBench.check(c, nec_ok.filing_required? == true, "NEC threshold == 60000")
TaxSanctionsBench.check(c, nec_ok.box4_federal_withheld_cents == 14_400, "NEC box4")

{:ok, nec_below} = Form1099.nec(%{valid_nec | nonemployee_comp_cents: 59_999, federal_withheld_cents: 0})
TaxSanctionsBench.check(c, nec_below.filing_required? == false, "NEC below threshold")
TaxSanctionsBench.check(c, nec_below.box1_nonemployee_compensation_cents == 59_999, "NEC below box1")
TaxSanctionsBench.check(c, nec_below.box4_federal_withheld_cents == 0, "NEC below box4")

# Negative and float amounts must fail closed
for bad_amt <- [-1, -100, 600.0, 0.5, "60000"] do
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | nonemployee_comp_cents: bad_amt}) == {:error, :bad_amount}, "NEC bad comp #{inspect(bad_amt)}")
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | federal_withheld_cents: bad_amt}) == {:error, :bad_withholding}, "NEC bad withheld #{inspect(bad_amt)}")
end

bad_tins = [
  "12345678",
  "1234567890",
  "123-45-6789",
  "12345678A",
  "123456789\n",
  123_456_789,
  :tin,
  ["123456789"],
  %{tin: "123456789"},
  true,
  3.14
]

for bad <- bad_tins do
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | payee_tin: bad}) == {:error, :bad_tin}, "NEC bad payee_tin #{inspect(bad)}")
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | payer_tin: bad}) == {:error, :bad_tin}, "NEC bad payer_tin #{inspect(bad)}")
end

for missing <- [nil, ""] do
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | payee_tin: missing}) == {:error, {:missing, [:payee_tin]}}, "NEC missing payee_tin #{inspect(missing)}")
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | payee_name: missing}) == {:error, {:missing, [:payee_name]}}, "NEC missing payee_name #{inspect(missing)}")
end

# Impl-04: tax_year range/type validation (1900..2200 integer) and blank/non-binary payee_name
for ok_year <- [1900, 2200] do
  TaxSanctionsBench.check(c, match?({:ok, %{tax_year: ^ok_year}}, Form1099.nec(%{valid_nec | tax_year: ok_year})), "NEC valid boundary tax_year #{ok_year}")
end

bad_tax_years = [1899, 2201, 0, -2026, 2026.0, 2026.5, "2026", :y2026, true]

for bad_y <- bad_tax_years do
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | tax_year: bad_y}) == {:error, :bad_tax_year}, "NEC bad tax_year #{inspect(bad_y)}")
end

bad_payee_names = ["   ", "\t\n ", 123, :acme, ["Acme"], %{name: "Acme"}, true, 3.14]

for bad_name <- bad_payee_names do
  TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | payee_name: bad_name}) == {:error, :bad_payee_name}, "NEC bad payee_name #{inspect(bad_name)}")
end

valid_k = %{
  filer_tin: "123456789",
  payee_tin: "987654321",
  payee_name: "Jane Doe",
  tax_year: 2026,
  monthly_gross_cents: List.duplicate(10_000, 12),
  federal_withheld_cents: 28_800
}

{:ok, k_ok} = Form1099.k(valid_k)
TaxSanctionsBench.check(c, k_ok.form == "1099-K", "1099-K form tag")
TaxSanctionsBench.check(c, k_ok.tax_year == 2026, "1099-K tax_year")
TaxSanctionsBench.check(c, k_ok.filer_tin == "123456789", "1099-K filer_tin")
TaxSanctionsBench.check(c, k_ok.payee_tin == "987654321", "1099-K payee_tin")
TaxSanctionsBench.check(c, k_ok.payee_name == "Jane Doe", "1099-K payee_name")
TaxSanctionsBench.check(c, k_ok.box1a_gross_cents == 120_000, "1099-K box1a")
TaxSanctionsBench.check(c, k_ok.box5_monthly == List.duplicate(10_000, 12), "1099-K box5_monthly")
TaxSanctionsBench.check(c, k_ok.box4_federal_withheld_cents == 28_800, "1099-K box4")

for bad_amt <- [-1, 100.5, "10000"] do
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | monthly_gross_cents: [bad_amt | List.duplicate(10_000, 11)]}) == {:error, :bad_amount}, "1099-K bad month #{inspect(bad_amt)}")
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | federal_withheld_cents: bad_amt}) == {:error, :bad_withholding}, "1099-K bad withheld #{inspect(bad_amt)}")
end

TaxSanctionsBench.check(c, Form1099.k(%{valid_k | federal_withheld_cents: 120_001}) == {:error, :bad_withholding}, "1099-K over-withholding rejected")

for bad <- bad_tins do
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | filer_tin: bad}) == {:error, :bad_tin}, "1099-K bad filer_tin #{inspect(bad)}")
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | payee_tin: bad}) == {:error, :bad_tin}, "1099-K bad payee_tin #{inspect(bad)}")
end

TaxSanctionsBench.check(c, Form1099.k(%{valid_k | monthly_gross_cents: [1, 2, 3]}) == {:error, :monthly_gross_must_have_12}, "1099-K 12 months")
TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | federal_withheld_cents: 60_001}) == {:error, :bad_withholding}, "NEC over-withholding rejected")

# Impl-04: 1099-K tax_year range/type validation (1900..2200 integer) and blank/non-binary payee_name
for ok_year <- [1900, 2200] do
  TaxSanctionsBench.check(c, match?({:ok, %{tax_year: ^ok_year}}, Form1099.k(%{valid_k | tax_year: ok_year})), "1099-K valid boundary tax_year #{ok_year}")
end

for bad_y <- bad_tax_years do
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | tax_year: bad_y}) == {:error, :bad_tax_year}, "1099-K bad tax_year #{inspect(bad_y)}")
end

for missing <- [nil, ""] do
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | payee_name: missing}) == {:error, {:missing, [:payee_name]}}, "1099-K missing payee_name #{inspect(missing)}")
end

for bad_name <- bad_payee_names do
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | payee_name: bad_name}) == {:error, :bad_payee_name}, "1099-K bad payee_name #{inspect(bad_name)}")
end

r_f1099_nec =
  TaxSanctionsBench.bench("Form1099.nec (valid)", 200, fn _i ->
    {:ok, _} = Form1099.nec(valid_nec)
  end)

r_f1099_k =
  TaxSanctionsBench.bench("Form1099.k (valid)", 200, fn _i ->
    {:ok, _} = Form1099.k(valid_k)
  end)

# =====================================================================
# 3. Screening: throughput & nil/alias robustness
# =====================================================================
hit_acc = Screening.result("Jose Garcia Enterprises", sdn_list)
TaxSanctionsBench.check(c, hit_acc.status == :potential_match and length(hit_acc.hits) == 1 and hd(hit_acc.hits).id == "SDN-ACC" and hd(hit_acc.hits).score == 1.0, "Screening diacritic + alias exact match")

hit_noalias = Screening.result("Vortex Logistics Ltd", sdn_list)
TaxSanctionsBench.check(c, hit_noalias.status == :potential_match and length(hit_noalias.hits) == 1 and hd(hit_noalias.hits).id == "SDN-NOALIAS" and hd(hit_noalias.hits).score == 1.0, "Screening missing aliases key exact match")

# Non-Latin Unicode script match (regression guard for screening.ex [^\p{L}\p{N} ]/u fix)
hit_cyr = Screening.result("Владимир Путин", sdn_list)
TaxSanctionsBench.check(c, hit_cyr.status == :potential_match and length(hit_cyr.hits) == 1 and hd(hit_cyr.hits).id == "SDN-CYR" and hd(hit_cyr.hits).score == 1.0, "Screening exact Cyrillic match")

# Documented known limitation: mixed-script Cyrillic homoglyph U+043E ('о') vs Latin 'o' evades Screening (no UTS #39 confusable folding)
hit_homoglyph = Screening.result("V\u043Ertex Logistics Ltd", sdn_list)
TaxSanctionsBench.check(c, hit_homoglyph.status == :clear, "Screening known gap: Cyrillic homoglyph U+043E evades token match")

hit_clear = Screening.result("Benign Local Bakery", sdn_list)
TaxSanctionsBench.check(c, hit_clear.status == :clear and hit_clear.hits == [], "Screening clear")

for empty_q <- ["", "   ", "--- !!!"] do
  res_empty = Screening.result(empty_q, sdn_list)
  TaxSanctionsBench.check(c, res_empty.status == :clear and res_empty.hits == [], "Screening empty/punct query #{inspect(empty_q)}")
end

# Verify non-binary query fails closed via guard (FunctionClauseError)
nil_raised =
  try do
    Screening.screen(nil, sdn_list)
    false
  rescue
    FunctionClauseError -> true
  end

TaxSanctionsBench.check(c, nil_raised, "Screening nil query raises FunctionClauseError")

# Verify list with nil name & nil aliases does not crash
res_nil_entry = Screening.screen("Anything At All", [%{id: "N1", name: nil, aliases: nil, program: "P"}])
TaxSanctionsBench.check(c, res_nil_entry == [], "Screening nil entry safe")

# Impl-04: entries missing :name key must not raise KeyError; clear or match alias
missing_name_clear = Screening.result("Benign Local Bakery", [%{id: "NO-NAME-1", program: "SDGT"}])
TaxSanctionsBench.check(c, missing_name_clear == %{status: :clear, hits: []}, "Screening missing :name key (no aliases) returns clear")

missing_name_alias_miss = Screening.result("Benign Local Bakery", [%{id: "NO-NAME-2", aliases: ["Shadow Corp"], program: "SDGT"}])
TaxSanctionsBench.check(c, missing_name_alias_miss == %{status: :clear, hits: []}, "Screening missing :name key (alias miss) returns clear")

missing_name_alias_hit = Screening.result("Shadow Corp", [%{id: "NO-NAME-3", aliases: ["Shadow Corp"], program: "SDGT"}])
TaxSanctionsBench.check(c, missing_name_alias_hit.status == :potential_match and missing_name_alias_hit.hits == [%{id: "NO-NAME-3", name: nil, program: "SDGT", score: 1.0}], "Screening missing :name key matches alias")

r_screen =
  TaxSanctionsBench.bench("Screening.result (105 entries)", 200, fn i ->
    q = if rem(i, 2) == 0, do: "Jose Garcia Enterprises", else: "Benign Local Bakery"
    _ = Screening.result(q, sdn_list)
  end, inner_reps: 1)

# =====================================================================
# 4. W8BenE: treaty qualification & non-boolean lob_qualified fail-closed
# =====================================================================
valid_w8 = %{
  entity_name: "Nordic Exports AB",
  country_of_incorporation: "SE",
  chapter3_status: "corporation",
  permanent_address: "100 Stockholm Way",
  signature: "S. Lindqvist",
  signed_on: ~D[2026-05-10],
  capacity: "CFO"
}

TaxSanctionsBench.check(c, W8BenE.validate(valid_w8) == :ok, "W8BenE base valid")
TaxSanctionsBench.check(c, W8BenE.expires_on(~D[2026-05-10]) == ~D[2029-12-31], "W8BenE expires_on mid-year")
TaxSanctionsBench.check(c, W8BenE.expires_on(~D[2026-01-01]) == ~D[2029-12-31], "W8BenE expires_on Jan 1")
TaxSanctionsBench.check(c, W8BenE.expires_on(~D[2026-12-31]) == ~D[2029-12-31], "W8BenE expires_on Dec 31")
TaxSanctionsBench.check(c, W8BenE.expires_on(~D[2024-02-29]) == ~D[2027-12-31], "W8BenE expires_on leap day")

# Missing / empty / invalid signed_on dates
for missing_d <- [nil, ""] do
  TaxSanctionsBench.check(c, W8BenE.validate(%{valid_w8 | signed_on: missing_d}) == {:error, [{:missing, :signed_on}]}, "W8BenE missing signed_on #{inspect(missing_d)}")
end

TaxSanctionsBench.check(c, W8BenE.validate(Map.delete(valid_w8, :signed_on)) == {:error, [{:missing, :signed_on}]}, "W8BenE deleted signed_on key")

for bad_d <- ["not-a-date", "2026-05-10", 20_260_510, :bad, %{}] do
  TaxSanctionsBench.check(c, W8BenE.validate(%{valid_w8 | signed_on: bad_d}) == {:error, [{:invalid, :signed_on}]}, "W8BenE invalid signed_on #{inspect(bad_d)}")
end

# Invalid / non-binary chapter3_status and country_of_incorporation
for bad_status <- ["bogus", 123, :corporation] do
  TaxSanctionsBench.check(c, W8BenE.validate(%{valid_w8 | chapter3_status: bad_status}) == {:error, [{:invalid, :chapter3_status}]}, "W8BenE invalid chapter3_status #{inspect(bad_status)}")
end

TaxSanctionsBench.check(c, W8BenE.validate(%{valid_w8 | country_of_incorporation: 123}) == {:error, [{:invalid, :country_of_incorporation}]}, "W8BenE non-binary country")

valid_treaty = Map.merge(valid_w8, %{treaty_country: "SE", lob_qualified: true, treaty_rate_pct: 15})
TaxSanctionsBench.check(c, W8BenE.validate(valid_treaty) == :ok, "W8BenE treaty valid")
TaxSanctionsBench.check(c, W8BenE.validate(%{valid_treaty | treaty_rate_pct: 0}) == :ok, "W8BenE treaty_rate_pct 0")
TaxSanctionsBench.check(c, W8BenE.validate(%{valid_treaty | treaty_rate_pct: 30}) == :ok, "W8BenE treaty_rate_pct 30")

# Non-boolean & false lob_qualified MUST fail closed
non_bool_lob = [false, nil, "true", "yes", 1, 0, :true_atom, :yes, [], %{}, 1.0]

for lob <- non_bool_lob do
  res = W8BenE.validate(%{valid_treaty | lob_qualified: lob})
  TaxSanctionsBench.check(
    c,
    res == {:error, [{:missing, :limitation_on_benefits}]},
    "W8BenE non-boolean/false lob_qualified=#{inspect(lob)} got #{inspect(res)}"
  )
end

# US entity must use W-9
TaxSanctionsBench.check(
  c,
  W8BenE.validate(%{valid_w8 | country_of_incorporation: " us "}) == {:error, [{:invalid, :us_entity_must_use_w9}]},
  "W8BenE rejects US"
)

# Treaty rate out of range / non-integer
TaxSanctionsBench.check(
  c,
  W8BenE.validate(%{valid_treaty | treaty_rate_pct: -1}) == {:error, [{:invalid, :treaty_rate_pct}]},
  "W8BenE rejects treaty_rate_pct < 0"
)
TaxSanctionsBench.check(
  c,
  W8BenE.validate(%{valid_treaty | treaty_rate_pct: 31}) == {:error, [{:invalid, :treaty_rate_pct}]},
  "W8BenE rejects treaty_rate_pct > 30"
)
TaxSanctionsBench.check(
  c,
  W8BenE.validate(%{valid_treaty | treaty_rate_pct: "15"}) == {:error, [{:missing, :treaty_rate_pct}]},
  "W8BenE rejects non-integer treaty_rate_pct"
)
TaxSanctionsBench.check(
  c,
  W8BenE.validate(%{valid_treaty | treaty_rate_pct: 15.0}) == {:error, [{:missing, :treaty_rate_pct}]},
  "W8BenE rejects float treaty_rate_pct"
)

r_w8 =
  TaxSanctionsBench.bench("W8BenE.validate (treaty)", 200, fn _i ->
    :ok = W8BenE.validate(valid_treaty)
  end)

# =====================================================================
# 5. TinMatch + Cross-Product E2E Compliance Flow
# =====================================================================
TaxSanctionsBench.check(c, TinMatch.match("Acme Holdings LLC", "123-45-6789", registry) == 7, "TinMatch EIN match")
TaxSanctionsBench.check(c, TinMatch.match("Wrong Name", "123456789", registry) == 3, "TinMatch mismatch")
TaxSanctionsBench.check(c, TinMatch.match("Jane Doe", "987654321", registry) == 6, "TinMatch SSN match")
TaxSanctionsBench.check(c, TinMatch.match("Bad Type Corp", "111223333", registry) == {:error, {:unknown_registry_type, :unknown}}, "TinMatch unknown type")
TaxSanctionsBench.check(c, TinMatch.match(123, "123456789", registry) == 4, "TinMatch non-binary name")
TaxSanctionsBench.check(c, TinMatch.match("", "123456789", registry) == 4, "TinMatch empty name")
TaxSanctionsBench.check(c, TinMatch.match("Acme", "1234", registry) == 1, "TinMatch malformed TIN")
TaxSanctionsBench.check(c, TinMatch.match("Acme", "999999999", registry) == 2, "TinMatch not issued")
TaxSanctionsBench.check(c, TinMatch.match("Acme Holdings LLC", "123456789", registry, MapSet.new([{"ACMEHOLDINGSLLC", "123456789"}])) == 5, "TinMatch duplicate")

expected_matched = %{0 => true, 1 => false, 2 => false, 3 => false, 4 => false, 5 => false, 6 => true, 7 => true, 8 => true}
for {code, exp} <- expected_matched do
  TaxSanctionsBench.check(c, TinMatch.matched?(code) == exp, "TinMatch.matched?(#{code}) == #{exp}")
end
TaxSanctionsBench.check(c, TinMatch.matched?({:error, {:unknown_registry_type, :unknown}}) == false, "TinMatch.matched?(error) == false")

expected_meanings = %{
  0 => :match,
  1 => :tin_missing_or_malformed,
  2 => :tin_not_issued,
  3 => :name_tin_mismatch,
  4 => :invalid_request,
  5 => :duplicate_request,
  6 => :matched_ssn,
  7 => :matched_ein,
  8 => :matched_ssn_and_ein
}
for {code, exp} <- expected_meanings do
  TaxSanctionsBench.check(c, TinMatch.code_meaning(code) == exp, "TinMatch.code_meaning(#{code}) == #{exp}")
end

r_e2e =
  TaxSanctionsBench.bench("E2E (Screen+TIN+BW+1099+W8)", 200, fn i ->
    amt = 60_000 + rem(i * 13, 40_000)
    %{status: :clear} = Screening.result("Acme Holdings LLC", sdn_list)
    code = TinMatch.match("Acme Holdings LLC", "123-45-6789", registry)
    bw = BackupWithholding.divert(amt, code)
    ^amt = bw.withheld_cents + bw.payee_cents
    {:ok, _} =
      Form1099.nec(%{
        payer_tin: "123456789",
        payee_tin: "987654321",
        payee_name: "Acme Holdings LLC",
        tax_year: 2026,
        nonemployee_comp_cents: amt,
        federal_withheld_cents: bw.withheld_cents
      })
    :ok = W8BenE.validate(valid_treaty)
  end, inner_reps: 1)

IO.puts("--- Benchmarks (amortized per-op when batch(Kx)) ---")
for r <- [r_bw, r_f1099_nec, r_f1099_k, r_screen, r_w8, r_e2e] do
  TaxSanctionsBench.print_result(r)
end

total_assertions = :counters.get(c, 1)
IO.puts("")
IO.puts("Assertions passed: #{total_assertions}")
IO.puts("Status: OK")
