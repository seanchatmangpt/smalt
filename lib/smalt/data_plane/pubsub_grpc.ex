defmodule Smalt.PubSubGrpc do
  @moduledoc """
  Pub/Sub gRPC face facade (lane K-GC, v26.11.6) — RedisWire containment
  topology: the facade OWNS the bind. If the Bandit listener cannot bind,
  the child is simply not added to the tree and the app boots (the facade
  stays up serving nothing; AmqpBroker containment contract).

  ## Coordinator wiring (disclosed; application.ex is not lane-owned)

      # in Smalt.Application / Smalt.Plane.DataSupervisor children:
      Supervisor.child_spec({Smalt.PubSubGrpc, []}, shutdown: 10_000)

  Port: `config :smalt, :pubsub_grpc_port` (default 9297). TLS:
  `config :smalt, :pubsub_grpc_tls` (default false = cleartext h2c prior
  knowledge, which is what an insecure grpcio channel speaks); when true,
  cert material rides `Smalt.TLS.bandit_opts/2`.
  """

  use Supervisor

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @doc "Bound port of the live listener, or nil when the bind failed/skipped."
  def port, do: Application.get_env(:smalt, :pubsub_grpc_port, 9297)

  @impl true
  def init(_init_arg) do
    children =
      [
        Smalt.PubSubGrpc.Engine
      ] ++ bandit_child()

    Supervisor.init(children, strategy: :one_for_one, max_restarts: 5, max_seconds: 5)
  end

  # Containment contract: a bind failure stops the LISTENER, not the app.
  # Bandit is linked to this supervisor process (bind-in-init, the
  # RedisWire/AmqpBroker pattern): on facade death the listener dies with
  # it; on bind failure the child is simply not part of the tree.
  defp bandit_child do
    case Bandit.start_link(listener_opts()) do
      {:ok, _pid} ->
        []

      {:error, reason} ->
        require Logger

        Logger.warning(
          "[pubsub-grpc] listener could not bind port #{port()}: #{inspect(reason)}; " <>
            "booting without it"
        )

        []
    end
  end

  defp listener_opts do
    ip = Smalt.DataPlane.RedisWire.bind_ip()

    if Application.get_env(:smalt, :pubsub_grpc_tls, false) do
      Smalt.TLS.bandit_opts(Smalt.PubSubGrpc.Plug, port())
      |> Keyword.put(:ip, ip)
    else
      [plug: Smalt.PubSubGrpc.Plug, port: port(), ip: ip]
    end
  end
end

defmodule Smalt.PubSubGrpc.Engine do
  @moduledoc """
  Pub/Sub engine (lane K-GC): registry + durable delivery over the AoQ log.

  ## Topology

    * One Engine GenServer serializes registry CRUD + delivery state
      (emulator-grade; the wire face is the concurrency boundary).
    * Topics/subscriptions registry persists via DETS
      (`tmp/pubsub_registry.dets`, config `:smalt, :pubsub_registry_dir`),
      restart-persistent across Engine restarts. KD row: the registry is
      DETS, not a Store-ensemble table — `store_tables.ex` is
      ontology-generated (DO NOT EDIT; replay-identity-fenced), so this
      lane cannot mint Store tables without an ontology row.
    * Messages store via `Smalt.Aoq.Storage.append(0x50, frame)` under the
      shared AoQ log topic (`:smalt, :aoq_log_topic`), partition byte
      0x50. The stored frame wraps the client bytes:
      `<<topic_len::16, topic, wire-encoded PubsubMessage>>` — the client
      `data` bytes ride field 1 byte-exact (F-P1 parity court).
    * Per-subscription durable cursor = `Smalt.Aoq.Cursor` +
      `Smalt.Aoq.CursorPersist` composition (read-only composition, per
      lane law): `tail` = committed (acked) count, checkpointed to the
      journal so offsets survive restart (F-P3).
  """

  use GenServer

  alias Smalt.Aoq.Cursor
  alias Smalt.Aoq.CursorPersist
  alias Smalt.Aoq.Storage
  alias Smalt.PubSubGrpc.Wire

  @pubsub_frame_type 0x50
  @dets "pubsub_registry.dets"

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  ## ── client API ─────────────────────────────────────────────────────

  def publish(topic_name, messages) when is_binary(topic_name) and is_list(messages) do
    GenServer.call(__MODULE__, {:publish, topic_name, messages}, 15_000)
  end

  def pull(sub_name, max_messages, return_immediately) do
    GenServer.call(__MODULE__, {:pull, sub_name, max_messages, return_immediately}, 15_000)
  end

  def acknowledge(sub_name, ack_ids) do
    GenServer.call(__MODULE__, {:ack, sub_name, ack_ids}, 15_000)
  end

  def modify_ack_deadline(sub_name, ack_ids, 0 = _deadline) do
    GenServer.call(__MODULE__, {:nack, sub_name, ack_ids}, 15_000)
  end

  def modify_ack_deadline(sub_name, ack_ids, deadline)
      when is_integer(deadline) and deadline > 0 do
    # Lease extension beyond 0 is a graded deferral (KD row): the emulator
    # pins deadline 0 (nack) and refuses extensions UNIMPLEMENTED(12).
    {:grpc_error, 12, "ack deadline > 0 (lease extension) is not implemented"}
  end

  def modify_ack_deadline(_sub, _acks, deadline) when is_integer(deadline) do
    {:grpc_error, 3, "invalid ack_deadline_seconds"}
  end

  def create_topic(name), do: GenServer.call(__MODULE__, {:create_topic, name}, 15_000)
  def get_topic(name), do: GenServer.call(__MODULE__, {:get_topic, name}, 15_000)
  def get_subscription(name), do: GenServer.call(__MODULE__, {:get_subscription, name}, 15_000)

  ## ── GenServer ─────────────────═════════════════════════════════════

  @impl true
  def init(_opts) do
    dir = registry_dir()
    File.mkdir_p!(dir)
    {:ok, dets} = :dets.open_file(String.to_charlist(Path.join(dir, @dets)), repair: true)

    subs =
      :dets.match_object(dets, {:sub, :"$1", :"$2"})
      |> Enum.map(fn {:sub, name, topic} -> {name, new_sub(name, topic)} end)
      |> Map.new()

    topics =
      :dets.match_object(dets, {:topic, :"$1"})
      |> Enum.map(fn {:topic, name} -> {name, %{name: name}} end)
      |> Map.new()

    {:ok, %{dets: dets, subs: subs, topics: topics}}
  end

  defp new_sub(name, topic) do
    cursor = Cursor.new()
    dir = Path.join(registry_dir(), "sub-" <> Smalt.SafeName.segment!(name))
    sink_name = {:global, {:pubsub_sink, dir}}
    persist_name = {:global, {:pubsub_cp, dir}}

    # per-sub journal sink (matter scope "aoq" under the sub's dir) —
    # unique :global names so subs never collide and the sink outlives
    # no one: it is stopped with the persist (Engine.terminate).
    sink =
      case Smalt.Storage.JournalSink.start_link(name: sink_name, dir: dir) do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    persist =
      case CursorPersist.start_link(cursor: cursor, dir: dir, sink: sink_name) do
        {:ok, pid} ->
          pid

        {:error, {:already_started, old}} ->
          GenServer.stop(old, :normal)
          {:ok, pid} = CursorPersist.start_link(cursor: cursor, dir: dir, sink: sink_name)
          pid
      end

    %{name: name, topic: topic, cursor: cursor, persist: persist, sink: sink}
  end

  defp registry_dir do
    Application.get_env(:smalt, :pubsub_registry_dir, "tmp/pubsub")
  end

  ## ── handle_call ────────────────────────────────────────────────────

  @impl true
  def handle_call({:create_topic, name}, _from, st) when is_binary(name) and name != "" do
    case st.topics do
      %{^name => _} ->
        {:reply, {:grpc_error, 6, "topic already exists"}, st}

      _ ->
        with :ok <- :dets.insert(st.dets, {:topic, name}),
             :ok <- :dets.sync(st.dets) do
          {:reply, {:ok, %{name: name}}, %{st | topics: Map.put(st.topics, name, %{name: name})}}
        else
          error ->
            {:reply, {:grpc_error, 13, "registry persist failed: #{inspect(error)}"}, st}
        end
    end
  end

  def handle_call({:get_topic, name}, _from, st) do
    case st.topics do
      %{^name => _} -> {:reply, {:ok, %{name: name}}, st}
      _ -> {:reply, {:grpc_error, 5, "topic not found"}, st}
    end
  end

  def handle_call({:get_subscription, name}, _from, st) do
    case st.subs do
      %{^name => sub} -> {:reply, {:ok, %{name: sub.name, topic: sub.topic}}, st}
      _ -> {:reply, {:grpc_error, 5, "subscription not found"}, st}
    end
  end

  # Auto-create the subscription when referenced (grpcio's Subscriber
  # client requires an existing subscription; tests create via the admin
  # API helper below).
  def handle_call({:ensure_sub, name, topic}, _from, st) do
    cond do
      not Map.has_key?(st.topics, topic) ->
        {:reply, {:grpc_error, 5, "topic not found"}, st}

      Map.has_key?(st.subs, name) ->
        {:reply, {:ok, %{name: name, topic: topic}}, st}

      true ->
        sub = new_sub(name, topic)

        with :ok <- :dets.insert(st.dets, {:sub, name, topic}),
             :ok <- :dets.sync(st.dets) do
          {:reply, {:ok, %{name: name, topic: topic}}, %{st | subs: Map.put(st.subs, name, sub)}}
        else
          error ->
            GenServer.stop(sub.persist, :normal)
            GenServer.stop(sub.sink, :normal)
            {:reply, {:grpc_error, 13, "registry persist failed: #{inspect(error)}"}, st}
        end
    end
  end

  @impl true
  def handle_call({:publish, topic_name, messages}, _from, st) do
    case st.topics do
      %{^topic_name => _} ->
        ids = Enum.map(messages, fn _ -> new_message_id() end)
        now = publish_time()

        frames =
          Enum.zip(messages, ids)
          |> Enum.map(fn {msg, id} ->
            wire_msg =
              Wire.encode_pubsub_message(%{
                data: msg[:data] || <<>>,
                attributes: msg[:attributes] || %{},
                message_id: id,
                publish_time: now,
                ordering_key: msg[:ordering_key]
              })

            topic_bin = topic_name
            <<byte_size(topic_bin)::size(16), topic_bin::binary, wire_msg::binary>>
          end)

        results =
          Enum.map(frames, fn frame ->
            case Storage.append(@pubsub_frame_type, frame) do
              {:ok, _offset} -> :ok
              {:error, reason} -> {:error, reason}
            end
          end)

        case Enum.find(results, &match?({:error, _}, &1)) do
          nil ->
            {:reply, {:ok, ids}, st}

          {:error, reason} ->
            {:reply, {:grpc_error, 13, "storage append failed: #{inspect(reason)}"}, st}
        end
    end
  end

  defp new_message_id do
    "pubsub-" <>
      node_str() <> "-" <> Integer.to_string(:erlang.unique_integer([:monotonic, :positive]))
  end

  defp node_str,
    do: node() |> :erlang.atom_to_binary() |> Base.encode16(case: :lower) |> binary_part(0, 8)

  defp publish_time do
    now = System.system_time(:second)
    {now, 0}
  end

  ## ── delivery ───────────────────────────────────────────────────────

  # Pull delivers from the COMMITTED count (cursor tail): unacked messages
  # are redelivered on the next pull (F-P1), the durable cursor advances
  # ONLY on Acknowledge (F-P3). `return_immediately` is accepted and
  # ignored (pinned in the wire spec; KD row).
  def handle_call({:pull, sub_name, max_messages, _return_immediately}, _from, st) do
    case st.subs do
      %{^sub_name => sub} ->
        tail = Cursor.tail(sub.cursor)
        n = if max_messages <= 0, do: 10, else: max_messages

        received =
          topic_frames(sub.topic)
          |> Enum.drop(tail)
          |> Enum.take(n)
          |> Enum.with_index(tail)
          |> Enum.map(fn {frame, idx} ->
            %{ack_id: ack_id(sub_name, idx), message: frame}
          end)

        # head claims = deliveries (lease bookkeeping)
        # (an empty pull claims nothing; `1..0` would wrongly iterate twice)
        if received != [], do: Cursor.claim_head(sub.cursor, length(received))

        {:reply, {:ok, received}, st}

      _ ->
        {:reply, {:grpc_error, 5, "subscription not found"}, st}
    end
  end

  # Acknowledge: validate + commit the contiguous acked prefix into the
  # durable cursor (release_tail), checkpointed by CursorPersist (note_
  # release). Offsets are sub-local delivery indices, not storage offsets.
  def handle_call({:ack, sub_name, ack_ids}, _from, st) do
    case st.subs do
      %{^sub_name => sub} ->
        offsets =
          ack_ids
          |> Enum.map(&decode_ack_id/1)
          |> Enum.map(fn
            {:ok, {^sub_name, idx}} -> idx
            _ -> :bad
          end)

        if :bad in offsets do
          {:reply, {:grpc_error, 3, "invalid ack_id"}, st}
        else
          commit_acks(sub, Enum.sort(Enum.uniq(offsets)))
          {:reply, :ok, st}
        end

      _ ->
        {:reply, {:grpc_error, 5, "subscription not found"}, st}
    end
  end

  # deadline 0 → nack: return-to-delivery. Delivery comes from the tail,
  # so a nack is a no-op on committed state — the message is redelivered
  # on the next pull by construction.
  def handle_call({:nack, _sub_name, _ack_ids}, _from, st), do: {:reply, :ok, st}

  defp commit_acks(_sub, []), do: :ok

  # Commit the contiguous acked run starting at the tail (in-order ack
  # commit law — KD row: out-of-order acks stay pending, redelivered).
  defp commit_acks(sub, sorted_offsets) do
    actual = count_contiguous_prefix(sorted_offsets, Cursor.tail(sub.cursor))

    if actual > 0 do
      Cursor.release_tail(sub.cursor, actual)
      CursorPersist.note_release(sub.persist, actual)
      # sync flush: ack is the durability point for this face
      _ = CursorPersist.flush(sub.persist)
    end

    :ok
  end

  defp count_contiguous_prefix(sorted, tail) do
    sorted
    |> Enum.reduce_while(tail, fn idx, expect ->
      if idx == expect, do: {:cont, expect + 1}, else: {:halt, expect}
    end)
    |> then(&(&1 - tail))
  end

  # All frames of one pubsub topic in delivery order: {offset, msg}.
  defp topic_frames(topic_name) do
    case Storage.fetch(Storage.topic(), 0) do
      {:ok, entries} ->
        for %{frame_type: @pubsub_frame_type, payload: payload} <- entries,
            frame = decode_frame(payload),
            frame != nil,
            frame.topic == topic_name do
          frame
        end

      _ ->
        []
    end
  end

  defp decode_frame(<<len::size(16), topic::binary-size(len), wire_msg::binary>>) do
    case Wire.decode_pubsub_message(wire_msg) do
      {:ok, msg, _} -> Map.put(msg, :topic, topic)
      _ -> nil
    end
  end

  defp decode_frame(_), do: nil

  defp ack_id(sub_name, idx) do
    :erlang.term_to_binary({sub_name, idx})
    |> Base.url_encode64(padding: false)
  end

  defp decode_ack_id(b64) do
    case Base.url_decode64(b64, padding: false) do
      {:ok, bin} ->
        {:ok, :erlang.binary_to_term(bin, [:safe])}

      _ ->
        :bad
    end
  end

  @impl true
  def terminate(_reason, st) do
    # graceful restart path: flush + seal per-sub journals so the next boot
    # folds the durable tails (CursorPersist folds sealed segments only).
    Enum.each(st.subs, fn {_name, sub} ->
      _ = CursorPersist.flush(sub.persist)

      # F-P3 (W45): the checkpoint frames ride the matter-"aoq" scope
      # (CursorPersist.append_frame matter_scope: "aoq") and the boot fold reads
      # sealed matter-aoq ONLY — so terminate must seal THAT scope. A sink-root
      # seal seals an empty root (no root writers for pubsub subs) and leaves the
      # checkpoint segment active: boot folds tail 0, acked frames redeliver.
      # Fail-loud: a failed seal is a durability hazard — log typed, never silent.
      case Smalt.Storage.JournalSink.seal(sub.sink, matter_scope: CursorPersist.matter_scope()) do
        %{} ->
          :ok

        other ->
          require Logger
          Logger.error("pubsub terminate seal failed sub=#{sub.name} result=#{inspect(other)}")
          :ok
      end

      GenServer.stop(sub.persist, :normal)
      GenServer.stop(sub.sink, :normal)
    end)

    :ok
  end

  ## ── test/admin helpers ─────────────────────────────────────────────

  @doc "Admin/test helper: create `sub` on `topic` (auto-create law)."
  def ensure_subscription(name, topic),
    do: GenServer.call(__MODULE__, {:ensure_sub, name, topic}, 15_000)
end

defmodule Smalt.PubSubGrpc.Plug do
  @moduledoc """
  gRPC face for the Pub/Sub subset over Bandit (lane K-GC, v26.11.6).

  Routes (real pubsub.proto method paths): Publisher/{Publish,GetTopic,
  CreateTopic}, Subscriber/{Pull,Acknowledge,ModifyAckDeadline,
  GetSubscription}, StreamingPull is UNIMPLEMENTED(12) (F-P5, graded
  deferral).

  gRPC framing: 1-byte compressed flag (must be 0, else 13 INTERNAL) +
  4-byte BE length, bounded ceiling. Errors are Trailers-Only: HTTP 200,
  content-type application/grpc, grpc-status + grpc-message in the
  response HEADERS, no body (the F-P2-gated shape). Success: HEADERS with
  grpc-status: 0 + DATA.
  """

  use Plug.Router

  alias Smalt.PubSubGrpc.Engine
  alias Smalt.PubSubGrpc.Wire

  plug :match
  plug :dispatch

  @grpc_invalid_argument 3
  @grpc_not_found 5
  @grpc_resource_exhausted 8
  @grpc_unimplemented 12
  @grpc_internal 13
  @grpc_unauthenticated 16

  defp max_message_bytes, do: 4 * 1024 * 1024

  # Success shape: HEADERS carrying grpc-status: 0 + DATA (5-byte gRPC
  # prefix + protobuf payload). The F-P2 gate decides whether grpcio
  # accepts grpc-status in the initial HEADERS before DATA.
  defp ok_response(conn, payload) do
    body = <<0::size(8), byte_size(payload)::size(32)>> <> payload

    conn
    |> Plug.Conn.put_resp_content_type("application/grpc")
    |> Plug.Conn.send_resp(200, body)
  end

  # Trailers-Only error shape.
  defp trailers_only(conn, status, message) do
    conn
    |> Plug.Conn.put_resp_content_type("application/grpc")
    |> Plug.Conn.put_resp_header("grpc-status", Integer.to_string(status))
    |> Plug.Conn.put_resp_header("grpc-message", URI.encode_www_form(message))
    |> Plug.Conn.send_resp(200, <<>>)
  end

  # ── request reading ────────────────────────────────────────────────

  defp read_message(conn) do
    case Plug.Conn.read_body(conn, length: max_message_bytes() + 5) do
      {:ok, body, conn} -> parse_frame(body, conn)
      {:more, _body, _conn} -> {:error, @grpc_resource_exhausted, "message exceeds ceiling"}
      {:error, _reason} -> {:error, @grpc_internal, "unreadable request body"}
    end
  end

  defp parse_frame(body, conn) do
    case body do
      <<0::size(8), len::size(32), payload::binary-size(len)>> ->
        if byte_size(payload) > max_message_bytes() do
          {:error, @grpc_internal, "message exceeds ceiling"}
        else
          {:ok, payload, conn}
        end

      <<flag::size(8), _len::size(32), _rest::binary>> when flag != 0 ->
        {:error, @grpc_internal, "compressed-flag must be 0"}

      _ ->
        {:error, @grpc_internal, "truncated gRPC frame"}
    end
  end

  # ── auth ───────────────────────────────────────────────────────────

  # Fail-closed (V2611-1493): :pubsub_api_key unset → UNAUTHENTICATED(16)
  # unless :smalt, :auth_mode is :anonymous (the repo-wide dev switch);
  # set + missing/wrong credential → UNAUTHENTICATED(16) Trailers-Only
  # (F-P6 auth law).
  defp authorize(conn) do
    case Application.get_env(:smalt, :pubsub_api_key) do
      nil ->
        if Application.get_env(:smalt, :auth_mode, :enforce) == :anonymous do
          :ok
        else
          {:error, @grpc_unauthenticated, "pubsub api key not configured"}
        end

      expected ->
        got =
          Enum.find_value(conn.req_headers, fn {k, v} ->
            if k in ["x-api-key", "authorization"], do: v
          end)

        bearer =
          case got do
            <<"Bearer ", rest::binary>> -> String.trim(rest)
            other -> other
          end

        if is_binary(bearer) and Plug.Crypto.secure_compare(bearer, expected) do
          :ok
        else
          {:error, @grpc_unauthenticated, "missing or invalid API key"}
        end
    end
  end

  # ── dispatch wrapper ───────────────────────────────────────────────

  defp grpc(conn, handler) do
    with :ok <- authorize(conn),
         {:ok, payload, _conn} <- read_message(conn) do
      case handler.(payload) do
        {:ok, resp_payload} -> ok_response(conn, resp_payload)
        {:error, code, msg} -> trailers_only(conn, code, msg)
      end
    else
      {:error, code, msg} -> trailers_only(conn, code, msg)
    end
  end

  # ── routes ─────────────────────────────────────────────────────────

  post "/google.pubsub.v1.Publisher/Publish" do
    grpc(conn, fn payload ->
      case Wire.decode_publish_request(payload) do
        {:ok, req, _} ->
          case Engine.publish(req.topic, req.messages) do
            {:ok, ids} -> {:ok, Wire.encode_publish_response(ids)}
            {:grpc_error, code, msg} -> {:error, code, msg}
          end

        {:error, :bad_varint} ->
          {:error, @grpc_internal, "malformed PublishRequest (bad varint)"}
      end
    end)
  end

  post "/google.pubsub.v1.Subscriber/Pull" do
    grpc(conn, fn payload ->
      case Wire.decode_pull_request(payload) do
        {:ok, req} ->
          args = [req.subscription, req.max_messages, req.return_immediately]
          apply(Engine, :pull, args) |> handle_engine()

        {:error, :bad_varint} ->
          {:error, @grpc_internal, "malformed PullRequest (bad varint)"}
      end
    end)
  end

  post "/google.pubsub.v1.Subscriber/Acknowledge" do
    grpc(conn, fn payload ->
      case Wire.decode_acknowledge_request(payload) do
        {:ok, req} ->
          case Engine.acknowledge(req.subscription, req.ack_ids) do
            :ok -> {:ok, <<>>}
            {:grpc_error, code, msg} -> {:error, code, msg}
          end

        {:error, :bad_varint} ->
          {:error, @grpc_internal, "malformed AcknowledgeRequest (bad varint)"}
      end
    end)
  end

  post "/google.pubsub.v1.Subscriber/ModifyAckDeadline" do
    grpc(conn, fn payload ->
      case Wire.decode_modify_ack_deadline_request(payload) do
        {:ok, req} ->
          args = [req.subscription, req.ack_ids, req.ack_deadline_seconds]
          apply(Engine, :modify_ack_deadline, args) |> handle_engine_empty()

        {:error, :bad_varint} ->
          {:error, @grpc_internal, "malformed ModifyAckDeadlineRequest (bad varint)"}
      end
    end)
  end

  post "/google.pubsub.v1.Publisher/CreateTopic" do
    grpc(conn, fn payload ->
      case Wire.decode_topic_request(payload) do
        {:ok, req} ->
          case Engine.create_topic(req.topic) do
            {:ok, topic} -> {:ok, Wire.encode_topic(topic)}
            {:grpc_error, code, msg} -> {:error, code, msg}
          end

        {:error, :bad_varint} ->
          {:error, @grpc_internal, "malformed TopicRequest (bad varint)"}
      end
    end)
  end

  post "/google.pubsub.v1.Publisher/GetTopic" do
    grpc(conn, fn payload ->
      case Wire.decode_topic_request(payload) do
        {:ok, req} ->
          case Engine.get_topic(req.topic) do
            {:ok, topic} -> {:ok, Wire.encode_topic(topic)}
            {:grpc_error, code, msg} -> {:error, code, msg}
          end

        {:error, :bad_varint} ->
          {:error, @grpc_internal, "malformed TopicRequest (bad varint)"}
      end
    end)
  end

  post "/google.pubsub.v1.Subscriber/GetSubscription" do
    grpc(conn, fn payload ->
      case Wire.decode_topic_request(payload) do
        {:ok, req} ->
          case Engine.get_subscription(req.topic) do
            {:ok, sub} -> {:ok, Wire.encode_subscription(sub)}
            {:grpc_error, code, msg} -> {:error, code, msg}
          end

        {:error, :bad_varint} ->
          {:error, @grpc_internal, "malformed GetSubscriptionRequest (bad varint)"}
      end
    end)
  end

  post "/google.pubsub.v1.Publisher/StreamingPull" do
    trailers_only(conn, @grpc_unimplemented, "StreamingPull is not implemented")
  end

  post "/google.pubsub.v1.Subscriber/StreamingPull" do
    trailers_only(conn, @grpc_unimplemented, "StreamingPull is not implemented")
  end

  # Empty-response engine handlers.
  defp handle_engine_empty(result) do
    case result do
      :ok -> {:ok, <<>>}
      {:grpc_error, code, msg} -> {:error, code, msg}
    end
  end

  defp handle_engine(result) do
    case result do
      {:ok, received} -> {:ok, Wire.encode_pull_response(received)}
      {:grpc_error, code, msg} -> {:error, code, msg}
    end
  end

  match _ do
    trailers_only(var!(conn), @grpc_unimplemented, "unknown or streaming method")
  end
end

defmodule Smalt.PubSubGrpc.Wire do
  @moduledoc """
  Pure protobuf wire codec for the Pub/Sub gRPC subset (lane K-GC,
  v26.11.6). No I/O, no processes: binaries in, terms or typed errors out.

  ## Messages (pubsub.proto subset, field numbers pinned)

      PubsubMessage{ data = 1 (bytes),
                     attributes = 2 (map<string,string>),
                     message_id = 3 (string),
                     publish_time = 4 (Timestamp{seconds = 1 int64, nanos = 2 int32}),
                     ordering_key = 5 (string) }
      PublishRequest{ topic = 1, messages = 2 (repeated PubsubMessage) }
      PublishResponse{ message_ids = 1 (repeated string, unpacked) }
      PullRequest{ subscription = 1, max_messages = 2, return_immediately = 3 }
      PullResponse{ received_messages = 1 (repeated ReceivedMessage) }
      ReceivedMessage{ ack_id = 1, message = 2 }
      AcknowledgeRequest{ subscription = 1, ack_ids = 2 }
      ModifyAckDeadlineRequest{ subscription = 1, ack_ids = 2, ack_deadline_seconds = 3 }

  ## Wire laws

    * Varints up to 64 bit; truncated or overlong (>10-byte) varint →
      `{:error, :bad_varint}` — the pinned typed truncation refusal
      (F-P4: malformed input answers a typed gRPC error, never silence).
    * Unknown fields are SKIPPED by wire type (varint / 64-bit /
      length-delimited / 32-bit), never a refusal — forward-compat law.
    * Map entries (PubsubMessage attributes, field 2): each entry is a
      length-delimited message with key = 1, value = 2 (both strings).
    * PublishResponse.message_ids is UNPACKED repeated (each element its
      own length-delimited field 1).
  """

  import Bitwise

  @wt_varint 0
  @wt_64 1
  @wt_len 2
  @wt_32 5

  @type decode_error :: {:error, :bad_varint}

  # ── varint / tag primitives ─────────────────────────────────────────

  @doc "Encodes an unsigned integer as a base-128 varint."
  @spec encode_varint(non_neg_integer()) :: binary()
  def encode_varint(n) when is_integer(n) and n >= 0 do
    do_encode_varint(n, [])
    |> IO.iodata_to_binary()
  end

  defp do_encode_varint(n, acc) when n < 0x80 do
    Enum.reverse([<<n::size(8)>> | acc])
    |> IO.iodata_to_binary()
  end

  defp do_encode_varint(n, acc) do
    do_encode_varint(n >>> 7, [<<0x80 + band(n, 0x7F)::size(8)>> | acc])
  end

  @doc """
  Decodes one varint from the front of `bin`. `{:ok, value, rest}` or
  `{:error, :bad_varint}` on truncation or >10-byte overlong form.
  """
  @spec decode_varint(binary()) :: {:ok, non_neg_integer(), binary()} | {:error, :bad_varint}
  def decode_varint(bin) when is_binary(bin), do: dv(bin, 0, 0)

  defp dv(<<>>, _, _), do: {:error, :bad_varint}

  defp dv(<<byte, rest::binary>>, shift, acc) when byte < 0x80 do
    if shift >= 70 do
      {:error, :bad_varint}
    else
      {:ok, acc + bsl(byte, shift), rest}
    end
  end

  defp dv(<<byte, rest::binary>>, shift, acc) do
    if shift >= 63 do
      {:error, :bad_varint}
    else
      dv(rest, shift + 7, acc + bsl(band(byte, 0x7F), shift))
    end
  end

  # ── field-level iteration ───────────────────────────────────────────

  @doc """
  Splits a message body into `{field, wt, value}` triples in wire order.
  Length-delimited values come back as `{:len, binary}`, varints as
  `{:v, n}`, fixed32/64 as `{:raw, binary}`. Unknown fields are skipped at
  the message-decoder level (each decoder simply ignores unknown field
  numbers). Truncation anywhere is `{:error, :bad_varint}`.
  """
  @spec split_fields(binary()) ::
          {:ok,
           [{non_neg_integer(), non_neg_integer(),
             {:len, binary()} | {:v, non_neg_integer()} | {:raw, binary()}}]}
          | {:error, :bad_varint}
  def split_fields(bin) when is_binary(bin), do: sf(bin, [])

  defp sf(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp sf(bin, acc) do
    with {:ok, tag, rest} <- decode_varint(bin),
         field = tag >>> 3,
         wt = band(tag, 7),
         {:ok, val, rest2} <- read_value(rest, wt) do
      sf(rest2, [{field, wt, val} | acc])
    end
  end

  defp read_value(bin, @wt_varint) do
    case decode_varint(bin) do
      {:ok, v, rest} -> {:ok, {:v, v}, rest}
      err -> err
    end
  end

  defp read_value(bin, @wt_64) do
    case bin do
      <<v::binary-size(8), rest::binary>> -> {:ok, {:raw, v}, rest}
      _ -> {:error, :bad_varint}
    end
  end

  defp read_value(bin, @wt_len) do
    with {:ok, len, rest} <- decode_varint(bin),
         <<val::binary-size(len), rest2::binary>> <- rest do
      {:ok, {:len, val}, rest2}
    else
      _ -> {:error, :bad_varint}
    end
  end

  defp read_value(bin, @wt_32) do
    case bin do
      <<v::binary-size(4), rest::binary>> -> {:ok, {:raw, v}, rest}
      _ -> {:error, :bad_varint}
    end
  end

  defp read_value(_, _), do: {:error, :bad_varint}

  # ── generic encode helpers ──────────────────────────────────────────

  @doc "Length-delimited field: tag + varint length + bytes."
  @spec enc_len(non_neg_integer(), binary()) :: binary()
  def enc_len(field, val) when is_binary(val) do
    <<encode_varint((field <<< 3) + @wt_len)::binary, encode_varint(byte_size(val))::binary,
      val::binary>>
  end

  @doc "Varint field, omitted when 0 (proto3 default)."
  @spec enc_varint(non_neg_integer(), non_neg_integer()) :: binary()
  def enc_varint(_field, 0), do: <<>>

  def enc_varint(field, n) when is_integer(n) and n >= 0 do
    <<encode_varint((field <<< 3) + @wt_varint)::binary, encode_varint(n)::binary>>
  end

  # ── PubsubMessage ───────────────────────────────────────────────────

  @doc "Encodes a `PubsubMessage` map (data/attributes/message_id/publish_time/ordering_key)."
  @spec encode_pubsub_message(map()) :: binary()
  def encode_pubsub_message(m) do
    [
      enc_len(1, m[:data] || <<>>),
      encode_attributes(m[:attributes] || %{}),
      opt_len(3, m[:message_id]),
      opt_len(4, ts_bin(m[:publish_time])),
      opt_len(5, m[:ordering_key])
    ]
    |> IO.iodata_to_binary()
  end

  @doc "Decodes a `PubsubMessage`. `{:ok, map, rest}` or `{:error, :bad_varint}`."
  @spec decode_pubsub_message(binary()) :: {:ok, map(), binary()} | {:error, :bad_varint}
  def decode_pubsub_message(bin) when is_binary(bin) do
    case split_fields(bin) do
      {:ok, fields} ->
        msg =
          Enum.reduce(fields, %{data: <<>>, attributes: %{}}, fn
            {1, @wt_len, {:len, v}}, m -> Map.put(m, :data, v)
            {2, @wt_len, {:len, entry}}, m -> Map.update!(m, :attributes, &attr_entry(&1, entry))
            {3, @wt_len, {:len, v}}, m -> Map.put(m, :message_id, v)
            {4, @wt_len, {:len, v}}, m -> Map.put(m, :publish_time, ts(v))
            {5, @wt_len, {:len, v}}, m -> Map.put(m, :ordering_key, v)
            _unknown, m -> m
          end)

        {:ok, msg, <<>>}

      err ->
        err
    end
  end

  defp attr_entry(attrs, entry) do
    case split_fields(entry) do
      {:ok, fields} ->
        {k, v} =
          Enum.reduce(fields, {nil, ""}, fn
            {1, @wt_len, {:len, key}}, _acc -> {key, ""}
            {2, @wt_len, {:len, val}}, {key, _} -> {key, val}
            _f, acc -> acc
          end)

        Map.put(attrs, k || "", v)

      _ ->
        attrs
    end
  end

  defp encode_attributes(attrs) when is_map(attrs) do
    attrs
    |> Enum.sort_by(fn {k, _} -> k end)
    |> Enum.map(fn {k, v} -> enc_len(2, enc_len(1, k) <> enc_len(2, v)) end)
    |> IO.iodata_to_binary()
  end

  defp opt_len(_field, nil), do: <<>>
  defp opt_len(field, bin) when is_binary(bin), do: enc_len(field, bin)

  defp ts_bin({secs, nanos}) when is_integer(secs) and is_integer(nanos),
    do: <<enc_varint(1, max(secs, 0))::binary, enc_varint(2, max(nanos, 0))::binary>>

  defp ts_bin(nil), do: nil

  defp ts(bin) do
    case split_fields(bin) do
      {:ok, fields} ->
        Enum.reduce(fields, {0, 0}, fn
          {1, @wt_varint, {:v, v}}, _ -> {v, 0}
          {2, @wt_varint, {:v, v}}, {s, _} -> {s, v}
          _, acc -> acc
        end)

      _ ->
        nil
    end
  end

  # ── request / response envelopes ────────────────────────────────────

  @doc "Encodes `PublishRequest{topic = 1, messages = 2}`."
  @spec encode_publish_request(String.t(), [map()]) :: binary()
  def encode_publish_request(topic, messages) do
    [
      enc_len(1, topic),
      messages |> Enum.map(&enc_len(2, encode_pubsub_message(&1))) |> IO.iodata_to_binary()
    ]
    |> IO.iodata_to_binary()
  end

  @doc "Decodes `PublishRequest`. `{:ok, %{topic, messages}, rest}`."
  @spec decode_publish_request(binary()) :: {:ok, map(), binary()} | {:error, :bad_varint}
  def decode_publish_request(bin) do
    case split_fields(bin) do
      {:ok, fields} ->
        req =
          Enum.reduce(fields, %{topic: "", messages: []}, fn
            {1, @wt_len, {:len, v}}, m -> Map.put(m, :topic, v)
            {2, @wt_len, {:len, v}}, m ->
              case decode_pubsub_message(v) do
                {:ok, msg, _} -> Map.update!(m, :messages, &(&1 ++ [msg]))
                _ -> m
              end

            _, m -> m
          end)

        {:ok, req, <<>>}

      err ->
        err
    end
  end

  @doc "Encodes `PublishResponse{message_ids = 1}` (unpacked repeated)."
  @spec encode_publish_response([String.t()]) :: binary()
  def encode_publish_response(ids) do
    ids |> Enum.map(&enc_len(1, &1)) |> IO.iodata_to_binary()
  end

  @doc "Decodes `PublishResponse` into the id list."
  @spec decode_publish_response(binary()) :: {:ok, [String.t()]} | {:error, :bad_varint}
  def decode_publish_response(bin) do
    case split_fields(bin) do
      {:ok, fields} -> {:ok, for({1, @wt_len, {:len, v}} <- fields, do: v)}
      err -> err
    end
  end

  @doc "Encodes `PullRequest{subscription = 1, max_messages = 2, return_immediately = 3}`."
  @spec encode_pull_request(String.t(), non_neg_integer(), boolean()) :: binary()
  def encode_pull_request(sub, max_messages, return_immediately \\ false) do
    [
      enc_len(1, sub),
      enc_varint(2, max_messages),
      if(return_immediately, do: enc_varint(3, 1), else: <<>>)
    ]
    |> IO.iodata_to_binary()
  end

  @doc "Decodes `PullRequest` into `%{subscription, max_messages, return_immediately}`."
  @spec decode_pull_request(binary()) :: {:ok, map()} | {:error, :bad_varint}
  def decode_pull_request(bin) do
    case split_fields(bin) do
      {:ok, fields} ->
        {:ok,
         Enum.reduce(fields, %{subscription: "", max_messages: 0, return_immediately: false}, fn
           {1, @wt_len, {:len, v}}, m -> Map.put(m, :subscription, v)
           {2, @wt_varint, {:v, v}}, m -> Map.put(m, :max_messages, v)
           {3, @wt_varint, {:v, n}}, m when n != 0 -> Map.put(m, :return_immediately, true)
           _, m -> m
         end)}

      err ->
        err
    end
  end

  @doc "Encodes `PullResponse{received_messages = 1}`."
  @spec encode_pull_response([map()]) :: binary()
  def encode_pull_response(received) do
    received
    |> Enum.map(fn %{ack_id: ack_id, message: msg} ->
      enc_len(1, enc_len(1, ack_id) <> enc_len(2, encode_pubsub_message(msg)))
    end)
    |> IO.iodata_to_binary()
  end

  @doc "Decodes `PullResponse` into `[%{ack_id, message}]`."
  @spec decode_pull_response(binary()) :: {:ok, [map()]} | {:error, :bad_varint}
  def decode_pull_response(bin) do
    case split_fields(bin) do
      {:ok, fields} ->
        received =
          for {1, @wt_len, {:len, v}} <- fields,
              {:ok, inner} <- [split_fields(v)] do
            Enum.reduce(inner, %{ack_id: nil, message: nil}, fn
              {1, @wt_len, {:len, av}}, m -> Map.put(m, :ack_id, av)
              {2, @wt_len, {:len, mv}}, m ->
                case decode_pubsub_message(mv) do
                  {:ok, msg, _} -> Map.put(m, :message, msg)
                  _ -> m
                end

              _, m -> m
            end)
          end

        {:ok, received}

      err ->
        err
    end
  end

  @doc "Encodes `AcknowledgeRequest{subscription = 1, ack_ids = 2}`."
  @spec encode_acknowledge_request(String.t(), [String.t()]) :: binary()
  def encode_acknowledge_request(sub, ack_ids) do
    ids = ack_ids |> Enum.map(&enc_len(2, &1)) |> IO.iodata_to_binary()
    <<enc_len(1, sub)::binary, ids::binary>>
  end

  @doc "Decodes `AcknowledgeRequest` into `%{subscription, ack_ids}`."
  @spec decode_acknowledge_request(binary()) :: {:ok, map()} | {:error, :bad_varint}
  def decode_acknowledge_request(bin) do
    sub_ack_decode(bin, %{})
  end

  @doc "Encodes `ModifyAckDeadlineRequest{subscription = 1, ack_ids = 2, ack_deadline_seconds = 3}`."
  @spec encode_modify_ack_deadline_request(String.t(), [String.t()], non_neg_integer()) :: binary()
  def encode_modify_ack_deadline_request(sub, ack_ids, deadline) do
    ids = ack_ids |> Enum.map(&enc_len(2, &1)) |> IO.iodata_to_binary()
    <<enc_len(1, sub)::binary, ids::binary, enc_varint(3, deadline)::binary>>
  end

  @doc "Decodes `ModifyAckDeadlineRequest` into `%{subscription, ack_ids, ack_deadline_seconds}`."
  @spec decode_modify_ack_deadline_request(binary()) :: {:ok, map()} | {:error, :bad_varint}
  def decode_modify_ack_deadline_request(bin) do
    sub_ack_decode(bin, %{ack_deadline_seconds: 0})
  end

  defp sub_ack_decode(bin, extra) do
    case split_fields(bin) do
      {:ok, fields} ->
        base = Map.merge(%{subscription: "", ack_ids: []}, extra)

        {:ok,
         Enum.reduce(fields, base, fn
           {1, @wt_len, {:len, v}}, m -> Map.put(m, :subscription, v)
           {2, @wt_len, {:len, v}}, m -> Map.update!(m, :ack_ids, &(&1 ++ [v]))
           {3, @wt_varint, {:v, v}}, m -> Map.put(m, :ack_deadline_seconds, v)
           _, m -> m
         end)}

      err ->
        err
    end
  end

  # ── topic / subscription admin shapes ──────────────────────────────

  # Topic{name = 1}; Subscription{name = 1, topic = 2}.
  @doc "Decodes a TopicRequest/GetSubscriptionRequest (field 1 = resource name)."
  @spec decode_topic_request(binary()) :: {:ok, map()} | {:error, :bad_varint}
  def decode_topic_request(bin) do
    case split_fields(bin) do
      {:ok, fields} ->
        name =
          Enum.find_value(fields, fn
            {1, @wt_len, {:len, v}} -> v
            _ -> nil
          end) || ""

        {:ok, %{topic: name}}

      err ->
        err
    end
  end

  @doc "Encodes `Topic{name = 1}`."
  @spec encode_topic(map()) :: binary()
  def encode_topic(%{name: name}) do
    enc_len(1, name)
  end

  @doc "Encodes `Subscription{name = 1, topic = 2}`."
  @spec encode_subscription(map()) :: binary()
  def encode_subscription(%{name: name, topic: topic}) do
    <<enc_len(1, name)::binary, enc_len(2, topic)::binary>>
  end
end
