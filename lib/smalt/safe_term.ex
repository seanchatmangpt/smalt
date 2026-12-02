defmodule Smalt.SafeTerm do
  @moduledoc """
  Fail-closed `binary_to_term` decode (V2611-705/706, V2611-1189).

  Default is SAFE: the `[:safe]` option is used (refuses fresh atoms / funs).
  Only an explicit `config :smalt, :safe_binary_to_term, false` opts out to plain
  `binary_to_term/1`.
  """

  @doc "Decode an external-term-format binary; raises `ArgumentError` on bad/unsafe input."
  @spec decode(binary()) :: term()
  def decode(bin) when is_binary(bin) do
    if Application.get_env(:smalt, :safe_binary_to_term, true) == false do
      :erlang.binary_to_term(bin)
    else
      :erlang.binary_to_term(bin, [:safe])
    end
  end
end
