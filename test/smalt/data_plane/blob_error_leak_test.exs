defmodule Smalt.DataPlane.BlobErrorLeakTest do
  use ExUnit.Case, async: true

  alias Smalt.DataPlane.Blob.Core

  test "blob_metadata/1 never projects credential headers or raw content" do
    blob = %{
      "name" => "b",
      "etag" => "\"0x1\"",
      "content_length" => 3,
      "last_modified" => "now",
      "content" => <<255, 0, 1>>,
      "headers" => %{
        "authorization" => "Bearer secret.jwt.value",
        "x-ms-meta-k" => "v",
        "cookie" => "s=1",
        "x-ms-blob-type" => "BlockBlob"
      }
    }

    projected = Core.blob_metadata(blob)

    refute Map.has_key?(projected, "content")
    assert projected["headers"] == %{"x-ms-meta-k" => "v", "x-ms-blob-type" => "BlockBlob"}
    refute inspect(projected) =~ "secret.jwt.value"
  end

  test "blob_metadata/1 tolerates a non-map headers value" do
    assert %{"headers" => %{}} = Core.blob_metadata(%{"name" => "b", "headers" => nil})
  end
end
