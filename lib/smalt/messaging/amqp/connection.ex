defmodule Smalt.Amqp.Connection do
  @redelivery_tick_idle_ms 1_000
  @redelivery_tick_floor_ms 250
  @redelivery_tick_cap_ms 20_000

  @moduledoc """
  One AMQP 1.0 connection per accepted `:gen_tcp` socket (passive, binary) with a short-recv mailbox-servicing pump.

  T08 (v26.10.29) split: the protocol-phase logic moved verbatim into
  `Smalt.Amqp.Connection.Handshake` (header peel + SASL + open — the
  byte-pinion surface), `Smalt.Amqp.Connection.Session` (begin/flow/end),
  `Smalt.Amqp.Connection.Link` (attach/detach/credit/EH epoch), and
  `Smalt.Amqp.Connection.Delivery` (transfer ingestion, `$cbs`/`$management`
  RPC, credit-driven delivery, disposition settlement). This root stays the
  crash-only actor (temporary restart, terminate releases session locks) and
  shrinks to the input pump, delegation, and state routing.

  Wire state machine:

  1. SASL layer first — server offers `[ANONYMOUS]`, expects `sasl-init` with
     mechanism `ANONYMOUS`, replies `sasl-outcome` code 0.
  2. AMQP layer — protocol header exchange, then open (container-id
     `"smalt-local"`, max-frame-size 1048576) -> begin -> attach routing:

     | address              | handler                              |
     |----------------------|--------------------------------------|
     | `"$cbs"`             | `Smalt.Amqp.CbsRouter` (GenServer)   |
     | "$management" or "<entity>/$management" | `Smalt.Amqp.ManagementRpc.handle/2` |
     | anything else        | queue link via `Smalt.Amqp.QueueStore` |

  Sender links (client role sender) ingest transfers via `QueueStore.enqueue/3`,
  settled server-side with a `disposition` `accepted` after the store write.
  Receiver links deliver on flow credit via `QueueStore.dequeue_matching/2`
  (`delivery-tag` = lock token); payload sections come from
  `DeliveryEncoder.build_sections/1` encoded by `FrameCodec.encode_message/1`.

  Disposition settlement: `accepted` -> complete, `released` / `modified` ->
  release (re-queue), `modified` + `undeliverable-here` -> defer, `rejected` ->
  deadletter.

  Unknown/malformed frames -> close frame with error condition, socket closed.
  Attaching a queue entity without a valid CBS claim for its audience -> detach
  with `amqp:unauthorized-access` / `"UNAUTHORIZED_ENTITY"` (enforced only while
  the `Smalt.Amqp.CbsRouter` claim cache process is running; open otherwise so
  the standalone lane run does not gate on the CBS lane).
  """

  use GenServer, restart: :temporary
  require Logger

  alias Smalt.Amqp.Connection.{Delivery, Handshake, Link, Session}
  alias Smalt.Amqp.{FrameCodec, QueueStore}

  @recv_timeout 300_000
  @pre_open_timeout 5_000
  # KD-COVERS: KD-69 — short-recv mailbox-servicing pump slice width.
  @pump_wait_ms 100

  # ===========================================================================
  # API
  # ===========================================================================

  @doc "Starts a connection GenServer. Opts: `socket:` (required, accepted socket)."
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc """
  AZB-07: broker-forced partition detach — sends the typed
  `amqp:link:detach-forced` detach for the receiver link(s) on `address`,
  keeping the connection up so the client relink is clean (real Event Hubs
  service behavior).
  """
  def force_partition_detach(conn_pid, address) when is_pid(conn_pid) do
    send(conn_pid, {:azb07_force_partition_detach, address})
    :ok
  end

  # ===========================================================================
  # GenServer callbacks
  # ===========================================================================

  @impl true
  def init(opts) do
    sock = Keyword.fetch!(opts, :socket)
    mode = Keyword.get(opts, :mode, :sb)
    Process.set_label(%{service: :amqp, role: :connection, correlation_id: mode})
    :ok = :inet.setopts(sock, active: false, mode: :binary)
    send(self(), :recv)

    {:ok,
     %{
       sock: sock,
       mode: mode,
       buffer: <<>>,
       halted: false,
       recv_deadline: nil,
       recv_scheduled: true,
       peer_max_frame_size: nil,
       phase: :sasl_header,
       session: nil,
       links: %{},
       sessions: %{},
       next_delivery_id: 0,
       outbound_deliveries: %{},
       eh_cursors: %{},
       # KD-COVERS: KD-127 — next in-pump redelivery-sweep deadline (ms).
       next_redeliver_at: 0,
       # KD-COVERS: KD-134 — requester-preference memory: {queue, seq} ->
       # MapSet of {channel, handle} links that delivered the message and
       # have not settled it yet. Pruned on settlement (disposition handler).
       redelivery_holders: %{}
     }}
  end

  # -- KD-127 in-pump redelivery sweep ------------------------------------------
  #
  # The broker-side Sweeper (Smalt.Amqp.Sweeper) re-avails expired message
  # locks in the store, but deliver_available/1 runs only on inbound :flow and
  # on the enqueue path. A receiver whose client holds link credit open
  # (rhea/SDK receivers keep a credit window outstanding) never sees the
  # re-availed message: no :flow arrives, so no claim is attempted. This
  # bounded sweep re-runs deliver_available/1 so expired-lock redelivery
  # reaches attached receivers WITHOUT dropping the link. Interval law: when
  # queue links are open, the sweep rides the SHORTEST lock-duration expiry of
  # the queues involved (read from the ARM queue record), so an expired lock
  # is noticed within ~one lock window of the Sweeper's re-avail; with no
  # eligible links the deadline idles at a slow heartbeat.
  defp redelivery_sweep(state) do
    now = :os.system_time(:millisecond)

    if state.phase == :amqp_frames and now >= state.next_redeliver_at do
      state2 = Delivery.deliver_available(state)
      %{state2 | next_redeliver_at: now + redelivery_tick_interval(state2)}
    else
      sweep_skipped(state)
      state
    end
  end

  # Typed skip marker keeps the skip branch honest (no silent fall-through).
  defp sweep_skipped(%{phase: :amqp_frames}), do: :deadline_not_reached
  defp sweep_skipped(_), do: :connection_not_open

  defp redelivery_tick_interval(state) do
    case queue_link_addresses(state) do
      [] ->
        @redelivery_tick_idle_ms

      addrs ->
        addrs
        |> Enum.map(fn addr ->
          case QueueStore.queue_settings(addr) do
            %{lock_duration_ms: d} when is_integer(d) and d > 0 -> d
            _ -> @redelivery_tick_cap_ms
          end
        end)
        |> Enum.min()
        |> max(@redelivery_tick_floor_ms)
        |> min(@redelivery_tick_cap_ms)
    end
  end

  # Distinct queue addresses of open sender-role queue links with credit.
  defp queue_link_addresses(state) do
    state.links
    |> Map.values()
    |> Enum.filter(fn link ->
      link.role == :sender and link.kind == :queue and Map.get(link, :credit, 0) > 0
    end)
    |> Enum.map(& &1.address)
    |> Enum.uniq()
  end

  @impl true
  def handle_info(:recv, %{halted: true} = state) do
    {:stop, :normal, %{state | recv_scheduled: false}}
  end

  def handle_info(:recv, state) do
    # The scheduled :recv is now executing; clear the in-flight flag so a
    # single follow-up :recv may be scheduled when this iteration completes.
    state = %{state | recv_scheduled: false}

    event =
      try do
        next_input(state)
      rescue
        # Pump-level containment (lens-4 cycle-3 hardening): a decode/handler
        # raise here used to kill the connection with no diagnosis on the wire
        # or in the log. Emit the typed close and halt.
        e ->
          Logger.error("[amqp-conn] pump raise: #{inspect(e.__struct__)}")
          {:error, {:raised, e.__struct__}, %{state | halted: true}}
      end

    case event do
      {:ok, event, state} ->
        case do_handle_event(event, state) do
          %{halted: true} = state ->
            {:stop, :normal, state}

          state ->
            {:noreply, schedule_recv(state)}
        end

      # KD-COVERS: KD-69 — kept for compatibility if a drain yields directly.
      {:requeued, state} ->
        {:noreply, schedule_recv(state)}

      {:closed, state} ->
        {:stop, :normal, state}

      {:error, reason, state} ->
        Logger.warning("[amqp-conn] closing on #{inspect(reason)}")

        # recv :timeout after open = the peer blew the negotiated
        # idle-time-out (R3 slowloris finding): close with a typed error
        # instead of holding the socket for the full default window.
        close_reason =
          case reason do
            :timeout -> "amqp:resource-limit-exceeded"
            # AZB-07: profile-configured frame cap (integration plane) — typed
            # condition, connection close, never a crash.
            {:frame_exceeds_configured_max, _declared, _max} ->
              "amqp:frame-size-too-small"

            _other -> "amqp:internal-error"
          end

        {:stop, :normal, close_with_error(state, close_reason, inspect(reason))}
    end
  end

  # Cross-connection epoch eviction (fenced): match the current link's epoch
  # identifier so a stale eviction message cannot detach a newer link.
  def handle_info({:eh_epoch_evict, channel, handle, expected_epoch, error}, state) do
    state = do_eh_epoch_evict(state, channel, handle, {:epoch, expected_epoch}, error)
    {:noreply, schedule_recv(state)}
  end

  def handle_info({:eh_epoch_evict, channel, handle, error}, state) do
    state = do_eh_epoch_evict(state, channel, handle, :from_error, error)
    {:noreply, schedule_recv(state)}
  end

  def handle_info({:azb07_force_partition_detach, address}, state) do
    state = do_force_partition_detach(state, address)
    {:noreply, schedule_recv(state)}
  end

  # T-12 (c) :sb_chaos_session_timeout_ms — the armed close timer FIRED
  # (Process.send_after scheduling per the no-sleep law, never a sleep).
  # Close the session with a typed error so the client's session/connection
  # recreation path is exercised deterministically. A stale timer (the client
  # already ended / re-began this channel) no-ops via the chaos_ref match;
  # cleanup mirrors the :end handler: drop the channel's links, release
  # their epoch registrations, retire its outbound deliveries.
  def handle_info({:sb_chaos_session_timeout, ch, ref}, state) do
    {:noreply, do_chaos_session_timeout(state, ch, ref)}
    |> resume_pump()
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # Guarded self-send so at most one :recv pump message is in flight.
  defp schedule_recv(%{halted: true} = state), do: state
  defp schedule_recv(%{recv_scheduled: true} = state), do: state

  defp schedule_recv(state) do
    send(self(), :recv)
    %{state | recv_scheduled: true}
  end

  defp resume_pump({:noreply, state}) do
    {:noreply, schedule_recv(state)}
  end

  defp do_eh_epoch_evict(state, channel, handle, epoch_fence, error) do
    case Link.link_by_handle(state, channel, handle) do
      nil ->
        state

      link ->
        if eh_epoch_evict_matches?(link, epoch_fence, error) do
          send_frame(state, link.channel, {:detach, %{handle: handle, closed: true, error: error}})
          Link.eh_epoch_release(link)
          %{state | links: Map.delete(state.links, {channel, handle})}
        else
          Logger.warning(
            "[amqp-conn] ignoring stale eh_epoch_evict for ch=#{inspect(channel)} handle=#{inspect(handle)} " <>
              "(current_epoch=#{inspect(link[:eh_epoch])}, fence=#{inspect(epoch_fence)})"
          )

          state
        end
    end
  end

  defp eh_epoch_evict_matches?(link, {:epoch, expected_epoch}, _error) do
    link[:eh_epoch] == expected_epoch
  end

  defp eh_epoch_evict_matches?(
         link,
         :from_error,
         %{condition: "com.microsoft:epoch-lock-lost", description: "EPOCH_EVICTION: active epoch " <> epoch_str}
       ) do
    inspect(link[:eh_epoch]) == epoch_str
  end

  defp eh_epoch_evict_matches?(_link, :from_error, _error), do: true

  defp do_force_partition_detach(state, address) do
    # AZB-07: broker-forced partition detach (real Event Hubs behavior: the
    # service detaches a partition receiver with `amqp:link:detach-forced`;
    # well-behaved clients relink cleanly). Receiver links on `address` get
    # the typed detach; the connection stays up so the relink is clean.
    {detached, links} =
      Enum.flat_map_reduce(state.links, %{}, fn {{ch, h}, link}, acc ->
        if link[:kind] == :eventhubs and link[:role] in [:sender, false] and
             link[:address] == address do
          send_frame(state, ch, {:detach,
            %{handle: h, closed: true,
              error: %{condition: "amqp:link:detach-forced",
                      description: "PARTITION_DETACH"}}})

          Link.eh_epoch_release(link)
          {[{ch, h}], acc}
        else
          {[], Map.put(acc, {ch, h}, link)}
        end
      end)

    if detached == [], do: state, else: %{state | links: links}
  end

  defp do_chaos_session_timeout(state, ch, ref) do
    if Session.get_session(state, ch)[:chaos_ref] == ref do
      Smalt.Messaging.Chaos.emit(:session_timeout, %{timeout_ms: Smalt.Messaging.Chaos.session_close_bound()}, %{
        channel: ch
      })

      send_frame(state, ch, {
        :end,
        %{error: %{condition: "amqp:internal-error", description: "SMALT_CHAOS_SESSION_TIMEOUT"}}
      })

      state.links
      |> Map.filter(fn {_h, l} -> l.channel == ch end)
      |> Enum.each(fn {_k, l} -> Link.eh_epoch_release(l) end)

      session =
        case state.session do
          %{channel: ^ch} -> nil
          _ -> state.session
        end

      %{
        state
        | session: session,
          links: Map.reject(state.links, fn {_h, l} -> l.channel == ch end),
          sessions: Map.delete(state.sessions || %{}, ch),
          outbound_deliveries:
            Map.reject(state.outbound_deliveries, fn {_id, d} -> d[:channel] == ch end)
      }
    else
      state
    end
  end

  @impl true
  # SHIM-COURT: best-effort release of session locks held by this
  # connection's receiver links so a crashed connection cannot pin
  # sessions (acceptSession would otherwise wait out the lock TTL).
  def terminate(_reason, %{sock: sock, links: links}) when is_map(links) do
    links
    |> Map.values()
    |> Enum.each(fn link ->
      # Role note: the lock-holding link is a client-RECEIVER session link,
      # whose SERVER-side role is :sender (role is the server's AMQP role).
      # The previous :receiver gate never matched, so a closed/crashed
      # session receiver pinned the session lock until TTL (s5 probe 6).
      if is_map(link) and link[:kind] == :queue and link[:role] == :sender and
           is_binary(link[:session_id]) and link[:session_id] != "" do
        try do
          Smalt.Amqp.LockManager.session_release(link[:address], link[:session_id])
        rescue
          e ->
            Logger.warning(
              "[amqp-conn] session_release failed during terminate for #{inspect(link[:address])}/#{inspect(link[:session_id])}: #{inspect(e.__struct__)}"
            )
        catch
          :exit, reason ->
            Logger.warning(
              "[amqp-conn] session_release exited during terminate for #{inspect(link[:address])}/#{inspect(link[:session_id])}: #{inspect(safe_reason_class(reason))}"
            )
        end
      end

      if is_map(link) and link[:kind] == :eventhubs do
        try do
          Link.eh_epoch_release(link)
        rescue
          e ->
            Logger.warning(
              "[amqp-conn] eh_epoch_release failed during terminate for #{inspect(link[:address])}: #{inspect(e.__struct__)}"
            )
        catch
          :exit, reason ->
            Logger.warning(
              "[amqp-conn] eh_epoch_release exited during terminate for #{inspect(link[:address])}: #{inspect(safe_reason_class(reason))}"
            )
        end
      end
    end)

    :gen_tcp.close(sock)
  end

  def terminate(_reason, %{sock: sock}), do: :gen_tcp.close(sock)

  # ===========================================================================
  # Input pump: header peeling + frame framing
  # ===========================================================================

  defp next_input(%{phase: phase} = state) when phase in [:sasl_header, :amqp_header] do
    case Handshake.handle_header(state) do
      {:ok, state} -> next_input(state)
      other -> other
    end
  end

  defp next_input(%{phase: phase, buffer: buf} = state)
       when phase in [:sasl_frames, :amqp_frames] do
    case configured_frame_size_violation(buf) do
      {declared, max} ->
        {:error, {:frame_exceeds_configured_max, declared, max}, state}

      nil ->
        case FrameCodec.decode_frame(buf) do
          {:ok, frame} ->
            {:ok, {:frame, frame}, %{state | buffer: rest_after(buf, frame)}}

          {:more, n} ->
            need_more(state, n - byte_size(buf))

          {:error, reason} ->
            {:error, reason, state}
        end
    end
  end

  defp next_input(%{phase: phase} = state) do
    Logger.warning("[amqp-conn] invalid connection phase #{inspect(phase)} in next_input; closing connection")
    {:error, {:invalid_phase, phase}, state}
  end

  # AZB-07 (:amqp profile read site, one-source via Smalt.Config.amqp/0): when
  # the integration-plane profile sets :max_frame_size, a frame whose declared
  # size exceeds the configured cap closes with the typed
  # amqp:frame-size-too-small condition — never a crash. Unset = the
  # frame_codec hard cap governs (default boot byte-identical).
  defp configured_frame_size_violation(buf) when byte_size(buf) >= 4 do
    with max when is_integer(max) <- Handshake.configured_max_frame_size(),
         <<declared::unsigned-integer-size(32), _::binary>> <- buf,
         true <- declared > max do
      {declared, max}
    else
      _ -> nil
    end
  end

  defp configured_frame_size_violation(_buf), do: nil

  # KD-COVERS: KD-69 — short-recv mailbox-servicing pump. The old
  # need_more/2 blocked in :gen_tcp.recv for the FULL pre-open / idle
  # connection timeout, so a cross-connection {:eh_epoch_evict, ...} typed
  # detach (eh_epoch_admit/3) sat unprocessed in an idle incumbent's mailbox
  # up to 300s, until its client next sent bytes (face-2 falsifier FAIL:
  # the detach was delivered only after the client sent a flow frame).
  # Segment the wait: 100ms recv slices with a selective mailbox drain
  # between slices, so typed detaches and the T-12 (c) armed session-timeout
  # close are applied while the connection idles. Non-matching mailbox
  # messages are NEVER stolen: the receive has no catch-all clause, so only
  # the typed messages matched below can be consumed here.
  defp need_more(%{sock: sock, buffer: buf} = state, want) do
    want = max(want, 1)

    # R3 clamp table, unchanged: pre-open (SASL/header phase) a short cap
    # closes truncated-frame / slow-start slowloris attacks; post-open the
    # negotiated idle-time-out governs (floor 60s, ceiling @recv_timeout).
    idle_timeout =
      if state[:conn_opened] == true,
        do: state[:idle_time_out] || @recv_timeout,
        else: @pre_open_timeout

    # One deadline per await: set when the wait begins, cleared on data
    # arrival and at pump entry.
    now = System.monotonic_time(:millisecond)
    deadline = state[:recv_deadline] || now + idle_timeout

    case :gen_tcp.recv(sock, want, min(@pump_wait_ms, max(deadline - now, 1))) do
      {:ok, data} ->
        next_input(%{state | buffer: <<buf::binary, data::binary>>, recv_deadline: nil})

      {:error, :timeout} ->
        now = System.monotonic_time(:millisecond)

        if now >= deadline do
          # Clamp expiry: identical to the old single-recv :timeout handling
          # upstream ({:closed, state} → typed stop, no close frame).
          {:closed, state}
        else
          # KD-COVERS: KD-127 — bounded in-pump redelivery sweep. When the
          # global Sweeper re-avails an expired message lock, open
          # connections are not otherwise notified, so a receiver holding
          # outstanding link credit never sees the redelivery until it sends
          # a new :flow or re-attaches (K6 falsifier: no redelivery at
          # 2.6s/31.5s with the first receiver attached; only link close
          # restored re-claimability). The recv timeout slice is the one point
          # where an idle connection already wakes with current state, so the
          # sweep rides it (deadline-checked, never sleep-coordinated).
          # SLEEP-CLASS: POLL-STEP — the recv slice is the pump's existing
          # observation point; the sweep adds a real store check per interval.
          state = redelivery_sweep(%{state | recv_deadline: deadline})

          case pump_drain(state) do
            # Requeued typed detach: yield so the GenServer dispatches it
            # against the latest state; the clause resumes the pump.
            {:requeued, state2} -> {:requeued, state2}
            %{halted: true} = state2 -> {:closed, state2}
            state2 -> need_more(state2, want)
          end
        end

      {:error, :closed} -> {:closed, state}
      {:error, reason} -> {:error, reason, state}
    end
  end

  # Handshake-phase wait entry point (the header peel needs more bytes).
  def pump_wait(state, want), do: need_more(state, want)

  # Selective mailbox drain between recv slices. Applies typed detach and
  # chaos-timer messages inline against the current state in FIFO order,
  # preserving recv_deadline and buffered frame ordering without requeueing to
  # the mailbox tail.
  defp pump_drain(%{halted: true} = state), do: state

  defp pump_drain(state) do
    receive do
      {:eh_epoch_evict, channel, handle, expected_epoch, error} ->
        state
        |> do_eh_epoch_evict(channel, handle, {:epoch, expected_epoch}, error)
        |> pump_drain()

      {:eh_epoch_evict, channel, handle, error} ->
        state
        |> do_eh_epoch_evict(channel, handle, :from_error, error)
        |> pump_drain()

      {:azb07_force_partition_detach, address} ->
        state
        |> do_force_partition_detach(address)
        |> pump_drain()

      # T-12 (c): the armed session-timeout close must fire while the
      # connection IDLES (the whole point of the injection — the client is
      # quiescent and waits for the broker's typed :end).
      {:sb_chaos_session_timeout, ch, ref} ->
        state
        |> do_chaos_session_timeout(ch, ref)
        |> pump_drain()
    after
      0 -> state
    end
  end

  # FrameCodec consumes exactly the leading frame; drop it from the buffer.
  defp rest_after(buf, _frame) do
    case buf do
      <<size::unsigned-integer-size(32), rest::binary>> when byte_size(rest) >= size - 4 ->
        binary_part(buf, size, byte_size(buf) - size)

      _ ->
        <<>>
    end
  end

  # ===========================================================================
  # Event handling: SASL + AMQP state routing
  # ===========================================================================

  defp do_handle_event({:frame, frame}, state) do
    perf = frame.performative
    channel = frame.channel

    case {state.phase, frame.type} do
      {:sasl_frames, :sasl} ->
        Handshake.handle_sasl(perf, state)

      {:amqp_frames, type} when type != :sasl ->
        handle_amqp(perf.performative, Map.put(perf, :__payload__, frame[:payload]), channel, state)

      {phase, type} ->
        Logger.warning(
          "[amqp-conn] out-of-phase #{inspect(type)} frame #{inspect(perf[:performative])} in phase #{inspect(phase)}; closing connection"
        )

        error_close(
          state,
          "amqp:illegal-state",
          "unexpected #{inspect(type)} frame in phase #{inspect(phase)}"
        )
    end
  end

  # --- AMQP performative routing (phase-gated; logic in the phase modules) -----

  defp handle_amqp(name, perf, channel, %{phase: :amqp_frames} = state) do
    if name in [:open, :close, :heartbeat] or state[:conn_opened] == true do
      dispatch_amqp(name, perf, channel, state)
    else
      Logger.warning(
        "[amqp-conn] out-of-phase AMQP performative #{inspect(name)} before open (channel=#{inspect(channel)}); closing connection"
      )

      error_close(
        state,
        "amqp:illegal-state",
        "unexpected performative #{inspect(name)} before open"
      )
    end
  end

  defp handle_amqp(name, _perf, channel, state) do
    Logger.warning(
      "[amqp-conn] out-of-phase AMQP performative #{inspect(name)} in phase #{inspect(state.phase)} (channel=#{inspect(channel)}); closing connection"
    )

    error_close(
      state,
      "amqp:illegal-state",
      "unexpected performative #{inspect(name)} in phase #{inspect(state.phase)}"
    )
  end

  defp dispatch_amqp(:attach, perf, channel, state), do: Link.handle_attach(perf, channel, state)

  defp dispatch_amqp(:flow, perf, ch, state), do: Session.handle_flow(perf, ch, state)

  defp dispatch_amqp(:open, perf, _ch, state), do: Handshake.handle_open(perf, state)

  defp dispatch_amqp(:begin, perf, ch, state), do: Session.handle_begin(perf, ch, state)

  defp dispatch_amqp(:transfer, perf, channel, state),
    do: Delivery.handle_transfer(perf, channel, state)

  defp dispatch_amqp(:disposition, perf, channel, state),
    do: Delivery.handle_disposition(perf, channel, state)

  defp dispatch_amqp(:detach, perf, ch, state), do: Link.handle_detach(perf, ch, state)

  defp dispatch_amqp(:end, perf, ch, state), do: Session.handle_end(perf, ch, state)

  defp dispatch_amqp(:close, perf, ch, state), do: Session.handle_close(perf, ch, state)

  # KD-COVERS: KD-129 — transport heartbeat (empty body frame, spec §2.3.1)
  # decodes to performative :heartbeat; it must be consumed silently, never
  # answered with amqp:not-implemented (which closed live idle connections).
  defp dispatch_amqp(:heartbeat, _perf, _ch, state), do: state

  defp dispatch_amqp(name, _perf, _ch, state) do
    error_close(state, "amqp:not-implemented", "unexpected performative #{inspect(name)}")
  end

  # ===========================================================================
  # Wire-out helpers (shared by the phase modules)
  # ===========================================================================

  def send_frame(state, channel, {name, fields}) do
    # Repair lane R96 (A24 follow-up): was an unguarded IO.puts(:stderr, ...)
    # debug print on every EH transfer — Logger-gated now, silent at default
    # verbosity.
    if name == :transfer,
      do: Logger.debug("DBG tf-send ch=#{channel} h=#{fields.handle}")

    channel = channel || state.session[:channel] || 0

    layer =
      if name in [:sasl_mechanisms, :sasl_init, :sasl_outcome, :sasl_challenge],
        do: :sasl,
        else: :amqp

    data =
      try do
        FrameCodec.encode_frame(layer, channel, {name, fields})
      rescue
        # Outbound encode is a raise-contract (lens-4 cycle-3): an
        # unrepresentable outbound value used to crash the connection
        # GenServer with no diagnosis and no AMQP close on the wire. Route
        # to the typed refusal instead: close frame + halted state.
        e in ArgumentError ->
          Logger.error("[amqp-conn] outbound encode failed: #{inspect(e.__struct__)}")

          FrameCodec.encode_frame(
            :amqp,
            channel,
            {:close, %{error: %{condition: "amqp:internal-error", description: "ENCODE_FAILED"}}}
          )
      end

    :gen_tcp.send(state.sock, data)
  end

  def close_with_error(state, condition, description) do
    channel = state.session[:channel] || 0

    data =
      FrameCodec.encode_frame(
        :amqp,
        channel,
        {:close, %{error: %{condition: condition, description: description}}}
      )

    :gen_tcp.send(state.sock, data)
    state
  end

  def error_close(state, condition, description) do
    close_with_error(state, condition, description)
    %{state | halted: true}
  end

  defp safe_reason_class(%{__struct__: mod}), do: mod
  defp safe_reason_class({tag, _}) when is_atom(tag), do: tag
  defp safe_reason_class(tag) when is_atom(tag), do: tag
  defp safe_reason_class(_), do: :unknown

  def plain({:symbol, s}) when is_binary(s), do: s
  def plain(s) when is_binary(s), do: s
  def plain(nil), do: nil
  def plain(other), do: other
end
