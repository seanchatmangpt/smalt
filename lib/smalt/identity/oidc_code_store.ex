defmodule Smalt.Identity.OidcCodeStore do
  @moduledoc """
  Lazy shadow ETS store for issued-but-unredeemed authorization codes
  (T05 scope: /authorize lands in a later lane; codes are seeded directly
  through `insert/2` — court-visible, honest standing).

  The table is created lazily under a :global trans lock and uses
  `heir: :init` so codes survive the death of the creating process.
  Single-use is atomic via `:ets.take`.

  Codes expire: each record carries `inserted_at` / `expires_at` (unix
  seconds; TTL from `config :smalt, :oidc_code_ttl`, default 600). An expired
  code is indistinguishable from an unknown one on `take/2` / `peek/2`.
  Every insert lazily sweeps expired rows (bounded per call) and enforces a
  hard cap (`config :smalt, :oidc_code_max`, default 10_000) by evicting the
  oldest rows.

  The clock is injectable: `now` may be an integer (unix seconds) or a
  0-arity fun; default `System.system_time(:second)`.
  """

  @table :smalt_oidc_codes
  @default_ttl 600
  @default_max 10_000
  @sweep_batch 1_000

  @doc """
  Seeds an authorization code. `attrs` carries `client_id`, `redirect_uri`,
  optional `code_challenge` / `code_challenge_method` ("S256" or "plain"),
  `sub`, `tenant`, `nonce`. `opts`: `:now` (integer | fun), `:ttl`, `:max`.
  """
  @spec insert(String.t(), map(), keyword()) :: :ok
  def insert(code, attrs, opts \\ []) when is_binary(code) and byte_size(code) > 0 do
    ensure_table()
    now = resolve_now(Keyword.get(opts, :now))
    ttl = Keyword.get(opts, :ttl) || Application.get_env(:smalt, :oidc_code_ttl, @default_ttl)
    max = Keyword.get(opts, :max) || Application.get_env(:smalt, :oidc_code_max, @default_max)

    sweep_expired(now)

    record =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.merge(%{
        "code" => code,
        "inserted_at" => now,
        "expires_at" => now + ttl,
        "used" => false
      })

    :ets.insert(@table, {code, record})
    enforce_cap(max)
    :ok
  end

  @doc """
  Atomically consumes a code (take-and-delete, single-use).
  Returns `{:ok, record}` or `{:error, :unknown_code}` (also for expired).
  """
  @spec take(String.t(), integer() | (-> integer()) | nil) ::
          {:ok, map()} | {:error, :unknown_code}
  def take(code, now \\ nil) when is_binary(code) do
    ensure_table()
    now = resolve_now(now)

    case :ets.take(@table, code) do
      [{^code, record}] -> if live?(record, now), do: {:ok, record}, else: {:error, :unknown_code}
      [] -> {:error, :unknown_code}
    end
  end

  @doc """
  Non-destructive peek (courts and diagnostics; never consumes).
  """
  @spec peek(String.t(), integer() | (-> integer()) | nil) ::
          {:ok, map()} | {:error, :unknown_code}
  def peek(code, now \\ nil) when is_binary(code) do
    ensure_table()
    now = resolve_now(now)

    case :ets.lookup(@table, code) do
      [{^code, record}] -> if live?(record, now), do: {:ok, record}, else: {:error, :unknown_code}
      [] -> {:error, :unknown_code}
    end
  end

  @doc "Number of stored codes (including not-yet-swept expired rows)."
  @spec count() :: non_neg_integer()
  def count do
    ensure_table()
    :ets.info(@table, :size)
  end

  defp live?(%{"expires_at" => exp}, now), do: now < exp
  defp live?(_record, _now), do: true

  defp resolve_now(nil) do
    case Application.get_env(:smalt, :oidc_now_fun) do
      f when is_function(f, 0) -> f.()
      _ -> System.system_time(:second)
    end
  end

  defp resolve_now(n) when is_integer(n), do: n
  defp resolve_now(f) when is_function(f, 0), do: f.()

  # Bounded lazy sweep: delete up to @sweep_batch expired rows.
  defp sweep_expired(now) do
    ms = [{{:_, %{"expires_at" => :"$1"}}, [{:<, :"$1", now}], [true]}]

    case :ets.select(@table, ms |> Enum.map(fn {h, g, _} -> {h, g, [:"$_"]} end), @sweep_batch) do
      {rows, _cont} -> Enum.each(rows, fn {k, _} -> :ets.delete(@table, k) end)
      :"$end_of_table" -> :ok
    end
  end

  # Hard cap: evict oldest by inserted_at until size <= max.
  defp enforce_cap(max) do
    size = :ets.info(@table, :size)

    if size > max do
      @table
      |> :ets.tab2list()
      |> Enum.sort_by(fn {_k, r} -> Map.get(r, "inserted_at", 0) end)
      |> Enum.take(size - max)
      |> Enum.each(fn {k, _} -> :ets.delete(@table, k) end)
    end

    :ok
  end

  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      create_table()
    end
  end

  defp create_table do
    :global.trans({{__MODULE__, :table_lock}, node()}, fn ->
      if :ets.whereis(@table) == :undefined do
        # `{:heir, :init, nil}` (atom shorthand) is refused by erts-17.1
        # option validation ("invalid options"); the same semantics — heir
        # to the init process — hold by handing the real pid.
        opts = [
          :named_table,
          :public,
          :set,
          {:read_concurrency, true}
        ]

        opts =
          case Process.whereis(:init) do
            init when is_pid(init) -> [{:heir, init, []} | opts]
            _ -> opts
          end

        try do
          :ets.new(@table, opts)
        rescue
          ArgumentError -> :ok
        end
      end
    end)

    :ok
  end
end
