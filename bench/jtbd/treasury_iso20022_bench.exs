# Self-contained benchmark for JTBD-Armstrong-05:
# Treasury Payment-Initiation (ISO 20022 pacs.008 / camt.053) × Rail Selection × ASA Decision
#
# Usage:
#   elixir /Users/sac/smalt/bench/jtbd/treasury_iso20022_bench.exs

alias Smalt.Treasury.{Iso20022, Rails, Asa}

for file <- [
      "/Users/sac/smalt/lib/smalt/treasury/iso20022.ex",
      "/Users/sac/smalt/lib/smalt/treasury/rails.ex",
      "/Users/sac/smalt/lib/smalt/treasury/asa.ex"
    ] do
  Code.compile_file(file)
end

defmodule TreasuryBench do
  def reset_assertions, do: Process.put(:assertions, 0)
  def assertion_count, do: Process.get(:assertions, 0)

  def check!(cond_val, msg) do
    Process.put(:assertions, Process.get(:assertions, 0) + 1)
    unless cond_val, do: raise("ASSERTION FAILED: #{msg}")
    :ok
  end

  def eq!(actual, expected, label) do
    check!(actual == expected, "#{label}: expected #{inspect(expected)}, got #{inspect(actual)}")
  end

  def percentile(sorted, p) do
    n = length(sorted)
    idx = min(n - 1, max(0, Float.ceil(p / 100 * n) |> trunc() |> Kernel.-(1)))
    Enum.at(sorted, idx)
  end

  defp tight_loop(0, _fun), do: :ok
  defp tight_loop(i, fun) do
    fun.(i)
    tight_loop(i - 1, fun)
  end

  def run_bench(name, warmup, iterations, fun) do
    tight_loop(warmup, fun)
    :erlang.garbage_collect()

    # Pass 1: clean wall-clock throughput (no per-op clock calls, no sample list consing)
    t_wall_start = System.monotonic_time(:nanosecond)
    tight_loop(iterations, fun)
    wall_ns = System.monotonic_time(:nanosecond) - t_wall_start
    wall_s = wall_ns / 1_000_000_000
    ops_sec = iterations / wall_s
    avg_us = wall_ns / iterations / 1000

    # Pass 2: per-op latency distribution (separate from wall-clock throughput)
    :erlang.garbage_collect()

    samples_ns =
      for i <- 1..iterations do
        t0 = System.monotonic_time(:nanosecond)
        fun.(i)
        System.monotonic_time(:nanosecond) - t0
      end

    sorted = Enum.sort(samples_ns)

    stats = %{
      name: name,
      iterations: iterations,
      total_ms: wall_ns / 1_000_000,
      ops_sec: ops_sec,
      avg_us: avg_us,
      p50_us: percentile(sorted, 50) / 1000,
      p95_us: percentile(sorted, 95) / 1000,
      p99_us: percentile(sorted, 99) / 1000,
      min_us: hd(sorted) / 1000,
      max_us: List.last(sorted) / 1000
    }

    print_stats(stats)
    stats
  end

  def print_stats(s) do
    IO.puts(
      :io_lib.format(
        "~-40s | ~6B ops | ~10.1f ops/s | avg=~6.2f us | p50=~6.2f us | p95=~6.2f us | p99=~6.2f us | max=~8.2f us",
        [s.name, s.iterations, s.ops_sec, s.avg_us, s.p50_us, s.p95_us, s.p99_us, s.max_us]
      )
      |> IO.iodata_to_binary()
    )
  end

  # ---- Test vectors ----

  def payment_vectors do
    [
      %{
        msg_id: "MSG-001",
        created_at: "2026-12-18T12:00:00Z",
        end_to_end_id: "E2E-001",
        amount_cents: 1,
        currency: "USD",
        debtor: %{name: "Acme & Sons <Holdings>", account: "100200300", routing: "021000021"},
        creditor: %{name: ~s(O'Reilly "Supply" Co.), account: "400500600", routing: "011000015"},
        remittance: "Inv #42 & #43 <urgent> \"net-0\" 'USD'"
      },
      %{
        msg_id: "MSG-002",
        created_at: "2026-12-18T12:05:00Z",
        end_to_end_id: "E2E-002",
        amount_cents: 123_456,
        currency: "EUR",
        debtor: %{name: "Nordic AB & Co", account: "SE4550000000058398257466", routing: "021000021"},
        creditor: %{name: "Beta <GmbH>", account: "DE89370400440532013000", routing: "026009593"},
        remittance: "PO-9981 & freight <CIF>"
      },
      %{
        msg_id: "MSG-003",
        created_at: "2026-12-18T12:10:00Z",
        end_to_end_id: "E2E-003",
        amount_cents: 100_000_000,
        currency: "USD",
        debtor: %{name: "Treasury Core", account: "999888777", routing: "021000021"},
        creditor: %{name: "Counterparty 'Alpha'", account: "111222333", routing: "071000013"},
        remittance: "Cap limit exact $1,000,000.00"
      },
      %{
        msg_id: "MSG-004",
        created_at: "2026-12-18T12:15:00Z",
        end_to_end_id: "E2E-004",
        amount_cents: 250_000_099,
        currency: "GBP",
        debtor: %{name: "UK Ops & Treasury", account: "GB29NWBK60161331926819", routing: "021000021"},
        creditor: %{name: "Apex \"Global\" Ltd", account: "GB82WEST12345698765432", routing: "021000089"},
        remittance: "Wire > $1M <FX> 'GBP/USD'"
      },
      %{
        msg_id: "MSG-005",
        created_at: "2026-12-18T12:20:00Z",
        end_to_end_id: "E2E-005",
        amount_cents: 0,
        currency: "USD",
        debtor: %{name: "Zero Test", account: "000111222", routing: "021000021"},
        creditor: %{name: "Sink <Acct>", account: "333444555", routing: "021000021"},
        remittance: "Zero-cent prenote & test"
      }
    ]
  end

  def camt_report_vector do
    %{
      msg_id: "STMT-20261218-01",
      created_at: "2026-12-18T23:59:59Z",
      account: "100200300",
      currency: "USD",
      opening_cents: 500_000,
      entries: [
        %{amount_cents: 123_456, direction: :credit, end_to_end_id: "E2E-A & B", booked: "2026-12-18"},
        %{amount_cents: 75_000, direction: :debit, end_to_end_id: "E2E-<C>", booked: "2026-12-18"},
        %{amount_cents: 99, direction: :credit, end_to_end_id: "E2E-\"D\"'E'", booked: "2026-12-18"}
      ]
    }
  end

  def rail_matrix do
    [
      # Instant variants
      {%{amount_cents: 1_000, speed: :instant, fednow?: true, rtp?: true}, {:ok, :fednow}, "instant_fednow"},
      {%{amount_cents: 1_000, speed: :instant, fednow?: false, rtp?: true}, {:ok, :rtp}, "instant_rtp_fallback"},
      {%{amount_cents: 1_000, speed: :instant, fednow?: false, rtp?: false}, {:ok, :fedwire}, "instant_both_off_fedwire"},
      {%{amount_cents: 100_000_000, speed: :instant, fednow?: true, rtp?: true}, {:ok, :fednow}, "instant_at_cap"},
      {%{amount_cents: 100_000_001, speed: :instant, fednow?: true, rtp?: true}, {:ok, :fedwire}, "instant_over_cap"},
      # Same-day & cutoff variants
      {%{amount_cents: 50_000, speed: :same_day, cutoff_passed?: false}, {:ok, :same_day_ach}, "same_day_open"},
      {%{amount_cents: 100_000_000, speed: :same_day, cutoff_passed?: false}, {:ok, :same_day_ach}, "same_day_at_cap"},
      {%{amount_cents: 50_000, speed: :same_day, cutoff_passed?: true}, {:ok, :fedwire}, "same_day_cutoff_passed"},
      {%{amount_cents: 100_000_001, speed: :same_day, cutoff_passed?: false}, {:ok, :fedwire}, "same_day_over_cap"},
      # High-value & standard variants
      {%{amount_cents: 500, speed: :high_value}, {:ok, :fedwire}, "high_value_small"},
      {%{amount_cents: 500_000_000, speed: :high_value}, {:ok, :fedwire}, "high_value_large"},
      {%{amount_cents: 50_000, speed: :standard}, {:ok, :ach}, "standard_ach"},
      {%{amount_cents: 100_000_000, speed: :standard}, {:ok, :ach}, "standard_at_cap"},
      {%{amount_cents: 100_000_001, speed: :standard}, {:ok, :fedwire}, "standard_over_cap"},
      {%{amount_cents: 25_000}, {:ok, :ach}, "default_speed_ach"},
      # Corridor metadata passthrough (USD / EUR / GBP)
      {%{amount_cents: 50_000, speed: :instant, corridor: "US-US"}, {:ok, :fednow}, "corridor_us_instant"},
      {%{amount_cents: 50_000, speed: :standard, corridor: "US-EU"}, {:ok, :ach}, "corridor_us_eu_passthrough"},
      # Invalid amounts (fail-closed)
      {%{amount_cents: 0, speed: :instant}, {:error, :invalid_amount}, "invalid_zero"},
      {%{amount_cents: -100, speed: :standard}, {:error, :invalid_amount}, "invalid_negative"},
      {%{amount_cents: nil, speed: :standard}, {:error, :invalid_amount}, "invalid_nil"},
      {%{amount_cents: "100.00", speed: :standard}, {:error, :invalid_amount}, "invalid_string"},
      {%{}, {:error, :invalid_amount}, "invalid_missing"}
    ]
  end

  def asa_matrix do
    base_rule = %{mccs: ["5411", "5812", "5999"], max_amount_cents: 50_000, countries: ["USA", "CAN"]}
    base_auth = %{"token" => "tok-1", "mcc" => "5411", "amount" => 12_500, "merchant" => %{"country" => "USA"}}

    [
      # Happy path & boundary
      {base_auth, base_rule, "APPROVED", [], "approve_exact"},
      {Map.put(base_auth, "amount", 50_000), base_rule, "APPROVED", [], "approve_at_max"},
      {Map.put(base_auth, "amount", 1), base_rule, "APPROVED", [], "approve_1_cent"},
      # Single mismatches
      {Map.put(base_auth, "mcc", "7995"), base_rule, "DECLINED", ["MCC_MISMATCH"], "decline_mcc"},
      {Map.put(base_auth, "amount", 50_001), base_rule, "DECLINED", ["AMOUNT_MISMATCH"], "decline_over_max"},
      {Map.put(base_auth, "amount", 0), base_rule, "DECLINED", ["AMOUNT_MISMATCH"], "decline_zero_amt"},
      {Map.put(base_auth, "amount", -10), base_rule, "DECLINED", ["AMOUNT_MISMATCH"], "decline_neg_amt"},
      {Map.put(base_auth, "amount", 125.0), base_rule, "DECLINED", ["AMOUNT_MISMATCH"], "decline_float_amt"},
      {Map.put(base_auth, "merchant", %{"country" => "GBR"}), base_rule, "DECLINED", ["GEO_MISMATCH"], "decline_geo"},
      {Map.delete(base_auth, "merchant"), base_rule, "DECLINED", ["GEO_MISMATCH"], "decline_missing_merchant"},
      # Fail-closed nil / missing max_amount_cents
      {base_auth, Map.put(base_rule, :max_amount_cents, nil), "DECLINED", ["AMOUNT_MISMATCH"], "fail_closed_nil_max"},
      {base_auth, Map.delete(base_rule, :max_amount_cents), "DECLINED", ["AMOUNT_MISMATCH"], "fail_closed_missing_max"},
      # Fail-closed nil / missing mccs & countries
      {base_auth, Map.put(base_rule, :mccs, nil), "DECLINED", ["MCC_MISMATCH"], "fail_closed_nil_mccs"},
      {base_auth, Map.delete(base_rule, :countries), "DECLINED", ["GEO_MISMATCH"], "fail_closed_missing_countries"},
      # Multi-reason decline
      {%{"token" => "tok-x", "mcc" => "9999", "amount" => 999_999, "merchant" => %{"country" => "ZZZ"}},
       base_rule, "DECLINED", ["MCC_MISMATCH", "AMOUNT_MISMATCH", "GEO_MISMATCH"], "decline_all_three"}
    ]
  end

  # ---- Correctness verification ----

  def verify_all! do
    reset_assertions()

    # 1. ISO 20022 pacs.008 build, parse, exact integer cents, XML escaping
    for p <- payment_vectors() do
      xml = Iso20022.pacs008(p)
      {:ok, parsed} = Iso20022.parse_pacs008(xml)
      eq!(parsed.msg_id, p.msg_id, "pacs008.msg_id")
      eq!(parsed.end_to_end_id, p.end_to_end_id, "pacs008.end_to_end_id")
      eq!(parsed.amount_cents, p.amount_cents, "pacs008.amount_cents")
      eq!(is_integer(parsed.amount_cents), true, "pacs008.amount_cents_is_integer")
      eq!(parsed.debtor_name, p.debtor.name, "pacs008.debtor_name_unescaped")
      eq!(parsed.creditor_name, p.creditor.name, "pacs008.creditor_name_unescaped")
      eq!(parsed.debtor_routing, p.debtor.routing, "pacs008.debtor_routing")
      eq!(parsed.creditor_routing, p.creditor.routing, "pacs008.creditor_routing")

      # Verify raw XML escaped special chars with independent literal expectations (not Iso20022.esc)
      check!(not Regex.match?(~r/&(?!(amp|lt|gt|quot|apos);)/, xml), "pacs008 no unescaped &")

      # Verify esc/unesc roundtrip on remittance strings
      esc_rem = Iso20022.esc(p.remittance)
      check!(not Regex.match?(~r/&(?!(amp|lt|gt|quot|apos);)/, esc_rem), "remittance raw & escaped")
      eq!(Iso20022.unesc(esc_rem), p.remittance, "remittance roundtrip")
    end

    # Adversarial XML escaping & roundtrip: nested tags, CDATA, <script>, quotes, newlines, huge (>2^64) amount
    adv_p = %{
      msg_id: "MSG-ADV-1",
      created_at: "2026-12-18T12:30:00Z",
      end_to_end_id: ~s(E2E-"1"'2'<script>&<![CDATA[x]]>),
      amount_cents: 12_345_678_901_234_567_890_123,
      currency: "USD",
      debtor: %{name: "<script>alert(\"x\")</script> <![CDATA[boom]]> <Nm>Nested</Nm>\nLine2", account: "A1", routing: "021000021"},
      creditor: %{name: "O'Reilly \"Co\" & <Tag>inner</Tag>\nLineB", account: "A2", routing: "011000015"}
    }

    adv_xml = Iso20022.pacs008(adv_p)
    # Independent literal assertions (never calling Iso20022.esc as its own oracle)
    check!(String.contains?(adv_xml, "<Nm>&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt; &lt;![CDATA[boom]]&gt; &lt;Nm&gt;Nested&lt;/Nm&gt;\nLine2</Nm>"), "adversarial debtor literal escape")
    check!(String.contains?(adv_xml, "<Nm>O&apos;Reilly &quot;Co&quot; &amp; &lt;Tag&gt;inner&lt;/Tag&gt;\nLineB</Nm>"), "adversarial creditor literal escape")
    check!(String.contains?(adv_xml, "<EndToEndId>E2E-&quot;1&quot;&apos;2&apos;&lt;script&gt;&amp;&lt;![CDATA[x]]&gt;</EndToEndId>"), "adversarial e2e literal escape")
    check!(String.contains?(adv_xml, ~s(<IntrBkSttlmAmt Ccy="USD">123456789012345678901.23</IntrBkSttlmAmt>)), "adversarial huge amount exact decimal")
    check!(not String.contains?(adv_xml, "<script>"), "no raw <script> in XML")
    check!(not String.contains?(adv_xml, "<![CDATA["), "no raw CDATA in XML")

    {:ok, adv_parsed} = Iso20022.parse_pacs008(adv_xml)
    eq!(adv_parsed.debtor_name, adv_p.debtor.name, "adversarial debtor roundtrip")
    eq!(adv_parsed.creditor_name, adv_p.creditor.name, "adversarial creditor roundtrip")
    eq!(adv_parsed.end_to_end_id, adv_p.end_to_end_id, "adversarial e2e roundtrip")
    eq!(adv_parsed.amount_cents, adv_p.amount_cents, "adversarial huge amount exact integer")

    # Multi-line pretty-printed XML must parse cleanly
    ml_xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document>
      <GrpHdr>
        <MsgId>ML-1</MsgId>
      </GrpHdr>
      <CdtTrfTxInf>
        <PmtId>
          <EndToEndId>ML-E2E</EndToEndId>
        </PmtId>
        <IntrBkSttlmAmt Ccy="USD">42.50</IntrBkSttlmAmt>
        <Dbtr>
          <Nm>Multi
    Line</Nm>
        </Dbtr>
        <DbtrAgt><MmbId>021000021</MmbId></DbtrAgt>
        <CdtrAgt><MmbId>011000015</MmbId></CdtrAgt>
        <Cdtr>
          <Nm>Beta</Nm>
        </Cdtr>
      </CdtTrfTxInf>
    </Document>
    """

    {:ok, ml_parsed} = Iso20022.parse_pacs008(ml_xml)
    eq!(ml_parsed.msg_id, "ML-1", "multiline msg_id")
    eq!(ml_parsed.amount_cents, 4250, "multiline amount_cents")
    eq!(ml_parsed.debtor_name, "Multi\nLine", "multiline debtor_name")

    # Raw untrusted XML with nested tags, CDATA, and <script> must be rejected
    eq!(Iso20022.parse_pacs008("<MsgId>1</MsgId><EndToEndId>2</EndToEndId><IntrBkSttlmAmt Ccy=\"USD\">1.00</IntrBkSttlmAmt><Dbtr><Nm><![CDATA[Acme]]></Nm></Dbtr><Cdtr><Nm>B</Nm></Cdtr><DbtrAgt><MmbId>1</MmbId></DbtrAgt><CdtrAgt><MmbId>2</MmbId></CdtrAgt>"), {:error, {:missing, "Nm"}}, "raw CDATA rejected")
    eq!(Iso20022.parse_pacs008("<MsgId>1</MsgId><EndToEndId>2</EndToEndId><IntrBkSttlmAmt Ccy=\"USD\">1.00</IntrBkSttlmAmt><Dbtr><Nm>a<b>c</b></Nm></Dbtr><Cdtr><Nm>B</Nm></Cdtr><DbtrAgt><MmbId>1</MmbId></DbtrAgt><CdtrAgt><MmbId>2</MmbId></CdtrAgt>"), {:error, {:missing, "Nm"}}, "raw nested tag rejected")
    eq!(Iso20022.parse_pacs008("<MsgId>1</MsgId><EndToEndId>2</EndToEndId><IntrBkSttlmAmt Ccy=\"USD\">1.00</IntrBkSttlmAmt><Dbtr><Nm><script>alert(1)</script></Nm></Dbtr><Cdtr><Nm>B</Nm></Cdtr><DbtrAgt><MmbId>1</MmbId></DbtrAgt><CdtrAgt><MmbId>2</MmbId></CdtrAgt>"), {:error, {:missing, "Nm"}}, "raw script tag rejected")

    # Malicious currency attribute injection must be escaped on build and rejected on parse
    evil_p = Map.put(hd(payment_vectors()), :currency, ~s(USD" evil="1))
    evil_xml = Iso20022.pacs008(evil_p)
    check!(String.contains?(evil_xml, ~s(Ccy="USD&quot; evil=&quot;1")), "currency attribute escaped")
    check!(not String.contains?(evil_xml, ~s(evil="1)), "no raw attribute injection in XML")
    eq!(Iso20022.parse_pacs008(evil_xml), {:error, {:missing, "IntrBkSttlmAmt"}}, "parse rejects non-ISO currency")
    eq!(Iso20022.parse_pacs008(nil), {:error, :invalid_xml}, "parse_pacs008 rejects nil")

    a_iso = assertion_count()

    # 2. ISO 20022 camt.053 build, parse, balance math, XML escaping
    rep = camt_report_vector()
    camt_xml = Iso20022.camt053(rep)
    {:ok, parsed_camt} = Iso20022.parse_camt053(camt_xml)
    eq!(length(parsed_camt.entries), length(rep.entries), "camt053 entry count")

    for {got, exp} <- Enum.zip(parsed_camt.entries, rep.entries) do
      eq!(got.amount_cents, exp.amount_cents, "camt053.entry.amount_cents")
      eq!(got.direction, exp.direction, "camt053.entry.direction")
      eq!(got.end_to_end_id, exp.end_to_end_id, "camt053.entry.e2e_unescaped")
    end

    # Exact closing balance: 500_000 + 123_456 - 75_000 + 99 = 548_555 -> "5485.55" CRDT
    check!(String.contains?(camt_xml, "<Cd>CLBD</Cd></CdOrPrtry></Tp><Amt Ccy=\"USD\">5485.55</Amt><CdtDbtInd>CRDT</CdtDbtInd>"), "camt053 closing CRDT")

    # Negative closing balance (overdraft) check: 100 - 250 = -150 -> "1.50" DBIT
    od_xml = Iso20022.camt053(%{rep | opening_cents: 100, entries: [%{amount_cents: 250, direction: :debit, end_to_end_id: "OD-1", booked: "2026-12-18"}]})
    check!(String.contains?(od_xml, "<Cd>CLBD</Cd></CdOrPrtry></Tp><Amt Ccy=\"USD\">1.50</Amt><CdtDbtInd>DBIT</CdtDbtInd>"), "camt053 closing DBIT overdraft")
    # Bogus CdtDbtInd must be rejected instead of silently defaulting to :debit
    eq!(Iso20022.parse_camt053("<Ntry><Amt Ccy=\"USD\">1.00</Amt><CdtDbtInd>BOGUS</CdtDbtInd><EndToEndId>E1</EndToEndId></Ntry>"), {:error, {:invalid, "CdtDbtInd"}}, "camt053 rejects bogus CdtDbtInd")
    eq!(Iso20022.parse_camt053(:bad), {:error, :invalid_xml}, "parse_camt053 rejects non-binary")

    # Exact integer parse_amt checks
    eq!(Iso20022.parse_amt("0.00"), {:ok, 0}, "parse_amt 0.00")
    eq!(Iso20022.parse_amt("42"), {:ok, 4200}, "parse_amt whole")
    eq!(Iso20022.parse_amt("999999999.99"), {:ok, 99_999_999_999}, "parse_amt large exact")
    eq!(Iso20022.parse_amt(nil), {:error, {:invalid, "Amt"}}, "parse_amt rejects nil")
    eq!(Iso20022.parse_amt(123), {:error, {:invalid, "Amt"}}, "parse_amt rejects integer")

    # Malformed amounts must return exact {:error, {:invalid, "Amt"}} across parse_amt, parse_pacs008, parse_camt053
    bad_amts = ["1.5", "1.234", "abc", "", "-1.00", "+1.00", "12.ab"]

    for bad <- bad_amts do
      eq!(Iso20022.parse_amt(bad), {:error, {:invalid, "Amt"}}, "parse_amt rejects #{inspect(bad)}")

      bad_pacs =
        "<MsgId>M1</MsgId><EndToEndId>E1</EndToEndId>" <>
          "<IntrBkSttlmAmt Ccy=\"USD\">#{bad}</IntrBkSttlmAmt>" <>
          "<Dbtr><Nm>A</Nm></Dbtr><Cdtr><Nm>B</Nm></Cdtr>" <>
          "<DbtrAgt><MmbId>021000021</MmbId></DbtrAgt><CdtrAgt><MmbId>011000015</MmbId></CdtrAgt>"

      eq!(Iso20022.parse_pacs008(bad_pacs), {:error, {:invalid, "Amt"}}, "parse_pacs008 rejects malformed amt #{inspect(bad)}")

      bad_camt = "<Ntry><Amt Ccy=\"USD\">#{bad}</Amt><CdtDbtInd>CRDT</CdtDbtInd><EndToEndId>E1</EndToEndId></Ntry>"
      eq!(Iso20022.parse_camt053(bad_camt), {:error, {:invalid, "Amt"}}, "parse_camt053 rejects malformed amt #{inspect(bad)}")
    end

    # Multi-entry camt.053 must halt on a malformed second entry rather than dropping it
    good_then_bad_camt =
      "<Ntry><Amt Ccy=\"USD\">10.00</Amt><CdtDbtInd>CRDT</CdtDbtInd><EndToEndId>E-OK</EndToEndId></Ntry>" <>
        "<Ntry><Amt Ccy=\"USD\">1.234</Amt><CdtDbtInd>DBIT</CdtDbtInd><EndToEndId>E-BAD</EndToEndId></Ntry>"

    eq!(Iso20022.parse_camt053(good_then_bad_camt), {:error, {:invalid, "Amt"}}, "parse_camt053 halts on malformed 2nd entry")

    # Missing required fields in camt.053 entry must fail closed instead of crashing
    eq!(Iso20022.parse_camt053("<Ntry><CdtDbtInd>CRDT</CdtDbtInd><EndToEndId>E1</EndToEndId></Ntry>"), {:error, {:missing, "Amt"}}, "camt053 missing Amt")
    eq!(Iso20022.parse_camt053("<Ntry><Amt Ccy=\"USD\">1.00</Amt><EndToEndId>E1</EndToEndId></Ntry>"), {:error, {:missing, "CdtDbtInd"}}, "camt053 missing CdtDbtInd")
    eq!(Iso20022.parse_camt053("<Ntry><Amt Ccy=\"USD\">1.00</Amt><CdtDbtInd>CRDT</CdtDbtInd></Ntry>"), {:error, {:missing, "EndToEndId"}}, "camt053 missing EndToEndId")

    a_camt = assertion_count() - a_iso

    # 3. Rail selection matrix
    for {opts, expected, label} <- rail_matrix() do
      eq!(Rails.select(opts), expected, "rail:#{label}")
    end

    a_rails = assertion_count() - a_iso - a_camt

    # 4. ASA decision matrix
    for {auth, rule, exp_result, exp_reasons, label} <- asa_matrix() do
      d = Asa.decide(auth, rule)
      eq!(d["result"], exp_result, "asa:#{label}.result")
      eq!(d["reasons"], exp_reasons, "asa:#{label}.reasons")
      eq!(d["token"], auth["token"], "asa:#{label}.token")
      check!(is_integer(d["elapsed_us"]) and d["elapsed_us"] >= 0 and d["elapsed_us"] <= 100_000, "asa:#{label}.elapsed_us_within_budget")
      check!("TIMEOUT" not in d["reasons"], "asa:#{label}.no_timeout_within_budget")
      resp = Asa.response(d)
      eq!(resp, %{"result" => exp_result, "token" => auth["token"]}, "asa:#{label}.response")
    end

    # Non-map inputs must fail closed instead of raising FunctionClauseError
    base_rule = %{mccs: ["5411"], max_amount_cents: 50_000, countries: ["USA"]}
    for {bad_auth, bad_rule, label} <- [
          {nil, base_rule, "nil_auth"},
          {"bad", base_rule, "string_auth"},
          {[], base_rule, "list_auth"},
          {%{"token" => "tok-bad"}, nil, "nil_rule"},
          {%{"token" => "tok-bad"}, :bad, "atom_rule"}
        ] do
      d = Asa.decide(bad_auth, bad_rule)
      eq!(d["result"], "DECLINED", "asa:non_map:#{label}.result")
      eq!(d["reasons"], ["INVALID_INPUT"], "asa:non_map:#{label}.reasons")
      check!(is_integer(d["elapsed_us"]) and d["elapsed_us"] >= 0, "asa:non_map:#{label}.elapsed_us")
    end

    a_asa = assertion_count() - a_iso - a_camt - a_rails

    # 5. Cross-product: payments × rails × ASA rules (only positive amounts)
    pos_payments = Enum.filter(payment_vectors(), &(&1.amount_cents > 0))
    speeds = [:instant, :same_day, :standard, :high_value]
    rules = [
      %{mccs: ["5411"], max_amount_cents: 100_000_000, countries: ["USA"]},
      %{mccs: ["5411"], max_amount_cents: nil, countries: ["USA"]},
      %{mccs: ["5411"], countries: ["USA"]}
    ]

    cross_cells =
      for p <- pos_payments, sp <- speeds, rule <- rules do
        xml = Iso20022.pacs008(p)
        {:ok, parsed} = Iso20022.parse_pacs008(xml)
        {:ok, rail} = Rails.select(%{amount_cents: parsed.amount_cents, speed: sp})
        auth = %{"token" => parsed.msg_id, "mcc" => "5411", "amount" => parsed.amount_cents, "merchant" => %{"country" => "USA"}}
        d = Asa.decide(auth, rule)
        exp_rail =
          case {sp, parsed.amount_cents <= 100_000_000} do
            {:instant, true} -> :fednow
            {:same_day, true} -> :same_day_ach
            {:standard, true} -> :ach
            _ -> :fedwire
          end

        exp_ok = is_integer(rule[:max_amount_cents]) and parsed.amount_cents <= rule[:max_amount_cents]
        exp = if exp_ok, do: "APPROVED", else: "DECLINED"
        exp_reasons = if exp_ok, do: [], else: ["AMOUNT_MISMATCH"]
        eq!(d["result"], exp, "cross:#{p.msg_id}:#{sp}")
        eq!(d["reasons"], exp_reasons, "cross:#{p.msg_id}:#{sp}.reasons")
        eq!(rail, exp_rail, "cross:#{p.msg_id}:#{sp}.exact_rail")
        {parsed.msg_id, sp, rail, d["result"]}
      end

    a_cross = assertion_count() - a_iso - a_camt - a_rails - a_asa

    %{
      pacs008: a_iso,
      camt053: a_camt,
      rails: a_rails,
      asa: a_asa,
      cross_product: a_cross,
      cross_cells: length(cross_cells),
      total: assertion_count()
    }
  end
end

# ---- Execute ----

IO.puts("=== JTBD-Armstrong-05: Treasury ISO 20022 x Rails x ASA Benchmark ===")
IO.puts("Elixir #{System.version()} | OTP #{System.otp_release()} | schedulers=#{System.schedulers_online()}")
IO.puts("")

counts = TreasuryBench.verify_all!()

IO.puts("Correctness & Assertions:")
IO.puts("  pacs.008 build/parse/escaping : #{counts.pacs008} assertions OK")
IO.puts("  camt.053 build/parse/balances : #{counts.camt053} assertions OK")
IO.puts("  Rails selection matrix        : #{counts.rails} assertions OK (#{length(TreasuryBench.rail_matrix())} cases)")
IO.puts("  ASA decision matrix           : #{counts.asa} assertions OK (#{length(TreasuryBench.asa_matrix())} cases)")
IO.puts("  Cross-product JTBD matrix     : #{counts.cross_product} assertions OK (#{counts.cross_cells} cells)")
IO.puts("  TOTAL ASSERTIONS PASSED       : #{counts.total}")
IO.puts("")

IO.puts("Latency & Throughput Benchmarks:")
p_vec = hd(TreasuryBench.payment_vectors())
p_xml = Iso20022.pacs008(p_vec)
camt_vec = TreasuryBench.camt_report_vector()
camt_xml = Iso20022.camt053(camt_vec)
rails_in = TreasuryBench.rail_matrix() |> Enum.map(&elem(&1, 0)) |> List.to_tuple()
rails_n = tuple_size(rails_in)
asa_in = TreasuryBench.asa_matrix() |> Enum.map(fn {a, r, _, _, _} -> {a, r} end) |> List.to_tuple()
asa_n = tuple_size(asa_in)
e2e_rule = %{mccs: ["5411"], max_amount_cents: 100_000_000, countries: ["USA"]}
e2e_payments = TreasuryBench.payment_vectors() |> Enum.filter(&(&1.amount_cents > 0)) |> List.to_tuple()
e2e_n = tuple_size(e2e_payments)

TreasuryBench.run_bench("pacs.008 build (XML + escape)", 500, 10_000, fn _ ->
  Iso20022.pacs008(p_vec)
end)

TreasuryBench.run_bench("pacs.008 parse (regex + unesc)", 500, 10_000, fn _ ->
  {:ok, _} = Iso20022.parse_pacs008(p_xml)
end)

TreasuryBench.run_bench("camt.053 build (3 entries + balances)", 500, 10_000, fn _ ->
  Iso20022.camt053(camt_vec)
end)

TreasuryBench.run_bench("camt.053 parse (3 entries)", 500, 10_000, fn _ ->
  {:ok, _} = Iso20022.parse_camt053(camt_xml)
end)

TreasuryBench.run_bench("Rails.select (matrix cycle)", 1_000, 50_000, fn i ->
  Rails.select(elem(rails_in, rem(i, rails_n)))
end)

TreasuryBench.run_bench("Asa.decide + response (matrix cycle)", 1_000, 50_000, fn i ->
  {auth, rule} = elem(asa_in, rem(i, asa_n))
  d = Asa.decide(auth, rule)
  Asa.response(d)
end)

TreasuryBench.run_bench("E2E JTBD: pacs008->parse->rail->ASA", 500, 10_000, fn i ->
  p = elem(e2e_payments, rem(i, e2e_n))
  xml = Iso20022.pacs008(p)
  {:ok, parsed} = Iso20022.parse_pacs008(xml)
  {:ok, _rail} = Rails.select(%{amount_cents: parsed.amount_cents, speed: :instant})
  auth = %{"token" => parsed.msg_id, "mcc" => "5411", "amount" => parsed.amount_cents, "merchant" => %{"country" => "USA"}}
  d = Asa.decide(auth, e2e_rule)
  Asa.response(d)
end)

IO.puts("")
IO.puts("Status: PASS")
