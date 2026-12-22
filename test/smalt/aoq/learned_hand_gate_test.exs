defmodule Smalt.Aoq.LearnedHandGateTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.LearnedHandGate

  @base_input %{
    burden_units: 25,
    prob_harm_bps: 2_501,
    loss_units: 100,
    proof_basis: :deterministic_kernel_and_red_witness,
    continuous_stream: true,
    evidence_age_s: 86_400,
    lawful_pathway_active: true
  }

  describe "evaluate/1 positive admissions" do
    test "admits :deterministic_kernel_and_red_witness when burden_units < ceil_pl and evidence_age_s == 86_400" do
      assert LearnedHandGate.evaluate(@base_input) ==
               {:ok, %{admitted: true, burden_units: 25, expected_harm_units: 26}}
    end

    test "admits :linked_binary_ct_and_red_witness when burden_units < ceil_pl and evidence_age_s == 86_400" do
      input = %{@base_input | proof_basis: :linked_binary_ct_and_red_witness}

      assert LearnedHandGate.evaluate(input) ==
               {:ok, %{admitted: true, burden_units: 25, expected_harm_units: 26}}
    end
  end

  describe "evaluate/1 red witnesses (fail-closed refusals)" do
    test "refuses unverified proof basis" do
      input = %{@base_input | proof_basis: :unverified_claim}

      assert LearnedHandGate.evaluate(input) == {:error, :refused_unverified_proof_basis}
    end

    test "refuses non-continuous snapshot stream" do
      input = %{@base_input | continuous_stream: false}

      assert LearnedHandGate.evaluate(input) == {:error, :refused_snapshot_not_continuous}
    end

    test "refuses stale cato evidence at 86_401 seconds" do
      input = %{@base_input | evidence_age_s: 86_401}

      assert LearnedHandGate.evaluate(input) == {:error, :refused_cato_evidence_stopped}
    end

    test "refuses unlicensed cutover bypass" do
      input = %{@base_input | lawful_pathway_active: false}

      assert LearnedHandGate.evaluate(input) == {:error, :refused_unlicensed_cutover_bypass}
    end

    test "refuses negligent wait accepted when burden_units == ceil_pl" do
      input = %{@base_input | burden_units: 26}

      assert LearnedHandGate.evaluate(input) == {:error, :refused_negligent_wait_accepted}
    end
  end
end
