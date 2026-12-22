defmodule Smalt.Aoq.TimerQuantum do
  @moduledoc """
  Enforces the AoQ benchmark timer-quantum resolution bound (`<= 0.1 ns/op`).

  Divides the host monotonic timer resolution (in nanoseconds) by the batch
  operation count to compute the effective quantization error per operation, and
  fails closed with refusal `0xE812` when the effective quantum exceeds the
  threshold.
  """

  @max_quantum_ns_per_op 0.1
  @refusal_code 0xE812

  @type refusal :: {:refusal, 0xE812, :timer_quantum_exceeded}

  @spec max_quantum_ns_per_op() :: float()
  def max_quantum_ns_per_op, do: @max_quantum_ns_per_op

  @spec refusal_code() :: 0xE812
  def refusal_code, do: @refusal_code

  @doc """
  Computes the effective timer quantum in nanoseconds per operation.
  """
  @spec effective_quantum_ns(number(), pos_integer()) :: float()
  def effective_quantum_ns(timer_resolution_ns, batch_ops)
      when is_number(timer_resolution_ns) and timer_resolution_ns >= 0 and
             is_integer(batch_ops) and batch_ops > 0 do
    timer_resolution_ns / batch_ops
  end

  @doc """
  Verifies that the effective timer quantum is at most `0.1 ns/op`.

  Returns `{:ok, quantum_ns}` when within budget, or
  `{:error, {:refusal, 0xE812, :timer_quantum_exceeded}}` otherwise.
  """
  @spec check_resolution(number(), pos_integer()) :: {:ok, float()} | {:error, refusal()}
  def check_resolution(timer_resolution_ns, batch_ops)
      when is_number(timer_resolution_ns) and timer_resolution_ns >= 0 and
             is_integer(batch_ops) and batch_ops > 0 do
    quantum = effective_quantum_ns(timer_resolution_ns, batch_ops)

    if quantum <= @max_quantum_ns_per_op do
      {:ok, quantum}
    else
      {:error, {:refusal, @refusal_code, :timer_quantum_exceeded}}
    end
  end

  def check_resolution(_invalid_resolution, _invalid_batch_ops) do
    {:error, {:refusal, @refusal_code, :timer_quantum_exceeded}}
  end
end
