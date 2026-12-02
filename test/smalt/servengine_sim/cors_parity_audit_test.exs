defmodule Smalt.ServengineSim.CorsParityAuditTest do
  use ExUnit.Case, async: true

  import Plug.Conn

  alias Smalt.ServengineSim.CorsParity

  @origin "https://servengine.fnox.io"

  defp run(method, headers, opts) do
    conn = Plug.Test.conn(method, "/api/rpc")
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    CorsParity.call(conn, CorsParity.init(opts))
  end

  describe "Vary merging" do
    test "appends origin to a pre-existing Vary instead of replacing it" do
      conn =
        Plug.Test.conn(:get, "/x")
        |> put_req_header("origin", @origin)
        |> put_resp_header("vary", "accept-encoding")
        |> CorsParity.call(cors_origins: [@origin])

      assert get_resp_header(conn, "vary") == ["accept-encoding, origin"]
    end

    test "does not duplicate origin when already present" do
      conn =
        Plug.Test.conn(:get, "/x")
        |> put_req_header("origin", @origin)
        |> put_resp_header("vary", "Accept-Encoding, Origin")
        |> CorsParity.call(cors_origins: [@origin])

      assert get_resp_header(conn, "vary") == ["Accept-Encoding, Origin"]
    end

    test "wildcard allow-origin emits no Vary" do
      conn = run(:get, [{"origin", @origin}], cors_origins: ["*"])
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      assert get_resp_header(conn, "vary") == []
    end
  end

  describe "preflight Access-Control-Request-Method" do
    test "valid preflight yields 204, allow-methods and max-age" do
      conn =
        run(
          :options,
          [{"origin", @origin}, {"access-control-request-method", "POST"}],
          cors_origins: [@origin], max_age: 600
        )

      assert conn.status == 204
      assert conn.halted
      assert get_resp_header(conn, "access-control-allow-methods") == ["GET,POST,PUT,PATCH,DELETE,OPTIONS"]
      assert get_resp_header(conn, "access-control-max-age") == ["600"]
    end

    test "disallowed requested method is refused with no allow headers" do
      conn =
        run(
          :options,
          [{"origin", @origin}, {"access-control-request-method", "TRACE"}],
          cors_origins: [@origin]
        )

      assert conn.status == 403
      assert conn.halted
      assert get_resp_header(conn, "access-control-allow-origin") == []
      assert get_resp_header(conn, "access-control-allow-methods") == []
    end

    test "OPTIONS without Access-Control-Request-Method is not a preflight" do
      conn = run(:options, [{"origin", @origin}], cors_origins: [@origin])

      refute conn.halted
      assert conn.state == :unset
      assert get_resp_header(conn, "access-control-allow-methods") == []
      assert get_resp_header(conn, "access-control-max-age") == []
    end
  end

  describe "wildcard, credentials and null origin" do
    test "never pairs literal * with allow-credentials true" do
      conn = run(:get, [{"origin", @origin}], cors_origins: ["*"], allow_credentials: true)

      assert get_resp_header(conn, "access-control-allow-origin") == [@origin]
      assert get_resp_header(conn, "access-control-allow-credentials") == ["true"]
    end

    test "Origin: null is never reflected, with wildcard or credentials" do
      for opts <- [[cors_origins: ["*"]], [cors_origins: ["*"], allow_credentials: true]] do
        conn = run(:get, [{"origin", "null"}], opts)
        assert get_resp_header(conn, "access-control-allow-origin") == []
        assert get_resp_header(conn, "access-control-allow-credentials") == []
      end
    end
  end
end
