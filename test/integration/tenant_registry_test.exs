defmodule Smalt.Test.Integration.TenantRegistryTest do
  @moduledoc """
  C1-TENANT closure court (divergence lane D2) — GET /tenants over the real
  wire after a real STS mint under a foreign tenant.

  Law: the persisted mint registry (the sign-ins ring,
  `Smalt.Egress.SignIns`, which every successful token-endpoint mint already
  feeds) is the source for the tenant list: home tenant always present
  (tenantCategory "Home"), every minted foreign tenant listed with a distinct
  `id` = "/tenants/{tenantId}", documented ARM TenantListResult envelope.
  Chicago discipline: real HTTP mint + real HTTP list, assertions on final
  wire state, no mocks.
  """

  use ExUnit.Case, async: false

  import Plug.Test
  import Plug.Conn

  @home "00000000-0000-0000-0000-000000000000"
  @mint_tenant "tenant-a"

  # v26.10.31 WO-32 cordon: the BEAM no longer binds the ARM wire (posh owns
  # 9443; Smalt.Plane.ControlSupervisor starts no listener). The court
  # therefore drives the REAL Smalt.ArmGateway.Router in-process through
  # Plug.Conn (real STS mint feeding the real SignIns ring, real /tenants
  # handler) instead of waiting on a listener that can never accept.
  setup_all do
    {:ok, _} = Application.ensure_all_started(:smalt)
    :ok
  end

  defp call(conn) do
    Smalt.ArmGateway.Router.call(
      Plug.Conn.fetch_query_params(conn),
      Smalt.ArmGateway.Router.init([])
    )
  end

  defp mint(tenant) do
    conn =
      conn(
        :post,
        "/#{tenant}/oauth2/v2.0/token",
        "grant_type=client_credentials&client_id=tenant-registry-court&client_secret=x&scope=s"
      )
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> call()

    assert conn.status == 200
    %{"access_token" => token} = Jason.decode!(conn.resp_body)
    token
  end

  defp fetch_tenants(token) do
    conn =
      conn(:get, "/tenants")
      |> put_req_header("authorization", "Bearer " <> token)
      |> call()

    {conn.status, conn.resp_body}
  end

  test "mint under a second tenant -> /tenants lists it with a distinct id; home always present" do
    Smalt.Egress.SignIns.clear()
    token = mint(@mint_tenant)

    {200, body} = fetch_tenants(token)
    assert %{"value" => rows} = Jason.decode!(body)

    home = Enum.find(rows, &(&1["tenantId"] == @home))
    assert %{"tenantCategory" => "Home", "displayName" => "Sovereign"} = home
    assert home["id"] == "/tenants/#{@home}"

    minted = Enum.find(rows, &(&1["tenantId"] == @mint_tenant))
    assert %{"id" => id, "displayName" => @mint_tenant} = minted
    assert id == "/tenants/#{@mint_tenant}"
    assert id != home["id"]

    # Documented envelope: every row carries the required members; no
    # duplicate tenantIds; minted rows carry no tenantCategory (only the home
    # tenant is "Home" in real ARM).
    assert length(rows) >= 2
    assert rows == Enum.uniq_by(rows, & &1["tenantId"])

    for row <- rows do
      assert is_binary(row["id"]) and is_binary(row["tenantId"])
    end

    assert Enum.all?(rows, &(&1["tenantCategory"] in [nil, "Home"]))
  end
end
