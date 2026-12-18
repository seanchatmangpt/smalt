defmodule ExposureLens.ExitSafetyGate do
  @moduledoc """
  Pre-teardown and pre-cutover safety gates (`VW-18`, `VW-21`, `VW-22`, `VW-25`).

  - `0xEA11`: blocks cloud teardown without WORM parity and GDPR Art. 28 receipt
  - `0xEA12`: blocks destructive deletion/compaction under active preservation hold
  - `0xEA13`: blocks cutover without key exportability and IdP fallback verification
  """

  @spec check_teardown(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_teardown(state) when is_map(state) do
    cond do
      Map.get(state, :preservation_hold_active, false) ->
        {:error, {0xEA12, :preservation_hold_active}}

      not Map.get(state, :worm_parity_verified, false) ->
        {:error, {0xEA11, :worm_parity_unverified}}

      not Map.get(state, :gdpr_art28_receipt_verified, false) ->
        {:error, {0xEA11, :missing_gdpr_art28_receipt}}

      true ->
        :ok
    end
  end

  @spec check_cutover(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_cutover(state) when is_map(state) do
    cond do
      not Map.get(state, :key_exportable_verified, false) ->
        {:error, {0xEA13, :non_exportable_keys}}

      not Map.get(state, :idp_fallback_tested, false) ->
        {:error, {0xEA13, :idp_fallback_untested}}

      true ->
        :ok
    end
  end

  @spec check_destructive_op(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_destructive_op(%{preservation_hold_active: true}),
    do: {:error, {0xEA12, :preservation_hold_active}}

  def check_destructive_op(_), do: :ok
end
