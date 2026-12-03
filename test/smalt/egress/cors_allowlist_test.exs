defmodule Smalt.Egress.CorsAllowlistTest do
  use ExUnit.Case, async: true
  import Plug.Conn

  alias Smalt.HTTP.CORS

  doctest Smalt.HTTP.CORS

  defp run(origin, opts) do
    Plug.Test.conn(:get, "/")
    |> put_req_header("origin", origin)
    |> CORS.call(CORS.init(opts))
  end

  test "loopback default admits loopback origins on any port, echoed not wildcard" do
    for o <- ["http://localhost:3000", "http://127.0.0.1:8443", "https://localhost"] do
      conn = run(o, origin: CORS.resolve_origins(nil))
      assert get_resp_header(conn, "access-control-allow-origin") == [o]
      assert get_resp_header(conn, "vary") == ["origin"]
    end
  end

  test "loopback default refuses foreign and lookalike origins" do
    for o <- ["https://evil.example", "http://localhost.evil.example", "null"] do
      conn = run(o, origin: :loopback)
      assert get_resp_header(conn, "access-control-allow-origin") == []
    end
  end

  test "explicit allowlist admits only listed origins" do
    opts = [origin: ["https://a.example"]]
    assert get_resp_header(run("https://a.example", opts), "access-control-allow-origin") ==
             ["https://a.example"]

    assert get_resp_header(run("http://localhost:1", opts), "access-control-allow-origin") == []
  end

  test "explicit wildcard remains an opt-in" do
    conn = run("https://x.example", origin: ["*"])
    assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
  end

  test "host allowlist defaults to loopback and honors configured list" do
    assert CORS.host_allowed?("127.0.0.1", nil)
    refute CORS.host_allowed?("evil.example", nil)
    assert CORS.host_allowed?("Svc.Example", ["svc.example"])
    refute CORS.host_allowed?("other.example", ["svc.example"])
  end
end
