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
