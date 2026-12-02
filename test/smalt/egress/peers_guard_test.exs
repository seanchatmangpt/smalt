defmodule Smalt.EgressRouter.PeersGuardTest do
  use ExUnit.Case, async: false

  alias Smalt.EgressRouter.Peers

  setup do
    prev = Application.get_env(:smalt, :peers)
    Application.put_env(:smalt, :peers, control: "http://peer:80")

    on_exit(fn ->
      if is_nil(prev),
        do: Application.delete_env(:smalt, :peers),
        else: Application.put_env(:smalt, :peers, prev)
    end)

    :ok
  end

  test "prefix-spoofing and userinfo URLs are refused" do
    assert {:refused, :R_missing_authority} = Peers.guard("http://peer:80.evil.com/")
    assert {:refused, :R_missing_authority} = Peers.guard("http://peer:80@evil/")
    assert {:refused, :R_missing_authority} = Peers.guard("http://10.0.0.1/")
  end

  test "configured peer (case-insensitive host) and 127.0.0.0/8 are allowed" do
    assert :ok = Peers.guard("http://PEER:80/x")
    assert :ok = Peers.guard("http://127.0.0.2/x")
    assert :ok = Peers.guard("http://127.0.0.1/x")
  end

  test "prefix confusion, port mismatch, scheme mismatch, userinfo are refused" do
    Application.put_env(:smalt, :peers, control: "https://good.example")

    assert :ok = Peers.guard("https://good.example/x")
    assert :ok = Peers.guard("https://GOOD.example:443/x")
    for url <- [
          "https://good.example.evil/",
          "https://good.example.evil.com/x",
          "https://good.example@evil.com/",
          "https://user:pw@good.example/",
          "https://evil.com/good.example",
          "https://good.example:8443/",
          "http://good.example/",
          "https://xgood.example/"
        ] do
      assert {:refused, :R_missing_authority} = Peers.guard(url), url
    end
  end

  test "peer endpoint with a path matches only on a segment boundary" do
    Application.put_env(:smalt, :peers, control: "http://peer:4000/api")

    assert :ok = Peers.guard("http://peer:4000/api")
    assert :ok = Peers.guard("http://peer:4000/api/")
    assert :ok = Peers.guard("http://peer:4000/api/v1")
    assert {:refused, :R_missing_authority} = Peers.guard("http://peer:4000/apix")
    assert {:refused, :R_missing_authority} = Peers.guard("http://peer:4000/")
    assert {:refused, :R_missing_authority} = Peers.guard("http://peer:4000.evil.com/api")
    assert {:refused, :R_missing_authority} = Peers.guard("http://peer:4001/api")
  end

  test "path traversal forms never pass the endpoint path prefix" do
    Application.put_env(:smalt, :peers, control: "http://peer:4000/api")

    for path <- [
          "/api/../admin",
          "/api/%2e%2e/admin",
          "/api/%2E%2E/x",
          "/api/./x",
          "/api/%2e/x",
          "/api//x",
          "/api/%2e%2e",
          "/api/%2Fx",
          "/api/%zz",
          "//api/x"
        ] do
      assert {:refused, :R_missing_authority} = Peers.guard("http://peer:4000" <> path), path
    end

    assert :ok = Peers.guard("http://peer:4000/api/a%20b")
    assert :ok = Peers.guard("http://peer:4000/api/v1/")
  end

  test "loopback host match is case-insensitive" do
    assert :ok = Peers.guard("http://LOCALHOST/x")
    assert :ok = Peers.guard("http://LocalHost:8443/x")
  end

  test "refusals increment the counter" do
    before = Peers.refused_connects()
    assert {:refused, _} = Peers.guard("http://10.0.0.1/")
    assert Peers.refused_connects() == before + 1
  end
end
