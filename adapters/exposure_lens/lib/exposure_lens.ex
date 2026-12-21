defmodule ExposureLens do
  @moduledoc """
  Vendor-Exit Defense and Exposure Lens (`smalt v26.12.18`, Phase 0).

  Fail-closed contract: every refusal returns `{:error, {code, reason}}` where
  `code` is an integer refusal identifier (e.g. `0xEA0B`) and never advances
  `lease_epoch`.
  """

  @source_graph_iri "urn:uuid:0193c8a0-e201-7000-8000-000000000001"
  @eu_data_act_cutoff_utc "2027-01-12T00:00:00Z"
  @asu_2025_06_mandatory_utc "2027-12-15T00:00:00Z"
  @profile_cnsa2_oid "urn:oid:1.3.6.1.4.1.0.20.1"
  @profile_eu_nato_oid "urn:oid:1.3.6.1.4.1.0.20.2"

  def source_graph_iri, do: @source_graph_iri
  def eu_data_act_cutoff_utc, do: @eu_data_act_cutoff_utc
  def asu_2025_06_mandatory_utc, do: @asu_2025_06_mandatory_utc
  def profile_cnsa2_oid, do: @profile_cnsa2_oid
  def profile_eu_nato_oid, do: @profile_eu_nato_oid

  @doc "Return the Phase 0 standing badge metadata."
  @spec standing_badge() :: map()
  def standing_badge do
    %{
      ga_eligible: false,
      key_custody_level: :PHASE0_WORKSTATION,
      crypto_profile_oid: @profile_eu_nato_oid
    }
  end

  @doc "Build an outreach brief via `ExposureLens.OutreachAsset.build/1`."
  defdelegate build_outreach_brief(input), to: ExposureLens.OutreachAsset, as: :build

  @doc "Format a refusal code as canonical uppercase hex (e.g. `0xEA0B`)."
  @spec hex_code(non_neg_integer()) :: String.t()
  def hex_code(code) when is_integer(code) and code >= 0 do
    "0x" <> (code |> Integer.to_string(16) |> String.upcase())
  end
end
