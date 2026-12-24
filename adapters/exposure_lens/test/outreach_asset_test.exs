defmodule ExposureLens.OutreachAssetTest do
  use ExUnit.Case, async: true

  alias ExposureLens.OutreachAsset

  @signals [
    :eu_data_act_fee,
    :auto_renewal_window,
    :worm_legal_hold,
    :item_303_disclosure,
    :control_inheritance_gap,
    :indirect_access_audit,
    :fips_honesty_check
  ]

  describe "build/1" do
    test "returns honest Phase 0 brief for all 7 supported enforcement signals" do
      for signal <- @signals do
        assert {:ok, brief} = OutreachAsset.build(signal)
        assert brief.signal === signal
        assert brief.ga_eligible === false
        assert brief.key_custody_level === :PHASE0_WORKSTATION
        assert is_list(brief.refusal_codes) and brief.refusal_codes != []
        assert :ok === OutreachAsset.check_no_overclaims(brief)
      end
    end

    test "refuses unknown enforcement signal with 0xE501" do
      assert {:error, {0xE501, :unknown_enforcement_signal}} ===
               OutreachAsset.build(:not_a_real_signal)
    end
  end

  defmodule FakeBrief do
    defstruct ga_eligible: false, headline: "ok"
  end

  describe "check_no_overclaims/1" do
    test "negative controls reject prohibited overclaim phrases" do
      for phrase <- [
            "invulnerable",
            "unhackable",
            "CMVP validated",
            "zero forensic trace",
            "ga_eligible = true"
          ] do
        expected = String.downcase(phrase)

        assert {:error, {:prohibited_overclaim, ^expected}} =
                 OutreachAsset.check_no_overclaims(phrase)
      end
    end

    test "rejects whitespace, punctuation, atom, tuple, keyword, map, and struct bypasses" do
      bypasses = [
        {"zero  forensic  trace", "zero forensic trace"},
        {"zero\nforensic\ttrace", "zero forensic trace"},
        {"am-to-fm", "am to fm"},
        {"CMVP-validated", "cmvp validated"},
        {"ga_eligible=true", "ga_eligible = true"},
        {"ga_eligible: true", "ga_eligible = true"},
        {:invulnerable, "invulnerable"},
        {:cmvp_validated, "cmvp validated"},
        {:am_to_fm, "am to fm"},
        {{:note, "invulnerable"}, "invulnerable"},
        {{:ga_eligible, true}, "ga_eligible = true"},
        {{"ga_eligible", "true"}, "ga_eligible = true"},
        {[headline: "renders-red-teams-obsolete"], "renders red teams obsolete"},
        {[ga_eligible: true], "ga_eligible = true"},
        {%{ga_eligible: true}, "ga_eligible = true"},
        {%{"ga_eligible" => true}, "ga_eligible = true"},
        {%{"invulnerable" => "ok"}, "invulnerable"},
        {%FakeBrief{ga_eligible: true}, "ga_eligible = true"},
        {%FakeBrief{headline: "unhackable"}, "unhackable"}
      ]

      for {input, expected} <- bypasses do
        assert {:error, {:prohibited_overclaim, ^expected}} =
                 OutreachAsset.check_no_overclaims(input)
      end

      assert :ok === OutreachAsset.check_no_overclaims(%{ga_eligible: false})
      assert :ok === OutreachAsset.check_no_overclaims(%FakeBrief{})
      assert :ok === OutreachAsset.check_no_overclaims("diagram to fmp")
    end
  end
end
