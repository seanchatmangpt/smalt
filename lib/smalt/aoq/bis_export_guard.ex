defmodule Smalt.Aoq.BisExportGuard do
  @moduledoc """
  Pure, zero-I/O BIS export control guard for AoQ profiles.

  Enforces the statutory 30-day BIS CCATS waiting period unconditionally
  for `:b2_ccats` and `:b3_ccats` classifications across all `profile_id`
  values and all `compressed_target_days` settings.
  """

  @refusal_code 0xE820
  @ccats_wait_days 30

  @type classification :: :b1_self_class | :b2_ccats | :b3_ccats

  @type export_request :: %{
          classification: classification(),
          profile_id: non_neg_integer(),
          compressed_target_days: non_neg_integer(),
          ccats_filed: boolean(),
          ccats_days_elapsed: non_neg_integer()
        }

  @type ok_reason :: :eligible_no_wait | :eligible_ccats_wait_complete
  @type refusal_reason :: :bis_ccats_wait_incomplete | :invalid_bis_classification

  @spec evaluate(export_request()) ::
          {:ok, ok_reason()} | {:error, {:refusal, 0xE820, refusal_reason()}}
  def evaluate(%{
        classification: classification,
        profile_id: profile_id,
        compressed_target_days: compressed_target_days,
        ccats_filed: ccats_filed,
        ccats_days_elapsed: ccats_days_elapsed
      })
      when is_integer(profile_id) and profile_id >= 0 and
             is_integer(compressed_target_days) and compressed_target_days >= 0 and
             is_boolean(ccats_filed) and
             is_integer(ccats_days_elapsed) and ccats_days_elapsed >= 0 do
    case classification do
      :b1_self_class ->
        {:ok, :eligible_no_wait}

      c when c in [:b2_ccats, :b3_ccats] ->
        if ccats_filed === true and is_integer(ccats_days_elapsed) and
             ccats_days_elapsed >= @ccats_wait_days do
          {:ok, :eligible_ccats_wait_complete}
        else
          {:error, {:refusal, @refusal_code, :bis_ccats_wait_incomplete}}
        end

      _ ->
        {:error, {:refusal, @refusal_code, :invalid_bis_classification}}
    end
  end

  def evaluate(_invalid) do
    {:error, {:refusal, @refusal_code, :invalid_bis_classification}}
  end
end
