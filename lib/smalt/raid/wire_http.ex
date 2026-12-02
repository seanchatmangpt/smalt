defmodule Smalt.Raid.WireHttp do
  @moduledoc """
  Minimal HTTP/1.1 client over real OTP sockets (`:gen_tcp`, or `:ssl` for `https`),
  one request per connection (`connection: close`). No dependencies beyond OTP.
  """

  @default_max_bytes 64 * 1024 * 1024

  @type response :: %{status: non_neg_integer(), headers: %{String.t() => String.t()}, body: binary()}

  @doc "`host:port` authority string for `url` (used as the signed Host header)."
  @spec authority(String.t()) :: String.t()
  def authority(url) do
    u = URI.parse(url)
    "#{u.host}:#{u.port}"
  end

  @doc """
  Performs one request. `headers` are `{name, value}` pairs; Host, Content-Length and
  Connection are added. Options: `:timeout` (ms, total deadline, default 5000);
  `:max_bytes` (cap on total received bytes, default 64 MiB; exceeded ->
  `{:error, :body_too_large}`). `Transfer-Encoding: chunked` responses are refused with
  `{:error, :chunked_unsupported}`.
  """
  @spec request(String.t(), String.t(), [{String.t(), String.t()}], binary(), keyword()) ::
          {:ok, response()} | {:error, term()}
  def request(method, url, headers, body, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 5_000)
    max_bytes = Keyword.get(opts, :max_bytes, @default_max_bytes)
    deadline = System.monotonic_time(:millisecond) + timeout
    u = URI.parse(url)
    path = u.path || "/"
    mod = if u.scheme == "https", do: :ssl, else: :gen_tcp

    copts =
      [:binary, active: false, packet: :raw, nodelay: true] ++
        if u.scheme == "https",
          do: [
            verify: :verify_peer,
            cacerts: :public_key.cacerts_get(),
            server_name_indication: String.to_charlist(u.host)
          ],
          else: []

    head =
      [
        "#{method} #{path} HTTP/1.1\r\n",
        "host: #{u.host}:#{u.port}\r\n",
        "content-length: #{byte_size(body)}\r\n",
        "connection: close\r\n"
        | Enum.map(headers, fn {k, v} -> [k, ": ", v, "\r\n"] end)
      ] ++ ["\r\n"]

    case mod.connect(String.to_charlist(u.host), u.port, copts, timeout) do
      {:ok, sock} ->
        try do
          with :ok <- mod.send(sock, [head, body]),
               {:ok, raw} <- recv_all(mod, sock, <<>>, deadline, max_bytes) do
            parse_response(raw)
          end
        after
          mod.close(sock)
        end

      {:error, reason} ->
        {:error, {:connect, reason}}
    end
  end

  defp recv_all(mod, sock, acc, deadline, max_bytes) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout}
    else
      case mod.recv(sock, 0, remaining) do
        {:ok, data} when byte_size(acc) + byte_size(data) > max_bytes ->
          {:error, :body_too_large}

        {:ok, data} ->
          recv_all(mod, sock, acc <> data, deadline, max_bytes)

        {:error, :closed} when acc != <<>> ->
          {:ok, acc}

        {:error, :closed} ->
          {:error, :empty_response}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc false
  @spec parse_response(binary()) :: {:ok, response()} | {:error, term()}
  def parse_response(raw) do
    with [head, body] <- :binary.split(raw, "\r\n\r\n"),
         [status_line | header_lines] <- :binary.split(head, "\r\n", [:global]),
         {:ok, status} <- parse_status(status_line) do
      headers =
        for line <- header_lines,
            [k, v] <- [:binary.split(line, ":")],
            into: %{},
            do: {ascii_downcase(k), trim_ows(v)}

      cond do
        chunked?(headers) ->
          {:error, :chunked_unsupported}

        true ->
          case Map.get(headers, "content-length") do
            nil ->
              {:ok, %{status: status, headers: headers, body: body}}

            cl ->
              case Integer.parse(cl) do
                {n, _} when n >= 0 and byte_size(body) >= n ->
                  {:ok, %{status: status, headers: headers, body: binary_part(body, 0, n)}}

                _ ->
                  {:error, :truncated_body}
              end
          end
      end
    else
      _ -> {:error, :malformed_response}
    end
  end

  defp parse_status(<<"HTTP/1.", v, " ", a, b, c, rest::binary>>)
       when v in ?0..?9 and a in ?0..?9 and b in ?0..?9 and c in ?0..?9 and
              (rest == "" or binary_part(rest, 0, 1) == " ") do
    {:ok, (a - ?0) * 100 + (b - ?0) * 10 + (c - ?0)}
  end

  defp parse_status(_), do: :error

  defp chunked?(headers) do
    case Map.get(headers, "transfer-encoding") do
      nil -> false
      te -> :binary.match(ascii_downcase(te), "chunked") != :nomatch
    end
  end

  defp ascii_downcase(bin), do: for(<<c <- bin>>, into: <<>>, do: <<lower(c)>>)

  defp lower(c) when c in ?A..?Z, do: c + 32
  defp lower(c), do: c

  defp trim_ows(<<c, rest::binary>>) when c in [?\s, ?\t], do: trim_ows(rest)
  defp trim_ows(bin), do: trim_tail(bin, byte_size(bin))

  defp trim_tail(_bin, 0), do: <<>>

  defp trim_tail(bin, n) do
    case :binary.at(bin, n - 1) do
      c when c in [?\s, ?\t, ?\r] -> trim_tail(bin, n - 1)
      _ -> binary_part(bin, 0, n)
    end
  end
end
