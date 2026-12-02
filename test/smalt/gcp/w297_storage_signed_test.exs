defmodule Smalt.GCP.W297StorageSignedTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Smalt.GCP.Storage.{Router, Server}

  @key "w297-signing-key"

  setup do
    name = :"w297_srv_#{System.unique_integer([:positive])}"
    start_supervised!({Server, name: name})
    {:ok, srv: name}
  end

  defp put_obj(srv, key_opts \\ []) do
    opts = [server: srv] ++ key_opts

    conn(:put, "/bkt/obj.txt", "hello")
    |> Router.call(Router.init(opts))
  end

  defp seed(srv) do
    Server.call(srv, &Smalt.GCP.Storage.create_bucket(&1, "bkt", %{}))
    assert put_obj(srv).status == 200
  end

  test "signing key configured + signature absent is refused 403", %{srv: srv} do
    seed(srv)
    conn = conn(:get, "/bkt/obj.txt") |> Router.call(Router.init(server: srv, signing_key: @key))
    assert conn.status == 403
    assert conn.resp_body =~ "Missing or malformed signed URL parameters"
  end

  test "valid signed URL is admitted", %{srv: srv} do
    seed(srv)
    url = Smalt.GCP.Storage.sign_url("GET", "bkt", "obj.txt", key: @key)
    conn = conn(:get, url) |> Router.call(Router.init(server: srv, signing_key: @key))
    assert conn.status == 200
    assert conn.resp_body == "hello"
  end

  test "tampered signature is refused 403", %{srv: srv} do
    seed(srv)
    url = Smalt.GCP.Storage.sign_url("GET", "bkt", "obj.txt", key: "other-key")
    conn = conn(:get, url) |> Router.call(Router.init(server: srv, signing_key: @key))
    assert conn.status == 403
  end

  test "no signing key configured keeps unsigned access", %{srv: srv} do
    seed(srv)
    conn = conn(:get, "/bkt/obj.txt") |> Router.call(Router.init(server: srv))
    assert conn.status == 200
  end

  test "handler crash returns generic 500 without leaking exception text", %{srv: srv} do
    ExUnit.CaptureLog.capture_log(fn ->
      assert {:error, %{status: 500, message: msg}} =
               Server.call(srv, fn _ -> raise "secret-internal-detail" end)

      refute msg =~ "secret-internal-detail"
      assert msg == "Internal error"
    end)
  end

  test "malformed JWT assertions are :error not crash" do
    assert Smalt.GCP.Identity.verify("not-a-jwt") == {:error, :invalid_token}
  end
end
