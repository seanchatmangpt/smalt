# Resource-scope tags write over the ARM row cap: the PUT/PATCH on
# .../providers/Microsoft.Resources/tags must answer 429 TooManyRequests
# (never a 500) and persist nothing. Real Plug dispatch through
# Smalt.ArmGateway.Router, real Store + ProviderState.

defmodule Smalt.ArmTags429Test do
  use ExUnit.Case, async: false

  import Plug.Test

  alias Smalt.ArmGateway.ProviderState
  alias Smalt.ArmGateway.TagsLocks

  @api_version "2021-04-01"
  @sub "00000000-0000-0000-0000-000000000000"

  setup do
    case GenServer.start_link(Smalt.Store, []) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    prev = Application.fetch_env(:smalt, :arm_rows_max)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :arm_rows_max, v)
        :error -> Application.delete_env(:smalt, :arm_rows_max)
      end
    end)

    :ok
  end

  defp arm_req(method, path, body \\ nil) do
    url = "#{path}?api-version=#{@api_version}"

    conn =
      if body do
        conn(method, url, Jason.encode!(body))
        |> Plug.Conn.put_req_header("content-type", "application/json")
      else
        conn(method, url)
      end

    Smalt.ArmGateway.Router.call(Plug.Conn.fetch_query_params(conn), [])
  end

  test "resource tags PUT over the row cap: 429 TooManyRequests, nothing persisted; below cap: 200" do
    n = System.unique_integer([:positive])
    rg_path = "/subscriptions/#{@sub}/resourceGroups/rg-tags-cap-#{n}"
    res_path = "#{rg_path}/providers/Microsoft.Network/virtualNetworks/vnet-tags-cap-#{n}"
    tags_path = "#{res_path}/providers/Microsoft.Resources/tags"
    res_id = res_path

    Application.put_env(:smalt, :arm_rows_max, 100_000)
    assert arm_req(:put, rg_path, %{"location" => "eastus"}).status in 200..299

    body = %{"location" => "eastus", "properties" => %{"addressPrefixes" => ["10.42.0.0/16"]}}
    assert arm_req(:put, res_path, body).status in 200..299

    # Existing lifecycle keys stay writable at cap 0; drop the row so the tags
    # write is a NEW row and meets the cap.
    :ok = ProviderState.drop_lifecycle(res_id)
    Application.put_env(:smalt, :arm_rows_max, 0)

    conn = arm_req(:put, tags_path, %{"properties" => %{"tags" => %{"env" => "capped"}}})
    assert conn.status == 429
    assert %{"error" => %{"code" => "TooManyRequests", "message" => msg}} = Jason.decode!(conn.resp_body)
    assert msg =~ "RowCapExceeded"

    # The refused write persisted nothing.
    assert {:ok, rec} = TagsLocks.resource_record(res_id)
    assert Map.get(rec, "tags") in [nil, %{}]

    # Cap lifted: same request succeeds and the tags are stored.
    Application.put_env(:smalt, :arm_rows_max, 100_000)
    ok = arm_req(:put, tags_path, %{"properties" => %{"tags" => %{"env" => "capped"}}})
    assert ok.status == 200
    assert {:ok, rec2} = TagsLocks.resource_record(res_id)
    assert Map.get(rec2, "tags") == %{"env" => "capped"}
  end
end
