defmodule Smalt.Mcp.RouterHardening2Test do
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Smalt.Mcp.Router

  defp call(conn), do: Router.call(conn, Router.init([]))

  defp rpc_body(method),
    do: Jason.encode!(%{"jsonrpc" => "2.0", "method" => method, "id" => 1})

  test "nosniff on success, 404, 405, 415 and parse-error responses" do
    ok =
      conn(:post, "/", rpc_body("tools/list"))
      |> put_req_header("content-type", "application/json")
      |> call()

    assert ok.status == 200
    assert get_resp_header(ok, "x-content-type-options") == ["nosniff"]

    for c <- [
          call(conn(:get, "/nope")),
          call(conn(:put, "/", "")),
          call(conn(:post, "/", "x") |> put_req_header("content-type", "text/plain")),
          call(conn(:post, "/", "{") |> put_req_header("content-type", "application/json"))
        ] do
      assert get_resp_header(c, "x-content-type-options") == ["nosniff"]
    end
  end

  test "unsupported methods on / get 405 with Allow" do
    for m <- [:put, :delete, :patch] do
      c = call(conn(m, "/", ""))
      assert c.status == 405
      assert get_resp_header(c, "allow") == ["GET, POST"]
      assert %{"error" => %{"data" => %{"code" => "METHOD_NOT_ALLOWED"}}} = Jason.decode!(c.resp_body)
    end
  end

  test "non-JSON content-type on POST is 415, JSON variants are accepted" do
    bad =
      conn(:post, "/", rpc_body("tools/list"))
      |> put_req_header("content-type", "text/plain")
      |> call()

    assert bad.status == 415
    assert %{"error" => %{"data" => %{"code" => "UNSUPPORTED_MEDIA_TYPE"}}} = Jason.decode!(bad.resp_body)

    for ct <- ["application/json; charset=utf-8", "APPLICATION/JSON", "application/vnd.x+json"] do
      c =
        conn(:post, "/", rpc_body("tools/list"))
        |> put_req_header("content-type", ct)
        |> call()

      assert c.status == 200
    end
  end

  test "typed plug-status crash renders a fixed body, never exception text" do
    # Malformed percent-encoding in the query string carries the offending
    # bytes in the exception message (Plug.Conn.InvalidQueryError, status 400
    # when raised). Whether or not the router reaches that raise, the body the
    # client sees must never echo the secret or any exception text.
    secret = "SECRETDETAIL9f3a"

    {status, body} =
      try do
        c = call(conn(:get, "/?" <> secret <> "=%ZZ%"))
        {c.status, c.resp_body}
      rescue
        e in Plug.Conn.WrapperError ->
          {e.conn.status, e.conn.resp_body}
      end

    refute body =~ secret
    refute body =~ "** ("
    refute body =~ "Plug.Conn"

    if status == 400 and body != "" do
      assert %{"jsonrpc" => "2.0", "error" => %{"message" => "Bad request."}} =
               Jason.decode!(body)
    end
  end

  test "error bodies carry no stack, module, or file text" do
    bodies = [
      call(conn(:post, "/", "{not json") |> put_req_header("content-type", "application/json")).resp_body,
      call(conn(:post, "/", "[1]") |> put_req_header("content-type", "application/json")).resp_body,
      call(conn(:get, "/missing")).resp_body,
      call(conn(:put, "/", "")).resp_body
    ]

    for b <- bodies do
      refute b =~ "** ("
      refute b =~ ".ex:"
      refute b =~ "Elixir."
      refute b =~ "lib/smalt"
    end
  end
end
