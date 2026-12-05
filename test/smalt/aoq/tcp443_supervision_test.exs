# Smalt test convention (test/internal/poll_helper.exs): each consumer requires the bounded
# poll helper itself; this file sits two levels below test/.
Code.require_file("poll_helper.exs", Path.join(__DIR__, "../../internal"))

defmodule Smalt.Aoq.Tcp443SupervisionTest do
  @moduledoc """
  Operator ruling 5 (ALEPH-OMNIBUS 27.1) supervision court: the TCP-443 AoQ1
  listener (`Smalt.Aoq.TcpListener`) wired into `Smalt.Supervisor` by
  `Smalt.Application.tcp443_aoq1_child/0`, default-off under
  `config :smalt, enable_tcp443_aoq1: false`.

  Legs:

    * default (flag absent) — the booted tree contains NO TcpListener child
      anywhere under `Smalt.Supervisor` (byte-identical boot);
    * flag true + opts — the listener is a `:one_for_one` permanent child of
      `Smalt.Supervisor`, reaches `:ready` on an ephemeral port, is restarted
      by the supervisor after `Process.exit(pid, :kill)`, and carries a real
      loopback TLS 1.3 WebSocket AoQ1 round trip through the SUPERVISED
      listener (every frame exactly 1,350 B);
    * flag true + opts missing — the application still boots and no listener
      child exists: an unconfigured optional listener must never take the
      application down (`tcp443_aoq1_child/0` answers `[]`, mirroring
      `quic_listener_child/0`).

  Run: mix test test/smalt/aoq/tcp443_supervision_test.exs

  Needs certs (same provision command as test/smalt/aoq/tcp443_gap02_test.exs):
  SMALT_CERT_DIR=/tmp/lane4-certs scripts/gen_dev_cert.sh
  """

  use ExUnit.Case, async: false

  import SmaltTest.Internal.Poll

  alias Smalt.Aoq.Quic.Certs
  alias Smalt.Aoq.TcpListener
  alias Smalt.Aoq.WireLaw

  @cert_dir "/tmp/lane4-certs"
  @frame_mtu WireLaw.frame_mtu()
  @guid "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

  setup do
    assert File.exists?(Path.join(@cert_dir, "quic-cert.pem")),
           "certs missing: run SMALT_CERT_DIR=#{@cert_dir} scripts/gen_dev_cert.sh"

    prev_flag = Application.get_env(:smalt, :enable_tcp443_aoq1)
    prev_opts = Application.get_env(:smalt, :aoq_tcp_listener)

    on_exit(fn ->
      if prev_flag == nil do
        Application.delete_env(:smalt, :enable_tcp443_aoq1)
      else
        Application.put_env(:smalt, :enable_tcp443_aoq1, prev_flag)
      end

      if prev_opts == nil do
        Application.delete_env(:smalt, :aoq_tcp_listener)
      else
        Application.put_env(:smalt, :aoq_tcp_listener, prev_opts)
      end

      restart_app!()
    end)

    :ok
  end

  # ── (a) default-off: byte-identical boot ──────────────────────────────────

  test "default: flag absent boots the app with NO Smalt.Aoq.TcpListener child" do
    Application.delete_env(:smalt, :enable_tcp443_aoq1)
    Application.delete_env(:smalt, :aoq_tcp_listener)
    restart_app!()

    refute Smalt.Aoq.TcpListener in supervised_ids(Smalt.Supervisor)
    assert Process.whereis(Smalt.Aoq.TcpListener) == nil
    assert Process.alive?(Process.whereis(Smalt.Supervisor))
  end

  # ── (b) flag true + opts: supervised, ready, ephemeral port ──────────────

  test "flag true + opts: TcpListener is a one_for_one child of Smalt.Supervisor, ready on an ephemeral port" do
    Application.put_env(:smalt, :enable_tcp443_aoq1, true)
    Application.put_env(:smalt, :aoq_tcp_listener,listener_opts())
    restart_app!()

    assert Smalt.Aoq.TcpListener in supervised_ids(Smalt.Supervisor)

    # The raw :supervisor state record carries the strategy as its 3rd field;
    # observed here, not assumed (OTP 29 supervisor :state record).
    supervisor_state = :sys.get_state(Smalt.Supervisor)
    assert is_tuple(supervisor_state) and elem(supervisor_state, 0) == :state
    assert elem(supervisor_state, 2) == :one_for_one

    pid = Process.whereis(Smalt.Aoq.TcpListener)
    assert is_pid(pid)
    await(fn -> TcpListener.status(Smalt.Aoq.TcpListener) == :ready end)

    port = TcpListener.local_port(Smalt.Aoq.TcpListener)
    assert is_integer(port) and port in 1..65_535
    # Ephemeral contract: port 0 in the opts must have bound an OS-assigned port.
    refute port == 0
  end

  # ── (c) restart law: supervisor restarts a killed listener ────────────────

  test "restart law: Process.exit(pid, :kill) is answered by a supervisor restart back to :ready" do
    Application.put_env(:smalt, :enable_tcp443_aoq1, true)
    Application.put_env(:smalt, :aoq_tcp_listener,listener_opts())
    restart_app!()
    await(fn -> TcpListener.status(Smalt.Aoq.TcpListener) == :ready end)

    old = Process.whereis(Smalt.Aoq.TcpListener)
    assert is_pid(old)
    Process.exit(old, :kill)

    await(fn ->
      case Process.whereis(Smalt.Aoq.TcpListener) do
        new when is_pid(new) and new != old -> TcpListener.status(new) == :ready
        _ -> false
      end
    end)

    new = Process.whereis(Smalt.Aoq.TcpListener)
    assert is_pid(new) and new != old
    assert TcpListener.status(new) == :ready
    assert TcpListener.local_port(new) in 1..65_535
    # The replacement lives under the same supervisor — not an orphan restart.
    assert Smalt.Aoq.TcpListener in supervised_ids(Smalt.Supervisor)
  end

  # ── (d) real loopback round trip through the SUPERVISED listener ─────────

  test "round trip: TLS 1.3 WS client through the supervised listener delivers exactly 1,350 B AoQ1 frames" do
    me = self()

    sink = fn payload ->
      send(me, {:ingressed, payload})
      {:ok, :submitted}
    end

    Application.put_env(:smalt, :enable_tcp443_aoq1, true)
    Application.put_env(:smalt, :aoq_tcp_listener,listener_opts(sink: sink))
    restart_app!()
    await(fn -> TcpListener.status(Smalt.Aoq.TcpListener) == :ready end)
    port = TcpListener.local_port(Smalt.Aoq.TcpListener)

    {sock, resp, key} = ws_connect(port)

    assert String.contains?(resp, "101")

    assert String.contains?(
             resp,
             Base.encode64(:crypto.hash(:sha, key <> @guid))
           )

    frame = <<0::size(@frame_mtu)-unit(8)>>
    :ok = :ssl.send(sock, client_frame(0x2, frame))

    await(fn ->
      receive do
        {:ingressed, payload} ->
          # Content, not only length: every AoQ1 frame through the supervised
          # face is exactly 1,350 B and byte-identical to what was sent.
          byte_size(payload) == @frame_mtu and payload == frame and
            WireLaw.refuse_frame_length(payload) == :ok
      after
        0 -> false
      end
    end)

    :ssl.close(sock)
  end

  # ── (e) flag true but opts missing: boot survives, no child ──────────────

  test "flag true but opts missing: application boots and no listener child exists" do
    Application.put_env(:smalt, :enable_tcp443_aoq1, true)
    Application.delete_env(:smalt, :aoq_tcp_listener)

    # The boot itself must not raise: tcp443_aoq1_child/0 answers [] for the
    # missing-opts case, so an unconfigured optional listener never takes the
    # application down.
    restart_app!()

    assert Process.alive?(Process.whereis(Smalt.Supervisor))
    refute Smalt.Aoq.TcpListener in supervised_ids(Smalt.Supervisor)
    assert Process.whereis(Smalt.Aoq.TcpListener) == nil
  end

  # ── helpers ──────────────────────────────────────────────────────────────

  # `eventually/1` (test/internal/poll_helper.exs) yields {:ok, value} only when the polled
  # function itself returns {:ok, value}; `await/2` wraps a predicate and fails
  # loudly at the deadline (same pattern as tcp443_gap02_test.exs — no fixed sleeps).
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

  # Stop and re-boot the application so Smalt.Application.start/2 re-reads the
  # config gate (the children list is built once per boot). Config was loaded
  # once by mix at suite start, so this re-runs start/2 over the same config
  # plus the Application env this test set. No Process.sleep anywhere.
  defp restart_app! do
    case Application.stop(:smalt) do
      :ok -> :ok
      {:error, {:not_started, :smalt}} -> :ok
    end

    assert {:ok, _} = Application.ensure_all_started(:smalt)
  end

  defp listener_opts(extra \\ []) do
    {:ok, cert_der} = Certs.pem_to_der!(Path.join(@cert_dir, "quic-cert.pem"))
    {:ok, key_der} = Certs.pem_to_der!(Path.join(@cert_dir, "quic-key.pem"))

    [
      port: 0,
      cert_der: cert_der,
      key_der: key_der,
      idle_timeout_ms: 10_000,
      bind_retries: 100
    ] ++ extra
  end

  # Recursive child-id walk from a supervisor, depth-first, in order.
  defp supervised_ids(supervisor) do
    supervisor
    |> Supervisor.which_children()
    |> Enum.flat_map(fn
      {id, pid, :supervisor, _modules} when is_pid(pid) ->
        if Process.alive?(pid), do: [id | safe_ids(pid)], else: [id]

      {id, _pid, _type, _modules} ->
        [id]
    end)
  end

  defp safe_ids(pid) do
    supervised_ids(pid)
  rescue
    _ -> []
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
end
