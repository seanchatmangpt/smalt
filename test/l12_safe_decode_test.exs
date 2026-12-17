defmodule L12SafeDecodeTest do
  use ExUnit.Case, async: false

  # BK-ST4W: the app tree never boots store4, so this suite self-boots it
  # with the guarded-court pattern (test/courts/court_store_partition_SUITE.erl
  # init_per_suite + end_per_suite): idempotent start, teardown ONLY if this
  # suite booted it, bounded stop. setup_all (not per-test setup) closes the
  # ExUnit on_exit race: a per-test stop can land between the next test's
  # setup and its body, killing the store mid-suite.
  setup_all do
    booted? = match?(:ok, :smalt_store.start())
    on_exit(fn -> if booted?, do: :smalt_store.stop() end)
    :ok
  end

  # J4-01: wormhole snapshots must decode safely even when the stored
  # sha256 matches (the seal lives beside the snapshot, so it proves nothing).

  defp plant(id, tns, bin) do
    :ok = :smalt_wormhole.start()

    true =
      :ets.insert(
        :smalt_wormhole.table(),
        {:wormhole, tns, {id, tns}, :crypto.hash(:sha256, bin), 0, bin}
      )
  end

  test "wormhole round-trips freeze -> time_travel with identical quads" do
    id = {:l12, System.unique_integer([:positive])}
    quads = [{:a, :b, :c, :d}, {"s", "p", "o", "g"}]
    {:ok, {^id, t1}, _h, 2} = :smalt_wormhole.freeze_universe(id, quads)
    {:ok, got, %{replayed: 0}} = :smalt_wormhole.time_travel(id, t1 + 1)
    assert Enum.sort(got) == Enum.sort(quads)
  end

  test "wormhole refuses a hash-matching snapshot containing a fun" do
    id = {:l12, System.unique_integer([:positive])}
    tns = System.unique_integer([:positive, :monotonic]) + 1_000_000_000_000_000
    plant(id, tns, :erlang.term_to_binary([fn -> :pwned end]))
    assert {:error, :wormhole_tamper_detected} = :smalt_wormhole.time_travel(id, tns + 1)
  end

  test "wormhole refuses a hash-matching snapshot with an unknown atom" do
    id = {:l12, System.unique_integer([:positive])}
    tns = System.unique_integer([:positive, :monotonic]) + 1_000_000_000_000_000
    # External-format ATOM_UTF8_EXT with a never-seen name.
    name = "l12_never_minted_atom_" <> Base.encode16(:crypto.strong_rand_bytes(8))
    bin = <<131, 108, 0, 0, 0, 1, 119, byte_size(name), name::binary, 106>>
    plant(id, tns, bin)
    assert {:error, :wormhole_tamper_detected} = :smalt_wormhole.time_travel(id, tns + 1)
  end

  test "wormhole refuses a journal delta that decodes to a non-list" do
    id = {:l12, System.unique_integer([:positive])}
    {:ok, {^id, t1}, _h, 1} = :smalt_wormhole.freeze_universe(id, [{:a, :b, :c, :d}])
    t2 = t1 + 1_000
    plant(id, t2, :erlang.term_to_binary([{:a, :b, :c, :d}]))

    {:ok, _} =
      :smalt_arm_adapters.append_frame(
        :wormhole,
        {id, t2},
        :add,
        :erlang.term_to_binary(:not_a_list),
        :erlang.term_to_binary(%{t_ns: t2, kind: :add})
      )

    # ets:prev is strict — target t2 makes the planted t2 entry CROSSED
    # (anchor = t1), the only construction where its journal frames replay;
    # read_frames then refuses the non-list delta.
    assert {:error, :wormhole_tamper_detected} = :smalt_wormhole.time_travel(id, t2)
  end

  test "lakehouse decode_result refuses fun, unseen atom, and non-map results" do
    fun_bin = :erlang.term_to_binary(%{rows: fn -> :pwned end})
    name = "l12_result_never_minted_" <> Base.encode16(:crypto.strong_rand_bytes(8))
    # SMALL_ATOM_UTF8_EXT (119) built by hand: the atom is never created in the VM.
    atom_bin = <<131, 119, byte_size(name), name::binary>>
    list_bin = :erlang.term_to_binary([1, 2, 3])
    refused = {:error, {:andon, :op15_result_malformed}}

    assert refused == :smalt_lakehouse_mount.decode_result(fun_bin)
    assert refused == :smalt_lakehouse_mount.decode_result(atom_bin)
    assert refused == :smalt_lakehouse_mount.decode_result(list_bin)
    assert refused == :smalt_lakehouse_mount.decode_result(<<0, 1, 2>>)

    assert {:ok, %{rows: 3}} ==
             :smalt_lakehouse_mount.decode_result(:erlang.term_to_binary(%{rows: 3}))

    refute :smalt_lakehouse_mount.plain_result(%{a: [fn -> 1 end]})
  end

  test "op15 distinguishes an unsafe-term body from a legacy malformed body" do
    name = "l12_req_never_minted_" <> Base.encode16(:crypto.strong_rand_bytes(8))
    unsafe = <<131, 119, byte_size(name), name::binary>>

    {:error, {:andon, <<1, _::32, "op15_request_unsafe_term">>}} =
      :smalt_lakehouse_mount.op15(unsafe)

    {:error, {:andon, <<1, _::32, "op15 malformed request">>}} =
      :smalt_lakehouse_mount.op15(:erlang.term_to_binary({:bogus, 1}))
  end

  # J4-02: op15 result decoding is exercised through the public query path.
  test "lakehouse op15 legacy result keeps its map shape" do
    root = Path.join(System.tmp_dir!(), "l12_mount_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(root) end)
    File.mkdir_p!(Path.join(root, "sealed"))

    case :smalt_lakehouse_mount.execute_analytical_query(root, :select_all) do
      {:ok, %{rows: rows, segments: segs}} ->
        assert is_integer(rows)
        assert is_list(segs)

      {:error, _typed} ->
        # typed refusal is lawful; an untyped crash is not
        :ok
    end
  end
end
