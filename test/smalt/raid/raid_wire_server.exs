defmodule Smalt.Raid.Test.WireServer do
  @moduledoc """
  Real HTTP server on a real `:gen_tcp` listener for the W18 burn tests. Enforces the
  cloud-shaped auth (401 no Authorization, 403 unknown/dev key or bad signature) and a
  body cap (413 over `max_body`, default 128 MiB), and stores objects on disk
  (PUT/GET/DELETE). A "blackout" is killing the listener owner; restarting with the
  same `port` and `dir` brings the cloud back with its data.
  """

  alias Smalt.Raid.WireAuth

  @max_body 128 * 1024 * 1024
  @texts %{200 => "OK", 204 => "No Content", 400 => "Bad Request", 401 => "Unauthorized",
           403 => "Forbidden", 404 => "Not Found", 413 => "Payload Too Large"}

  def max_body, do: @max_body

  def start(cloud, opts) do
    dir = Keyword.fetch!(opts, :dir)
    creds = Keyword.fetch!(opts, :creds)
    port = Keyword.get(opts, :port, 0)
    max = Keyword.get(opts, :max_body, @max_body)
    File.mkdir_p!(dir)
    parent = self()
    ref = make_ref()

    # The owner is deliberately NOT linked to the caller: `stop/1` kills it with
    # `Process.exit(pid, :kill)` (a blackout) and a link would take the test down too.
    # Leak safety comes from `watch/2` (installed immediately, before any receive that
    # can crash/time out) plus handlers being `spawn_link`ed to the owner.
    pid =
      spawn(fn ->
        Process.flag(:trap_exit, true)
        lopts = [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}, packet: :raw, backlog: 1024]

        case :gen_tcp.listen(port, lopts) do
          {:ok, ls} ->
            {:ok, p} = :inet.port(ls)
            send(parent, {ref, {:ok, p}})
            accept_loop(ls, cloud, dir, creds, max)

          {:error, r} ->
            send(parent, {ref, {:error, r}})
        end
      end)

    watch(parent, pid)

    receive do
      {^ref, {:ok, p}} ->
        {:ok, %{pid: pid, port: p, cloud: cloud, dir: dir, creds: creds, max: max}}

      {^ref, {:error, r}} ->
        {:error, r}
    after
      5_000 ->
        Process.exit(pid, :kill)
        {:error, :listen_timeout}
    end
  end

  @doc "Kills the listener owner when `parent` exits (restarted servers never outlive the test)."
  def watch(parent, pid) do
    # Monitor-only guardian: must outlive `parent` to kill `pid`, so it cannot be linked.
    spawn(fn ->
      m = Process.monitor(parent)
      o = Process.monitor(pid)

      receive do
        {:DOWN, ^m, _, _, _} -> Process.exit(pid, :kill)
        {:DOWN, ^o, _, _, _} -> :ok
      end
    end)

    :ok
  end

  def url(%{port: port}), do: "http://127.0.0.1:#{port}"

  def stop(%{pid: pid, port: port}) do
    mref = Process.monitor(pid)
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^mref, _, _, _} -> :ok
    after
      5_000 -> {:error, :kill_timeout}
    end

    await_closed(port, System.monotonic_time(:millisecond) + 5_000)
  end

  def restart(server), do: start(server.cloud, dir: server.dir, creds: server.creds, port: server.port, max_body: server.max)

  def file_for(%{dir: dir}, path), do: Path.join(dir, Base.url_encode64(path, padding: false))

  @doc "Number of stored objects whose request path ends with `suffix`."
  def count_objects(%{dir: dir}, suffix) do
    dir
    |> File.ls!()
    |> Enum.count(fn name ->
      case Base.url_decode64(name, padding: false) do
        {:ok, path} -> String.ends_with?(path, suffix)
        :error -> false
      end
    end)
  end

  defp await_closed(port, deadline) do
    case :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 200) do
      {:ok, s} ->
        :gen_tcp.close(s)
        if System.monotonic_time(:millisecond) < deadline, do: await_closed(port, deadline), else: {:error, :still_listening}

      {:error, _} ->
        :ok
    end
  end

  defp accept_loop(ls, cloud, dir, creds, max) do
    case :gen_tcp.accept(ls) do
      {:ok, sock} ->
        h = spawn_link(fn -> receive do :go -> handle(sock, cloud, dir, creds, max) end end)
        :ok = :gen_tcp.controlling_process(sock, h)
        send(h, :go)
        flush_exits()
        accept_loop(ls, cloud, dir, creds, max)

      {:error, _} ->
        :ok
    end
  end

  # Owner traps exits so a crashing linked handler cannot take the listener down.
  defp flush_exits do
    receive do
      {:EXIT, _, _} -> flush_exits()
    after
      0 -> :ok
    end
  end

  defp handle(sock, cloud, dir, creds, max) do
    with {:ok, head, rest} <- read_head(sock, <<>>) do
      [request_line | header_lines] = String.split(head, "\r\n")
      [method, path | _] = String.split(request_line, " ")

      headers =
        for line <- header_lines, [k, v] <- [String.split(line, ":", parts: 2)], into: %{}, do: {String.downcase(k), String.trim(v)}

      len = (Integer.parse(Map.get(headers, "content-length", "0")) |> elem(0))
      lookup = fn id -> Map.fetch(creds, id) end

      req = %{
        method: method,
        host: Map.get(headers, "host", ""),
        path: path,
        content_sha256: Map.get(headers, "x-content-sha256", ""),
        content_length: len,
        date: ""
      }

      case WireAuth.verify(cloud, lookup, req, headers) do
        {:error, status} ->
          if len <= max, do: _ = read_body(sock, rest, len)
          reply(sock, status, <<>>)

        :ok when len > max ->
          reply(sock, 413, <<>>)

        :ok ->
          case read_body(sock, rest, len) do
            {:ok, body} -> route(sock, dir, method, path, headers, body)
            _ -> reply(sock, 400, <<>>)
          end
      end
    else
      _ -> :gen_tcp.close(sock)
    end
  end

  defp route(sock, dir, "PUT", path, headers, body) do
    if WireAuth.sha256_hex(body) == Map.get(headers, "x-content-sha256") do
      file = Path.join(dir, Base.url_encode64(path, padding: false))
      tmp = file <> ".tmp#{System.unique_integer([:positive])}"
      File.write!(tmp, body)
      File.rename!(tmp, file)
      reply(sock, 200, <<>>)
    else
      reply(sock, 400, <<>>)
    end
  end

  defp route(sock, dir, "GET", path, _headers, _body) do
    case File.read(Path.join(dir, Base.url_encode64(path, padding: false))) do
      {:ok, bin} -> reply(sock, 200, bin)
      {:error, _} -> reply(sock, 404, <<>>)
    end
  end

  defp route(sock, dir, "DELETE", path, _headers, _body) do
    _ = File.rm(Path.join(dir, Base.url_encode64(path, padding: false)))
    reply(sock, 204, <<>>)
  end

  defp route(sock, _dir, _method, _path, _headers, _body), do: reply(sock, 400, <<>>)

  defp read_head(_sock, acc) when byte_size(acc) > 65_536, do: {:error, :head_too_large}

  defp read_head(sock, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [head, rest] ->
        {:ok, head, rest}

      [_] ->
        case :gen_tcp.recv(sock, 0, 10_000) do
          {:ok, data} -> read_head(sock, acc <> data)
          {:error, r} -> {:error, r}
        end
    end
  end

  defp read_body(_sock, rest, len) when byte_size(rest) >= len, do: {:ok, binary_part(rest, 0, len)}

  defp read_body(sock, rest, len) do
    case :gen_tcp.recv(sock, len - byte_size(rest), 10_000) do
      {:ok, more} -> {:ok, rest <> more}
      {:error, r} -> {:error, r}
    end
  end

  defp reply(sock, status, body) do
    head = "HTTP/1.1 #{status} #{Map.fetch!(@texts, status)}\r\ncontent-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n"
    :gen_tcp.send(sock, [head, body])
    :gen_tcp.close(sock)
  end
end

defmodule Smalt.Raid.Test.ImdsServer do
  @moduledoc "Real-socket IMDS stand-in: 200 on the spot instance-action path once `set(srv, true)`."

  def start do
    parent = self()
    ref = make_ref()

    # Owner is unlinked from the caller (stop/1 kills it); the flag Agent and handlers are
    # linked to the owner so killing the owner reaps them, and `watch/2` covers caller death.
    pid =
      spawn(fn ->
        Process.flag(:trap_exit, true)
        {:ok, flag} = Agent.start_link(fn -> false end)
        {:ok, ls} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}, backlog: 256])
        {:ok, p} = :inet.port(ls)
        send(parent, {ref, p, flag})
        loop(ls, flag)
      end)

    Smalt.Raid.Test.WireServer.watch(parent, pid)

    receive do
      {^ref, p, flag} ->
        {:ok, %{pid: pid, port: p, flag: flag}}
    after
      5_000 ->
        Process.exit(pid, :kill)
        {:error, :listen_timeout}
    end
  end

  def url(%{port: port}), do: "http://127.0.0.1:#{port}"
  def set(%{flag: flag}, value), do: Agent.update(flag, fn _ -> value end)

  def stop(%{pid: pid, flag: flag}) do
    mref = Process.monitor(pid)
    fref = Process.monitor(flag)
    Process.exit(pid, :kill)

    # Killing the owner reaps the linked flag Agent; await both observably.
    for r <- [mref, fref] do
      receive do
        {:DOWN, ^r, _, _, _} -> :ok
      after
        5_000 -> :ok
      end
    end

    :ok
  end

  defp flush_exits do
    receive do
      {:EXIT, _, _} -> flush_exits()
    after
      0 -> :ok
    end
  end

  defp loop(ls, flag) do
    case :gen_tcp.accept(ls) do
      {:ok, sock} ->
        h = spawn_link(fn -> receive do :go -> handle(sock, flag) end end)
        :ok = :gen_tcp.controlling_process(sock, h)
        send(h, :go)
        flush_exits()
        loop(ls, flag)

      {:error, _} ->
        :ok
    end
  end

  defp handle(sock, flag) do
    case :gen_tcp.recv(sock, 0, 5_000) do
      {:ok, data} ->
        preempt? = Agent.get(flag, & &1) and String.contains?(data, "/latest/meta-data/spot/instance-action")

        {status, text, body} =
          if preempt?,
            do: {200, "OK", ~s({"action":"terminate"})},
            else: {404, "Not Found", <<>>}

        :gen_tcp.send(sock, "HTTP/1.1 #{status} #{text}\r\ncontent-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n" <> body)
        :gen_tcp.close(sock)

      _ ->
        :gen_tcp.close(sock)
    end
  end
end

defmodule Smalt.Raid.Test.Fleet do
  @moduledoc "Four real wire servers (aws/azure/gcp/oci) with distinct credentials."

  alias Smalt.Raid.Test.WireServer

  @clouds [:aws, :azure, :gcp, :oci]

  def clouds, do: @clouds

  def creds(:aws), do: %{access_key: "AKIAOMNIBUSW18AWS", secret: "aws-secret-w18"}
  def creds(:azure), do: %{access_key: "omnibusw18acct", secret: Base.encode64("azure-secret-w18-key")}
  def creds(:gcp), do: %{access_key: "GOOGOMNIBUSW18", secret: "gcp-secret-w18"}
  def creds(:oci), do: %{access_key: "ocid1.tenancy.w18/ocid1.user.w18/aa:bb", secret: "oci-secret-w18"}

  def start(root) do
    servers =
      Map.new(@clouds, fn cloud ->
        c = creds(cloud)

        {:ok, srv} =
          WireServer.start(cloud, dir: Path.join(root, Atom.to_string(cloud)), creds: %{c.access_key => c.secret})

        {cloud, srv}
      end)

    %{servers: servers, endpoints: endpoints(servers)}
  end

  def endpoints(servers) do
    Map.new(servers, fn {cloud, srv} -> {cloud, Map.put(creds(cloud), :url, WireServer.url(srv))} end)
  end

  def stop_cloud(%{servers: servers} = fleet, cloud) do
    :ok = WireServer.stop(Map.fetch!(servers, cloud))
    fleet
  end

  def start_cloud(%{servers: servers} = fleet, cloud) do
    {:ok, srv} = WireServer.restart(Map.fetch!(servers, cloud))
    %{fleet | servers: Map.put(servers, cloud, srv)}
  end

  def stop_all(%{servers: servers}) do
    Enum.each(servers, fn {_, srv} -> WireServer.stop(srv) end)
  end

  def tmp_root(tag) do
    Path.join(System.tmp_dir!(), "omnibus_w18_#{tag}_#{System.unique_integer([:positive])}")
  end

  @doc "Bounded deadline poll on an observable: returns the truthy value or `:timeout`."
  def until(fun, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_until(fun, deadline)
  end

  defp do_until(fun, deadline) do
    case fun.() do
      v when v in [nil, false] ->
        if System.monotonic_time(:millisecond) < deadline do
          :erlang.yield()
          do_until(fun, deadline)
        else
          :timeout
        end

      v ->
        v
    end
  end
end
