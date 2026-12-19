defmodule Smalt.H09.Arap do
  @moduledoc "AR/AP sync: idempotent upsert by external_id, version cursor, open-balance aging."
  alias Smalt.H09.{Vocab, State}

  @kinds ~w(ar ap)

  def sync(%{"entity" => ent, "kind" => kind, "records" => recs}) when is_binary(ent) and kind in @kinds and is_list(recs) do
    with {:ok, rs} <- norm(recs) do
      State.update(fn s ->
        key = {ent, kind}
        cur = Map.get(s.arap, key, %{})

        {cur2, counts} =
          Enum.reduce(rs, {cur, %{created: 0, updated: 0, unchanged: 0}}, fn r, {m, c} ->
            case Map.get(m, r.external_id) do
              nil -> {Map.put(m, r.external_id, r), Map.update!(c, :created, &(&1 + 1))}
              ^r -> {m, Map.update!(c, :unchanged, &(&1 + 1))}
              _ -> {Map.put(m, r.external_id, r), Map.update!(c, :updated, &(&1 + 1))}
            end
          end)

        changed = counts.created + counts.updated > 0
        v = if changed, do: s.version + 1, else: s.version
        {{:ok, Map.put(counts, :cursor, v)}, %{s | arap: Map.put(s.arap, key, cur2), version: v}}
      end)
    end
  end

  def sync(_), do: {:error, {Vocab.err(:invalid), [:entity, :kind, :records]}}

  defp norm(recs) do
    Enum.reduce_while(recs, {:ok, []}, fn r, {:ok, acc} ->
      if is_map(r) and is_binary(r["external_id"]) and is_integer(r["amount_cents"]) and r["amount_cents"] >= 0 and
           r["status"] in ["open", "paid"] do
        {:cont,
         {:ok,
          acc ++
            [%{external_id: r["external_id"], counterparty: r["counterparty"], amount_cents: r["amount_cents"], due_date: r["due_date"], status: r["status"]}]}}
      else
        {:halt, {:error, {Vocab.err(:invalid), [:records]}}}
      end
    end)
  end

  def get(ent, kind, as_of) when kind in @kinds do
    case Date.from_iso8601(as_of) do
      {:ok, asof} ->
        recs = State.get(fn s -> s.arap |> Map.get({ent, kind}, %{}) |> Map.values() end)
        open = Enum.filter(recs, &(&1.status == "open"))
        aging = Enum.reduce(open, %{current: 0, d1_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0}, fn r, a -> Map.update!(a, bucket(r.due_date, asof), &(&1 + r.amount_cents)) end)

        {:ok,
         %{
           entity: ent,
           kind: kind,
           record_count: length(recs),
           open_count: length(open),
           open_balance_cents: open |> Enum.map(& &1.amount_cents) |> Enum.sum(),
           aging: aging,
           records: Enum.sort_by(recs, & &1.external_id)
         }}

      _ ->
        {:error, {Vocab.err(:invalid), [:as_of]}}
    end
  end

  def get(_, _, _), do: {:error, {Vocab.err(:invalid), [:kind]}}

  defp bucket(nil, _), do: :current

  defp bucket(due, asof) do
    case Date.from_iso8601(due) do
      {:ok, d} ->
        age = Date.diff(asof, d)

        cond do
          age <= 0 -> :current
          age <= 30 -> :d1_30
          age <= 60 -> :d31_60
          age <= 90 -> :d61_90
          true -> :d90_plus
        end

      _ ->
        :current
    end
  end
end

defmodule Smalt.H09.SalesTax do
  @moduledoc "State sales-tax return computation. Integer cents; basis-point rates; half-up rounding."
  alias Smalt.H09.Vocab

  def compute(%{"state" => st, "period" => per, "lines" => lines} = b) when is_binary(st) and is_list(lines) do
    rates = Map.merge(Vocab.state_rates_bps(), ints(b["rates_bps"]))

    with {:ok, bps} <- fetch_rate(rates, st),
         {:ok, {y, m}} <- period(per),
         {:ok, rows} <- rows(lines, bps) do
      gross = sum(rows, :gross_cents)
      exempt = sum(rows, :exempt_cents)
      returns = sum(rows, :returns_cents)
      taxable = sum(rows, :taxable_cents)
      tax = sum(rows, :tax_cents)
      timely = b["timely"] == true
      disc = if timely, do: min(half_up(tax * Vocab.vendor_discount_bps(), 10_000), Vocab.vendor_discount_cap_cents()), else: 0

      {:ok,
       %{
         state: st,
         period: per,
         rate_bps: bps,
         lines: rows,
         gross_cents: gross,
         exempt_cents: exempt,
         returns_cents: returns,
         taxable_cents: taxable,
         tax_cents: tax,
         vendor_discount_cents: disc,
         net_due_cents: tax - disc,
         due_date: due_date(y, m) |> Date.to_iso8601()
       }}
    end
  end

  def compute(_), do: {:error, {Vocab.err(:invalid), [:state, :period, :lines]}}

  defp ints(%{} = m), do: for({k, v} <- m, is_binary(k), is_integer(v) and v >= 0, into: %{}, do: {k, v})
  defp ints(_), do: %{}

  defp fetch_rate(rates, st) do
    case Map.fetch(rates, st) do
      {:ok, r} -> {:ok, r}
      :error -> {:error, {Vocab.err(:unknown_state), st}}
    end
  end

  defp period(<<y::binary-size(4), "-", m::binary-size(2)>>) do
    with {yi, ""} <- Integer.parse(y), {mi, ""} <- Integer.parse(m), true <- mi in 1..12 do
      {:ok, {yi, mi}}
    else
      _ -> {:error, {Vocab.err(:bad_period), :format}}
    end
  end

  defp period(_), do: {:error, {Vocab.err(:bad_period), :format}}

  defp rows(lines, bps) do
    Enum.reduce_while(lines, {:ok, []}, fn l, {:ok, acc} ->
      with %{} <- l,
           g when is_integer(g) and g >= 0 <- l["gross_cents"],
           e when is_integer(e) and e >= 0 <- Map.get(l, "exempt_cents", 0),
           r when is_integer(r) and r >= 0 <- Map.get(l, "returns_cents", 0),
           true <- e + r <= g do
        t = g - e - r
        row = %{jurisdiction: l["jurisdiction"], gross_cents: g, exempt_cents: e, returns_cents: r, taxable_cents: t, tax_cents: half_up(t * bps, 10_000)}
        {:cont, {:ok, acc ++ [row]}}
      else
        _ -> {:halt, {:error, {Vocab.err(:invalid), [:lines]}}}
      end
    end)
  end

  defp sum(rows, k), do: rows |> Enum.map(&Map.fetch!(&1, k)) |> Enum.sum()
  defp half_up(n, d), do: div(n * 2 + d, 2 * d)

  # due on the configured day of the following month, rolled forward off weekends
  defp due_date(y, m) do
    {ny, nm} = if m == 12, do: {y + 1, 1}, else: {y, m + 1}
    d = Date.new!(ny, nm, Vocab.sales_tax_due_day())

    case Date.day_of_week(d) do
      6 -> Date.add(d, 2)
      7 -> Date.add(d, 1)
      _ -> d
    end
  end
end

defmodule Smalt.H09.Journal do
  @moduledoc "ERP journal: balanced-entry validation, GL accounts, stateful posting, trial balance. Integer cents."
  alias Smalt.H09.{Vocab, State}

  def accounts, do: Vocab.gl_accounts()

  @doc "Validate body %{\"entry_id\", \"lines\" => [%{\"account\", \"debit_cents\"|\"credit_cents\"}]}."
  def validate(%{"lines" => lines} = b) when is_list(lines) and length(lines) >= 2 do
    ids = MapSet.new(accounts(), & &1.id)

    with {:ok, ls} <- norm(lines),
         nil <- Enum.find(ls, &(not MapSet.member?(ids, &1.account))) |> unknown(),
         d = ls |> Enum.map(& &1.debit) |> Enum.sum(),
         c = ls |> Enum.map(& &1.credit) |> Enum.sum(),
         true <- d == c or {:error, {Vocab.err(:unbalanced), %{debits: d, credits: c}}} do
      {:ok, %{entry_id: b["entry_id"], entity: b["entity"], lines: ls, debit_total_cents: d, credit_total_cents: c}}
    else
      {:error, _} = e -> e
    end
  end

  def validate(_), do: {:error, {Vocab.err(:invalid), [:lines]}}

  defp unknown(nil), do: nil
  defp unknown(l), do: {:error, {Vocab.err(:unknown_account), l.account}}

  defp norm(lines) do
    Enum.reduce_while(lines, {:ok, []}, fn l, {:ok, acc} ->
      d = if is_map(l), do: Map.get(l, "debit_cents", 0), else: nil
      c = if is_map(l), do: Map.get(l, "credit_cents", 0), else: nil

      if is_binary(l["account"]) and is_integer(d) and is_integer(c) and d >= 0 and c >= 0 and (d > 0) != (c > 0) do
        {:cont, {:ok, acc ++ [%{account: l["account"], debit: d, credit: c, memo: l["memo"]}]}}
      else
        {:halt, {:error, {Vocab.err(:invalid), [:lines]}}}
      end
    end)
  end

  def post(%{"entity" => ent, "entry_id" => id} = b) when is_binary(ent) and is_binary(id) do
    with {:ok, je} <- validate(b) do
      State.update(fn s ->
        list = Map.get(s.journal, ent, [])

        if Enum.any?(list, &(&1.entry_id == id)) do
          {{:error, {Vocab.err(:duplicate), id}}, s}
        else
          {{:ok, %{je | entity: ent} |> Map.put(:seq, length(list) + 1)}, %{s | journal: Map.put(s.journal, ent, list ++ [Map.put(je, :seq, length(list) + 1)])}}
        end
      end)
    end
  end

  def post(_), do: {:error, {Vocab.err(:invalid), [:entity, :entry_id]}}

  @doc "Trial balance for one entity (or all when nil); totals must match."
  def trial_balance(entity) do
    lines =
      State.get(fn s ->
        case entity do
          nil -> s.journal |> Map.values() |> List.flatten()
          e -> Map.get(s.journal, e, [])
        end
      end)
      |> Enum.flat_map(& &1.lines)

    rows =
      for a <- accounts() do
        mine = Enum.filter(lines, &(&1.account == a.id))
        net = Enum.sum(Enum.map(mine, & &1.debit)) - Enum.sum(Enum.map(mine, & &1.credit))
        %{account: a.id, name: a.name, debit_cents: max(net, 0), credit_cents: max(-net, 0)}
      end

    d = rows |> Enum.map(& &1.debit_cents) |> Enum.sum()
    c = rows |> Enum.map(& &1.credit_cents) |> Enum.sum()
    %{rows: rows, debit_total_cents: d, credit_total_cents: c, balanced: d == c}
  end
end

defmodule Smalt.H09.State do
  @moduledoc "Single Agent holding H09 stateful planes: journals, AR/AP, filings."
  @doc "Supervised child spec (child of `Smalt.Plane.DataSupervisor`)."
  def child_spec(_opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [[]]}, restart: :permanent}
  end

  def start_link(_opts \\ []), do: Agent.start_link(fn -> fresh() end, name: __MODULE__)

  @doc "Plain whereis; restarts under the supervisor if stopped, raises if the plane is absent."
  def ensure_started do
    case Process.whereis(__MODULE__) do
      nil -> Smalt.Plane.DataSupervisor.ensure_child(__MODULE__)
      _ -> :ok
    end
  end

  def fresh, do: %{journal: %{}, arap: %{}, filings: %{}, version: 0}

  def reset do
    ensure_started()
    Agent.update(__MODULE__, fn _ -> fresh() end)
  end

  def get(fun) do
    ensure_started()
    Agent.get(__MODULE__, fun)
  end

  def update(fun) do
    ensure_started()
    Agent.get_and_update(__MODULE__, fun)
  end
end
