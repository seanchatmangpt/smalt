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

  import SmaltTest.AssertEventually, only: [assert_eventually: 2]

  @home "00000000-0000-0000-0000-000000000000"
  @mint_tenant "tenant-a"

  setup_all do
    {:ok, _} = Application.ensure_all_started(:smalt)
    # Ephemeral port chosen by config/test.exs (SMALT_TEST_ARM_PORT overrides).
    arm_port = Smalt.Config.arm_port()

    up? =
      try do
        assert_eventually(
          fn ->
            case :gen_tcp.connect(~c"127.0.0.1", arm_port, [:binary, active: false], 500) do
              {:ok, s} ->
                :gen_tcp.close(s)
                true

              _ ->
                false
            end
          end,
          timeout: 10_000
        )

        true
      rescue
        _ -> false
      end

    {:ok, arm_up: up?, arm_port: arm_port}
  end

  setup %{arm_up: up?, arm_port: port} do
    # Loud, typed refusal instead of a setup_all timeout; never a fake pass.
    unless up? do
      flunk(
        "ARM listener on 127.0.0.1:#{port} never accepted within 10s " <>
          "(self-booted ephemeral port); tenant registry court cannot witness /tenants"
      )
    end

    :ok
  end

  defp arm_base do
    "http://127.0.0.1:" <> Integer.to_string(Application.fetch_env!(:smalt, :arm_port))
  end

  defp mint(tenant) do
    {:ok, {{_, 200, _}, _, body}} =
      :httpc.request(:post,
        {String.to_charlist("#{arm_base()}/#{tenant}/oauth2/v2.0/token"), [],
         ~c"application/x-www-form-urlencoded",
         "grant_type=client_credentials&client_id=tenant-registry-court&client_secret=x&scope=s"},
        [],
        []
      )

    %{"access_token" => token} = Jason.decode!(body)
    token
  end

  defp fetch_tenants(token) do
    {:ok, {{_, status, _}, _, body}} =
      :httpc.request(:get,
        {String.to_charlist("#{arm_base()}/tenants"),
         [{~c"authorization", ~c"Bearer " ++ String.to_charlist(token)}]},
        [],
        []
      )

    {status, body}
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
