defmodule Smalt.Amqp10.Connection do
  @moduledoc """
  Root actor of the crash-only AMQP 1.0 router family
  (`lib/smalt/messaging/amqp10/` — parallel to, and never touching,
  `lib/smalt/messaging/amqp/`).

  Crash-only laws:

    * The connection is the ROOT: it traps exits. Sessions and links are
      `spawn_link`ed and never trap — any child 'EXIT' reaches the root,
      which exits immediately with the same reason (crash cascade), and any
      root death kills every session and link through the unbroken link tree.
    * First bytes must be the exact AMQP 1.0 protocol header
      ("AMQP\\x00\\x01\\x00\\x00"); anything else is a typed exit
      `{:bad_protocol_header, got}`.
    * Transport death (tcp_closed/tcp_error, including client RST) exits the
      root, cascading through the whole tree.
    * Sockets are owned by `:gen_tcp.controlling_process/2`; frames are
      decoded by `Smalt.Amqp10.FrameDecoder` and incomplete frames are kept
      as a buffer in the connection state ({:more, buffer}).
    * Sessions spawn lazily, one per channel, on the first frame seen for it.
    * Settled transfers land in the named ETS table `:amqp10_settled`.
    * Every actor class is labeled via `:proc_lib.set_label/1` (OTP-29 lane).
  """

  use GenServer

  @protocol_header <<0x41, 0x4D, 0x51, 0x50, 0x00, 1, 0, 0>>
  @ets_table :amqp10_settled

  # -- listener / supervision surface ---------------------------------------

  @doc """
  Starts a TCP listener on `port` (0 = ephemeral). Each accepted socket gets
  a linked connection process; `opts[:notify]` receives
  `{:amqp10_connection, conn_pid}` per accept. Returns {:ok, listener_pid,
  port}.
  """
  @spec start_listener(:inet.port_number(), keyword()) ::
          {:ok, pid(), :inet.port_number()} | {:error, term()}
  def start_listener(port, opts \\ []) do
    with {:ok, lsock} <- :gen_tcp.listen(port, [:binary, packet: :raw, active: false,
                                                 nodelay: true, reuseaddr: true,
                                                 backlog: 32]) do
      {:ok, port} = :inet.port(lsock)
      parent = self()

      pid = spawn_link(fn -> :proc_lib.set_label({__MODULE__, :listener, port})
                            send(parent, {:amqp10_listener_ready, self()})
                            accept_loop(lsock, opts, parent) end)

      receive do
        {:amqp10_listener_ready, ^pid} -> :ok
      after
        5_000 -> :ok
      end

      {:ok, pid, port}
    end
  end

  defp accept_loop(lsock, opts, parent) do
    case :gen_tcp.accept(lsock, 5_000) do
      {:ok, sock} ->
        {:ok, pid} =
          GenServer.start(__MODULE__, %{socket: :pending, opts: opts, parent: parent})

        :ok = :gen_tcp.controlling_process(sock, pid)
        send(pid, {:amqp10_socket, sock})
        if is_pid(opts[:notify]), do: send(opts[:notify], {:amqp10_connection, pid})
        accept_loop(lsock, opts, parent)

      {:error, :timeout} ->
        accept_loop(lsock, opts, parent)

      {:error, _closed} ->
        :ok
    end
  end

  # -- gen_server callbacks --------------------------------------------------

  @impl true
  def init(state) do
    Process.flag(:trap_exit, true)
    :proc_lib.set_label({__MODULE__, :connection})
    {:ok,
     Map.merge(%{channels: %{}, buffer: <<>>, header_seen?: false, socket: nil}, state)}
  end

  @impl true
  def handle_info({:amqp10_socket, sock}, state) do
    :inet.setopts(sock, active: true)
    {:noreply, %{state | socket: sock}}
  end

  def handle_info({:tcp, _sock, data}, state) do
    case on_bytes(data, state) do
      {:ok, state2} -> {:noreply, state2}
      {:exit, reason} -> {:stop, reason, state}
    end
  end

  # Outbound frames from sessions/links are funneled through the root (it
  # owns the socket). tx/3 raises on socket death (:gen_tcp.send exits) —
  # transport death cascades via the supervisor, never via a return value.
  def handle_info({:amqp10_tx, channel, performative}, state) do
    :ok = tx(state, channel, performative)
    {:noreply, state}
  end

  def handle_info({:tcp_error, _sock, reason}, state),
    do: {:stop, {:transport_closed, reason}, state}

  def handle_info({:tcp_closed, _sock}, state),
    do: {:stop, {:transport_closed, :tcp_closed}, state}

  # Crash cascade law: ANY child 'EXIT' at the root -> immediate exit.
  def handle_info({:EXIT, child, reason}, state) do
    {:stop, {:child_crash, child, reason}, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # -- frame pump -------------------------------------------------------------

  defp on_bytes(data, state) do
    buffer = state.buffer <> data

    if state.header_seen? do
      pump_frames(buffer, state)
    else
      case buffer do
        <<>> ->
          {:ok, state}

        _ ->
          n = byte_size(buffer)

          cond do
            n >= 8 ->
              <<got::binary-size(8), rest::binary>> = buffer

              if got == @protocol_header do
                pump_frames(rest, %{state | header_seen?: true, buffer: <<>>})
              else
                {:exit, {:bad_protocol_header, got}}
              end

            # Partial header: only survivable while it is still a prefix of
            # the real thing.
            true ->
              if binary_slice(@protocol_header, 0, n) == buffer do
                {:ok, %{state | buffer: buffer}}
              else
                {:exit, {:bad_protocol_header, buffer}}
              end
          end
        end
    end
  end

  defp pump_frames(<<>>, state), do: {:ok, %{state | buffer: <<>>}}

  defp pump_frames(buffer, state) do
    case Smalt.Amqp10.FrameDecoder.decode_frame(buffer) do
      {:ok, frame, rest} ->
        case route(frame, state) do
          {:ok, state2} -> pump_frames(rest, state2)
          {:stop, reason} -> {:exit, reason}
        end

      {:more, _buf} ->
        {:ok, %{state | buffer: buffer}}

      {:error, reason} ->
        {:exit, {:bad_frame, reason}}
    end
  end

  defp route(frame, state) do
    {perf, _fields} = frame.performative
    channel = frame.channel

    cond do
      perf == :open ->
        tx(state, 0, {:open, %{container_id: "smalt-amqp10",
                               max_frame_size: Smalt.Amqp10.FrameDecoder.max_frame_size(),
                               channel_max: 65_535, idle_time_out: 60_000}})
        {:ok, state}

      perf == :close ->
        tx(state, 0, {:close, %{}})
        {:stop, :normal}

      perf == :heartbeat ->
        {:ok, state}

      true ->
        case Map.fetch(state.channels, channel) do
          {:ok, pid} ->
            send(pid, {:amqp10_frame, frame.performative, frame.payload})
            {:ok, state}

          :error ->
            pid = Smalt.Amqp10.Session.start_link(
              channel: channel,
              conn: self(),
              table: ets_table()
            )

            receive do
              {:amqp10_session_ready, ^pid} -> :ok
            after
              5_000 -> exit(:session_start_timeout)
            end

            send(pid, {:amqp10_frame, frame.performative, frame.payload})
            {:ok, %{state | channels: Map.put(state.channels, channel, pid)}}
        end
    end
  end

  defp tx(state, channel, performative) do
    frame = Smalt.Amqp.FrameCodec.encode_frame(:amqp, channel, performative)

    case :gen_tcp.send(state.socket, frame) do
      :ok -> :ok
      {:error, reason} -> exit({:tcp_tx_error, reason})
    end
  end

  # The settled ledger must outlive any single connection (courts read it
  # after cascades), so it is owned by `Smalt.Amqp10.Ledger`: a named,
  # connection-independent GenServer created with `heir: :init` so its death
  # transfers the table (contents intact) to `:init` instead of deleting it.
  # Connection crashes never propagate to it (`ensure/0` is unlinked). See
  # `amqp10_ledger.ex` and receipt bk41-amqp10-ledger-owner.md.
  defp ets_table do
    :ok = Smalt.Amqp10.Ledger.ensure()
    @ets_table
  end
end

defmodule Smalt.Amqp10.Session do
  @moduledoc """
  Per-channel session actor of the crash-only AMQP 10 family. Spawned lazily
  (linked, non-trapping) by the connection on the first frame for an unmapped
  channel; answers `begin`, spawns a `Smalt.Amqp10.Link` per ATTACH with
  immediate flow credit, and routes transfers/dispositions/detaches to links.
  """

  @idle_loop_timeout_ms 300_000

  @spec start_link(keyword()) :: pid()
  def start_link(opts) do
    parent = self()

    pid =
      spawn_link(fn ->
        :proc_lib.set_label({__MODULE__, Keyword.fetch!(opts, :channel)})
        send(parent, {:amqp10_session_ready, self()})
        loop(opts, %{})
      end)

    pid
  end

  defp loop(opts, links) do
    receive do
      {:amqp10_frame, {:begin, _fields}, _payload} ->
        send(opts[:conn], {:amqp10_tx, opts[:channel],
                           {:begin, %{remote_channel: opts[:channel],
                                      next_outgoing_id: 1, incoming_window: 1000,
                                      outgoing_window: 1000}}})

        loop(opts, links)

      {:amqp10_frame, {:attach, fields}, _payload} ->
        name = fields[:name] || "link"
        handle = fields[:handle] || 0

        link =
          Smalt.Amqp10.Link.start_link(
            name: name,
            handle: handle,
            channel: opts[:channel],
            conn: opts[:conn],
            table: opts[:table]
          )

        receive do
          {:amqp10_link_ready, _pid} -> :ok
        after
          5_000 -> :ok
        end

        # Immediate flow credit: the peer attached as sender (role false);
        # grant credit on its handle right away.
        send(opts[:conn], {:amqp10_tx, opts[:channel],
                           {:attach, %{name: name, handle: handle, role: true}}})

        send(link, {:amqp10_grant_credit, opts[:channel], handle})

        loop(opts, Map.put(links, handle, link))

      {:amqp10_frame, {:transfer, fields}, payload} ->
        handle = fields[:handle] || 0

        case Map.fetch(links, handle) do
          {:ok, link} ->
            send(link, {:amqp10_frame, {:transfer, fields}, payload})

          :error ->
            # Transfer on an unknown handle is a session-level protocol
            # error; the crash-only answer is to die and cascade.
            exit({:unknown_link_handle, handle})
        end

        loop(opts, links)

      {:amqp10_frame, {:disposition, fields}, _payload} ->
        Enum.each(links, fn {_h, link} -> send(link, {:amqp10_frame, {:disposition, fields}, <<>>}) end)
        loop(opts, links)

      {:amqp10_frame, {:flow, fields}, _payload} ->
        handle = fields[:handle]

        case handle do
          nil -> :ok
          h -> case Map.fetch(links, h) do
                 {:ok, link} -> send(link, {:amqp10_flow, fields})
                 :error -> :ok
               end
        end

        loop(opts, links)

      {:amqp10_frame, {:detach, fields}, _payload} ->
        handle = fields[:handle] || 0

        case Map.pop(links, handle) do
          {nil, _} ->
            exit({:unknown_link_handle, handle})

          {link, links2} ->
            send(link, {:amqp10_frame, {:detach, fields}, <<>>})
            loop(opts, links2)
        end

      {:amqp10_frame, {:end, _fields}, _payload} ->
        # Session end tears down all links and the session itself.
        Enum.each(links, fn {_h, link} -> send(link, {:amqp10_frame, {:detach, %{}}, <<>>}) end)

      {:amqp10_frame, _other, _payload} ->
        loop(opts, links)
    after
      @idle_loop_timeout_ms ->
        # Idle timeout tears down all links and exits cleanly.
        Enum.each(links, fn {_h, link} -> send(link, {:amqp10_frame, {:detach, %{}}, <<>>}) end)
        :ok
    end
  end
end

defmodule Smalt.Amqp10.Link do
  @moduledoc """
  Per-link actor of the crash-only AMQP 10 family. Spawned (linked, non-trapping)
  by its session on ATTACH; grants immediate flow credit, dispatches settled
  transfers into the named ETS table, and answers each settled transfer with an
  `accepted` disposition back through the connection.
  """

  @credit 100
  @idle_loop_timeout_ms 300_000

  @doc """
  The message contract between `Connection`/`Session` routing and this link:
  `{:amqp10_frame, {performative_name, fields_map}, payload_iodata}`.
  """
  @spec frame_message() :: {:amqp10_frame, {atom(), map()}, iodata() | nil}
  def frame_message, do: {:amqp10_frame, {:transfer, %{}}, <<>>}

  @spec start_link(keyword()) :: pid()
  def start_link(opts) do
    parent = self()

    pid =
      spawn_link(fn ->
        :proc_lib.set_label({__MODULE__, Keyword.fetch!(opts, :name)})
        send(parent, {:amqp10_link_ready, self()})
        loop(opts, 0)
      end)

    pid
  end

  # Single 100-credit grant (granted once, on the attach flow); no
  # replenishment. Each settled transfer consumes one credit; at exhaustion
  # the link answers the over-run with a typed exit -> cascade (crash-only
  # law: the credit boundary is an auditable transition, never a silent drop).
  defp loop(opts, credit) do
    receive do
      {:amqp10_frame, {:transfer, %{delivery_id: id, settled: settled?}}, payload} ->
        if credit > 0 do
          dispatch_settled(opts, id, settled?, payload)
          loop(opts, credit - 1)
        else
          exit({:amqp10_link_credit_exhausted, opts[:handle], id})
        end

      {:amqp10_grant_credit, channel, handle} ->
        send(opts[:conn], {:amqp10_tx, channel,
                           {:flow, %{next_incoming_id: 0, incoming_window: 1000,
                                     next_outgoing_id: 1, outgoing_window: 1000,
                                     handle: handle, delivery_count: 0,
                                     link_credit: @credit}}})
        loop(opts, @credit)

      {:amqp10_frame, {:disposition, _fields}, _payload} ->
        loop(opts, credit)

      {:amqp10_frame, {:detach, _fields}, _payload} ->
        :ok

      {:amqp10_flow, _fields} ->
        loop(opts, credit)

      # Crash-only law: an unmatched routing message is a protocol defect in
      # the family, not noise — die loudly so the cascade surfaces it.
      other ->
        exit({:amqp10_bad_internal_message, other})
    after
      @idle_loop_timeout_ms ->
        :ok
    end
  end

  defp dispatch_settled(opts, delivery_id, settled?, payload) do
    if settled? do
      table = opts[:table]

      :ets.insert(table, {{opts[:channel], delivery_id}, payload,
                          :erlang.system_time(:millisecond)})

      send(opts[:conn], {:amqp10_tx, opts[:channel],
                         {:disposition, %{role: true, first: delivery_id,
                                          settled: true, state: :accepted}}})
    end
  end
end

defmodule Smalt.Amqp10.Ledger do
  @moduledoc """
  Connection-independent owner of the AMQP 1.0 settled-ledger ETS table
  `:amqp10_settled` (JA-1 finding #2, fixed as BK-41).

  Replaces the previous bare `spawn` + `park()` receive loop inside
  `Smalt.Amqp10.Connection` with a proper `proc_lib`/GenServer owner using
  the JA-R2 / `policy.ex` idiom:

    * the table is created in `init/1` with
      `heir: Process.whereis(:init)`, so holder death transfers ownership to
      the always-alive `:init` process and the CONTENTS SURVIVE — holder
      death no longer silently loses the ledger (the previous holder carried
      no heir: its death deleted the table);
    * the owner is a named singleton (`{:local, __MODULE__}`); name
      registration is atomic, so concurrent `ensure/0` callers can never
      race to two owners — losers get `{:error, {:already_started, _}}`;
    * `ensure/0` is deliberately UNLINKED (`GenServer.start`, not
      `start_link`): a connection's crash cascade must not take the ledger
      owner with it, preserving the disclosed intentional-lifetime semantics
      (ledger outlives every connection);
    * a restarted owner ADOPTS an existing table rather than recreating it,
      so post-kill restarts read the pre-kill contents;
    * the table is `:public`: the connection (and courts) insert directly;
      the owner's only job is lifecycle + heir custody.

  Heir custody keeps the no-lost-ledger window closed even though the owner
  is unsupervised: between an owner's death and the next `ensure/0`, the
  table still exists (owned by `:init`), so concurrent writers keep landing
  settled transfers with no gap.
  """

  use GenServer

  @table :amqp10_settled

  @doc """
  Idempotent, unlinked start of the ledger owner. Returns `:ok` whether it
  started fresh or was already running; any other error is returned typed.
  """
  @spec ensure() :: :ok | {:error, term()}
  def ensure do
    case GenServer.start(__MODULE__, :ok, name: __MODULE__) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Pid of the live owner, if any (courts kill it for real)."
  @spec owner() :: pid() | nil
  def owner, do: Process.whereis(__MODULE__)

  @impl true
  def init(:ok) do
    # IMPL-6 label schema (JA-15 gap G1): map label with service/role/
    # correlation_id, queryable by service/role like every other labeled owner.
    Process.set_label(%{
      service: :amqp,
      role: :settled_ledger_owner,
      correlation_id: @table
    })

    heir = Process.whereis(:init)

    if :ets.info(@table) == :undefined do
      :ets.new(@table, [
        :named_table,
        :public,
        :set,
        # 3-tuple heir option (policy.ex shadow-table law idiom): owner death
        # hands the table — contents intact — to the always-alive :init.
        # (Elixir 1.20: tuple must precede keyword pairs in a list literal.)
        {:heir, heir, []},
        read_concurrency: true,
        write_concurrency: true
      ])
    end

    # Existing table (heir-passed to :init by a dead prior owner): adopt
    # as-is — contents preserved, ownership stays with :init.
    {:ok, %{}}
  end

  @impl true
  def handle_info(_msg, state), do: {:noreply, state}
end
