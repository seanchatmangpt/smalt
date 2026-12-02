defmodule Smalt.DataPlane.AzureCacheGlobTest do
  # W241 court: KEYS glob matching is a linear-ish two-pointer matcher, not a
  # regex, so many-`*` patterns cannot backtrack catastrophically. Real engine,
  # real Cachex keyspace, unique account per test.
  use ExUnit.Case, async: false

  alias Smalt.DataPlane.AzureCache

  setup do
    account = "glob-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    {:ok, account: account}
  end

  defp seed(account, keys) do
    for k <- keys, do: {:ok, "+OK\r\n"} = AzureCache.handle(account, ["SET", k, "v"])
  end

  defp keys(account, pattern) do
    {:ok, wire} = AzureCache.handle(account, ["KEYS", pattern])
    decode_array(wire)
  end

  defp decode_array(wire) do
    [header | rest] = String.split(wire, "\r\n", trim: true)
    "*" <> n = header
    items = rest |> Enum.chunk_every(2) |> Enum.map(fn [_len, v] -> v end)
    assert length(items) == String.to_integer(n)
    items
  end

  test "plain globs match correctly", %{account: account} do
    seed(account, ["user:1", "user:2", "admin:1", "hello", "hallo", "hllo", "ax", "bx", "dx"])

    assert keys(account, "user:*") == ["user:1", "user:2"]
    assert keys(account, "h?llo") == ["hallo", "hello"]
    assert keys(account, "[a-c]x") == ["ax", "bx"]
    assert keys(account, "[^a-c]x") == ["dx"]
    assert keys(account, "h\\?llo") == []
    assert keys(account, "*") |> length() == 9
  end

  test "pathological many-star pattern completes within deadline", %{account: account} do
    seed(account, for(i <- 1..50, do: String.duplicate("a", 39) <> Integer.to_string(rem(i, 10))))
    pattern = "a*a*a*a*a*a*a*a*a*b"

    task = Task.async(fn -> AzureCache.handle(account, ["KEYS", pattern]) end)

    case Task.yield(task, 2_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, wire}} -> assert decode_array(wire) == []
      other -> flunk("KEYS did not complete within 2s: #{inspect(other)}")
    end
  end

  test "over-long pattern is a typed error", %{account: account} do
    assert {:error, wire} = AzureCache.handle(account, ["KEYS", String.duplicate("*", 4097)])
    assert wire =~ "pattern too long"
  end
end
