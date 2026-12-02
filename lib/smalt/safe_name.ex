defmodule Smalt.SafeName do
  @moduledoc """
  Flag-gated path-segment validation (V2611-672/673). Passthrough unless
  `config :smalt, :strict_names, true`.
  """

  @pattern ~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,254}\z/

  @doc "Returns `name`; when strict, raises `ArgumentError` for unsafe segments."
  @spec segment!(term()) :: term()
  def segment!(name) do
    if Application.get_env(:smalt, :strict_names, false) do
      if is_binary(name) and Regex.match?(@pattern, name) and not String.contains?(name, "..") do
        name
      else
        raise ArgumentError, "unsafe name segment: #{inspect(name)}"
      end
    else
      name
    end
  end
end
