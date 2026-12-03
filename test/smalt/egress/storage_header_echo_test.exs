defmodule Smalt.Egress.StorageHeaderEchoTest do
  # V2611-2057/2156: blob GET/HEAD must not echo stored credential request
  # headers; x-ms-meta-* still rides. Real router, real blob store.
  use ExUnit.Case, async: false

  @account "acct-hdrecho"
  @version "2023-11-03"

  defp call(method, path, opts \\ []) do
    conn =
      Plug.Test.conn(method, path, opts[:body])
      |> Plug.Conn.put_req_header("x-ms-version", @version)
      |> then(fn c ->
        Enum.reduce(opts[:headers] || [], c, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
      end)

    Smalt.EgressRouter.call(conn, [])
  end

  test "GET/HEAD omit authorization and cookie, keep x-ms-meta-*" do
    assert call(:put, "/#{@account}/echo?restype=container").status in [201, 409]

    put =
      call(:put, "/#{@account}/echo/b.txt",
        body: "0123456789",
        headers: [
          {"x-ms-blob-type", "BlockBlob"},
          {"authorization", "SharedKey acct:secretsig"},
          {"cookie", "session=abc"},
          {"x-ms-meta-foo", "bar"}
        ]
      )

    assert put.status == 201

    for method <- [:get, :head] do
      conn = call(method, "/#{@account}/echo/b.txt")
      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "authorization") == []
      assert Plug.Conn.get_resp_header(conn, "cookie") == []
      assert Plug.Conn.get_resp_header(conn, "set-cookie") == []
      assert Plug.Conn.get_resp_header(conn, "x-ms-meta-foo") == ["bar"]
    end
  end
end
