defmodule Smalt.Secrets do
  @moduledoc """
  Fail-closed credential lookup (V2611-460/461).

  A credential comes from an environment variable or, failing that, from
  application config. When neither is set the lookup raises: there is no
  literal fallback in `lib/`. Dev and test supply their values through
  `config/dev.exs` and `config/test.exs`.
  """

  @doc """
  Returns the credential named by `env_var`, else `Application.get_env(:smalt, config_key)`.

  Raises `ArgumentError` when both are unset or empty.
  """
  @spec fetch!(String.t(), atom()) :: String.t()
  def fetch!(env_var, config_key) when is_binary(env_var) and is_atom(config_key) do
    case fetch(env_var, config_key) do
      {:ok, v} ->
        v

      {:error, {:secret_unset, _, _}} ->
        raise ArgumentError, "credential unset: set #{env_var} or config :smalt, #{inspect(config_key)}"
    end
  end

  @doc """
  Typed variant of `fetch!/2`: `{:ok, value}` or
  `{:error, {:secret_unset, env_var, config_key}}`. The refusal names the
  sources only; no value is ever included or logged.
  """
  @spec fetch(String.t(), atom()) :: {:ok, String.t()} | {:error, {:secret_unset, String.t(), atom()}}
  def fetch(env_var, config_key) when is_binary(env_var) and is_atom(config_key) do
    case {System.get_env(env_var), Application.get_env(:smalt, config_key)} do
      {v, _} when is_binary(v) and v != "" -> {:ok, v}
      {_, v} when is_binary(v) and v != "" -> {:ok, v}
      _ -> {:error, {:secret_unset, env_var, config_key}}
    end
  end
end
