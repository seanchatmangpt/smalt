defmodule Smalt.Amqp.Connection.Handshake do
  @moduledoc """
  Connection protocol phases up to `:amqp_frames`: protocol-header peel,
  SASL (ANONYMOUS), and `open` negotiation — extracted verbatim from
  `Smalt.Amqp.Connection` (T08, v26.10.29).

  BYTE-PINION SURFACE — do not "clean up" any of the following; they are
  real-SDK-census-pinned (smalt CLAUDE.md):

  - SASL ANONYMOUS only; the advertised mechanism set on the wire stays
    exactly `[ANONYMOUS]` even when a module attribute or profile config
    excludes it.
  - `sasl-outcome` descriptor 0x44, code 0 vs 1 semantics.
  - attach top-level fields `<= 14` with locale fields omitted
    (source=8 / target=7 composite arity tripwires).
  - .NET-GUID lock-token byte reordering.
  - EH fixed partitions `["0", "1"]`.
  """

  alias Smalt.Amqp.FrameCodec

  @max_frame_size 1_048_576
  @protocol_header "AMQP\x00\x01\x00\x00"
  @sasl_protocol_header "AMQP\x03\x01\x00\x00"
  @recv_timeout 300_000
  @container_id "smalt-local"
  @sasl_anonymous "ANONYMOUS"

  # ===========================================================================
  # Protocol-header peel (next_input header phase)
  # ===========================================================================

  # Returns {:ok, state} after a header was peeled (the caller re-dispatches
  # on the new phase), {:closed, state}, or {:error, reason, state}.
  def handle_header(%{phase: phase, buffer: buf} = state)
      when phase in [:sasl_header, :amqp_header] do
    if byte_size(buf) >= 8 do
      <<hdr::binary-size(8), rest::binary>> = buf

      cond do
        # SASL-layer negotiation (AMQP spec header id 0x03)
        phase == :sasl_header and hdr == @sasl_protocol_header ->
          :gen_tcp.send(state.sock, @sasl_protocol_header)

          Smalt.Amqp.Connection.send_frame(
            state,
            0,
            {:sasl_mechanisms, %{server_mechanisms: [{:symbol, @sasl_anonymous}]}}
          )

          {:ok, %{state | buffer: rest, phase: :sasl_frames}}

        # plain AMQP header up front: client skips SASL entirely
        phase == :sasl_header and hdr == @protocol_header ->
          :gen_tcp.send(state.sock, @protocol_header)
          {:ok, %{state | buffer: rest, phase: :amqp_frames}}

        # AMQP-layer header after SASL outcome
        hdr == @protocol_header ->
          :gen_tcp.send(state.sock, @protocol_header)
          {:ok, %{state | buffer: rest, phase: :amqp_frames}}

        true ->
          # KD-COVERS: KD-45 — the ServiceBusAdministrationClient speaks HTTP
          # ATOM+XML to the SAME port as AMQP (base URL derived from the sb://
          # endpoint). Sniff the request line and serve it here instead of
          # dying with :bad_protocol_header (the SDK surfaced that as
          # HPE_INVALID_CONSTANT and every admin-provisioned probe aborted).
          if Smalt.Amqp.AtomBridge.http?(hdr) do
            Smalt.Amqp.AtomBridge.serve(state.sock, buf)
            {:closed, state}
          else
            {:error, :bad_protocol_header, state}
          end
      end
    else
      need_more(state, 8 - byte_size(buf))
    end
  end

  # KD-COVERS: KD-69 — short-recv mailbox-servicing pump wait. The recv-slice
  # machinery stays with the crash-only connection root; only the phase
  # routing lives here.
  defp need_more(state, want), do: Smalt.Amqp.Connection.pump_wait(state, want)

  # ===========================================================================
  # SASL
  # ===========================================================================

  def handle_sasl(%{performative: :sasl_init} = perf, state) do
    mech = mech_name(perf.mechanism)

    cond do
      mech == @sasl_anonymous and configured_sasl_admits_anonymous?() ->
        Smalt.Amqp.Connection.send_frame(state, 0, {:sasl_outcome, %{code: 0}})
        %{state | phase: :amqp_header}

      mech == @sasl_anonymous ->
        # AZB-07 :amqp profile read site: a configured sasl_mechanisms list
        # that excludes :anonymous types the refusal. The advertised set on
        # the wire stays exactly [ANONYMOUS] (wire-compat pinion, verbatim).
        Smalt.Amqp.Connection.send_frame(state, 0, {:sasl_outcome, %{code: 1}})
        Smalt.Amqp.Connection.error_close(state, "amqp:unauthorized-access", "SASL :anonymous excluded by profile")

      true ->
        Smalt.Amqp.Connection.send_frame(state, 0, {:sasl_outcome, %{code: 1}})
        Smalt.Amqp.Connection.error_close(state, "amqp:unauthorized-access", "unsupported SASL mechanism")
    end
  end

  def handle_sasl(_perf, state) do
    Smalt.Amqp.Connection.error_close(state, "amqp:internal-error", "unexpected SASL frame")
  end

  # AZB-07: nil/unset config = ANONYMOUS admitted (today's behavior).
  defp configured_sasl_admits_anonymous? do
    case Smalt.Config.amqp()[:sasl_mechanisms] do
      nil -> true
      mechs when is_list(mechs) -> :anonymous in mechs
      _ -> true
    end
  end

  defp mech_name({:symbol, s}) when is_binary(s), do: s
  defp mech_name(s) when is_binary(s), do: s
  defp mech_name(_), do: nil

  # ===========================================================================
  # open negotiation
  # ===========================================================================

  def handle_open(perf, state) do
    # KD-21 shim (KD-COVERS: KD-21): the clamped idle-time-out is computed
    # BEFORE the open reply and echoed non-nil in that reply — pyamqp
    # `_incoming_open` indexes frame[4] unguarded and crashes on the
    # spec-legal trailing-null trim. The `|| @recv_timeout` fallback below
    # guarantees a real (non-nil) pad.
    idle =
      case state[:session] do
        %{idle_time_out: t} when is_integer(t) -> t
        _ -> nil
      end ||
        case perf[:idle_time_out] do
          ms when is_integer(ms) and ms > 0 -> min(max(ms, 60_000), @recv_timeout)
          _ -> @recv_timeout
        end

    Smalt.Amqp.Connection.send_frame(state, 0, {
      :open,
      %{
        container_id: @container_id,
        max_frame_size: configured_max_frame_size() || @max_frame_size,
        channel_max: 65_535,
        idle_time_out: idle
      }
    })

    state =
      Map.put(state, :container_id, Smalt.Amqp.Connection.plain(perf.container_id))
      |> Map.put(:peer_max_frame_size, clamp_peer_frame_size(perf[:max_frame_size]))

    # Idle-time-out enforcement (R3 red-team finding): a silent or trickle
    # peer previously held the connection for the full 300s recv timeout.
    # Clamp the per-recv wait to the negotiated remote idle-time-out (floor
    # 60s, ceiling 300s); a timeout closes with amqp:resource-limit-exceeded.
    idle =
      case state[:session] do
        %{idle_time_out: t} when is_integer(t) -> t
        _ -> nil
      end ||
        case perf[:idle_time_out] do
          ms when is_integer(ms) and ms > 0 -> min(max(ms, 60_000), @recv_timeout)
          _ -> @recv_timeout
        end

    session = Map.merge(state[:session] || %{}, %{idle_time_out: idle})

    state
    |> Map.put(:session, session)
    |> Map.put(:conn_opened, true)
    |> Map.put(:idle_time_out, idle)
  end

  # AZB-07 (:amqp profile read site, one-source via Smalt.Config.amqp/0): when
  # the integration-plane profile sets :max_frame_size, a frame whose declared
  # size exceeds the configured cap closes with the typed
  # amqp:frame-size-too-small condition — never a crash. Unset = the
  # frame_codec hard cap governs (default boot byte-identical).
  def configured_max_frame_size do
    case Smalt.Config.amqp()[:max_frame_size] do
      n when is_integer(n) and n > 0 -> min(n, FrameCodec.max_frame_size())
      _ -> nil
    end
  end

  # Outbound frame-size gate (AMQP §2.3.1): never write a frame larger than
  # the peer's advertised max_frame_size (clamped to our local decode cap, so
  # a peer could never talk us into an oversized write either). Previously the
  # outbound path had no cap at all (lens-4 cycle-3 analysis).
  defp clamp_peer_frame_size(nil), do: nil

  defp clamp_peer_frame_size(n) when is_integer(n) and n > 0,
    do: min(n, FrameCodec.max_frame_size())
end

defmodule Smalt.Amqp.Connection.Session do
  @moduledoc """
  AMQP session-endpoint state machine — begin / flow / end / close and the
  per-channel session map — extracted verbatim from `Smalt.Amqp.Connection`
  (T08, v26.10.29). The connection root stays the crash-only actor; these
  functions run inside it and route state back through the plain maps.
  """

  # SHIM-COURT-eligible clamp: one inbound :flow must not be able to grant
  # unbounded link credit (AMQP §2.7.4 link_credit is a peer-declared cap).
  @max_link_credit 10_000

  alias Smalt.Amqp.Connection.{Delivery, Link}

  # ===========================================================================
  # begin
  # ===========================================================================

  def handle_begin(perf, ch, state) do
    # Channel validation (R3 red-team finding): begin on an un-opened
    # connection is rejected with a session end error instead of being
    # silently accepted.
    if state[:conn_opened] != true do
      Smalt.Amqp.Connection.send_frame(state, ch, {
        :end,
        %{error: %{condition: "amqp:not-allowed", description: "SESSION_BEFORE_OPEN"}}
      })

      %{state | halted: true}
    else
      do_begin(perf, ch, state)
    end
  end

  defp do_begin(perf, ch, state) do
    sess = get_session(state, ch)
    next_out = sess.next_out

    Smalt.Amqp.Connection.send_frame(state, ch, {
      :begin,
      %{
        remote_channel: ch,
        next_outgoing_id: next_out,
        incoming_window: 10_000,
        outgoing_window: 10_000,
        handle_max: 1000
      }
    })

    session = %{
      channel: ch,
      next_incoming_id: perf[:next_outgoing_id] || 0,
      next_outgoing_id: next_out
    }

    state
    |> Map.put(:session, session)
    |> put_session(ch, %{next_out: next_out, next_in: perf[:next_outgoing_id] || 0})
    |> chaos_arm_session_timeout(ch)
  end

  # T-12 (c) arm: :sb_chaos_session_timeout_ms (with the :eh_ twin honored —
  # the session layer is shared, so Chaos.session_close_bound/0 returns the
  # shortest armed bound). Arms a deterministic close timer keyed by a
  # make_ref token so a stale timer can never close a NEWER session re-begun
  # on the same channel. Off (:infinity) = no timer, zero interference.
  defp chaos_arm_session_timeout(state, ch) do
    case Smalt.Messaging.Chaos.session_close_bound() do
      ms when is_integer(ms) and ms > 0 ->
        ref = make_ref()
        Process.send_after(self(), {:sb_chaos_session_timeout, ch, ref}, ms)
        put_session(state, ch, Map.put(get_session(state, ch), :chaos_ref, ref))

      _ ->
        state
    end
  end

  # ===========================================================================
  # flow
  # ===========================================================================

  # KD-COVERS: KD-133 — this handler treats flow fields as a DECODED MAP
  # (order-independent), and FrameCodec's flow field list is AMQP-spec-ordered
  # on emit; spec-ordered client flows witnessed granting credit
  # (verification/ts/fix4-raw-wire.exs + fix4.probe.cjs L3, receipt
  # docs/jira/v26.10.20/receipts/fix4-amqp-witness.md).
  def handle_flow(perf, ch, state) do
    # AMQP 1.0 §2.7.4: an inbound :flow performative carries an ABSOLUTE
    # link-credit snapshot, not a delta. rhea (link.js on_flow) computes
    # `credit = flow.delivery_count + flow.link_credit - this.delivery_count`;
    # this link state does not track a sent delivery counter, so the
    # delivery_count terms cancel to 0 and the granted credit is the flow's
    # link_credit value directly (see Link.bump_credit/4 — that helper stays
    # for our OWN outbound decrements, which remain relative by spec).
    # Clamped so a single flow can't request 2^62.
    credit = (perf.link_credit && min(perf.link_credit, @max_link_credit)) || 0

    if chaos_starved?(state, ch, perf.handle, credit) do
      # T-12 (b): the credit grant is WITHHELD while the starve flag is
      # armed — deliveries stall until the flag clears on a re-boot. Credit
      # already outstanding still drains (the stall is on NEW grants).
      Delivery.deliver_available(state)
    else
      state =
        case perf.handle do
          nil -> Link.add_credit(state, credit, ch)
          handle -> Link.set_credit(state, ch, handle, credit)
        end

      Delivery.deliver_available(state)
    end
  end

  # T-12 (b) :sb_chaos_starve_credits / :eh_chaos_starve_credits — namespace
  # resolved from the targeted link's kind (a session-level flow, handle
  # nil, only ever grants queue links -> :sb). Emits typed telemetry per
  # withheld grant. Flags off = the grant proceeds byte-identically.
  # Placement note (L9): lives AFTER handle_flow/3 in the original file so
  # the clause grouping discipline stays intact.
  defp chaos_starved?(state, ch, handle, credit) do
    ns =
      case handle && Link.link_by_handle(state, ch, handle) do
        %{kind: :eventhubs} -> :eh
        _ -> :sb
      end

    if Smalt.Messaging.Chaos.starve?(ns) do
      Smalt.Messaging.Chaos.emit(:credit_starved, %{withheld_credit: credit}, %{
        namespace: ns,
        channel: ch,
        handle: handle
      })

      true
    else
      false
    end
  end

  # ===========================================================================
  # end / close
  # ===========================================================================

  def handle_end(_perf, ch, state) do
    # Session end is NOT a connection close (census wire finding): closing the
    # TCP socket here killed the SDK's whole connection after its first send
    # (core-amqp closes the session after a sender close) and every later
    # probe starved silently. Ack the end, drop this session's state, keep the
    # connection alive.
    Smalt.Amqp.Connection.send_frame(state, ch, {:end, %{error: nil}})

    # Drop only the ended channel's links; other sessions on the same
    # connection keep theirs (the SDK keeps the $cbs session open while
    # closing the send session).
    remaining = Map.reject(state.links, fn {_h, l} -> l.channel == ch end)

    # GAP-A2-02: release epoch registrations held by this session's links.
    state.links
    |> Map.filter(fn {_h, l} -> l.channel == ch end)
    |> Enum.each(fn {_k, l} -> Link.eh_epoch_release(l) end)

    # SHIM-COURT: retire this session's in-flight outbound deliveries so a
    # re-begin (next_out restarts at 0) cannot collide delivery-ids and let
    # the disposition handler settle a stale message.
    outbound = Map.reject(state.outbound_deliveries, fn {_id, d} -> d[:channel] == ch end)

    case state.session do
      %{channel: ^ch} ->
        %{
          state
          | session: nil,
            links: remaining,
            sessions: Map.delete(state.sessions || %{}, ch),
            outbound_deliveries: outbound
        }

      _ ->
        %{
          state
          | links: remaining,
            sessions: Map.delete(state.sessions || %{}, ch),
            outbound_deliveries: outbound
        }
    end
  end

  def handle_close(_perf, ch, state) do
    Smalt.Amqp.Connection.send_frame(state, ch, {:close, %{error: nil}})
    %{state | halted: true}
  end

  # ===========================================================================
  # Session map helpers
  # ===========================================================================

  # Per-session (per-channel) transfer-id state. rhea validates each session's
  # incoming transfer ids as a strict run; ids from one global counter produce
  # gaps on any multi-session connection and the client tears the connection
  # down ("frame sequence error").
  def get_session(state, channel),
    do: Map.get(state.sessions || %{}, channel, %{next_out: 0, next_in: 0})

  def put_session(state, channel, sess),
    do: %{state | sessions: Map.put(state.sessions || %{}, channel, sess)}

  # ===========================================================================
  # outbound flow frame
  # ===========================================================================

  def send_flow(state, channel, extra) do
    sess = get_session(state, channel)

    fields =
      Map.merge(
        %{
          next_incoming_id: Map.get(sess, :next_in, 0),
          incoming_window: 10_000,
          next_outgoing_id: sess.next_out,
          outgoing_window: 10_000
        },
        extra
      )

    Smalt.Amqp.Connection.send_frame(state, channel, {:flow, fields})
  end
end
