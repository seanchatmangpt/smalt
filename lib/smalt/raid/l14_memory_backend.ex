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
