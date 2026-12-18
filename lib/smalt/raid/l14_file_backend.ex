defmodule Smalt.Raid.L14FileBackend do
  @moduledoc """
  Local-disk stripe backend. This is a real durable backend on ONE filesystem;
  it is not multi-cloud placement (the four cloud slots are four files in one
  directory tree, not four independent services).

  Layout: `<root>/<sha256(key) hex>/<gen>.{aws,azure,gcp,oci}.shard` plus
  `meta.bin` (an `:erlang.term_to_binary` map holding the key, stripe metadata
  and the committed `gen`). Every file is written atomically: write to a unique
  tmp file, `fsync`, then `rename`, then a best-effort fsync of the containing
  directory (errors ignored; not every platform supports opening a directory).
  The index is the disk: `list_keys/1` and `get_meta/2` read `meta.bin` files,
  so a restarted owner process sees every committed stripe.

  Overwrite atomicity: a put writes its shards under a NEW generation name and
  commits by the atomic rename of `meta.bin` (which records the generation).
  Only after that commit are the previous generation's shard files deleted. A
  crash before the commit leaves the previous generation fully intact; reads
  always use the generation named in `meta.bin`. Meta without `gen` is legacy:
  its shards are read from un-versioned `<cloud>.shard` files.

  `init/1` sweeps the root: removes `.tmp-*` files, shard files that do not
  belong to the committed generation, and key directories with no `meta.bin`
  older than one minute (failed first puts). `delete_key/2` removes the whole
  key directory, committed or not. One owner process per root is assumed.

  Options: `:root` (required), created if absent.
  """

  @behaviour Smalt.Raid.L14StripeBackend

  require Logger

  @stale_dir_seconds 60
  @lock_filename ".raid.lock"

  @impl true
  def init(opts) do
    case Keyword.fetch(opts, :root) do
      {:ok, root} when is_binary(root) and root != "" ->
        case File.mkdir_p(root) do
          :ok ->
            root = Path.expand(root)
            lock_path = Path.join(root, @lock_filename)

            with :ok <- acquire_lock(lock_path, root) do
              index = sweep_and_index(root)

              {:ok,
               %{
                 root: root,
                 pending: %{},
                 index: index,
                 lock_path: lock_path,
                 ephemeral?: Keyword.get(opts, :ephemeral?, false)
               }}
            end

          {:error, _} = err ->
            err
        end

      {:ok, other} ->
        {:error, {:invalid_root, other}}

      :error ->
        {:error, :missing_root}
    end
  end

  @impl true
  def terminate(st) when is_map(st) do
    if is_binary(st[:lock_path]), do: File.rm(st.lock_path)
    if st[:ephemeral?] == true and is_binary(st[:root]), do: File.rm_rf(st.root)
    :ok
  end

  @impl true
  def put_shard(st, key, cloud, bin) do
    {gen, st} = pending_gen(st, key)

    with :ok <- File.mkdir_p(key_dir(st, key)),
         :ok <- atomic_write(shard_path(st, key, gen, cloud), bin, sync_dir?: false) do
      {:ok, st}
    end
  end

  @impl true
  def get_shard(st, key, cloud) do
    with {:ok, meta} <- read_meta(meta_path(st, key)),
         {:ok, bin} <- File.read(shard_path(st, key, Map.get(meta, :gen), cloud)) do
      {:ok, bin}
    else
      _ -> :error
    end
  end

  @impl true
  def put_meta(st, key, meta) do
    {gen, st} = pending_gen(st, key)
    full_meta = meta |> Map.put(:key, key) |> Map.put(:gen, gen)
    bin = :erlang.term_to_binary(full_meta)

    with :ok <- File.mkdir_p(key_dir(st, key)),
         :ok <- atomic_write(meta_path(st, key), bin) do
      if not Map.has_key?(st.index, key), do: sync_dir(st.root)
      remove_other_generations(key_dir(st, key), gen)

      {:ok,
       %{st | pending: Map.delete(st.pending, key), index: Map.put(st.index, key, full_meta)}}
    end
  end

  @impl true
  def get_meta(st, key), do: read_meta(meta_path(st, key))

  @impl true
  def delete_key(st, key) do
    dir = key_dir(st, key)

    deleting_dir =
      Path.join(
        st.root,
        ".deleting-#{System.pid()}-#{System.unique_integer([:positive, :monotonic])}"
      )

    case File.rename(dir, deleting_dir) do
      :ok ->
        sync_dir(st.root)
        _ = File.rm_rf(deleting_dir)
        {:ok, %{st | pending: Map.delete(st.pending, key), index: Map.delete(st.index, key)}}

      {:error, :enoent} ->
        {:ok, %{st | pending: Map.delete(st.pending, key), index: Map.delete(st.index, key)}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def list_keys(st) do
    Map.keys(st.index)
  end

  # --- generations ---

  # The generation a put in flight writes under: committed gen + 1, stable
  # across the shard writes and the meta commit of one put.
  defp pending_gen(st, key) do
    case st.pending do
      %{^key => gen} ->
        {gen, st}

      _ ->
        current =
          case read_meta(meta_path(st, key)) do
            {:ok, meta} -> Map.get(meta, :gen) || 0
            :error -> 0
          end

        gen = current + 1
        {gen, %{st | pending: Map.put(st.pending, key, gen)}}
    end
  end

  # Deletes every shard file not belonging to `gen` (previous generations and
  # legacy un-versioned shards). Best effort: leftovers are re-swept at init.
  defp remove_other_generations(dir, gen) do
    prefix = "#{gen}."

    case File.ls(dir) do
      {:ok, files} ->
        for f <- files,
            String.ends_with?(f, ".shard"),
            not String.starts_with?(f, prefix),
            do: File.rm(Path.join(dir, f))

        :ok

      {:error, _} ->
        :ok
    end
  end

  defp sweep_and_index(root) do
    case File.ls(root) do
      {:ok, entries} ->
        now = System.os_time(:second)

        Enum.reduce(entries, %{}, fn entry, acc ->
          cond do
            entry == @lock_filename ->
              acc

            String.starts_with?(entry, ".deleting-") ->
              File.rm_rf(Path.join(root, entry))
              acc

            String.starts_with?(entry, ".") ->
              acc

            true ->
              dir = Path.join(root, entry)

              if File.dir?(dir) do
                sweep_key_dir(dir, now, acc)
              else
                acc
              end
          end
        end)

      {:error, _} ->
        %{}
    end
  end

  defp sweep_key_dir(dir, now, acc) do
    case File.ls(dir) do
      {:ok, files} ->
        for f <- files, String.contains?(f, ".tmp-"), do: File.rm(Path.join(dir, f))

        case read_meta(Path.join(dir, "meta.bin")) do
          {:ok, %{key: key, gen: gen} = meta} when is_integer(gen) ->
            remove_other_generations(dir, gen)
            Map.put(acc, key, meta)

          {:ok, %{key: key} = legacy} ->
            Map.put(acc, key, legacy)

          :error ->
            case File.stat(dir, time: :posix) do
              {:ok, %{mtime: mtime}} when now - mtime > @stale_dir_seconds -> File.rm_rf(dir)
              _ -> :ok
            end

            acc
        end

      {:error, _} ->
        acc
    end
  end

  # --- Single-owner root lock ---

  defp acquire_lock(lock_path, root, attempts \\ 2) do
    payload = "#{System.pid()}\n#{:erlang.pid_to_list(self())}\n"

    case :file.open(lock_path, [:write, :binary, :raw, :exclusive]) do
      {:ok, fd} ->
        :ok = :file.write(fd, payload)
        :ok = :file.sync(fd)
        :ok = :file.close(fd)
        :ok

      {:error, :eexist} when attempts > 0 ->
        if stale_lock?(lock_path) do
          _ = File.rm(lock_path)
          acquire_lock(lock_path, root, attempts - 1)
        else
          {:error, {:root_locked, root}}
        end

      {:error, :eexist} ->
        {:error, {:root_locked, root}}

      {:error, reason} ->
        {:error, {:lock_failed, reason}}
    end
  end

  defp stale_lock?(lock_path) do
    case File.read(lock_path) do
      {:ok, content} ->
        case String.split(content, "\n", trim: true) do
          [os_pid_str, beam_pid_str | _] ->
            my_os_pid = to_string(System.pid())

            if os_pid_str == my_os_pid do
              try do
                beam_pid = :erlang.list_to_pid(String.to_charlist(beam_pid_str))
                not Process.alive?(beam_pid)
              rescue
                ArgumentError -> true
              end
            else
              case cmd_with_timeout("kill", ["-0", os_pid_str], [stderr_to_stdout: true], 5_000) do
                {_, 0} -> false
                {:error, :timeout} -> false
                _ -> true
              end
            end

          _ ->
            false
        end

      {:error, :enoent} ->
        true

      _ ->
        false
    end
  end

  defp cmd_with_timeout(cmd, args, opts, timeout_ms) do
    task = Task.async(fn -> System.cmd(cmd, args, opts) end)

    case Task.yield(task, timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      nil -> {:error, :timeout}
    end
  end

  # --- helpers ---

  defp read_meta(path) do
    with {:ok, bin} <- File.read(path),
         {:ok, %{key: key} = meta} when is_binary(key) <- safe_decode(bin) do
      {:ok, meta}
    else
      _ -> :error
    end
  end

  defp safe_decode(bin) do
    {:ok, :erlang.binary_to_term(bin, [:safe])}
  rescue
    ArgumentError -> :error
  end

  defp key_dir(st, key),
    do: Path.join(st.root, Base.encode16(:crypto.hash(:sha256, key), case: :lower))

  defp shard_path(st, key, nil, cloud), do: Path.join(key_dir(st, key), "#{cloud}.shard")

  defp shard_path(st, key, gen, cloud),
    do: Path.join(key_dir(st, key), "#{gen}.#{cloud}.shard")

  defp meta_path(st, key), do: Path.join(key_dir(st, key), "meta.bin")

  defp atomic_write(path, bin, opts \\ []) do
    tmp = path <> ".tmp-#{System.pid()}-#{System.unique_integer([:positive, :monotonic])}"

    with {:ok, fd} <- :file.open(tmp, [:write, :binary, :raw, :exclusive]),
         :ok <- write_sync_close(fd, bin),
         :ok <- File.rename(tmp, path) do
      if Keyword.get(opts, :sync_dir?, true), do: sync_dir(Path.dirname(path))
      :ok
    else
      {:error, _} = err ->
        File.rm(tmp)
        err
    end
  end

  # Best-effort directory fsync; failures (unsupported platform) are ignored.
  defp sync_dir(dir) do
    case :file.open(String.to_charlist(dir), [:read, :raw]) do
      {:ok, fd} ->
        case :file.sync(fd) do
          :ok ->
            :ok

          {:error, reason} when reason in [:einval, :erofs, :ebadf, :enotsup] ->
            :ok

          {:error, reason} ->
            Logger.warning("sync_dir failed: #{inspect(reason)}")
        end

        _ = :file.close(fd)
        :ok

      _ ->
        :ok
    end
  end

  defp write_sync_close(fd, bin) do
    result =
      with :ok <- :file.write(fd, bin) do
        :file.sync(fd)
      end

    case {result, :file.close(fd)} do
      {:ok, :ok} -> :ok
      {{:error, _} = err, _} -> err
      {_, {:error, _} = err} -> err
    end
  end
end
