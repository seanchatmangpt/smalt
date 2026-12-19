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

defmodule Smalt.SafeLog do
  @moduledoc """
  Fail-closed reason classifier for structured logging.

  Reduces arbitrary error/exit terms to a safe, bounded class (atom or module
  name) so secret payloads, PII, or unbounded binary/struct bodies are never
  interpolated into log lines.
  """

  @doc """
  Classify an arbitrary reason term into a safe atom/module tag.
  """
  @spec reason_class(term()) :: atom()
  def reason_class(%{__struct__: mod}) when is_atom(mod), do: mod
  def reason_class(a) when is_atom(a), do: a

  def reason_class(t) when is_tuple(t) and tuple_size(t) > 0 and is_atom(elem(t, 0)),
    do: elem(t, 0)

  def reason_class(t) when is_tuple(t), do: :tuple
  def reason_class(m) when is_map(m), do: :map
  def reason_class(l) when is_list(l), do: :list
  def reason_class(b) when is_binary(b), do: :binary
  def reason_class(_), do: :other
end
