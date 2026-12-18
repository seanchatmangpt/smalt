defmodule Smalt.HTTP.W141BodyCapTest do
  # W141: bare Plug.Conn.read_body sites converted to Smalt.HTTP.CappedBody.
  # Oversize bodies answer 413 in each router's own error shape; a valid
  # non-map JSON body answers the push router's existing 400 (was a
  # CaseClauseError). async: false: 8 MB+ bodies.
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Smalt.ArmGateway.Providers.{
    ContainerAppsRouter,
    ContainerGroupsRouter,
    ContainerApps,
    FunctionsRouter
  }

  alias Smalt.ConfidentialLedger.Router, as: LedgerRouter
  alias Smalt.EventGrid.PushRouterPlug

  @cap 8_000_000

  defp oversize_json, do: ~s({"pad":") <> String.duplicate("a", @cap) <> ~s("})

  defp put_json(path, body) do
    conn(:put, path, body) |> put_req_header("content-type", "text/plain")
  end

  describe "ARM providers" do
    test "ContainerGroupsRouter oversize PUT body -> 413 RequestEntityTooLarge" do
      # The api_versions/0 surface is the data-plane engine
      # (lib/smalt/data_plane/container_groups.ex:86); the ARM router reaches
      # it via alias (lib/smalt/arm_gateway/providers/container_groups_router.ex:46)
      # — no Smalt.ArmGateway.Providers.ContainerGroups module exists.
      [version | _] = Smalt.DataPlane.ContainerGroups.api_versions()

      path =
        "/subscriptions/s141/resourceGroups/rg141/providers/Microsoft.ContainerInstance/containerGroups/g141?api-version=#{version}"

      conn = ContainerGroupsRouter.call(put_json(path, oversize_json()), [])
      assert conn.status == 413
      assert conn.halted
      assert %{"error" => %{"code" => "RequestEntityTooLarge"}} = Jason.decode!(conn.resp_body)
    end

    test "ContainerAppsRouter oversize PUT body -> 413 RequestEntityTooLarge" do
      version = ContainerApps.latest_api_version()

      path =
        "/subscriptions/s141/resourceGroups/rg141/providers/Microsoft.App/containerApps/a141?api-version=#{version}"

      conn = ContainerAppsRouter.call(put_json(path, oversize_json()), [])
      assert conn.status == 413
      assert %{"error" => %{"code" => "RequestEntityTooLarge"}} = Jason.decode!(conn.resp_body)
    end

    test "ContainerAppsRouter malformed small body keeps the 400 shape (control)" do
      version = ContainerApps.latest_api_version()

      path =
        "/subscriptions/s141/resourceGroups/rg141/providers/Microsoft.App/containerApps/a141?api-version=#{version}"

      conn = ContainerAppsRouter.call(put_json(path, "{not json"), [])
      assert conn.status == 400
      assert conn.resp_body =~ "InvalidRequestContent"
    end

    test "FunctionsRouter oversize PUT body -> 413 (was swallowed to %{})" do
      path =
        "/subscriptions/s141/resourceGroups/rg141/providers/Microsoft.Web/sites/f141?api-version=2022-03-01"

      conn = FunctionsRouter.call(put_json(path, oversize_json()), [])
      assert conn.status == 413
      assert conn.halted
      assert %{"error" => %{"code" => "RequestEntityTooLarge"}} = Jason.decode!(conn.resp_body)
    end
  end

  describe "ConfidentialLedger.Router" do
    test "oversize POST body -> 413 BodyTooLarge, nothing appended" do
      conn =
        conn(:post, "/app/transactions", oversize_json())
        |> LedgerRouter.call(LedgerRouter.init([]))

      assert conn.status == 413
      assert %{"error" => %{"code" => "BodyTooLarge"}} = Jason.decode!(conn.resp_body)
    end

    test "malformed small body keeps 400 InvalidBody (control)" do
      conn =
        conn(:post, "/app/transactions", "{nope")
        |> LedgerRouter.call(LedgerRouter.init([]))

      assert conn.status == 400
      assert conn.resp_body =~ "InvalidBody"
    end
  end

  describe "EventGrid PushRouterPlug" do
    test "valid non-map JSON ([1]) -> 400 InvalidJsonBody, no CaseClauseError" do
      conn = conn(:post, "/eventgrid/subscriptions", "[1]") |> PushRouterPlug.call([])
      assert conn.status == 400
      assert %{"error" => %{"code" => "InvalidJsonBody"}} = Jason.decode!(conn.resp_body)
    end

    test "scalar JSON -> 400 InvalidJsonBody" do
      conn = conn(:post, "/eventgrid/subscriptions", "42") |> PushRouterPlug.call([])
      assert conn.status == 400
    end

    test "oversize body -> 413 BodyTooLarge" do
      conn =
        conn(:post, "/eventgrid/subscriptions", String.duplicate("a", 4 * 1024 * 1024 + 1))
        |> PushRouterPlug.call([])

      assert conn.status == 413
      assert conn.resp_body =~ "BodyTooLarge"
    end
  end
end
