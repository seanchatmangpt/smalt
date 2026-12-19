defmodule Smalt.H08.RatesRouter do
  @moduledoc """
  H08 rates routes, forwarded from `Smalt.Rates.Http` (catch-all): NY Fed SOFR/EFFR
  `last/N` and `search` in the real markets-API shape, the SOFR curve and compounded average,
  and stateful ABS loan tapes.
  """
  use Plug.Router
  alias Smalt.H08.{AbsTape, SofrCurve}
  alias Smalt.Rates.NyFed

  plug(:match)
  plug(Plug.Parsers, parsers: [:json], pass: ["*/*"], json_decoder: Jason)
  plug(:dispatch)

  defp json(conn, s, body), do: conn |> put_resp_content_type("application/json") |> send_resp(s, Jason.encode!(body))
  defp bad(conn, msg), do: json(conn, 400, %{"error" => msg})

  defp series(conn, type) do
    # Shared by last/N and search; rows are newest first.
    %{"refRates" => rows} = NyFed.ref_rates(type)
    {conn, rows}
  end

  get "/api/rates/secured/sofr/last/:n" do
    last(conn, :sofr, n)
  end

  get "/api/rates/unsecured/effr/last/:n" do
    last(conn, :effr, n)
  end

  get "/api/rates/secured/sofr/search.json" do
    search(conn, :sofr)
  end

  get "/api/rates/unsecured/effr/search.json" do
    search(conn, :effr)
  end

  get "/h08/sofr/curve" do
    json(conn, 200, SofrCurve.curve())
  end

  get "/h08/sofr/average" do
    conn = fetch_query_params(conn)
    {s, e} = {conn.query_params["start"], conn.query_params["end"]}

    if is_date(s) and is_date(e) and s <= e do
      case SofrCurve.average(s, e) do
        {:ok, m} -> json(conn, 200, m)
        {:error, :no_data} -> json(conn, 404, %{"error" => "no_data"})
      end
    else
      bad(conn, "start and end must be ISO dates with start <= end")
    end
  end

  post "/h08/abs/tape" do
    p = conn.body_params

    with id when is_binary(id) and id != "" <- p["pool_id"],
         c when is_integer(c) and c > 0 <- p["principal_cents"],
         n when is_integer(n) and n > 0 and n <= 5000 <- p["n"],
         d when is_binary(d) <- p["as_of"],
         true <- is_date(d) do
      case AbsTape.store(AbsTape.build(id, c, n, d)) do
        {:ok, t} -> json(conn, 201, t)
        {:error, :exists} -> json(conn, 409, %{"error" => "tape exists for pool_id"})
      end
    else
      _ -> json(conn, 422, %{"error" => "pool_id, principal_cents>0, 0<n<=5000, as_of ISO date required"})
    end
  end

  get "/h08/abs/tape/:pool_id" do
    case AbsTape.fetch(pool_id) do
      nil -> json(conn, 404, %{"error" => "not_found"})
      t -> json(conn, 200, t)
    end
  end

  match _ do
    json(conn, 404, %{"error" => "not_found"})
  end

  defp is_date(d), do: is_binary(d) and match?({:ok, _}, Date.from_iso8601(d))

  defp last(conn, type, file) do
    with [_, n] <- Regex.run(~r/\A(\d+)\.json\z/, file),
         {k, ""} <- Integer.parse(n),
         true <- k >= 1 do
      {conn, rows} = series(conn, type)
      json(conn, 200, %{"refRates" => Enum.take(rows, k)})
    else
      _ -> bad(conn, "last/N requires a positive integer N.json")
    end
  end

  defp search(conn, type) do
    conn = fetch_query_params(conn)
    {s, e} = {conn.query_params["startDate"], conn.query_params["endDate"]}

    if is_date(s) and (e == nil or is_date(e)) and (e == nil or s <= e) do
      {conn, rows} = series(conn, type)
      json(conn, 200, %{"refRates" => Enum.filter(rows, &(&1["effectiveDate"] >= s and (e == nil or &1["effectiveDate"] <= e)))})
    else
      bad(conn, "startDate required (ISO), endDate optional (ISO) and >= startDate")
    end
  end
end

defmodule Smalt.H08.SofrCurve do
  @moduledoc """
  SOFR term structure and compounded-in-arrears average, integer math only.
  Curve points are `{tenor_days, zero_bps}` anchored on the latest NY Fed SOFR print plus
  the knot offsets in `Vocab.curve_knots/0`; discount factor = 1/(1 + z*t/360) in
  parts-per-billion (half-up). The average compounds the published daily series
  (act/360), each print accruing until the next print, the last for one day.
  """
  alias Smalt.H08.Vocab
  alias Smalt.Rates.NyFed

  @ppb 1_000_000_000

  def curve(spot_bps \\ NyFed.latest_bps(:sofr)) do
    points = for {t, off} <- Vocab.curve_knots(), do: [t, spot_bps + off]

    dfs =
      for [t, z] <- points do
        den = 3_600_000 + z * t
        %{"tenor_days" => t, "zero_bps" => z, "df_ppb" => div(2 * @ppb * 3_600_000 + den, 2 * den)}
      end

    %{"source" => "NYFED_SOFR", "spot_bps" => spot_bps, "day_count" => "ACT/360", "points" => points,
      "discount_factors" => dfs}
  end

  defp series do
    %{"refRates" => rows} = NyFed.ref_rates(:sofr)

    rows
    |> Enum.map(fn r -> {r["effectiveDate"], round(r["percentRate"] * 10_000)} end)
    |> Enum.sort()
  end

  @doc "Compounded average over [start, end] inclusive prints; {:ok, map} | {:error, :no_data}."
  def average(start_date, end_date) do
    rows = Enum.filter(series(), fn {d, _} -> d >= start_date and d <= end_date end)

    if rows == [] do
      {:error, :no_data}
    else
      days =
        rows
        |> Enum.with_index()
        |> Enum.map(fn {{d, r}, i} ->
          case Enum.at(rows, i + 1) do
            {nd, _} -> {r, Date.diff(Date.from_iso8601!(nd), Date.from_iso8601!(d))}
            nil -> {r, 1}
          end
        end)

      scale = 1_000_000_000_000
      den = 360_000_000

      idx =
        Enum.reduce(days, scale, fn {r, d}, acc ->
          acc + div(2 * acc * r * d + den, 2 * den)
        end)

      total = days |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      # (idx/scale - 1) * 360 / total, expressed as percent * 10000.
      growth = idx - scale
      avg = div(2 * growth * 360 * 1_000_000 + scale * total, 2 * scale * total)

      {:ok,
       %{"start" => elem(hd(rows), 0), "end" => elem(List.last(rows), 0), "observations" => length(rows),
         "accrual_days" => total, "index_e12" => idx, "average_percent_x10000" => avg}}
    end
  end
end

defmodule Smalt.H08.AbsTape do
  @moduledoc """
  ABS loan tape: expands an `AbsPool` barrel into per-loan rows (rate, term, seasoning,
  origination month, level payment) with integer math, plus pool strats (WAC, WAM,
  scheduled payment). Level payment = P*r*(1+r)^n/((1+r)^n-1), r = rate_bps/120000,
  rounded half-up. Tapes are stored by pool id; re-posting a pool id conflicts.
  """
  alias Smalt.H08.{Ledger, Vocab}
  alias Smalt.Rates.AbsPool

  def build(pool_id, principal_cents, n, as_of) do
    pool = AbsPool.pool(pool_id, principal_cents, n)
    rates = Vocab.tape_rates_bps()
    terms = Vocab.tape_terms()
    seas = Vocab.tape_seasoning()

    loans =
      pool["receivables"]
      |> Enum.with_index()
      |> Enum.map(fn {r, i} ->
        rate = Enum.at(rates, rem(i, length(rates)))
        term = Enum.at(terms, rem(i, length(terms)))
        s = Enum.at(seas, rem(i, length(seas)))
        remaining = term - s
        p = r["principal_cents"]

        %{"loan_id" => r["receivable_id"], "principal_cents" => p, "rate_bps" => rate, "original_term_months" => term,
          "seasoning_months" => s, "remaining_term_months" => remaining, "origination_month" => back(as_of, s),
          "payment_cents" => payment(p, rate, remaining)}
      end)

    total = Enum.sum(Enum.map(loans, & &1["principal_cents"]))
    wac = half_up(Enum.sum(for l <- loans, do: l["principal_cents"] * l["rate_bps"]), total)
    wam = half_up(Enum.sum(for l <- loans, do: l["principal_cents"] * l["remaining_term_months"]), total)

    %{"pool_id" => pool_id, "as_of" => as_of, "loans" => loans,
      "summary" => %{"loan_count" => length(loans), "principal_cents" => total, "wac_bps" => wac, "wam_months" => wam,
                     "scheduled_payment_cents" => Enum.sum(Enum.map(loans, & &1["payment_cents"]))}}
  end

  def payment(p, rate_bps, n) when n > 0 and p >= 0 do
    b = 120_000
    a = b + rate_bps
    an = Integer.pow(a, n)
    bn = Integer.pow(b, n)
    half_up(p * rate_bps * an, b * (an - bn))
  end

  def payment(_, _, _), do: 0

  defp half_up(_num, 0), do: 0
  defp half_up(num, den), do: div(2 * num + den, 2 * den)

  defp back(<<y::binary-size(4), "-", m::binary-size(2), _::binary>>, months) do
    total = String.to_integer(y) * 12 + String.to_integer(m) - 1 - months
    ny = div(total, 12)
    nm = rem(total, 12) + 1
    "#{ny}-#{nm |> Integer.to_string() |> String.pad_leading(2, "0")}"
  end

  def store(%{"pool_id" => id} = tape) do
    if Ledger.get({:tape, id}), do: {:error, :exists}, else: {:ok, Ledger.put_kv({:tape, id}, tape)}
  end

  def fetch(id), do: Ledger.get({:tape, id})
end
