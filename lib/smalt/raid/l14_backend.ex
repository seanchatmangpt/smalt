defmodule Smalt.Raid.L14StripeBackend do
  @moduledoc """
  Behaviour for per-shard storage under `Smalt.Raid.SovereignRaid`.

  A backend stores, per stripe key, one binary per cloud slot (`:aws`, `:azure`,
  `:gcp`, `:oci`) plus a small metadata map (`original_size`, `shard_size`,
  `checksum`). Backend state is threaded functionally: mutating callbacks return
  the next state.

  Shipped backends: `Smalt.Raid.L14MemoryBackend` (default, process-local) and
  `Smalt.Raid.L14FileBackend` (local-disk, crash-durable). Neither is a remote
  cloud placement.
  """

  @type state :: term()
  @type cloud :: Smalt.Raid.SovereignRaid.cloud()
  @type meta :: %{
          original_size: non_neg_integer(),
          shard_size: non_neg_integer(),
          checksum: binary()
        }

  @callback init(opts :: keyword()) :: {:ok, state()} | {:error, term()}
  @callback put_shard(state(), String.t(), cloud(), binary()) :: {:ok, state()} | {:error, term()}
  @callback get_shard(state(), String.t(), cloud()) :: {:ok, binary()} | :error
  @callback put_meta(state(), String.t(), meta()) :: {:ok, state()} | {:error, term()}
  @callback get_meta(state(), String.t()) :: {:ok, meta()} | :error
  @callback delete_key(state(), String.t()) :: {:ok, state()} | {:error, term()}
  @callback list_keys(state()) :: [String.t()]
  @callback terminate(state()) :: :ok

  @optional_callbacks terminate: 1
end

defmodule Smalt.Raid.L14MemoryBackend do
  @moduledoc """
  Default in-memory stripe backend: shards live in the owning GenServer's state
  and are lost when that process dies. Equivalent to the pre-backend behavior.
  """

  @behaviour Smalt.Raid.L14StripeBackend

  @impl true
  def init(_opts) do
    # Fail closed: the in-memory map must never stand in for the wire backend.
    if System.get_env("SMALT_RAID_BACKEND") == "wire_http_4cloud" do
      {:error, {:refused, 0xE501, :memory_backend_under_wire_http_4cloud}}
    else
      {:ok, %{meta: %{}, shards: %{}}}
    end
  end

  @impl true
  def put_shard(st, key, cloud, bin),
    do: {:ok, %{st | shards: Map.put(st.shards, {key, cloud}, bin)}}

  @impl true
  def get_shard(st, key, cloud), do: Map.fetch(st.shards, {key, cloud})

  @impl true
  def put_meta(st, key, meta), do: {:ok, %{st | meta: Map.put(st.meta, key, meta)}}

  @impl true
  def get_meta(st, key), do: Map.fetch(st.meta, key)

  @impl true
  def delete_key(st, key) do
    shards = Map.reject(st.shards, fn {{k, _cloud}, _} -> k == key end)
    {:ok, %{st | meta: Map.delete(st.meta, key), shards: shards}}
  end

  @impl true
  def list_keys(st), do: Map.keys(st.meta)
end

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
