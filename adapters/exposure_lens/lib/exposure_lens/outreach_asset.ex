defmodule ExposureLens.OutreachAsset do
  @moduledoc """
  Pure, deterministic converter from typed live enforcement signals into honest,
  structured commercial outreach brief maps (`smalt v26.12.18`, Phase 0).

  Zero binary floats, zero ambient clocks, zero external dependencies.
  Every generated brief pins `ga_eligible: false`,
  `key_custody_level: :PHASE0_WORKSTATION`, and
  `crypto_profile_oid: "urn:oid:1.3.6.1.4.1.0.20.2"`.
  """

  @supported_signals [
    :eu_data_act_fee,
    :auto_renewal_window,
    :worm_legal_hold,
    :item_303_disclosure,
    :control_inheritance_gap,
    :indirect_access_audit,
    :fips_honesty_check
  ]

  @prohibited_overclaims [
    "invulnerable",
    "unhackable",
    "cmvp validated",
    "zero forensic trace",
    "renders red teams obsolete",
    "am to fm",
    "ga_eligible = true"
  ]

  @key_custody_level :PHASE0_WORKSTATION

  @disclaimer "Phase 0 workstation custody artifact; not eligible for general availability; " <>
                "outputs report deterministic gate checks only and make no formal certification claims."

  @type signal ::
          :eu_data_act_fee
          | :auto_renewal_window
          | :worm_legal_hold
          | :item_303_disclosure
          | :control_inheritance_gap
          | :indirect_access_audit
          | :fips_honesty_check

  @type brief :: %{
          signal: signal(),
          audience: String.t(),
          refusal_codes: [non_neg_integer()],
          headline: String.t(),
          proof_command: String.t(),
          ga_eligible: false,
          key_custody_level: :PHASE0_WORKSTATION,
          crypto_profile_oid: String.t(),
          disclaimer: String.t()
        }

  @doc "Return the canonical list of supported enforcement signal atoms."
  @spec supported_signals() :: [signal()]
  def supported_signals, do: @supported_signals

  @doc "Return the canonical list of prohibited overclaim phrases."
  @spec prohibited_overclaims() :: [String.t()]
  def prohibited_overclaims, do: @prohibited_overclaims

  @doc """
  Build a structured commercial outreach brief map from a typed enforcement signal.

  Returns `{:ok, brief}` for supported signals or
  `{:error, {0xE501, :unknown_enforcement_signal}}` otherwise.
  """
  @spec build(term()) :: {:ok, brief()} | {:error, {non_neg_integer(), atom()}}
  def build(:eu_data_act_fee) do
    {:ok,
     base_brief(
       :eu_data_act_fee,
       "EU cloud procurement and legal counsel",
       [0xEA09],
       "EU Data Act Art. 29 switching-fee gate flags post-cutoff charges before renewal execution.",
       "mix test --only eu_data_act_fee"
     )}
  end

  def build(:auto_renewal_window) do
    {:ok,
     base_brief(
       :auto_renewal_window,
       "FinOps and IT vendor management",
       [0xEA0D],
       "Unacknowledged auto-renewal notice window blocked with exact day-count countdown.",
       "mix test --only auto_renewal_window"
     )}
  end

  def build(:worm_legal_hold) do
    {:ok,
     base_brief(
       :worm_legal_hold,
       "Records compliance and general counsel",
       [0xEA0B],
       "WORM legal-hold boundary check refuses premature deletion or epoch advancement.",
       "mix test --only worm_legal_hold"
     )}
  end

  def build(:item_303_disclosure) do
    {:ok,
     base_brief(
       :item_303_disclosure,
       "CFO, SEC reporting, and external audit",
       [0xE896, 0xEA03, 0xEA06],
       "Item 303 maturity conservation and IAS/ASC ordering verified using pure integer arithmetic.",
       "mix test --only item_303_disclosure"
     )}
  end

  def build(:control_inheritance_gap) do
    {:ok,
     base_brief(
       :control_inheritance_gap,
       "CISO, GRC, and assurance audit leads",
       [0xEA0C],
       "Bundle exit completeness check exposes missing parent commitment, clawback, or entity scope.",
       "mix test --only control_inheritance_gap"
     )}
  end

  def build(:indirect_access_audit) do
    {:ok,
     base_brief(
       :indirect_access_audit,
       "Software asset management and corporate tax",
       [0xEA0F],
       "Tax nexus review and expiring prepaid-credit check flags unreviewed local execution.",
       "mix test --only indirect_access_audit"
     )}
  end

  def build(:fips_honesty_check) do
    {:ok,
     base_brief(
       :fips_honesty_check,
       "Regulated-sector security architecture",
       [0xE501, 0xE895, 0xE896],
       "Cryptographic profile declaration enforces honest Phase 0 custody and OID reporting.",
       "mix test --only fips_honesty_check"
     )}
  end

  def build(_unknown), do: {:error, {0xE501, :unknown_enforcement_signal}}

  @doc """
  Check text or a structured term (map, struct, list, keyword list, tuple, atom)
  for prohibited overclaim terms (case- and separator-insensitive).

  Also rejects any `ga_eligible` entry set to `true`.
  Returns `:ok` when clean, or `{:error, {:prohibited_overclaim, term}}` on the
  first matched term.
  """
  @spec check_no_overclaims(term()) ::
          :ok | {:error, {:prohibited_overclaim, String.t()}}
  def check_no_overclaims(text) when is_binary(text) do
    padded = " " <> normalize_text(text) <> " "

    case Enum.find(@prohibited_overclaims, fn term ->
           String.contains?(padded, " " <> normalize_text(term) <> " ")
         end) do
      nil -> :ok
      term -> {:error, {:prohibited_overclaim, term}}
    end
  end

  def check_no_overclaims(atom) when is_atom(atom) and not is_boolean(atom) and not is_nil(atom) do
    atom
    |> Atom.to_string()
    |> check_no_overclaims()
  end

  def check_no_overclaims(map) when is_map(map) do
    map
    |> Map.to_list()
    |> check_no_overclaims()
  end

  def check_no_overclaims({key, value}) do
    if ga_eligible_override?(key, value) do
      {:error, {:prohibited_overclaim, "ga_eligible = true"}}
    else
      check_no_overclaims([key, value])
    end
  end

  def check_no_overclaims(tuple) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> check_no_overclaims()
  end

  def check_no_overclaims(list) when is_list(list) do
    Enum.reduce_while(list, :ok, fn item, :ok ->
      case check_no_overclaims(item) do
        :ok -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  def check_no_overclaims(_other), do: :ok

  defp normalize_text(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^[:alnum:]]+/u, " ")
    |> String.trim()
  end

  defp ga_eligible_override?(key, value) do
    ga_eligible_key?(key) and truthy_ga_value?(value)
  end

  defp ga_eligible_key?(:ga_eligible), do: true
  defp ga_eligible_key?(key) when is_binary(key), do: normalize_text(key) == "ga eligible"

  defp ga_eligible_key?(key) when is_atom(key),
    do: normalize_text(Atom.to_string(key)) == "ga eligible"

  defp ga_eligible_key?(_), do: false

  defp truthy_ga_value?(true), do: true

  defp truthy_ga_value?(value) when is_atom(value) and not is_nil(value),
    do: normalize_text(Atom.to_string(value)) == "true"

  defp truthy_ga_value?(value) when is_binary(value), do: normalize_text(value) == "true"
  defp truthy_ga_value?(_), do: false

  defp base_brief(signal, audience, refusal_codes, headline, proof_command) do
    %{
      signal: signal,
      audience: audience,
      refusal_codes: refusal_codes,
      headline: headline,
      proof_command: proof_command,
      ga_eligible: false,
      key_custody_level: @key_custody_level,
      crypto_profile_oid: ExposureLens.profile_eu_nato_oid(),
      disclaimer: @disclaimer
    }
  end
end
