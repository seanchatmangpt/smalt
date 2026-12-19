defmodule ExposureLens.RoleFence do
  @moduledoc """
  Disjoint 3-principal role separation, anti-self-waiver (`0xEA08`),
  and human legal/audit opinion approval gate (`0xEA0A`).
  """

  @spec validate_three_roles(String.t(), String.t(), String.t()) ::
          :ok | {:error, {non_neg_integer(), atom()}}
  def validate_three_roles(original_signatory, reviewing_executive, assurance_principal)
      when is_binary(original_signatory) and is_binary(reviewing_executive) and
             is_binary(assurance_principal) do
    ids =
      Enum.map([original_signatory, reviewing_executive, assurance_principal], &String.trim/1)

    cond do
      Enum.any?(ids, &(&1 == "")) ->
        {:error, {0xE541, :missing_principal_identity}}

      length(Enum.uniq(ids)) != 3 ->
        {:error, {0xE541, :roles_must_be_disjoint}}

      true ->
        :ok
    end
  end

  def validate_three_roles(_, _, _), do: {:error, {0xE541, :invalid_principal_identity}}

  @doc "Forbid the Original Signatory from waiving their own alert (`0xEA08`)."
  @spec check_waiver(String.t(), String.t()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_waiver(original_signatory, waiving_principal)
      when is_binary(original_signatory) and is_binary(waiving_principal) do
    orig = String.trim(original_signatory)
    waiver = String.trim(waiving_principal)

    cond do
      orig == "" or waiver == "" ->
        {:error, {0xE541, :invalid_waiver_principal}}

      orig == waiver ->
        {:error, {0xEA08, :self_waiver_forbidden}}

      true ->
        :ok
    end
  end

  def check_waiver(_, _), do: {:error, {0xE541, :invalid_waiver_principal}}

  @doc "Reject unsigned or automated legal/audit/tax opinion claims (`0xEA0A`)."
  @spec check_human_opinion(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_human_opinion(%{
        claims_certified_opinion: true,
        human_counsel_approved: false
      }) do
    {:error, {0xEA0A, :unsigned_certified_opinion_forbidden}}
  end

  def check_human_opinion(%{
        claims_certified_opinion: true,
        human_counsel_approved: true,
        counsel_principal_id: id
      })
      when is_binary(id) do
    if String.trim(id) == "" do
      {:error, {0xEA0A, :missing_counsel_principal}}
    else
      :ok
    end
  end

  def check_human_opinion(%{claims_certified_opinion: true}),
    do: {:error, {0xEA0A, :missing_counsel_principal}}

  def check_human_opinion(_),
    do: {:error, {0xEA0A, :invalid_human_opinion_attestation}}
end
