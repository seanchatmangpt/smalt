defmodule Smalt.Storage.ShmRing do
  @moduledoc """
  Portable `MAP_SHARED` shared-memory ring buffer (`ShmRing`) over an isolated
  C11 POSIX Port (`native/shm_ring/smalt_shm_port.c`).

  Wire layout matches `arcus/internal/ringbuf/shm_ring.go` byte-for-byte:
  - `1024`-byte header (`Head` at 0, `Tail` at 128, counters at 256..296)
  - `slots * frame_bytes` (`frame_bytes >= 64`, multiple of `64`) starting at offset `1024`.

  Directory selection (`shm_dir/0`):
  1. `SMALT_SHM_DIR` env var (if set and non-empty)
  2. `"/dev/shm"` on Linux `tmpfs` when present and writable
  3. `System.tmp_dir!()` (`$TMPDIR` on macOS Darwin where `/dev/shm` is absent).

  The compiled C11 Port binary is stored inside `Mix.Project.app_path()`
  (`_build/<env>/lib/smalt/priv/smalt_shm_port`) so the source tree remains clean
  of compiled binaries.
  """

  use GenServer

  require Logger

  @shm_header_offset 1024
  @default_frame_bytes 4096
  @default_slots 64

  @op_open 1
  @op_push 2
  @op_pop 3
  @op_stats 4
  @op_close 5

  # --- Directory & Compiler Resolution ---

  @doc """
  Resolves the portable shared-memory directory (`/dev/shm` on Linux,
  `$TMPDIR` fallback on macOS Darwin, or `SMALT_SHM_DIR` override).
  """
  @spec shm_dir() :: Path.t()
  def shm_dir do
    case System.get_env("SMALT_SHM_DIR") do
      dir when is_binary(dir) and dir != "" ->
        File.mkdir_p!(dir)
        Path.expand(dir)

      _ ->
        if File.dir?("/dev/shm") and writable_dir?("/dev/shm") do
          "/dev/shm"
        else
          System.tmp_dir!()
        end
    end
  end

  @doc "Returns the compiled Port executable path inside `_build` (or tmp fallback)."
  @spec port_binary_path() :: Path.t()
  def port_binary_path do
    base =
      if Code.ensure_loaded?(Mix.Project) do
        Path.join(Mix.Project.app_path(), "priv")
      else
        Path.join(System.tmp_dir!(), "smalt_shm_port_bin")
      end

    Path.join(base, "smalt_shm_port")
  end

  @doc "Compiles `native/shm_ring/smalt_shm_port.c` into `port_binary_path/0` if needed."
  @spec ensure_port_compiled!() :: Path.t()
  def ensure_port_compiled! do
    src = Path.expand("native/shm_ring/smalt_shm_port.c", project_root())
    bin = port_binary_path()

    if needs_compile?(src, bin) do
      File.mkdir_p!(Path.dirname(bin))

      cc =
        System.find_executable("cc") || System.find_executable("clang") ||
          raise("No C compiler found")

      tmp = "#{bin}.tmp-#{System.pid()}-#{System.unique_integer([:positive, :monotonic])}"

      task =
        Task.async(fn ->
          System.cmd(cc, ["-O2", "-std=c11", "-Wall", "-Wextra", src, "-o", tmp],
            stderr_to_stdout: true
          )
        end)

      {out, status} =
        case Task.yield(task, 60_000) || Task.shutdown(task, :brutal_kill) do
          {:ok, result} ->
            result

          {:exit, reason} ->
            File.rm(tmp)
            raise "Compiler task exited while compiling smalt_shm_port: #{inspect(reason)}"

          nil ->
            File.rm(tmp)
            raise "Timed out compiling smalt_shm_port after 60s"
        end

      if status != 0 do
        File.rm(tmp)
        raise "Failed to compile smalt_shm_port (#{status}): #{out}"
      end

      case sync_file(tmp) do
        :ok ->
          :ok

        {:error, reason} ->
          File.rm(tmp)
          raise "Failed to sync compiled smalt_shm_port #{tmp}: #{inspect(reason)}"
      end

      case File.rename(tmp, bin) do
        :ok ->
          sync_dir(Path.dirname(bin))
          :ok

        {:error, reason} ->
          File.rm(tmp)
          raise "Failed to install compiled smalt_shm_port to #{bin}: #{inspect(reason)}"
      end
    end

    bin
  end

  # --- Client API ---

  @doc """
  Creates (or opens with `create: false`) a `MAP_SHARED` `ShmRing` arena.

  Options:
  - `:path` (defaults to unique file in `shm_dir/0`)
  - `:slots` (default `#{@default_slots}`)
  - `:frame_bytes` (default `#{@default_frame_bytes}`, multiple of 64)
  - `:create` (default `true`; `false` attaches to an existing arena)
  - `:unlink_on_stop` (default `true` when `:create` is true, `false` otherwise)
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  @spec stop(GenServer.server()) :: :ok
  def stop(server) do
    if is_pid(server) and not Process.alive?(server) do
      :ok
    else
      try do
        GenServer.stop(server, :shutdown, 5_000)
      catch
        :exit, :noproc ->
          :ok

        :exit, {:noproc, _} ->
          :ok

        :exit, reason ->
          Logger.warning(
            "ShmRing.stop exited unexpectedly: #{inspect(Smalt.SafeLog.reason_class(reason))}"
          )

          :ok
      end
    end
  end

  @doc "Returns `%{path, slots, frame_bytes, total_bytes, header_offset}`."
  @spec info(GenServer.server()) :: map()
  def info(server), do: GenServer.call(server, :info)

  @doc "Pushes an exact `frame_bytes` frame into the `MAP_SHARED` ring."
  @spec push_raw(GenServer.server(), binary()) :: :ok | {:error, :full | term()}
  def push_raw(server, frame) when is_binary(frame) do
    GenServer.call(server, {:push_raw, frame})
  end

  @doc "Pops an exact `frame_bytes` frame from the `MAP_SHARED` ring."
  @spec pop_raw(GenServer.server()) :: {:ok, binary()} | {:error, :empty | term()}
  def pop_raw(server) do
    GenServer.call(server, :pop_raw)
  end

  @doc """
  Pushes a variable-length payload (`<= frame_bytes - 4`) into the ring framed as
  `<<len::32-little, payload::binary, zero_pad::binary>>` aligned to `frame_bytes`.
  """
  @spec push_packet(GenServer.server(), binary()) ::
          :ok | {:error, :full | :frame_too_large | term()}
  def push_packet(server, payload) when is_binary(payload) do
    GenServer.call(server, {:push_packet, payload})
  end

  @doc "Pops a length-prefixed packet written by `push_packet/2`."
  @spec pop_packet(GenServer.server()) :: {:ok, binary()} | {:error, :empty | term()}
  def pop_packet(server) do
    GenServer.call(server, :pop_packet)
  end

  @doc "Reads atomic ring cursors and telemetry counters from the `MAP_SHARED` header."
  @spec stats(GenServer.server()) :: {:ok, map()} | {:error, term()}
  def stats(server) do
    GenServer.call(server, :stats)
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(opts) do
    slots = Keyword.get(opts, :slots, @default_slots)
    frame_bytes = Keyword.get(opts, :frame_bytes, @default_frame_bytes)
    create? = Keyword.get(opts, :create, true)
    unlink_on_stop? = Keyword.get(opts, :unlink_on_stop, create?)

    path =
      Keyword.get_lazy(opts, :path, fn ->
        Path.join(
          shm_dir(),
          "smalt_shm_#{System.pid()}_#{System.unique_integer([:positive, :monotonic])}.ring"
        )
      end)

    cond do
      not (is_integer(slots) and slots >= 1) ->
        {:stop, :invalid_slots}

      not (is_integer(frame_bytes) and frame_bytes >= 64 and rem(frame_bytes, 64) == 0) ->
        {:stop, :invalid_frame_bytes}

      true ->
        bin = ensure_port_compiled!()

        port =
          Port.open({:spawn_executable, bin}, [
            :binary,
            {:packet, 4},
            :exit_status,
            :use_stdio
          ])

        create_byte = if create?, do: 1, else: 0

        open_req =
          <<@op_open, create_byte, slots::32-little, frame_bytes::32-little, path::binary>>

        case rpc(port, open_req) do
          {:ok, <<0>>} ->
            {:ok,
             %{
               port: port,
               path: path,
               slots: slots,
               frame_bytes: frame_bytes,
               total_bytes: @shm_header_offset + slots * frame_bytes,
               unlink_on_stop?: unlink_on_stop?
             }}

          {:ok, <<1, reason::binary>>} ->
            safe_close_port(port)
            {:stop, {:shm_open_failed, reason}}

          {:error, reason} ->
            safe_close_port(port)
            {:stop, {:shm_open_failed, reason}}
        end
    end
  end

  @impl true
  def terminate(_reason, state) do
    _ = rpc(state.port, <<@op_close>>, 500)
    safe_close_port(state.port)

    if state.unlink_on_stop? do
      File.rm(state.path)
    end

    :ok
  end

  @impl true
  def handle_call(:info, _from, state) do
    {:reply,
     %{
       path: state.path,
       slots: state.slots,
       frame_bytes: state.frame_bytes,
       total_bytes: state.total_bytes,
       header_offset: @shm_header_offset
     }, state}
  end

  def handle_call({:push_raw, frame}, _from, %{frame_bytes: fb} = state) do
    if byte_size(frame) != fb do
      {:reply, {:error, {:frame_length_mismatch, byte_size(frame), fb}}, state}
    else
      case rpc(state.port, <<@op_push, frame::binary>>) do
        {:ok, <<0>>} -> {:reply, :ok, state}
        {:ok, <<2>>} -> {:reply, {:error, :full}, state}
        {:ok, <<1, msg::binary>>} -> {:reply, {:error, msg}, state}
        {:error, :port_closed} = err -> {:stop, :port_closed, err, state}
        {:error, _} = err -> {:reply, err, state}
      end
    end
  end

  def handle_call(:pop_raw, _from, state) do
    case rpc(state.port, <<@op_pop>>) do
      {:ok, <<0, frame::binary>>} -> {:reply, {:ok, frame}, state}
      {:ok, <<3>>} -> {:reply, {:error, :empty}, state}
      {:ok, <<1, msg::binary>>} -> {:reply, {:error, msg}, state}
      {:error, :port_closed} = err -> {:stop, :port_closed, err, state}
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:push_packet, payload}, _from, %{frame_bytes: fb} = state) do
    plen = byte_size(payload)

    if plen + 4 > fb do
      {:reply, {:error, :frame_too_large}, state}
    else
      pad_len = fb - 4 - plen
      frame = <<plen::32-little, payload::binary, 0::size(pad_len * 8)>>

      case rpc(state.port, <<@op_push, frame::binary>>) do
        {:ok, <<0>>} -> {:reply, :ok, state}
        {:ok, <<2>>} -> {:reply, {:error, :full}, state}
        {:ok, <<1, msg::binary>>} -> {:reply, {:error, msg}, state}
        {:error, :port_closed} = err -> {:stop, :port_closed, err, state}
        {:error, _} = err -> {:reply, err, state}
      end
    end
  end

  def handle_call(:pop_packet, _from, %{frame_bytes: fb} = state) do
    case rpc(state.port, <<@op_pop>>) do
      {:ok, <<0, plen::32-little, rest::binary>>}
      when plen + 4 <= fb and byte_size(rest) >= plen ->
        {:reply, {:ok, binary_part(rest, 0, plen)}, state}

      {:ok, <<0, _::binary>>} ->
        {:stop, :corrupt_packet_frame, {:error, :corrupt_packet_frame}, state}

      {:ok, <<3>>} ->
        {:reply, {:error, :empty}, state}

      {:ok, <<1, msg::binary>>} ->
        {:reply, {:error, msg}, state}

      {:error, :port_closed} = err ->
        {:stop, :port_closed, err, state}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call(:stats, _from, state) do
    case rpc(state.port, <<@op_stats>>) do
      {:ok,
       <<0, head::64-little, tail::64-little, total_sent::64-little, total_adm::64-little,
         total_ref::64-little, total_pruned::64-little, total_cleared::64-little>>} ->
        {:reply,
         {:ok,
          %{
            head: head,
            tail: tail,
            len: head - tail,
            total_sent: total_sent,
            total_adm: total_adm,
            total_ref: total_ref,
            total_pruned: total_pruned,
            total_cleared: total_cleared
          }}, state}

      {:ok, <<1, msg::binary>>} ->
        {:reply, {:error, msg}, state}

      {:error, :port_closed} = err ->
        {:stop, :port_closed, err, state}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  @impl true
  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    {:stop, {:port_exited, status}, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # --- Helpers ---

  defp rpc(port, req, timeout \\ 5_000) do
    try do
      true = Port.command(port, req)

      receive do
        {^port, {:data, data}} -> {:ok, data}
        {^port, {:exit_status, status}} -> {:error, {:port_exited, status}}
      after
        timeout -> {:error, :port_timeout}
      end
    rescue
      ArgumentError -> {:error, :port_closed}
    end
  end

  defp safe_close_port(port) do
    if Port.info(port) != nil, do: Port.close(port)
    :ok
  catch
    kind, reason ->
      Logger.warning(
        "Smalt.Storage.ShmRing failed to close port: kind=#{inspect(kind)} reason_class=#{inspect(Smalt.SafeLog.reason_class(reason))}"
      )

      :ok
  end

  defp writable_dir?(dir) do
    probe = Path.join(dir, ".smalt_shm_probe_#{System.unique_integer([:positive])}")

    case File.write(probe, <<>>) do
      :ok ->
        File.rm(probe)
        true

      _ ->
        false
    end
  end

  defp needs_compile?(src, bin) do
    case {File.stat(src, time: :posix), File.stat(bin, time: :posix)} do
      {{:ok, %{mtime: src_mtime}}, {:ok, %{mtime: bin_mtime}}} -> src_mtime > bin_mtime
      {{:ok, _}, {:error, _}} -> true
      _ -> false
    end
  end

  defp project_root do
    if Code.ensure_loaded?(Mix.Project) do
      Mix.Project.app_path()
      |> Path.join("../../../../")
      |> Path.expand()
    else
      File.cwd!()
    end
  end

  defp sync_file(path) do
    case :file.open(String.to_charlist(path), [:read, :raw]) do
      {:ok, fd} ->
        res =
          case :file.sync(fd) do
            :ok ->
              :ok

            {:error, reason} when reason in [:einval, :erofs, :ebadf, :enotsup] ->
              :ok

            {:error, reason} ->
              Logger.warning(
                "Smalt.Storage.ShmRing: sync_file failed for #{path}: #{inspect(reason)}"
              )

              {:error, reason}
          end

        _ = :file.close(fd)
        res

      {:error, reason} ->
        Logger.warning(
          "Smalt.Storage.ShmRing: sync_file open failed for #{path}: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp sync_dir(dir) do
    case :file.open(String.to_charlist(dir), [:read, :raw, :directory]) do
      {:ok, fd} ->
        case :file.sync(fd) do
          :ok ->
            :ok

          {:error, reason} when reason in [:einval, :erofs, :ebadf, :enotsup] ->
            :ok

          {:error, reason} ->
            Logger.warning("Smalt.Storage.ShmRing: sync_dir failed for #{dir}: #{inspect(reason)}")
        end

        _ = :file.close(fd)
        :ok

      _ ->
        :ok
    end
  end
end
