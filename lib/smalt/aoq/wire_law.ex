defmodule Smalt.Aoq.WireLaw do
  @moduledoc """
  GAP-02 TCP-443 constant-rate wire law (pure functions, zero I/O).

  Law source: aleph-gap-26.11.30 shared contract + PRD CTQ-G02. Over TCP-443
  the wire carries exactly ONE 1,350-byte AoQ v26.12.21 frame per binary WebSocket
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
  Per-frame gate: every AoQ v26.12.21 frame on the wire is exactly `frame_mtu()`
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

defmodule Smalt.Aoq.Pacer do
  @moduledoc """
  Deterministic constant-rate AoQ v26.12.21 emitter: exactly one 1350 B frame per tick; ticks with an
  empty queue emit a DECOY frame (`Smalt.Aoq.DecoyScheduler`).

  Two layers:

    * pure core (`new/1`, `enqueue/2`, `step/2`): one `step` == one tick == one frame.
    * GenServer driver (`start_link/1`): `:tick_driven` mode steps only on `tick/2` with
      caller-supplied timestamps; `{:timer, interval_ms}` mode schedules via
      `Process.send_after/3` and reads an injected `:clock` (ns). No sleeps anywhere.

  Emitted frames are sent to the `:sink` pid as `{:aoq_frame, %{frame:, kind:, tick_ns:, ordinal:}}`.
  """

  use GenServer

  alias Smalt.Aoq.DecoyScheduler

  defstruct codec: nil, epoch: 0, key_id: 0, queue: :queue.new(), ordinal: 0

  @type t :: %__MODULE__{}
  @type emission :: %{
          frame: binary(),
          kind: :real | :decoy,
          tick_ns: integer(),
          ordinal: non_neg_integer()
        }

  # -- pure core ---------------------------------------------------------------------------

  @spec new(keyword()) :: t()
  def new(opts) do
    %__MODULE__{
      codec: Keyword.fetch!(opts, :codec),
      epoch: Keyword.get(opts, :epoch, 0),
      key_id: Keyword.fetch!(opts, :key_id)
    }
  end

  @spec enqueue(t(), binary()) :: {:ok, t()} | {:error, term()}
  def enqueue(%__MODULE__{} = p, payload) when is_binary(payload) do
    if byte_size(payload) > DecoyScheduler.max_payload() do
      {:error, {:payload_too_large, byte_size(payload), DecoyScheduler.max_payload()}}
    else
      {:ok, %{p | queue: :queue.in(payload, p.queue)}}
    end
  end

  @spec queue_len(t()) :: non_neg_integer()
  def queue_len(%__MODULE__{queue: q}), do: :queue.len(q)

  @doc "One tick: emit exactly one 1350 B frame (real if queued, else decoy)."
  @spec step(t(), integer()) :: {:ok, emission(), t()} | {:error, term()}
  def step(%__MODULE__{} = p, tick_ns) when is_integer(tick_ns) do
    ordinal = p.ordinal + 1
    header = %{epoch: p.epoch, key_id: p.key_id, frame_ordinal: ordinal, seq: ordinal}

    {kind, result, queue} =
      case :queue.out(p.queue) do
        {{:value, payload}, rest} -> {:real, DecoyScheduler.real_frame(p.codec, header, payload), rest}
        {:empty, rest} -> {:decoy, DecoyScheduler.decoy_frame(p.codec, header), rest}
      end

    case result do
      {:ok, frame} ->
        {:ok, %{frame: frame, kind: kind, tick_ns: tick_ns, ordinal: ordinal},
         %{p | queue: queue, ordinal: ordinal}}

      {:error, _} = err ->
        err
    end
  end

  @doc "Successive differences of tick timestamps."
  @spec intervals([integer()]) :: [integer()]
  def intervals(ts) when length(ts) < 2, do: []
  def intervals(ts), do: ts |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> b - a end)

  @doc "Coefficient of variation (stddev / mean) of inter-frame intervals; 0.0 for constant."
  @spec cv([integer()]) :: float()
  def cv(timestamps) do
    case intervals(timestamps) do
      [] ->
        0.0

      ivs ->
        n = length(ivs)
        mean = Enum.sum(ivs) / n
        var = Enum.reduce(ivs, 0.0, fn x, acc -> acc + (x - mean) * (x - mean) end) / n
        if mean == 0.0, do: 0.0, else: :math.sqrt(var) / mean
    end
  end

  # -- GenServer driver --------------------------------------------------------------------

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @spec enqueue_payload(GenServer.server(), binary()) :: :ok | {:error, term()}
  def enqueue_payload(pid, payload), do: GenServer.call(pid, {:enqueue, payload})

  @doc "Tick-driven mode: emit one frame stamped `tick_ns`."
  @spec tick(GenServer.server(), integer()) :: {:ok, emission()} | {:error, term()}
  def tick(pid, tick_ns), do: GenServer.call(pid, {:tick, tick_ns})

  @spec tick_timestamps(GenServer.server()) :: [integer()]
  def tick_timestamps(pid), do: GenServer.call(pid, :timestamps)

  @impl true
  def init(opts) do
    mode = Keyword.get(opts, :mode, :tick_driven)
    sink = Keyword.fetch!(opts, :sink)
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:nanosecond) end)

    state = %{pacer: new(opts), sink: sink, mode: mode, clock: clock, stamps: []}

    case mode do
      {:timer, ms} when is_integer(ms) and ms > 0 ->
        Process.send_after(self(), :timer_tick, ms)
        {:ok, state}

      :tick_driven ->
        {:ok, state}

      other ->
        {:stop, {:bad_mode, other}}
    end
  end

  @impl true
  def handle_call({:enqueue, payload}, _from, state) do
    case enqueue(state.pacer, payload) do
      {:ok, p} -> {:reply, :ok, %{state | pacer: p}}
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:tick, _ts}, _from, %{mode: {:timer, _}} = state),
    do: {:reply, {:error, :timer_mode_rejects_manual_tick}, state}

  def handle_call({:tick, ts}, _from, state) do
    case emit(state, ts) do
      {:ok, em, state} -> {:reply, {:ok, em}, state}
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call(:timestamps, _from, state), do: {:reply, Enum.reverse(state.stamps), state}

  @impl true
  def handle_info(:timer_tick, %{mode: {:timer, ms}} = state) do
    Process.send_after(self(), :timer_tick, ms)

    case emit(state, state.clock.()) do
      {:ok, _em, state} -> {:noreply, state}
      {:error, reason} -> {:stop, {:emit_failed, reason}, state}
    end
  end

  defp emit(state, ts) do
    case step(state.pacer, ts) do
      {:ok, em, p} ->
        send(state.sink, {:aoq_frame, em})
        {:ok, em, %{state | pacer: p, stamps: [ts | state.stamps]}}

      {:error, _} = err ->
        err
    end
  end
end

defmodule Smalt.Aoq.DecoyScheduler do
  @moduledoc """
  Decoy generation and silent receive-side shunting for the constant-rate AoQ v26.12.21 pacer.

  Wire format authority is fmam `bank_06_transport.rs` (`CONST1350` / `DECOY1350`, 1350 B
  frames: 64 B AoQ v26.12.21 header, 40 B `AQ13` sub-header with kind/version/payload_len/64 B SHA-512,
  payload <= 1246 B, deterministic pad). This module does NOT implement that codec or its
  64 B SHA-512: encoding and decoding are delegated to a `Smalt.Aoq.DecoyScheduler.Codec`
  implementation (production: the fmam wafer `0x0601 TransportAoqFrame`; `Smalt.Cgap.Bridge`
  currently exposes no CONST1350/DECOY1350 entry point).
  """

  @mtu 1350
  @max_payload 1246

  defmodule Codec do
    @moduledoc "Encoder/decoder contract for 1350 B constant-rate frames."
    @type kind :: :real | :decoy
    @type header :: %{
            epoch: non_neg_integer(),
            key_id: non_neg_integer(),
            frame_ordinal: non_neg_integer(),
            seq: non_neg_integer()
          }
    @callback encode(kind(), header(), binary()) :: {:ok, binary()} | {:error, term()}
    @callback decode(binary()) ::
                {:ok, %{kind: kind(), payload: binary(), header: map()}} | {:error, term()}
  end

  @spec mtu() :: 1350
  def mtu, do: @mtu

  @spec max_payload() :: 1246
  def max_payload, do: @max_payload

  @doc "Builds one decoy frame (empty payload; frame is exactly 1350 B or a typed error)."
  @spec decoy_frame(module(), Codec.header()) :: {:ok, binary()} | {:error, term()}
  def decoy_frame(codec, header) do
    with {:ok, frame} <- codec.encode(:decoy, header, <<>>) do
      check_length(frame)
    end
  end

  @doc "Builds one real frame; payloads over 1246 B are refused."
  @spec real_frame(module(), Codec.header(), binary()) :: {:ok, binary()} | {:error, term()}
  def real_frame(_codec, _header, payload) when byte_size(payload) > @max_payload do
    {:error, {:payload_too_large, byte_size(payload), @max_payload}}
  end

  def real_frame(codec, header, payload) when is_binary(payload) do
    with {:ok, frame} <- codec.encode(:real, header, payload) do
      check_length(frame)
    end
  end

  @doc """
  Receive-side filter: decoys are silently shunted (`:shunted`, nothing delivered),
  real frames yield `{:deliver, payload}`, malformed frames fail closed.
  """
  @spec receive_frame(module(), binary()) :: :shunted | {:deliver, binary()} | {:error, term()}
  def receive_frame(codec, frame) when is_binary(frame) do
    with {:ok, _} <- check_length(frame),
         {:ok, decoded} <- codec.decode(frame) do
      case decoded.kind do
        :decoy -> :shunted
        :real -> {:deliver, decoded.payload}
      end
    end
  end

  defp check_length(frame) when byte_size(frame) == @mtu, do: {:ok, frame}
  defp check_length(frame), do: {:error, {:bad_frame_length, byte_size(frame), @mtu}}
end
