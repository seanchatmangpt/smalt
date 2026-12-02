defmodule Smalt.Aoq.WireLaw do
  @moduledoc """
  GAP-02 TCP-443 constant-rate wire law (pure functions, zero I/O).

  Law source: aleph-gap-26.11.30 shared contract + PRD CTQ-G02. Over TCP-443
  the wire carries exactly ONE 1,350-byte AoQ1 v3 frame per binary WebSocket
  message (or per H2 DATA write), on a fixed tick interval, with chaff frames
  on idle ticks, and the coefficient of variation of frame lengths is exactly
  `0.0` (`wire_cv == 0.000000`).

  Size authority is unchanged fmam silicon (`bank_06_transport.rs`
  `CONST1350`/`DECOY1350`, mirrored in `Smalt.Aoq.DecoyScheduler.mtu/0`).
  This module owns no new constants: every size delegates to the existing
  AoQ plane authorities, so an upstream law change propagates here.

  Two DISTINCT, non-vacuous gates (each keeps a refusal the other cannot
  subsume):

    * `refuse_wire_cv/1` — BATCH gate over frame LENGTHS. Fires when a batch
      mixes lengths (cv > 0) even when every length is individually
      framing-legal. Runs as the egress pre-handoff gate (`admit_batch/1`)
      in front of `Smalt.Aoq.Transport.send_batch/2`.
    * `refuse_frame_length/1` — PER-FRAME gate. Fires on uniform-but-wrong
      lengths (e.g. an all-1349 batch passes the cv gate and is caught here).
      Runs at the `Smalt.Aoq.TcpListener` ingress on every extracted
      WebSocket binary message payload.

  `admit_batch/1` runs cv first, then per-frame — documented ordering, so a
  mutation of either law still produces a RED at one of the two gates
  (anti-vacuity pairing is tested in
  `test/smalt/aoq/tcp443_gap02_test.exs`).

  Transport-kind law for THIS face: the TCP-443 terminator admits only the
  two contracted TCP-443 `transport_kind` values. `:udp443_quic` belongs to
  the `Smalt.Aoq.Quic.Listener` face and is a BANNED kind here — carrying it
  would silently double-bind the UDP transport this face is the fallback FOR.
  """

  alias Smalt.Aoq.DecoyScheduler

  @tcp_ingress_kinds [:tcp443_ws_aoq1, :tcp443_h2_aoq1]

  @typedoc "The contracted TCP-443 ingress transport kinds."
  @type tcp_kind :: :tcp443_ws_aoq1 | :tcp443_h2_aoq1

  @typedoc "Typed refusals; none silent."
  @type refusal ::
          {:refused, {:bad_frame_length, non_neg_integer(), pos_integer()}}
          | {:refused, {:wire_cv_nonzero, float()}}
          | {:refused, {:banned_transport, term()}}
          | {:refused, {:frames_not_binaries, non_neg_integer()}}

  @doc """
  Constant-rate frame MTU in bytes. Delegates to `Smalt.Aoq.DecoyScheduler`
  (`CONST1350`/`DECOY1350` wire law — one authority, no restated constant).
  """
  @spec frame_mtu() :: 1350
  def frame_mtu, do: DecoyScheduler.mtu()

  @doc """
  The `transport_kind` values THIS TCP-443 ingress face is lawful for
  (contract: `tcp443_ws_aoq1`, `tcp443_h2_aoq1`).
  """
  @spec tcp_ingress_kinds() :: [tcp_kind(), ...]
  def tcp_ingress_kinds, do: @tcp_ingress_kinds

  @doc """
  Per-frame gate: every AoQ1 frame on the wire is exactly `frame_mtu()`
  bytes. Any other length refuses with the observed size and the law size.
  """
  @spec refuse_frame_length(term()) :: :ok | refusal()
  def refuse_frame_length(frame) when is_binary(frame) do
    size = byte_size(frame)
    mtu = frame_mtu()

    if size == mtu do
      :ok
    else
      {:refused, {:bad_frame_length, size, mtu}}
    end
  end

  def refuse_frame_length(other), do: {:refused, {:frames_not_binaries, class(other)}}

  @doc """
  Batch gate: `wire_cv` is the coefficient of variation of FRAME LENGTHS
  over one batch (PRD CTQ-G02 mechanical falsifier: "TCP-443 frame lengths
  vary (wire_cv > 0)"). Computed over the lengths themselves. NOT
  `Smalt.Aoq.Pacer.cv/1`: that function varies the intervals between
  consecutive values (inter-frame timing), which for a length list is a
  second difference — it reads 0.0 for evenly stepped lengths and for any
  two-length batch (witnessed in-repo 2026-11-29: a [1350, 1349] batch was
  admitted). An empty or single-frame batch is trivially constant
  (`cv == 0.0`).
  """
  @spec refuse_wire_cv([term()]) :: :ok | refusal()
  def refuse_wire_cv(frames) when is_list(frames) do
    lengths = Enum.map(frames, &length_of/1)

    if Enum.any?(lengths, &is_nil/1) do
      {:refused, {:frames_not_binaries, count_non_binaries(frames)}}
    else
      cv = length_cv(lengths)

      if cv == 0.0 do
        :ok
      else
        {:refused, {:wire_cv_nonzero, cv}}
      end
    end
  end

  def refuse_wire_cv(other), do: {:refused, {:frames_not_binaries, class(other)}}

  # Population coefficient of variation (stddev / mean) over the frame lengths.
  defp length_cv([]), do: 0.0

  defp length_cv(lengths) do
    n = length(lengths)
    mean = Enum.sum(lengths) / n
    var = Enum.reduce(lengths, 0.0, fn x, acc -> acc + (x - mean) * (x - mean) end) / n
    if mean == 0.0, do: 0.0, else: :math.sqrt(var) / mean
  end

  @doc """
  Batch admission, in law order: wire_cv gate FIRST, then the per-frame
  length gate. `:ok` means the batch may hand off to
  `Smalt.Aoq.Transport.send_batch/2` unchanged.
  """
  @spec admit_batch([term()]) :: :ok | refusal()
  def admit_batch(frames) when is_list(frames) do
    with :ok <- refuse_wire_cv(frames),
         :ok <- refuse_frame_lengths(frames) do
      :ok
    end
  end

  def admit_batch(other), do: {:refused, {:frames_not_binaries, class(other)}}

  @doc """
  Transport-kind gate for this face. Anything outside
  `tcp_ingress_kinds/0` — including the primary `:udp443_quic` kind — is a
  banned transport HERE and refuses typed.
  """
  @spec refuse_transport(term()) :: :ok | refusal()
  def refuse_transport(kind) when kind in @tcp_ingress_kinds, do: :ok
  def refuse_transport(kind), do: {:refused, {:banned_transport, kind}}

  # ── internals ───────────────────────────────────────────────────────────

  defp refuse_frame_lengths(frames) do
    frames
    |> Enum.find_value(fn frame ->
      case refuse_frame_length(frame) do
        :ok -> nil
        refusal -> refusal
      end
    end)
    |> case do
      nil -> :ok
      refusal -> refusal
    end
  end

  defp length_of(frame) when is_binary(frame), do: byte_size(frame)
  defp length_of(_), do: nil

  defp count_non_binaries(frames) do
    Enum.count(frames, &(not is_binary(&1)))
  end

  defp class(list) when is_list(list), do: length(list)
  defp class(nil), do: 0
  defp class(_), do: -1
end
