defmodule Smalt.Treasury.Iso20022 do
  @moduledoc "ISO 20022 pacs.008.001.08 initiation and camt.053.001.08 report (deterministic XML)."

  @pacs "urn:iso:std:iso:20022:tech:xsd:pacs.008.001.08"
  @camt "urn:iso:std:iso:20022:tech:xsd:camt.053.001.08"

  def esc(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
      |> String.replace("\"", "&quot;")
      |> String.replace("'", "&apos;")

  def unesc(v) do
    v
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&apos;", "'")
    |> String.replace("&amp;", "&")
  end

  def amt(cents) when is_integer(cents) and cents >= 0,
    do: "#{div(cents, 100)}.#{cents |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")}"

  def parse_amt(s) when is_binary(s) do
    case Regex.run(~r/\A([0-9]+)(?:\.([0-9]{2}))?\z/, s) do
      [_, w] -> {:ok, String.to_integer(w) * 100}
      [_, w, f] -> {:ok, String.to_integer(w) * 100 + String.to_integer(f)}
      nil -> {:error, {:invalid, "Amt"}}
    end
  end

  def parse_amt(_), do: {:error, {:invalid, "Amt"}}

  @doc "p: msg_id, created_at, debtor{name,account,routing}, creditor{...}, amount_cents, end_to_end_id, currency"
  def pacs008(p) do
    cur = esc(Map.get(p, :currency, "USD"))

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <Document xmlns="#{@pacs}"><FIToFICstmrCdtTrf><GrpHdr><MsgId>#{esc(p.msg_id)}</MsgId><CreDtTm>#{esc(p.created_at)}</CreDtTm><NbOfTxs>1</NbOfTxs><TtlIntrBkSttlmAmt Ccy="#{cur}">#{amt(p.amount_cents)}</TtlIntrBkSttlmAmt><SttlmInf><SttlmMtd>CLRG</SttlmMtd></SttlmInf></GrpHdr><CdtTrfTxInf><PmtId><EndToEndId>#{esc(p.end_to_end_id)}</EndToEndId></PmtId><IntrBkSttlmAmt Ccy="#{cur}">#{amt(p.amount_cents)}</IntrBkSttlmAmt><ChrgBr>SLEV</ChrgBr><Dbtr><Nm>#{esc(p.debtor.name)}</Nm></Dbtr><DbtrAcct><Id><Othr><Id>#{esc(p.debtor.account)}</Id></Othr></Id></DbtrAcct><DbtrAgt><FinInstnId><ClrSysMmbId><MmbId>#{esc(p.debtor.routing)}</MmbId></ClrSysMmbId></FinInstnId></DbtrAgt><CdtrAgt><FinInstnId><ClrSysMmbId><MmbId>#{esc(p.creditor.routing)}</MmbId></ClrSysMmbId></FinInstnId></CdtrAgt><Cdtr><Nm>#{esc(p.creditor.name)}</Nm></Cdtr><CdtrAcct><Id><Othr><Id>#{esc(p.creditor.account)}</Id></Othr></Id></CdtrAcct></CdtTrfTxInf></FIToFICstmrCdtTrf></Document>
    """
    |> String.trim_trailing()
  end

  def parse_pacs008(xml) when is_binary(xml) do
    with {:ok, msg} <- tag(xml, "MsgId"),
         {:ok, e2e} <- tag(xml, "EndToEndId"),
         {:ok, a} <- attr_amt(xml, "IntrBkSttlmAmt"),
         {:ok, dn} <- tag(inner(xml, "Dbtr"), "Nm"),
         {:ok, cn} <- tag(inner(xml, "Cdtr"), "Nm"),
         {:ok, dr} <- tag(inner(xml, "DbtrAgt"), "MmbId"),
         {:ok, cr} <- tag(inner(xml, "CdtrAgt"), "MmbId") do
      {:ok,
       %{msg_id: msg, end_to_end_id: e2e, amount_cents: a, debtor_name: dn, creditor_name: cn,
         debtor_routing: dr, creditor_routing: cr}}
    end
  end

  def parse_pacs008(_), do: {:error, :invalid_xml}

  @doc "entries: [%{amount_cents, direction: :credit|:debit, end_to_end_id, booked: date}]"
  def camt053(%{} = r) do
    cur = esc(Map.get(r, :currency, "USD"))
    ents = Enum.map_join(r.entries, "", fn e ->
      ind = if e.direction == :credit, do: "CRDT", else: "DBIT"
      "<Ntry><Amt Ccy=\"#{cur}\">#{amt(e.amount_cents)}</Amt><CdtDbtInd>#{ind}</CdtDbtInd><Sts><Cd>BOOK</Cd></Sts><BookgDt><Dt>#{esc(e.booked)}</Dt></BookgDt><NtryDtls><TxDtls><Refs><EndToEndId>#{esc(e.end_to_end_id)}</EndToEndId></Refs></TxDtls></NtryDtls></Ntry>"
    end)
    net = Enum.reduce(r.entries, 0, fn e, a -> if e.direction == :credit, do: a + e.amount_cents, else: a - e.amount_cents end)
    closing = r.opening_cents + net
    bal = fn code, c ->
      ind = if c < 0, do: "DBIT", else: "CRDT"
      "<Bal><Tp><CdOrPrtry><Cd>#{code}</Cd></CdOrPrtry></Tp><Amt Ccy=\"#{cur}\">#{amt(abs(c))}</Amt><CdtDbtInd>#{ind}</CdtDbtInd></Bal>"
    end

    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Document xmlns=\"#{@camt}\"><BkToCstmrStmt><GrpHdr><MsgId>#{esc(r.msg_id)}</MsgId><CreDtTm>#{esc(r.created_at)}</CreDtTm></GrpHdr><Stmt><Id>#{esc(r.msg_id)}</Id><Acct><Id><Othr><Id>#{esc(r.account)}</Id></Othr></Id></Acct>#{bal.("OPBD", r.opening_cents)}#{bal.("CLBD", closing)}#{ents}</Stmt></BkToCstmrStmt></Document>"
  end

  def parse_camt053(xml) when is_binary(xml) do
    Regex.scan(~r{<Ntry>(.*?)</Ntry>}s, xml)
    |> Enum.reduce_while({:ok, []}, fn [_, n], {:ok, acc} ->
      with {:ok, a} <- attr_amt(n, "Amt"),
           {:ok, ind} <- tag(n, "CdtDbtInd"),
           {:ok, dir} <- parse_direction(ind),
           {:ok, e2e} <- tag(n, "EndToEndId") do
        e = %{amount_cents: a, direction: dir, end_to_end_id: e2e}
        {:cont, {:ok, [e | acc]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, %{entries: Enum.reverse(entries)}}
      {:error, _} = e -> e
    end
  end

  def parse_camt053(_), do: {:error, :invalid_xml}

  defp parse_direction("CRDT"), do: {:ok, :credit}
  defp parse_direction("DBIT"), do: {:ok, :debit}
  defp parse_direction(_), do: {:error, {:invalid, "CdtDbtInd"}}

  defp inner(xml, t) do
    case Regex.run(~r{<#{t}>(.*?)</#{t}>}s, xml) do
      [_, i] -> i
      _ -> ""
    end
  end

  defp tag(xml, t) do
    case Regex.run(~r{<#{t}>([^<]*)</#{t}>}, xml) do
      [_, v] -> {:ok, unesc(v)}
      _ -> {:error, {:missing, t}}
    end
  end

  defp attr_amt(xml, t) do
    case Regex.run(~r|<#{t} Ccy="[A-Z]{3}">([^<]*)</#{t}>|, xml) do
      [_, v] -> parse_amt(v)
      _ -> {:error, {:missing, t}}
    end
  end
end

defmodule Smalt.Treasury.Asa do
  @moduledoc """
  Lithic-style ASA (Authorization Stream Access) decision. Approve only when MCC,
  amount (integer cents) and geo (country) all match the card's spend rule. Pure,
  sub-100ms by construction; `decide/2` returns `{result, elapsed_us}`-less map.
  """
  @budget_us 100_000

  def decide(%{} = auth, %{} = rule) do
    t0 = System.monotonic_time(:microsecond)

    mccs = Map.get(rule, :mccs)
    max_amt = Map.get(rule, :max_amount_cents)
    countries = Map.get(rule, :countries)

    reasons =
      [
        {is_list(mccs) and auth["mcc"] in mccs, "MCC_MISMATCH"},
        {is_integer(auth["amount"]) and auth["amount"] > 0 and is_integer(max_amt) and auth["amount"] <= max_amt, "AMOUNT_MISMATCH"},
        {is_list(countries) and merchant_country(auth) in countries, "GEO_MISMATCH"}
      ]
      |> Enum.reject(&elem(&1, 0))
      |> Enum.map(&elem(&1, 1))

    el = System.monotonic_time(:microsecond) - t0
    over = el > @budget_us
    result = if reasons == [] and not over, do: "APPROVED", else: "DECLINED"
    %{"token" => auth["token"], "result" => result, "reasons" => if(over, do: ["TIMEOUT" | reasons], else: reasons), "elapsed_us" => el}
  end

  def decide(auth, _rule) do
    token = if is_map(auth), do: auth["token"], else: nil
    %{"token" => token, "result" => "DECLINED", "reasons" => ["INVALID_INPUT"], "elapsed_us" => 0}
  end

  defp merchant_country(%{"merchant" => %{} = m}), do: m["country"]
  defp merchant_country(_), do: nil

  def response(d), do: %{"result" => d["result"], "token" => d["token"]}
end

defmodule Smalt.Treasury.Rails do
  @moduledoc """
  Rail selection. Limits (cents): FedNow 100_000_000 (default network cap $1M),
  RTP 100_000_000 ($1M). Same-day ACH 100_000_000 ($1M). Fedwire unbounded.
  """
  @fednow_max 100_000_000
  @rtp_max 100_000_000
  @sdach_max 100_000_000

  @doc "opts: amount_cents, speed (:instant|:same_day|:standard|:high_value), fednow? rtp? (receiver participation), cutoff_passed?"
  def select(%{amount_cents: a} = o) when is_integer(a) and a > 0 do
    speed = Map.get(o, :speed, :standard)

    cond do
      speed == :instant and a <= @fednow_max and Map.get(o, :fednow?, true) -> {:ok, :fednow}
      speed == :instant and a <= @rtp_max and Map.get(o, :rtp?, true) -> {:ok, :rtp}
      speed == :same_day and a <= @sdach_max and not Map.get(o, :cutoff_passed?, false) -> {:ok, :same_day_ach}
      speed in [:instant, :same_day, :high_value] -> {:ok, :fedwire}
      a <= @sdach_max -> {:ok, :ach}
      true -> {:ok, :fedwire}
    end
  end

  def select(_), do: {:error, :invalid_amount}
end
