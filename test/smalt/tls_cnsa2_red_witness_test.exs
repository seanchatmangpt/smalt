defmodule Smalt.TLSCnsa2RedWitnessTest do
  use ExUnit.Case, async: true

  @expected_ciphers [
    %{cipher: :aes_256_gcm, key_exchange: :any, mac: :aead, prf: :sha384}
  ]

  describe "RW-B6: 0x0014 (cnsa2-nss) TLS 1.3 profile enforcement" do
    test "enforce_cnsa2_groups/2 pins versions, groups, sigalgs, ciphers, verify, and verify_fun" do
      opts = Smalt.TLS.enforce_cnsa2_groups([], 0x0014)

      assert Keyword.fetch!(opts, :versions) == [:"tlsv1.3"]
      assert Keyword.fetch!(opts, :supported_groups) == [:mlkem1024]
      assert Keyword.fetch!(opts, :signature_algs) == [:mldsa87]
      assert Keyword.fetch!(opts, :signature_algs_cert) == [:mldsa87]
      assert Keyword.fetch!(opts, :ciphers) == @expected_ciphers
      assert Keyword.fetch!(opts, :verify) == :verify_peer

      {fun, state} = Keyword.fetch!(opts, :verify_fun)
      assert is_function(fun, 3)
      assert state == []
    end

    test "enforce_cnsa2_groups/2 rejects non-CNSA2 and forbidden groups with 0xE820" do
      hybrid_group = String.to_atom("x25519" <> "mlkem768")

      for forbidden <- [hybrid_group, :secp384r1, :secp521r1, :x25519, :mlkem768] do
        assert_raise ArgumentError, ~r/0xE820/, fn ->
          Smalt.TLS.enforce_cnsa2_groups([supported_groups: [forbidden]], 0x0014)
        end
      end
    end

    test "enforce_cnsa2_groups/2 leaves non-0x0014 profiles unchanged" do
      input = [versions: [:"tlsv1.3", :"tlsv1.2"], supported_groups: [:x25519]]
      assert Smalt.TLS.enforce_cnsa2_groups(input, 0x0015) == input
    end

    test "accessors expose exact 0x0014 pins" do
      assert Smalt.TLS.cnsa2_versions() == [:"tlsv1.3"]
      assert Smalt.TLS.cnsa2_supported_groups() == [:mlkem1024]
      assert Smalt.TLS.cnsa2_signature_algs() == [:mldsa87]
      assert Smalt.TLS.cnsa2_ciphers() == @expected_ciphers
    end
  end

  describe "RW-B6: CVE-2026-130425 verify_fun signatureAlgorithm match" do
    @alg_a {:AlgorithmIdentifier, {1, 2, 840, 113_549, 1, 1, 11}, :asn1_NOVALUE}
    @alg_b {:AlgorithmIdentifier, {1, 2, 840, 113_549, 1, 1, 12}, :asn1_NOVALUE}

    defp build_otp_cert(inner_alg, outer_alg) do
      tbs =
        {:OTPTBSCertificate, :v3, 1, inner_alg, {:rdnSequence, []}, :validity,
         {:rdnSequence, []}, :spki, :asn1_NOVALUE, :asn1_NOVALUE, []}

      {:OTPCertificate, tbs, outer_alg, <<0>>}
    end

    test "accepts matching OTPCertificate.signatureAlgorithm and OTPTBSCertificate.signature" do
      {fun, state} = Smalt.TLS.cnsa2_verify_fun()
      cert = build_otp_cert(@alg_a, @alg_a)

      assert fun.(cert, :valid, state) == {:valid, state}
      assert fun.(cert, :valid_peer, state) == {:valid, state}
    end

    test "red witness: rejects mismatched signature algorithms" do
      {fun, state} = Smalt.TLS.cnsa2_verify_fun()
      cert = build_otp_cert(@alg_a, @alg_b)

      assert fun.(cert, :valid, state) == {:fail, :signature_algorithm_mismatch}
      assert fun.(cert, :valid_peer, state) == {:fail, :signature_algorithm_mismatch}
    end

    test "red witness: rejects malformed certificate tuple" do
      {fun, state} = Smalt.TLS.cnsa2_verify_fun()
      assert fun.(:not_a_cert, :valid_peer, state) == {:fail, :signature_algorithm_mismatch}
    end

    test "propagates {:bad_cert, reason} and {:extension, _}" do
      {fun, state} = Smalt.TLS.cnsa2_verify_fun()
      assert fun.(:ignored, {:bad_cert, :selfsigned_peer}, state) == {:fail, {:bad_cert, :selfsigned_peer}}
      assert fun.(:ignored, {:extension, :ext}, state) == {:unknown, state}
    end
  end
end
