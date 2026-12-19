defmodule Smalt.H08.Nacha do
  @moduledoc """
  NACHA ACH file builder and validator (94-char fixed-width records, blocking factor 10).
  Computes entry hash, debit/credit totals, trace numbers, block count and 9-fill padding;
  validates ABA routing check digits, service class vs transaction codes, and recomputes
  every control field when validating a file.
  """
  alias Smalt.H08.Vocab

  def aba_valid?(r) when is_binary(r) do
    case Regex.run(~r/\A\d{9}\z/, r) do
      nil ->
        false

      _ ->
        d = r |> String.graphemes() |> Enum.map(&String.to_integer/1)
        w = [3, 7, 1, 3, 7, 1, 3, 7, 1]
        rem(d |> Enum.zip(w) |> Enum.map(fn {a, b} -> a * b end) |> Enum.sum(), 10) == 0
    end
  end

  def aba_valid?(_), do: false

  defp t(v, n), do: v |> to_string() |> String.upcase() |> String.slice(0, n) |> String.pad_trailing(n)
  defp n(v, w), do: v |> Integer.to_string() |> String.pad_leading(w, "0")

  defp yymmdd(<<_::binary-size(2), y::binary-size(2), "-", m::binary-size(2), "-", d::binary-size(2)>>), do: y <> m <> d
  defp yymmdd(_), do: nil

  @doc "Returns {:ok, text} | {:error, [issue_string]}."
  def build(%{} = f) do
    batches = f["batches"] || []
    errs = file_errors(f) ++ Enum.flat_map(Enum.with_index(batches, 1), fn {b, i} -> batch_errors(b, i) end)

    if errs != [] or batches == [] do
      {:error, if(batches == [], do: ["NO_BATCHES" | errs], else: errs)}
    else
      {bl, tot} =
        batches
        |> Enum.with_index(1)
        |> Enum.map_reduce(%{entries: 0, hash: 0, debit: 0, credit: 0, records: 0}, fn {b, i}, acc ->
          {lines, c} = batch_lines(b, i)
          acc = %{entries: acc.entries + c.entries, hash: acc.hash + c.hash, debit: acc.debit + c.debit,
                  credit: acc.credit + c.credit, records: acc.records + length(lines)}
          {lines, acc}
        end)

      records = 2 + tot.records
      bf = Vocab.nacha_blocking_factor()
      blocks = div(records + bf - 1, bf)

      fc =
        "9" <> n(length(batches), 6) <> n(blocks, 6) <> n(tot.entries, 8) <> n(rem(tot.hash, 10_000_000_000), 10) <>
          n(tot.debit, 12) <> n(tot.credit, 12) <> String.duplicate(" ", 39)

      pad = List.duplicate(String.duplicate("9", Vocab.nacha_record_len()), blocks * bf - records)
      {:ok, Enum.join([header(f)] ++ List.flatten(bl) ++ [fc] ++ pad, "\n") <> "\n"}
    end
  end

  defp file_errors(f) do
    [
      {aba_valid?(f["immediate_destination"]), "BAD_IMMEDIATE_DESTINATION"},
      {is_binary(f["immediate_origin"]) and Regex.match?(~r/\A\d{9,10}\z/, f["immediate_origin"]), "BAD_IMMEDIATE_ORIGIN"},
      {yymmdd(f["file_date"] || "") != nil, "BAD_FILE_DATE"},
      {is_binary(f["file_time"]) and Regex.match?(~r/\A\d{4}\z/, f["file_time"]), "BAD_FILE_TIME"}
    ]
    |> Enum.reject(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end

  defp batch_errors(b, i) do
    codes = Vocab.nacha_codes()
    es = b["entries"] || []
    dirs = for e <- es, c = codes[e["transaction_code"]], do: c

    shape =
      [
        {b["service_class"] in Vocab.nacha_service_classes(), "BATCH#{i}_BAD_SERVICE_CLASS"},
        {b["sec"] in Vocab.nacha_secs(), "BATCH#{i}_BAD_SEC"},
        {is_binary(b["odfi"]) and Regex.match?(~r/\A\d{8}\z/, b["odfi"]), "BATCH#{i}_BAD_ODFI"},
        {yymmdd(b["effective_date"] || "") != nil, "BATCH#{i}_BAD_EFFECTIVE_DATE"},
        {es != [], "BATCH#{i}_NO_ENTRIES"},
        {length(dirs) == length(es), "BATCH#{i}_BAD_TRANSACTION_CODE"},
        {class_ok?(b["service_class"], dirs), "BATCH#{i}_SERVICE_CLASS_MISMATCH"}
      ]
      |> Enum.reject(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))

    shape ++
      Enum.flat_map(Enum.with_index(es, 1), fn {e, j} ->
        [
          {aba_valid?(e["rdfi_routing"]), "BATCH#{i}_ENTRY#{j}_BAD_ROUTING"},
          {is_integer(e["amount_cents"]) and e["amount_cents"] > 0 and e["amount_cents"] <= 9_999_999_999, "BATCH#{i}_ENTRY#{j}_BAD_AMOUNT"},
          {is_binary(e["account"]) and e["account"] != "", "BATCH#{i}_ENTRY#{j}_BAD_ACCOUNT"}
        ]
        |> Enum.reject(&elem(&1, 0))
        |> Enum.map(&elem(&1, 1))
      end)
  end

  defp class_ok?("220", dirs), do: Enum.all?(dirs, &(&1 == :credit))
  defp class_ok?("225", dirs), do: Enum.all?(dirs, &(&1 == :debit))
  defp class_ok?(_, _), do: true

  defp header(f) do
    dest = f["immediate_destination"]
    org = f["immediate_origin"]
    org10 = if byte_size(org) == 9, do: " " <> org, else: org
    mod = (f["file_id_modifier"] || "A") |> to_string() |> String.upcase() |> String.slice(0, 1)

    "101" <> " " <> dest <> org10 <> yymmdd(f["file_date"]) <> f["file_time"] <> mod <> "094" <> "10" <> "1" <>
      t(f["destination_name"] || "", 23) <> t(f["origin_name"] || "", 23) <> t(f["reference_code"] || "", 8)
  end

  defp batch_lines(b, i) do
    codes = Vocab.nacha_codes()
    odfi = b["odfi"]
    bn = b["batch_number"] || i

    bh =
      "5" <> b["service_class"] <> t(b["company_name"] || "", 16) <> t(b["discretionary"] || "", 20) <>
        t(b["company_id"] || "", 10) <> b["sec"] <> t(b["entry_description"] || "", 10) <> t(b["descriptive_date"] || "", 6) <>
        yymmdd(b["effective_date"]) <> "   " <> "1" <> odfi <> n(bn, 7)

    {elines, c} =
      b["entries"]
      |> Enum.with_index(1)
      |> Enum.map_reduce(%{entries: 0, hash: 0, debit: 0, credit: 0}, fn {e, j}, acc ->
        r = e["rdfi_routing"]
        {r8, chk} = String.split_at(r, 8)
        amt = e["amount_cents"]
        dir = codes[e["transaction_code"]]

        line =
          "6" <> e["transaction_code"] <> r8 <> chk <> t(e["account"], 17) <> n(amt, 10) <> t(e["individual_id"] || "", 15) <>
            t(e["individual_name"] || "", 22) <> "  " <> "0" <> odfi <> n(j, 7)

        {line,
         %{entries: acc.entries + 1, hash: acc.hash + String.to_integer(r8),
           debit: acc.debit + if(dir == :debit, do: amt, else: 0), credit: acc.credit + if(dir == :credit, do: amt, else: 0)}}
      end)

    bc =
      "8" <> b["service_class"] <> n(c.entries, 6) <> n(rem(c.hash, 10_000_000_000), 10) <> n(c.debit, 12) <> n(c.credit, 12) <>
        t(b["company_id"] || "", 10) <> String.duplicate(" ", 19) <> String.duplicate(" ", 6) <> odfi <> n(bn, 7)

    {[bh] ++ elines ++ [bc], c}
  end

  @doc "Validate a NACHA file text; {:ok, summary} | {:error, [issue_string]}."
  def validate(text) when is_binary(text) do
    lines = text |> String.split(~r/\r?\n/, trim: true)
    len = Vocab.nacha_record_len()
    bf = Vocab.nacha_blocking_factor()

    cond do
      lines == [] -> {:error, ["EMPTY_FILE"]}
      Enum.any?(lines, &(String.length(&1) != len)) -> {:error, ["BAD_RECORD_LENGTH"]}
      rem(length(lines), bf) != 0 -> {:error, ["BAD_BLOCK_COUNT"]}
      true -> check(lines)
    end
  end

  def validate(_), do: {:error, ["EMPTY_FILE"]}

  defp check(lines) do
    body = Enum.reject(lines, &String.starts_with?(&1, "999999999999"))
    body = Enum.reject(body, &(&1 == String.duplicate("9", Vocab.nacha_record_len())))
    [first | _] = body
    last = List.last(body)

    if not String.starts_with?(first, "1") or not String.starts_with?(last, "9") do
      {:error, ["BAD_FILE_FRAMING"]}
    else
      inner = body |> Enum.drop(1) |> Enum.drop(-1)
      {batches, errs} = group(inner, [], nil, [])
      errs = errs ++ Enum.flat_map(batches, &verify_batch/1) ++ verify_file(last, batches, length(lines))

      if errs == [],
        do: {:ok, %{"batches" => length(batches), "entries" => Enum.sum(for b <- batches, do: length(b.entries)), "records" => length(lines)}},
        else: {:error, errs}
    end
  end

  defp group([], acc, nil, errs), do: {Enum.reverse(acc), errs}
  defp group([], acc, _open, errs), do: {Enum.reverse(acc), errs ++ ["UNCLOSED_BATCH"]}

  defp group([l | rest], acc, cur, errs) do
    case {String.first(l), cur} do
      {"5", nil} -> group(rest, acc, %{header: l, entries: []}, errs)
      {"6", %{} = c} -> group(rest, acc, %{c | entries: c.entries ++ [l]}, errs)
      {"8", %{} = c} -> group(rest, [Map.put(c, :control, l) | acc], nil, errs)
      _ -> group(rest, acc, cur, errs ++ ["BAD_RECORD_SEQUENCE"])
    end
  end

  defp verify_batch(%{header: _h, entries: es, control: c}) do
    hash = es |> Enum.map(&String.to_integer(String.slice(&1, 3, 8))) |> Enum.sum() |> rem(10_000_000_000)
    codes = Vocab.nacha_codes()
    amt = fn l -> String.to_integer(String.slice(l, 29, 10)) end
    sum = fn dir -> es |> Enum.filter(&(codes[String.slice(&1, 1, 2)] == dir)) |> Enum.map(amt) |> Enum.sum() end

    aba =
      es
      |> Enum.reject(&aba_valid?(String.slice(&1, 3, 9)))
      |> Enum.map(fn _ -> "BAD_ROUTING_CHECK_DIGIT" end)

    [
      {String.to_integer(String.slice(c, 4, 6)) == length(es), "BATCH_ENTRY_COUNT_MISMATCH"},
      {String.to_integer(String.slice(c, 10, 10)) == hash, "BATCH_ENTRY_HASH_MISMATCH"},
      {String.to_integer(String.slice(c, 20, 12)) == sum.(:debit), "BATCH_DEBIT_TOTAL_MISMATCH"},
      {String.to_integer(String.slice(c, 32, 12)) == sum.(:credit), "BATCH_CREDIT_TOTAL_MISMATCH"}
    ]
    |> Enum.reject(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
    |> Kernel.++(aba)
  end

  defp verify_file(fc, batches, total_lines) do
    entries = Enum.sum(for b <- batches, do: length(b.entries))
    hash = batches |> Enum.map(&String.to_integer(String.slice(&1.control, 10, 10))) |> Enum.sum() |> rem(10_000_000_000)
    deb = batches |> Enum.map(&String.to_integer(String.slice(&1.control, 20, 12))) |> Enum.sum()
    cred = batches |> Enum.map(&String.to_integer(String.slice(&1.control, 32, 12))) |> Enum.sum()
    bf = Vocab.nacha_blocking_factor()

    [
      {String.to_integer(String.slice(fc, 1, 6)) == length(batches), "FILE_BATCH_COUNT_MISMATCH"},
      {String.to_integer(String.slice(fc, 7, 6)) == div(total_lines, bf), "FILE_BLOCK_COUNT_MISMATCH"},
      {String.to_integer(String.slice(fc, 13, 8)) == entries, "FILE_ENTRY_COUNT_MISMATCH"},
      {String.to_integer(String.slice(fc, 21, 10)) == hash, "FILE_ENTRY_HASH_MISMATCH"},
      {String.to_integer(String.slice(fc, 31, 12)) == deb, "FILE_DEBIT_TOTAL_MISMATCH"},
      {String.to_integer(String.slice(fc, 43, 12)) == cred, "FILE_CREDIT_TOTAL_MISMATCH"}
    ]
    |> Enum.reject(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
  end
end

defmodule Smalt.H08.Pain001 do
  @moduledoc """
  ISO 20022 pain.001.001.09 customer credit transfer initiation: builder, parser and a
  stateful executor that debits the debtor account in the ledger (credits the creditor
  when it is a known internal account) and returns a pain.002-style status report.
  Insufficient funds rejects the transaction with external reason AM04.
  """
  alias Smalt.H08.{Ledger, Vocab}
  alias Smalt.Treasury.Iso20022

  @ns "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09"

  @doc "p: msg_id, created_at, exec_date, initiator, debtor{name,account,routing}, payments[%{end_to_end_id, amount_cents, creditor{name,account,routing}}]"
  def build(p) do
    cur = Vocab.currency()
    total = Enum.sum(Enum.map(p.payments, & &1.amount_cents))

    txs =
      Enum.map_join(p.payments, "", fn t ->
        "<CdtTrfTxInf><PmtId><EndToEndId>#{Iso20022.esc(t.end_to_end_id)}</EndToEndId></PmtId><Amt><InstdAmt Ccy=\"#{cur}\">#{Iso20022.amt(t.amount_cents)}</InstdAmt></Amt><CdtrAgt><FinInstnId><ClrSysMmbId><MmbId>#{Iso20022.esc(t.creditor.routing)}</MmbId></ClrSysMmbId></FinInstnId></CdtrAgt><Cdtr><Nm>#{Iso20022.esc(t.creditor.name)}</Nm></Cdtr><CdtrAcct><Id><Othr><Id>#{Iso20022.esc(t.creditor.account)}</Id></Othr></Id></CdtrAcct></CdtTrfTxInf>"
      end)

    d = p.debtor

    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Document xmlns=\"#{@ns}\"><CstmrCdtTrfInitn><GrpHdr><MsgId>#{Iso20022.esc(p.msg_id)}</MsgId><CreDtTm>#{Iso20022.esc(p.created_at)}</CreDtTm><NbOfTxs>#{length(p.payments)}</NbOfTxs><CtrlSum>#{Iso20022.amt(total)}</CtrlSum><InitgPty><Nm>#{Iso20022.esc(p.initiator)}</Nm></InitgPty></GrpHdr><PmtInf><PmtInfId>#{Iso20022.esc(p.msg_id)}-1</PmtInfId><PmtMtd>TRF</PmtMtd><ReqdExctnDt><Dt>#{Iso20022.esc(p.exec_date)}</Dt></ReqdExctnDt><Dbtr><Nm>#{Iso20022.esc(d.name)}</Nm></Dbtr><DbtrAcct><Id><Othr><Id>#{Iso20022.esc(d.account)}</Id></Othr></Id></DbtrAcct><DbtrAgt><FinInstnId><ClrSysMmbId><MmbId>#{Iso20022.esc(d.routing)}</MmbId></ClrSysMmbId></FinInstnId></DbtrAgt>#{txs}</PmtInf></CstmrCdtTrfInitn></Document>"
  end

  @doc "Returns {:ok, parsed} or {:error, {:missing, tag} | {:bad_amount, e2e}}."
  def parse(xml) when is_binary(xml) do
    with {:ok, msg} <- tag(xml, "MsgId"),
         {:ok, nb} <- tag(xml, "NbOfTxs"),
         {:ok, dacct} <- tag(inner(xml, "DbtrAcct"), "Id"),
         {:ok, dname} <- tag(inner(xml, "Dbtr"), "Nm"),
         {:ok, txs} <- txs(xml) do
      {:ok,
       %{msg_id: msg, created_at: opt(xml, "CreDtTm"), nb_of_txs: nb, ctrl_sum: opt(inner(xml, "GrpHdr"), "CtrlSum"),
         exec_date: opt(inner(xml, "ReqdExctnDt"), "Dt"), debtor: %{name: dname, account: dacct}, txs: txs}}
    end
  end

  def parse(_), do: {:error, {:missing, "Document"}}

  defp txs(xml) do
    found = Regex.scan(~r{<CdtTrfTxInf>(.*?)</CdtTrfTxInf>}s, xml)

    if found == [] do
      {:error, {:missing, "CdtTrfTxInf"}}
    else
      Enum.reduce_while(found, {:ok, []}, fn [_, t], {:ok, acc} ->
        with {:ok, e2e} <- tag(t, "EndToEndId"),
             {:ok, cur, amt} <- instd(t),
             {:ok, cname} <- tag(inner(t, "Cdtr"), "Nm"),
             {:ok, cacct} <- tag(inner(t, "CdtrAcct"), "Id") do
          {:cont, {:ok, acc ++ [%{end_to_end_id: e2e, currency: cur, amount_cents: amt, creditor: %{name: cname, account: cacct}}]}}
        else
          {:error, _} = e -> {:halt, e}
        end
      end)
    end
  end

  defp instd(t) do
    case Regex.run(~r|<InstdAmt Ccy="([A-Z]{3})">([0-9]+(?:\.[0-9]{1,2})?)</InstdAmt>|, t) do
      [_, cur, v] ->
        c =
          case String.split(v, ".") do
            [w] -> String.to_integer(w) * 100
            [w, f] -> String.to_integer(w) * 100 + String.to_integer(String.pad_trailing(f, 2, "0"))
          end

        {:ok, cur, c}

      _ ->
        {:error, {:missing, "InstdAmt"}}
    end
  end

  @doc "Execute a parsed initiation against the ledger; returns the pain.002-style report map."
  def execute(%{} = p) do
    count = length(p.txs)
    sum = Enum.sum(Enum.map(p.txs, & &1.amount_cents))
    booked = p.exec_date || String.slice(p.created_at || "", 0, 10)

    cond do
      Ledger.seen_msg?(p.msg_id) ->
        report(p, Vocab.group_rejected(), Vocab.reason_duplicate(), [])

      p.nb_of_txs != Integer.to_string(count) or (p.ctrl_sum != nil and p.ctrl_sum != Iso20022.amt(sum)) ->
        report(p, Vocab.group_rejected(), Vocab.reason_file_format(), [])

      true ->
        Ledger.mark_msg(p.msg_id)
        results = Enum.map(p.txs, &run_tx(p, &1, booked))
        ok = Enum.count(results, &(&1["status"] == Vocab.tx_settled()))

        g =
          cond do
            ok == count -> Vocab.group_accepted()
            ok == 0 -> Vocab.group_rejected()
            true -> Vocab.group_partial()
          end

        report(p, g, nil, results)
    end
  end

  defp run_tx(p, t, booked) do
    cond do
      t.currency != Vocab.currency() -> rej(t, Vocab.reason_not_allowed_currency())
      true ->
        case Ledger.post(p.debtor.account, :debit, t.amount_cents, %{end_to_end_id: t.end_to_end_id, booked: booked, name: t.creditor.name}) do
          {:ok, _} ->
            if Ledger.account(t.creditor.account) do
              Ledger.post(t.creditor.account, :credit, t.amount_cents, %{end_to_end_id: t.end_to_end_id, booked: booked, name: p.debtor.name})
            end

            %{"end_to_end_id" => t.end_to_end_id, "status" => Vocab.tx_settled(), "reason" => nil, "amount_cents" => t.amount_cents}

          {:error, :insufficient_funds} -> rej(t, Vocab.reason_insufficient_funds())
          {:error, :not_found} -> rej(t, Vocab.reason_incorrect_account())
          {:error, _} -> rej(t, Vocab.reason_not_allowed_amount())
        end
    end
  end

  defp rej(t, reason),
    do: %{"end_to_end_id" => t.end_to_end_id, "status" => Vocab.tx_rejected(), "reason" => reason, "amount_cents" => t.amount_cents}

  defp report(p, status, reason, results) do
    %{"original_msg_id" => p.msg_id, "group_status" => status, "group_reason" => reason,
      "nb_of_txs" => length(p.txs), "accepted" => Enum.count(results, &(&1["status"] == Vocab.tx_settled())),
      "rejected" => Enum.count(results, &(&1["status"] == Vocab.tx_rejected())), "transactions" => results}
  end

  defp inner(xml, t) do
    case Regex.run(~r{<#{t}>(.*?)</#{t}>}s, xml) do
      [_, i] -> i
      _ -> ""
    end
  end

  defp tag(xml, t) do
    case Regex.run(~r{<#{t}>([^<]*)</#{t}>}, xml) do
      [_, v] -> {:ok, Iso20022.unesc(v)}
      _ -> {:error, {:missing, t}}
    end
  end

  defp opt(xml, t) do
    case tag(xml, t) do
      {:ok, v} -> v
      _ -> nil
    end
  end
end

defmodule Smalt.H08.Asa do
  @moduledoc """
  Lithic ASA (Authorization Stream Access) decision engine with real funds logic.
  Order: card state, merchant rule (MCC / per-auth cap / country), account link, then
  an atomic available-balance hold: amount greater than available declines
  INSUFFICIENT_FUNDS. Approvals place a hold (available drops, current unchanged) that
  `clear/3` converts into a booked debit or `void/1` releases. Replaying an auth token
  returns the first decision without a second hold.
  """
  alias Smalt.H08.{Ledger, Vocab}

  @doc "auth: Lithic authorization payload (string keys). Returns {:ok, decision} | {:error, field}."
  def authorize(%{} = auth) do
    with {:ok, token} <- need(auth, "token", &is_binary/1),
         {:ok, card} <- need(auth, "card_token", &is_binary/1),
         {:ok, cents} <- need(auth, "amount", &(is_integer(&1) and &1 > 0)),
         {:ok, created} <- need(auth, "created", &is_binary/1) do
      case Ledger.decision(token) do
        %{} = d -> {:ok, Map.put(d, "replayed", true)}
        nil -> {:ok, decide(token, card, cents, created, auth)}
      end
    end
  end

  defp need(m, k, ok?), do: if(ok?.(m[k]), do: {:ok, m[k]}, else: {:error, k})

  defp decide(token, card, cents, created, auth) do
    {result, reasons, acct_id} =
      case Ledger.card(card) do
        nil -> {Vocab.asa_card_closed(), ["NO_RULE"], nil}
        rule -> evaluate(rule, token, cents, created, auth)
      end

    avail = if acct_id, do: Ledger.account(acct_id).available_cents, else: nil

    d = %{"token" => token, "card_token" => card, "amount" => cents, "created" => created,
          "result" => result, "reasons" => reasons, "available_cents" => avail}

    case Ledger.decision(token) do
      %{} = first -> Map.put(first, "replayed", true)
      nil -> Ledger.put_decision(token, d)
    end
  end

  defp evaluate(rule, token, cents, created, auth) do
    acct_id = Map.get(rule, :account_id)

    case Map.get(rule, :state, "OPEN") do
      "CLOSED" -> {Vocab.asa_card_closed(), ["CARD_CLOSED"], acct_id}
      "PAUSED" -> {Vocab.asa_card_paused(), ["CARD_PAUSED"], acct_id}
      _ -> merchant_then_funds(rule, acct_id, token, cents, created, auth)
    end
  end

  defp merchant_then_funds(rule, acct_id, token, cents, created, auth) do
    m = if is_map(auth["merchant"]), do: auth["merchant"], else: %{}

    reasons =
      [
        {m["mcc"] in rule.mccs, "MCC_MISMATCH"},
        {cents <= rule.max_amount_cents, "AMOUNT_MISMATCH"},
        {m["country"] in rule.countries, "GEO_MISMATCH"}
      ]
      |> Enum.reject(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))

    cond do
      reasons != [] ->
        {Vocab.asa_unauthorized_merchant(), reasons, acct_id}

      acct_id == nil or Ledger.account(acct_id) == nil ->
        {Vocab.asa_account_state_fail(), ["ACCOUNT_NOT_LINKED"], nil}

      true ->
        name = m["descriptor"] || ""

        case Ledger.place_hold(token, acct_id, cents, %{name: name, created: created}) do
          {:ok, _} -> {Vocab.asa_approve(), [], acct_id}
          {:error, :insufficient_funds} -> {Vocab.asa_insufficient_funds(), ["INSUFFICIENT_FUNDS"], acct_id}
          {:error, :duplicate} -> {Vocab.asa_approve(), [], acct_id}
        end
    end
  end

  @doc "Clearing: books a debit for `cents` (default: full hold) on the booked date."
  def clear(token, cents, booked) do
    case Ledger.hold(token) do
      nil -> {:error, :not_found}
      h -> Ledger.clear_hold(token, cents || h.amount_cents, booked)
    end
  end

  def void(token), do: Ledger.void_hold(token)

  @doc "Lithic synchronous response body."
  def response(d), do: Map.take(d, ["token", "result"])
end

defmodule Smalt.H08.Statements do
  @moduledoc "camt.053 (end-of-day statement) and camt.054 (debit/credit notification) from ledger state."
  alias Smalt.H08.{Ledger, Vocab}
  alias Smalt.Treasury.Iso20022

  @camt054 "urn:iso:std:iso:20022:tech:xsd:camt.054.001.08"

  defp stamp(entries, override) do
    cond do
      is_binary(override) and override != "" -> override
      entries != [] -> List.last(entries).booked <> "T00:00:00"
      true -> Vocab.epoch_stamp()
    end
  end

  def camt053(id, created_at \\ nil) do
    case Ledger.account(id) do
      nil ->
        {:error, :not_found}

      a ->
        es = Ledger.entries(id)

        {:ok,
         Iso20022.camt053(%{msg_id: "CAMT053-#{id}-#{length(es)}", created_at: stamp(es, created_at), account: a.account,
                            opening_cents: Ledger.opening_cents(id), entries: es, currency: Vocab.currency()})}
    end
  end

  def camt054(id, since_seq \\ 0, created_at \\ nil) do
    case Ledger.account(id) do
      nil ->
        {:error, :not_found}

      a ->
        all = Ledger.entries(id)
        es = Enum.filter(all, &(&1.seq > since_seq))
        cur = Vocab.currency()

        ents =
          Enum.map_join(es, "", fn e ->
            ind = if e.direction == :credit, do: "CRDT", else: "DBIT"
            "<Ntry><NtryRef>#{e.seq}</NtryRef><Amt Ccy=\"#{cur}\">#{Iso20022.amt(e.amount_cents)}</Amt><CdtDbtInd>#{ind}</CdtDbtInd><Sts><Cd>BOOK</Cd></Sts><BookgDt><Dt>#{Iso20022.esc(e.booked)}</Dt></BookgDt><NtryDtls><TxDtls><Refs><EndToEndId>#{Iso20022.esc(e.end_to_end_id)}</EndToEndId></Refs></TxDtls></NtryDtls></Ntry>"
          end)

        mid = "CAMT054-#{id}-#{since_seq}-#{length(all)}"

        {:ok,
         "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Document xmlns=\"#{@camt054}\"><BkToCstmrDbtCdtNtfctn><GrpHdr><MsgId>#{mid}</MsgId><CreDtTm>#{Iso20022.esc(stamp(all, created_at))}</CreDtTm></GrpHdr><Ntfctn><Id>#{mid}</Id><Acct><Id><Othr><Id>#{Iso20022.esc(a.account)}</Id></Othr></Id></Acct>#{ents}</Ntfctn></BkToCstmrDbtCdtNtfctn></Document>"}
    end
  end
end
