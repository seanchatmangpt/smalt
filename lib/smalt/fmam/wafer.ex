defmodule Smalt.Fmam.Wafer do
  @moduledoc """
  Fail-closed BEAM host for `fmam.wasm` over the 5-pin ABI
  (`fmam_alloc`, `fmam_free`, `fmam_call`, `fmam_verify`, `fmam_tick`, `memory`).

  The wasm is located by `resolve_paths/1`: start option > `FMAM_WASM_PATH` >
  `config :smalt, :fmam_wasm_path` > `priv/fmam/fmam.wasm` in the app dir. The first
  candidate that is a regular file wins; if none exists the host refuses with
  `{:fmam_wasm_unavailable, searched_paths}`. There is no hardcoded host path.

  Admission laws enforced before instantiation:
  1. Verifies the `.wasm` SHA-256 against `SHA256SUMS` (start option >
     `FMAM_SHA256SUMS_PATH` > `config :smalt, :fmam_sha256sums_path` >
     `priv/fmam/SHA256SUMS`); refusal is `{:fmam_sha256sums_unavailable, searched_paths}`.
  2. Uses `Wasmex.Store.new_wasi(%Wasmex.Wasi.WasiOptions{})` with zero preopened
     directories, zero args, and zero env vars (zero host FS/network egress).
  3. Validates `Wasmex.Module.imports/1` strictly against the 28-symbol
     `wasi_snapshot_preview1` allowlist (`0` sockets) and verifies all 6 ABI exports.
  4. Caches serialized Wasmtime artifacts in `System.tmp_dir!()` keyed by SHA-256.
  """

  use GenServer

  require Logger

  import Bitwise

  alias Smalt.Storage.AOD

  @fmam_magic "FMAM"
  @fmam_header_len 64
  @fmam_alloc_align 64

  @wasi_namespace "wasi_snapshot_preview1"
  @wasi_allowlist MapSet.new(~w(
    clock_time_get
    environ_get
    environ_sizes_get
    fd_close
    fd_datasync
    fd_fdstat_get
    fd_fdstat_set_flags
    fd_filestat_get
    fd_filestat_set_size
    fd_pread
    fd_prestat_dir_name
    fd_prestat_get
    fd_pwrite
    fd_read
    fd_readdir
    fd_seek
    fd_write
    path_create_directory
    path_filestat_get
    path_open
    path_readlink
    path_remove_directory
    path_rename
    path_unlink_file
    poll_oneoff
    proc_exit
    random_get
    sched_yield
  ))

  @required_exports ~w(memory fmam_alloc fmam_free fmam_call fmam_verify fmam_tick)

  # --- Public API ---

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
        :exit, reason when reason in [:noproc, :normal, :shutdown] ->
          :ok

        :exit, {:noproc, _} ->
          :ok

        :exit, reason ->
          Logger.warning(
            "Smalt.Fmam.Wafer.stop/1 unexpected exit for #{inspect(server)}: reason_class=#{inspect(safe_reason_class(reason))}"
          )

          :ok
      end
    end
  end

  @doc "Returns the verified wafer metadata (sha256, wasm_path, import_count, exports)."
  @spec metadata(GenServer.server()) :: {:ok, map()}
  def metadata(server), do: GenServer.call(server, :metadata)

  @doc "Calls `fmam_call(op_u16, input)` and decodes the 64B `FmamResponseHeader` + payload."
  @spec call(GenServer.server(), non_neg_integer(), binary(), timeout()) ::
          {:ok, map()} | {:error, term()}
  def call(server, op_u16, input \\ <<>>, timeout \\ 30_000)
      when is_integer(op_u16) and op_u16 >= 0 and op_u16 <= 0xFFFF and is_binary(input) do
    GenServer.call(server, {:call, op_u16, input}, timeout)
  end

  @doc "Calls `fmam_tick(session_id, op_u16, signal, now_ns)` and decodes the response."
  @spec tick(
          GenServer.server(),
          non_neg_integer(),
          non_neg_integer(),
          binary(),
          non_neg_integer(),
          timeout()
        ) ::
          {:ok, map()} | {:error, term()}
  def tick(server, session_id, op_u16, signal \\ <<>>, now_ns \\ 0, timeout \\ 30_000)
      when is_integer(session_id) and session_id >= 0 and
             is_integer(op_u16) and op_u16 >= 0 and op_u16 <= 0xFFFF and
             is_binary(signal) and is_integer(now_ns) and now_ns >= 0 do
    GenServer.call(server, {:tick, session_id, op_u16, signal, now_ns}, timeout)
  end

  @doc """
  Calls `fmam_verify(witness, trust_root)` returning `{:ok, code}` (`0` = Ok,
  `0xE503` = RefusedWitnessInvalid, `0xE508` = RefusedExecutionError, etc.).
  """
  @spec verify(GenServer.server(), binary(), binary() | nil, timeout()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def verify(server, witness, trust_root \\ nil, timeout \\ 30_000)
      when is_binary(witness) and
             (is_nil(trust_root) or (is_binary(trust_root) and byte_size(trust_root) == 32)) do
    GenServer.call(server, {:verify, witness, trust_root}, timeout)
  end

  @doc "Exposes the canonical 28-symbol WASI allowlist."
  @spec wasi_allowlist() :: MapSet.t(String.t())
  def wasi_allowlist, do: @wasi_allowlist

  # --- GenServer Callbacks ---

  @impl true
  def init(opts) do
    engine = Wasmex.Engine.default()

    with {:ok, {wasm_path, sums_path}} <- resolve_paths(opts),
         {:ok, wasm_bytes} <- File.read(wasm_path),
         {:ok, sha256} <- verify_sha256sums(wasm_bytes, wasm_path, sums_path),
         {:ok, store} <- Wasmex.Store.new_wasi(%Wasmex.Wasi.WasiOptions{}, nil, engine),
         {:ok, module} <- load_or_compile_module(store, engine, wasm_bytes, sha256, opts),
         imports = Wasmex.Module.imports(module),
         :ok <- validate_imports(imports),
         exports = Wasmex.Module.exports(module),
         :ok <- validate_exports(exports),
         {:ok, instance} <- Wasmex.start_link(%{store: store, module: module, imports: %{}}),
         {:ok, memory} <- Wasmex.memory(instance) do
      {:ok,
       %{
         store: store,
         module: module,
         instance: instance,
         memory: memory,
         sha256: sha256,
         wasm_path: wasm_path,
         imports: imports,
         exports: Map.keys(exports)
       }}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def terminate(_reason, %{instance: instance}) when is_pid(instance) do
    if Process.alive?(instance), do: GenServer.stop(instance, :shutdown, 2_000)
    :ok
  catch
    :exit, reason when reason in [:noproc, :normal, :shutdown] ->
      :ok

    :exit, {:noproc, _} ->
      :ok

    :exit, reason ->
      Logger.warning(
        "Smalt.Fmam.Wafer.terminate/2 unexpected exit stopping instance #{inspect(instance)}: reason_class=#{inspect(safe_reason_class(reason))}"
      )

      :ok
  end

  def terminate(_reason, _state), do: :ok

  @impl true
  def handle_call(:metadata, _from, state) do
    wasi_imports = state.imports |> Map.get(@wasi_namespace, %{}) |> Map.keys() |> Enum.sort()

    {:reply,
     {:ok,
      %{
        sha256: state.sha256,
        wasm_path: state.wasm_path,
        wasi_import_count: length(wasi_imports),
        wasi_imports: wasi_imports,
        exports: Enum.sort(state.exports)
      }}, state}
  end

  def handle_call({:call, op_u16, input}, _from, state) do
    reply = run_packed_call(state, "fmam_call", [op_u16], input)
    {:reply, reply, state}
  end

  def handle_call({:tick, session_id, op_u16, signal, now_ns}, _from, state) do
    reply =
      with {:ok, {in_ptr, in_len}} <- alloc_and_write(state, signal) do
        try do
          case Wasmex.call_function(state.instance, "fmam_tick", [
                 session_id,
                 op_u16,
                 in_ptr,
                 in_len,
                 now_ns
               ]) do
            {:ok, [raw_packed]} -> read_and_free_response(state, raw_packed)
            {:error, reason} -> {:error, reason}
          end
        after
          free_if_nonzero(state, in_ptr, in_len)
        end
      end

    {:reply, reply, state}
  end

  def handle_call({:verify, witness, trust_root}, _from, state) do
    reply = run_verify(state, witness, trust_root)
    {:reply, reply, state}
  end

  # --- Admission Helpers ---

  @doc """
  Resolves `{wasm_path, sha256sums_path}` (option > env > app env > app priv dir).

  Returns a typed refusal listing every searched path when a file is missing.
  """
  @spec resolve_paths(keyword()) ::
          {:ok, {String.t(), String.t()}}
          | {:error, {:fmam_wasm_unavailable | :fmam_sha256sums_unavailable, [String.t()]}}
  def resolve_paths(opts \\ []) do
    with {:ok, wasm} <-
           first_regular(
             :fmam_wasm_unavailable,
             [
               opts[:wasm_path],
               System.get_env("FMAM_WASM_PATH"),
               Application.get_env(:smalt, :fmam_wasm_path),
               priv_path("fmam.wasm")
             ]
           ),
         {:ok, sums} <-
           first_regular(
             :fmam_sha256sums_unavailable,
             [
               opts[:sha256sums_path],
               System.get_env("FMAM_SHA256SUMS_PATH"),
               Application.get_env(:smalt, :fmam_sha256sums_path),
               priv_path("SHA256SUMS")
             ]
           ) do
      {:ok, {wasm, sums}}
    end
  end

  defp priv_path(name) do
    Path.join(Application.app_dir(:smalt, "priv/fmam"), name)
  rescue
    ArgumentError -> nil
  end

  defp first_regular(tag, candidates) do
    searched = candidates |> Enum.reject(&(&1 in [nil, ""])) |> Enum.map(&to_string/1)

    case Enum.find(searched, &File.regular?/1) do
      nil -> {:error, {tag, searched}}
      path -> {:ok, path}
    end
  end

  defp verify_sha256sums(wasm_bytes, wasm_path, sums_path) do
    actual = Base.encode16(:crypto.hash(:sha256, wasm_bytes), case: :lower)

    with {:ok, content} <- File.read(sums_path),
         {:ok, expected} <- find_expected_digest(content, Path.basename(wasm_path)) do
      if actual == expected do
        {:ok, actual}
      else
        {:error, {:sha256_mismatch, expected, actual}}
      end
    else
      {:error, _} = err -> err
    end
  end

  defp find_expected_digest(content, basename) do
    entries =
      content
      |> String.split("\n", trim: true)
      |> Enum.flat_map(fn line ->
        case String.split(String.trim(line), ~r/\s+/, parts: 2) do
          [hex, file] -> [{String.downcase(hex), String.trim(file)}]
          _ -> []
        end
      end)

    match =
      Enum.find(entries, fn {_hex, file} ->
        file == "dist/#{basename}" or Path.basename(file) == basename
      end)

    case match do
      {hex, _file} when byte_size(hex) == 64 -> {:ok, hex}
      _ -> {:error, :sha256sums_entry_not_found}
    end
  end

  defp load_or_compile_module(store, engine, wasm_bytes, sha256, opts) do
    cache_enabled? = Keyword.get(opts, :cache_module, true)
    cache_path = Path.join(System.tmp_dir!(), "smalt_fmam_#{sha256}.cwasm")

    if cache_enabled? and File.regular?(cache_path) do
      case File.read(cache_path) do
        {:ok, serialized} ->
          case Wasmex.Module.unsafe_deserialize(serialized, engine) do
            {:ok, _module} = ok -> ok
            _ -> compile_and_cache(store, wasm_bytes, cache_path, cache_enabled?)
          end

        _ ->
          compile_and_cache(store, wasm_bytes, cache_path, cache_enabled?)
      end
    else
      compile_and_cache(store, wasm_bytes, cache_path, cache_enabled?)
    end
  end

  defp compile_and_cache(store, wasm_bytes, cache_path, cache_enabled?) do
    with {:ok, module} <- Wasmex.Module.compile(store, wasm_bytes) do
      if cache_enabled? do
        case Wasmex.Module.serialize(module) do
          {:ok, serialized} -> _ = AOD.atomic_write(cache_path, serialized)
          _ -> :ok
        end
      end

      {:ok, module}
    end
  end

  defp validate_imports(imports) when is_map(imports) do
    namespaces = Map.keys(imports)

    cond do
      namespaces == [] ->
        :ok

      namespaces != [@wasi_namespace] ->
        {:error, {:disallowed_import_namespaces, namespaces}}

      true ->
        syms = imports |> Map.fetch!(@wasi_namespace) |> Map.keys() |> MapSet.new()
        disallowed = MapSet.difference(syms, @wasi_allowlist)

        if MapSet.size(disallowed) == 0 do
          :ok
        else
          {:error, {:disallowed_wasi_imports, MapSet.to_list(disallowed)}}
        end
    end
  end

  defp validate_exports(exports) when is_map(exports) do
    missing = Enum.reject(@required_exports, &Map.has_key?(exports, &1))

    if missing == [] do
      :ok
    else
      {:error, {:missing_abi_exports, missing}}
    end
  end

  # --- ABI Call Helpers ---

  defp run_packed_call(state, fn_name, prefix_args, input) do
    with {:ok, {in_ptr, in_len}} <- alloc_and_write(state, input) do
      try do
        case Wasmex.call_function(state.instance, fn_name, prefix_args ++ [in_ptr, in_len]) do
          {:ok, [raw_packed]} -> read_and_free_response(state, raw_packed)
          {:error, reason} -> {:error, reason}
        end
      after
        free_if_nonzero(state, in_ptr, in_len)
      end
    end
  end

  defp run_verify(state, witness, trust_root) do
    with {:ok, {w_ptr, w_len}} <- alloc_and_write(state, witness) do
      try do
        case trust_root do
          nil ->
            case Wasmex.call_function(state.instance, "fmam_verify", [w_ptr, w_len, 0]) do
              {:ok, [code]} -> {:ok, band(code, 0xFFFF_FFFF)}
              {:error, reason} -> {:error, reason}
            end

          root when is_binary(root) ->
            with {:ok, {r_ptr, r_len}} <- alloc_and_write(state, root) do
              try do
                case Wasmex.call_function(state.instance, "fmam_verify", [w_ptr, w_len, r_ptr]) do
                  {:ok, [code]} -> {:ok, band(code, 0xFFFF_FFFF)}
                  {:error, reason} -> {:error, reason}
                end
              after
                free_if_nonzero(state, r_ptr, r_len)
              end
            end
        end
      after
        free_if_nonzero(state, w_ptr, w_len)
      end
    end
  end

  defp alloc_and_write(_state, <<>>), do: {:ok, {0, 0}}

  defp alloc_and_write(state, bytes) when is_binary(bytes) do
    len = byte_size(bytes)

    case Wasmex.call_function(state.instance, "fmam_alloc", [len, @fmam_alloc_align]) do
      {:ok, [0]} ->
        {:error, :wasm_alloc_failed}

      {:ok, [ptr]} when ptr > 0 ->
        case Wasmex.Memory.write_binary(state.store, state.memory, ptr, bytes) do
          :ok ->
            {:ok, {ptr, len}}

          {:ok, _} ->
            {:ok, {ptr, len}}

          {:error, _} = err ->
            free_if_nonzero(state, ptr, len)
            err
        end

      {:error, _} = err ->
        err
    end
  end

  defp read_and_free_response(state, raw_packed) do
    packed = band(raw_packed, 0xFFFF_FFFF_FFFF_FFFF)
    out_ptr = packed >>> 32
    out_len = band(packed, 0xFFFF_FFFF)

    if out_ptr == 0 or out_len == 0 do
      {:error, :null_response}
    else
      try do
        raw = Wasmex.Memory.read_binary(state.store, state.memory, out_ptr, out_len)
        decode_fmam_response(raw)
      after
        free_if_nonzero(state, out_ptr, out_len)
      end
    end
  end

  defp free_if_nonzero(_state, 0, _len), do: :ok

  defp free_if_nonzero(state, ptr, len) when ptr > 0 and len > 0 do
    _ = Wasmex.call_function(state.instance, "fmam_free", [ptr, len, @fmam_alloc_align])
    :ok
  end

  defp free_if_nonzero(_state, _ptr, _len), do: :ok

  defp decode_fmam_response(
         <<@fmam_magic, status::unsigned-16-little, op_u16::unsigned-16-little,
           payload_len::unsigned-32-little, flags::unsigned-32-little,
           receipt_blake3::binary-size(32), lease_epoch::unsigned-64-little,
           nullifier_lo::unsigned-64-little, rest::binary>> = raw
       )
       when byte_size(raw) >= @fmam_header_len and byte_size(rest) >= payload_len do
    payload = binary_part(rest, 0, payload_len)

    {:ok,
     %{
       status: status,
       op: op_u16,
       payload_len: payload_len,
       flags: flags,
       receipt_blake3: receipt_blake3,
       lease_epoch: lease_epoch,
       nullifier_lo: nullifier_lo,
       payload: payload,
       raw: raw
     }}
  end

  defp decode_fmam_response(_), do: {:error, :invalid_fmam_response}

  defp safe_reason_class(%{__struct__: mod}), do: mod
  defp safe_reason_class({tag, _}) when is_atom(tag), do: tag
  defp safe_reason_class(tag) when is_atom(tag), do: tag
  defp safe_reason_class(_), do: :unknown
end
