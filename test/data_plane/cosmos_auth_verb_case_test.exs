defmodule Smalt.DataPlane.Cosmos.AuthVerbCaseTest do
  # KD-G19 witness: real Azure Cosmos signs the UPPERCASE verb. The fix at
  # lib/smalt/data_plane/cosmos/auth.ex:73-75 upcases the verb inside
  # string_to_sign/4; these legs prove (1) the string-to-sign carries
  # "GET\n" as its first member, (2) a signature minted over the uppercase
  # string-to-sign validates, and (3) a signature minted over the lowercase
  # (pre-fix) string-to-sign is REJECTED — the fix is load-bearing.
  # Pure crypto/string asserts: no HTTP, no AAD fetch.
  use ExUnit.Case, async: true

  alias Smalt.DataPlane.Cosmos.Auth

  @verb :get
  @resource_type "dbs"
  @resource_link "dbs/mydb"
  @headers %{"x-ms-date" => "Mon, 06 Nov 2026 00:00:00 GMT"}
  @key "cltevUjABCcUGzgauOAEGC5f4VZQT3dPrOIWTn2YXvPFfJmBvnfJ2jN9aifUkA2TnKFnCKcUYQSTRx0VtOhqiQ=="

  defp sig_over(string_to_sign) do
    :crypto.mac(:hmac, :sha256, @key, string_to_sign)
    |> Base.encode64()
  end

  test "string_to_sign/4 first member is the UPPERCASE verb" do
    sts = Auth.string_to_sign(@verb, @resource_type, @resource_link, @headers)
    [verb_member | _] = String.split(sts, "\n")
    assert verb_member == "GET"
    refute verb_member == "get"
    # Full shape sanity: verb / type / link / downcased date / two empty members
    assert sts ==
             "GET\ndbs\ndbs/mydb\nmon, 06 nov 2026 00:00:00 gmt\n\n"
  end

  test "sig minted over the UPPERCASE string-to-sign validates" do
    sts = Auth.string_to_sign(@verb, @resource_type, @resource_link, @headers)
    sig = sig_over(sts)

    assert Auth.valid_master_sig?(
             @verb,
             @resource_type,
             @resource_link,
             @headers,
             sig,
             @key
           )
  end

  test "sig minted over the LOWERCASE string-to-sign is rejected" do
    lowercase_sts =
      "get\n#{@resource_type}\n#{@resource_link}\n#{String.downcase("Mon, 06 Nov 2026 00:00:00 GMT")}\n\n"

    sig = sig_over(lowercase_sts)

    refute Auth.valid_master_sig?(
             @verb,
             @resource_type,
             @resource_link,
             @headers,
             sig,
             @key
           )
  end
end

defmodule Smalt.DataPlane.Cosmos.AuthCrossRepoTest do
  # KD-G19 cross-repo handshake leg (smalt side). The arcus mint helper
  # (arcus/scripts/kd_g19_mint) writes a JSON fixture carrying its
  # Authorization header + newline-escaped string-to-sign; this test rebuilds
  # the string-to-sign with the smalt law (auth.ex string_to_sign/4, now
  # uppercase-verb post R-SMALT1), HMACs it with the SAME base64-decoded key
  # (arcus decodes before HMAC — see cosmos_auth.go CosmosMasterSig), and
  # asserts valid_master_sig?/6 accepts the arcus sig. Negative leg: a sig
  # over the LOWERCASE string-to-sign (the pre-R-SMALT1 law) is rejected.
  #
  # Fixture path comes from KD_G19_FIXTURE (written by the court script
  # arcus/scripts/kd_g19_handshake.sh). Chicago discipline: the fixture is a
  # real artifact produced by really running the Go mint helper — no mocks.
  use ExUnit.Case, async: true

  alias Smalt.DataPlane.Cosmos.Auth

  @resource_type "dbs"
  @resource_link "dbs/mydb"

  test "arcus-minted cosmos master-key sig validates under the smalt law" do
    path = System.get_env("KD_G19_FIXTURE") ||
             flunk("KD_G19_FIXTURE env var must point at the arcus mint fixture")

    fixture = path |> File.read!() |> Jason.decode!()

    verb = :get
    headers = %{"x-ms-date" => fixture["date"]}

    key_bytes = Base.decode64!(fixture["key"])

    arcus_sts = String.replace(fixture["string_to_sign"], "\\n", "\n")

    smalt_sts = Auth.string_to_sign(verb, @resource_type, @resource_link, headers)

    # Cross-repo agreement: the two laws derive the identical string-to-sign.
    assert smalt_sts == arcus_sts

    # And the arcus Authorization header validates (same decoded key bytes).
    assert Auth.valid_master_sig?(
             verb,
             @resource_type,
             @resource_link,
             headers,
             fixture["sig"],
             key_bytes
           )

    # Wire-shape check: the header carries the exact Cosmos envelope literal.
    assert String.starts_with?(
             fixture["authorization"],
             "type%3dmaster%26ver%3d1.0%26sig%3d"
           )
  end

  test "a sig over the LOWERCASE string-to-sign is rejected (negative leg)" do
    path = System.get_env("KD_G19_FIXTURE") ||
             flunk("KD_G19_FIXTURE env var must point at the arcus mint fixture")

    fixture = path |> File.read!() |> Jason.decode!()

    headers = %{"x-ms-date" => fixture["date"]}
    key_bytes = Base.decode64!(fixture["key"])

    lowercase_sts =
      "get\n#{@resource_type}\n#{@resource_link}\n#{String.downcase(fixture["date"])}\n\n"

    lowercase_sig =
      :crypto.mac(:hmac, :sha256, key_bytes, lowercase_sts)
      |> Base.encode64()

    refute Auth.valid_master_sig?(
             :get,
             @resource_type,
             @resource_link,
             headers,
             lowercase_sig,
             key_bytes
           )
  end
end
