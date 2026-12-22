defmodule Smalt.Aoq.LearnedHandGate do
  @moduledoc """
  Pure exact-integer Learned Hand admission gate (REQ-SOC-01).

  Evaluates whether the precautionary burden `B` is strictly less than the
  ceiling of expected harm `P * L` (where `P` is in basis points `0..10_000`),
  after enforcing fail-closed proof, streaming, freshness, and lawful-pathway
  preconditions.

  Uses exact integer arithmetic only — zero floats, zero I/O, zero sleeps.
  """

  @allowed_proof_bases [
    :deterministic_kernel_and_red_witness,
    :linked_binary_ct_and_red_witness
  ]

  @max_evidence_age_s 86_400
  @bps_denom 10_000

  @type proof_basis ::
          :deterministic_kernel_and_red_witness
          | :linked_binary_ct_and_red_witness

  @type input :: %{
          required(:burden_units) => non_neg_integer(),
          required(:prob_harm_bps) => 0..10_000,
          required(:loss_units) => non_neg_integer(),
          required(:proof_basis) => proof_basis() | atom(),
          required(:continuous_stream) => boolean(),
          required(:evidence_age_s) => non_neg_integer(),
          required(:lawful_pathway_active) => boolean()
        }

  @type admission :: %{
          admitted: true,
          burden_units: non_neg_integer(),
          expected_harm_units: non_neg_integer()
        }

  @type refusal_reason ::
          :refused_unverified_proof_basis
          | :refused_snapshot_not_continuous
          | :refused_cato_evidence_stopped
          | :refused_unlicensed_cutover_bypass
          | :refused_negligent_wait_accepted
          | :refused_invalid_input

  @doc """
  Evaluates a Learned Hand gate candidate map in strict fail-closed order.
  """
  @spec evaluate(input()) :: {:ok, admission()} | {:error, refusal_reason()}
  def evaluate(input) when is_map(input) do
    with :ok <- check_proof_basis(Map.get(input, :proof_basis)),
         :ok <- check_continuous_stream(Map.get(input, :continuous_stream)),
         :ok <- check_evidence_age(Map.get(input, :evidence_age_s)),
         :ok <- check_lawful_pathway(Map.get(input, :lawful_pathway_active)),
         {:ok, b, p_bps, l} <- check_quantities(input) do
      ceil_pl = div(p_bps * l + (@bps_denom - 1), @bps_denom)

      if b < ceil_pl do
        {:ok, %{admitted: true, burden_units: b, expected_harm_units: ceil_pl}}
      else
        {:error, :refused_negligent_wait_accepted}
      end
    end
  end

  def evaluate(_input), do: {:error, :refused_invalid_input}

  defp check_proof_basis(basis) when basis in @allowed_proof_bases, do: :ok
  defp check_proof_basis(_), do: {:error, :refused_unverified_proof_basis}

  defp check_continuous_stream(true), do: :ok
  defp check_continuous_stream(_), do: {:error, :refused_snapshot_not_continuous}

  defp check_evidence_age(age)
       when is_integer(age) and age >= 0 and age <= @max_evidence_age_s,
       do: :ok

  defp check_evidence_age(_), do: {:error, :refused_cato_evidence_stopped}

  defp check_lawful_pathway(true), do: :ok
  defp check_lawful_pathway(_), do: {:error, :refused_unlicensed_cutover_bypass}

  defp check_quantities(input) do
    b = Map.get(input, :burden_units)
    p_bps = Map.get(input, :prob_harm_bps)
    l = Map.get(input, :loss_units)

    if is_integer(b) and b >= 0 and
         is_integer(p_bps) and p_bps >= 0 and p_bps <= @bps_denom and
         is_integer(l) and l >= 0 do
      {:ok, b, p_bps, l}
    else
      {:error, :refused_invalid_input}
    end
  end
end
