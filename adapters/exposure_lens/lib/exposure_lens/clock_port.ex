defmodule ExposureLens.ClockPort do
  @moduledoc """
  Injected continuous UTC clock port (zero ambient wall-clock reads, `0xE895`).
  """

  @enforce_keys [:utc_iso]
  defstruct [:utc_iso, :unix_seconds]

  @type t :: %__MODULE__{utc_iso: String.t(), unix_seconds: integer()}

  @spec from_iso8601(String.t()) :: {:ok, t()} | {:error, {non_neg_integer(), atom()}}
  def from_iso8601(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, 0} ->
        {:ok, %__MODULE__{utc_iso: DateTime.to_iso8601(dt), unix_seconds: DateTime.to_unix(dt)}}

      _ ->
        {:error, {0xE88B, :invalid_utc_timestamp}}
    end
  end

  def from_iso8601(_), do: {:error, {0xE88B, :invalid_utc_timestamp}}

  @spec compare(t(), t()) :: :lt | :eq | :gt
  def compare(%__MODULE__{unix_seconds: a}, %__MODULE__{unix_seconds: b}) do
    cond do
      a < b -> :lt
      a > b -> :gt
      true -> :eq
    end
  end

  @spec days_between(t(), t()) :: integer()
  def days_between(%__MODULE__{unix_seconds: from_s}, %__MODULE__{unix_seconds: to_s}) do
    Integer.floor_div(to_s - from_s, 86_400)
  end
end
