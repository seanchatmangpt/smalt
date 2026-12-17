defmodule Smalt.Internal.BlobPutPageExtentTest do
  @moduledoc """
  V2611-3249: Put Page must refuse an attacker-controlled x-ms-range end
  before zero-padding allocates (a 512-byte body at offset ~1 TiB).
  Chicago: real BlobStorage, assert on stored blob state.
  """

  use ExUnit.Case, async: false
  @moduletag :capture_log

  alias Smalt.DataPlane.BlobStorage

  @container "ppage"

  setup do
    account = "pp#{System.unique_integer([:positive])}"
    {:ok, _} = BlobStorage.create_container(account, @container)
    {:ok, _} = BlobStorage.put_blob(account, @container, "p", :binary.copy(<<1>>, 512))
    {:ok, account: account}
  end

  test "huge range end is refused and the blob is unchanged", %{account: account} do
    {:ok, before} = BlobStorage.get_blob(account, @container, "p")

    result =
      BlobStorage.put_page(account, @container, "p", :binary.copy(<<2>>, 512), %{
        "x-ms-range" => "bytes=1099511627776-1099511628287"
      })

    assert {:error, 413, "RequestBodyTooLarge", _} = result
    assert {:ok, after_blob} = BlobStorage.get_blob(account, @container, "p")
    assert after_blob == before
    assert byte_size(after_blob["content"]) == 512
  end

  @eight_mib 8 * 1024 * 1024

  test "range ending exactly at 8 MiB is admitted", %{account: account} do
    first = @eight_mib - 512

    assert {:ok, 201, _, nil} =
             BlobStorage.put_page(account, @container, "p", :binary.copy(<<4>>, 512), %{
               "x-ms-range" => "bytes=#{first}-#{@eight_mib - 1}"
             })

    {:ok, blob} = BlobStorage.get_blob(account, @container, "p")
    assert byte_size(blob["content"]) == @eight_mib
    assert binary_part(blob["content"], first, 512) == :binary.copy(<<4>>, 512)
  end

  test "range ending 512 bytes past 8 MiB is refused and blob unchanged", %{account: account} do
    {:ok, before} = BlobStorage.get_blob(account, @container, "p")

    assert {:error, 413, "RequestBodyTooLarge", _} =
             BlobStorage.put_page(account, @container, "p", :binary.copy(<<5>>, 512), %{
               "x-ms-range" => "bytes=#{@eight_mib}-#{@eight_mib + 511}"
             })

    assert {:ok, ^before} = BlobStorage.get_blob(account, @container, "p")
  end

  test "1 MiB body is admitted, 1 MiB + 512 body is refused", %{account: account} do
    one_mib = 1024 * 1024

    assert {:error, 413, "RequestBodyTooLarge", _} =
             BlobStorage.put_page(account, @container, "p", :binary.copy(<<6>>, one_mib + 512), %{
               "x-ms-range" => "bytes=0-#{one_mib + 511}"
             })

    {:ok, unchanged} = BlobStorage.get_blob(account, @container, "p")
    assert byte_size(unchanged["content"]) == 512

    assert {:ok, 201, _, nil} =
             BlobStorage.put_page(account, @container, "p", :binary.copy(<<7>>, one_mib), %{
               "x-ms-range" => "bytes=0-#{one_mib - 1}"
             })

    {:ok, blob} = BlobStorage.get_blob(account, @container, "p")
    assert byte_size(blob["content"]) == one_mib
  end

  test "in-bounds aligned range still writes", %{account: account} do
    assert {:ok, 201, _, nil} =
             BlobStorage.put_page(account, @container, "p", :binary.copy(<<3>>, 512), %{
               "x-ms-range" => "bytes=512-1023"
             })

    {:ok, blob} = BlobStorage.get_blob(account, @container, "p")
    assert byte_size(blob["content"]) == 1024
  end
end
