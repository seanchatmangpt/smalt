defmodule Smalt.Aoq.Cnsa2ProfileGuardTest do
  @moduledoc false
  use ExUnit.Case, async: true

  alias Smalt.Aoq.Cnsa2ProfileGuard

  @cnsa2_nss_profile 0x0014
  @slh_dsa_profile 0x0015
  @unknown_profile 0x9999

  @cnsa2_allowed_algorithms [
    "sha-512",
    "aes-256-gcm",
    "aes-256-gmac",
    "hkdf-sha-512",
    "ml-kem-1024",
    "ml-dsa-87",
    "lms",
    "xmss"
  ]

  @cnsa2_rejected_algorithms [
    "slh-dsa-sha2-256f",
    "rsa-2048",
    "ecdsa-p256",
    "sha-256",
    "ml-dsa-44",
    "ed25519",
    "blake2b",
    "ml-kem-768",
    "ml-dsa-65"
  ]

  defp assert_admitted(profile_id, algorithm) do
    result = Cnsa2ProfileGuard.admit_algorithm(profile_id, algorithm)

    assert result == :ok or match?({:ok, _}, result),
           "expected #{inspect(algorithm)} on profile 0x#{Integer.to_string(profile_id, 16)} to be admitted, got #{inspect(result)}"
  end

  test "admits all 8 allowed 0x0014 CNSA 2.0 NSS algorithms" do
    assert length(@cnsa2_allowed_algorithms) == 8

    for algorithm <- @cnsa2_allowed_algorithms do
      assert_admitted(@cnsa2_nss_profile, algorithm)
    end
  end

  test "red witness: refuses disallowed algorithms on 0x0014 with 0xE820" do
    rejected = @cnsa2_rejected_algorithms ++ [Enum.join(["bla", "ke3"])]

    for algorithm <- rejected do
      assert Cnsa2ProfileGuard.admit_algorithm(@cnsa2_nss_profile, algorithm) ==
               {:error, {:refusal, 0xE820, :algorithm_not_in_cnsa2_allowlist}}
    end
  end

  test "admits slh-dsa-sha2-256f under 0x0015 profile" do
    assert_admitted(@slh_dsa_profile, "slh-dsa-sha2-256f")
  end

  test "red witness: refuses unknown profile 0x9999 with 0xE820" do
    for algorithm <- ["sha-512", "slh-dsa-sha2-256f"] do
      assert Cnsa2ProfileGuard.admit_algorithm(@unknown_profile, algorithm) ==
               {:error, {:refusal, 0xE820, :unknown_profile}}
    end
  end
end
