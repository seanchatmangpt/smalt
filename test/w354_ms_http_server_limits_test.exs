defmodule Smalt.W354MsHttpServerLimitsTest do
  use ExUnit.Case, async: true

  alias Smalt.FFB.MsHttpServer

  setup do
    {:ok, pid, port} = MsHttpServer.start_link()
    on_exit(fn -> MsHttpServer.stop(pid) end)
    {:ok, port: port}
  end

  defp raw(port, payload) do
    {:ok, s} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    :ok = :gen_tcp.send(s, payload)
    reply = recv_all(s, "")
    :gen_tcp.close(s)
    reply
  end

  defp recv_all(s, acc) do
    case :gen_tcp.recv(s, 0, 5_000) do
      {:ok, d} -> recv_all(s, acc <> d)
      {:error, _} -> acc
    end
  end

  test "content-length above 1 MiB is refused with 413", %{port: port} do
    reply =
      raw(port, "PUT /blob/c/b HTTP/1.1\r\nHost: x\r\nContent-Length: 1048577\r\n\r\n")

    assert reply =~ "HTTP/1.1 413 Payload Too Large"
  end

  test "a body of exactly 1_048_576 bytes is accepted, not refused with 413", %{port: port} do
    body = :binary.copy("a", 1_048_576)

    reply =
      raw(
        port,
        "PUT /blob/c/b HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: 1048576\r\n\r\n" <>
          body
      )

    refute reply =~ " 413 "
    assert reply =~ ~r/\AHTTP\/1\.1 2\d\d/
  end

  test "negative Content-Length and chunked+Content-Length smuggling are refused with 400", %{
    port: port
  } do
    neg_cl =
      raw(
        port,
        "PUT /blob/c/b HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: -1\r\n\r\n"
      )

    assert neg_cl =~ "HTTP/1.1 400 Bad Request"

    smuggle =
      raw(
        port,
        "PUT /blob/c/b HTTP/1.1\r\nHost: x\r\nConnection: close\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n0\r\n\r\n"
      )

    assert smuggle =~ "HTTP/1.1 400 Bad Request"
  end

  test "more than 100 headers is refused with 431", %{port: port} do
    hdrs = Enum.map_join(1..101, "", fn i -> "X-H#{i}: v\r\n" end)
    reply = raw(port, "GET /v1.0/users HTTP/1.1\r\n" <> hdrs <> "\r\n")
    assert reply =~ "HTTP/1.1 431"
  end
end
