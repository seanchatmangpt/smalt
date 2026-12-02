defmodule Smalt.DecodeNonraisingTest do
  use ExUnit.Case, async: true

  alias Smalt.Gcp.PubSub

  describe "PubSub.decode_rec/1" do
    test "valid base64 JSON object decodes" do
      text = Base.encode64(Jason.encode!(%{"messageId" => "m1"}))
      assert {:ok, %{"messageId" => "m1"}} = PubSub.decode_rec(text)
    end

    test "nil text decodes to empty record" do
      assert {:ok, %{}} == PubSub.decode_rec(nil)
    end

    test "malformed base64 is a typed error" do
      assert {:error, :bad_record} = PubSub.decode_rec("!!not base64!!")
    end

    test "malformed JSON is a typed error" do
      assert {:error, :bad_record} = PubSub.decode_rec(Base.encode64("{nope"))
    end

    test "non-object JSON is a typed error" do
      assert {:error, :bad_record} = PubSub.decode_rec(Base.encode64("[1,2]"))
    end
  end

  describe "Smalt.Ocel.decode/1" do
    test "malformed JSON returns {:bad_json, _} without raising" do
      assert {:error, {:bad_json, _}} = Smalt.Ocel.decode("{not json")
    end

    test "valid envelope control decodes" do
      json =
        Jason.encode!(%{
          "ocel:events" => [],
          "ocel:objects" => [],
          "ocel:eventTypes" => [],
          "ocel:objectTypes" => []
        })

      assert {:ok, %{events: [], objects: []}} = Smalt.Ocel.decode(json)
    end

    test "valid JSON, wrong shape is an invalid envelope" do
      assert {:error, {:invalid_envelope, _}} = Smalt.Ocel.decode("{}")
    end
  end
end
