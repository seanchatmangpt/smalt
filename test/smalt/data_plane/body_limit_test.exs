defmodule Smalt.DataPlane.BodyLimitTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias Smalt.DataPlane.TableStorageRouter

  @oversize 8_000_001

  test "table storage POST /tables with oversize body answers 413 (no MatchError)" do
    body = String.duplicate("a", @oversize)

    conn =
      conn(:post, "/tables", body)
      |> Map.put(:path_info, ["tables"])
      |> TableStorageRouter.route()

    assert conn.status == 413
    assert %{"error" => %{"code" => "RequestBodyTooLarge"}} = Jason.decode!(conn.resp_body)
  end

  test "pubsub grpc oversize body answers RESOURCE_EXHAUSTED trailers-only" do
    body = <<0::8, 0::32>> <> String.duplicate("a", 4 * 1024 * 1024 + 10)

    conn =
      conn(:post, "/google.pubsub.v1.Publisher/Publish", body)
      |> Smalt.PubSubGrpc.Plug.call(Smalt.PubSubGrpc.Plug.init([]))

    assert conn.status == 200
    assert Plug.Conn.get_resp_header(conn, "grpc-status") == ["8"]
  end
end
