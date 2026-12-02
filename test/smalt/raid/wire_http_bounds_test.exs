defmodule Smalt.Raid.WireHttpBoundsTest do
  use ExUnit.Case, async: true

  alias Smalt.Raid.WireHttp

  # Real :gen_tcp listener: accepts one connection, drains the request head,
  # writes `response`, closes.
  defp serve(response) do
    {:ok, lsock} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(lsock)

    pid =
      spawn_link(fn ->
        case :gen_tcp.accept(lsock, 5_000) do
          {:ok, s} ->
            _ = drain_head(s, <<>>)
            _ = :gen_tcp.send(s, response)
            :gen_tcp.close(s)

          _ ->
            :ok
        end

        :gen_tcp.close(lsock)
      end)

    on_exit(fn -> if Process.alive?(pid), do: Process.unlink(pid) end)
    "http://127.0.0.1:#{port}/x"
  end

  defp drain_head(s, acc) do
    if :binary.match(acc, "\r\n\r\n") != :nomatch do
      acc
    else
      case :gen_tcp.recv(s, 0, 2_000) do
        {:ok, d} -> drain_head(s, acc <> d)
        _ -> acc
      end
    end
  end

  test "oversize response is refused with :body_too_large" do
    body = :binary.copy("a", 4096)
    url = serve("HTTP/1.1 200 OK\r\nconnection: close\r\n\r\n" <> body)

    assert {:error, :body_too_large} =
             WireHttp.request("GET", url, [], <<>>, timeout: 2_000, max_bytes: 1024)
  end

  test "response within max_bytes still succeeds" do
    url = serve("HTTP/1.1 200 OK\r\ncontent-length: 5\r\n\r\nhello")

    assert {:ok, %{status: 200, body: "hello", headers: %{"content-length" => "5"}}} =
             WireHttp.request("GET", url, [], <<>>, timeout: 2_000, max_bytes: 1024)
  end

  test "chunked transfer-encoding is rejected with a typed error" do
    url =
      serve("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n")

    assert {:error, :chunked_unsupported} = WireHttp.request("GET", url, [], <<>>, timeout: 2_000)
  end

  test "non-UTF8 header bytes do not crash parsing" do
    url = serve("HTTP/1.1 200 OK\r\nx-bin:  \xFF\xFE\x80 \r\ncontent-length: 2\r\n\r\nok")

    assert {:ok, %{status: 200, body: "ok", headers: headers}} =
             WireHttp.request("GET", url, [], <<>>, timeout: 2_000)

    assert headers["x-bin"] == <<0xFF, 0xFE, 0x80>>
  end

  test "malformed status lines are refused" do
    assert {:error, :malformed_response} = WireHttp.parse_response("HTTP/1.1 2x0 OK\r\n\r\n")
    assert {:error, :malformed_response} = WireHttp.parse_response("garbage\r\n\r\n")
    assert {:ok, %{status: 204}} = WireHttp.parse_response("HTTP/1.1 204\r\n\r\n")
  end
end
