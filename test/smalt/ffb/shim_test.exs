defmodule Smalt.FFB.ShimTest do
  use ExUnit.Case, async: true

  alias Smalt.FFB.Shim
  alias Smalt.Raid.SovereignRaid

  setup do
    {:ok, store} = SovereignRaid.start_link()
    {:ok, store: store}
  end

  test "POST, GET, PATCH, list, and DELETE Dataverse/Dynamics accounts over SovereignRaid", %{
    store: store
  } do
    # Create account
    {:ok, create_resp} =
      Shim.handle_request(store, %{
        method: "POST",
        path: "/api/data/v9.2/accounts",
        body: %{"name" => "Contoso Ltd", "revenue" => 1_500_000}
      })

    assert create_resp.status == 201
    id = create_resp.body["accountid"]
    assert is_binary(id)
    assert create_resp.headers["odata-entityid"] == "/api/data/v9.2/accounts(#{id})"

    # Read account
    {:ok, get_resp} =
      Shim.handle_request(store, %{
        method: :get,
        path: "/api/data/v9.2/accounts(#{id})"
      })

    assert get_resp.status == 200
    assert get_resp.body["name"] == "Contoso Ltd"
    assert get_resp.body["revenue"] == 1_500_000

    # Patch account
    {:ok, patch_resp} =
      Shim.handle_request(store, %{
        method: "PATCH",
        path: "/api/data/v9.2/accounts(#{id})",
        body: %{"revenue" => 2_000_000}
      })

    assert patch_resp.status == 204

    # List accounts
    {:ok, list_resp} =
      Shim.handle_request(store, %{
        method: :get,
        path: "/api/data/v9.2/accounts"
      })

    assert list_resp.status == 200
    assert list_resp.body["@odata.context"] == "/api/data/v9.2/$metadata#accounts"
    assert [%{"accountid" => ^id, "revenue" => 2_000_000}] = list_resp.body["value"]

    # Delete account
    {:ok, del_resp} =
      Shim.handle_request(store, %{
        method: :delete,
        path: "/api/data/v9.2/accounts(#{id})"
      })

    assert del_resp.status == 204

    # Subsequent read returns Dataverse 404
    {:ok, missing_resp} =
      Shim.handle_request(store, %{
        method: :get,
        path: "/api/data/v9.2/accounts(#{id})"
      })

    assert missing_resp.status == 404
    assert missing_resp.body["error"]["code"] == "0x80040217"
  end

  test "Dataverse reads survive single-cloud outage via SovereignRaid parity", %{store: store} do
    {:ok, create_resp} =
      Shim.handle_request(store, %{
        method: :post,
        path: "/api/data/v9.2/contacts",
        body: %{"contactid" => "c-100", "fullname" => "Ada Lovelace"}
      })

    assert create_resp.status == 201

    for offline <- SovereignRaid.clouds() do
      assert :ok = SovereignRaid.set_offline_clouds(store, [offline])

      {:ok, resp} =
        Shim.handle_request(store, %{
          method: :get,
          path: "/api/data/v9.2/contacts(c-100)"
        })

      assert resp.status == 200
      assert resp.body["fullname"] == "Ada Lovelace"
    end
  end

  test "returns 400 for invalid Dataverse path", %{store: store} do
    {:ok, resp} =
      Shim.handle_request(store, %{
        method: :get,
        path: "/not/dataverse"
      })

    assert resp.status == 400
  end
end
