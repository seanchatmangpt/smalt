defmodule Smalt.HTTP.W142BodyCapTest do
  # async: false — mutates :smalt application env and moves multi-MiB bodies.
  use ExUnit.Case, async: false

  import Plug.Test

  alias Smalt.Mcp.Router
  alias Smalt.ServengineSim.AiElements.ProposalVertexSim

  defp with_env(:mcp_max_body, value) do
    prev = Application.fetch_env(:smalt, :mcp_max_body)
    Application.put_env(:smalt, :mcp_max_body, value)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :mcp_max_body, v)
        :error -> Application.delete_env(:smalt, :mcp_max_body)
      end
    end)
  end

  defp with_env(:body_cache_max, value) do
    prev = Application.fetch_env(:smalt, :body_cache_max)
    Application.put_env(:smalt, :body_cache_max, value)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :body_cache_max, v)
        :error -> Application.delete_env(:smalt, :body_cache_max)
      end
    end)
  end

  describe "MCP router" do
    test "body over :mcp_max_body is a typed 413" do
      with_env(:mcp_max_body, 64)
      body = ~s({"jsonrpc":"2.0","id":1,"method":"tools/list","pad":") <> String.duplicate("a", 200) <> ~s("})
      conn = Router.call(conn(:post, "/", body), [])
      assert conn.status == 413
      assert %{"error" => %{"code" => _}} = Jason.decode!(conn.resp_body)
    end

    test "body at the cap is still processed" do
      body = ~s({"jsonrpc":"2.0","id":1,"method":"tools/list"})
      with_env(:mcp_max_body, byte_size(body))
      conn = Router.call(conn(:post, "/", body), [])
      assert conn.status == 200
    end
  end

  describe "proposal vertex sim" do
    test "body over 4 MiB is 413, not invalid_json" do
      body = ~s({"draft":") <> String.duplicate("a", 4 * 1024 * 1024) <> ~s("})
      conn = ProposalVertexSim.call(conn(:post, "/api/ai/proposal-refine", body), [])
      assert conn.status == 413
      assert Jason.decode!(conn.resp_body)["code"] == "payload_too_large"
    end

    test "malformed small body stays 400 invalid_json" do
      conn = ProposalVertexSim.call(conn(:post, "/api/ai/proposal-refine", "{nope"), [])
      assert conn.status == 400
    end
  end

  describe "Auth.BodyCache" do
    defp parse(conn) do
      parsers =
        Plug.Parsers.init(
          parsers: [:urlencoded],
          pass: ["*/*"],
          body_reader: {Smalt.Auth.BodyCache, :read_body, []}
        )

      Plug.Parsers.call(conn, parsers)
    end

    defp form(body),
      do: conn(:post, "/", body) |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded")

    test "oversize raises a 413-status error before downstream runs" do
      with_env(:body_cache_max, 32)
      me = self()
      big = "a=" <> String.duplicate("x", 100)

      err =
        assert_raise Plug.Parsers.RequestTooLargeError, fn ->
          big |> form() |> parse() |> tap(fn _ -> send(me, :downstream_ran) end)
        end

      assert Plug.Exception.status(err) == 413
      refute_received :downstream_ran
    end

    test "under the cap the raw body is cached byte-identical" do
      with_env(:body_cache_max, 64)
      body = "grant_type=a&grant_type=b"
      conn = body |> form() |> parse()
      assert conn.private[:smalt_raw_body] == body
    end
  end
end
