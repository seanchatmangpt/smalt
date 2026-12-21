defmodule Smalt.Aoq.TcpListener do
  @moduledoc """
  GAP-02 TCP-443 AoQ v26.12.21 ingress — the Zscaler fallback wire face
  (`transport_kind: tcp443_ws_aoq1`).

  Where it lives and why: the AoQ plane is BEAM-native (`lib/smalt/aoq/`).
  The UDP datagram face is `Smalt.Aoq.Listener`, the QUIC face is
  `Smalt.Aoq.Quic.Listener`; this module is the third face in the same
  family, feeding the SAME unchanged fast path — frames are handed to the
  cfg `:sink` seam (default `Smalt.Aoq.WorkerPool.submit/1`) exactly as the
  UDP listener does. The header-layout codec is untouched: it stays the
  ggen projection `Smalt.Aoq.GeneratedAoqHeaderLayout`
  (packs/aoq-pack/ontology.ttl twin), and decode/admission stay
  `Smalt.Aoq.Frame` / `Smalt.Aoq.Admission` inside the pool.

  Why not posh: the charter (docs/jira/v26.10.31/00-charter.md) keeps posh
  stateless and disposable (SPAF Rule 1) and the smalt core vendor-neutral.
  A TLS terminator owning connection state and feeding the AoQ admission
  path is neither a dialect nor stateless — the PRD's guessed
  `smalt/ingress/` Go package is the wrong layer in this repo.

  Wire contract (per binary WebSocket message): exactly ONE 1,350-byte
  AoQ v26.12.21 frame. Frame boundaries exist at WebSocket-message granularity,
  so the per-frame length law IS enforceable here
  (`Smalt.Aoq.WireLaw.refuse_frame_length/1`); a violating message is
  answered with a typed WS CLOSE and recorded as a refusal.

  TLS: pinned to TLS 1.3 (`versions: [:"tlsv1.3"]`) per the contract
  ("binary WebSocket over TLS 1.3 on TCP 443"). A plaintext client is
  refused at handshake with a typed refusal — there is no plaintext mode.

  Transport-kind law: cfg `:transport_kind` must be in
  `Smalt.Aoq.WireLaw.tcp_ingress_kinds/0`. `:tcp443_ws_aoq1` is fully
  terminated (RFC 6455 opening handshake + binary frames).
  `:tcp443_h2_aoq1` is UNSUPPORTED at this face for now — refusing typed at
  init (`{:unsupported_transport_termination, :tcp443_h2_aoq1}`) rather
  than half-speaking H2: smalt's HTTP stack (Bandit) does not provide an
  H2 duplex stream terminator, and half-implemented H2 would be a silent
  fallback. Anything else refuses `{:banned_transport, kind}`.

  RFC 6455 details implemented for `tcp443_ws_aoq1`:
    * opening handshake — GET with `Upgrade: websocket`,
      `Connection: upgrade`, `Sec-WebSocket-Key`; replies `101` with
      `Sec-WebSocket-Accept` (SHA-1 of key + RFC 6455 GUID, base64).
      Anything else refuses `{:bad_ws_handshake, reason}`.
    * client frames MUST be masked (`{:unmasked_client_frame}` refusal,
      RFC 6455 §5.3), opcode `0x2` binary only (`{:banned_ws_opcode, op}`
      for text/control-misuse), no fragmentation (`{:fragmented_ws_frame}`),
      one frame per message with payload exactly 1,350 B.
    * `ping` (0x9) is answered with `pong`; `close` (0x8) ends the
      connection cleanly; control-frame payloads over 125 B refuse
      (`{:oversized_control_frame}`, RFC 6455 §5.5).

  Crash law: mirrors `Smalt.Aoq.Quic.Listener` — trap_exit GenServer, bind
  on `{:continue, :bind}`, a refused bind retries on a bounded
  `Process.send_after` schedule (SLEEP-CLASS: SCHEDULING — the runtime owns
  the wait; readiness is the `:ready` state, never a clock), acceptor and
  per-connection tasks are linked, and an idle deadline lapsed in the
  accept loop exits `:shutdown` so the owning supervisor restarts the face.
  No `Process.sleep` anywhere (no-sleep doctrine).

  Config gate (mirrors `config :smalt, :aoq_quic_listener` in
  application.ex — default OFF, byte-identical boot for every existing
  surface):

      config :smalt, :aoq_tcp_listener,
        port: 9443,                # required; 0 = ephemeral (test contract)
        cert_der: <<>>,            # required DER leaf (Smalt.Aoq.Quic.Certs.pem_to_der!)
        key_der: <<>>,             # required DER key
        transport_kind: :tcp443_ws_aoq1,
        sink: &Smalt.Aoq.WorkerPool.submit/1,
        idle_timeout_ms: 30_000

  Port law: NO default port. Ports 9443/9444/8443/9545 are owned by other
  planes; binding them here must be an explicit operator decision, so the
  option is fetched with `Keyword.fetch!` and a missing port refuses at
  init.
  """

  use GenServer
  require Logger

  alias Smalt.Aoq.WireLaw

  @guid "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
  @bind_retry_ms 50
  @accept_step_ms 100
  @default_max_sessions 256
  @ws_continuation 0x0
  @ws_text 0x1
  @ws_binary 0x2
  @ws_close 0x8
  @ws_ping 0x9
  @ws_pong 0xA
  @close_protocol_error 1002
  @close_unsupported_data 1003
  @max_control_payload 125

  @type status :: :ready | :binding | :refused

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      shutdown: 5_000,
      type: :worker
    }
  end

  @doc "Returns `:ready` once the TLS listener is bound, `:binding` while retrying."
  @spec status(GenServer.server()) :: status()
  def status(server \\ __MODULE__), do: GenServer.call(server, :status)

  @doc "The bound local port (nil before bind, integer in 1..65_535 after)."
  @spec local_port(GenServer.server()) :: :inet.port_number() | nil
  def local_port(server \\ __MODULE__), do: GenServer.call(server, :local_port)

  @doc """
  Typed refusal of the FACE process (bind or accept-loop failure), `nil`
  while live. Per-connection refusals (bad handshake, bad frame length,
  banned opcode) are logged with `:logger.warning` and answered on the wire
  with a typed WS CLOSE; they do not kill the face.
  """
  @spec refusal(GenServer.server()) :: {:transport_refusal, term} | nil
  def refusal(server \\ __MODULE__), do: GenServer.call(server, :refusal)

  @doc "Stop the listener."
  @spec stop(GenServer.server()) :: :ok
  def stop(server \\ __MODULE__), do: GenServer.stop(server)

  ##
  # GenServer

  @impl true
  def init(opts) do
    kind = Keyword.get(opts, :transport_kind, :tcp443_ws_aoq1)

    cond do
      WireLaw.refuse_transport(kind) != :ok ->
        # {:error, reason} from init/1 comes back from start_link/1 as {:error, reason};
        # {:stop, reason} would instead exit the linked caller that is not trapping exits.
        {:error, {:banned_transport, kind}}

      kind == :tcp443_h2_aoq1 ->
        # Typed UNSUPPORTED, never a half-implemented H2 face.
        {:error, {:unsupported_transport_termination, :tcp443_h2_aoq1}}

      true ->
        state = %{
          opts: opts,
          status: :binding,
          lsock: nil,
          tasks: nil,
          acceptor: nil,
          refusal: nil,
          retries: Keyword.get(opts, :bind_retries, 400)
        }

        Process.flag(:trap_exit, true)
        {:ok, state, {:continue, :bind}}
    end
  end

  @impl true
  def handle_continue(:bind, state), do: bind(state)

  @impl true
  def handle_call(:status, _from, state), do: {:reply, state.status, state}
  def handle_call(:local_port, _from, state), do: {:reply, local_port_of(state.lsock), state}
  def handle_call(:refusal, _from, state), do: {:reply, state.refusal, state}

  @impl true
  def handle_info(:bind, state), do: bind(state)

  def handle_info({:EXIT, pid, reason}, %{acceptor: pid} = state),
    do: {:stop, {:acceptor_exit, reason}, state}

  def handle_info({:EXIT, pid, reason}, %{tasks: pid} = state),
    do: {:stop, {:tasks_exit, reason}, state}

  def handle_info({:EXIT, _pid, _reason}, state), do: {:noreply, state}
  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{acceptor: acceptor, tasks: tasks, lsock: lsock}) do
    if is_pid(acceptor) do
      Process.unlink(acceptor)
      Process.exit(acceptor, :kill)
    end

    if is_pid(tasks) do
      Process.unlink(tasks)
      Process.exit(tasks, :shutdown)
    end

    if is_reference(lsock), do: :ssl.close(lsock)

    :ok
  end

  ##
  # Bind / accept

  defp bind(%{opts: opts} = state) do
    with {:ok, lsock} <-
           :ssl.listen(Keyword.fetch!(opts, :port), tls_opts(opts)) do
      max_children = Keyword.get(opts, :max_children, @default_max_sessions)
      {:ok, tasks} = Task.Supervisor.start_link(max_children: max_children)
      idle = Keyword.get(opts, :idle_timeout_ms, 30_000)
      sink = Keyword.get(opts, :sink, &Smalt.Aoq.WorkerPool.submit/1)

      acceptor =
        spawn_link(fn -> accept_loop(lsock, tasks, sink, idle, deadline(idle)) end)

      {:noreply, %{state | status: :ready, lsock: lsock, tasks: tasks, acceptor: acceptor}}
    else
      {:error, _} = refusal ->
        if state.retries > 0 do
          # SLEEP-CLASS: SCHEDULING — bounded bind retry while the prior
          # owner's socket is released by the runtime.
          Process.send_after(self(), :bind, @bind_retry_ms)
          {:noreply, %{state | retries: state.retries - 1}}
        else
          {:stop, {:bind_failed, refusal}, %{state | refusal: {:transport_refusal, refusal}}}
        end
    end
  end

  defp tls_opts(opts) do
    [
      mode: :binary,
      packet: :raw,
      versions: [:"tlsv1.3"],
      ip: Keyword.get_lazy(opts, :ip, &Smalt.DataPlane.RedisWire.bind_ip/0),
      cert: Keyword.fetch!(opts, :cert_der),
      key: typed_key(Keyword.fetch!(opts, :key_der)),
      # Accepted sockets inherit this. Without it the runtime hands the accepted socket
      # to its owner in active mode and :ssl.recv/3 then answers {:error, :einval}
      # (witnessed in-repo 2026-11-29 on this host's OTP 29).
      active: false,
      nodelay: true,
      backlog: 32
    ]
    |> Smalt.TLS.enforce_cnsa2_groups(Keyword.get(opts, :crypto_profile))
  end

  # A DER private key carries no type of its own, and :ssl refuses both a bare DER binary
  # and {:der, binary} for a listen socket (witnessed in-repo 2026-11-29:
  # {:error, {:options, {:key, ...}}}); it requires {type, der}. The type is recovered by
  # decoding; an undecodable key fails closed.
  @key_types [:RSAPrivateKey, :ECPrivateKey, :PrivateKeyInfo]

  defp typed_key(der) when is_binary(der) do
    typed =
      Enum.find_value(@key_types, nil, fn type ->
        try do
          :public_key.der_decode(type, der)
          {type, der}
        rescue
          e ->
            case e do
              %MatchError{term: {:error, {:asn1, _}}} ->
                nil

              %ErlangError{original: {:asn1, _}} ->
                nil

              _ ->
                Logger.warning(
                  "AoQ TCP-443: unexpected error decoding DER key as #{inspect(type)}: #{inspect(Smalt.SafeLog.reason_class(e))}"
                )

                nil
            end
        end
      end)

    unless typed do
      raise ArgumentError, "tcp443 listener: key_der is not a DER private key"
    end

    typed
  end

  defp typed_key(other) do
    raise ArgumentError, "tcp443 listener: key_der must be a binary, got #{inspect(other)}"
  end

  defp accept_loop(lsock, tasks, sink, idle_ms, deadline) do
    case :ssl.transport_accept(lsock, @accept_step_ms) do
      {:ok, sock} ->
        case :ssl.handshake(sock, idle_ms) do
          {:ok, tls_sock} ->
            case Task.Supervisor.start_child(tasks, fn -> ws_session(tls_sock, sink, idle_ms) end) do
              {:ok, _pid} ->
                :ok

              {:error, :max_children} ->
                :ssl.close(tls_sock)
                :logger.warning("AoQ TCP-443 session refused: max_children reached")

              {:error, reason} ->
                :ssl.close(tls_sock)
                :logger.warning("AoQ TCP-443 session start refused: ~p", [reason])
            end

            accept_loop(lsock, tasks, sink, idle_ms, deadline)

          {:error, reason} ->
            :ssl.close(sock)
            :logger.warning("AoQ TCP-443 handshake refused: ~p", [reason])
            accept_loop(lsock, tasks, sink, idle_ms, deadline)
        end

      {:error, :timeout} ->
        if System.monotonic_time(:millisecond) >= deadline do
          # Idle accept deadline lapses into a typed refusal; exit :shutdown
          # so the owning supervisor restarts the face (mirrors the UDP
          # listener's idle law).
          :ssl.close(lsock)
          exit({:shutdown, {:transport_refusal, :accept_timeout}})
        else
          accept_loop(lsock, tasks, sink, idle_ms, deadline)
        end

      {:error, reason} ->
        :ssl.close(lsock)
        exit({:shutdown, {:transport_refusal, reason}})
    end
  end

  defp deadline(idle_ms), do: System.monotonic_time(:millisecond) + idle_ms

  defp local_port_of(nil), do: nil

  defp local_port_of(lsock) do
    # :ssl.sockname/1 answers {address, port} for a listen socket.
    case :ssl.sockname(lsock) do
      {:ok, {_address, port}} when is_integer(port) -> port
      {:ok, %{port: port}} when is_integer(port) -> port
      {:error, _} -> nil
    end
  end

  ##
  # RFC 6455 session (tcp443_ws_aoq1)

  defp ws_session(sock, sink, idle_ms) do
    case ws_handshake(sock, idle_ms, <<>>) do
      :ok ->
        frame_loop(sock, sink, idle_ms)

      {:refuse, reason} ->
        refuse_connection(sock, @close_protocol_error, reason)
    end
  end

  # Reads the HTTP opening handshake one byte at a time until CRLFCRLF;
  # bounded and deterministic (header sizes are hundreds of bytes, never a
  # stream the loop can spin on).
  defp ws_handshake(sock, idle_ms, buf) when byte_size(buf) < 8192 do
    case :ssl.recv(sock, 1, idle_ms) do
      {:ok, <<b>>} ->
        buf = <<buf::binary, b>>

        if :binary.matches(buf, "\r\n\r\n") != [] do
          validate_handshake(sock, buf)
        else
          ws_handshake(sock, idle_ms, buf)
        end

      {:error, reason} ->
        {:refuse, {:handshake_read_failed, reason}}
    end
  end

  defp ws_handshake(_sock, _idle_ms, _buf), do: {:refuse, {:handshake_too_large}}

  defp validate_handshake(sock, req) do
    headers = headers(req)

    cond do
      String.downcase(header(headers, "upgrade") || "") != "websocket" ->
        {:refuse, {:bad_ws_handshake, :missing_upgrade}}

      not String.contains?(String.downcase(header(headers, "connection") || ""), "upgrade") ->
        {:refuse, {:bad_ws_handshake, :missing_connection_upgrade}}

      true ->
        case header(headers, "sec-websocket-key") do
          key when is_binary(key) and byte_size(key) == 24 ->
            accept = Base.encode64(:crypto.hash(:sha, [key, @guid]))

            response = [
              "HTTP/1.1 101 Switching Protocols\r\n",
              "Upgrade: websocket\r\n",
              "Connection: Upgrade\r\n",
              "Sec-WebSocket-Accept: ",
              accept,
              "\r\n\r\n"
            ]

            case :ssl.send(sock, response) do
              :ok -> :ok
              {:error, reason} -> {:refuse, {:handshake_write_failed, reason}}
            end

          _ ->
            {:refuse, {:bad_ws_handshake, :missing_or_bad_key}}
        end
    end
  end

  defp headers(req) do
    req
    |> String.split("\r\n", trim: true)
    |> Enum.drop(1)
    |> Enum.map(fn line ->
      case :binary.split(line, ":") do
        [k, v] -> {String.downcase(String.trim(k)), String.trim(v)}
        _ -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
  end

  # Header NAMES are normalised by headers/1; VALUES are returned verbatim — Sec-WebSocket-Key
  # is Base64 and case-sensitive (RFC 6455 §1.3; lower-casing it corrupted every accept key,
  # witnessed in-repo 2026-11-29). Case-insensitive comparisons downcase at the call site.
  defp header(headers, name) do
    List.keyfind(headers, name, 0)
    |> case do
      {_, v} -> v
      nil -> nil
    end
  end

  # Frame loop: one RFC 6455 message in, exactly one 1,350 B AoQ v26.12.21 frame out
  # to the sink. Any law violation answers a typed WS CLOSE on the wire.
  defp frame_loop(sock, sink, idle_ms) do
    case read_frame(sock, idle_ms) do
      {:ok, {:binary, payload}} ->
        case WireLaw.refuse_frame_length(payload) do
          :ok ->
            handoff(sink, payload)
            frame_loop(sock, sink, idle_ms)

          refused ->
            refuse_connection(sock, @close_protocol_error, refused)
        end

      {:ok, {:ping, ping_payload}} ->
        _ = send_frame(sock, @ws_pong, ping_payload)
        frame_loop(sock, sink, idle_ms)

      {:ok, :pong} ->
        # Unsolicited pong consumed; nothing to answer.
        frame_loop(sock, sink, idle_ms)

      {:ok, :close} ->
        _ = send_frame(sock, @ws_close, <<@close_protocol_error::16>>)
        :ssl.close(sock)

      {:refuse, reason} ->
        refuse_connection(sock, @close_protocol_error, reason)

      {:closed, reason} ->
        :logger.warning("AoQ TCP-443 session closed: ~p", [reason])
        :ssl.close(sock)
    end
  end

  defp read_frame(sock, idle_ms) do
    # RFC 6455 §5.2: FIN(1) | RSV1-3(3) | opcode(4) — eight bits. The pattern was written
    # with a five-bit opcode (nine bits), so no byte could match and every client frame was
    # refused as malformed (witnessed in-repo 2026-11-29: 0x82 and 0x89 both refused).
    with {:ok, <<fin::1, rsv::3, op::4>>} <- recv_n(sock, 1, idle_ms),
         {:ok, <<masked::1, len::7>>} <- recv_n(sock, 1, idle_ms) do
      if rsv != 0 do
        # RFC 6455 §5.2: RSV bits MUST be 0 unless an extension was
        # negotiated; this face negotiates none.
        {:refuse, {:rsv_bits_set, rsv}}
      else
        read_frame_body(sock, fin, op, masked, len, idle_ms)
      end
    else
      {:ok, bad} -> {:refuse, {:malformed_frame_header, bad}}
      {:error, :timeout} -> {:closed, :recv_timeout}
      {:error, reason} -> {:closed, reason}
    end
  end

  defp read_frame_body(sock, fin, op, masked, len, idle_ms) do
    cond do
      fin != 1 ->
        {:refuse, {:fragmented_ws_frame}}

      op == @ws_close or op == @ws_ping ->
        if len > @max_control_payload do
          {:refuse, {:oversized_control_frame, len}}
        else
          control_frame(sock, op, masked, len, idle_ms)
        end

      op == @ws_pong ->
        # Unsolicited pong: read and discard per RFC 6455 §5.5.3.
        discard_frame_payload(sock, masked, len, idle_ms)

      op == @ws_text or op == @ws_continuation ->
        {:refuse, {:banned_ws_opcode, op}}

      op == @ws_binary ->
        binary_frame(sock, masked, len, idle_ms)

      true ->
        {:refuse, {:banned_ws_opcode, op}}
    end
  end

  defp binary_frame(sock, masked, 126, idle_ms) do
    with {:ok, <<len::16>>} <- recv_n(sock, 2, idle_ms) do
      payload_frame(sock, masked, len, idle_ms)
    else
      {:ok, bad} -> {:refuse, {:malformed_frame_header, bad}}
      {:error, :timeout} -> {:closed, :recv_timeout}
      {:error, reason} -> {:closed, reason}
    end
  end

  defp binary_frame(sock, masked, 127, idle_ms) do
    with {:ok, <<len::64>>} <- recv_n(sock, 8, idle_ms) do
      payload_frame(sock, masked, len, idle_ms)
    else
      {:ok, bad} -> {:refuse, {:malformed_frame_header, bad}}
      {:error, :timeout} -> {:closed, :recv_timeout}
      {:error, reason} -> {:closed, reason}
    end
  end

  defp binary_frame(sock, masked, len, idle_ms), do: payload_frame(sock, masked, len, idle_ms)

  defp payload_frame(sock, masked, len, idle_ms) do
    mtu = WireLaw.frame_mtu()

    if len > mtu do
      # An AoQ v26.12.21 binary message can never exceed the 1,350 B frame law; refuse
      # WITHOUT reading the declared body (declared-length DoS bound). Short
      # declared lengths still read and are caught by the WireLaw gate on the
      # extracted payload — one law check per value, none duplicated.
      {:refuse, {:oversized_ws_frame, len, mtu}}
    else
      with {:ok, payload} <- recv_payload(sock, masked, len, idle_ms) do
        {:ok, {:binary, payload}}
      end
    end
  end

  defp control_frame(sock, op, masked, len, idle_ms) do
    with {:ok, payload} <- recv_payload(sock, masked, len, idle_ms) do
      if op == @ws_ping do
        # RFC 6455 §5.5.2: pong MUST echo the ping's payload.
        {:ok, {:ping, payload}}
      else
        {:ok, :close}
      end
    end
  end

  defp discard_frame_payload(sock, masked, len, idle_ms) do
    with {:ok, _} <- recv_payload(sock, masked, len, idle_ms), do: {:ok, :pong}
  end

  # RFC 6455 §5.3: in a masked frame the 4-byte masking key follows the payload length and
  # PRECEDES the payload. Reading the payload first consumed the same byte count, so the
  # length gate still passed while the unmasked payload was garbage shifted by four bytes
  # (witnessed in-repo 2026-11-29).
  defp recv_payload(sock, masked, len, idle_ms) do
    case masked do
      1 ->
        with {:ok, <<m0, m1, m2, m3>>} <- recv_n(sock, 4, idle_ms),
             {:ok, payload} <- recv_n(sock, len, idle_ms) do
          {:ok, unmask(payload, {m0, m1, m2, m3})}
        end

      0 ->
        # RFC 6455 §5.3: client frames MUST be masked.
        {:refuse, {:unmasked_client_frame}}
    end
  end

  defp unmask(payload, {m0, m1, m2, m3}) do
    mask = {m0, m1, m2, m3}

    payload
    |> :binary.bin_to_list()
    |> Enum.with_index()
    |> Enum.map(fn {b, i} ->
      <<m>> = <<elem(mask, rem(i, 4))>>
      :erlang.band(:erlang.bxor(b, m), 0xFF)
    end)
    |> :erlang.list_to_binary()
  end

  defp recv_n(_sock, 0, _idle_ms), do: {:ok, <<>>}

  defp recv_n(sock, n, idle_ms) when is_integer(n) and n > 0 do
    # Passive-mode :ssl.recv/3 returns exactly n bytes or a typed error.
    :ssl.recv(sock, n, idle_ms)
  end

  defp handoff(sink, payload) do
    case sink.(payload) do
      {:ok, _} -> :ok
      {:error, reason} -> :logger.warning("AoQ TCP-443 handoff refused: ~p", [reason])
      _ -> :ok
    end
  end

  defp refuse_connection(sock, code, reason) do
    :logger.warning("AoQ TCP-443 frame refused: ~p", [reason])
    _ = send_frame(sock, @ws_close, <<close_code(reason, code)::16>>)
    :ssl.close(sock)
  end

  # RFC 6455 §7.4.1: a binary-only face answers data-type violations with
  # 1003 (unsupported data); every other violation is a protocol error (1002).
  defp close_code({:banned_ws_opcode, _op}, _default), do: @close_unsupported_data
  defp close_code(_reason, default), do: default

  defp send_frame(sock, opcode, payload) do
    len = byte_size(payload)

    header =
      cond do
        len <= 125 ->
          <<0b1000::4, opcode::4, 0::1, len::7>>

        len <= 65_535 ->
          <<0b1000::4, opcode::4, 0::1, 126::7, len::16>>

        true ->
          <<0b1000::4, opcode::4, 0::1, 127::7, len::64>>
      end

    :ssl.send(sock, <<header::binary, payload::binary>>)
  end
end
