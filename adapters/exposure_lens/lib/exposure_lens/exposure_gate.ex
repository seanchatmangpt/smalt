defmodule ExposureLens.ExposureGate do
  @moduledoc """
  Five-axis pure integer exposure evaluation engine (`VW-04`..`VW-15`).

  Zero binary floats (`0xE896`), zero ambient clocks (`0xE895`).
  """

  alias ExposureLens.ClockPort

  @doc "Compute exact integer basis-point traffic ratio: `div(observed * 100_000, baseline)`."
  @spec traffic_bps(non_neg_integer(), pos_integer()) ::
          {:ok, non_neg_integer()} | {:error, {non_neg_integer(), atom()}}
  def traffic_bps(observed, baseline)
      when is_integer(observed) and observed >= 0 and is_integer(baseline) and baseline > 0 do
    {:ok, div(observed * 100_000, baseline)}
  end

  def traffic_bps(observed, baseline) when is_float(observed) or is_float(baseline),
    do: {:error, {0xE896, :binary_float_forbidden}}

  def traffic_bps(_, _), do: {:error, {0xE896, :invalid_integer_ratio}}

  @doc "Check retirement blocked when a drop trigger remains open (`0xEA01`)."
  @spec check_retirement(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_retirement(%{drop_trigger_open: true}),
    do: {:error, {0xEA01, :retirement_blocked_on_open_drop_trigger}}

  def check_retirement(_), do: :ok

  @doc "Enforce `IAS 36` strictly prior to `IAS 37` and forbid future operating losses (`0xEA03`)."
  @spec check_ias_ordering(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_ias_ordering(%{ias36_epoch: e36, ias37_epoch: e37} = rec)
      when is_integer(e36) and is_integer(e37) do
    cond do
      e36 >= e37 ->
        {:error, {0xEA03, :ias37_before_ias36}}

      Map.get(rec, :includes_future_operating_losses, false) ->
        {:error, {0xEA03, :future_operating_losses_forbidden}}

      true ->
        :ok
    end
  end

  def check_ias_ordering(_), do: {:error, {0xEA03, :missing_ias36_evaluation}}

  @doc "Enforce `ASC 842` vs `ASC 420-10` mutual exclusion (`0xEA06`)."
  @spec route_lease_classification(atom(), atom()) ::
          {:ok, atom()} | {:error, {non_neg_integer(), atom()}}
  def route_lease_classification(:LEASE_SCOPE, :ASC_420_10),
    do: {:error, {0xEA06, :lease_scope_routed_to_asc_420}}

  def route_lease_classification(:LEASE_SCOPE, :ASC_842), do: {:ok, :LEASE_SCOPE}
  def route_lease_classification(:NON_LEASE_SERVICE, :ASC_420_10), do: {:ok, :NON_LEASE_SERVICE}
  def route_lease_classification(_, _), do: {:error, {0xEA06, :invalid_lease_routing}}

  @doc "Verify exact integer `Item 303` maturity conservation (`short_12m + long_gt12m == total`, `0xE896`)."
  @spec check_maturity_sum(integer(), integer(), integer()) ::
          :ok | {:error, {non_neg_integer(), atom()}}
  def check_maturity_sum(short_12m, long_gt12m, total)
      when is_integer(short_12m) and is_integer(long_gt12m) and is_integer(total) do
    cond do
      short_12m < 0 or long_gt12m < 0 or total < 0 ->
        {:error, {0xE896, :invalid_maturity_amount}}

      short_12m + long_gt12m == total ->
        :ok

      true ->
        {:error, {0xE896, :maturity_sum_mismatch}}
    end
  end

  def check_maturity_sum(_, _, _), do: {:error, {0xE896, :binary_float_forbidden}}

  @doc "Enforce EU Data Act Art. 29 zero switching fee on/after `2027-01-12T00:00:00Z` (`0xEA09`)."
  @spec check_eu_switching_fee(String.t(), integer(), keyword()) ::
          :ok | {:error, {non_neg_integer(), atom()}}
  def check_eu_switching_fee(now_utc, fee_minor, opts \\ [])

  def check_eu_switching_fee(now_utc, fee_minor, opts)
      when is_binary(now_utc) and is_integer(fee_minor) and fee_minor >= 0 do
    penalty = Keyword.get(opts, :early_termination_penalty_minor, 0)

    cond do
      is_float(penalty) ->
        {:error, {0xE896, :binary_float_forbidden}}

      not is_integer(penalty) or penalty < 0 ->
        {:error, {0xE896, :invalid_penalty_amount}}

      true ->
        with {:ok, now} <- ClockPort.from_iso8601(now_utc),
             {:ok, cutoff} <- ClockPort.from_iso8601(ExposureLens.eu_data_act_cutoff_utc()) do
          cond do
            ClockPort.compare(now, cutoff) in [:eq, :gt] and fee_minor > 0 ->
              {:error, {0xEA09, :eu_switching_fee_forbidden_post_cutoff}}

            penalty > 0 and
                Keyword.get(opts, :recital_89_proportionality_verified, false) !== true ->
              {:error, {0xEA09, :missing_recital_89_proportionality_review}}

            true ->
              :ok
          end
        end
    end
  end

  def check_eu_switching_fee(_now_utc, fee_minor, _opts) when is_float(fee_minor),
    do: {:error, {0xE896, :binary_float_forbidden}}

  def check_eu_switching_fee(_, _, _), do: {:error, {0xE896, :invalid_fee_amount}}

  @doc "Check auto-renewal notice window countdown (`VW-04`, `0xEA0D`)."
  @spec check_auto_renewal_notice(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_auto_renewal_notice(%{
        now_utc: now_utc,
        renewal_cutoff_utc: cutoff_utc,
        auto_renewal_notice_days: notice_days,
        operator_acknowledged: acked
      })
      when is_integer(notice_days) and notice_days >= 0 and is_boolean(acked) do
    with {:ok, now} <- ClockPort.from_iso8601(now_utc),
         {:ok, cutoff} <- ClockPort.from_iso8601(cutoff_utc) do
      days_left = ClockPort.days_between(now, cutoff)

      if days_left <= notice_days and not acked do
        {:error, {0xEA0D, :auto_renewal_notice_window_unacknowledged}}
      else
        :ok
      end
    end
  end

  def check_auto_renewal_notice(%{auto_renewal_notice_days: notice_days})
      when is_float(notice_days),
      do: {:error, {0xE896, :binary_float_forbidden}}

  def check_auto_renewal_notice(_), do: {:error, {0xEA0D, :invalid_notice_record}}

  @doc "Check bundle parent, clawback expiry, SLA/indemnity delta, and entity scope (`VW-05, 07..09`, `0xEA0C`)."
  @spec check_bundle_exit_completeness(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_bundle_exit_completeness(plan) when is_map(plan) do
    cond do
      blank?(Map.get(plan, :bundle_parent_commitment_ref)) ->
        {:error, {0xEA0C, :missing_bundle_parent_ref}}

      blank?(Map.get(plan, :incentive_clawback_expiry_utc)) ->
        {:error, {0xEA0C, :missing_incentive_clawback_expiry}}

      not is_integer(Map.get(plan, :sla_indemnity_delta_minor)) ->
        {:error, {0xEA0C, :missing_sla_indemnity_delta}}

      blank?(Map.get(plan, :entity_scope_id)) ->
        {:error, {0xEA0C, :missing_entity_scope_id}}

      true ->
        :ok
    end
  end

  def check_bundle_exit_completeness(_), do: {:error, {0xEA0C, :invalid_bundle_exit_plan}}

  @doc "Check tax nexus review and prepaid credit expiry before fiscal close (`VW-14, 15`, `0xEA0F`)."
  @spec check_tax_and_credits(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def check_tax_and_credits(%{execution_moved_local: true, tax_nexus_reviewed: false}),
    do: {:error, {0xEA0F, :tax_nexus_review_required}}

  def check_tax_and_credits(%{prepaid_credit_remaining_minor: rem}) when is_float(rem),
    do: {:error, {0xE896, :binary_float_forbidden}}

  def check_tax_and_credits(%{prepaid_credit_remaining_minor: rem})
      when is_integer(rem) and rem < 0,
      do: {:error, {0xE896, :invalid_credit_amount}}

  def check_tax_and_credits(%{
        prepaid_credit_remaining_minor: rem,
        prepaid_credit_expiry_utc: expiry_utc,
        now_utc: now_utc,
        credit_forfeiture_flagged: flagged
      })
      when is_integer(rem) and rem > 0 and is_boolean(flagged) do
    with {:ok, now} <- ClockPort.from_iso8601(now_utc),
         {:ok, expiry} <- ClockPort.from_iso8601(expiry_utc) do
      if ClockPort.days_between(now, expiry) <= 90 and not flagged do
        {:error, {0xEA0F, :expiring_prepaid_credit_unflagged}}
      else
        :ok
      end
    end
  end

  def check_tax_and_credits(%{
        prepaid_credit_remaining_minor: rem,
        credit_forfeiture_flagged: flagged
      })
      when is_integer(rem) and rem > 0 and not is_boolean(flagged),
      do: {:error, {0xEA0F, :invalid_credit_record}}

  def check_tax_and_credits(_), do: :ok

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(v) when is_binary(v), do: String.trim(v) == ""
  defp blank?(_), do: false
end
