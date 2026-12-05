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

end

defmodule Smalt.DataPlane.BodyLimitPubsubTest do
  # async: false — mutates global :smalt app env (auth_mode, pubsub_api_key).
  use ExUnit.Case, async: false

  import Plug.Test

  setup do
    prev_auth = Application.fetch_env(:smalt, :auth_mode)
    prev_key = Application.fetch_env(:smalt, :pubsub_api_key)

    on_exit(fn ->
      case prev_auth do
        {:ok, old} -> Application.put_env(:smalt, :auth_mode, old)
        :error -> Application.delete_env(:smalt, :auth_mode)
      end

      case prev_key do
        {:ok, old} -> Application.put_env(:smalt, :pubsub_api_key, old)
        :error -> Application.delete_env(:smalt, :pubsub_api_key)
      end
    end)

    :ok
  end

  defp oversize_body, do: <<0::8, 0::32>> <> String.duplicate("a", 4 * 1024 * 1024 + 10)

  test "pubsub grpc oversize body answers RESOURCE_EXHAUSTED trailers-only (explicit anonymous)" do
    Application.put_env(:smalt, :auth_mode, :anonymous)
    Application.put_env(:smalt, :pubsub_api_key, nil)

    conn =
      conn(:post, "/google.pubsub.v1.Publisher/Publish", oversize_body())
      |> Smalt.PubSubGrpc.Plug.call(Smalt.PubSubGrpc.Plug.init([]))

    assert conn.status == 200
    assert Plug.Conn.get_resp_header(conn, "grpc-status") == ["8"]
  end

  test "pubsub grpc oversize body with valid bearer answers RESOURCE_EXHAUSTED" do
    Application.put_env(:smalt, :auth_mode, :enforce)
    Application.put_env(:smalt, :pubsub_api_key, "body-limit-key")

    conn =
      conn(:post, "/google.pubsub.v1.Publisher/Publish", oversize_body())
      |> Plug.Conn.put_req_header("x-api-key", "body-limit-key")
      |> Smalt.PubSubGrpc.Plug.call(Smalt.PubSubGrpc.Plug.init([]))

    assert conn.status == 200
    assert Plug.Conn.get_resp_header(conn, "grpc-status") == ["8"]
  end

  test "pubsub grpc with enforce and no key configured fails closed UNAUTHENTICATED" do
    Application.put_env(:smalt, :auth_mode, :enforce)
    Application.put_env(:smalt, :pubsub_api_key, nil)

    conn =
      conn(:post, "/google.pubsub.v1.Publisher/Publish", oversize_body())
      |> Smalt.PubSubGrpc.Plug.call(Smalt.PubSubGrpc.Plug.init([]))

    assert Plug.Conn.get_resp_header(conn, "grpc-status") == ["16"]
  end
end
