defmodule Smalt.HTTP.HttpHardening2Test do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  alias Smalt.HTTP.CORS

  test "reflected origin carries vary: origin" do
    conn =
      conn(:get, "/")
      |> put_req_header("origin", "https://a.example")
      |> CORS.call(origin: ["https://a.example"], headers: [])

    assert get_resp_header(conn, "access-control-allow-origin") == ["https://a.example"]
    assert get_resp_header(conn, "vary") == ["origin"]
  end

  test "wildcard origin has no vary" do
    conn =
      conn(:get, "/")
      |> put_req_header("origin", "https://a.example")
      |> CORS.call(origin: ["*"], headers: [])

    assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    assert get_resp_header(conn, "vary") == []
  end

  test "disallowed origin gets no CORS headers" do
    conn =
      conn(:get, "/")
      |> put_req_header("origin", "https://evil.example")
      |> CORS.call(origin: ["https://a.example"], headers: [])

    assert get_resp_header(conn, "access-control-allow-origin") == []
    refute conn.halted
  end

  test "preflight from allowed origin is 204 and halted" do
    conn =
      conn(:options, "/")
      |> put_req_header("origin", "https://a.example")
      |> CORS.call(origin: ["https://a.example"], headers: [])

    assert conn.status == 204
    assert conn.halted
  end

  test "no origin passes through untouched" do
    conn = conn(:options, "/") |> CORS.call(origin: ["*"], headers: [])
    refute conn.halted
    assert conn.status == nil
  end
end
