defmodule Smalt.Raid.SpotWriterGuardTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Smalt.Raid.SpotWriter

  # Hand-written real backend over the in-memory backend with switchable faults.
  defmodule FaultBackend do
    @behaviour Smalt.Raid.L14StripeBackend

    alias Smalt.Raid.L14MemoryBackend, as: Mem

    @impl true
    def init(opts) do
      inner =
        case Mem.init([]) do
          {:ok, s} -> s
          {:error, _} -> %{meta: %{}, shards: %{}}
        end

      {:ok, %{inner: inner, faults: Keyword.get(opts, :faults, [])}}
    end

    @impl true
    def put_shard(%{faults: f, inner: i} = st, key, cloud, bin) do
      if :put_shard in f do
        {:error, :shard_down}
      else
        with {:ok, i2} <- Mem.put_shard(i, key, cloud, bin), do: {:ok, %{st | inner: i2}}
      end
    end

    @impl true
    def get_shard(st, key, cloud), do: Mem.get_shard(st.inner, key, cloud)

    @impl true
    def put_meta(%{faults: f, inner: i} = st, key, meta) do
      if :put_meta in f do
        {:error, :disk_full}
      else
        with {:ok, i2} <- Mem.put_meta(i, key, meta), do: {:ok, %{st | inner: i2}}
      end
    end

    @impl true
    def get_meta(st, key), do: Mem.get_meta(st.inner, key)

    @impl true
    def delete_key(%{faults: f, inner: i} = st, key) do
      if :delete_key in f do
        {:error, :delete_denied}
      else
        with {:ok, i2} <- Mem.delete_key(i, key), do: {:ok, %{st | inner: i2}}
      end
    end

    @impl true
    def list_keys(st), do: Mem.list_keys(st.inner)
  end

  defp start(faults) do
    start_supervised!({SpotWriter, backend: FaultBackend, backend_opts: [faults: faults], k: 2, quorum: 3})
  end

  test "refused write with failed rollback surfaces the reason and keeps the writer alive" do
    pid = start([:put_shard, :delete_key])

    log =
      capture_log(fn ->
        assert {:error, {:partition_refused, 0xE50A, {:rollback_failed, :delete_denied}}} =
                 SpotWriter.write(pid, "tx-rb", "payload")
      end)

    assert log =~ "rollback failed"
    assert Process.alive?(pid)
    assert %{committed: 0, pending: 0} = SpotWriter.status(pid)
    assert SpotWriter.committed(pid) == []
  end

  test "refused write with clean rollback keeps the 2-tuple shape" do
    pid = start([:put_shard])

    assert {:error, {:partition_refused, 0xE50A}} = SpotWriter.write(pid, "tx-clean", "payload")
    assert Process.alive?(pid)
    assert %{committed: 0} = SpotWriter.status(pid)
  end

  test "init refuses non-integer, out-of-range, or sub-k quorum and bad k with typed errors" do
    Process.flag(:trap_exit, true)
    opts = [backend: FaultBackend, backend_opts: []]

    for q <- [5, 1, "3", 2.0, nil] do
      assert {:error, {:invalid_quorum, 0xE50A}} = SpotWriter.start_link(opts ++ [k: 2, quorum: q])
    end

    assert {:error, {:invalid_quorum, 0xE50A}} = SpotWriter.start_link(opts ++ [k: 3, quorum: 2])

    for k <- ["2", 2.0, 1, 4, nil] do
      assert {:error, :invalid_k} = SpotWriter.start_link(opts ++ [k: k, quorum: 3])
    end
  end

  test "healthy backend commits and replays as duplicate" do
    pid = start([])

    assert {:ok, :written} = SpotWriter.write(pid, "tx-ok", "payload")
    assert {:ok, :duplicate} = SpotWriter.write(pid, "tx-ok", "payload")
    assert {:ok, "payload"} = SpotWriter.read(pid, "tx-ok")
  end
end
