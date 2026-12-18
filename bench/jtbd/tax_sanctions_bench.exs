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

  def bench(name, iterations, fun) do
    # Warmup
    warmup = min(200, max(10, div(iterations, 10)))
    for i <- 1..warmup, do: fun.(i)

    # Measure per-op latency in microseconds using monotonic_time(:nanosecond)
    samples_ns =
      for i <- 1..iterations do
        t0 = System.monotonic_time(:nanosecond)
        fun.(i)
        System.monotonic_time(:nanosecond) - t0
      end

    total_ns = Enum.sum(samples_ns)
    sorted_us = samples_ns |> Enum.sort() |> Enum.map(&(&1 / 1000.0))
    ops_per_sec = iterations / (total_ns / 1.0e9)

    # Measure tight batch throughput as well (reduces per-call timer overhead distortion)
    bt0 = System.monotonic_time(:nanosecond)
    for i <- 1..iterations, do: fun.(i)
    btotal_ns = System.monotonic_time(:nanosecond) - bt0
    batch_ops_per_sec = iterations / (btotal_ns / 1.0e9)

    p50 = percentile(sorted_us, 50)
    p95 = percentile(sorted_us, 95)
    p99 = percentile(sorted_us, 99)

    %{
      name: name,
      iterations: iterations,
      ops_per_sec: ops_per_sec,
      batch_ops_per_sec: batch_ops_per_sec,
      p50_us: p50,
      p95_us: p95,
      p99_us: p99
    }
  end

  def print_result(r) do
    IO.puts(
      String.pad_trailing(r.name, 38) <>
        " | n=" <> String.pad_leading("#{r.iterations}", 5) <>
        " | ops/s=" <> String.pad_leading(:erlang.float_to_binary(r.batch_ops_per_sec, decimals: 0), 9) <>
        " (ind=" <> String.pad_leading(:erlang.float_to_binary(r.ops_per_sec, decimals: 0), 9) <> ")" <>
        " | p50=" <> String.pad_leading(:erlang.float_to_binary(r.p50_us, decimals: 2), 7) <> "us" <>
        " | p95=" <> String.pad_leading(:erlang.float_to_binary(r.p95_us, decimals: 2), 7) <> "us" <>
        " | p99=" <> String.pad_leading(:erlang.float_to_binary(r.p99_us, decimals: 2), 7) <> "us"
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
      %{id: "SDN-EMPTY", name: "", aliases: [], program: "UKRAINE-EO13662"}
    ]

IO.puts("=== JTBD-Armstrong-06: Enterprise Tax & Sanctions Compliance Benchmark ===")
IO.puts("Elixir #{System.version()} / OTP #{System.otp_release()}")
IO.puts("")

# =====================================================================
# 1. BackupWithholding: conservation across 1,500+ amounts & half-up rounding
# =====================================================================
amounts = Enum.to_list(0..1500) ++ [9_999_999_999, 123_456_789_012]
codes = [0, 1, 2, 3, 4, 5, 6, 7, 8]

for amt <- amounts do
  for code <- [0, 3, 6, 7, 8, 2] do
    res = BackupWithholding.divert(amt, code)
    TaxSanctionsBench.check(c, res.withheld_cents + res.payee_cents == amt, "conservation amt=#{amt} code=#{code}")
    TaxSanctionsBench.check(c, res.withheld_cents >= 0 and res.payee_cents >= 0, "non-negative amt=#{amt} code=#{code}")

    if TinMatch.matched?(code) do
      TaxSanctionsBench.check(c, res.withhold? == false and res.withheld_cents == 0, "matched no withhold code=#{code}")
    else
      expected = div(amt * 2400 + 5000, 10_000)
      TaxSanctionsBench.check(c, res.withhold? == true and res.withheld_cents == expected, "half-up amt=#{amt} code=#{code}")
    end
  end
end

# Explicit half-up boundary checks (24% = 6/25; 2 -> 0.48 rounds down to 0, 3 -> 0.72 rounds up to 1,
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
  {60_000, 14_400}
]

for {amt, exp_w} <- half_up_cases do
  res = BackupWithholding.divert(amt, 3)
  TaxSanctionsBench.check(c, res.withheld_cents == exp_w, "half-up boundary #{amt} -> #{exp_w}, got #{res.withheld_cents}")
  TaxSanctionsBench.check(c, res.withheld_cents + res.payee_cents == amt, "boundary conservation #{amt}")
end

TaxSanctionsBench.check(c, BackupWithholding.rate_bps() == 2400, "rate_bps == 2400")

r_bw =
  TaxSanctionsBench.bench("BackupWithholding.divert", 5_000, fn i ->
    amt = rem(i * 37, 100_000)
    code = Enum.at(codes, rem(i, 9))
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
TaxSanctionsBench.check(c, nec_ok.filing_required? == true, "NEC threshold == 60000")
TaxSanctionsBench.check(c, nec_ok.box4_federal_withheld_cents == 14_400, "NEC box4")

{:ok, nec_below} = Form1099.nec(%{valid_nec | nonemployee_comp_cents: 59_999, federal_withheld_cents: 0})
TaxSanctionsBench.check(c, nec_below.filing_required? == false, "NEC below threshold")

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
TaxSanctionsBench.check(c, k_ok.form == "1099-K" and k_ok.box1a_gross_cents == 120_000, "1099-K valid")

for bad <- bad_tins do
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | filer_tin: bad}) == {:error, :bad_tin}, "1099-K bad filer_tin #{inspect(bad)}")
  TaxSanctionsBench.check(c, Form1099.k(%{valid_k | payee_tin: bad}) == {:error, :bad_tin}, "1099-K bad payee_tin #{inspect(bad)}")
end

TaxSanctionsBench.check(c, Form1099.k(%{valid_k | monthly_gross_cents: [1, 2, 3]}) == {:error, :monthly_gross_must_have_12}, "1099-K 12 months")
TaxSanctionsBench.check(c, Form1099.nec(%{valid_nec | federal_withheld_cents: 60_001}) == {:error, :bad_withholding}, "NEC over-withholding rejected")

r_f1099_nec =
  TaxSanctionsBench.bench("Form1099.nec (valid)", 5_000, fn _i ->
    {:ok, _} = Form1099.nec(valid_nec)
  end)

r_f1099_k =
  TaxSanctionsBench.bench("Form1099.k (valid)", 5_000, fn _i ->
    {:ok, _} = Form1099.k(valid_k)
  end)

# =====================================================================
# 3. Screening: throughput & nil/alias robustness
# =====================================================================
hit_acc = Screening.result("Jose Garcia Enterprises", sdn_list)
TaxSanctionsBench.check(c, hit_acc.status == :potential_match and hd(hit_acc.hits).id == "SDN-ACC", "Screening diacritic + alias match")

hit_noalias = Screening.result("Vortex Logistics Ltd", sdn_list)
TaxSanctionsBench.check(c, hit_noalias.status == :potential_match and hd(hit_noalias.hits).id == "SDN-NOALIAS", "Screening missing aliases key")

hit_clear = Screening.result("Benign Local Bakery", sdn_list)
TaxSanctionsBench.check(c, hit_clear.status == :clear and hit_clear.hits == [], "Screening clear")

hit_empty = Screening.result("", sdn_list)
TaxSanctionsBench.check(c, hit_empty.status == :clear and hit_empty.hits == [], "Screening empty query")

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

r_screen =
  TaxSanctionsBench.bench("Screening.result (104 entries)", 500, fn i ->
    q = if rem(i, 2) == 0, do: "Jose Garcia Enterprises", else: "Benign Local Bakery"
    _ = Screening.result(q, sdn_list)
  end)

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
TaxSanctionsBench.check(c, W8BenE.expires_on(~D[2026-05-10]) == ~D[2029-12-31], "W8BenE expires_on")

valid_treaty = Map.merge(valid_w8, %{treaty_country: "SE", lob_qualified: true, treaty_rate_pct: 15})
TaxSanctionsBench.check(c, W8BenE.validate(valid_treaty) == :ok, "W8BenE treaty valid")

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
  W8BenE.validate(%{valid_treaty | treaty_rate_pct: 31}) == {:error, [{:invalid, :treaty_rate_pct}]},
  "W8BenE rejects treaty_rate_pct > 30"
)
TaxSanctionsBench.check(
  c,
  W8BenE.validate(%{valid_treaty | treaty_rate_pct: "15"}) == {:error, [{:missing, :treaty_rate_pct}]},
  "W8BenE rejects non-integer treaty_rate_pct"
)

r_w8 =
  TaxSanctionsBench.bench("W8BenE.validate (treaty)", 5_000, fn _i ->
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

r_e2e =
  TaxSanctionsBench.bench("E2E (Screen+TIN+BW+1099+W8)", 500, fn i ->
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
  end)

IO.puts("--- Benchmarks ---")
for r <- [r_bw, r_f1099_nec, r_f1099_k, r_screen, r_w8, r_e2e] do
  TaxSanctionsBench.print_result(r)
end

total_assertions = :counters.get(c, 1)
IO.puts("")
IO.puts("Assertions passed: #{total_assertions}")
IO.puts("Status: OK")
