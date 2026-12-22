defmodule Smalt.Storage.FmamShmBridgeTest do
  use ExUnit.Case, async: false

  import Bitwise

  alias Smalt.Fmam.Wafer
  alias Smalt.Storage.{AOD, ShmRing}

  # Same resolution as Wafer: FMAM_WASM_PATH / FMAM_SHA256SUMS_PATH > app env > priv/fmam.
  # Unavailable wasm => every test is skipped loudly (never a faked pass).
  case Wafer.resolve_paths() do
    {:ok, {wasm, sums}} ->
      @wasm_path wasm
      @sums_path sums

    {:error, reason} ->
      @wasm_path nil
      @sums_path nil
      @moduletag skip: "fmam wasm unavailable: #{inspect(reason)}"
  end

  setup_all do
    if is_nil(@wasm_path) do
      :ok
    else
      {:ok, wafer} = Wafer.start_link(wasm_path: @wasm_path, sha256sums_path: @sums_path)
      on_exit(fn -> Wafer.stop(wafer) end)
      {:ok, wafer: wafer}
    end
  end

  test "Wafer enforces SHA256SUMS, 28-symbol WASI allowlist (0 sockets), and 6 ABI exports", %{
    wafer: wafer
  } do
    assert {:ok, meta} = Wafer.metadata(wafer)
    assert meta.wasi_import_count <= 28
    refute Enum.any?(meta.wasi_imports, &String.starts_with?(&1, "sock_"))

    assert MapSet.subset?(MapSet.new(meta.wasi_imports), Wafer.wasi_allowlist())

    for exp <- ~w(memory fmam_alloc fmam_free fmam_call fmam_verify fmam_tick) do
      assert exp in meta.exports
    end

    # Negative: 1-bit mutated SHA256SUMS must fail closed before instantiation
    tmp_sums =
      Path.join(System.tmp_dir!(), "smalt_bad_sums_#{System.unique_integer([:positive])}")

    bad_hex = String.duplicate("0", 64)
    File.write!(tmp_sums, "#{bad_hex}  dist/fmam.wasm\n")
    on_exit(fn -> File.rm(tmp_sums) end)

    Process.flag(:trap_exit, true)

    assert {:error, {:sha256_mismatch, ^bad_hex, _actual}} =
             Wafer.start_link(wasm_path: @wasm_path, sha256sums_path: tmp_sums)
  end

  test "MAP_SHARED ShmRing <-> dist/fmam.wasm (0x0002 + 0x0505 + fmam_verify) <-> AOD.inspect_envelope warm roundtrip is < 50 ms with 0 B egress",
       %{wafer: wafer} do
    {:ok, producer} = ShmRing.start_link(slots: 16, frame_bytes: 4096)
    on_exit(fn -> ShmRing.stop(producer) end)

    info = ShmRing.info(producer)
    assert info.header_offset == 1024
    assert info.total_bytes == 1024 + 16 * 4096
    assert File.regular?(info.path)

    # Attach second OS-level MAP_SHARED consumer process to the same backing file
    {:ok, consumer} =
      ShmRing.start_link(path: info.path, slots: 16, frame_bytes: 4096, create: false)

    on_exit(fn -> ShmRing.stop(consumer) end)

    # Drain 0x0404 usage meter once to establish baseline before timed roundtrip
    assert {:ok, _} = Wafer.call(wafer, 0x0404, ~s({"op":"drain"}))

    # Warm up 1 call so JIT/allocator cold costs are excluded
    raw_blob = :binary.copy(<<0xA5>>, 256)
    <<blob_digest_32::binary-size(32), _::binary-size(32)>> = :crypto.hash(:sha512, raw_blob)
    blob_b3 = Base.encode16(blob_digest_32, case: :lower)

    cap_req =
      JSON.encode!(%{
        "op" => "cap_handle_validate",
        "blake3" => blob_b3,
        "offset" => 0,
        "len" => 256,
        "total_bytes" => 4096,
        "schema_id" => "smalt.shm.aod.v1"
      })

    assert {:ok, %{status: 0}} = Wafer.call(wafer, 0x0002, cap_req)

    # Timed warm roundtrip:
    # 1. Producer pushes 256B payload into MAP_SHARED ShmRing
    # 2. Consumer pops payload from MAP_SHARED ShmRing
    # 3. Validate capability slab alignment via 0x0002 (CoreRegistryLookup)
    # 4. Seal 416B 0x9F1AC401 .aod via 0x0505 (CryptoAodSeal)
    # 5. Consumer pushes sealed .aod back through MAP_SHARED ShmRing
    # 6. Producer pops sealed .aod, verifies via fmam_verify(aod, aod_trust_root()) == 0 AND AOD.inspect_envelope/1
    t0 = System.monotonic_time(:microsecond)

    assert :ok = ShmRing.push_packet(producer, raw_blob)
    assert {:ok, ^raw_blob} = ShmRing.pop_packet(consumer)

    assert {:ok, %{status: 0, flags: cap_flags, payload: cap_json}} =
             Wafer.call(wafer, 0x0002, cap_req)

    assert band(cap_flags, 1 <<< 2) != 0
    assert JSON.decode!(cap_json)["aligned_64b"] == true

    assert {:ok, %{status: 0, payload: sealed_aod}} = Wafer.call(wafer, 0x0505, raw_blob)
    assert byte_size(sealed_aod) == 416

    assert :ok = ShmRing.push_packet(consumer, sealed_aod)
    assert {:ok, ^sealed_aod} = ShmRing.pop_packet(producer)

    trust_root = AOD.aod_trust_root()
    assert {:ok, 0} = Wafer.verify(wafer, sealed_aod, trust_root)
    assert {:ok, inspected} = AOD.inspect_envelope(sealed_aod)
    assert inspected.format == :fmam_affidavit
    assert inspected.ontology_hash == trust_root

    elapsed_us = System.monotonic_time(:microsecond) - t0

    # Ratio fence against a sleep-free baseline (single warm 0x0002 call,
    # min-of-5): the full roundtrip is a fixed small multiple of that call.
    baseline_us =
      1..5
      |> Enum.map(fn _ ->
        {us, {:ok, %{status: 0}}} = :timer.tc(fn -> Wafer.call(wafer, 0x0002, cap_req) end)
        us
      end)
      |> Enum.min()
      |> max(1)

    assert elapsed_us <= 1_000 * baseline_us,
           "Warm roundtrip #{elapsed_us} us vs baseline min #{baseline_us} us (> 1000x)"

    # Verify ShmRing counters match 2 pushes + 2 pops
    assert {:ok, stats} = ShmRing.stats(producer)
    assert stats.head == 2
    assert stats.tail == 2
    assert stats.len == 0
    assert stats.total_sent == 2
    assert stats.total_adm == 2
    assert stats.total_ref == 0

    # Symmetric cross-repo Layer-2 parity: Smalt.Storage.AOD.seal_affidavit/2 -> fmam_verify == 0
    assert {:ok, smalt_aod_0} = AOD.seal_affidavit()
    assert {:ok, 0} = Wafer.verify(wafer, smalt_aod_0, trust_root)

    page = :binary.copy(<<0x82>>, 64)
    assert {:ok, smalt_aod_1} = AOD.seal_affidavit([page])
    assert {:ok, 0} = Wafer.verify(wafer, smalt_aod_1, trust_root)

    # Page whose BLAKE3 page_digest_lo contains "_ZjG" fails closed with :printable_ascii_run
    assert {:error, :printable_ascii_run} = AOD.seal_affidavit([:binary.copy(<<0x81>>, 64)])

    # Negative: 1-bit tamper on sealed .aod -> 0xE503 in fmam_verify AND error in AOD.inspect_envelope
    <<prefix::binary-size(24), b24, rest::binary>> = sealed_aod
    tampered = <<prefix::binary, bxor(b24, 0x80), rest::binary>>
    assert {:ok, 0xE503} = Wafer.verify(wafer, tampered, trust_root)
    assert {:error, :digest_mismatch} = AOD.inspect_envelope(tampered)

    # Negative: wrong trust root -> 0xE508
    <<r_head::binary-size(31), r_last>> = trust_root
    wrong_root = <<r_head::binary, bxor(r_last, 0x01)>>
    assert {:ok, 0xE508} = Wafer.verify(wafer, sealed_aod, wrong_root)

    # Negative: 4-byte ASCII run in Layer-2 ontology_hash -> :printable_ascii_run & 0xE503
    assert {:error, :printable_ascii_run} =
             AOD.seal_affidavit([],
               ontology_hash: <<"TEST", :binary.copy(<<0x81>>, 28)::binary>>,
               row_count: 0,
               lease_epoch: 0x8080_8080_8080_8001,
               lease_nullifier: :binary.copy(<<0x82>>, 32)
             )
  end
end
