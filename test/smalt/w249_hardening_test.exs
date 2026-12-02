defmodule Smalt.W249HardeningTest do
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)

  defp src(rel), do: File.read!(Path.join(@root, rel))

  test "transport.ex: verify_none appears only inside the env-gated branch" do
    s = src("popcorn_demo/lib/popcorn_demo/transport.ex")
    assert s =~ "verify: :verify_peer"
    assert s =~ "cacerts: :public_key.cacerts_get()"
    assert s =~ "customize_hostname_check"
    assert s =~ "SMALT_POPCORN_INSECURE_TLS"

    [before_gate, after_gate] = String.split(s, "SMALT_POPCORN_INSECURE_TLS", parts: 2)
    refute before_gate =~ "verify_none"
    assert length(Regex.scan(~r/verify: :verify_none/, after_gate)) == 1
  end

  test "redis_wire.ex: refusal log never inspects the full reason" do
    s = src("lib/smalt/data_plane/redis_wire.ex")
    refute s =~ ~S|refused: #{inspect(reason)}|
    assert s =~ "refusal_class(reason)"
  end

  test "fe_bundle_probe.ex: env var name is Regex.escape'd before interpolation" do
    s = src("lib/smalt/servengine_sim/fe_bundle_probe.ex")
    assert s =~ "Regex.escape(var_name)"
  end

  test "Regex.escape neutralises a hostile variable name" do
    hostile = "A|.*(?:x)"
    re = Regex.compile!("%" <> Regex.escape(hostile) <> "%")
    assert Regex.match?(re, "%" <> hostile <> "%")
    refute Regex.match?(re, "%anything%")
  end

  test "enclave state.ex: LRO poll has attempt cap, monotonic deadline, typed timeout" do
    s = src("lib/smalt/enclave/state.ex")
    assert s =~ "@lro_poll_max 600"
    assert s =~ "System.monotonic_time(:millisecond)"
    assert s =~ "{:lro_timeout, :attempt_cap}"
    assert s =~ "{:lro_timeout, :deadline}"
    assert s =~ "# SLEEP-CLASS: POLL-STEP"
  end
end
