defmodule Smalt.TaxSanctions.TinMatch do
  @moduledoc "IRS TIN-match result codes 0-8 against a caller-supplied TIN registry."

  def code_meaning(0), do: :match
  def code_meaning(1), do: :tin_missing_or_malformed
  def code_meaning(2), do: :tin_not_issued
  def code_meaning(3), do: :name_tin_mismatch
  def code_meaning(4), do: :invalid_request
  def code_meaning(5), do: :duplicate_request
  def code_meaning(6), do: :matched_ssn
  def code_meaning(7), do: :matched_ein
  def code_meaning(8), do: :matched_ssn_and_ein

  @doc "Returns integer code. registry: %{tin => %{name, type: :ssn | :ein}}; seen: MapSet of {norm_name, tin}."
  def match(name, tin, registry, seen \\ MapSet.new())

  def match(name, tin, _r, _s) when not is_binary(name) or not is_binary(tin), do: 4
  def match("", _tin, _r, _s), do: 4

  def match(name, tin, registry, seen) do
    t = String.replace(tin, ~r/[-\s]/, "")

    cond do
      MapSet.member?(seen, {norm(name), t}) -> 5
      not Regex.match?(~r/\A\d{9}\z/, t) -> 1
      not Map.has_key?(registry, t) -> 2
      norm(registry[t].name) != norm(name) -> 3
      registry[t].type == :ssn -> 6
      registry[t].type == :ein -> 7
      true -> {:error, {:unknown_registry_type, registry[t].type}}
    end
  end

  def matched?(code), do: code in [0, 6, 7, 8]

  defp norm(s), do: s |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "")
end

defmodule Smalt.TaxSanctions.BackupWithholding do
  @moduledoc "24% backup-withholding diversion on TIN mismatch (IRC 3406)."
  alias Smalt.TaxSanctions.TinMatch

  @rate_bps 2400

  def rate_bps, do: @rate_bps

  @doc "Amounts in integer cents."
  def divert(amount_cents, code) when is_integer(amount_cents) and amount_cents >= 0 do
    if TinMatch.matched?(code) do
      %{withhold?: false, withheld_cents: 0, payee_cents: amount_cents, code: code}
    else
      w = div(amount_cents * @rate_bps + 5000, 10_000)
      %{withhold?: true, withheld_cents: w, payee_cents: amount_cents - w, code: code}
    end
  end
end

defmodule Smalt.TaxSanctions.Form1099 do
  @moduledoc "1099-NEC / 1099-K record builders with required-field validation."

  @nec_threshold 60_000
  @tin ~r/\A\d{9}\z/

  def nec(%{} = a) do
    with :ok <- req(a, [:payer_tin, :payee_tin, :payee_name, :tax_year, :nonemployee_comp_cents]),
         :ok <- tins(a.payer_tin, a.payee_tin),
         :ok <- tax_year(a.tax_year),
         :ok <- payee_name(a.payee_name),
         :ok <- pos(a.nonemployee_comp_cents),
         :ok <- withheld(a, a.nonemployee_comp_cents) do
      {:ok,
       %{
         form: "1099-NEC",
         tax_year: a.tax_year,
         payer_tin: a.payer_tin,
         recipient_tin: a.payee_tin,
         recipient_name: a.payee_name,
         box1_nonemployee_compensation_cents: a.nonemployee_comp_cents,
         box4_federal_withheld_cents: Map.get(a, :federal_withheld_cents, 0),
         filing_required?: a.nonemployee_comp_cents >= @nec_threshold
       }}
    end
  end

  def k(%{} = a) do
    with :ok <- req(a, [:filer_tin, :payee_tin, :payee_name, :tax_year, :monthly_gross_cents]),
         :ok <- tins(a.filer_tin, a.payee_tin),
         :ok <- tax_year(a.tax_year),
         :ok <- payee_name(a.payee_name),
         :ok <- twelve(a.monthly_gross_cents),
         :ok <- months(a.monthly_gross_cents),
         :ok <- withheld(a, Enum.sum(a.monthly_gross_cents)) do
      {:ok,
       %{
         form: "1099-K",
         tax_year: a.tax_year,
         filer_tin: a.filer_tin,
         payee_tin: a.payee_tin,
         payee_name: a.payee_name,
         box1a_gross_cents: Enum.sum(a.monthly_gross_cents),
         box5_monthly: a.monthly_gross_cents,
         box4_federal_withheld_cents: Map.get(a, :federal_withheld_cents, 0)
       }}
    end
  end

  defp twelve(l) when is_list(l) and length(l) == 12, do: :ok
  defp twelve(_), do: {:error, :monthly_gross_must_have_12}

  defp req(a, keys) do
    case Enum.filter(keys, &(Map.get(a, &1) in [nil, ""])) do
      [] -> :ok
      m -> {:error, {:missing, m}}
    end
  end

  defp tins(p, q) do
    if is_binary(p) and is_binary(q) and Regex.match?(@tin, p) and Regex.match?(@tin, q),
      do: :ok,
      else: {:error, :bad_tin}
  end

  defp months(l),
    do: if(Enum.all?(l, &(is_integer(&1) and &1 >= 0)), do: :ok, else: {:error, :bad_amount})

  defp withheld(a, gross) do
    case Map.get(a, :federal_withheld_cents, 0) do
      w when is_integer(w) and w >= 0 and w <= gross -> :ok
      _ -> {:error, :bad_withholding}
    end
  end

  defp tax_year(y) when is_integer(y) and y in 1900..2200, do: :ok
  defp tax_year(_), do: {:error, :bad_tax_year}

  defp payee_name(n) when is_binary(n) do
    if String.trim(n) != "", do: :ok, else: {:error, :bad_payee_name}
  end

  defp payee_name(_), do: {:error, :bad_payee_name}

  defp pos(n) when is_integer(n) and n >= 0, do: :ok
  defp pos(_), do: {:error, :bad_amount}
end

defmodule Smalt.TaxSanctions.W8BenE do
  @moduledoc "W-8BEN-E structural validation."

  @required [:entity_name, :country_of_incorporation, :chapter3_status, :permanent_address,
             :signature, :signed_on, :capacity]
  @statuses ~w(corporation partnership simple_trust grantor_trust complex_trust estate
               central_bank tax_exempt_org private_foundation international_org)

  @doc "Returns :ok or {:error, [reasons]}."
  def validate(%{} = f) do
    errs =
      Enum.flat_map(@required, fn k -> if Map.get(f, k) in [nil, ""], do: [{:missing, k}], else: [] end) ++
        status(f) ++ us(f) ++ signed_on(f) ++ treaty(f)

    if errs == [], do: :ok, else: {:error, errs}
  end

  defp status(%{chapter3_status: s}) when s not in [nil, ""] and (not is_binary(s) or s not in @statuses),
    do: [{:invalid, :chapter3_status}]

  defp status(_), do: []

  defp us(%{country_of_incorporation: c}) when is_binary(c) do
    if String.upcase(String.trim(c)) in ["US", "USA"], do: [{:invalid, :us_entity_must_use_w9}], else: []
  end

  defp us(%{country_of_incorporation: c}) when c not in [nil, ""],
    do: [{:invalid, :country_of_incorporation}]

  defp us(_), do: []

  defp signed_on(%{signed_on: %Date{}}), do: []
  defp signed_on(%{signed_on: s}) when s in [nil, ""], do: []
  defp signed_on(%{signed_on: _}), do: [{:invalid, :signed_on}]
  defp signed_on(_), do: []

  defp treaty(%{treaty_country: c} = f) when not is_nil(c) and c != "" do
    cond do
      Map.get(f, :lob_qualified, false) !== true -> [{:missing, :limitation_on_benefits}]
      not is_integer(Map.get(f, :treaty_rate_pct)) -> [{:missing, :treaty_rate_pct}]
      Map.get(f, :treaty_rate_pct) not in 0..30 -> [{:invalid, :treaty_rate_pct}]
      true -> []
    end
  end

  defp treaty(_), do: []

  @doc "Valid through Dec 31 of the third year following signing."
  def expires_on(%Date{year: y}), do: Date.new!(y + 3, 12, 31)
end

defmodule Smalt.TaxSanctions.Vies do
  @moduledoc "VIES VAT number check (format + registry) and DAC7 platform report shape."

  @formats %{
    "DE" => ~r/^\d{9}\z/, "FR" => ~r/^[A-Z0-9]{2}\d{9}\z/, "NL" => ~r/^\d{9}B\d{2}\z/,
    "IT" => ~r/^\d{11}\z/, "ES" => ~r/^[A-Z0-9]\d{7}[A-Z0-9]\z/, "BE" => ~r/^[01]\d{9}\z/,
    "IE" => ~r/^\d[A-Z0-9+*]\d{5}[A-Z]{1,2}\z/, "PL" => ~r/^\d{10}\z/, "AT" => ~r/^U\d{8}\z/
  }

  @doc "registry: MapSet of active 'CCNUMBER' strings."
  def check(vat, registry) when is_binary(vat) do
    v = vat |> String.upcase() |> String.replace(~r/[\s.\-]/, "")
    {cc, num} = String.split_at(v, 2)

    res = fn valid, reason -> %{valid: valid, reason: reason, country_code: cc, vat_number: num} end

    case @formats[cc] do
      nil -> res.(false, :unsupported_country)
      re ->
        cond do
          not Regex.match?(re, num) -> res.(false, :bad_format)
          not MapSet.member?(registry, cc <> num) -> res.(false, :not_registered)
          true -> res.(true, nil)
        end
    end
  end

  @doc "DAC7 report: reportable sellers (>=30 activities or >=EUR 2000 consideration)."
  def dac7_report(%{platform_id: pid, year: y, sellers: sellers}) do
    rows =
      for s <- sellers do
        q = s.quarterly_consideration_cents
        total = Enum.sum(q)

        %{
          seller_name: s.name, tin: s.tin, vat: Map.get(s, :vat), residence: s.residence,
          listings: s.listings, activities: s.activities,
          quarterly_consideration_cents: q, total_consideration_cents: total,
          fees_cents: Map.get(s, :fees_cents, 0),
          reportable?: s.activities >= 30 or total >= 200_000
        }
      end

    %{platform_id: pid, reporting_year: y, sellers: Enum.filter(rows, & &1.reportable?)}
  end
end

defmodule Smalt.TaxSanctions.Screening do
  @moduledoc "OFAC SDN / Consolidated Screening List match over a caller-supplied list."

  @doc "list entries: %{id, name, aliases, program}. Hits sorted by score desc."
  def screen(name, list, threshold \\ 0.85) when is_binary(name) do
    q = tokens(name)

    list
    |> Enum.flat_map(fn e ->
      entry_name = Map.get(e, :name)
      best = [entry_name | (Map.get(e, :aliases) || [])] |> Enum.map(&score(q, tokens(&1))) |> Enum.max()
      if best >= threshold, do: [%{id: e.id, name: entry_name, program: e.program, score: best}], else: []
    end)
    |> Enum.sort_by(&(-&1.score))
  end

  def result(name, list, threshold \\ 0.85) do
    case screen(name, list, threshold) do
      [] -> %{status: :clear, hits: []}
      hits -> %{status: :potential_match, hits: hits}
    end
  end

  defp score([], _), do: 0.0
  defp score(_, []), do: 0.0

  defp score(a, b) do
    sa = MapSet.new(a)
    sb = MapSet.new(b)
    inter = MapSet.size(MapSet.intersection(sa, sb))
    jaccard = inter / MapSet.size(MapSet.union(sa, sb))
    small = min(MapSet.size(sa), MapSet.size(sb))
    # containment only counts when the smaller set has >= 2 tokens
    containment = if small >= 2, do: inter / small, else: 0.0
    max(jaccard, containment)
  end

  defp tokens(s) when is_binary(s) do
    s |> String.normalize(:nfd) |> String.replace(~r/\p{Mn}/u, "") |> String.upcase()
    |> String.replace(~r/[^\p{L}\p{N} ]/u, " ") |> String.split(" ", trim: true)
  end

  defp tokens(_), do: []
end
