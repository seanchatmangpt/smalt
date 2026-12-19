defmodule Smalt.Messaging.Kafka.Supervisor do
  @moduledoc """
  AZ-1 — supervision subtree for the Kafka wire face:

  - `Smalt.Messaging.Kafka.ConnSup` — DynamicSupervisor for wire conns
  - `Smalt.Messaging.Kafka.Sink` — the segmented journal (`.wal` face +
    `.seal` gates) under the configured `:kafka_log_dir`
  - `Smalt.Messaging.Kafka.Log` — ETS log face over the shared
    `Smalt.Messaging.PartitionLog` engine (sealed-segment replay on boot;
    byte-exact fetch-back)
  - `Smalt.Messaging.Kafka.Listener` — TCP accept loop on
    `:kafka_port` (default 9092; ephemeral under test)
  - v26.11.6 L6 child wiring: the AoQ log face over the SAME shared
    engine/tables — its own journal sink (`Smalt.Aoq.LogSink` under
    `:aoq_log_dir`) + the AoQ PartitionLog instance (`Smalt.Aoq.Storage.Server`,
    event_type `0x414F`, passthrough parser, no guard, no fan-out). Face
    isolation is by topic, never by process or table.
  """

  use Supervisor

  @sink_dir_default "var/kafka-journal"
  @aoq_sink_dir_default "var/aoq-journal"

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    dir =
      Keyword.get(opts, :dir) || Application.get_env(:smalt, :kafka_log_dir) ||
        @sink_dir_default

    port =
      Keyword.get(opts, :port) || Application.get_env(:smalt, :kafka_port, 9092)

    aoq_dir =
      Keyword.get(opts, :aoq_dir) || Application.get_env(:smalt, :aoq_log_dir) ||
        @aoq_sink_dir_default

    children = [
      {DynamicSupervisor, name: Smalt.Messaging.Kafka.ConnSup},
      Supervisor.child_spec(
        {Smalt.Storage.JournalSink,
         dir: dir, name: Smalt.Messaging.Kafka.Sink, segment_ceiling: 8 * 1024 * 1024},
        restart: :permanent
      ),
      %{id: Smalt.Messaging.Kafka.Log, start: {Smalt.Messaging.Kafka.Log, :start_link, [[dir: dir]]}},
      # v26.11.4 — Durable Offset Journal (DETS + append-only binary journal)
      %{id: Smalt.Messaging.OffsetJournal,
        start: {Smalt.Messaging.OffsetJournal, :start_link, [[]]}},
      # KD-COVERS: KD-190 — group coordinator face (lane L1 v26.11.6 appends
      # this child only; L6 owns stage-1 of this file, overlap disclosed).
      %{id: Smalt.Messaging.Kafka.GroupManager,
        start: {Smalt.Messaging.Kafka.GroupManager, :start_link, [[]]}},
      %{id: Smalt.Messaging.Kafka.Listener,
        start: {Smalt.Messaging.Kafka.Listener, :start_link, [[port: port]]}},
      # v26.11.6 L6 — AoQ log face (shared engine, shared tables, own journal).
      # SLA-UNBLOCK (LANE-05, disclosed in both receipts): the default
      # child_spec id collided with the L1 JournalSink child above
      # (module-name id) and refused the whole app boot; a distinct :id
      # is the minimal unblock. L6 supersedes at integration.
      Supervisor.child_spec(
        {Smalt.Storage.JournalSink,
         dir: aoq_dir, name: Smalt.Aoq.LogSink, segment_ceiling: 8 * 1024 * 1024},
        id: Smalt.Aoq.LogSink,
        restart: :permanent
      ),
      %{
        id: Smalt.Aoq.Storage.Server,
        start:
          {Smalt.Messaging.PartitionLog, :start_link,
           [
             [
               name: Smalt.Aoq.Storage.Server,
               label: %{service: :aoq, role: :log},
               log_prefix: "aoq",
               dir: aoq_dir,
               sink: Smalt.Aoq.LogSink,
               parser: {Smalt.Aoq.Storage, :passthrough_parser, []},
               fan_out: nil,
               guard: nil,
               event_type: 0x414F
             ]
           ]}
      }
    ]

    Supervisor.init(children, strategy: :one_for_one, max_restarts: 10, max_seconds: 5)
  end
end

defmodule Smalt.Messaging.Kafka.Listener do
  @moduledoc """
  AZ-1 — Kafka wire listener on :9092 (`config :smalt, :kafka_port`).

  TCP accept loop mirroring `Smalt.Amqp.Listener`: exponential accept
  backoff, port 0 = ephemeral (bound port read via `port/1`), accepted
  sockets handed to `Smalt.Messaging.Kafka.Conn` under a dedicated
  DynamicSupervisor (`Smalt.Messaging.Kafka.ConnSup`) so a connection crash
  never reaches the listener.
  """

  use GenServer
  require Logger

  alias Smalt.Messaging.Kafka.Conn

  @accept_timeout_ms 200
  @base_backoff_ms 50
  @max_backoff_ms 5_000
  @default_max_connections 10_000

  @doc "Configured live-connection ceiling for the Kafka listener."
  @spec max_connections() :: pos_integer()
  def max_connections,
    do: Application.get_env(:smalt, :kafka_max_connections, @default_max_connections)

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "The actual bound port (port 0 binds ephemeral)."
  @spec port(GenServer.server()) :: :inet.port_number()
  def port(server \\ __MODULE__), do: GenServer.call(server, :port)

  @impl true
  def init(opts) do
    Process.set_label(%{service: :kafka, role: :listener})

    port = Keyword.get(opts, :port) || Application.get_env(:smalt, :kafka_port, 9092)

    case :gen_tcp.listen(port, [
           :binary,
           packet: :raw,
           active: false,
           reuseaddr: true,
           ip: {127, 0, 0, 1},
           backlog: 128
         ]) do
      {:ok, lsock} ->
        {:ok, bound} = :inet.port(lsock)
        Logger.info("[kafka] listener bound on port #{bound}")

        Process.send_after(self(), :accept, 0)
        {:ok, %{lsock: lsock, port: bound, attempts: 0}}

      {:error, reason} ->
        {:stop, {:listen_failed, port, reason}}
    end
  end

  @impl true
  def handle_call(:port, _from, state), do: {:reply, state.port, state}

  @impl true
  def handle_info(:accept, state) do
    case :gen_tcp.accept(state.lsock, @accept_timeout_ms) do
      {:ok, socket} ->
        spawn_conn(socket, state)
        Process.send_after(self(), :accept, 0)
        {:noreply, state}

      {:error, :timeout} ->
        Process.send_after(self(), :accept, 0)
        {:noreply, state}

      {:error, :closed} ->
        {:stop, :normal, %{state | lsock: nil}}

      {:error, reason} ->
        attempts = state.attempts + 1

        Logger.warning("[kafka] accept error #{inspect(reason)} (attempt #{attempts})")

        Process.send_after(self(), :accept, min(@base_backoff_ms * 2 ** (attempts - 1), @max_backoff_ms))

        {:noreply, %{state | attempts: attempts}}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp spawn_conn(socket, state) do
    sup = Smalt.Messaging.Kafka.ConnSup

    cond do
      is_nil(Process.whereis(sup)) ->
        :gen_tcp.close(socket)
        Logger.warning("[kafka] ConnSup not running; dropping accepted socket")

      cap_reached?(sup) ->
        :gen_tcp.close(socket)

      true ->
        child = %{
          id: {:kafka_conn, make_ref()},
          start:
            {Conn, :start_link,
             [[socket: socket, advertised_port: state.port]]},
          restart: :temporary
        }

        case DynamicSupervisor.start_child(sup, child) do
          {:ok, _pid} ->
            :ok

          {:error, reason} ->
            :gen_tcp.close(socket)

            Logger.warning("[kafka] conn start failed: #{inspect(reason)}")
        end
    end

    :ok
  end

  @spec cap_reached?(DynamicSupervisor.supervisor()) :: boolean()
  defp cap_reached?(sup) do
    cap = max_connections()
    active = DynamicSupervisor.count_children(sup)[:active] || 0

    if active >= cap do
      :telemetry.execute([:smalt, :kafka, :connection_refused], %{count: 1}, %{})

      Logger.warning(
        "[kafka] connection cap reached (#{active}/#{cap}); refusing new connection"
      )

      true
    else
      false
    end
  end
end
