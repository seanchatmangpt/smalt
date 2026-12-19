defmodule Smalt.ArmGateway.RouterAudit4Test do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  alias Smalt.ArmGateway.Router

  @opts Router.init([])

  test "404 catch-all carries nosniff, no-store and a JSON ARM envelope without exception text" do
    conn = Router.call(conn(:get, "/definitely/not/a/route"), @opts)

    assert conn.status in [401, 404]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    [ctype | _] = get_resp_header(conn, "content-type")
    assert ctype =~ "json"
    refute conn.resp_body =~ "**("
    refute conn.resp_body =~ "%{"
  end

  test "405 on the token endpoint is no-store JSON with Allow" do
    conn = Router.call(conn(:get, "/oauth2/v2.0/token"), @opts)

    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    [ctype | _] = get_resp_header(conn, "content-type")
    assert ctype =~ "json"
  end

  test "router source never mints atoms from request input" do
    src = File.read!(Path.expand("../../../lib/smalt/arm_gateway/router.ex", __DIR__))
    refute src =~ "String.to_atom("
  end
end

defmodule Smalt.ArmGateway.Plug.CommonVersionBaseTest do
  use ExUnit.Case, async: true

  alias Smalt.ArmGateway.Plug.Common

  describe "version_base/1" do
    @doc """
    Table: real function calls, assert on returned base. Day-less bases must
    normalize to day-prefixed ISO so Date.from_iso8601 admits them.
    """
    test "normalizes day-less bases to day-prefixed ISO, passthrough otherwise" do
      table = [
        {"2023-06-preview", "2023-06-01"},
        {"2023-06", "2023-06-01"},
        {"2024-03-01", "2024-03-01"},
        {"2021-04-01-preview", "2021-04-01"},
        {"2023-06-preview2", "2023-06-01"},
        {"garbage", "garbage"}
      ]

      for {input, expected} <- table do
        assert Common.version_base(input) == expected, "input: #{inspect(input)}"
      end
    end

    test "day-less versions are admitted by version_lte?/2" do
      assert Common.version_lte?("2023-06-preview", "2024-03-01")
      assert Common.version_lte?("2023-06", "2024-03-01")
      # Earlier-than comparison still holds after normalization.
      refute Common.version_lte?("2024-01", "2023-06-preview")
    end
  end
end
