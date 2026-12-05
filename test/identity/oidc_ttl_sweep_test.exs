defmodule Smalt.Identity.OidcTtlSweepTest do
  use ExUnit.Case, async: false

  import Plug.Test

  alias Smalt.Identity.{OidcAuthorize, OidcCodeStore}

  setup do
    # clean slate: eviction is oldest-first across the whole table
    _ = OidcCodeStore.count()
    :ets.delete_all_objects(:smalt_oidc_codes)
    _ = OidcAuthorize.refresh_count()
    :ets.delete_all_objects(:smalt_oidc_refresh_tokens)

    prev_now_fun = Application.get_env(:smalt, :oidc_now_fun)
    prev_refresh_max = Application.get_env(:smalt, :oidc_refresh_max)

    on_exit(fn ->
      if prev_now_fun == nil do
        Application.delete_env(:smalt, :oidc_now_fun)
      else
        Application.put_env(:smalt, :oidc_now_fun, prev_now_fun)
      end

      if prev_refresh_max == nil do
        Application.delete_env(:smalt, :oidc_refresh_max)
      else
        Application.put_env(:smalt, :oidc_refresh_max, prev_refresh_max)
      end
    end)

    :ok
  end

  defp uniq(p), do: p <> Integer.to_string(System.unique_integer([:positive]))

  test "expired code is indistinguishable from unknown on take" do
    c = uniq("ttl-take-")
    :ok = OidcCodeStore.insert(c, %{client_id: "x"}, now: 1_000, ttl: 60)
    assert {:ok, %{"expires_at" => 1_060}} = OidcCodeStore.peek(c, 1_059)
    assert {:error, :unknown_code} = OidcCodeStore.take(c, 1_060)
    assert {:error, :unknown_code} = OidcCodeStore.take(c, 1_000)
  end

  test "live code is taken once" do
    c = uniq("ttl-live-")
    :ok = OidcCodeStore.insert(c, %{client_id: "x"}, now: 1_000, ttl: 60)
    assert {:ok, _} = OidcCodeStore.take(c, 1_030)
    assert {:error, :unknown_code} = OidcCodeStore.take(c, 1_030)
  end

  test "insert lazily sweeps expired codes" do
    old = uniq("ttl-sweep-old-")
    :ok = OidcCodeStore.insert(old, %{}, now: 1, ttl: 10)
    fresh = uniq("ttl-sweep-new-")
    :ok = OidcCodeStore.insert(fresh, %{}, now: 5_000_000_000, ttl: 10)
    # raw row is gone: even a clock before expiry cannot see it
    assert {:error, :unknown_code} = OidcCodeStore.peek(old, 2)
    assert {:ok, _} = OidcCodeStore.peek(fresh, 5_000_000_000)
  end

  test "hard cap evicts oldest codes" do
    tag = uniq("cap-")
    codes = for i <- 1..5, do: "#{tag}-#{i}"

    for {c, i} <- Enum.with_index(codes, 1) do
      :ok = OidcCodeStore.insert(c, %{}, now: i, ttl: 100_000_000_000, max: 100)
    end

    assert OidcCodeStore.count() == 5
    newest = "#{tag}-new"
    :ok = OidcCodeStore.insert(newest, %{}, now: 100, ttl: 100_000_000_000, max: 4)

    assert OidcCodeStore.count() == 4
    assert {:ok, _} = OidcCodeStore.peek(newest, 100)
    assert {:error, :unknown_code} = OidcCodeStore.peek(Enum.at(codes, 0), 100)
    assert {:error, :unknown_code} = OidcCodeStore.peek(Enum.at(codes, 1), 100)
    assert {:ok, _} = OidcCodeStore.peek(Enum.at(codes, 4), 100)
  end

  test "expired refresh token is rejected as not found; live one rotates row" do
    Application.put_env(:smalt, :oidc_now_fun, fn -> 100 end)
    rt = OidcAuthorize.mint_refresh_token(%{"sub" => "u"}, "cid")
    assert %{record: %{"expires_at" => exp}} = OidcAuthorize.refresh_row(rt)
    assert exp == 100 + 86_400

    Application.put_env(:smalt, :oidc_now_fun, fn -> exp end)

    conn =
      conn(:post, "/token")
      |> Map.put(:body_params, %{"refresh_token" => rt, "client_id" => "cid"})
      |> OidcAuthorize.refresh_grant()

    assert conn.status == 400
    assert conn.resp_body =~ "refresh token not found"
    assert OidcAuthorize.refresh_row(rt) == nil
  end

  test "refresh mint sweeps expired and enforces the hard cap" do
    Application.put_env(:smalt, :oidc_now_fun, fn -> 10 end)
    stale = OidcAuthorize.mint_refresh_token(%{}, "cid")

    Application.put_env(:smalt, :oidc_now_fun, fn -> 10 + 86_400 + 1 end)
    fresh = OidcAuthorize.mint_refresh_token(%{}, "cid")
    assert OidcAuthorize.refresh_row(stale) == nil
    assert OidcAuthorize.refresh_row(fresh)

    Application.put_env(:smalt, :oidc_refresh_max, 2)
    t = fn s -> Application.put_env(:smalt, :oidc_now_fun, fn -> s end) end
    t.(10 + 86_400 + 2)
    a = OidcAuthorize.mint_refresh_token(%{}, "cid")
    t.(10 + 86_400 + 3)
    b = OidcAuthorize.mint_refresh_token(%{}, "cid")

    assert OidcAuthorize.refresh_count() == 2
    assert OidcAuthorize.refresh_row(b)
    assert OidcAuthorize.refresh_row(a)
    assert OidcAuthorize.refresh_row(fresh) == nil
  end
end
