defmodule Smalt.FnoxWaferStatic do
  @moduledoc """
  Plug for serving Popcorn/OPFS/WASM preview wafers locally through `~/smalt`
  with zero GCP dependency.

  Applies `Smalt.FnoxHeadersPlug` to every response, guards against path
  traversal, assigns wafer MIME types, and preserves the 7-day Chronon timer
  when requests originate from common mail/SMS link scanners.
  """

  @behaviour Plug

  import Plug.Conn

  @default_chronon_ttl_seconds 604_800
  @max_symlink_hops 40
  @max_uri_decode_passes 5

  @link_scanner_tokens [
    "safelinks",
    "barracuda",
    "proofpoint",
    "mimecast",
    "urlscan",
    "bot",
    "crawler",
    "preview"
  ]

  @type opts :: %{
          root: String.t(),
          chronon_ttl_seconds: pos_integer()
        }

  @impl Plug
  @spec init(keyword()) :: opts()
  def init(opts) when is_list(opts) do
    root = Keyword.fetch!(opts, :root)
    ttl = Keyword.get(opts, :chronon_ttl_seconds, @default_chronon_ttl_seconds)
    validate_ttl!(ttl)

    %{
      root: Path.expand(root),
      chronon_ttl_seconds: ttl
    }
  end

  @impl Plug
  @spec call(Plug.Conn.t(), opts()) :: Plug.Conn.t()
  def call(conn, %{root: root}) do
    conn = Smalt.FnoxHeadersPlug.call(conn, Smalt.FnoxHeadersPlug.init([]))

    if conn.halted do
      conn
    else
      user_agent = conn |> get_req_header("user-agent") |> List.first("")

      conn =
        if link_scanner_bot?(user_agent) do
          put_resp_header(conn, "x-fnox-chronon-preserved", "true")
        else
          conn
        end

      case safe_asset_path(root, conn.request_path) do
        {:error, :path_traversal} ->
          conn
          |> put_resp_header("content-type", "text/plain; charset=utf-8")
          |> send_resp(403, "Forbidden")
          |> halt()

        {:ok, full_path} ->
          serve_file(conn, full_path)
      end
    end
  end

  @doc """
  Returns `true` when `user_agent` matches a common mail/SMS link scanner
  case-insensitively, so pre-click fetches do not consume or advance the
  7-day Chronon timer.
  """
  @spec link_scanner_bot?(String.t() | nil) :: boolean()
  def link_scanner_bot?(user_agent) when is_binary(user_agent) do
    downcased = String.downcase(user_agent)
    Enum.any?(@link_scanner_tokens, &String.contains?(downcased, &1))
  end

  def link_scanner_bot?(_user_agent), do: false

  @doc """
  Returns `true` when a Chronon window starting at `issued_at_unix` has
  expired at `now_unix` for the given `ttl_seconds` (default 7 days).

  Raises `ArgumentError` if `ttl_seconds` is not a positive integer, and
  returns `true` (fail-closed) when `issued_at_unix > now_unix`.
  """
  @spec chronon_expired?(integer(), integer(), pos_integer()) :: boolean()
  def chronon_expired?(issued_at_unix, now_unix, ttl_seconds \\ @default_chronon_ttl_seconds)
      when is_integer(issued_at_unix) and is_integer(now_unix) do
    validate_ttl!(ttl_seconds)

    if issued_at_unix > now_unix do
      true
    else
      now_unix - issued_at_unix >= ttl_seconds
    end
  end

  @doc """
  Resolves `request_path` strictly within `root`.

  Refuses `..`, null bytes, leading/embedded backslashes (including
  multi-encoded forms), symlink escapes, symlink loops, and any path that
  resolves outside the realpath of `root`, returning `{:error, :path_traversal}`.
  """
  @spec safe_asset_path(String.t(), String.t()) ::
          {:ok, String.t()} | {:error, :path_traversal}
  def safe_asset_path(root, request_path) when is_binary(root) and is_binary(request_path) do
    if unsafe_request_path?(request_path) do
      {:error, :path_traversal}
    else
      expanded_root = Path.expand(root)
      rel = request_path |> String.trim_leading("/") |> default_index()
      candidate = Path.expand(rel, expanded_root)

      with {:ok, real_root} <- resolve_realpath(expanded_root),
           {:ok, real_candidate} <- resolve_realpath(candidate) do
        prefix = if real_root == "/", do: "/", else: real_root <> "/"

        if String.starts_with?(real_candidate, prefix) do
          {:ok, real_candidate}
        else
          {:error, :path_traversal}
        end
      else
        {:error, _reason} -> {:error, :path_traversal}
      end
    end
  end

  def safe_asset_path(_root, _request_path), do: {:error, :path_traversal}

  @doc """
  Returns the MIME type for a static wafer asset path.
  """
  @spec mime_type(String.t()) :: String.t()
  def mime_type(path) when is_binary(path) do
    case path |> Path.extname() |> String.downcase() do
      ".wasm" -> "application/wasm"
      ".html" -> "text/html; charset=utf-8"
      ".js" -> "text/javascript; charset=utf-8"
      ".mjs" -> "text/javascript; charset=utf-8"
      ".css" -> "text/css; charset=utf-8"
      ".json" -> "application/json"
      ".toml" -> "text/plain; charset=utf-8"
      _ -> "application/octet-stream"
    end
  end

  defp serve_file(conn, full_path) do
    case read_regular_file(full_path) do
      {:ok, body} ->
        conn
        |> put_resp_header("content-type", mime_type(full_path))
        |> send_resp(200, body)
        |> halt()

      {:error, _reason} ->
        conn
        |> put_resp_header("content-type", "text/plain; charset=utf-8")
        |> send_resp(404, "Not Found")
        |> halt()
    end
  end

  defp read_regular_file(full_path) do
    with {:ok, %File.Stat{type: :regular, inode: inode, major_device: dev}} <-
           File.lstat(full_path),
         {:ok, fd} <- :file.open(full_path, [:read, :raw, :binary]) do
      try do
        with {:ok, %File.Stat{type: :regular, inode: ^inode, major_device: ^dev}} <-
               File.lstat(full_path) do
          read_fd(fd, [])
        else
          {:ok, %File.Stat{}} -> {:error, :not_regular}
          {:error, reason} -> {:error, reason}
        end
      after
        :file.close(fd)
      end
    else
      {:ok, %File.Stat{}} -> {:error, :not_regular}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_fd(fd, acc) do
    case :file.read(fd, 65_536) do
      {:ok, chunk} -> read_fd(fd, [chunk | acc])
      :eof -> {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
      {:error, reason} -> {:error, reason}
    end
  end

  defp resolve_realpath(path) do
    parts =
      case Path.split(path) do
        ["/" | rest] -> rest
        other -> other
      end

    resolve_realpath_segments([], parts, @max_symlink_hops)
  end

  defp resolve_realpath_segments(rev_parts, [], _hops) do
    {:ok, build_path(rev_parts)}
  end

  defp resolve_realpath_segments(rev_parts, [seg | rest], hops) when seg in ["", "."] do
    resolve_realpath_segments(rev_parts, rest, hops)
  end

  defp resolve_realpath_segments(rev_parts, [".." | rest], hops) do
    next_rev =
      case rev_parts do
        [] -> []
        [_ | tail] -> tail
      end

    resolve_realpath_segments(next_rev, rest, hops)
  end

  defp resolve_realpath_segments(rev_parts, [seg | rest], hops) do
    next_rev = [seg | rev_parts]
    next_path = build_path(next_rev)

    case :file.read_link_all(next_path) do
      {:ok, target} when hops > 0 ->
        target_bin = to_string(target)

        case Path.split(target_bin) do
          ["/" | target_rest] ->
            resolve_realpath_segments([], target_rest ++ rest, hops - 1)

          target_parts ->
            resolve_realpath_segments(rev_parts, target_parts ++ rest, hops - 1)
        end

      {:ok, _target} ->
        {:error, :symlink_loop}

      {:error, :einval} ->
        resolve_realpath_segments(next_rev, rest, hops)

      {:error, :enoent} ->
        resolve_realpath_segments_missing(next_rev, rest)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp resolve_realpath_segments_missing(rev_parts, []) do
    {:ok, build_path(rev_parts)}
  end

  defp resolve_realpath_segments_missing(rev_parts, [seg | rest]) when seg in ["", "."] do
    resolve_realpath_segments_missing(rev_parts, rest)
  end

  defp resolve_realpath_segments_missing(rev_parts, [".." | rest]) do
    next_rev =
      case rev_parts do
        [] -> []
        [_ | tail] -> tail
      end

    resolve_realpath_segments_missing(next_rev, rest)
  end

  defp resolve_realpath_segments_missing(rev_parts, [seg | rest]) do
    resolve_realpath_segments_missing([seg | rev_parts], rest)
  end

  defp build_path([]), do: "/"
  defp build_path(rev_parts), do: "/" <> (rev_parts |> Enum.reverse() |> Enum.join("/"))

  defp validate_ttl!(ttl) when is_integer(ttl) and ttl > 0, do: :ok

  defp validate_ttl!(ttl) do
    raise ArgumentError, "chronon_ttl_seconds must be a positive integer, got: #{inspect(ttl)}"
  end

  defp unsafe_request_path?(request_path) do
    case decode_bounded(request_path, @max_uri_decode_passes, [request_path]) do
      {:unstable, _acc} ->
        true

      {:ok, candidates} ->
        Enum.any?(candidates, fn candidate ->
          String.contains?(candidate, "..") or
            String.contains?(candidate, <<0>>) or
            String.contains?(candidate, "\\")
        end)
    end
  end

  defp decode_bounded(current, 0, acc) do
    if URI.decode(current) == current, do: {:ok, acc}, else: {:unstable, acc}
  end

  defp decode_bounded(current, remaining, acc) do
    next = URI.decode(current)

    if next == current do
      {:ok, acc}
    else
      decode_bounded(next, remaining - 1, [next | acc])
    end
  end

  defp default_index(""), do: "index.html"
  defp default_index(rel), do: rel
end
