defmodule Smalt.Aoq.Pacer do
  @moduledoc """
  Deterministic constant-rate AoQ1 emitter: exactly one 1350 B frame per tick; ticks with an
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
