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
      Map.get(state, :preservation_hold_active, false) !== false ->
        {:error, {0xEA12, :preservation_hold_active}}

      Map.get(state, :worm_parity_verified) !== true ->
        {:error, {0xEA11, :worm_parity_unverified}}

      Map.get(state, :gdpr_art28_receipt_verified) !== true ->
        {:error, {0xEA11, :missing_gdpr_art28_receipt}}

      true ->
        :ok
    end
  end

  def check_teardown(_), do: {:error, {0xEA11, :invalid_teardown_state}}

  @spec check_cutover(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_cutover(state) when is_map(state) do
    cond do
      Map.get(state, :key_exportable_verified) !== true ->
        {:error, {0xEA13, :non_exportable_keys}}

      Map.get(state, :idp_fallback_tested) !== true ->
        {:error, {0xEA13, :idp_fallback_untested}}

      true ->
        :ok
    end
  end

  def check_cutover(_), do: {:error, {0xEA13, :invalid_cutover_state}}

  @spec check_destructive_op(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_destructive_op(state) when is_map(state) do
    if Map.get(state, :preservation_hold_active, false) !== false do
      {:error, {0xEA12, :preservation_hold_active}}
    else
      :ok
    end
  end

  def check_destructive_op(_), do: {:error, {0xEA12, :preservation_hold_active}}
end
