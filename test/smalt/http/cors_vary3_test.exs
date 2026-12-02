defmodule Smalt.HTTP.CorsVary3Test do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  alias Smalt.HTTP.CORS

  @allow [origin: ["https://a.example"], headers: []]

  test "allowlist: non-listed origin still carries vary: origin" do
    conn =
      conn(:get, "/")
      |> put_req_header("origin", "https://evil.example")
      |> CORS.call(@allow)

    assert get_resp_header(conn, "access-control-allow-origin") == []
    assert get_resp_header(conn, "vary") == ["origin"]
  end

  test "allowlist: no-Origin request still carries vary: origin" do
    conn = conn(:get, "/") |> CORS.call(@allow)
    assert get_resp_header(conn, "vary") == ["origin"]
  end

  test "wildcard origins: no-Origin request has no vary" do
    conn = conn(:get, "/") |> CORS.call(origin: ["*"], headers: [])
    assert get_resp_header(conn, "vary") == []
  end

  test "existing Vary is merged, not clobbered" do
    conn =
      conn(:get, "/")
      |> put_resp_header("vary", "accept-encoding")
      |> put_req_header("origin", "https://a.example")
      |> CORS.call(@allow)

    assert get_resp_header(conn, "vary") == ["accept-encoding, origin"]
  end

  test "existing Vary already naming Origin is not duplicated" do
    conn =
      conn(:get, "/")
      |> put_resp_header("vary", "Origin")
      |> put_req_header("origin", "https://a.example")
      |> CORS.call(@allow)

    assert get_resp_header(conn, "vary") == ["Origin"]
  end

  test "echoed access-control-request-headers adds vary even under wildcard origin" do
    conn =
      conn(:options, "/")
      |> put_req_header("origin", "https://a.example")
      |> put_req_header("access-control-request-headers", "x-foo")
      |> CORS.call(origin: ["*"], headers: ["*"])

    assert get_resp_header(conn, "access-control-allow-headers") == ["x-foo"]
    assert get_resp_header(conn, "vary") == ["access-control-request-headers"]
  end

  test "mcp loopback-refusal 403 carries vary: origin" do
    conn =
      conn(:get, "/")
      |> put_req_header("origin", "https://evil.example")
      |> Smalt.Mcp.Router.call(Smalt.Mcp.Router.init([]))

    assert conn.status == 403
    assert "origin" in (get_resp_header(conn, "vary") |> Enum.flat_map(&String.split(&1, ", ")))
  end

  test "mcp 405 on HEAD advertises exactly GET, POST" do
    conn = conn(:head, "/") |> Smalt.Mcp.Router.call(Smalt.Mcp.Router.init([]))
    assert conn.status == 405
    assert get_resp_header(conn, "allow") == ["GET, POST"]
  end
end
