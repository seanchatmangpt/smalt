defmodule Smalt.FnoxHostingTest do
  @moduledoc """
  Tests for zero-GCP local `fnox.io` hosting plugs in Smalt:
  `Smalt.FnoxHeadersPlug`, `Smalt.FnoxHostRouter`, and `Smalt.FnoxWaferStatic`.
  """
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Smalt.FnoxHeadersPlug
  alias Smalt.FnoxHostRouter
  alias Smalt.FnoxWaferStatic

  @required_csp_directives [
    "default-src 'self'",
    "script-src 'self' 'wasm-unsafe-eval'",
    "style-src 'self'",
    "connect-src 'self'",
    "frame-ancestors 'none'",
    "base-uri 'none'",
    "object-src 'none'",
    "form-action 'none'"
  ]

  defp assert_isolation_headers(conn) do
    assert get_resp_header(conn, "cross-origin-opener-policy") == ["same-origin"]
    assert get_resp_header(conn, "cross-origin-embedder-policy") == ["require-corp"]
    assert get_resp_header(conn, "cross-origin-resource-policy") == ["same-origin"]
    assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]

    assert [csp] = get_resp_header(conn, "content-security-policy")
    directives = csp |> String.split(";") |> Enum.map(&String.trim/1)

    for directive <- @required_csp_directives do
      assert directive in directives,
             "expected CSP #{inspect(csp)} to contain directive #{inspect(directive)}"
    end
  end

  defp local_conn(method, path, fnox_host) do
    conn(method, path)
    |> Map.put(:host, "127.0.0.1")
    |> put_req_header("x-fnox-host", fnox_host)
  end

  describe "Smalt.FnoxHeadersPlug" do
    test "sets COOP, COEP, CORP, X-Robots-Tag, nosniff, and strict CSP headers" do
      conn = FnoxHeadersPlug.call(conn(:get, "/"), FnoxHeadersPlug.init([]))

      assert_isolation_headers(conn)
      assert get_resp_header(conn, "x-fnox-crypto-profile") == []
    end

    test "sets x-fnox-crypto-profile for profile_id 0x0014 and 0x0015" do
      conn_14 =
        FnoxHeadersPlug.call(conn(:get, "/"), FnoxHeadersPlug.init(profile_id: 0x0014))

      assert_isolation_headers(conn_14)
      assert get_resp_header(conn_14, "x-fnox-crypto-profile") == ["0x0014"]

      conn_15 =
        FnoxHeadersPlug.call(conn(:get, "/"), FnoxHeadersPlug.init(profile_id: 0x0015))

      assert_isolation_headers(conn_15)
      assert get_resp_header(conn_15, "x-fnox-crypto-profile") == ["0x0015"]
    end

    test "Red Witness: invalid profile_id 0x0001 raises ArgumentError" do
      assert_raise ArgumentError, ~r/invalid :profile_id/, fn ->
        FnoxHeadersPlug.init(profile_id: 0x0001)
      end

      assert_raise ArgumentError, ~r/invalid :profile_id/, fn ->
        FnoxHeadersPlug.call(conn(:get, "/"), profile_id: 0x0001)
      end
    end

    test "Red Witness: duplicate profile_id raises ArgumentError" do
      assert_raise ArgumentError, ~r/duplicate :profile_id/, fn ->
        FnoxHeadersPlug.init(profile_id: 0x0014, profile_id: 0x0015)
      end
    end

    test "Red Witness: unknown or string option keys raise ArgumentError" do
      assert_raise ArgumentError, fn ->
        FnoxHeadersPlug.init(unknown_opt: true)
      end

      assert_raise ArgumentError, fn ->
        FnoxHeadersPlug.init(%{"profile_id" => 0x0014})
      end

      assert_raise ArgumentError, fn ->
        FnoxHeadersPlug.init(%{profile_id: 0x0014, extra: :bad})
      end

      assert_raise ArgumentError, fn ->
        FnoxHeadersPlug.call(conn(:get, "/"), %{"profile_id" => 0x0014})
      end
    end

    test "strips stale x-fnox-crypto-profile response header when profile_id is nil" do
      conn =
        conn(:get, "/")
        |> put_resp_header("x-fnox-crypto-profile", "0x0014")
        |> FnoxHeadersPlug.call(FnoxHeadersPlug.init(profile_id: nil))

      assert_isolation_headers(conn)
      assert get_resp_header(conn, "x-fnox-crypto-profile") == []
    end
  end

  describe "Smalt.FnoxHostRouter" do
    test "routes platform.fnox.io, clearing.fnox.io, and demo.fnox.io on 127.0.0.1 with gcp_required: false" do
      opts = FnoxHostRouter.init([])

      for {host, expected_surface, expected_sandbox?} <- [
            {"platform.fnox.io", "platform", false},
            {"clearing.fnox.io", "clearing", false},
            {"demo.fnox.io", "sandbox:demo", true}
          ] do
        health = FnoxHostRouter.call(local_conn(:get, "/healthz", host), opts)
        assert health.status == 200
        assert_isolation_headers(health)
        assert Jason.decode!(health.resp_body) == %{
                 "status" => "ok",
                 "substrate" => "smalt",
                 "gcp_required" => false,
                 "surface" => expected_surface
               }

        ready = FnoxHostRouter.call(local_conn(:get, "/readyz", host), opts)
        assert ready.status == 200
        ready_body = Jason.decode!(ready.resp_body)
        assert ready_body["ready"] == true
        assert ready_body["gcp_required"] == false

        caps = FnoxHostRouter.call(local_conn(:get, "/fnox/capabilities", host), opts)
        assert caps.status == 200
        assert_isolation_headers(caps)
        caps_body = Jason.decode!(caps.resp_body)
        assert caps_body["surface"] == expected_surface
        assert caps_body["sandbox_preview_only"] == expected_sandbox?
        assert caps_body["hosting_mode"] == "smalt_local_zero_gcp"

        if expected_sandbox? do
          assert caps_body["human_escalation_verbs"] == []
        else
          assert caps_body["human_escalation_verbs"] != []
        end
      end
    end

    test "Red Witness: unknown host evil.example.com returns 404 JSON" do
      opts = FnoxHostRouter.init([])
      conn = FnoxHostRouter.call(local_conn(:get, "/healthz", "evil.example.com"), opts)

      assert conn.status == 404
      assert conn.halted
      assert_isolation_headers(conn)
      assert get_resp_header(conn, "content-type") |> List.first() =~ "application/json"
      assert Jason.decode!(conn.resp_body) == %{"error" => "UNKNOWN_FNOX_HOST"}
    end

    test "Red Witness: ignores x-fnox-host override on non-local conn.host" do
      opts = FnoxHostRouter.init([])

      conn =
        conn(:get, "/healthz")
        |> Map.put(:host, "evil.example.com")
        |> put_req_header("x-fnox-host", "platform.fnox.io")
        |> FnoxHostRouter.call(opts)

      assert conn.status == 404
      assert Jason.decode!(conn.resp_body) == %{"error" => "UNKNOWN_FNOX_HOST"}
    end

    test "Red Witness: denies x-fnox-host override when conn.remote_ip is non-loopback even if Host is localhost" do
      opts = FnoxHostRouter.init([])

      conn =
        conn(:get, "/healthz")
        |> Map.put(:host, "localhost")
        |> Map.put(:remote_ip, {203, 0, 113, 10})
        |> put_req_header("x-fnox-host", "platform.fnox.io")
        |> FnoxHostRouter.call(opts)

      assert conn.status == 404
      assert conn.halted
      assert_isolation_headers(conn)
      assert Jason.decode!(conn.resp_body) == %{"error" => "UNKNOWN_FNOX_HOST"}
    end

    test "Red Witness: leading and trailing hyphen labels return 404" do
      opts = FnoxHostRouter.init([])

      for bad_host <- ["-bad.fnox.io", "bad-.fnox.io"] do
        conn = FnoxHostRouter.call(local_conn(:get, "/healthz", bad_host), opts)

        assert conn.status == 404
        assert conn.halted
        assert_isolation_headers(conn)
        assert Jason.decode!(conn.resp_body) == %{"error" => "UNKNOWN_FNOX_HOST"}
      end
    end
  end

  describe "Smalt.FnoxWaferStatic" do
    test "safe_asset_path/2 rejects traversal, null bytes, and backslashes" do
      root = Path.join(System.tmp_dir!(), "fnox_wafer_guard_#{System.unique_integer([:positive])}")

      assert FnoxWaferStatic.safe_asset_path(root, "../secret") == {:error, :path_traversal}
      assert FnoxWaferStatic.safe_asset_path(root, "/assets/../../secret") == {:error, :path_traversal}
      assert FnoxWaferStatic.safe_asset_path(root, "%2e%2e/secret") == {:error, :path_traversal}
      assert FnoxWaferStatic.safe_asset_path(root, "%252e%252e/secret") == {:error, :path_traversal}
      assert FnoxWaferStatic.safe_asset_path(root, "app.wasm" <> <<0>> <> ".txt") == {:error, :path_traversal}
      assert FnoxWaferStatic.safe_asset_path(root, "app.wasm%00.txt") == {:error, :path_traversal}
      assert FnoxWaferStatic.safe_asset_path(root, "..\\secret") == {:error, :path_traversal}

      assert FnoxWaferStatic.safe_asset_path(root, "/app.wasm") == {:ok, Path.expand("app.wasm", root)}
      assert FnoxWaferStatic.safe_asset_path(root, "/") == {:ok, Path.expand("index.html", root)}
    end

    test "mime_type/1 returns application/wasm for .wasm and expected wafer types" do
      assert FnoxWaferStatic.mime_type("wafer.wasm") == "application/wasm"
      assert FnoxWaferStatic.mime_type("WAFER.WASM") == "application/wasm"
      assert FnoxWaferStatic.mime_type("index.html") == "text/html; charset=utf-8"
      assert FnoxWaferStatic.mime_type("boot.mjs") == "text/javascript; charset=utf-8"
      assert FnoxWaferStatic.mime_type("manifest.json") == "application/json"
      assert FnoxWaferStatic.mime_type("blob.bin") == "application/octet-stream"
    end

    test "link_scanner_bot?/1 detects Safelinks and Proofpoint and preserves chronon timer" do
      safelinks_ua = "Mozilla/5.0 Microsoft Office Safelinks"
      proofpoint_ua = "Proofpoint-URL-Defense/1.0"
      browser_ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X) AppleWebKit/605.1.15"

      assert FnoxWaferStatic.link_scanner_bot?(safelinks_ua)
      assert FnoxWaferStatic.link_scanner_bot?(proofpoint_ua)
      refute FnoxWaferStatic.link_scanner_bot?(browser_ua)
      refute FnoxWaferStatic.link_scanner_bot?(nil)

      tmp_dir = Path.join(System.tmp_dir!(), "fnox_wafer_ua_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf(tmp_dir) end)

      wasm_bytes = <<0, 97, 115, 109, 1, 0, 0, 0>>
      File.write!(Path.join(tmp_dir, "wafer.wasm"), wasm_bytes)
      opts = FnoxWaferStatic.init(root: tmp_dir)

      scanner_conn =
        conn(:get, "/wafer.wasm")
        |> put_req_header("user-agent", safelinks_ua)
        |> FnoxWaferStatic.call(opts)

      assert scanner_conn.status == 200
      assert_isolation_headers(scanner_conn)
      assert get_resp_header(scanner_conn, "x-fnox-chronon-preserved") == ["true"]

      proofpoint_conn =
        conn(:get, "/wafer.wasm")
        |> put_req_header("user-agent", proofpoint_ua)
        |> FnoxWaferStatic.call(opts)

      assert proofpoint_conn.status == 200
      assert get_resp_header(proofpoint_conn, "x-fnox-chronon-preserved") == ["true"]

      normal_conn =
        conn(:get, "/wafer.wasm")
        |> put_req_header("user-agent", browser_ua)
        |> FnoxWaferStatic.call(opts)

      assert normal_conn.status == 200
      assert get_resp_header(normal_conn, "x-fnox-chronon-preserved") == []
    end

    test "chronon_expired?/3 returns false before 604800s and true at or after 604800s" do
      issued = 1_700_000_000

      refute FnoxWaferStatic.chronon_expired?(issued, issued + 604_799)
      assert FnoxWaferStatic.chronon_expired?(issued, issued + 604_800)
      assert FnoxWaferStatic.chronon_expired?(issued, issued + 604_801)
    end

    test "Red Witness: future issued_at_unix fails closed and non-positive TTL raises ArgumentError" do
      now = 1_700_000_000

      assert FnoxWaferStatic.chronon_expired?(now + 1, now) == true
      assert FnoxWaferStatic.chronon_expired?(now + 3_600, now, 604_800) == true

      for bad_ttl <- [0, -1, -604_800] do
        assert_raise ArgumentError, fn ->
          FnoxWaferStatic.chronon_expired?(now, now + 10, bad_ttl)
        end

        assert_raise ArgumentError, fn ->
          FnoxWaferStatic.init(root: System.tmp_dir!(), chronon_ttl_seconds: bad_ttl)
        end
      end
    end

    test "Red Witness: refuses symlink escaping temp root and double-encoded traversal" do
      suffix = System.unique_integer([:positive])
      tmp_dir = Path.join(System.tmp_dir!(), "fnox_wafer_root_#{suffix}")
      outside_dir = Path.join(System.tmp_dir!(), "fnox_wafer_outside_#{suffix}")
      File.mkdir_p!(tmp_dir)
      File.mkdir_p!(outside_dir)

      on_exit(fn ->
        File.rm_rf(tmp_dir)
        File.rm_rf(outside_dir)
      end)

      secret_path = Path.join(outside_dir, "secret.txt")
      File.write!(secret_path, "outside-secret")

      symlink_path = Path.join(tmp_dir, "escape.wasm")
      File.ln_s!(secret_path, symlink_path)

      opts = FnoxWaferStatic.init(root: tmp_dir)

      assert FnoxWaferStatic.safe_asset_path(tmp_dir, "/escape.wasm") == {:error, :path_traversal}

      symlink_conn = FnoxWaferStatic.call(conn(:get, "/escape.wasm"), opts)
      assert symlink_conn.status == 403
      assert symlink_conn.halted
      assert_isolation_headers(symlink_conn)

      double_encoded = FnoxWaferStatic.call(conn(:get, "/%252e%252e/secret"), opts)
      assert double_encoded.status == 403
      assert double_encoded.halted
      assert_isolation_headers(double_encoded)
    end

    test "serves a real temp file under System.tmp_dir!() and refuses traversal requests" do
      tmp_dir = Path.join(System.tmp_dir!(), "fnox_wafer_serve_#{System.unique_integer([:positive])}")
      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf(tmp_dir) end)

      wasm_bytes = <<0, 97, 115, 109, 1, 0, 0, 0>>
      File.write!(Path.join(tmp_dir, "runtime.wasm"), wasm_bytes)
      opts = FnoxWaferStatic.init(root: tmp_dir)

      served = FnoxWaferStatic.call(conn(:get, "/runtime.wasm"), opts)
      assert served.status == 200
      assert served.halted
      assert_isolation_headers(served)
      assert get_resp_header(served, "content-type") == ["application/wasm"]
      assert served.resp_body == wasm_bytes

      traversal = FnoxWaferStatic.call(conn(:get, "/../secret"), opts)
      assert traversal.status == 403
      assert traversal.halted
      assert_isolation_headers(traversal)

      missing = FnoxWaferStatic.call(conn(:get, "/missing.wasm"), opts)
      assert missing.status == 404
      assert missing.halted
      assert_isolation_headers(missing)
    end
  end
end
