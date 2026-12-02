Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.WireCodecAuditTest do
  use ExUnit.Case, async: false

  alias Smalt.Raid.{MdsCodec, WireHttpBackend}
  alias Smalt.Raid.Test.{Fleet}

  describe "MdsCodec decode on hostile stripes" do
    setup do
      {:ok, stripe} = MdsCodec.encode(:crypto.strong_rand_bytes(300), 2)
      %{stripe: stripe}
    end

    test "huge forged original_size is refused without allocation", %{stripe: s} do
      assert {:error, :invalid_stripe} = MdsCodec.decode(%{s | original_size: 1_000_000_000_000})
      assert {:error, :invalid_stripe} = MdsCodec.decode(%{s | original_size: -1})
    end

    test "forged shard_size marks every shard corrupt", %{stripe: s} do
      assert {:error, :insufficient_shards} = MdsCodec.decode(%{s | shard_size: 1_000_000_000})
    end

    test "short or non-binary hash entries are an invalid stripe", %{stripe: s} do
      assert {:error, :invalid_stripe} = MdsCodec.decode(%{s | shard_hashes: Map.put(s.shard_hashes, 9, <<1>>)})
      assert {:error, :invalid_stripe} = MdsCodec.decode(%{s | shard_hashes: Map.put(s.shard_hashes, 9, :x)})
    end

    test "clean stripe still round-trips", %{stripe: s} do
      assert {:ok, bin} = MdsCodec.decode(s)
      assert byte_size(bin) == 300
    end
  end

  describe "WireHttpBackend remote meta bounds" do
    setup do
      root = Fleet.tmp_root("wcaudit")
      fleet = Fleet.start(root)
      {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)

      on_exit(fn ->
        Fleet.stop_all(fleet)
        File.rm_rf(root)
      end)

      %{bs: bs}
    end

    test "meta over the decode cap is not decoded", %{bs: bs} do
      big = %{version: 1, blob: :binary.copy(<<7>>, 1_100_000)}
      assert {:ok, bs} = WireHttpBackend.put_meta(bs, "big-meta", big)
      assert :error = WireHttpBackend.get_meta(bs, "big-meta")
    end

    test "normal meta round-trips", %{bs: bs} do
      meta = %{version: 2, note: "ok"}
      assert {:ok, bs} = WireHttpBackend.put_meta(bs, "small-meta", meta)
      assert {:ok, ^meta} = WireHttpBackend.get_meta(bs, "small-meta")
    end
  end
end
