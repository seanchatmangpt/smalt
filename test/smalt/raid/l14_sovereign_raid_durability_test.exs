defmodule Smalt.Raid.L14SovereignRaidDurabilityTest do
  use ExUnit.Case, async: false

  alias Smalt.Raid.SovereignRaid

  setup do
    root =
      Path.join(System.tmp_dir!(), "l14_raid_#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf(root) end)
    {:ok, root: root}
  end

  defp start_file_store(root) do
    Process.flag(:trap_exit, true)

    SovereignRaid.start_link(
      backend: Smalt.Raid.L14FileBackend,
      backend_opts: [root: root]
    )
  end

  defp kill_and_await(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 2_000
  end

  test "stripes survive GenServer kill and restart on the file backend", %{root: root} do
    {:ok, pid} = start_file_store(root)
    payload = :crypto.strong_rand_bytes(1000)
    assert {:ok, _} = SovereignRaid.put(pid, "a/one", payload)
    assert {:ok, _} = SovereignRaid.put(pid, "a/two", "second")
    assert {:ok, _} = SovereignRaid.put(pid, "b/three", "")

    kill_and_await(pid)

    {:ok, pid2} = start_file_store(root)
    assert SovereignRaid.list(pid2) == ["a/one", "a/two", "b/three"]
    assert SovereignRaid.list(pid2, "a/") == ["a/one", "a/two"]
    assert {:ok, ^payload} = SovereignRaid.get(pid2, "a/one")
    assert {:ok, "second"} = SovereignRaid.get(pid2, "a/two")
    assert {:ok, ""} = SovereignRaid.get(pid2, "b/three")
  end

  test "decode succeeds after restart with any one shard file deleted", %{root: root} do
    {:ok, pid} = start_file_store(root)
    payload = :crypto.strong_rand_bytes(257)
    assert {:ok, _} = SovereignRaid.put(pid, "k", payload)
    kill_and_await(pid)

    for cloud <- SovereignRaid.clouds() do
      [file] = Path.wildcard(Path.join([root, "*", "*.#{cloud}.shard"]))
      saved = File.read!(file)
      File.rm!(file)

      {:ok, p} = start_file_store(root)
      assert {:ok, ^payload} = SovereignRaid.get(p, "k"), "lost #{cloud}"
      GenServer.stop(p)

      File.write!(file, saved)
    end
  end

  test "two missing shard files yield insufficient_shards", %{root: root} do
    {:ok, pid} = start_file_store(root)
    assert {:ok, _} = SovereignRaid.put(pid, "k", "payload-bytes")

    for cloud <- [:aws, :gcp],
        file <- Path.wildcard(Path.join([root, "*", "*.#{cloud}.shard"])),
        do: File.rm!(file)

    assert {:error, :insufficient_shards} = SovereignRaid.get(pid, "k")
  end

  test "delete persists across restart and leaves no tmp files", %{root: root} do
    {:ok, pid} = start_file_store(root)
    assert {:ok, _} = SovereignRaid.put(pid, "gone", "x")
    assert {:ok, _} = SovereignRaid.put(pid, "kept", "y")
    assert :ok = SovereignRaid.delete(pid, "gone")
    assert {:error, :not_found} = SovereignRaid.delete(pid, "gone")
    assert Path.wildcard(Path.join([root, "**", "*.tmp-*"])) == []
    kill_and_await(pid)

    {:ok, pid2} = start_file_store(root)
    assert SovereignRaid.list(pid2) == ["kept"]
    assert {:error, :not_found} = SovereignRaid.get(pid2, "gone")
  end

  test "overwrite commits atomically; half-completed overwrite leaves old generation intact",
       %{root: root} do
    {:ok, pid} = start_file_store(root)
    old = :crypto.strong_rand_bytes(300)
    assert {:ok, _} = SovereignRaid.put(pid, "k", old)
    [key_dir] = Path.wildcard(Path.join(root, "*"))
    assert [_, _, _, _] = Path.wildcard(Path.join(key_dir, "1.*.shard"))
    kill_and_await(pid)

    # Crash simulation: next-generation shards written, meta never committed.
    for cloud <- SovereignRaid.clouds() do
      File.write!(Path.join(key_dir, "2.#{cloud}.shard"), :crypto.strong_rand_bytes(100))
    end

    File.write!(Path.join(key_dir, "meta.bin.tmp-99"), "junk")

    {:ok, pid2} = start_file_store(root)
    assert {:ok, ^old} = SovereignRaid.get(pid2, "k")
    assert Path.wildcard(Path.join(key_dir, "2.*.shard")) == []
    assert Path.wildcard(Path.join(key_dir, "*.tmp-*")) == []

    new = :crypto.strong_rand_bytes(500)
    assert {:ok, _} = SovereignRaid.put(pid2, "k", new)
    assert {:ok, ^new} = SovereignRaid.get(pid2, "k")
    assert Path.wildcard(Path.join(key_dir, "1.*.shard")) == []
    assert [_, _, _, _] = Path.wildcard(Path.join(key_dir, "2.*.shard"))
  end

  test "meta-less stale key dir is swept at init and delete cleans it", %{root: root} do
    {:ok, pid} = start_file_store(root)
    assert {:ok, _} = SovereignRaid.put(pid, "live", "x")
    kill_and_await(pid)

    stale = Path.join(root, "deadbeef")
    File.mkdir_p!(stale)
    File.write!(Path.join(stale, "1.aws.shard"), "orphan")
    File.touch!(stale, System.os_time(:second) - 3_600)

    {:ok, pid2} = start_file_store(root)
    refute File.exists?(stale)
    assert SovereignRaid.list(pid2) == ["live"]

    ghost = Path.join(root, Base.encode16(:crypto.hash(:sha256, "ghost"), case: :lower))
    File.mkdir_p!(ghost)
    File.write!(Path.join(ghost, "1.aws.shard"), "orphan")
    assert {:error, :not_found} = SovereignRaid.delete(pid2, "ghost")
    refute File.exists?(ghost)
  end

  test "one corrupt correctly-sized shard is reconstructed from the other three", %{root: root} do
    {:ok, pid} = start_file_store(root)
    payload = :crypto.strong_rand_bytes(301)
    assert {:ok, _} = SovereignRaid.put(pid, "k", payload)

    for cloud <- SovereignRaid.clouds() do
      [file] = Path.wildcard(Path.join([root, "*", "*.#{cloud}.shard"]))
      saved = File.read!(file)
      File.write!(file, :binary.copy(<<0xAB>>, byte_size(saved)))
      assert {:ok, ^payload} = SovereignRaid.get(pid, "k"), "corrupt #{cloud}"
      File.write!(file, saved)
    end
  end

  test "root: nil selects in-memory backend while unconfigured default selects durable L14FileBackend",
       %{
         root: root
       } do
    {:ok, pid} = SovereignRaid.start_link(root: nil)
    assert {:ok, _} = SovereignRaid.put(pid, "m", "mem")
    assert {:ok, "mem"} = SovereignRaid.get(pid, "m")
    assert {:error, :not_found} = SovereignRaid.get(pid, "absent")
    GenServer.stop(pid)

    {:ok, pid2} = SovereignRaid.start_link(root: nil)
    assert SovereignRaid.list(pid2) == []
    GenServer.stop(pid2)

    # With :raid_root unset, SovereignRaid defaults to L14FileBackend at var/raid
    # (or configured dir), NOT in-memory. Verify in an isolated dir via cwd or :raid_root.
    # No cwd/root option exists for the unconfigured default (var/raid under File.cwd!), so this
    # test must chdir; the module stays async: false. on_exit is LIFO: cwd is registered first so
    # env is restored first, then cwd, then the setup's rm_rf of root.
    orig_cwd = File.cwd!()
    on_exit(fn -> File.cd!(orig_cwd) end)

    prev = Application.fetch_env(:smalt, :raid_root)

    on_exit(fn ->
      case prev do
        {:ok, val} -> Application.put_env(:smalt, :raid_root, val)
        :error -> Application.delete_env(:smalt, :raid_root)
      end
    end)

    Application.delete_env(:smalt, :raid_root)
    File.mkdir_p!(root)
    File.cd!(root)

    {:ok, p_def1} = SovereignRaid.start_link()
    assert {:ok, _} = SovereignRaid.put(p_def1, "default/k", "durable-default")
    GenServer.stop(p_def1)

    assert File.dir?(Path.join(root, "var/raid"))
    {:ok, p_def2} = SovereignRaid.start_link()
    assert {:ok, "durable-default"} = SovereignRaid.get(p_def2, "default/k")
    GenServer.stop(p_def2)
  end

  test "start_link(root: dir) persists stripes across GenServer kill and restart", %{root: root} do
    Process.flag(:trap_exit, true)
    {:ok, pid} = SovereignRaid.start_link(root: root)
    payload = "ergonomic-root-durability-" <> :crypto.strong_rand_bytes(512)
    assert {:ok, _} = SovereignRaid.put(pid, "ergo/1", payload)

    kill_and_await(pid)

    {:ok, pid2} = SovereignRaid.start_link(root: root)
    assert SovereignRaid.list(pid2) == ["ergo/1"]
    assert {:ok, ^payload} = SovereignRaid.get(pid2, "ergo/1")
    GenServer.stop(pid2)
  end

  test ":smalt :raid_root app env selects file backend and root: nil overrides to memory", %{
    root: root
  } do
    Process.flag(:trap_exit, true)
    prev = Application.fetch_env(:smalt, :raid_root)

    on_exit(fn ->
      case prev do
        {:ok, val} -> Application.put_env(:smalt, :raid_root, val)
        :error -> Application.delete_env(:smalt, :raid_root)
      end
    end)

    Application.put_env(:smalt, :raid_root, root)
    {:ok, pid} = SovereignRaid.start_link()
    assert {:ok, _} = SovereignRaid.put(pid, "env/key", "persisted-via-env")
    kill_and_await(pid)

    {:ok, pid2} = SovereignRaid.start_link()
    assert {:ok, "persisted-via-env"} = SovereignRaid.get(pid2, "env/key")
    GenServer.stop(pid2)

    {:ok, mem_pid} = SovereignRaid.start_link(root: nil)
    assert SovereignRaid.list(mem_pid) == []
    GenServer.stop(mem_pid)
  end

  test "invalid or missing :root fails cleanly with backend_init_failed instead of raising" do
    Process.flag(:trap_exit, true)

    assert {:error, {:backend_init_failed, {:invalid_root, ""}}} =
             SovereignRaid.start_link(root: "")

    assert {:error, {:backend_init_failed, :missing_root}} =
             SovereignRaid.start_link(backend: Smalt.Raid.L14FileBackend)
  end

  test "repair_key/2 heals a deleted shard on disk so later loss of another cloud still decodes",
       %{root: root} do
    Process.flag(:trap_exit, true)
    {:ok, pid} = SovereignRaid.start_link(root: root)
    payload = "repair-deleted-shard-" <> :crypto.strong_rand_bytes(777)
    assert {:ok, original_stripe} = SovereignRaid.put(pid, "heal/del", payload)
    GenServer.stop(pid)

    for lost_cloud <- SovereignRaid.clouds() do
      {:ok, p} = SovereignRaid.start_link(root: root)
      [lost_file] = Path.wildcard(Path.join([root, "*", "*.#{lost_cloud}.shard"]))
      File.rm!(lost_file)

      assert {:ok, repaired} = SovereignRaid.repair_key(p, "heal/del"),
             "repair_key failed for missing #{lost_cloud}"

      assert repaired.shards[lost_cloud] == original_stripe.shards[lost_cloud]
      assert [_, _, _, _] = Path.wildcard(Path.join([root, "*", "*.shard"]))
      assert {:ok, ^payload} = SovereignRaid.get(p, "heal/del")

      # Delete a SECOND distinct shard after repair; get must still succeed if repair actually persisted all 4 shards.
      other_cloud = Enum.find(SovereignRaid.clouds(), &(&1 != lost_cloud))
      [other_file] = Path.wildcard(Path.join([root, "*", "*.#{other_cloud}.shard"]))
      File.rm!(other_file)

      assert {:ok, ^payload} = SovereignRaid.get(p, "heal/del"),
             "second cloud loss (#{other_cloud}) failed after repairing #{lost_cloud}"

      # Repair again before next iteration + verify durability across kill/restart.
      assert {:ok, _} = SovereignRaid.repair_key(p, "heal/del")
      kill_and_await(p)

      {:ok, p2} = SovereignRaid.start_link(root: root)
      assert {:ok, ^payload} = SovereignRaid.get(p2, "heal/del")
      GenServer.stop(p2)
    end
  end

  test "repair_key/2 heals a bit-flipped shard (including :oci parity) on disk", %{root: root} do
    {:ok, pid} = SovereignRaid.start_link(root: root)
    payload = "repair-corrupt-shard-" <> :crypto.strong_rand_bytes(513)
    assert {:ok, original_stripe} = SovereignRaid.put(pid, "heal/corrupt", payload)

    for corrupt_cloud <- SovereignRaid.clouds() do
      [corrupt_file] = Path.wildcard(Path.join([root, "*", "*.#{corrupt_cloud}.shard"]))
      <<first, rest::binary>> = File.read!(corrupt_file)
      File.write!(corrupt_file, <<Bitwise.bxor(first, 0xFF), rest::binary>>)

      assert {:ok, repaired} = SovereignRaid.repair_key(pid, "heal/corrupt"),
             "repair_key failed for corrupted #{corrupt_cloud}"

      assert repaired.shards[corrupt_cloud] == original_stripe.shards[corrupt_cloud]

      # Verify on-disk shard was genuinely rewritten and survives a different shard outage.
      other_cloud = Enum.find(SovereignRaid.clouds(), &(&1 != corrupt_cloud))

      assert {:ok, ^payload} =
               SovereignRaid.get(pid, "heal/corrupt", offline_clouds: [other_cloud])
    end
  end

  test "repair_key/2 fails closed when 2 shards are corrupted or 2 shards are missing", %{
    root: root
  } do
    {:ok, pid} = SovereignRaid.start_link(root: root)
    payload = "repair-adversarial-" <> :crypto.strong_rand_bytes(256)
    assert {:ok, _} = SovereignRaid.put(pid, "adv/k1", payload)
    assert {:ok, _} = SovereignRaid.put(pid, "adv/k2", payload)

    # Bit-flip 2 shards on adv/k1 -> must refuse with :checksum_mismatch
    for cloud <- [:aws, :oci] do
      [file] =
        Path.wildcard(
          Path.join([
            root,
            Base.encode16(:crypto.hash(:sha256, "adv/k1"), case: :lower),
            "*.#{cloud}.shard"
          ])
        )

      <<first, rest::binary>> = File.read!(file)
      File.write!(file, <<Bitwise.bxor(first, 0xFF), rest::binary>>)
    end

    assert {:error, :checksum_mismatch} = SovereignRaid.repair_key(pid, "adv/k1")

    # Delete 2 shards on adv/k2 -> must refuse with :insufficient_shards
    for cloud <- [:azure, :gcp] do
      [file] =
        Path.wildcard(
          Path.join([
            root,
            Base.encode16(:crypto.hash(:sha256, "adv/k2"), case: :lower),
            "*.#{cloud}.shard"
          ])
        )

      File.rm!(file)
    end

    assert {:error, :insufficient_shards} = SovereignRaid.repair_key(pid, "adv/k2")
  end

  test "sweep tolerates unreadable key subdirectory during init without crashing", %{root: root} do
    {:ok, pid} = SovereignRaid.start_link(root: root)
    assert {:ok, _} = SovereignRaid.put(pid, "ok", "fine")
    GenServer.stop(pid)

    unreadable = Path.join(root, "unreadable_dir")
    File.mkdir_p!(unreadable)
    File.chmod!(unreadable, 0o000)
    on_exit(fn -> if File.exists?(unreadable), do: File.chmod(unreadable, 0o755) end)

    {:ok, pid2} = SovereignRaid.start_link(root: root)
    assert {:ok, "fine"} = SovereignRaid.get(pid2, "ok")
    GenServer.stop(pid2)
    File.chmod!(unreadable, 0o755)
  end

  test "single-owner .raid.lock refuses concurrent owners on same root and recovers after :kill",
       %{
         root: root
       } do
    Process.flag(:trap_exit, true)
    {:ok, pid1} = SovereignRaid.start_link(root: root)
    assert File.regular?(Path.join(root, ".raid.lock"))

    assert {:error, {:backend_init_failed, {:root_locked, _}}} =
             SovereignRaid.start_link(root: root)

    kill_and_await(pid1)
    {:ok, pid2} = SovereignRaid.start_link(root: root)
    assert :ok = GenServer.stop(pid2)
    refute File.exists?(Path.join(root, ".raid.lock"))
  end

  test "Smalt.Raid facade, checksum-verified repair/1, and atomic put_if/delete_if work end-to-end",
       %{
         root: root
       } do
    {:ok, pid} = Smalt.Raid.start_link(root: root)

    on_exit(fn ->
      try do
        if Process.alive?(pid), do: GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end)

    # repair/1 detects and heals 1 corrupt shard, and refuses 2 corrupt shards
    {:ok, stripe} = Smalt.Raid.encode("raid-repair-verify-payload")
    <<b0, rest0::binary>> = stripe.shards.aws
    one_bad = put_in(stripe, [:shards, :aws], <<Bitwise.bxor(b0, 0xFF), rest0::binary>>)
    assert {:ok, healed} = Smalt.Raid.repair(one_bad)
    assert healed.shards.aws == stripe.shards.aws

    <<b1, rest1::binary>> = one_bad.shards.oci
    two_bad = put_in(one_bad, [:shards, :oci], <<Bitwise.bxor(b1, 0xFF), rest1::binary>>)
    assert {:error, :checksum_mismatch} = Smalt.Raid.repair(two_bad)

    # Atomic put_if & delete_if + exception-safe predicate
    assert {:ok, _} =
             Smalt.Raid.put_if(pid, "cas/k", "v1", fn
               :not_found -> :ok
               {:ok, _} -> {:error, :already_exists}
             end)

    assert {:error, :already_exists} =
             Smalt.Raid.put_if(pid, "cas/k", "v2", fn
               :not_found -> :ok
               {:ok, _} -> {:error, :already_exists}
             end)

    assert {:error, {:predicate_failed, "boom"}} =
             Smalt.Raid.put_if(pid, "cas/k", "v3", fn _ -> raise "boom" end)

    assert Process.alive?(pid)
    assert {:ok, "v1"} = Smalt.Raid.get(pid, "cas/k")

    assert :ok =
             Smalt.Raid.delete_if(pid, "cas/k", fn
               {:ok, "v1"} -> :ok
               _ -> {:error, :mismatch}
             end)

    assert {:error, :not_found} = Smalt.Raid.get(pid, "cas/k")
  end
end
