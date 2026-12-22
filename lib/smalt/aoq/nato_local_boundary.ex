defmodule Smalt.Aoq.NatoLocalBoundary do
  @moduledoc """
  Local NATO/EU boundary contract and profile-isolation guards for `Smalt.Aoq`.

  Enforces strict separation between the `0x0014` (`:cnsa2_nss`) and `0x0015`
  (`:eu_nato_hybrid`) profiles on owned local hardware, declares unpossessed
  external certifications/environments, and surfaces honest standing labels.
  """

  @refusal_code 0xE820

  @scope_boundary :owned_local_unpluggable_only

  @profiles %{
    0x0014 => :cnsa2_nss,
    0x0015 => :eu_nato_hybrid
  }

  @excluded_not_possessed [
    :rented_3az_cloud,
    :physical_fips_140_3_hsm,
    :bis_ccats,
    :eucc_lab_cert,
    :nato_qzbp,
    :cwix_ncia,
    :avec_arrow
  ]

  @standing_labels %{
    standing: "PARTIAL_ALIVE",
    ga_eligible: false,
    crypto_mode: "SHA-512-CHAIN-PHASE0",
    extraction_mode: "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT",
    dcat_enabled: false
  }

  @type profile_id :: 0x0014 | 0x0015
  @type profile_name :: :cnsa2_nss | :eu_nato_hybrid
  @type isolation_result :: {:ok, :isolated} | {:error, {0xE820, :profile_bleed}}

  @doc """
  Returns the physical execution scope boundary (`:owned_local_unpluggable_only`).
  """
  @spec scope_boundary() :: :owned_local_unpluggable_only
  def scope_boundary, do: @scope_boundary

  @doc """
  Returns the canonical isolated profile map (`0x0014 => :cnsa2_nss`, `0x0015 => :eu_nato_hybrid`).
  """
  @spec profiles() :: %{profile_id() => profile_name()}
  def profiles, do: @profiles

  @doc """
  Validates that two profile specifiers (or non-empty capability collections)
  remain distinct and isolated.

  Returns `{:ok, :isolated}` when distinct, or `{:error, {0xE820, :profile_bleed}}`
  when blended, colliding, or unrecognized.
  """
  @spec validate_profile_isolation(term(), term()) :: isolation_result()
  def validate_profile_isolation(left, right) do
    cond do
      collection?(left) and collection?(right) ->
        validate_collection_isolation(left, right)

      true ->
        with {:ok, left_profile} <- normalize_profile(left),
             {:ok, right_profile} <- normalize_profile(right),
             true <- left_profile != right_profile do
          {:ok, :isolated}
        else
          _ -> {:error, {@refusal_code, :profile_bleed}}
        end
    end
  end

  @doc """
  Returns the list of external environments and certifications not possessed locally.
  """
  @spec excluded_not_possessed() :: [atom()]
  def excluded_not_possessed, do: @excluded_not_possessed

  @doc """
  Returns the honest standing labels for the local boundary.
  """
  @spec standing_labels() :: %{
          standing: String.t(),
          ga_eligible: false,
          crypto_mode: String.t(),
          extraction_mode: String.t(),
          dcat_enabled: false
        }
  def standing_labels, do: @standing_labels

  defp collection?(%MapSet{}), do: true
  defp collection?(value) when is_list(value), do: true
  defp collection?(_), do: false

  defp validate_collection_isolation(left, right) do
    with {:ok, left_set} <- normalize_collection(left),
         {:ok, right_set} <- normalize_collection(right),
         true <- MapSet.disjoint?(left_set, right_set) do
      {:ok, :isolated}
    else
      _ -> {:error, {@refusal_code, :profile_bleed}}
    end
  end

  defp normalize_collection(items) do
    list = Enum.to_list(items)

    if list == [] do
      :error
    else
      normalized =
        Enum.map(list, fn item ->
          case normalize_profile(item) do
            {:ok, profile} -> {:profile, profile}
            :error -> {:item, item}
          end
        end)

      profile_count =
        normalized
        |> Enum.filter(&match?({:profile, _}, &1))
        |> Enum.uniq()
        |> length()

      if profile_count > 1 do
        :error
      else
        {:ok, MapSet.new(normalized)}
      end
    end
  end

  defp normalize_profile(0x0014), do: {:ok, :cnsa2_nss}
  defp normalize_profile(:cnsa2_nss), do: {:ok, :cnsa2_nss}
  defp normalize_profile("cnsa2_nss"), do: {:ok, :cnsa2_nss}
  defp normalize_profile("cnsa2-nss"), do: {:ok, :cnsa2_nss}

  defp normalize_profile(0x0015), do: {:ok, :eu_nato_hybrid}
  defp normalize_profile(:eu_nato_hybrid), do: {:ok, :eu_nato_hybrid}
  defp normalize_profile("eu_nato_hybrid"), do: {:ok, :eu_nato_hybrid}
  defp normalize_profile("eu-nato-hybrid"), do: {:ok, :eu_nato_hybrid}

  defp normalize_profile(%{profile: profile}), do: normalize_profile(profile)
  defp normalize_profile(%{id: id}), do: normalize_profile(id)

  defp normalize_profile(_), do: :error
end
