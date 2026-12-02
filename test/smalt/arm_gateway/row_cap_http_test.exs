# Row-cap court: ProviderState refuses NEW rows over `:arm_rows_max`; the ARM
# routers must answer 429 (never a MatchError 500) while the happy path below
# the cap is unchanged. Real Plug dispatch through Smalt.ArmGateway.Router.

defmodule Smalt.ArmGateway.RowCapHttpTest do
  use ExUnit.Case, async: false

  import Plug.Test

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

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp assert_row_cap_429(conn) do
    assert conn.status == 429
    assert %{"error" => %{"code" => "TooManyRequests"}} = Jason.decode!(conn.resp_body)
  end

  test "resource group PUT: 429 over cap, 2xx below" do
    rg = uniq("rg-cap")
    path = "/subscriptions/#{@sub}/resourceGroups/#{rg}"

    Application.put_env(:smalt, :arm_rows_max, 0)
    assert_row_cap_429(arm_req(:put, path, %{"location" => "eastus"}))

    Application.put_env(:smalt, :arm_rows_max, 100_000)
    assert arm_req(:put, path, %{"location" => "eastus"}).status in 200..299
  end

  test "resource group PATCH: existing lifecycle row stays writable at cap 0" do
    rg = uniq("rg-cap")
    path = "/subscriptions/#{@sub}/resourceGroups/#{rg}"

    Application.put_env(:smalt, :arm_rows_max, 100_000)
    assert arm_req(:put, path, %{"location" => "eastus"}).status in 200..299

    # Existing keys stay writable even at cap 0.
    Application.put_env(:smalt, :arm_rows_max, 0)
    assert arm_req(:patch, path, %{"tags" => %{"a" => "b"}}).status in 200..299
  end

  test "generic resource PUT: 429 over cap, 2xx below" do
    rg = uniq("rg-cap")
    rg_path = "/subscriptions/#{@sub}/resourceGroups/#{rg}"

    Application.put_env(:smalt, :arm_rows_max, 100_000)
    assert arm_req(:put, rg_path, %{"location" => "eastus"}).status in 200..299

    res_path = "#{rg_path}/providers/Microsoft.Network/virtualNetworks/#{uniq("vnet")}"
    body = %{"location" => "eastus", "properties" => %{"addressPrefixes" => ["10.42.0.0/16"]}}

    Application.put_env(:smalt, :arm_rows_max, 0)
    assert_row_cap_429(arm_req(:put, res_path, body))

    Application.put_env(:smalt, :arm_rows_max, 100_000)
    assert arm_req(:put, res_path, body).status in 200..299
  end

  test "provider register: 429 over cap for a new row, 200 below" do
    sub = "11111111-1111-1111-1111-#{String.pad_leading("#{System.unique_integer([:positive])}", 12, "0")}"
    path = "/subscriptions/#{sub}/providers/Microsoft.Network/register"

    Application.put_env(:smalt, :arm_rows_max, 0)
    assert_row_cap_429(arm_req(:post, path))

    Application.put_env(:smalt, :arm_rows_max, 100_000)
    assert arm_req(:post, path).status == 200
  end
end
