# V2611-2276 — header_map/1 strips client-sent x-smalt-tenant and stamps the
# tenant resolved from the bearer. Real Plug.Test conns, no mocks.
defmodule SmaltTest.HeaderMapTenantStripTest do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn

  alias Smalt.Auth.TenantLaw
  alias Smalt.EgressRouter

  test "client-sent x-smalt-tenant is dropped; no bearer resolves to home tenant" do
    conn = conn(:get, "/") |> put_req_header("x-smalt-tenant", "victim-tenant")
    headers = EgressRouter.header_map(conn)

    assert headers["x-smalt-tenant"] == TenantLaw.home_tenant()
    assert TenantLaw.tenant_from_headers(headers) == TenantLaw.home_tenant()
  end

  test "stamp is exactly one value, equal to resolve_tenant/1" do
    conn = conn(:get, "/") |> put_req_header("x-smalt-tenant", "victim-tenant")
    headers = EgressRouter.header_map(conn)

    assert headers["x-smalt-tenant"] == TenantLaw.resolve_tenant(conn)
    refute Enum.any?(Map.values(headers), &(&1 == "victim-tenant"))
  end
end
