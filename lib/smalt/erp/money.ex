defmodule Smalt.Erp.Money do
  @moduledoc "Amount -> integer cents. Binary floats are refused fail-closed (`0xE896`)."

  @spec to_cents(term()) :: {:ok, integer()} | {:error, :bad_amount | :binary_float_forbidden}
  def to_cents(n) when is_integer(n), do: {:ok, n * 100}
  def to_cents(n) when is_float(n), do: {:error, :binary_float_forbidden}
  def to_cents(nil), do: {:ok, 0}

  @max_raw_amount_bytes 128
  @max_amount_bytes 64

  def to_cents(s) when is_binary(s) and byte_size(s) > @max_raw_amount_bytes,
    do: {:error, :bad_amount}

  def to_cents(s) when is_binary(s) do
    trimmed = String.trim(s)

    if byte_size(trimmed) > @max_amount_bytes do
      {:error, :bad_amount}
    else
      case Regex.run(~r/\A(-)?(\d+)(?:\.(\d{1,2}))?\z/, trimmed) do
        [_, sign, whole, frac] -> {:ok, signed(sign, whole, frac)}
        [_, sign, whole] -> {:ok, signed(sign, whole, "")}
        _ -> {:error, :bad_amount}
      end
    end
  end

  def to_cents(_), do: {:error, :bad_amount}

  defp signed(sign, whole, frac) do
    c = String.to_integer(whole) * 100 + String.to_integer(String.pad_trailing(frac, 2, "0"))
    if sign == "-", do: -c, else: c
  end

  @spec fmt(integer()) :: String.t()
  def fmt(c) do
    s = if c < 0, do: "-", else: ""
    a = abs(c)
    s <> Integer.to_string(div(a, 100)) <> "." <> String.pad_leading(Integer.to_string(rem(a, 100)), 2, "0")
  end
end
