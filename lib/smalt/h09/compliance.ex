defmodule Smalt.H09.Fire do
  @moduledoc """
  1099 e-file planes. FIRE: fixed-width 750-byte T/A/B/C/F records for 1099-NEC (Pub 1220
  layout; B-record offsets: year 2-5, TIN type 11, TIN 12-20, amount1 55-66, amount4 91-102,
  name 248-287, sequence 500-507). IRIS: JSON submission with stateful duplicate detection.
  Integer cents only.
  """
  alias Smalt.H09.{Vocab, State}

  @tin ~r/\A\d{9}\z/

  def build_file(%{"year" => y, "transmitter_tin" => ttin, "transmitter_control" => tcc, "payer" => p, "payees" => ps})
      when is_integer(y) and is_binary(ttin) and is_binary(tcc) and is_map(p) and is_list(ps) and ps != [] do
    with :ok <- tin_ok(ttin),
         :ok <- tin_ok(p["tin"]),
         :ok <- name_ok(p["name"]),
         {:ok, payees} <- payees(ps) do
      n = length(payees)
      sum1 = payees |> Enum.map(& &1.nec) |> Enum.sum()
      sum4 = payees |> Enum.map(& &1.withheld) |> Enum.sum()

      t = rec("T", 750, [{2, num(y, 4)}, {7, ttin}, {16, pad(tcc, 5)}, {500, num(1, 8)}])
      a = rec("A", 750, [{2, num(y, 4)}, {12, p["tin"]}, {21, name_control(p["name"])}, {26, "NE"}, {28, "14"}, {41, pad(p["name"], 40)}, {500, num(2, 8)}])

      bs =
        payees
        |> Enum.with_index(3)
        |> Enum.map(fn {x, seq} ->
          rec("B", 750, [
            {2, num(y, 4)},
            {7, name_control(x.name)},
            {11, "2"},
            {12, x.tin},
            {21, pad(x.account, 20)},
            {55, num(x.nec, 12)},
            {91, num(x.withheld, 12)},
            {248, pad(x.name, 40)},
            {500, num(seq, 8)}
          ])
        end)

      cseq = n + 3
      c = rec("C", 750, [{2, num(n, 8)}, {16, num(sum1, 18)}, {70, num(sum4, 18)}, {500, num(cseq, 8)}])
      f = rec("F", 750, [{2, num(1, 8)}, {10, String.duplicate("0", 21)}, {50, num(n, 8)}, {500, num(cseq + 1, 8)}])
      records = [t, a] ++ bs ++ [c, f]

      {:ok,
       %{
         record_length: Vocab.fire_record_len(),
         record_count: length(records),
         payee_count: n,
         control_total_amount1_cents: sum1,
         control_total_amount4_cents: sum4,
         records: records
       }}
    end
  end

  def build_file(_), do: {:error, {Vocab.err(:invalid), [:year, :transmitter_tin, :transmitter_control, :payer, :payees]}}

  @doc "Parse a B-record back to fields (round-trip witness)."
  def parse_b(<<"B", _::binary>> = r) when byte_size(r) == 750 do
    %{
      year: slice(r, 2, 4),
      tin: slice(r, 12, 9),
      amount1_cents: slice(r, 55, 12) |> String.to_integer(),
      amount4_cents: slice(r, 91, 12) |> String.to_integer(),
      name: slice(r, 248, 40) |> String.trim_trailing(),
      sequence: slice(r, 500, 8) |> String.to_integer()
    }
  end

  defp slice(r, start, len), do: binary_part(r, start - 1, len)

  defp payees(ps) do
    Enum.reduce_while(ps, {:ok, []}, fn x, {:ok, acc} ->
      with %{} <- x,
           :ok <- tin_ok(x["tin"]),
           :ok <- name_ok(x["name"]),
           nec when is_integer(nec) and nec >= 0 <- x["nonemployee_comp_cents"],
           w when is_integer(w) and w >= 0 and w <= nec <- Map.get(x, "federal_withheld_cents", 0) do
        {:cont, {:ok, acc ++ [%{tin: x["tin"], name: x["name"], nec: nec, withheld: w, account: x["account"] || ""}]}}
      else
        _ -> {:halt, {:error, {Vocab.err(:invalid), [:payees]}}}
      end
    end)
  end

  defp tin_ok(t) when is_binary(t), do: if(Regex.match?(@tin, t), do: :ok, else: {:error, {Vocab.err(:invalid), [:tin]}})
  defp tin_ok(_), do: {:error, {Vocab.err(:invalid), [:tin]}}
  defp name_ok(n) when is_binary(n) and n != "", do: :ok
  defp name_ok(_), do: {:error, {Vocab.err(:invalid), [:name]}}

  defp name_control(n) do
    n |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "") |> String.slice(0, 4) |> pad(4)
  end

  defp num(n, w), do: n |> Integer.to_string() |> String.pad_leading(w, "0") |> String.slice(-w, w)
  defp pad(s, w), do: s |> String.slice(0, w) |> String.pad_trailing(w, " ")

  defp rec(type, len, fields) do
    base = String.duplicate(" ", len)
    base = place(base, 1, type)
    Enum.reduce(fields, base, fn {start, val}, acc -> place(acc, start, val) end)
  end

  defp place(bin, start, val) do
    pre = binary_part(bin, 0, start - 1)
    post_from = start - 1 + byte_size(val)
    post = binary_part(bin, post_from, byte_size(bin) - post_from)
    pre <> val <> post
  end

  # ---------------- IRIS ----------------

  def iris_submit(%{"year" => y, "form" => "1099-NEC", "payer_tin" => ptin, "payee_tin" => rtin, "amount_cents" => amt} = b)
      when is_integer(y) and is_integer(amt) and amt >= 0 do
    with :ok <- tin_ok(ptin), :ok <- tin_ok(rtin) do
      key = {y, "1099-NEC", ptin, rtin, Map.get(b, "corrected", false)}

      State.update(fn s ->
        case Map.get(s.filings, key) do
          nil ->
            id = :crypto.hash(:sha256, :erlang.term_to_binary(key)) |> Base.encode16(case: :lower) |> binary_part(0, 16)
            rec = %{id: id, status: "ACCEPTED", year: y, form: "1099-NEC", payer_tin: ptin, payee_tin: rtin, amount_cents: amt}
            {{:ok, rec}, %{s | filings: Map.put(s.filings, key, rec)}}

          _ ->
            {{:error, {Vocab.err(:duplicate), key |> Tuple.to_list() |> Enum.take(4)}}, s}
        end
      end)
    end
  end

  def iris_submit(_), do: {:error, {Vocab.err(:invalid), [:year, :form, :payer_tin, :payee_tin, :amount_cents]}}

  def iris_get(id) do
    State.get(fn s -> Enum.find_value(s.filings, fn {_k, v} -> if v.id == id, do: v end) end)
    |> case do
      nil -> {:error, Vocab.err(:not_found)}
      r -> {:ok, r}
    end
  end
end

defmodule Smalt.H09.Ofac do
  @moduledoc """
  SDN-style screening: normalization, Jaro-Winkler on the full string and on token-sorted
  form, best over name+aliases. Scores are integer basis points (deterministic).
  """
  alias Smalt.H09.Vocab

  def screen(name, list, threshold_bps \\ Vocab.screen_default_threshold_bps())
      when is_binary(name) do
    q = normalize(name)

    hits =
      for e <- list,
          score = best(q, e),
          score >= threshold_bps do
        %{id: e.id, name: e.name, program: e.program, score_bps: score}
      end
      |> Enum.sort_by(&{-&1.score_bps, &1.id})

    %{status: if(hits == [], do: "clear", else: "potential_match"), hits: hits}
  end

  defp best(q, e) do
    [e.name | e[:aliases] || []]
    |> Enum.map(fn n ->
      c = normalize(n)
      round(max(jw(q, c), jw(sort_tokens(q), sort_tokens(c))) * 10_000)
    end)
    |> Enum.max()
  end

  def normalize(s) do
    s
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.upcase()
    |> String.replace(~r/[^A-Z0-9 ]/, " ")
    |> String.split(" ", trim: true)
    |> Enum.join(" ")
  end

  defp sort_tokens(s), do: s |> String.split(" ", trim: true) |> Enum.sort() |> Enum.join(" ")

  def jaro("", _), do: 0.0
  def jaro(_, ""), do: 0.0
  def jaro(s, s), do: 1.0

  def jaro(s1, s2) do
    a = String.graphemes(s1) |> List.to_tuple()
    b = String.graphemes(s2) |> List.to_tuple()
    la = tuple_size(a)
    lb = tuple_size(b)
    w = max(div(max(la, lb), 2) - 1, 0)

    {used, a_idx} =
      Enum.reduce(0..(la - 1), {MapSet.new(), []}, fn i, {used, acc} ->
        lo = max(0, i - w)
        hi = min(i + w, lb - 1)

        found =
          if lo > hi,
            do: nil,
            else: Enum.find(lo..hi, fn j -> not MapSet.member?(used, j) and elem(b, j) == elem(a, i) end)

        case found do
          nil -> {used, acc}
          j -> {MapSet.put(used, j), [i | acc]}
        end
      end)

    m = MapSet.size(used)

    if m == 0 do
      0.0
    else
      am = a_idx |> Enum.reverse() |> Enum.map(&elem(a, &1))
      bm = used |> Enum.sort() |> Enum.map(&elem(b, &1))
      t = am |> Enum.zip(bm) |> Enum.count(fn {x, y} -> x != y end) |> div(2)
      (m / la + m / lb + (m - t) / m) / 3
    end
  end

  def jw(s1, s2) do
    j = jaro(s1, s2)

    if j > 0.7 do
      l =
        Enum.zip(String.graphemes(s1), String.graphemes(s2))
        |> Enum.take(4)
        |> Enum.take_while(fn {x, y} -> x == y end)
        |> length()

      j + l * 0.1 * (1 - j)
    else
      j
    end
  end
end

defmodule Smalt.H09.Vocab do
  @moduledoc """
  Named-constant vocabulary for the H09 tax/ERP/SWAR surface: routes, limits, error kinds,
  fixture tables. Everything the provider emits as a label lives here.
  """

  # ---- routes (relative to the mount point)
  def route(:ofac_screen), do: "/ofac/screen"
  def route(:ofac_list), do: "/ofac/list"
  def route(:fire_file), do: "/fire/1099"
  def route(:iris_submit), do: "/iris/submissions"
  def route(:iris_get), do: "/iris/submissions/:id"
  def route(:sales_tax), do: "/sales-tax/return"
  def route(:journal_validate), do: "/erp/journal/validate"
  def route(:journal_post), do: "/erp/journal"
  def route(:gl_accounts), do: "/erp/gl/accounts"
  def route(:trial_balance), do: "/erp/trial-balance"
  def route(:arap_sync), do: "/erp/arap/sync"
  def route(:arap_get), do: "/erp/arap/:entity/:kind"
  def route(:swar_admit), do: "/swar/admit"
  def route(:swar_gates), do: "/swar/gates"

  # ---- limits
  def fire_record_len, do: 750
  def screen_default_threshold_bps, do: 9000
  def vendor_discount_cap_cents, do: 5_000_00
  def vendor_discount_bps, do: 50
  def sales_tax_due_day, do: 20

  # ---- general ledger (fixture chart; intercompany accounts for elimination)
  def gl_accounts do
    [
      %{id: "1000", name: "Cash", type: "asset", normal: "debit"},
      %{id: "1200", name: "Accounts Receivable", type: "ar", normal: "debit"},
      %{id: "1300", name: "Intercompany Receivable", type: "asset", normal: "debit"},
      %{id: "2000", name: "Accounts Payable", type: "ap", normal: "credit"},
      %{id: "2100", name: "Sales Tax Payable", type: "liability", normal: "credit"},
      %{id: "2300", name: "Intercompany Payable", type: "liability", normal: "credit"},
      %{id: "3000", name: "Retained Earnings", type: "equity", normal: "credit"},
      %{id: "4000", name: "Revenue", type: "revenue", normal: "credit"},
      %{id: "5000", name: "Expenses", type: "expense", normal: "debit"}
    ]
  end

  # ---- state sales tax fixture rates (basis points of the taxable base)
  def state_rates_bps do
    %{"TX" => 625, "CA" => 725, "NY" => 400, "FL" => 600, "WA" => 650, "OR" => 0}
  end

  # ---- SDN fixture list (synthetic entities; not real designations)
  def sdn_fixture do
    [
      %{id: "FX-1001", name: "NORTHERN STAR MARITIME CO", aliases: ["N STAR SHIPPING"], program: "FIXTURE-SDGT"},
      %{id: "FX-1002", name: "BLUE HORIZON IMPORT EXPORT LLC", aliases: ["BLUEHORIZON TRADING"], program: "FIXTURE-IRAN"},
      %{id: "FX-1003", name: "GOLDEN CRESCENT HOLDINGS", aliases: [], program: "FIXTURE-RUSSIA"},
      %{id: "FX-1004", name: "ZENITH LOGISTICS FZE", aliases: ["ZENITH LOGISTIC"], program: "FIXTURE-CUBA"},
      %{id: "FX-1005", name: "ORCHID TRADING COMPANY", aliases: ["ORKID TRADING"], program: "FIXTURE-DPRK"}
    ]
  end

  # ---- error kinds
  def err(:invalid), do: :invalid_request
  def err(:unbalanced), do: :unbalanced_entry
  def err(:unknown_account), do: :unknown_account
  def err(:duplicate), do: :duplicate_entry
  def err(:unknown_state), do: :unknown_state
  def err(:bad_period), do: :bad_period
  def err(:not_found), do: :not_found
end
