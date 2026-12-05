defmodule Smalt.PubSubGrpc.PlugAuthTest do
  # Mutates process-global app env (auth_mode, pubsub_api_key): not async.
  use ExUnit.Case, async: false
  import Plug.Test

  alias Smalt.PubSubGrpc.Plug, as: GrpcPlug

  @path "/google.pubsub.v1.Publisher/GetTopic"
  # Truncated frame: passes auth, then fails parse with INTERNAL(13), which
  # proves the request was admitted without touching the engine.
  @body <<0::8, 9::32>>

  setup do
    prev_mode = Application.get_env(:smalt, :auth_mode)
    prev_key = Application.get_env(:smalt, :pubsub_api_key)

    on_exit(fn ->
      if prev_mode == nil do
        Application.delete_env(:smalt, :auth_mode)
      else
        Application.put_env(:smalt, :auth_mode, prev_mode)
      end

      if prev_key == nil do
        Application.delete_env(:smalt, :pubsub_api_key)
      else
        Application.put_env(:smalt, :pubsub_api_key, prev_key)
      end
    end)

    :ok
  end

  defp call(headers \\ []) do
    headers
    |> Enum.reduce(conn(:post, @path, @body), fn {k, v}, c ->
      Plug.Conn.put_req_header(c, k, v)
    end)
    |> GrpcPlug.call(GrpcPlug.init([]))
  end

  defp status(conn), do: Plug.Conn.get_resp_header(conn, "grpc-status")

  test "key unset + enforce -> UNAUTHENTICATED" do
    Application.put_env(:smalt, :auth_mode, :enforce)
    Application.delete_env(:smalt, :pubsub_api_key)
    assert status(call()) == ["16"]
  end

  test "key unset + auth_mode unset (default enforce) -> UNAUTHENTICATED" do
    Application.delete_env(:smalt, :auth_mode)
    Application.delete_env(:smalt, :pubsub_api_key)
    assert status(call()) == ["16"]
  end

  test "correct key -> admitted" do
    Application.put_env(:smalt, :auth_mode, :enforce)
    Application.put_env(:smalt, :pubsub_api_key, "k-123")
    assert status(call([{"x-api-key", "k-123"}])) == ["13"]
    assert status(call([{"authorization", "Bearer k-123"}])) == ["13"]
  end

  test "wrong or missing key -> UNAUTHENTICATED" do
    Application.put_env(:smalt, :auth_mode, :enforce)
    Application.put_env(:smalt, :pubsub_api_key, "k-123")
    assert status(call([{"x-api-key", "nope"}])) == ["16"]
    assert status(call()) == ["16"]
  end

  test "anonymous mode + key unset -> admitted" do
    Application.put_env(:smalt, :auth_mode, :anonymous)
    Application.delete_env(:smalt, :pubsub_api_key)
    assert status(call()) == ["13"]
  end
end
