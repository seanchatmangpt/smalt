# Shared RFC6455 loopback client (extracted from ws_amqp_relay_test.exs).
defmodule SmaltTest.WsClient do
  @moduledoc """
  Minimal RFC6455 client for loopback relay tests. Real socket, no
  client-library dependency: handshake, masked binary frames, bounded
  recv polls (no sleeps).
  """

  import ExUnit.Assertions
  import Bitwise

  defstruct [:sock, :buf]

  def connect(port, path) do
    key = Base.encode64(:crypto.strong_rand_bytes(16))

    req =
      "GET #{path} HTTP/1.1\r\n" <>
        "Host: 127.0.0.1:#{port}\r\n" <>
        "Upgrade: websocket\r\n" <>
        "Connection: Upgrade\r\n" <>
        "Sec-WebSocket-Key: #{key}\r\n" <>
        "Sec-WebSocket-Version: 13\r\n\r\n"

    {:ok, sock} =
      :gen_tcp.connect(~c"127.0.0.1", port, [:binary, packet: :raw, active: false], 5_000)

    :ok = :gen_tcp.send(sock, req)
    {:ok, headers, rest} = recv_until_marker(sock, <<>>, "\r\n\r\n")
    assert String.contains?(headers, " 101 ")
    %__MODULE__{sock: sock, buf: rest}
  end

  def send_binary(%__MODULE__{sock: sock}, data) do
    data = IO.iodata_to_binary(data)
    mask = :crypto.strong_rand_bytes(4)
    len = byte_size(data)

    {head, frame_len} =
      if len < 126 do
        {<<0x82, 0x80 ||| len>>, len}
      else
        {<<0x82, 0x80 ||| 126, len::16>>, len}
      end

    payload = :crypto.exor(data, mask_stream(mask, frame_len))
    :ok = :gen_tcp.send(sock, <<head::binary, mask::binary, payload::binary>>)
    :ok
  end

  # Returns the next DATA payload from the WS stream (skips ping/pong,
  # replies pong to ping). Bounded poll on a real observable.
  def recv_data(ws, timeout_ms) do
    case next_frame(ws) do
      {:ok, {:data, payload}, ws2} ->
        {:ok, payload, ws2}

      {:ok, {:ping, payload}, ws2} ->
        :ok = send_pong(ws2, payload)
        recv_data(ws2, timeout_ms)

      {:more, ws2} ->
        recv_more(ws2, timeout_ms)

      {:closed, _} = c ->
        c
    end
  end

  defp recv_more(ws, timeout_ms) do
    case :gen_tcp.recv(ws.sock, 0, timeout_ms) do
      {:ok, chunk} -> recv_data(%{ws | buf: ws.buf <> chunk}, timeout_ms)
      {:error, :closed} -> {:closed, ws}
      {:error, reason} -> {:error, reason, ws}
    end
  end

  defp next_frame(%__MODULE__{buf: buf} = ws) do
    case parse_frame(buf) do
      {frame, rest} -> {:ok, frame, %{ws | buf: rest}}
      :more -> {:more, ws}
      :invalid -> {:closed, ws}
    end
  end

  defp parse_frame(<<b1::8, b2::8, rest::binary>>) do
    len7 = b2 &&& 0x7F
    frame_len(len7, rest, b1)
  end

  defp parse_frame(_), do: :more

  defp frame_len(126, <<len::16, rest::binary>>, b1), do: frame_len(len, rest, b1)

  defp frame_len(127, <<_::32, len::32, rest::binary>>, b1), do: frame_len(len, rest, b1)

  defp frame_len(len, rest, b1) do
    case rest do
      <<payload::binary-size(^len), tail::binary>> ->
        {frame(b1, payload), tail}

      _ ->
        :more
    end
  end

  defp frame(b1, payload) do
    case b1 &&& 0x0F do
      9 -> {:ping, payload}
      10 -> {:pong, payload}
      8 -> {:close, payload}
      _ -> {:data, payload}
    end
  end

  defp send_pong(%__MODULE__{sock: sock}, payload) do
    len = byte_size(payload)

    head =
      if len < 126 do
        <<0x8A, 0x80 ||| len>>
      else
        <<0x8A, 0x80 ||| 126, len::16>>
      end

    mask = <<0, 0, 0, 0>>
    :ok = :gen_tcp.send(sock, <<head::binary, mask::binary, payload::binary>>)
  end

  defp mask_stream(mask, len) do
    :binary.part(:binary.copy(mask, div(len, 4) + 1), 0, len)
  end

  defp recv_until_marker(sock, buf, marker) do
    case :binary.split(buf, marker) do
      [headers, tail] ->
        {:ok, headers, tail}

      _ ->
        case :gen_tcp.recv(sock, 0, 5_000) do
          {:ok, chunk} -> recv_until_marker(sock, buf <> chunk, marker)
          {:error, r} -> {:error, r}
        end
    end
  end
end
