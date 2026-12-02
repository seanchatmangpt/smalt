defmodule Smalt.Raid.BackendSelector do
  @moduledoc """
  Resolves the RAID stripe backend module from the `SMALT_RAID_BACKEND`
  environment variable.

  Accepted values: `memory`, `file`, `wire_http`. Input is matched against a
  closed string table; it is never converted to an atom.

  Options:

    * `:env` - a map of environment variables (default: `System.get_env/0`)
    * `:require` - when `true`, an unset variable yields `{:error, :backend_unset}`
      instead of defaulting to the memory backend (default: `false`)

  ## Examples

      iex> Smalt.Raid.BackendSelector.resolve(env: %{"SMALT_RAID_BACKEND" => "memory"})
      {:ok, Smalt.Raid.L14MemoryBackend}

      iex> Smalt.Raid.BackendSelector.resolve(env: %{"SMALT_RAID_BACKEND" => "file"})
      {:ok, Smalt.Raid.L14FileBackend}

      iex> Smalt.Raid.BackendSelector.resolve(env: %{"SMALT_RAID_BACKEND" => "wire_http"})
      {:ok, Smalt.Raid.WireHttpBackend}

      iex> Smalt.Raid.BackendSelector.resolve(env: %{})
      {:ok, Smalt.Raid.L14MemoryBackend}

      iex> Smalt.Raid.BackendSelector.resolve(env: %{}, require: true)
      {:error, :backend_unset}

      iex> Smalt.Raid.BackendSelector.resolve(env: %{"SMALT_RAID_BACKEND" => "s3"})
      {:error, {:unknown_backend, "s3"}}
  """

  @env_var "SMALT_RAID_BACKEND"

  @backends %{
    "memory" => Smalt.Raid.L14MemoryBackend,
    "file" => Smalt.Raid.L14FileBackend,
    "wire_http" => Smalt.Raid.WireHttpBackend
  }

  @type opts :: [env: %{optional(String.t()) => String.t()}, require: boolean()]

  @doc "Returns the environment variable name consulted by `resolve/1`."
  @spec env_var() :: String.t()
  def env_var, do: @env_var

  @doc "Resolves the backend module per the module documentation."
  @spec resolve(opts()) ::
          {:ok, module()} | {:error, :backend_unset | {:unknown_backend, String.t()}}
  def resolve(opts \\ []) do
    env = Keyword.get_lazy(opts, :env, &System.get_env/0)
    required? = Keyword.get(opts, :require, false)

    case Map.fetch(env, @env_var) do
      :error when required? -> {:error, :backend_unset}
      :error -> {:ok, Smalt.Raid.L14MemoryBackend}
      {:ok, value} -> lookup(value)
    end
  end

  @spec lookup(String.t()) :: {:ok, module()} | {:error, {:unknown_backend, String.t()}}
  defp lookup(value) do
    case Map.fetch(@backends, value) do
      {:ok, mod} -> {:ok, mod}
      :error -> {:error, {:unknown_backend, value}}
    end
  end
end
