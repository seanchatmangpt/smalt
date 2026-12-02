defmodule Smalt.HTTP.CappedBodyTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Smalt.HTTP.CappedBody

  doctest Smalt.HTTP.CappedBody

  defp post(body), do: conn(:post, "/", body)

  describe "read/3" do
    test "small body" do
      assert {:ok, "hello", %Plug.Conn{}} = CappedBody.read(post("hello"), 100)
    end

    test "empty body" do
      assert {:ok, "", _} = CappedBody.read(post(""), 10)
    end

    test "exact limit is accepted, limit+1 is too_large" do
      body = String.duplicate("a", 64)
      assert {:ok, ^body, _} = CappedBody.read(post(body), 64)
      assert {:too_large, %Plug.Conn{}} = CappedBody.read(post(body <> "a"), 64)
    end

    test "multi-chunk body (small :chunk forces {:more, ...} from the Plug test adapter)" do
      body = String.duplicate("xyz", 100)
      assert {:ok, ^body, _} = CappedBody.read(post(body), 300, chunk: 7)
      assert {:too_large, _} = CappedBody.read(post(body), 299, chunk: 7)
    end

    test "limit zero admits only the empty body" do
      assert {:ok, "", _} = CappedBody.read(post(""), 0)
      assert {:too_large, _} = CappedBody.read(post("a"), 0)
    end
  end

  describe "read_json/3" do
    test "valid json" do
      assert {:ok, %{"a" => [1, 2]}, _} = CappedBody.read_json(post(~s({"a":[1,2]})), 100)
    end

    test "empty body decodes to empty map" do
      assert {:ok, %{}, _} = CappedBody.read_json(post(""), 100)
    end

    test "bad json" do
      assert {:bad_json, %Plug.Conn{}} = CappedBody.read_json(post("{nope"), 100)
    end

    test "too large wins over decoding" do
      assert {:too_large, _} = CappedBody.read_json(post(~s({"a":"#{String.duplicate("b", 50)}"})), 10)
    end

    test "chunked json" do
      assert {:ok, %{"k" => "vvvvvvvvvv"}, _} =
               CappedBody.read_json(post(~s({"k":"vvvvvvvvvv"})), 100, chunk: 4)
    end
  end

  describe "router-level 413" do
    @too_big 10 * 1024 * 1024 + 1

    test "firestore commit with oversized body answers 413 JSON" do
      c =
        conn(:post, "/projects/p/databases/(default)/documents:commit", String.duplicate("a", @too_big))
        |> Smalt.GCP.Firestore.Router.call(Smalt.GCP.Firestore.Router.init([]))

      assert c.status == 413
      assert %{"error" => %{"code" => 413}} = Jason.decode!(c.resp_body)
    end

    test "firestore commit with bad json answers 400" do
      c =
        conn(:post, "/projects/p/databases/(default)/documents:commit", "{nope")
        |> Smalt.GCP.Firestore.Router.call(Smalt.GCP.Firestore.Router.init([]))

      assert c.status == 400
    end

    test "pubsub publish with oversized body answers 413 JSON" do
      c =
        conn(:post, "/v1/projects/p/topics/t:publish", String.duplicate("a", @too_big))
        |> Smalt.Gcp.PubSubRouter.route()

      assert c.status == 413
      assert %{"error" => %{"code" => 413}} = Jason.decode!(c.resp_body)
    end
  end
end
