defmodule Smalt.Aoq.LabelBindingGuard do
  @moduledoc """
  Pure pre-allocation validator for the `32 B` opaque `label_binding` field
  (`0xA0..0xC0` in `AoQ v26.12.21`).
  """

  @label_bytes 32
  @offset_start 0xA0
  @offset_end 0xC0
  @refusal_code 0xE605

  @type refusal :: {0xE605, :invalid_label_binding}

  @spec label_bytes() :: 32
  def label_bytes, do: @label_bytes

  @spec offset_range() :: {0xA0, 0xC0}
  def offset_range, do: {@offset_start, @offset_end}

  @spec refusal_code() :: 0xE605
  def refusal_code, do: @refusal_code

  @doc """
  Validates that `label` and `expected_label` are both 32-byte binaries and
  match in constant time.

  Returns `:ok` on match, or `{:error, {0xE605, :invalid_label_binding}}` on
  mismatch or invalid input without leaking either label.
  """
  @spec validate(term(), term()) :: :ok | {:error, refusal()}
  def validate(label, expected_label)
      when is_binary(label) and is_binary(expected_label) and
             byte_size(label) == @label_bytes and byte_size(expected_label) == @label_bytes do
    if constant_time_equal?(label, expected_label) do
      :ok
    else
      {:error, {@refusal_code, :invalid_label_binding}}
    end
  end

  def validate(_label, _expected_label) do
    {:error, {@refusal_code, :invalid_label_binding}}
  end

  defp constant_time_equal?(a, b) do
    if Code.ensure_loaded?(:crypto) and function_exported?(:crypto, :hash_equals, 2) do
      :crypto.hash_equals(a, b)
    else
      xor_fold_equal?(a, b, 0)
    end
  end

  defp xor_fold_equal?(<<>>, <<>>, acc), do: acc == 0

  defp xor_fold_equal?(<<x, rest_a::binary>>, <<y, rest_b::binary>>, acc) do
    xor_fold_equal?(rest_a, rest_b, Bitwise.bor(acc, Bitwise.bxor(x, y)))
  end
end
