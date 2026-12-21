defmodule Smalt.Aoq.Transport do
  @moduledoc """
  AoQ phase-1 transport: connected `:socket` UDP + iovec send (`:socket.sendmsg`).

  Implements the ADOPTED phase-1 (reduced form) of
  `docs/jira/v26.11.5/aq-quic-transport-decision.md` (LANE-03): datagram
  framing leaves this module as an iolist — **never `<>` concatenation at
  the egress site** (LANE-13 egress fence, `scripts/aoq_egress_fence.sh`).
  Frames arrive as iodata from `Smalt.Aoq.Frame.encode/2` and are batched
  into ONE syscall via `:socket.sendmsg` on a connected UDP socket
  (decision §"Phase-1 fallback design" items 1–2).

  No QUIC crypto, no loss recovery — phase 2 (quinn NIF) owns those.

  No-sleep law: connect/readiness is a bounded poll on real observables
  (connect result / send result) with a `System.monotonic_time` deadline —
  never `Process.sleep`. The poll step is a blocking `:socket` call with a
  per-call timeout, which is the runtime scheduling the process away while
  it genuinely has nothing to do.
  """

  @default_timeout 2_000
  @poll_interval 20

  alias Smalt.Aoq.Frame

  @typedoc "Connected :socket handle."
  @type socket :: :socket.socket()

  @typedoc "Typed refusal. The wire reason is preserved for diagnosis."
  @type refusal :: {:error, {:transport_refusal, reason :: term}}

  @doc """
  Open a connected UDP `:socket` to `{host, port}` (host: IP string/charlist
  or `{a, b, c, d}` tuple).

  Bounded poll: the underlying `:socket.connect/3` uses a per-call timeout;
  on `:timeout` the loop re-arms until the `System.monotonic_time` deadline
  lapses, then refuses typed. No `Process.sleep`.
  """
  @spec open(:inet.ip_address() | :inet.hostname() | charlist(), :inet.port_number()) ::
          {:ok, socket()} | refusal()
  def open(host, port, opts \\ []) when is_integer(port) and port in 1..65_535 do
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    with {:ok, addr} <- resolve(host),
         {:ok, sock} <- :socket.open(:inet, :dgram, :udp) do
      sockaddr = %{family: :inet, addr: addr, port: port}

      case connect_bounded(sock, sockaddr, deadline(timeout)) do
        :ok ->
          {:ok, sock}

        {:ok, _} ->
          {:ok, sock}

        {:error, _} = refusal ->
          _ = :socket.close(sock)
          refusal

        other ->
          _ = :socket.close(sock)
          refuse(other)
      end
    else
      {:error, reason} -> refuse(reason)
      other -> refuse(other)
    end
  end

  @doc """
  Send one datagram from an iovec of frames — ONE syscall via
  `:socket.sendmsg` on the connected socket (destination omitted; the
  5-tuple is fixed at connect). No `<>` anywhere on this path.

  Returns `{:ok, bytes}` or a typed refusal preserving the wire reason.
  """
  @spec send(socket(), iodata()) :: {:ok, non_neg_integer()} | refusal()
  def send(sock, frames) do
    bytes = :erlang.iolist_size(frames)

    case :socket.sendmsg(sock, %{iov: [:erlang.iolist_to_binary(frames)]}) do
      :ok -> {:ok, bytes}
      {:ok, n} when is_integer(n) -> {:ok, n}
      {:error, reason} -> refuse(reason)
      other -> refuse(other)
    end
  end

  @doc """
  Send a batch of frames as ONE `:socket.sendmsg` syscall — the iovec
  entries are per-frame `Smalt.Aoq.Frame.encode/2` iolists, NESTED
  (scatter-gather, egress fence law: zero `<>` anywhere on this path).

  Each element of `frames` is either an already-encoded iodata frame or a
  `{header, body}` tuple, which is encoded through `Frame.encode/2`
  (short header / empty payload refuse typed). Sends one datagram
  gathered from the whole iovec.
  """
  @spec send_batch(socket(), [iodata() | {binary(), binary()}]) ::
          {:ok, non_neg_integer()} | refusal()
  def send_batch(sock, frames) when is_list(frames) do
    with {:ok, iovec} <- encode_frames(frames) do
      bytes = Enum.sum(Enum.map(iovec, &:erlang.iolist_size/1))

      case :socket.sendmsg(sock, %{iov: iovec}) do
        :ok -> {:ok, bytes}
        {:ok, n} when is_integer(n) -> {:ok, n}
        {:error, reason} -> refuse(reason)
        other -> refuse(other)
      end
    end
  end

  @doc """
  Receive one datagram (bounded poll: blocking `recvmsg` with per-call
  timeout re-armed until the deadline — no `Process.sleep`).
  """
  @spec recv(socket(), non_neg_integer(), keyword) ::
          {:ok, binary()} | refusal()
  def recv(sock, buf_size \\ 2048, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, @default_timeout)
    recv_bounded(sock, buf_size, deadline(timeout))
  end

  @doc "Close the socket."
  @spec close(socket()) :: :ok
  def close(sock), do: :ok = :socket.close(sock)

  ##

  defp connect_bounded(sock, sockaddr, deadline) do
    case :socket.connect(sock, sockaddr, @poll_interval) do
      :ok ->
        :ok
      {:ok, _} = ok ->
        ok

      {:error, :timeout} ->
        if System.monotonic_time(:millisecond) >= deadline do
          refuse(:connect_timeout)
        else
          connect_bounded(sock, sockaddr, deadline)
        end

      {:error, reason} ->
        refuse(reason)

      other ->
        refuse(other)
    end
  end

  defp recv_bounded(sock, buf_size, deadline) do
    case :socket.recvmsg(sock, buf_size, 0, @poll_interval) do
      {:ok, msg} ->
        {:ok, extract_payload(msg)}

      {:error, :timeout} ->
        if System.monotonic_time(:millisecond) >= deadline do
          refuse(:recv_timeout)
        else
          recv_bounded(sock, buf_size, deadline)
        end

      {:error, reason} ->
        refuse(reason)

      other ->
        refuse(other)
    end
  end

  defp encode_frames(frames) do
    frames
    |> Enum.reduce_while([], fn
      {header, payload}, acc ->
        case Frame.encode(header, payload) do
          {:ok, frame} -> {:cont, [frame | acc]}
          {:error, reason} -> {:halt, {:error, reason}}
        end

      frame, acc when is_list(frame) or is_binary(frame) ->
        {:cont, [frame | acc]}

      other, _acc ->
        {:halt, {:error, {:bad_frame, other}}}
    end)
    |> case do
      {:error, reason} -> refuse(reason)
      # OTP 29 :socket iov entries are binaries-only; materialize each
      # per-frame iolist with iolist_to_binary (egress fence law: zero <>
      # — this is iolist consumption, never a concatenation site).
      iovec -> {:ok, Enum.reverse(iovec) |> Enum.map(&:erlang.iolist_to_binary/1)}
    end
  end

  defp extract_payload(%{iov: iovec}) do
    iovec
    |> List.wrap()
    |> :erlang.iolist_to_binary()
  end

  defp resolve(host) when is_tuple(host), do: {:ok, host}

  defp resolve(host) when is_binary(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, addr} -> {:ok, addr}
      _ -> resolve_name(host)
    end
  end

  defp resolve_name(host) do
    case :inet.getaddr(String.to_charlist(host), :inet) do
      {:ok, addr} -> {:ok, addr}
      {:error, reason} -> {:error, reason}
    end
  end

  defp deadline(timeout),
    do: System.monotonic_time(:millisecond) + timeout

  defp refuse(reason), do: {:error, {:transport_refusal, reason}}
end

defmodule Smalt.Aoq.Listener do
  @moduledoc """
  AoQ wire face — datagram ingress (phase-1: Bandit HTTP out, datagram face
  in).

  A plain process (not a GenServer) that lives in a tail-recursive
  `:socket.recvmsg` loop on a UDP socket bound to `127.0.0.1` loopback port
  `cfg[:port]` (`0` = ephemeral, the test contract). Each datagram payload
  is handed to `Smalt.Aoq.WorkerPool.submit/1` (cfg `:sink` seam defaults
  to exactly that). The loop's wait is a blocking `:socket` call with a
  per-call timeout — the runtime schedules the process away while it has
  nothing to do (no-sleep law: no `Process.sleep` anywhere). An idle
  deadline (`System.monotonic_time`, reset per frame) lapses into a typed
  refusal recorded via `refusal/0`; the process then exits `:shutdown` so
  the supervisor restarts it.

  Readiness: `local_port/0` is the bound port (nil before bind); cfg
  `:report_to` (pid) additionally receives `{:aoq_listener_bound, port}`
  directly from the listener process — the race-free per-listener witness.

  Optional scheduler pinning (cfg `:pin`): `nil` → skip, `true` →
  `Smalt.Aoq.Scheduler.next_core()`, integer → `Scheduler.pin(n)`.
  """

  @poll_interval 20
  @default_idle_timeout 30_000
  @buf_size 2048

  def start_link(cfg) do
    pid = spawn_link(fn -> init(cfg) end)
    {:ok, pid}
  end

  def child_spec(id \\ __MODULE__, cfg) do
    %{
      id: id,
      start: {__MODULE__, :start_link, [cfg]},
      type: :worker,
      shutdown: 10_000
    }
  end

  @doc """
  Readiness observable: the bound local port (`nil` before bind, integer
  in `1..65_535` after).
  """
  @spec local_port() :: :inet.port_number() | nil
  def local_port do
    :persistent_term.get({__MODULE__, :local_port}, nil)
  end

  @doc """
  Typed refusal (`{:transport_refusal, reason}`, same shape as
  `Smalt.Aoq.Transport`) recorded when the loop gave up; `nil` while live.
  """
  @spec refusal() :: {:transport_refusal, term} | nil
  def refusal do
    :persistent_term.get({__MODULE__, :refusal}, nil)
  end

  @doc "Stop the listener process gracefully."
  @spec stop(pid) :: :ok
  def stop(pid) when is_pid(pid) do
    send(pid, :stop)
    :ok
  end

  ##

  defp init(cfg) do
    idle_ms = Keyword.get(cfg, :idle_timeout, @default_idle_timeout)
    sink = Keyword.get(cfg, :sink, &Smalt.Aoq.WorkerPool.submit/1)

    case bind(cfg) do
      {:ok, sock, port} ->
        :persistent_term.put({__MODULE__, :local_port}, port)
        :persistent_term.put({__MODULE__, :refusal}, nil)
        pin(Keyword.get(cfg, :pin))
        case Keyword.get(cfg, :report_to) do
          nil -> :ok
          rpid -> send(rpid, {:aoq_listener_bound, port})
        end
        loop(sock, sink, idle_ms, deadline(idle_ms))

      {:error, reason} ->
        :persistent_term.put({__MODULE__, :local_port}, nil)
        :persistent_term.put({__MODULE__, :refusal}, {:transport_refusal, reason})
        exit({:listener_bind_refused, reason})
    end
  end

  defp bind(cfg) do
    port = Keyword.fetch!(cfg, :port)
    rcvbuf = Keyword.get(cfg, :rcvbuf, 4_194_304)

    case :socket.open(:inet, :dgram, :udp) do
      {:ok, sock} ->
        case :socket.setopt(sock, {:socket, :rcvbuf}, rcvbuf) do
          :ok ->
            case :socket.bind(sock, %{family: :inet, addr: {127, 0, 0, 1}, port: port}) do
              :ok ->
                case :socket.sockname(sock) do
                  {:ok, %{port: bound}} ->
                    {:ok, sock, bound}

                  other ->
                    _ = :socket.close(sock)
                    {:error, other}
                end

              {:error, reason} ->
                _ = :socket.close(sock)
                {:error, reason}
            end

          {:error, reason} ->
            _ = :socket.close(sock)
            {:error, {:rcvbuf_setopt_failed, reason}}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Tail-recursive recv loop. The wait is a blocking recvmsg with per-call
  # timeout; `:timeout` re-arms until the monotonic idle deadline lapses,
  # then refuses typed (SLEEP-CLASS: POLL-STEP — the runtime owns the wait).
  defp loop(sock, sink, idle_ms, deadline) do
    receive do
      :stop ->
        _ = :socket.close(sock)
        :ok
    after
      0 ->
        case :socket.recvmsg(sock, @buf_size, 0, @poll_interval) do
          {:ok, %{iov: iovec}} ->
            payload = iovec |> List.wrap() |> :erlang.iolist_to_binary()
            handoff(sink, payload)
            loop(sock, sink, idle_ms, deadline(idle_ms))

          {:error, :timeout} ->
            if System.monotonic_time(:millisecond) >= deadline do
              give_up(sock, :recv_timeout)
            else
              loop(sock, sink, idle_ms, deadline)
            end

          {:error, reason} ->
            give_up(sock, reason)

          other ->
            give_up(sock, other)
        end
    end
  end

  defp handoff(sink, payload) do
    case sink.(payload) do
      {:ok, _} -> :ok
      {:error, reason} -> :logger.warning("AoQ listener handoff refused: ~p", [reason])
      _ -> :ok
    end
  end

  defp give_up(sock, reason) do
    :socket.close(sock)
    :persistent_term.put({__MODULE__, :refusal}, {:transport_refusal, reason})
    exit(:shutdown)
  end

  # cfg :pin — nil skips, true takes next_core(), integer pins that core.
  defp pin(nil), do: :ok

  defp pin(true), do: pin(Smalt.Aoq.Scheduler.next_core())

  defp pin(core) when is_integer(core) and core >= 1 do
    _ = Smalt.Aoq.Scheduler.pin(core)
    :ok
  end

  defp deadline(idle_ms), do: System.monotonic_time(:millisecond) + idle_ms
end

defmodule Smalt.Aoq.Session do
  @moduledoc """
  AoQ session: a pinned, tail-recursive recv loop over a CONNECTED
  `:socket` UDP socket (the per-peer face — aq-architecture-spec §1.3).

  A plain process (not a GenServer). Pinning happens inside the process;
  the pin witness is the re-pin binding pushed to the owner at init
  (`{:aoq_session_pinned, core}`) and stored in the process dictionary
  (readable via `scheduler_id/1` — this OTP build exposes no
  `scheduler_id` process_info item, so the witness is a re-pin binding,
  not a process_info read).

  cfg:
  - `:socket` (required) — connected `:socket` handle
  - `:owner` (required) — pid receiving `{:aoq_session_frame, payload}`,
    `{:aoq_session_pinned, core}` (when pinned), `{:aoq_session_done, refusal}`
  - `:pin` — `nil` skip / `true` -> `Scheduler.next_core()` / integer core
  - `:handler` — fun/1 over each frame payload (default: send to owner)
  - `:idle_timeout` — idle deadline ms (default 5_000)
  """

  @poll_interval 20
  @default_idle_timeout 5_000
  @buf_size 2048

  @typedoc "Connected :socket handle (as opened by Smalt.Aoq.Transport.open/3)."
  @type socket :: :socket.socket()

  def start_link(cfg) when is_list(cfg) do
    pid = spawn_link(fn -> init(cfg) end)
    {:ok, pid}
  end

  @doc """
  The session's pinned scheduler core — the pin witness. The binding is
  set inside the process at init (a re-pin returns the prior binding)
  and stored in the process dictionary; nil when pin: nil.
  """
  @spec scheduler_id(pid) :: non_neg_integer() | nil
  def scheduler_id(pid) do
    case :erlang.process_info(pid, :dictionary) do
      {:dictionary, kw} when is_list(kw) ->
        case List.keyfind(kw, {__MODULE__, :pinned_core}, 0) do
          {_k, core} -> core
          nil -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  Fence a decoded frame against the session's bound lease
  (`Smalt.Aoq.Session.Lease.Fence`). Pure: refusals leave the lease unchanged.
  """
  @spec fence(Smalt.Aoq.Session.Lease.Fence.t(), term(), Smalt.Aoq.Frame.t()) ::
          :ok | {:error, Smalt.Aoq.Session.Lease.Fence.refusal()}
  def fence(lease, lease_id, frame), do: Smalt.Aoq.Session.Lease.Fence.check(lease, lease_id, frame)

  @doc "Stop the session process gracefully."
  @spec stop(pid) :: :ok
  def stop(pid) when is_pid(pid) do
    send(pid, :stop)
    :ok
  end

  ##

  defp init(cfg) do
    sock = Keyword.fetch!(cfg, :socket)
    owner = Keyword.fetch!(cfg, :owner)
    idle_ms = Keyword.get(cfg, :idle_timeout, @default_idle_timeout)
    handler = Keyword.get(cfg, :handler)
    handler = handler || fn payload -> send(owner, {:aoq_session_frame, payload}) end

    case pin(Keyword.get(cfg, :pin)) do
      nil ->
        loop(sock, owner, handler, idle_ms, deadline(idle_ms))

      core ->
        Process.put({__MODULE__, :pinned_core}, core)
        send(owner, {:aoq_session_pinned, core})
        loop(sock, owner, handler, idle_ms, deadline(idle_ms))
    end
  end

  # Tail-recursive recv loop (constant stack under load). The wait is a
  # blocking recvmsg with per-call timeout; `:timeout` re-arms until the
  # monotonic idle deadline lapses, then refuses typed
  # (SLEEP-CLASS: POLL-STEP — the runtime owns the wait).
  defp loop(sock, owner, handler, idle_ms, deadline) do
    receive do
      :stop ->
        _ = :socket.close(sock)
        :ok
    after
      0 ->
        case :socket.recvmsg(sock, @buf_size, 0, @poll_interval) do
          {:ok, %{iov: iovec}} ->
            payload = iovec |> List.wrap() |> :erlang.iolist_to_binary()
            handler.(payload)
            loop(sock, owner, handler, idle_ms, deadline(idle_ms))

          {:error, :timeout} ->
            if System.monotonic_time(:millisecond) >= deadline do
              done(sock, owner, {:transport_refusal, :recv_timeout})
            else
              loop(sock, owner, handler, idle_ms, deadline)
            end

          {:error, reason} ->
            done(sock, owner, {:transport_refusal, reason})

          other ->
            done(sock, owner, {:transport_refusal, other})
        end
    end
  end

  defp done(sock, owner, refusal) do
    _ = :socket.close(sock)
    send(owner, {:aoq_session_done, refusal})
    exit(:normal)
  end

  # cfg :pin — nil skips, true takes next_core(), integer pins that core.
  defp pin(nil), do: nil
  defp pin(true), do: do_pin(Smalt.Aoq.Scheduler.next_core())
  defp pin(core) when is_integer(core) and core >= 1, do: do_pin(core)

  # Set the scheduler binding inside the process; the re-pin returns the
  # prior binding — the core — which is the pin witness.
  defp do_pin(core) do
    _ = :erlang.process_flag(:scheduler, core)
    :erlang.process_flag(:scheduler, core)
  end

  defp deadline(idle_ms), do: System.monotonic_time(:millisecond) + idle_ms
end
