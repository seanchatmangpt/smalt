# Vendor-Exit Drill Cross-Product JTBD Benchmark
#
# Self-contained Elixir benchmark loading all modules directly from:
#   /Users/sac/smalt/adapters/exposure_lens/lib/**/*.ex
#
# Usage:
#   elixir /Users/sac/smalt/bench/jtbd/vendor_exit_drill_bench.exs

lib_dir = "/Users/sac/smalt/adapters/exposure_lens/lib"

load_order = [
  "exposure_lens.ex",
  "exposure_lens/clock_port.ex",
  "exposure_lens/wire_codec.ex",
  "exposure_lens/clean_room_ledger.ex",
  "exposure_lens/metering_tap.ex",
  "exposure_lens/exposure_gate.ex",
  "exposure_lens/role_fence.ex",
  "exposure_lens/disclosure_sealer.ex",
  "exposure_lens/exit_safety_gate.ex",
  "exposure_lens/policy_loader.ex",
  "exposure_lens/dossier_server.ex"
]

loaded_files =
  Enum.map(load_order, fn rel ->
    path = Path.join(lib_dir, rel)
    Code.compile_file(path)
    path
  end)

# Ensure any extra .ex files in lib_dir are also compiled if added later.
all_ex_files =
  Path.wildcard(Path.join(lib_dir, "**/*.ex"))
  |> Enum.sort()

extra_files = all_ex_files -- loaded_files
Enum.each(extra_files, &Code.compile_file/1)

alias ExposureLens.{
  DisclosureSealer,
  DossierServer,
  ExitSafetyGate,
  ExposureGate,
  MeteringTap,
  RoleFence
}

defmodule VendorExitDrillBench do
  @moduledoc false

  def assert_eq!(actual, expected, label) do
    if actual !== expected do
      raise "ASSERTION FAILED [#{label}]: expected #{inspect(expected)}, got #{inspect(actual)}"
    end
  end

  def assert_true!(cond_val, label) do
    if cond_val !== true do
      raise "ASSERTION FAILED [#{label}]: expected true, got #{inspect(cond_val)}"
    end
  end

  def make_ni_sha512(data) when is_binary(data) do
    "ni:///sha-512;" <> Base.url_encode64(:crypto.hash(:sha512, data), padding: false)
  end

  def percentile(sorted, p) do
    n = length(sorted)
    idx = trunc(Float.ceil(p / 100.0 * n)) - 1
    idx = max(0, min(n - 1, idx))
    Enum.at(sorted, idx)
  end

  def bench(name, iterations, warmup, fun) do
    # Warmup
    if warmup > 0 do
      for i <- 1..warmup, do: fun.(i)
    end

    # Measured run (per-iteration wall latency in nanoseconds)
    total_start = System.monotonic_time(:nanosecond)

    latencies_ns =
      for i <- (warmup + 1)..(warmup + iterations) do
        t0 = System.monotonic_time(:nanosecond)
        fun.(i)
        System.monotonic_time(:nanosecond) - t0
      end

    total_ns = System.monotonic_time(:nanosecond) - total_start
    sorted_us = latencies_ns |> Enum.map(&(&1 / 1000.0)) |> Enum.sort()
    ops_sec = iterations / (total_ns / 1_000_000_000.0)
    p50 = percentile(sorted_us, 50)
    p95 = percentile(sorted_us, 95)
    p99 = percentile(sorted_us, 99)

    %{
      name: name,
      iterations: iterations,
      total_ms: Float.round(total_ns / 1_000_000.0, 2),
      ops_sec: Float.round(ops_sec, 1),
      p50_us: Float.round(p50, 2),
      p95_us: Float.round(p95, 2),
      p99_us: Float.round(p99, 2)
    }
  end

  def verify_aod2!(wal_path, aod2_path, expected_epoch) do
    wal_bytes = File.read!(wal_path)
    aod2_bytes = File.read!(aod2_path)
    assert_eq!(byte_size(aod2_bytes), 4_800, "aod2 size == 4800B")

    <<"AOD2\0\0\0\0", epoch::unsigned-big-64, digest::binary-size(64), _pad::binary>> =
      aod2_bytes

    assert_eq!(epoch, expected_epoch, "aod2 epoch matches lease_epoch")
    assert_eq!(digest, :crypto.hash(:sha512, wal_bytes), "aod2 sha512 matches wal bytes")
    :ok
  end

  def hard_kill!(pid) do
    Process.unlink(pid)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^ref, :process, ^pid, :killed} -> :ok
    after
      2_000 -> raise "DossierServer failed to terminate after :kill"
    end
  end

  def format_row(r) do
    :io_lib.format(
      "~-38s | ~8B | ~11.1f | ~8.2f | ~8.2f | ~8.2f | ~7.2f",
      [r.name, r.iterations, r.ops_sec, r.p50_us, r.p95_us, r.p99_us, r.total_ms]
    )
    |> IO.iodata_to_binary()
  end

  def run do
    IO.puts("======================================================================================================")
    IO.puts("  SMALT Vendor-Exit Drill Cross-Product JTBD Benchmark (Elixir #{System.version()} / OTP #{System.otp_release()})")
    IO.puts("  Modules loaded directly from /Users/sac/smalt/adapters/exposure_lens/lib/**/*.ex")
    IO.puts("======================================================================================================")

    digest_a = make_ni_sha512("vendor-exit-drill-canonical-graph-v1")
    digest_b = make_ni_sha512("vendor-exit-drill-drifted-graph-v2")
    assert_eq!(byte_size(digest_a), 100, "canonical ni:///sha-512 length")
    assert_eq!(byte_size(digest_b), 100, "drifted ni:///sha-512 length")

    valid_review_attrs = %{
      reviewing_executive: "exec-cfo-002",
      assurance_principal: "audit-ext-003",
      ias36_epoch: 10,
      ias37_epoch: 12,
      includes_future_operating_losses: false,
      lease_class: :LEASE_SCOPE,
      accounting_standard: :ASC_842,
      now_utc: "2027-01-15T00:00:00Z",
      eu_switching_fee_minor: 0,
      bundle_parent_commitment_ref: "urn:smalt:bundle:parent-001",
      incentive_clawback_expiry_utc: "2027-06-30T00:00:00Z",
      sla_indemnity_delta_minor: 0,
      entity_scope_id: "ent-us-01",
      execution_moved_local: true,
      tax_nexus_reviewed: true,
      prepaid_credit_remaining_minor: 250_000,
      prepaid_credit_expiry_utc: "2027-03-01T00:00:00Z",
      credit_forfeiture_flagged: true
    }

    valid_channels = [
      %{channel: :board, source_graph_sha512: digest_a, exposure_minor: 1_250_000},
      %{channel: :earnings, source_graph_sha512: digest_a, exposure_minor: 1_250_000},
      %{channel: :filing, source_graph_sha512: digest_a, exposure_minor: 1_250_000}
    ]

    leak_channel = %{
      channel: :board,
      source_graph_sha512: digest_a,
      nested: [%{ok: true}, {:meta, %{"session_token" => "secret-leak"}}]
    }

    valid_counsel = %{
      claims_certified_opinion: true,
      human_counsel_approved: true,
      counsel_principal_id: "counsel-gc-004"
    }

    tmp_root =
      Path.join(
        System.tmp_dir!(),
        "smalt_vendor_exit_bench_#{System.system_time(:nanosecond)}_#{:erlang.unique_integer([:positive, :monotonic])}"
      )

    File.mkdir_p!(tmp_root)

    try do
      # 1. MeteringTap benchmark
      tap_table = :exposure_lens_jtbd_bench_tap
      MeteringTap.start_table(tap_table)
      tap_iters = 5_000

      r_metering =
        bench("1. MeteringTap (D/P/B + 0xEA0E)", tap_iters, 200, fn i ->
          cid = "cid-bench-#{rem(i, 8)}"
          {:ok, _} = MeteringTap.record_call(cid, :DIRECT, 1, tap_table)
          {:ok, _} = MeteringTap.record_call(cid, :PROXIED, 2, tap_table)
          {:ok, _} = MeteringTap.record_call(cid, :BATCH, 3, tap_table)
          assert_eq!(MeteringTap.record_call(cid, nil, 1, tap_table), {:error, {0xEA0E, :missing_origin_class}}, "0xEA0E nil origin")
          assert_eq!(MeteringTap.record_call(cid, :UNKNOWN, 1, tap_table), {:error, {0xEA0E, :missing_origin_class}}, "0xEA0E unknown origin")
          assert_eq!(MeteringTap.record_call(cid, :DIRECT, -1, tap_table), {:error, {0xE896, :invalid_call_count}}, "0xE896 negative count")
        end)

      # Verify exact ETS counter totals across warmup + measured runs
      total_rounds = 200 + tap_iters
      summed =
        Enum.reduce(0..7, %{direct: 0, proxied: 0, batch: 0, total: 0}, fn b, acc ->
          s = MeteringTap.snapshot("cid-bench-#{b}", tap_table)
          %{
            direct: acc.direct + s.direct,
            proxied: acc.proxied + s.proxied,
            batch: acc.batch + s.batch,
            total: acc.total + s.total
          }
        end)

      assert_eq!(summed.direct, total_rounds * 1, "MeteringTap DIRECT total")
      assert_eq!(summed.proxied, total_rounds * 2, "MeteringTap PROXIED total")
      assert_eq!(summed.batch, total_rounds * 3, "MeteringTap BATCH total")
      assert_eq!(summed.total, total_rounds * 6, "MeteringTap grand total")

      # 2. ExposureGate benchmark
      r_exposure =
        bench("2. ExposureGate (full 5-axis)", 2_000, 100, fn _i ->
          assert_eq!(ExposureGate.traffic_bps(12_500, 50_000), {:ok, 25_000}, "traffic_bps exact")
          assert_eq!(ExposureGate.traffic_bps(1.5, 10), {:error, {0xE896, :binary_float_forbidden}}, "traffic_bps float refusal")
          assert_eq!(ExposureGate.check_retirement(%{drop_trigger_open: false}), :ok, "retirement ok")
          assert_eq!(ExposureGate.check_retirement(%{drop_trigger_open: true}), {:error, {0xEA01, :retirement_blocked_on_open_drop_trigger}}, "retirement blocked")
          assert_eq!(ExposureGate.check_ias_ordering(%{ias36_epoch: 10, ias37_epoch: 12}), :ok, "IAS 36->37 ok")
          assert_eq!(ExposureGate.check_ias_ordering(%{ias36_epoch: 12, ias37_epoch: 10}), {:error, {0xEA03, :ias37_before_ias36}}, "IAS 36->37 reversed")
          assert_eq!(ExposureGate.check_ias_ordering(%{ias36_epoch: 10, ias37_epoch: 12, includes_future_operating_losses: true}), {:error, {0xEA03, :future_operating_losses_forbidden}}, "IAS future losses")
          assert_eq!(ExposureGate.route_lease_classification(:LEASE_SCOPE, :ASC_842), {:ok, :LEASE_SCOPE}, "ASC 842 ok")
          assert_eq!(ExposureGate.route_lease_classification(:NON_LEASE_SERVICE, :ASC_420_10), {:ok, :NON_LEASE_SERVICE}, "ASC 420-10 ok")
          assert_eq!(ExposureGate.route_lease_classification(:LEASE_SCOPE, :ASC_420_10), {:error, {0xEA06, :lease_scope_routed_to_asc_420}}, "ASC 842/420 collision")
          assert_eq!(ExposureGate.check_maturity_sum(400_000, 850_000, 1_250_000), :ok, "Item 303 ok")
          assert_eq!(ExposureGate.check_maturity_sum(400_000, 850_001, 1_250_000), {:error, {0xE896, :maturity_sum_mismatch}}, "Item 303 mismatch")
          assert_eq!(ExposureGate.check_eu_switching_fee("2027-01-12T00:00:00Z", 0), :ok, "EU Art. 29 zero post-cutoff")
          assert_eq!(ExposureGate.check_eu_switching_fee("2027-01-12T00:00:00Z", 1), {:error, {0xEA09, :eu_switching_fee_forbidden_post_cutoff}}, "EU Art. 29 fee post-cutoff")
          assert_eq!(ExposureGate.check_eu_switching_fee("2027-01-11T23:59:59Z", 500, early_termination_penalty_minor: 100), {:error, {0xEA09, :missing_recital_89_proportionality_review}}, "Recital 89")
          assert_eq!(ExposureGate.check_auto_renewal_notice(%{now_utc: "2027-01-01T00:00:00Z", renewal_cutoff_utc: "2027-01-20T00:00:00Z", auto_renewal_notice_days: 30, operator_acknowledged: true}), :ok, "auto-renewal acked")
          assert_eq!(ExposureGate.check_auto_renewal_notice(%{now_utc: "2027-01-01T00:00:00Z", renewal_cutoff_utc: "2027-01-20T00:00:00Z", auto_renewal_notice_days: 30, operator_acknowledged: false}), {:error, {0xEA0D, :auto_renewal_notice_window_unacknowledged}}, "auto-renewal unacked")
          assert_eq!(ExposureGate.check_bundle_exit_completeness(valid_review_attrs), :ok, "bundle complete")
          assert_eq!(ExposureGate.check_bundle_exit_completeness(Map.delete(valid_review_attrs, :bundle_parent_commitment_ref)), {:error, {0xEA0C, :missing_bundle_parent_ref}}, "bundle missing parent")
          assert_eq!(ExposureGate.check_tax_and_credits(valid_review_attrs), :ok, "tax/credit ok")
          assert_eq!(ExposureGate.check_tax_and_credits(%{execution_moved_local: true, tax_nexus_reviewed: false}), {:error, {0xEA0F, :tax_nexus_review_required}}, "tax nexus refusal")
          assert_eq!(ExposureGate.check_tax_and_credits(%{prepaid_credit_remaining_minor: 100, prepaid_credit_expiry_utc: "2027-02-01T00:00:00Z", now_utc: "2027-01-15T00:00:00Z", credit_forfeiture_flagged: false}), {:error, {0xEA0F, :expiring_prepaid_credit_unflagged}}, "credit expiry refusal")
        end)

      # 3. RoleFence benchmark
      r_role =
        bench("3. RoleFence (3-role + waiver + op)", 5_000, 200, fn _i ->
          assert_eq!(RoleFence.validate_three_roles("sig-001", "exec-002", "aud-003"), :ok, "disjoint 3-role")
          assert_eq!(RoleFence.validate_three_roles("sig-001", "sig-001", "aud-003"), {:error, {0xE541, :roles_must_be_disjoint}}, "role collision")
          assert_eq!(RoleFence.check_waiver("sig-001", "exec-002"), :ok, "cross-role waiver")
          assert_eq!(RoleFence.check_waiver("sig-001", "sig-001"), {:error, {0xEA08, :self_waiver_forbidden}}, "anti-self-waiver")
          assert_eq!(RoleFence.check_human_opinion(valid_counsel), :ok, "human opinion ok")
          assert_eq!(RoleFence.check_human_opinion(%{claims_certified_opinion: true, human_counsel_approved: false}), {:error, {0xEA0A, :unsigned_certified_opinion_forbidden}}, "unsigned opinion refusal")
        end)

      # 4. DisclosureSealer benchmark
      r_disclosure =
        bench("4. DisclosureSealer (SHA-512 + leak)", 2_000, 100, fn _i ->
          assert_eq!(DisclosureSealer.verify_cross_channel_lock(valid_channels), {:ok, digest_a}, "cross-channel lock ok")
          drifted = [hd(valid_channels), %{channel: :earnings, source_graph_sha512: digest_b}]
          assert_eq!(DisclosureSealer.verify_cross_channel_lock(drifted), {:error, {0xEA07, :cross_channel_digest_mismatch}}, "cross-channel drift refusal")
          assert_eq!(DisclosureSealer.verify_no_vault_leak(%{channels: valid_channels}), :ok, "clean payload ok")
          assert_eq!(DisclosureSealer.verify_no_vault_leak(leak_channel), {:error, {0xE549, :g_vault_leak_detected}}, "recursive vault leak refusal")
        end)

      # 5. ExitSafetyGate benchmark
      ready_exit = %{
        preservation_hold_active: false,
        worm_parity_verified: true,
        gdpr_art28_receipt_verified: true,
        key_exportable_verified: true,
        idp_fallback_tested: true
      }

      r_exit =
        bench("5. ExitSafetyGate (WORM/GDPR/key/hold)", 5_000, 200, fn _i ->
          assert_eq!(ExitSafetyGate.check_teardown(ready_exit), :ok, "teardown ok")
          assert_eq!(ExitSafetyGate.check_teardown(%{ready_exit | worm_parity_verified: false}), {:error, {0xEA11, :worm_parity_unverified}}, "WORM parity refusal")
          assert_eq!(ExitSafetyGate.check_teardown(%{ready_exit | gdpr_art28_receipt_verified: false}), {:error, {0xEA11, :missing_gdpr_art28_receipt}}, "GDPR Art. 28 refusal")
          assert_eq!(ExitSafetyGate.check_teardown(%{ready_exit | preservation_hold_active: true}), {:error, {0xEA12, :preservation_hold_active}}, "teardown hold refusal")
          assert_eq!(ExitSafetyGate.check_cutover(ready_exit), :ok, "cutover ok")
          assert_eq!(ExitSafetyGate.check_cutover(%{ready_exit | key_exportable_verified: false}), {:error, {0xEA13, :non_exportable_keys}}, "key exportability refusal")
          assert_eq!(ExitSafetyGate.check_cutover(%{ready_exit | idp_fallback_tested: false}), {:error, {0xEA13, :idp_fallback_untested}}, "IdP fallback refusal")
          assert_eq!(ExitSafetyGate.check_destructive_op(ready_exit), :ok, "destructive ok")
          assert_eq!(ExitSafetyGate.check_destructive_op(%{preservation_hold_active: true}), {:error, {0xEA12, :preservation_hold_active}}, "destructive hold refusal")
        end)

      # 6. DossierServer full FSM + hard kill + atomic WAL/AOD2 recovery
      r_dossier =
        bench("6. DossierServer (FSM+kill+WAL/AOD2)", 200, 20, fn i ->
          wal_path = Path.join(tmp_root, "dossier_#{i}.wal")
          aod2_path = Path.join(tmp_root, "dossier_#{i}.aod2")

          opts = [
            dossier_id: "dos-jtbd-#{i}",
            original_signatory: "sig-orig-001",
            preservation_hold_active: false,
            worm_parity_verified: true,
            gdpr_art28_receipt_verified: true,
            key_exportable_verified: true,
            idp_fallback_tested: true,
            wal_path: wal_path,
            aod2_path: aod2_path
          ]

          {:ok, pid} = DossierServer.start_link(opts)
          assert_eq!(DossierServer.get_state(pid).lease_epoch, 0, "initial epoch 0")
          assert_eq!(DossierServer.attempt_waiver(pid, "sig-orig-001"), {:error, {0xEA08, :self_waiver_forbidden}}, "FSM self-waiver refused")
          assert_eq!(DossierServer.seal_disclosure(pid, valid_channels), {:error, {0xE546, :invalid_epoch_or_phase}}, "FSM out-of-order seal refused")
          assert_eq!(DossierServer.get_state(pid).lease_epoch, 0, "refusals never advance epoch")

          assert_eq!(DossierServer.complete_review(pid, valid_review_attrs), {:ok, 1}, "OPEN->REVIEWED epoch 1")
          assert_eq!(DossierServer.seal_disclosure(pid, [leak_channel]), {:error, {0xE549, :g_vault_leak_detected}}, "vault leak blocks seal")
          assert_eq!(DossierServer.get_state(pid).lease_epoch, 1, "seal refusal leaves epoch 1")

          assert_eq!(
            DossierServer.seal_disclosure(pid, valid_channels),
            {:ok, %{epoch: 2, source_graph_sha512: digest_a}},
            "REVIEWED->DISCLOSURE_SEALED epoch 2"
          )

          assert_eq!(
            DossierServer.attest_close(pid, %{claims_certified_opinion: true, human_counsel_approved: false}),
            {:error, {0xEA0A, :unsigned_certified_opinion_forbidden}},
            "unsigned opinion blocks close"
          )

          assert_eq!(
            DossierServer.attest_close(pid, valid_counsel),
            {:ok, %{phase: :CLOSED_ATTESTED, epoch: 3}},
            "DISCLOSURE_SEALED->CLOSED_ATTESTED epoch 3"
          )

          verify_aod2!(wal_path, aod2_path, 3)

          # Hard kill + atomic WAL/AOD2 recovery
          hard_kill!(pid)
          {:ok, pid2} = DossierServer.start_link(opts)
          rec = DossierServer.get_state(pid2)
          assert_eq!(rec.phase, :CLOSED_ATTESTED, "recovered phase CLOSED_ATTESTED")
          assert_eq!(rec.lease_epoch, 3, "recovered epoch 3")
          assert_eq!(rec.source_graph_sha512, digest_a, "recovered digest")
          assert_eq!(length(rec.history), 3, "recovered history length")
          verify_aod2!(wal_path, aod2_path, 3)

          # Preservation hold freeze test on recovered server
          assert_eq!(DossierServer.engage_preservation_hold(pid2, "hold-legal-001"), {:ok, 4}, "hold engaged epoch 4")
          assert_eq!(DossierServer.attempt_delete(pid2), {:error, {0xEA12, :preservation_hold_active}}, "delete frozen by hold")
          assert_eq!(DossierServer.get_state(pid2).lease_epoch, 4, "hold refusal leaves epoch 4")

          hard_kill!(pid2)
          File.rm(wal_path)
          File.rm(aod2_path)
        end)

      # 7. Full End-to-End Cross-Product JTBD
      e2e_table = :exposure_lens_jtbd_e2e_tap
      MeteringTap.start_table(e2e_table)

      r_e2e =
        bench("7. Full Cross-Product JTBD E2E", 100, 10, fn i ->
          cid = "jtbd-e2e-#{i}"
          wal_path = Path.join(tmp_root, "e2e_#{i}.wal")
          aod2_path = Path.join(tmp_root, "e2e_#{i}.aod2")

          {:ok, _} = MeteringTap.record_call(cid, :DIRECT, 100, e2e_table)
          {:ok, _} = MeteringTap.record_call(cid, :PROXIED, 50, e2e_table)
          {:ok, _} = MeteringTap.record_call(cid, :BATCH, 25, e2e_table)
          snap = MeteringTap.snapshot(cid, e2e_table)
          assert_eq!(snap.total, 175, "E2E metering total")

          {:ok, bps} = ExposureGate.traffic_bps(snap.total, 1_000)
          assert_eq!(bps, 17_500, "E2E traffic bps")
          :ok = ExposureGate.check_maturity_sum(500_000, 750_000, 1_250_000)
          :ok = ExposureGate.check_auto_renewal_notice(%{now_utc: "2027-01-15T00:00:00Z", renewal_cutoff_utc: "2027-02-01T00:00:00Z", auto_renewal_notice_days: 30, operator_acknowledged: true})
          :ok = RoleFence.validate_three_roles("sig-orig-001", "exec-cfo-002", "audit-ext-003")
          {:ok, ^digest_a} = DisclosureSealer.verify_cross_channel_lock(valid_channels)
          :ok = DisclosureSealer.verify_no_vault_leak(%{channels: valid_channels})
          :ok = ExitSafetyGate.check_teardown(ready_exit)
          :ok = ExitSafetyGate.check_cutover(ready_exit)

          opts = [
            dossier_id: cid,
            original_signatory: "sig-orig-001",
            preservation_hold_active: false,
            worm_parity_verified: true,
            gdpr_art28_receipt_verified: true,
            key_exportable_verified: true,
            idp_fallback_tested: true,
            wal_path: wal_path,
            aod2_path: aod2_path
          ]

          {:ok, pid} = DossierServer.start_link(opts)
          {:ok, 1} = DossierServer.complete_review(pid, valid_review_attrs)
          {:ok, %{epoch: 2, source_graph_sha512: ^digest_a}} = DossierServer.seal_disclosure(pid, valid_channels)
          {:ok, %{phase: :CLOSED_ATTESTED, epoch: 3}} = DossierServer.attest_close(pid, valid_counsel)
          verify_aod2!(wal_path, aod2_path, 3)

          hard_kill!(pid)
          {:ok, pid2} = DossierServer.start_link(opts)
          rec = DossierServer.get_state(pid2)
          assert_eq!(rec.phase, :CLOSED_ATTESTED, "E2E recovered phase")
          assert_eq!(rec.lease_epoch, 3, "E2E recovered epoch")
          hard_kill!(pid2)
          File.rm(wal_path)
          File.rm(aod2_path)
        end)

      results = [r_metering, r_exposure, r_role, r_disclosure, r_exit, r_dossier, r_e2e]

      IO.puts("")
      IO.puts(
        :io_lib.format(
          "~-38s | ~8s | ~11s | ~8s | ~8s | ~8s | ~7s",
          ["Stage", "Iters", "ops/sec", "p50 us", "p95 us", "p99 us", "ms"]
        )
        |> IO.iodata_to_binary()
      )

      IO.puts(String.duplicate("-", 102))
      Enum.each(results, fn r -> IO.puts(format_row(r)) end)
      IO.puts(String.duplicate("-", 102))
      IO.puts("INVARIANTS: ALL PASSED (0 failures)")
      IO.puts("CLEANUP: temp dir removed")
    after
      File.rm_rf(tmp_root)
    end
  end
end

VendorExitDrillBench.run()
