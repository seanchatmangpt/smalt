defmodule Smalt.AutonomicLoopTest do
  use ExUnit.Case, async: true

  alias Smalt.AutonomicLoop

  @u64_max 0xFFFF_FFFF_FFFF_FFFF

  @valid_aosl_wire <<
    "AOSL",
    1::little-unsigned-32,
    192::little-unsigned-64,
    4096::little-unsigned-64,
    64::little-unsigned-64,
    0::256
  >>

  @valid_ocel_event %{
    "id" => "evt-ocel2-0001",
    "type" => "order.observed",
    "time" => "2026-12-19T12:00:00Z",
    "attributes" => %{"source" => "ocel2"},
    "relationships" => [%{"objectId" => "obj-0001", "qualifier" => "subject"}]
  }

  describe "contract constants, RefusalCode table, and PARTIAL_ALIVE standing" do
    test "exposes canonical stages, kappa verdicts, existing RefusalCode variants, and standing ceiling" do
      assert AutonomicLoop.stages() == %{
               1 => :sense,
               2 => :plan,
               3 => :admit,
               4 => :actuate,
               5 => :receipt
             }

      assert AutonomicLoop.kappa_verdicts() == %{
               1 => :admit,
               2 => :refuse,
               3 => :partial
             }

      assert AutonomicLoop.refusal_codes() == %{
               0xE501 => :E501BadEnvelope,
               0xE546 => :E546StaleOrDestroyedEpoch,
               0xE547 => :E547BrokenCausalLink,
               0xE812 => :E812IfrRefusal,
               0xEB0A => :EB0AEdgeTransportViolation,
               0xEB10 => :EB10BlackboardAlignment
             }

      assert {:ok, :E501BadEnvelope} == AutonomicLoop.refusal_name(0xE501)
      assert {:ok, :E546StaleOrDestroyedEpoch} == AutonomicLoop.refusal_name(0xE546)
      assert {:ok, :E547BrokenCausalLink} == AutonomicLoop.refusal_name(0xE547)
      assert {:ok, :E812IfrRefusal} == AutonomicLoop.refusal_name(0xE812)
      assert {:ok, :EB0AEdgeTransportViolation} == AutonomicLoop.refusal_name(0xEB0A)
      assert {:ok, :EB10BlackboardAlignment} == AutonomicLoop.refusal_name(0xEB10)
      assert {:error, 0xE501} == AutonomicLoop.refusal_name(0xDEAD)
      assert {:error, 0xE501} == AutonomicLoop.refusal_name(:unknown)

      assert AutonomicLoop.standing() == :PARTIAL_ALIVE
      assert AutonomicLoop.ga_eligible?() == false
      assert AutonomicLoop.release_face_mode() == "PAPER_FIRST_PRIVATE_IMPL"
      assert AutonomicLoop.foss_steward_exemption_claimed?() == false
      assert AutonomicLoop.tls_profile() == "0.20.3"

      posture = AutonomicLoop.contract_posture()
      assert posture.standing == :PARTIAL_ALIVE
      assert posture.ga_eligible == false
      assert posture.release_face_mode == "PAPER_FIRST_PRIVATE_IMPL"
      assert posture.foss_steward_exemption_claimed == false
      assert posture.tls_profile == "0.20.3"
    end
  end

  describe "16-case fail-closed validate_transition/5 law" do
    test "Case 1: Sense(1) -> Plan(2) at identical nonzero epoch admits" do
      for kappa <- [1, 2, 3] do
        assert :ok == AutonomicLoop.validate_transition(1, 2, 1, 1, kappa)
        assert :ok == AutonomicLoop.validate_loop_transition(1, 2, 42, 42, kappa)
      end
    end

    test "Case 2: Plan(2) -> Admit(3) at identical nonzero epoch admits" do
      for kappa <- [1, 2, 3] do
        assert :ok == AutonomicLoop.validate_transition(2, 3, 7, 7, kappa)
      end
    end

    test "Case 3: Admit(3) -> Actuate(4) with KappaVerdict.Admit(1) at identical epoch admits" do
      assert :ok == AutonomicLoop.validate_transition(3, 4, 1, 1, 1)
      assert :ok == AutonomicLoop.validate_transition(3, 4, @u64_max, @u64_max, 1)
    end

    test "Case 4: Actuate(4) -> Receipt(5) at identical nonzero epoch admits" do
      for kappa <- [1, 2, 3] do
        assert :ok == AutonomicLoop.validate_transition(4, 5, 9, 9, kappa)
      end
    end

    test "Case 5: Receipt(5) -> Sense(1) advances epoch by +1 without u64 overflow" do
      for kappa <- [1, 2, 3] do
        assert :ok == AutonomicLoop.validate_transition(5, 1, 1, 2, kappa)
      end

      assert :ok == AutonomicLoop.validate_transition(5, 1, @u64_max - 1, @u64_max, 1)
    end

    test "Case 6: from_stage outside 1..5 refuses with 0xE547 (E547BrokenCausalLink)" do
      for bad_from <- [0, 6, -1, 255, :sense, "1", nil, 1.0] do
        assert {:error, 0xE547} == AutonomicLoop.validate_transition(bad_from, 2, 1, 1, 1)
        # Rule 1 takes precedence over invalid kappa (Rule 2) and zero epoch (Rule 3)
        assert {:error, 0xE547} == AutonomicLoop.validate_transition(bad_from, 2, 0, 0, 99)
      end
    end

    test "Case 7: to_stage outside 1..5 refuses with 0xE547 (E547BrokenCausalLink)" do
      for bad_to <- [0, 6, -1, 255, :plan, "2", nil, 2.0] do
        assert {:error, 0xE547} == AutonomicLoop.validate_transition(1, bad_to, 1, 1, 1)
        assert {:error, 0xE547} == AutonomicLoop.validate_transition(5, bad_to, 0, 0, 0)
      end
    end

    test "Case 8: kappa outside 1..3 refuses with 0xE501 (E501BadEnvelope)" do
      for bad_kappa <- [0, 4, -1, 255, :admit, "1", nil, 1.0] do
        assert {:error, 0xE501} == AutonomicLoop.validate_transition(1, 2, 1, 1, bad_kappa)
        # Rule 2 takes precedence over zero epoch (Rule 3) and broken link (Rule 6)
        assert {:error, 0xE501} == AutonomicLoop.validate_transition(1, 3, 0, 0, bad_kappa)
      end
    end

    test "Case 9: from_epoch == 0 (or non-u64) refuses with 0xE546 (E546StaleOrDestroyedEpoch)" do
      for bad_epoch <- [0, -1, @u64_max + 1, :zero, nil] do
        assert {:error, 0xE546} == AutonomicLoop.validate_transition(1, 2, bad_epoch, 1, 1)
        # Rule 3 takes precedence over broken causal link (Rule 6)
        assert {:error, 0xE546} == AutonomicLoop.validate_transition(1, 4, bad_epoch, 1, 1)
      end
    end

    test "Case 10: to_epoch == 0 (or non-u64) refuses with 0xE546 (E546StaleOrDestroyedEpoch)" do
      for bad_epoch <- [0, -1, @u64_max + 1, :zero, nil] do
        assert {:error, 0xE546} == AutonomicLoop.validate_transition(5, 1, 1, bad_epoch, 1)
        assert {:error, 0xE546} == AutonomicLoop.validate_transition(1, 4, 1, bad_epoch, 1)
      end
    end

    test "Case 11: 5 -> 1 epoch mismatch or u64 overflow refuses with 0xE546" do
      assert {:error, 0xE546} == AutonomicLoop.validate_transition(5, 1, 1, 1, 1)
      assert {:error, 0xE546} == AutonomicLoop.validate_transition(5, 1, 1, 3, 1)
      assert {:error, 0xE546} == AutonomicLoop.validate_transition(5, 1, 2, 1, 1)
      assert {:error, 0xE546} == AutonomicLoop.validate_transition(5, 1, @u64_max, @u64_max, 1)
      assert {:error, 0xE546} == AutonomicLoop.validate_transition(5, 1, @u64_max, @u64_max + 1, 1)
    end

    test "Case 12: forward stage step with epoch drift refuses with 0xE546 before kappa check" do
      for {from_s, to_s} <- [{1, 2}, {2, 3}, {3, 4}, {4, 5}] do
        assert {:error, 0xE546} == AutonomicLoop.validate_transition(from_s, to_s, 1, 2, 1)
        assert {:error, 0xE546} == AutonomicLoop.validate_transition(from_s, to_s, 2, 1, 1)
      end

      # Epoch equality check precedes kappa != 1 IFR check on 3 -> 4
      assert {:error, 0xE546} == AutonomicLoop.validate_transition(3, 4, 1, 2, 2)
      assert {:error, 0xE546} == AutonomicLoop.validate_transition(3, 4, 1, 2, 3)
    end

    test "Case 13: Admit(3) -> Actuate(4) with KappaVerdict.Refuse(2) refuses with 0xE812 (E812IfrRefusal)" do
      assert {:error, 0xE812} == AutonomicLoop.validate_transition(3, 4, 1, 1, 2)
      assert {:error, 0xE812} == AutonomicLoop.validate_transition(3, 4, 100, 100, 2)
    end

    test "Case 14: Admit(3) -> Actuate(4) with KappaVerdict.Partial(3) refuses with 0xE812 (E812IfrRefusal)" do
      assert {:error, 0xE812} == AutonomicLoop.validate_transition(3, 4, 1, 1, 3)
      assert {:error, 0xE812} == AutonomicLoop.validate_transition(3, 4, 100, 100, 3)
    end

    test "Case 15: all other stage pairs in 1..5 x 1..5 refuse with 0xE547 (E547BrokenCausalLink)" do
      valid_pairs = MapSet.new([{1, 2}, {2, 3}, {3, 4}, {4, 5}, {5, 1}])

      for from_s <- 1..5,
          to_s <- 1..5,
          not MapSet.member?(valid_pairs, {from_s, to_s}) do
        assert {:error, 0xE547} == AutonomicLoop.validate_transition(from_s, to_s, 1, 1, 1),
               "expected 0xE547 for invalid link #{from_s} -> #{to_s}"

        assert {:error, 0xE547} == AutonomicLoop.validate_transition(from_s, to_s, 1, 2, 1),
               "expected 0xE547 for invalid link #{from_s} -> #{to_s} across epochs"
      end
    end

    test "Case 16: OCEL 2.0 observe -> 0.20.3 edge / AOSL blackboard -> receipt closed cycle" do
      # Valid full cycle at epoch 1, then feedback 5 -> 1 into epoch 2
      assert {:ok, receipt} =
               AutonomicLoop.run_cycle(%{
                 epoch: 1,
                 ocel_event: @valid_ocel_event,
                 kappa: 1,
                 outer_tls_terminated: true,
                 aosl_header: @valid_aosl_wire
               })

      assert receipt == %{
               stage: 5,
               epoch: 1,
               next_epoch: 2,
               ocel_event_id: "evt-ocel2-0001",
               ocel_event_type: "order.observed",
               tls_profile: "0.20.3",
               standing: :PARTIAL_ALIVE,
               ga_eligible: false,
               release_face_mode: "PAPER_FIRST_PRIVATE_IMPL",
               foss_steward_exemption_claimed: false
             }

      assert {:ok, 2} == AutonomicLoop.close_cycle(receipt, 2)
      assert {:error, 0xE546} == AutonomicLoop.close_cycle(receipt, 1)
      assert {:error, 0xE546} == AutonomicLoop.close_cycle(receipt, 3)

      # Malformed OCEL 2.0 observation -> 0xE501
      assert {:error, 0xE501} ==
               AutonomicLoop.run_cycle(%{
                 epoch: 1,
                 ocel_event: %{"id" => "", "type" => "order.observed"},
                 kappa: 1,
                 outer_tls_terminated: true,
                 aosl_header: @valid_aosl_wire
               })

      # Unterminated 0.20.3 outer TLS -> 0xEB0A (even when AOSL header is malformed)
      assert {:error, 0xEB0A} ==
               AutonomicLoop.run_cycle(%{
                 epoch: 1,
                 ocel_event: @valid_ocel_event,
                 kappa: 1,
                 outer_tls_terminated: false,
                 aosl_header: <<"BAD!">>
               })

      # Misaligned / malformed AOSL header after TLS termination -> 0xEB10
      bad_aosl = <<
        "AOSL",
        1::little-unsigned-32,
        32::little-unsigned-64,
        4096::little-unsigned-64,
        64::little-unsigned-64,
        0::256
      >>

      assert {:error, 0xEB10} ==
               AutonomicLoop.run_cycle(%{
                 epoch: 1,
                 ocel_event: @valid_ocel_event,
                 kappa: 1,
                 outer_tls_terminated: true,
                 aosl_header: bad_aosl
               })

      # Kappa != 1 (Refuse=2, Partial=3) at 3 -> 4 inside cycle -> 0xE812
      for kappa <- [2, 3] do
        assert {:error, 0xE812} ==
                 AutonomicLoop.run_cycle(%{
                   epoch: 1,
                   ocel_event: @valid_ocel_event,
                   kappa: kappa,
                   outer_tls_terminated: true,
                   aosl_header: @valid_aosl_wire
                 })
      end
    end
  end
end
