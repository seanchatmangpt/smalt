defmodule Smalt.HTTP.CappedBody do
  @moduledoc """
  Total-size-capped request body reads that never raise.

  `Plug.Conn.read_body/2` returns `{:more, chunk, conn}` when the body exceeds
  the per-call `:length` and `{:error, reason}` on transport failure; routers
  that match `{:ok, body, conn} = read_body(conn)` crash with `MatchError` on
  both. `read/3` loops over `:more` accumulating up to `limit` bytes total and
  returns a typed result instead.

  Options (third argument, optional): `:chunk` (bytes requested per
  `Plug.Conn.read_body/2` call, default 1_000_000); `:deadline_ms` (cumulative
  monotonic budget for the whole read, default 30_000; exhaustion returns
  `{:error, :timeout, conn}` — a slow-drip body cannot hold the connection).

  ## Examples

      iex> conn = Plug.Test.conn(:post, "/", "hello")
      iex> {:ok, "hello", _conn} = Smalt.HTTP.CappedBody.read(conn, 5)
      iex> {:too_large, _conn} = Smalt.HTTP.CappedBody.read(conn, 4)
      iex> {:ok, %{"a" => 1}, _} = Smalt.HTTP.CappedBody.read_json(Plug.Test.conn(:post, "/", ~s({"a":1})), 100)
  """

  @default_chunk 1_000_000
  @default_deadline_ms 30_000

  @type read_result ::
          {:ok, binary(), Plug.Conn.t()}
          | {:too_large, Plug.Conn.t()}
          | {:error, term(), Plug.Conn.t()}

  @type json_result ::
          {:ok, term(), Plug.Conn.t()}
          | {:bad_json, Plug.Conn.t()}
          | {:too_large, Plug.Conn.t()}
          | {:error, term(), Plug.Conn.t()}

  @doc """
  Reads the whole body, at most `limit` bytes. A body of exactly `limit` bytes
  is accepted; `limit + 1` yields `{:too_large, conn}`.
  """
  @spec read(Plug.Conn.t(), non_neg_integer(), keyword()) :: read_result()
  def read(%Plug.Conn{} = conn, limit, opts \\ []) when is_integer(limit) and limit >= 0 do
    chunk = Keyword.get(opts, :chunk, @default_chunk)
    deadline_ms = Keyword.get(opts, :deadline_ms, @default_deadline_ms)
    deadline = System.monotonic_time(:millisecond) + deadline_ms
    loop(conn, limit, chunk, [], 0, deadline)
  end

  @doc """
  Reads a capped body and decodes it as JSON. An empty body decodes to `%{}`.
  """
  @spec read_json(Plug.Conn.t(), non_neg_integer(), keyword()) :: json_result()
  def read_json(%Plug.Conn{} = conn, limit, opts \\ []) do
    case read(conn, limit, opts) do
      {:ok, "", conn} ->
        {:ok, %{}, conn}

      {:ok, raw, conn} ->
        case Jason.decode(raw) do
          {:ok, term} -> {:ok, term, conn}
          {:error, _} -> {:bad_json, conn}
        end

      other ->
        other
    end
  end

  defp loop(conn, limit, chunk, acc, size, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout, conn}
    else
      result =
        try do
          Plug.Conn.read_body(conn,
            length: chunk,
            read_length: chunk,
            read_timeout: remaining
          )
        rescue
          e -> {:error, e}
        end

      case result do
        {:ok, data, conn} ->
          if size + byte_size(data) > limit,
            do: {:too_large, conn},
            else: {:ok, IO.iodata_to_binary(Enum.reverse([data | acc])), conn}

        {:more, data, conn} ->
          size = size + byte_size(data)

          if size > limit,
            do: {:too_large, conn},
            else: loop(conn, limit, chunk, [data | acc], size, deadline)

        {:error, :timeout} ->
          {:error, :timeout, conn}

        {:error, reason} ->
          {:error, reason, conn}

        other ->
          {:error, {:unexpected_read_body, other}, conn}
      end
    end
  end
end
