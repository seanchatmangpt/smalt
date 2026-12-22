defmodule Smalt.Aoq.NatoLocalBoundaryTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.NatoLocalBoundary

  @refusal {:error, {0xE820, :profile_bleed}}

  @expected_excluded [
    :rented_3az_cloud,
    :physical_fips_140_3_hsm,
    :bis_ccats,
    :eucc_lab_cert,
    :nato_qzbp,
    :cwix_ncia,
    :avec_arrow
  ]

  test "scope_boundary/0 restricts execution to owned local unpluggable hardware" do
    assert NatoLocalBoundary.scope_boundary() == :owned_local_unpluggable_only
  end

  test "profiles/0 maps isolated 0x0014 and 0x0015 profile identifiers" do
    profiles = NatoLocalBoundary.profiles()

    assert profiles == %{
             0x0014 => :cnsa2_nss,
             0x0015 => :eu_nato_hybrid
           }

    assert map_size(profiles) == 2
  end

  describe "validate_profile_isolation/2" do
    test "positive: admits distinct 0x0014 and 0x0015 scalar and map specifiers" do
      valid_pairs = [
        {0x0014, 0x0015},
        {0x0015, 0x0014},
        {:cnsa2_nss, :eu_nato_hybrid},
        {"cnsa2-nss", "eu-nato-hybrid"},
        {"cnsa2_nss", "eu_nato_hybrid"},
        {%{profile: 0x0014}, %{id: 0x0015}},
        {%{id: "cnsa2-nss"}, %{profile: "eu-nato-hybrid"}}
      ]

      for {left, right} <- valid_pairs do
        assert NatoLocalBoundary.validate_profile_isolation(left, right) == {:ok, :isolated}
      end
    end

    test "positive: admits disjoint non-empty capability collections" do
      assert NatoLocalBoundary.validate_profile_isolation(
               [0x0014, :mlkem1024, :mldsa87],
               [0x0015, :frodokem1344, :slh_dsa]
             ) == {:ok, :isolated}

      assert NatoLocalBoundary.validate_profile_isolation(
               MapSet.new([:cnsa2_nss, :sha512]),
               MapSet.new(["eu-nato-hybrid", :ecdh_p384])
             ) == {:ok, :isolated}
    end

    test "red witness: refuses colliding or aliased same-profile inputs with 0xE820" do
      colliding_pairs = [
        {0x0014, 0x0014},
        {0x0015, 0x0015},
        {0x0014, :cnsa2_nss},
        {"cnsa2-nss", %{id: 0x0014}},
        {"eu-nato-hybrid", %{profile: :eu_nato_hybrid}},
        {:eu_nato_hybrid, "eu_nato_hybrid"}
      ]

      for {left, right} <- colliding_pairs do
        assert NatoLocalBoundary.validate_profile_isolation(left, right) == @refusal
      end
    end

    test "red witness: refuses blended, overlapping, empty, or unrecognized inputs with 0xE820" do
      invalid_pairs = [
        {0x0014, :unknown_profile},
        {:unknown_profile, 0x0015},
        {[0x0014], 0x0015},
        {[0x0014, 0x0015], [:other_capability]},
        {[:cnsa2_nss, "eu-nato-hybrid"], MapSet.new([:isolated_capability])},
        {[0x0014, :shared_cap], [0x0015, :shared_cap]},
        {MapSet.new([:cnsa2_nss]), MapSet.new([0x0014])},
        {[], [0x0015]},
        {MapSet.new(), [0x0014]}
      ]

      for {left, right} <- invalid_pairs do
        assert NatoLocalBoundary.validate_profile_isolation(left, right) == @refusal
      end
    end
  end

  test "excluded_not_possessed/0 lists unpossessed external environments and certs" do
    excluded = NatoLocalBoundary.excluded_not_possessed()

    assert excluded == @expected_excluded
    assert Enum.all?(excluded, &is_atom/1)
    assert excluded == Enum.uniq(excluded)
  end

  test "standing_labels/0 keeps ga_eligible == false and dcat_enabled == false" do
    labels = NatoLocalBoundary.standing_labels()

    assert labels.ga_eligible == false
    assert labels.dcat_enabled == false
    assert labels.standing == "PARTIAL_ALIVE"
    assert labels.crypto_mode == "SHA-512-CHAIN-PHASE0"
    assert labels.extraction_mode == "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"

    assert labels == %{
             standing: "PARTIAL_ALIVE",
             ga_eligible: false,
             crypto_mode: "SHA-512-CHAIN-PHASE0",
             extraction_mode: "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT",
             dcat_enabled: false
           }
  end
end
