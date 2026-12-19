defmodule Smalt.Erp.Ledger do
  @moduledoc "Per-vendor chart of accounts + posted entries (Agent). Balances in integer cents."
  use Agent

  @coa [
    %{id: "1000", name: "Cash", type: :asset},
    %{id: "1200", name: "Accounts Receivable", type: :ar},
    %{id: "2000", name: "Accounts Payable", type: :ap},
    %{id: "3000", name: "Retained Earnings", type: :equity},
    %{id: "4000", name: "Revenue", type: :revenue},
    %{id: "5000", name: "Expenses", type: :expense}
  ]

  def start_link(_ \\ []), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  def ensure_started do
    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) ->
        :ok

      nil ->
        case Process.whereis(Smalt.Supervisor) do
          pid when is_pid(pid) ->
            case Supervisor.start_child(Smalt.Supervisor, __MODULE__) do
              {:ok, _} ->
                :ok

              {:error, {:already_started, _}} ->
                :ok

              {:error, reason} ->
                raise "#{inspect(__MODULE__)} failed to start under Smalt.Supervisor: #{inspect(reason)}"
            end

          nil ->
            raise "#{inspect(__MODULE__)} is not running and Smalt.Supervisor is unavailable"
        end
    end
  end

  def reset do
    ensure_started()
    Agent.update(__MODULE__, fn _ -> %{} end)
  end

  def accounts(_vendor), do: @coa

  def post(vendor, je) do
    ensure_started()
    ids = MapSet.new(@coa, & &1.id)

    case Enum.find(je.lines, &(&1.account not in ids)) do
      nil ->
        Agent.update(__MODULE__, &Map.update(&1, vendor, [je], fn l -> l ++ [je] end))
        :ok

      l ->
        {:error, {:unknown_account, l.account}}
    end
  end

  def entries(vendor) do
    ensure_started()
    Agent.get(__MODULE__, &Map.get(&1, vendor, []))
  end

  @doc "Trial balance rows [%{account, name, debit, credit}] with net side only."
  def trial_balance(vendor) do
    lines = entries(vendor) |> Enum.flat_map(& &1.lines)

    for a <- @coa do
      mine = Enum.filter(lines, &(&1.account == a.id))
      net = Enum.sum(Enum.map(mine, & &1.debit)) - Enum.sum(Enum.map(mine, & &1.credit))
      %{account: a.id, name: a.name, debit: max(net, 0), credit: max(-net, 0)}
    end
  end

  @doc "Aging buckets for :ar or :ap as of an ISO date."
  def aging(vendor, type, as_of) do
    acct = Enum.find(@coa, &(&1.type == type)).id
    case Date.from_iso8601(as_of) do
      {:ok, asof} -> {:ok, do_aging(vendor, acct, type, asof)}
      _ -> {:error, :bad_as_of}
    end
  end

  defp do_aging(vendor, acct, type, asof) do
    entries(vendor)
    |> Enum.flat_map(& &1.lines)
    |> Enum.filter(&(&1.account == acct))
    |> Enum.reduce(%{current: 0, d1_30: 0, d31_60: 0, d61_90: 0, d90_plus: 0}, fn l, acc ->
      amt = if type == :ar, do: l.debit - l.credit, else: l.credit - l.debit
      Map.update!(acc, bucket(l.due_date, asof), &(&1 + amt))
    end)
  end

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

defmodule Smalt.Erp.Journal do
  @moduledoc """
  Normalizes vendor journal-entry payloads (QBO, NetSuite, Intacct, Xero) to
  `%{memo, date, lines: [%{account, debit, credit, due_date}]}` (integer cents)
  and imports them, asserting debits == credits.
  """
  alias Smalt.Erp.Money

  @spec normalize(atom(), map()) :: {:ok, map()} | {:error, term()}
  def normalize(:qbo, %{"Line" => lines} = b) when is_list(lines) do
    lines
    |> Enum.map(fn l ->
      d = l["JournalEntryLineDetail"] || %{}
      acct = get_in(d, ["AccountRef", "value"])
      amt = l["Amount"]

      case d["PostingType"] do
        "Debit" -> mk(acct, amt, nil, l["DueDate"])
        "Credit" -> mk(acct, nil, amt, l["DueDate"])
        _ -> {:error, :bad_posting_type}
      end
    end)
    |> wrap(b["TxnDate"], b["PrivateNote"])
  end

  def normalize(:netsuite, %{"line" => %{"items" => items}} = b) when is_list(items) do
    items
    |> Enum.map(fn l -> mk(get_in(l, ["account", "id"]), l["debit"], l["credit"], l["dueDate"]) end)
    |> wrap(b["tranDate"], b["memo"])
  end

  def normalize(:intacct, %{"lines" => lines} = b) when is_list(lines) do
    lines
    |> Enum.map(fn l ->
      amt = l["txnAmount"]

      case l["txnType"] do
        "debit" -> mk(l["glAccount"], amt, nil, l["dueDate"])
        "credit" -> mk(l["glAccount"], nil, amt, l["dueDate"])
        _ -> {:error, :bad_posting_type}
      end
    end)
    |> wrap(b["postingDate"], b["description"])
  end

  def normalize(:xero, %{"JournalLines" => lines} = b) when is_list(lines) do
    lines
    |> Enum.map(fn l ->
      # Xero: positive LineAmount = debit, negative = credit.
      case Money.to_cents(l["LineAmount"]) do
        {:ok, c} when c >= 0 -> mk(l["AccountCode"], Money.fmt(c), nil, l["DueDate"])
        {:ok, c} -> mk(l["AccountCode"], nil, Money.fmt(-c), l["DueDate"])
        e -> e
      end
    end)
    |> wrap(b["Date"], b["Narration"])
  end

  def normalize(_, _), do: {:error, :malformed_journal}

  defp mk(acct, d, c, due) do
    with true <- (is_binary(acct) and acct != "") or {:error, :missing_account},
         {:ok, dc} <- Money.to_cents(d),
         {:ok, cc} <- Money.to_cents(c),
         true <- (dc >= 0 and cc >= 0 and (dc == 0 or cc == 0)) or {:error, :bad_line} do
      {:ok, %{account: acct, debit: dc, credit: cc, due_date: due}}
    end
  end

  defp wrap(results, date, memo) do
    case Enum.find(results, &match?({:error, _}, &1)) do
      nil when results == [] -> {:error, :no_lines}
      nil -> {:ok, %{date: date, memo: memo, lines: Enum.map(results, fn {:ok, l} -> l end)}}
      {:error, _} = e -> e
    end
  end

  @spec balanced?(map()) :: boolean()
  def balanced?(%{lines: ls}),
    do: Enum.sum(Enum.map(ls, & &1.debit)) == Enum.sum(Enum.map(ls, & &1.credit))

  @doc "Import: refuses unbalanced entries and unknown accounts; returns the posted entry."
  @spec import_entry(atom(), map()) :: {:ok, map()} | {:error, term()}
  def import_entry(vendor, body) do
    with {:ok, je} <- normalize(vendor, body),
         :ok <- check_balance(je),
         :ok <- Smalt.Erp.Ledger.post(vendor, je) do
      {:ok, je}
    end
  end

  defp check_balance(je) do
    d = Enum.sum(Enum.map(je.lines, & &1.debit))
    c = Enum.sum(Enum.map(je.lines, & &1.credit))

    cond do
      d == 0 and c == 0 -> {:error, :empty_entry}
      d == c -> :ok
      true -> {:error, {:unbalanced, d, c}}
    end
  end
end

defmodule Smalt.Erp.Money do
  @moduledoc "Amount -> integer cents. Binary floats are refused fail-closed (`0xE896`)."

  @spec to_cents(term()) :: {:ok, integer()} | {:error, :bad_amount | :binary_float_forbidden}
  def to_cents(n) when is_integer(n), do: {:ok, n * 100}
  def to_cents(n) when is_float(n), do: {:error, :binary_float_forbidden}
  def to_cents(nil), do: {:ok, 0}

  @max_raw_amount_bytes 128
  @max_amount_bytes 64

  def to_cents(s) when is_binary(s) and byte_size(s) > @max_raw_amount_bytes,
    do: {:error, :bad_amount}

  def to_cents(s) when is_binary(s) do
    trimmed = String.trim(s)

    if byte_size(trimmed) > @max_amount_bytes do
      {:error, :bad_amount}
    else
      case Regex.run(~r/\A(-)?(\d+)(?:\.(\d{1,2}))?\z/, trimmed) do
        [_, sign, whole, frac] -> {:ok, signed(sign, whole, frac)}
        [_, sign, whole] -> {:ok, signed(sign, whole, "")}
        _ -> {:error, :bad_amount}
      end
    end
  end

  def to_cents(_), do: {:error, :bad_amount}

  defp signed(sign, whole, frac) do
    c = String.to_integer(whole) * 100 + String.to_integer(String.pad_trailing(frac, 2, "0"))
    if sign == "-", do: -c, else: c
  end

  @spec fmt(integer()) :: String.t()
  def fmt(c) do
    s = if c < 0, do: "-", else: ""
    a = abs(c)
    s <> Integer.to_string(div(a, 100)) <> "." <> String.pad_leading(Integer.to_string(rem(a, 100)), 2, "0")
  end
end
