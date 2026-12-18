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
