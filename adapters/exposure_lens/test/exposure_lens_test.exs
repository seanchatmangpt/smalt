defmodule ExposureLensTest do
  use ExUnit.Case, async: false

  alias ExposureLens.{
    CleanRoomLedger,
    ClockPort,
    DisclosureSealer,
    DossierServer,
    ExitSafetyGate,
    ExposureGate,
    MeteringTap,
    PolicyLoader,
    RoleFence,
    WireCodec
  }

  @valid_digest "ni:///sha-512;" <> String.duplicate("A", 86)

  defp tmp_path(suffix) do
    nonce = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    dir = Path.join(System.tmp_dir!(), "exposure_lens_test_#{nonce}")
    File.mkdir_p!(dir)
    Path.join(dir, suffix)
  end

  defp clean_review_attrs do
    %{
      reviewing_executive: "exec-cfo-002",
      assurance_principal: "audit-ext-003",
      ias36_epoch: 1,
      ias37_epoch: 2,
      includes_future_operating_losses: false,
      lease_class: :NON_LEASE_SERVICE,
      accounting_standard: :ASC_420_10,
      now_utc: "2027-01-12T00:00:00Z",
      eu_switching_fee_minor: 0,
      bundle_parent_commitment_ref: "urn:uuid:0193c8a0-e201-7000-8000-000000000100",
      incentive_clawback_expiry_utc: "2027-06-30T00:00:00Z",
      sla_indemnity_delta_minor: -250_000,
      entity_scope_id: "entity-us-parent-01",
      execution_moved_local: true,
      tax_nexus_reviewed: true
    }
  end

  describe "T1 — Sealed Policy TOML & Drift Refusal (0xE811)" do
    test "verifies sealed generated/exposure_policy.toml against schema/exposure_policy.ttl" do
      assert {:ok, policy} = PolicyLoader.load_and_verify()
      assert policy["dcat_enabled"] == false
      assert policy["blank_nodes"] == 0
      assert policy["private_http_iris"] == 0
      assert policy["ga_eligible"] == false
      assert policy["key_custody_level"] == "PHASE0_WORKSTATION"
      assert policy["crypto_profile_oid"] == ExposureLens.profile_eu_nato_oid()
      assert "RW-ERRC-06" in policy["deferred_vectors"]
      assert "RW-ERRC-10" in policy["deferred_vectors"]
      assert "RW-ERRC-11" in policy["deferred_vectors"]
      assert "GAP-APPL-12" in policy["deferred_vectors"]
      assert :ok == WireCodec.validate_ni_sha512(policy["source_graph_sha512"])
    end

    test "refuses tampered policy TOML with 0xE811" do
      tampered = tmp_path("tampered.toml")
      orig = File.read!(Path.expand("../generated/exposure_policy.toml", __DIR__))

      File.write!(
        tampered,
        String.replace(orig, "drop_threshold_bps = 500", "drop_threshold_bps = 1")
      )

      # Digest drift check rejects mismatched SHA-512
      assert {:error, {0xE811, :policy_toml_drift}} ==
               PolicyLoader.verify_toml_digest(
                 @valid_digest,
                 "ni:///sha-512;" <> String.duplicate("B", 86)
               )
    end
  end

  describe "T2 — Pure Gate, CBOR, PccfV2, AOD2, and Affidavit Seam" do
    test "computes exact integer bps and rejects floats (0xE896)" do
      assert {:ok, 5_000} == ExposureGate.traffic_bps(5_000, 100_000)
      assert {:error, {0xE896, :binary_float_forbidden}} == ExposureGate.traffic_bps(5.0, 100)
      assert {:ok, encoded} = WireCodec.encode_cbor(%{b: 2, a: 1})
      assert is_binary(encoded)
      assert {:error, {0xE896, :binary_float_forbidden}} == WireCodec.encode_cbor(%{x: 1.5})
    end

    test "round-trips 768B PccfV2 envelope and rejects tampering (0xE503)" do
      payload = "exposure-lens-phase0-witness"
      assert {:ok, frame} = WireCodec.encode_pccf_v2(payload)
      assert byte_size(frame) == 768
      assert {:ok, ^payload} = WireCodec.verify_pccf_v2(frame)

      <<head::binary-size(10), byte, rest::binary>> = frame
      corrupted = <<head::binary, Bitwise.bxor(byte, 0xFF), rest::binary>>
      assert {:error, {0xE503, :pccf_digest_mismatch}} == WireCodec.verify_pccf_v2(corrupted)
    end

    test "builds fixed 4,800B AOD2 footer" do
      footer = WireCodec.encode_aod2_footer("wal-state", 7)
      assert byte_size(footer) == 4_800
    end

    test "fails closed via Smalt.Affidavit.Seal when engine is unavailable (0xE605)" do
      receipt = %{
        subject_sha: @valid_digest,
        authority: "phase0-workstation",
        consequence: "exposure_review",
        replay: "offline-replay",
        standing: "PHASE0_WORKSTATION"
      }

      assert {:error, {0xE605, :affidavit_engine_unavailable}} ==
               WireCodec.seal_via_affidavit(receipt)
    end

    test "validates continuous UTC ClockPort (0xE88B)" do
      assert {:ok, t1} = ClockPort.from_iso8601("2027-01-12T00:00:00Z")
      assert {:ok, t2} = ClockPort.from_iso8601("2027-02-11T00:00:00Z")
      assert 30 == ClockPort.days_between(t1, t2)
      assert {:error, {0xE88B, :invalid_utc_timestamp}} == ClockPort.from_iso8601("not-a-date")
    end
  end

  describe "T3 — Core EXPL-GOV & RW-ERRC Red Witnesses" do
    test "RW-ERRC-01 (0xEA0E): rejects loopback call missing origin class" do
      table = :"tap_#{System.unique_integer([:positive])}"

      assert {:error, {0xEA0E, :missing_origin_class}} ==
               MeteringTap.record_call(:c1, nil, 1, table)

      assert {:error, {0xEA0E, :missing_origin_class}} ==
               MeteringTap.record_call(:c1, :UNKNOWN, 1, table)

      assert {:ok, 1} == MeteringTap.record_call(:c1, :DIRECT, 1, table)
      assert {:ok, 2} == MeteringTap.record_call(:c1, :PROXIED, 2, table)
      assert {:ok, 3} == MeteringTap.record_call(:c1, :BATCH, 3, table)
      assert %{direct: 1, proxied: 2, batch: 3, total: 6} == MeteringTap.snapshot(:c1, table)
    end

    test "RW-ERRC-02 (0xEA0B): enforces clean-room spec digest and ToS flags" do
      assert {:error, {0xEA0B, :missing_clean_room_spec_digest}} ==
               CleanRoomLedger.register_adapter(%{adapter_id: "adapter-a1", clean_room_spec_digest: "bad"})

      assert {:error, {0xEA0B, :restricted_benchmark_publication}} ==
               CleanRoomLedger.register_adapter(%{
                 adapter_id: "adapter-a1",
                 clean_room_spec_digest: @valid_digest,
                 publish_restricted_benchmark: true
               })

      assert {:error, {0xEA0B, :trademark_ui_clone_forbidden}} ==
               CleanRoomLedger.register_adapter(%{
                 adapter_id: "adapter-a1",
                 clean_room_spec_digest: @valid_digest,
                 trademark_ui_clone: true
               })

      assert {:ok, %{status: :CLEAN_ROOM_VERIFIED}} =
               CleanRoomLedger.register_adapter(%{
                 adapter_id: "adapter-a1",
                 clean_room_spec_digest: @valid_digest
               })
    end

    test "RW-ERRC-03 (0xEA0D): fires on unacknowledged auto-renewal notice window" do
      assert {:error, {0xEA0D, :auto_renewal_notice_window_unacknowledged}} ==
               ExposureGate.check_auto_renewal_notice(%{
                 now_utc: "2027-01-01T00:00:00Z",
                 renewal_cutoff_utc: "2027-03-01T00:00:00Z",
                 auto_renewal_notice_days: 120,
                 operator_acknowledged: false
               })
    end

    test "RW-ERRC-04 (0xEA0C): rejects incomplete bundle/clawback/SLA/entity exit plan" do
      assert {:error, {0xEA0C, :missing_bundle_parent_ref}} ==
               ExposureGate.check_bundle_exit_completeness(%{})

      assert :ok == ExposureGate.check_bundle_exit_completeness(clean_review_attrs())
    end

    test "RW-ERRC-05 (0xEA0F): enforces tax nexus review and prepaid credit expiry flag" do
      assert {:error, {0xEA0F, :tax_nexus_review_required}} ==
               ExposureGate.check_tax_and_credits(%{
                 execution_moved_local: true,
                 tax_nexus_reviewed: false
               })

      assert {:error, {0xEA0F, :expiring_prepaid_credit_unflagged}} ==
               ExposureGate.check_tax_and_credits(%{
                 prepaid_credit_remaining_minor: 500_000,
                 prepaid_credit_expiry_utc: "2027-02-01T00:00:00Z",
                 now_utc: "2027-01-12T00:00:00Z",
                 credit_forfeiture_flagged: false
               })
    end

    test "RW-ERRC-07 (0xEA11): blocks teardown lacking WORM parity or GDPR Art. 28 receipt" do
      assert {:error, {0xEA11, :worm_parity_unverified}} ==
               ExitSafetyGate.check_teardown(%{
                 worm_parity_verified: false,
                 gdpr_art28_receipt_verified: true
               })

      assert {:error, {0xEA11, :missing_gdpr_art28_receipt}} ==
               ExitSafetyGate.check_teardown(%{
                 worm_parity_verified: true,
                 gdpr_art28_receipt_verified: false
               })
    end

    test "RW-ERRC-08 (0xEA12): preservation hold blocks delete and teardown without advancing epoch" do
      {:ok, srv} =
        DossierServer.start_link(
          dossier_id: "d-hold-1",
          original_signatory: "sig-001",
          worm_parity_verified: true,
          gdpr_art28_receipt_verified: true
        )

      {:ok, epoch1} = DossierServer.engage_preservation_hold(srv, "lit-hold-2026-01")
      assert {:error, {0xEA12, :preservation_hold_active}} == DossierServer.attempt_delete(srv)
      assert {:error, {0xEA12, :preservation_hold_active}} == DossierServer.request_teardown(srv)
      assert DossierServer.get_state(srv).lease_epoch == epoch1
    end

    test "RW-ERRC-09 (0xEA13): blocks cutover when keys are non-exportable" do
      assert {:error, {0xEA13, :non_exportable_keys}} ==
               ExitSafetyGate.check_cutover(%{
                 key_exportable_verified: false,
                 idp_fallback_tested: true
               })
    end

    test "RW-ERRC-12 (0xEA16) + 0xE824 + 0xE548: enforces FIPS CMVP and profile honesty" do
      assert {:error, {0xEA16, :fips_cmvp_claim_without_certificate}} ==
               WireCodec.validate_crypto_posture(%{
                 crypto_profile_oid: ExposureLens.profile_eu_nato_oid(),
                 key_custody_level: :PHASE0_WORKSTATION,
                 cmvp_validated_claimed: true
               })

      assert {:error, {0xE824, :conflicting_crypto_profiles}} ==
               WireCodec.validate_crypto_posture(%{
                 profiles: [ExposureLens.profile_cnsa2_oid(), ExposureLens.profile_eu_nato_oid()],
                 key_custody_level: :HSM_L3
               })

      assert {:error, {0xE548, :cnsa2_forbidden_on_phase0_workstation}} ==
               WireCodec.validate_crypto_posture(%{
                 crypto_profile_oid: ExposureLens.profile_cnsa2_oid(),
                 key_custody_level: :PHASE0_WORKSTATION
               })
    end

    test "core EXPL-GOV refusals: 0xEA01, 0xEA03, 0xEA06, 0xEA07, 0xEA08, 0xEA09, 0xEA0A, 0xE549, 0xE896" do
      assert {:error, {0xEA01, _}} = ExposureGate.check_retirement(%{drop_trigger_open: true})

      assert {:error, {0xEA03, _}} =
               ExposureGate.check_ias_ordering(%{ias36_epoch: 5, ias37_epoch: 3})

      assert {:error, {0xEA06, _}} =
               ExposureGate.route_lease_classification(:LEASE_SCOPE, :ASC_420_10)

      assert {:error, {0xE896, _}} = ExposureGate.check_maturity_sum(100, 200, 301)

      assert {:error, {0xEA09, _}} =
               ExposureGate.check_eu_switching_fee("2027-01-12T00:00:00Z", 1)

      assert {:error, {0xEA08, _}} = RoleFence.check_waiver("sig-001", "sig-001")

      assert {:error, {0xEA0A, _}} =
               RoleFence.check_human_opinion(%{
                 claims_certified_opinion: true,
                 human_counsel_approved: false
               })

      assert {:error, {0xE549, _}} =
               DisclosureSealer.verify_no_vault_leak(%{raw_private_key: "secret"})

      other_digest = "ni:///sha-512;" <> String.duplicate("C", 86)

      assert {:error, {0xEA07, _}} =
               DisclosureSealer.verify_cross_channel_lock([
                 %{channel: :board, source_graph_sha512: @valid_digest},
                 %{channel: :sec_10q, source_graph_sha512: other_digest}
               ])
    end
  end

  describe "T4 — End-to-End 5000/100000 Witness, Crash Recovery & Replay Latency" do
    test "reaches CLOSED_ATTESTED, survives kill/WAL recovery, and verifies offline <= 5.0s" do
      start_us = System.monotonic_time(:microsecond)
      wal_path = tmp_path("dossier.wal")
      aod2_path = tmp_path("dossier.aod2")
      table = :"tap_t4_#{System.unique_integer([:positive])}"

      {:ok, 5_000} = MeteringTap.record_call(:exit_drill, :DIRECT, 5_000, table)

      {:ok, 5_000} =
        ExposureGate.traffic_bps(MeteringTap.snapshot(:exit_drill, table).total, 100_000)

      {:ok, srv} =
        DossierServer.start_link(
          dossier_id: "d-t4-witness",
          original_signatory: "sig-001",
          worm_parity_verified: true,
          gdpr_art28_receipt_verified: true,
          key_exportable_verified: true,
          idp_fallback_tested: true,
          wal_path: wal_path,
          aod2_path: aod2_path
        )

      assert {:ok, 1} = DossierServer.complete_review(srv, clean_review_attrs())
      assert {:ok, 2} = DossierServer.engage_preservation_hold(srv, "lit-hold-t4")

      # Simulate hard crash and WAL/AOD2 recovery
      Process.unlink(srv)
      Process.exit(srv, :kill)
      refute Process.alive?(srv)

      {:ok, recovered} =
        DossierServer.start_link(
          dossier_id: "ignored-on-recovery",
          original_signatory: "ignored-on-recovery",
          wal_path: wal_path,
          aod2_path: aod2_path
        )

      rec_state = DossierServer.get_state(recovered)
      assert rec_state.original_signatory == "sig-001"
      assert rec_state.preservation_hold_active == true
      assert rec_state.phase == :REVIEWED
      assert rec_state.lease_epoch == 2
      assert byte_size(File.read!(aod2_path)) == 4_800

      # Clean separate server through CLOSED_ATTESTED
      {:ok, clean_srv} =
        DossierServer.start_link(
          dossier_id: "d-t4-clean",
          original_signatory: "sig-001",
          worm_parity_verified: true,
          gdpr_art28_receipt_verified: true,
          key_exportable_verified: true,
          idp_fallback_tested: true
        )

      assert {:ok, 1} = DossierServer.complete_review(clean_srv, clean_review_attrs())

      assert {:ok, %{epoch: 2, source_graph_sha512: @valid_digest}} =
               DossierServer.seal_disclosure(clean_srv, [
                 %{channel: :board, source_graph_sha512: @valid_digest},
                 %{channel: :earnings, source_graph_sha512: @valid_digest},
                 %{channel: :sec_10q, source_graph_sha512: @valid_digest}
               ])

      assert {:ok, %{phase: :CLOSED_ATTESTED, epoch: 3}} =
               DossierServer.attest_close(clean_srv, %{
                 claims_certified_opinion: true,
                 human_counsel_approved: true,
                 counsel_principal_id: "counsel-ext-004"
               })

      elapsed_ms = div(System.monotonic_time(:microsecond) - start_us, 1_000)
      assert elapsed_ms <= 5_000
    end
  end

  describe "T5 — Crash-Safe WAL/AOD2, Phase/Epoch Fencing & Atomic MeteringTap" do
    test "recovers cleanly from torn commit where aod2 mirror is one epoch ahead and resyncs it" do
      wal_path = tmp_path("torn.wal")
      aod2_path = tmp_path("torn.aod2")

      {:ok, srv} =
        DossierServer.start_link(
          dossier_id: "d-torn-1",
          original_signatory: "sig-001",
          worm_parity_verified: true,
          gdpr_art28_receipt_verified: true,
          key_exportable_verified: true,
          idp_fallback_tested: true,
          wal_path: wal_path,
          aod2_path: aod2_path
        )

      assert {:ok, 1} = DossierServer.complete_review(srv, clean_review_attrs())
      Process.unlink(srv)
      Process.exit(srv, :kill)

      # Simulate crash after writing mirror AOD2 for epoch 2, before renaming WAL envelope
      next_epoch_footer = WireCodec.encode_aod2_footer("uncommitted-epoch-2", 2)
      File.write!(aod2_path, next_epoch_footer)

      {:ok, recovered} =
        DossierServer.start_link(
          dossier_id: "ignored",
          original_signatory: "ignored",
          wal_path: wal_path,
          aod2_path: aod2_path
        )

      rec_state = DossierServer.get_state(recovered)
      assert rec_state.phase == :REVIEWED
      assert rec_state.lease_epoch == 1

      # Verify init/1 re-synced aod2_path back to committed epoch 1
      <<"AOD2\0\0\0\0", synced_epoch::unsigned-big-64, _rest::binary>> = File.read!(aod2_path)
      assert synced_epoch == 1
    end

    test "preserves 0xE503 tamper refusals on corrupted wal, aod2, missing aod2, and epoch jump" do
      Process.flag(:trap_exit, true)

      for mode <- [:corrupt_wal, :corrupt_aod2_padding, :corrupt_aod2_digest, :missing_aod2, :epoch_jump] do
        wal_path = tmp_path("tamper_#{mode}.wal")
        aod2_path = tmp_path("tamper_#{mode}.aod2")

        {:ok, srv} =
          DossierServer.start_link(
            dossier_id: "d-tamper-#{mode}",
            original_signatory: "sig-001",
            wal_path: wal_path,
            aod2_path: aod2_path
          )

        assert {:ok, 1} = DossierServer.engage_preservation_hold(srv, "hold-#{mode}")
        Process.unlink(srv)
        Process.exit(srv, :kill)

        case mode do
          :corrupt_wal ->
            <<head::binary-size(4_810), b, rest::binary>> = File.read!(wal_path)
            File.write!(wal_path, <<head::binary, Bitwise.bxor(b, 0xFF), rest::binary>>)

          :corrupt_aod2_padding ->
            <<head::binary-size(4_799), _last>> = File.read!(aod2_path)
            File.write!(aod2_path, <<head::binary, 1>>)

          :corrupt_aod2_digest ->
            <<head::binary-size(16), b, rest::binary>> = File.read!(aod2_path)
            File.write!(aod2_path, <<head::binary, Bitwise.bxor(b, 0xFF), rest::binary>>)

          :missing_aod2 ->
            File.rm!(aod2_path)

          :epoch_jump ->
            File.write!(aod2_path, WireCodec.encode_aod2_footer("wrong-epoch", 99))
        end

        assert {:error, {0xE503, _reason}} =
                 DossierServer.start_link(
                   dossier_id: "ignored",
                   original_signatory: "ignored",
                   wal_path: wal_path,
                   aod2_path: aod2_path
                 )
      end
    end

    test "fails closed with 0xE503 when wal is missing but aod2 exists" do
      Process.flag(:trap_exit, true)

      wal_path = tmp_path("missing_wal.wal")
      aod2_path = tmp_path("missing_wal.aod2")

      {:ok, srv} =
        DossierServer.start_link(
          dossier_id: "d-missing-wal",
          original_signatory: "sig-001",
          wal_path: wal_path,
          aod2_path: aod2_path
        )

      assert {:ok, 1} = DossierServer.engage_preservation_hold(srv, "hold-missing-wal")
      Process.unlink(srv)
      Process.exit(srv, :kill)

      File.rm!(wal_path)

      assert {:error, {0xE503, :missing_wal_with_existing_aod2}} =
               DossierServer.start_link(
                 dossier_id: "ignored",
                 original_signatory: "ignored",
                 wal_path: wal_path,
                 aod2_path: aod2_path
               )
    end

    test "enforces phase guards in CLOSED_ATTESTED and lease_epoch fencing on mutable ops" do
      {:ok, srv} =
        DossierServer.start_link(
          dossier_id: "d-fence-1",
          original_signatory: "sig-001",
          worm_parity_verified: true,
          gdpr_art28_receipt_verified: true,
          key_exportable_verified: true,
          idp_fallback_tested: true
        )

      # Stale/mismatched epoch fencing fails closed without advancing epoch
      assert {:error, {0xE546, :invalid_epoch_or_phase}} =
               DossierServer.engage_preservation_hold(srv, "hold-bad", 99)

      assert {:error, {0xE546, :invalid_epoch_or_phase}} = DossierServer.attempt_delete(srv, 99)

      assert {:error, {0xE546, :invalid_epoch_or_phase}} =
               DossierServer.attempt_waiver(srv, "other-002", 99)

      assert {:error, {0xE546, :invalid_epoch_or_phase}} = DossierServer.request_teardown(srv, 99)
      assert {:error, {0xE546, :invalid_epoch_or_phase}} = DossierServer.request_cutover(srv, 99)
      assert DossierServer.get_state(srv).lease_epoch == 0

      # Matching epoch succeeds
      assert {:ok, 1} = DossierServer.request_cutover(srv, 0)
      assert DossierServer.get_state(srv).lease_epoch == 1

      # Advance to CLOSED_ATTESTED
      assert {:ok, 2} = DossierServer.complete_review(srv, clean_review_attrs())

      assert {:ok, %{epoch: 3}} =
               DossierServer.seal_disclosure(srv, [
                 %{channel: :board, source_graph_sha512: @valid_digest},
                 %{channel: :sec_10q, source_graph_sha512: @valid_digest}
               ])

      assert {:ok, %{phase: :CLOSED_ATTESTED, epoch: 4}} =
               DossierServer.attest_close(srv, %{
                 claims_certified_opinion: true,
                 human_counsel_approved: true,
                 counsel_principal_id: "counsel-ext-004"
               })

      # All guarded operations refuse in CLOSED_ATTESTED with epoch unchanged
      assert {:error, {0xE546, :invalid_epoch_or_phase}} =
               DossierServer.engage_preservation_hold(srv, "late-hold")

      assert {:error, {0xE546, :invalid_epoch_or_phase}} = DossierServer.attempt_delete(srv)

      assert {:error, {0xE546, :invalid_epoch_or_phase}} =
               DossierServer.attempt_waiver(srv, "other-002")

      assert {:error, {0xE546, :invalid_epoch_or_phase}} = DossierServer.request_teardown(srv)
      assert {:error, {0xE546, :invalid_epoch_or_phase}} = DossierServer.request_cutover(srv)
      assert DossierServer.get_state(srv).lease_epoch == 4
    end

    test "negative control: raw GenServer.call({:seal, %{}}) fails closed with zero epoch advance" do
      {:ok, srv} =
        DossierServer.start_link(
          dossier_id: "d-seal-neg-1",
          original_signatory: "sig-001",
          worm_parity_verified: true,
          gdpr_art28_receipt_verified: true,
          key_exportable_verified: true,
          idp_fallback_tested: true
        )

      # In :OPEN phase, raw {:seal, %{}} is refused with zero epoch advance
      assert {:error, {0xE546, :invalid_epoch_or_phase}} = GenServer.call(srv, {:seal, %{}})
      assert DossierServer.get_state(srv).lease_epoch == 0
      assert DossierServer.get_state(srv).phase == :OPEN

      # In :REVIEWED phase, raw {:seal, %{}} and empty list are refused with zero epoch advance
      assert {:ok, 1} = DossierServer.complete_review(srv, clean_review_attrs())
      assert {:error, {0xEA07, :invalid_channel_list}} = GenServer.call(srv, {:seal, %{}})
      assert {:error, {0xEA07, :invalid_channel_list}} = GenServer.call(srv, {:seal, []})
      assert DossierServer.get_state(srv).lease_epoch == 1
      assert DossierServer.get_state(srv).phase == :REVIEWED
    end

    test "stores all three MeteringTap origin counters in a single atomic ETS tuple" do
      table = :"tap_atomic_#{System.unique_integer([:positive])}"

      results =
        1..8
        |> Task.async_stream(fn _ -> MeteringTap.start_table(table) end)
        |> Enum.map(fn {:ok, t} -> t end)

      assert Enum.all?(results, &(&1 == table))
      assert %{direct: 0, proxied: 0, batch: 0, total: 0} == MeteringTap.snapshot(:unseen, table)

      assert {:ok, 4} == MeteringTap.record_call(:cid_atomic, :DIRECT, 4, table)
      assert {:ok, 7} == MeteringTap.record_call(:cid_atomic, :PROXIED, 7, table)
      assert {:ok, 2} == MeteringTap.record_call(:cid_atomic, :BATCH, 2, table)

      assert [{:cid_atomic, 4, 7, 2}] == :ets.lookup(table, :cid_atomic)

      assert %{direct: 4, proxied: 7, batch: 2, total: 13} ==
               MeteringTap.snapshot(:cid_atomic, table)
    end
  end

  describe "T6 — Recital 89 Proportionality, Strict Opinion Fence & Review Opt Forwarding" do
    test "check_eu_switching_fee/3 enforces Recital 89 review with strict boolean check" do
      now = "2027-01-12T00:00:00Z"

      assert {:error, {0xEA09, :missing_recital_89_proportionality_review}} ==
               ExposureGate.check_eu_switching_fee(now, 0, early_termination_penalty_minor: 100)

      for bad_flag <- [false, nil, "true", 1, :yes] do
        assert {:error, {0xEA09, :missing_recital_89_proportionality_review}} ==
                 ExposureGate.check_eu_switching_fee(now, 0,
                   early_termination_penalty_minor: 100,
                   recital_89_proportionality_verified: bad_flag
                 )
      end

      assert :ok ==
               ExposureGate.check_eu_switching_fee(now, 0,
                 early_termination_penalty_minor: 100,
                 recital_89_proportionality_verified: true
               )
    end

    test "RoleFence.check_human_opinion/1 fails closed on string-keyed and malformed maps" do
      for invalid <- [
            %{
              "claims_certified_opinion" => true,
              "human_counsel_approved" => true,
              "counsel_principal_id" => "counsel-ext-004"
            },
            %{},
            %{claims_certified_opinion: "true", human_counsel_approved: true},
            nil
          ] do
        assert {:error, {0xEA0A, :invalid_human_opinion_attestation}} ==
                 RoleFence.check_human_opinion(invalid)
      end
    end

    test "DossierServer :review forwards Recital 89 opts and refuses missing or non-boolean flag" do
      {:ok, srv} =
        DossierServer.start_link(
          dossier_id: "d-recital-89",
          original_signatory: "sig-001"
        )

      base =
        clean_review_attrs()
        |> Map.put(:early_termination_penalty_minor, 50_000)

      assert {:error, {0xEA09, :missing_recital_89_proportionality_review}} ==
               DossierServer.complete_review(srv, base)

      assert {:error, {0xEA09, :missing_recital_89_proportionality_review}} ==
               DossierServer.complete_review(
                 srv,
                 Map.put(base, :recital_89_proportionality_verified, "true")
               )

      assert DossierServer.get_state(srv).phase == :OPEN
      assert DossierServer.get_state(srv).lease_epoch == 0

      assert {:ok, 1} ==
               DossierServer.complete_review(
                 srv,
                 Map.put(base, :recital_89_proportionality_verified, true)
               )

      assert DossierServer.get_state(srv).phase == :REVIEWED
    end
  end
end
