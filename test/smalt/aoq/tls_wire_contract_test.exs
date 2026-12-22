defmodule Smalt.Aoq.TlsWireContractTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.TlsWireContract

  describe "contract constants" do
    test "tls_wire_cipher/0 returns TLS_AES_256_GCM_SHA384" do
      assert TlsWireContract.tls_wire_cipher() == "TLS_AES_256_GCM_SHA384"
    end

    test "envelope_digest/0 returns SHA-512" do
      assert TlsWireContract.envelope_digest() == "SHA-512"
    end

    test "initcwnd_bytes/0 returns 14_600" do
      assert TlsWireContract.initcwnd_bytes() == 14_600
    end

    test "cnsa2_profile_id/0 returns 0x0014" do
      assert TlsWireContract.cnsa2_profile_id() == 0x0014
    end
  end
end
