# Smalt test convention (test/internal/poll_helper.exs): each consumer requires the bounded
# poll helper itself; this file sits two levels below test/.
Code.require_file("poll_helper.exs", Path.join(__DIR__, "../../internal"))

defmodule Smalt.Aoq.Tcp443Gap02Test do
  @moduledoc """
  GAP-02 falsifiers: TCP-443 constant-rate AoQ1 ingress (`Smalt.Aoq.TcpListener`
  + `Smalt.Aoq.WireLaw`).

  Every positive leg is paired with an adversarial falsifier over the same
  code path:

    * frame-length law — 1,350 B admitted / 1,349 B refused (pure + wire)
    * wire-cv law — varied lengths refused (batch gate); constant-but-wrong
      lengths pass the cv gate and are caught by the per-frame gate (the
      two gates are non-subsumable, proven here)
    * transport-kind law — banned kinds refused, contracted kinds admitted,
      `:tcp443_h2_aoq1` refuses as typed UNSUPPORTED at init
    * wire legs — real TLS 1.3 client over loopback: 101 handshake,
      masked binary 1,350 B frame delivered to the sink seam, wrong-length
      frame answered with WS CLOSE 1002, plaintext client refused

  Run: mix test test/smalt/aoq/tcp443_gap02_test.exs

  Needs certs (same provision command as test/courts/aoq_quic_listener_court.exs):
  SMALT_CERT_DIR=/tmp/lane4-certs scripts/gen_dev_cert.sh
  """

  use ExUnit.Case, async: false

  import SmaltTest.Internal.Poll

  alias Smalt.Aoq.Quic.Certs
  alias Smalt.Aoq.TcpListener
  alias Smalt.Aoq.WireLaw

  @cert_dir "/tmp/lane4-certs"
  @frame_mtu WireLaw.frame_mtu()

  setup do
    assert File.exists?(Path.join(@cert_dir, "quic-cert.pem")),
           "certs missing: run SMALT_CERT_DIR=#{@cert_dir} scripts/gen_dev_cert.sh"

    :ok
  end

  # ── pure law: frame length ───────────────────────────────────────────────

  test "frame-length law admits exactly the 1,350 B AoQ1 frame" do
    assert WireLaw.refuse_frame_length(<<0::size(@frame_mtu)-unit(8)>>) == :ok
  end

  test "frame-length falsifier: any other length is refused with observed size" do
    assert WireLaw.refuse_frame_length(<<0::size(@frame_mtu - 1)-unit(8)>>) ==
             {:refused, {:bad_frame_length, @frame_mtu - 1, @frame_mtu}}

    assert WireLaw.refuse_frame_length(<<0::size(@frame_mtu + 1)-unit(8)>>) ==
             {:refused, {:bad_frame_length, @frame_mtu + 1, @frame_mtu}}

    # Zero-information edge: an empty frame is also a length refusal.
    assert WireLaw.refuse_frame_length(<<>>) ==
             {:refused, {:bad_frame_length, 0, @frame_mtu}}
  end

  # ── pure law: wire_cv ────────────────────────────────────────────────────

  test "wire-cv law admits a constant-length batch (wire_cv == 0.0)" do
    batch = List.duplicate(<<0::size(@frame_mtu)-unit(8)>>, 4)
    assert WireLaw.refuse_wire_cv(batch) == :ok
    assert WireLaw.admit_batch(batch) == :ok
  end

  test "wire-cv falsifier: varied lengths refuse with the computed cv" do
    batch = [<<0::size(@frame_mtu)-unit(8)>>, <<0::size(@frame_mtu - 1)-unit(8)>>]

    assert {:refused, {:wire_cv_nonzero, cv}} = WireLaw.refuse_wire_cv(batch)
    assert cv > 0.0
  end

  test "gates are non-subsumable: constant-wrong passes cv, per-frame catches it" do
    # Anti-vacuity pairing: a uniform all-1349 batch has wire_cv == 0.0,
    # so ONLY the per-frame gate can refuse it.
    wrong_constant = List.duplicate(<<0::size(@frame_mtu - 1)-unit(8)>>, 3)
    assert WireLaw.refuse_wire_cv(wrong_constant) == :ok

    assert WireLaw.admit_batch(wrong_constant) ==
             {:refused, {:bad_frame_length, @frame_mtu - 1, @frame_mtu}}
  end

  test "admit_batch order: a varied batch refuses at the cv gate, not later" do
    batch = [<<0::size(@frame_mtu)-unit(8)>>, "x"]

    assert {:refused, {:wire_cv_nonzero, _}} = WireLaw.admit_batch(batch)
  end

  # ── pure law: transport kind ─────────────────────────────────────────────

  test "transport-kind law admits the contracted TCP-443 kinds" do
    assert WireLaw.refuse_transport(:tcp443_ws_aoq1) == :ok
    assert WireLaw.refuse_transport(:tcp443_h2_aoq1) == :ok
  end

  test "transport-kind falsifier: banned kinds refuse typed" do
    # The primary UDP kind is banned on THIS face.
    assert WireLaw.refuse_transport(:udp443_quic) == {:refused, {:banned_transport, :udp443_quic}}

    assert WireLaw.refuse_transport("tcp443_ws_aoq1") ==
             {:refused, {:banned_transport, "tcp443_ws_aoq1"}}

    assert WireLaw.refuse_transport(nil) == {:refused, {:banned_transport, nil}}
  end

  # ── init-time typed UNSUPPORTED for H2 ───────────────────────────────────

  test "tcp443_h2_aoq1 refuses at init as typed UNSUPPORTED, never half-spoken" do
    assert {:error, {:unsupported_transport_termination, :tcp443_h2_aoq1}} =
             start_listener(transport_kind: :tcp443_h2_aoq1)
  end

  test "banned transport_kind refuses at init" do
    assert {:error, {:banned_transport, :udp443_quic}} =
             start_listener(transport_kind: :udp443_quic)
  end

  # ── wire legs: real TLS 1.3 client ───────────────────────────────────────

  test "real client: TLS 1.3 WS handshake succeeds, 1,350 B masked frame reaches the sink" do
    me = self()

    sink = fn payload ->
      send(me, {:ingressed, payload})
      {:ok, :submitted}
    end

    {:ok, name, port, listener} = start_listener(sink: sink)
    {sock, resp, key} = ws_connect(port)

    assert String.contains?(resp, "101")

    assert String.contains?(
             resp,
             Base.encode64(:crypto.hash(:sha, key <> "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
           )

    :ok = :ssl.send(sock, client_frame(0x2, <<0::size(@frame_mtu)-unit(8)>>))

    await(fn ->
      receive do
        {:ingressed, payload} ->
          # Content, not only length: a mis-ordered mask read yields a full-size garbage
          # payload that the length gate admits.
          byte_size(payload) == @frame_mtu and
            WireLaw.refuse_frame_length(payload) == :ok and
            payload == <<0::size(@frame_mtu)-unit(8)>>
      after
        0 -> false
      end
    end)

    :ssl.close(sock)
    TcpListener.stop(listener)
    await(fn -> Process.whereis(name) == nil end)
  end

  test "falsifier: 1,349 B binary frame is answered with WS CLOSE 1002" do
    {:ok, _name, port, listener} = start_listener(sink: fn p -> {:ok, p} end)
    {sock, _resp, _key} = ws_connect(port)

    :ok = :ssl.send(sock, client_frame(0x2, <<0::size(@frame_mtu - 1)-unit(8)>>))

    assert {0x8, <<1002::16>>} = read_server_frame(sock)

    :ssl.close(sock)
    TcpListener.stop(listener)
  end

  test "falsifier: unmasked client frame refuses (RFC 6455 masking law)" do
    {:ok, _name, port, listener} = start_listener(sink: fn p -> {:ok, p} end)
    {sock, _resp, _key} = ws_connect(port)

    payload = <<0::size(@frame_mtu)-unit(8)>>
    unmasked = <<1::1, 0::3, 0x2::4, 0::1, @frame_mtu::7, payload::binary>>
    :ok = :ssl.send(sock, unmasked)

    assert {0x8, <<1002::16>>} = read_server_frame(sock)

    :ssl.close(sock)
    TcpListener.stop(listener)
  end

  test "falsifier: non-TLS plaintext client is refused, never half-served" do
    {:ok, _name, port, listener} = start_listener(sink: fn p -> {:ok, p} end)
    {:ok, plain} = :gen_tcp.connect({127, 0, 0, 1}, port, [mode: :binary], 2_000)

    :ok = :gen_tcp.send(plain, "GET / HTTP/1.1\r\n\r\n")

    # The TLS server fails the handshake and closes; the plaintext socket
    # observes the close — no plaintext ever reaches the AoQ sink.
    await(fn ->
      match?({:error, _}, :gen_tcp.recv(plain, 1, 100))
    end)

    :gen_tcp.close(plain)
    TcpListener.stop(listener)
  end

  test "ping is answered with an echoing pong" do
    {:ok, _name, port, listener} = start_listener(sink: fn p -> {:ok, p} end)
    {sock, _resp, _key} = ws_connect(port)

    :ok = :ssl.send(sock, client_frame(0x9, <<1, 2, 3>>))

    assert {0xA, <<1, 2, 3>>} = read_server_frame(sock)

    :ssl.close(sock)
    TcpListener.stop(listener)
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  # `eventually/1` (test/internal/poll_helper.exs) yields {:ok, value} only when the polled
  # function itself returns {:ok, value}; a predicate always ends in a truthy {:timeout, _},
  # so `assert eventually(predicate)` can never fail. `await/2` wraps a predicate and fails
  # loudly at the deadline.
  defp await(predicate, timeout_ms \\ 5_000) do
    case eventually(fn -> if predicate.(), do: {:ok, true}, else: :pending end,
           timeout_ms: timeout_ms
         ) do
      {:ok, true} ->
        :ok

      {:timeout, last} ->
        flunk("condition not reached within #{timeout_ms} ms (last: #{inspect(last, limit: 4)})")
    end
  end

  defp start_listener(extra) do
    {:ok, cert_der} = Certs.pem_to_der!(Path.join(@cert_dir, "quic-cert.pem"))
    {:ok, key_der} = Certs.pem_to_der!(Path.join(@cert_dir, "quic-key.pem"))
    name = :"tcp443_gap02_#{System.unique_integer([:positive])}"

    cfg =
      [
        name: name,
        port: 0,
        cert_der: cert_der,
        key_der: key_der,
        idle_timeout_ms: 10_000,
        bind_retries: 100
      ] ++ extra

    case TcpListener.start_link(cfg) do
      {:ok, listener} ->
        await(fn -> TcpListener.status(name) == :ready end)
        assert port = TcpListener.local_port(name)
        assert is_integer(port) and port in 1..65_535
        {:ok, name, port, listener}

      {:error, _} = refused ->
        refused
    end
  end

  defp ws_connect(port) do
    {:ok, sock} =
      :ssl.connect(
        {127, 0, 0, 1},
        port,
        [
          mode: :binary,
          packet: :raw,
          # Test-only TLS relaxation: the dev leaf is self-signed. Production
          # trust stays under the TLS twin law (Smalt.TLS).
          verify: :verify_none,
          # The client reads the 101 with :ssl.recv/3; a socket left in the runtime's
          # default active mode answers recv with {:error, :einval}.
          active: false,
          nodelay: true
        ],
        5_000
      )

    key = Base.encode64(:crypto.strong_rand_bytes(16))

    req =
      "GET /aoq HTTP/1.1\r\n" <>
        "Host: 127.0.0.1\r\n" <>
        "Upgrade: websocket\r\n" <>
        "Connection: Upgrade\r\n" <>
        "Sec-WebSocket-Key: " <>
        key <>
        "\r\n" <>
        "Sec-WebSocket-Version: 13\r\n\r\n"

    :ok = :ssl.send(sock, req)
    {:ok, resp} = read_http_response(sock, <<>>)
    {sock, resp, key}
  end

  defp read_http_response(sock, buf) when byte_size(buf) < 8192 do
    case :ssl.recv(sock, 1, 2_000) do
      {:ok, <<b>>} ->
        buf = <<buf::binary, b>>

        if :binary.matches(buf, "\r\n\r\n") != [] do
          {:ok, buf}
        else
          read_http_response(sock, buf)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp read_http_response(_sock, _buf), do: {:error, :response_too_large}

  defp client_frame(op, payload, mask \\ {3, 1, 4, 1}) do
    len = byte_size(payload)
    mask_bytes = <<elem(mask, 0), elem(mask, 1), elem(mask, 2), elem(mask, 3)>>

    header =
      cond do
        len <= 125 -> <<1::1, 0::3, op::4, 1::1, len::7>>
        len <= 65_535 -> <<1::1, 0::3, op::4, 1::1, 126::7, len::16>>
        true -> <<1::1, 0::3, op::4, 1::1, 127::7, len::64>>
      end

    <<header::binary, mask_bytes::binary, mask_payload(payload, mask)::binary>>
  end

  defp mask_payload(payload, mask) do
    masked =
      payload
      |> :binary.bin_to_list()
      |> Enum.with_index()
      |> Enum.map(fn {b, i} -> :erlang.bxor(b, elem(mask, rem(i, 4))) end)
      |> :erlang.list_to_binary()

    masked
  end

  defp read_server_frame(sock) do
    {:ok, <<_fin::1, _rsv::3, op::4>>} = :ssl.recv(sock, 1, 2_000)
    {:ok, <<masked::1, len::7>>} = :ssl.recv(sock, 1, 2_000)

    len =
      case len do
        126 ->
          {:ok, <<ext::16>>} = :ssl.recv(sock, 2, 2_000)
          ext

        127 ->
          {:ok, <<ext::64>>} = :ssl.recv(sock, 8, 2_000)
          ext

        n ->
          n
      end

    # Server frames are unmasked (RFC 6455 §5.1); assert, never guess.
    assert masked == 0
    {:ok, payload} = recv_all(sock, len, [])
    {op, payload}
  end

  defp recv_all(_sock, 0, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp recv_all(sock, n, acc) do
    case :ssl.recv(sock, n, 2_000) do
      {:ok, data} -> recv_all(sock, n - byte_size(data), [data | acc])
      {:error, reason} -> {:error, reason}
    end
  end
end
