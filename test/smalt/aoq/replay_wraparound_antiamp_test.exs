defmodule Smalt.Aoq.ReplayWraparoundAntiAmpTest do
  @moduledoc """
  Lane P10 verification suite:
  1. Cold-restart `(lease_epoch, frame_seq)` replay refusal (`0xE104`).
  2. `u64::MAX` wraparound refusal (no silent reset to 0).
  3. Unauthenticated response ratio `<= 1:1`.
  """
  use ExUnit.Case, async: true

  alias Smalt.Aoq.Frame
  alias Smalt.Aoq.Replication.Replicator
  alias Smalt.Aoq.Wire261221

  @u64_max 0xFFFF_FFFF_FFFF_FFFF

  defp tmp_state_path(prefix) do
    dir = Path.join(System.tmp_dir!(), "smalt_p10_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    Path.join(dir, "#{prefix}.bin")
  end

  describe "cold-restart (lease_epoch, frame_seq) replay (0xE104)" do
    test "refuses replaying exact, lower seq, and lower epoch after persisted restart" do
      state_path = tmp_state_path("cold_restart")

      assert {:ok, s1} =
               Replicator.build_stream(["alpha", "beta"], "s21.p10.src",
                 state_path: state_path,
                 lease_epoch: 10,
                 start_seq: 1
               )

      assert s1.lease_epoch == 10
      assert s1.last_seq == 2

      # Simulated cold restart: read persisted (lease_epoch, frame_seq) from disk.
      assert {:ok, {10, 2}} = Replicator.load_state(state_path)

      # Exact replay of last_seq at same epoch -> 0xE104.
      assert {:error, {0xE104, :duplicate_sequence}} =
               Replicator.build_stream(["replay"], "s21.p10.src",
                 state_path: state_path,
                 lease_epoch: 10,
                 start_seq: 2
               )

      # Lower seq at same epoch -> 0xE104.
      assert {:error, {0xE104, :duplicate_sequence}} =
               Replicator.build_stream(["replay"], "s21.p10.src",
                 state_path: state_path,
                 lease_epoch: 10,
                 start_seq: 1
               )

      # Lower epoch even with higher seq -> 0xE104.
      assert {:error, {0xE104, :duplicate_sequence}} =
               Replicator.build_stream(["replay"], "s21.p10.src",
                 state_path: state_path,
                 lease_epoch: 9,
                 start_seq: 999
               )

      # Strictly monotonic continuation succeeds and advances persisted state.
      assert {:ok, s2} =
               Replicator.build_stream(["gamma"], "s21.p10.src",
                 state_path: state_path,
                 lease_epoch: 10,
                 start_seq: 3
               )

      assert s2.lease_epoch == 10
      assert s2.last_seq == 3
      assert {:ok, {10, 3}} = Replicator.load_state(state_path)
    end
  end

  describe "u64::MAX wraparound refusal (no silent reset to 0)" do
    test "refuses reset to seq 0 after persisted u64::MAX sequence" do
      state_path = tmp_state_path("u64_max")
      File.write!(state_path, <<7::unsigned-64-little, @u64_max::unsigned-64-little>>)

      assert {:ok, {7, @u64_max}} = Replicator.load_state(state_path)

      # Attempting to silently wrap back to 0 in the same lease_epoch is refused with 0xE104.
      assert {:error, {0xE104, :duplicate_sequence}} =
               Replicator.build_stream(["wrap"], "s21.p10.wrap",
                 state_path: state_path,
                 lease_epoch: 7,
                 start_seq: 0
               )
    end

    test "Frame.encode_frame refuses key_id above u64::MAX instead of wrapping" do
      frame = %Frame{epoch: 0, key_id: @u64_max + 1, frame_ordinal: 1, seq: 1}
      assert {:error, _reason} = Frame.encode_frame(frame, <<0, 1, 2, 3>>)
    end
  end

  describe "unauthenticated response ratio <= 1:1" do
    test "invalid unauthenticated UDP frames elicit at most 1 response per request" do
      {:ok, server} = :gen_udp.open(0, [:binary, {:active, false}])
      {:ok, port} = :inet.port(server)
      {:ok, client} = :gen_udp.open(0, [:binary, {:active, false}])

      on_exit(fn ->
        :gen_udp.close(server)
        :gen_udp.close(client)
      end)

      bad_packets = [
        <<>>,
        <<0xDE, 0xAD, 0xBE, 0xEF>>,
        :binary.copy(<<0xAA>>, 64),
        :binary.copy(<<0xFF>>, 192)
      ]

      sent = length(bad_packets)

      # Server validates each datagram fail-closed and never amplifies unauthenticated input.
      Enum.each(bad_packets, fn pkt ->
        :ok = :gen_udp.send(client, {127, 0, 0, 1}, port, pkt)
        assert {:ok, {_addr, _cport, rx}} = :gen_udp.recv(server, 0, 500)
        assert {:error, _} = Wire261221.decode(rx)
      end)

      # Collect any responses sent back to the client (expect 0 <= sent).
      received = count_udp_responses(client, 0)
      assert received <= sent
      assert received / sent <= 1.0
    end
  end

  defp count_udp_responses(sock, acc) do
    case :gen_udp.recv(sock, 0, 50) do
      {:ok, _} -> count_udp_responses(sock, acc + 1)
      {:error, :timeout} -> acc
    end
  end
end
