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
