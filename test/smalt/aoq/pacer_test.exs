defmodule Smalt.Aoq.PacerTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.{DecoyScheduler, Pacer}
  alias Smalt.Cgap.Bridge

  # Hand-written real implementation of the Codec contract using the real 64 B AoQ1 header
  # from Smalt.Cgap.Bridge. LAYOUT-ONLY: sub-header `AQ13`/kind/version/len/pad follow fmam
  # bank_06_transport.rs, but the 32 B MAC slot is SHA-256 (:crypto), NOT the fmam BLAKE3
  # MAC (Bridge exposes no CONST1350 entry point). Wire-exact MAC parity is proven in
  # fmam/crates/fmam-core/tests/aoq1_constant_rate.rs against the real wafer codec.
  defmodule LayoutCodec do
    @behaviour Smalt.Aoq.DecoyScheduler.Codec

    @impl true
    def encode(kind, header, payload) do
      k = if kind == :real, do: 1, else: 2
      payload = if kind == :decoy, do: <<>>, else: payload

      with {:ok, hdr64} <- Bridge.encode_aoq1_header(header) do
        len = byte_size(payload)
        pad_len = 1350 - 104 - len
        pad = :binary.part(:crypto.hash(:sha256, <<hdr64::binary, k>>) |> expand(pad_len), 0, pad_len)
        pre = <<hdr64::binary, "AQ13", k, 1, len::unsigned-little-16>>
        mac = :crypto.hash(:sha256, <<pre::binary, payload::binary, pad::binary>>)
        {:ok, <<pre::binary, mac::binary, payload::binary, pad::binary>>}
      end
    end

    @impl true
    def decode(<<hdr64::binary-size(64), "AQ13", k, 1, len::unsigned-little-16, mac::binary-size(32),
                 rest::binary>>)
        when byte_size(rest) == 1350 - 104 and len <= 1246 do
      <<payload::binary-size(len), pad::binary>> = rest
      pre = <<hdr64::binary, "AQ13", k, 1, len::unsigned-little-16>>

      with {:ok, header} <- Bridge.decode_aoq1_header(hdr64),
           true <- mac == :crypto.hash(:sha256, <<pre::binary, payload::binary, pad::binary>>) do
        case k do
          1 -> {:ok, %{kind: :real, payload: payload, header: header}}
          2 when len == 0 -> {:ok, %{kind: :decoy, payload: <<>>, header: header}}
          _ -> {:error, :bad_kind}
        end
      else
        false -> {:error, :bad_mac}
        {:error, _} = e -> e
      end
    end

    def decode(_), do: {:error, :bad_frame}

    defp expand(seed, n) when n <= 0, do: seed
    defp expand(seed, n), do: expand_acc(seed, seed, n)
    defp expand_acc(acc, _seed, n) when byte_size(acc) >= n, do: acc
    defp expand_acc(acc, seed, n), do: expand_acc(acc <> :crypto.hash(:sha256, acc <> seed), seed, n)
  end

  defp new_pacer, do: Pacer.new(codec: LayoutCodec, epoch: 1, key_id: 0xABCD)

  defp run_ticks(pacer, payloads, n, step_ns) do
    {:ok, pacer} =
      Enum.reduce(payloads, {:ok, pacer}, fn pl, {:ok, p} -> Pacer.enqueue(p, pl) end)

    {ems, _} =
      Enum.map_reduce(0..(n - 1), pacer, fn i, p ->
        {:ok, em, p2} = Pacer.step(p, 1_000_000 + i * step_ns)
        {em, p2}
      end)

    ems
  end

  test "exactly one 1350 B frame per tick; real first then decoys fill idle ticks" do
    payloads = for s <- [0, 1, 100, 1246], do: :binary.copy(<<7>>, s)
    ems = run_ticks(new_pacer(), payloads, 10, 1_000)

    assert length(ems) == 10
    assert Enum.all?(ems, &(byte_size(&1.frame) == 1350))
    assert Enum.map(ems, & &1.kind) == [:real, :real, :real, :real] ++ List.duplicate(:decoy, 6)
    assert Enum.map(ems, & &1.ordinal) == Enum.to_list(1..10)
  end

  test "CV of inter-frame intervals from tick timestamps is exactly 0.000" do
    ems = run_ticks(new_pacer(), [<<1>>, <<2, 2>>], 120, 20_000_000)
    ts = Enum.map(ems, & &1.tick_ns)
    assert Pacer.cv(ts) == 0.0
    assert Enum.uniq(Pacer.intervals(ts)) == [20_000_000]
  end

  test "CV is non-zero for jittered timestamps (non-vacuity)" do
    assert Pacer.cv([0, 10, 25, 30, 60]) > 0.0
  end

  test "real and decoy are indistinguishable by length; decoy shunted, real delivered" do
    ems = run_ticks(new_pacer(), [<<"hello">>], 2, 1)
    [real, decoy] = ems
    assert real.kind == :real and decoy.kind == :decoy
    assert byte_size(real.frame) == byte_size(decoy.frame)
    assert byte_size(real.frame) == 1350

    assert DecoyScheduler.receive_frame(LayoutCodec, real.frame) == {:deliver, "hello"}
    assert DecoyScheduler.receive_frame(LayoutCodec, decoy.frame) == :shunted
  end

  test "tampered frame and wrong-length frame fail closed" do
    [real] = run_ticks(new_pacer(), [<<"x">>], 1, 1)
    <<a, rest::binary>> = real.frame
    tampered = <<Bitwise.bxor(a, 1), rest::binary>>
    assert {:error, _} = DecoyScheduler.receive_frame(LayoutCodec, tampered)
    assert {:error, {:bad_frame_length, 1349, 1350}} =
             DecoyScheduler.receive_frame(LayoutCodec, binary_part(real.frame, 0, 1349))
  end

  test "oversize payload refused at enqueue" do
    assert {:error, {:payload_too_large, 1247, 1246}} =
             Pacer.enqueue(new_pacer(), :binary.copy(<<0>>, 1247))
  end

  test "GenServer tick-driven mode: frames land at sink with CV 0" do
    {:ok, pid} = Pacer.start_link(codec: LayoutCodec, key_id: 5, sink: self(), mode: :tick_driven)
    :ok = Pacer.enqueue_payload(pid, "a")
    :ok = Pacer.enqueue_payload(pid, "b")

    for i <- 0..39, do: {:ok, _} = Pacer.tick(pid, i * 5_000)

    for _ <- 1..40 do
      assert_receive {:aoq_frame, %{frame: f}}, 1_000
      assert byte_size(f) == 1350
    end

    ts = Pacer.tick_timestamps(pid)
    assert length(ts) == 40
    assert Pacer.cv(ts) == 0.0
  end

  test "GenServer timer mode: send_after scheduling with injected clock gives CV 0" do
    {:ok, counter} = Agent.start_link(fn -> 0 end)
    clock = fn -> Agent.get_and_update(counter, fn n -> {n, n + 1_000} end) end

    {:ok, pid} =
      Pacer.start_link(codec: LayoutCodec, key_id: 6, sink: self(), mode: {:timer, 1}, clock: clock)

    :ok = Pacer.enqueue_payload(pid, "real-one")

    frames =
      for _ <- 1..12 do
        assert_receive {:aoq_frame, em}, 2_000
        em
      end

    assert Enum.all?(frames, &(byte_size(&1.frame) == 1350))
    assert Enum.map(frames, & &1.tick_ns) |> Pacer.cv() == 0.0
    assert hd(frames).kind in [:real, :decoy]
    assert {:error, :timer_mode_rejects_manual_tick} = Pacer.tick(pid, 1)
  end
end
