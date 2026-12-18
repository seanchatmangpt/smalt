# Self-contained Enterprise GCS WORM + Compose + Retention JTBD benchmark.
# Usage: elixir bench/jtbd/gcp_storage_worm_bench.exs

storage_path = Path.expand("../../lib/smalt/gcp/storage.ex", __DIR__)
compiled = Code.compile_file(storage_path)

unless Enum.any?(compiled, fn {mod, _bin} -> mod == Smalt.GCP.Storage end) do
  raise "Expected Smalt.GCP.Storage to be compiled from #{storage_path}"
end

defmodule GcpStorageWormBench do
  alias Smalt.GCP.Storage

  defp assert!(true, _msg), do: :ok
  defp assert!(false, msg), do: raise("ASSERTION FAILED: #{msg}")

  defp assert_403({:error, %{status: 403} = err}, label) do
    assert!(err.reason == "forbidden", "#{label}: expected reason forbidden, got #{inspect(err)}")
    :ok
  end

  defp assert_403(other, label) do
    raise("ASSERTION FAILED: #{label}: expected 403 error, got #{inspect(other)}")
  end

  defp percentile(sorted, p) do
    n = length(sorted)
    idx = max(0, min(n - 1, round(Float.ceil(p / 100.0 * n)) - 1))
    Enum.at(sorted, idx)
  end

  defp run_step(label, fun) do
    try do
      fun.()
      IO.puts("[PASS] #{label}")
    rescue
      e ->
        IO.puts("[FAIL] #{label}: #{Exception.message(e)}")
        {:fail, label, Exception.message(e)}
    end
  end

  def verify_jtbd do
    bucket = "armstrong-worm-bucket"
    t0 = ~U[2026-06-01 00:00:00Z]
    t0_iso = DateTime.to_iso8601(t0)
    t_ret1 = ~U[2027-01-01 00:00:00Z]
    t_ret1_iso = DateTime.to_iso8601(t_ret1)
    t_ret2_iso = "2028-01-01T00:00:00Z"
    t_ret_short_iso = "2026-12-01T00:00:00Z"
    t_after_ret1 = ~U[2027-06-01 00:00:00Z]
    t_after_ret1_iso = DateTime.to_iso8601(t_after_ret1)

    failures = []

    st = Storage.new()
    {:ok, st, _b} = Storage.create_bucket(st, bucket, %{"location" => "US"})
    {:ok, st, _s1} = Storage.put_object(st, bucket, "src-a", "alpha-")
    {:ok, st, _s2} = Storage.put_object(st, bucket, "src-b", "beta")

    # 1. temporary_hold rejects overwrite, delete, compose-dest (403)
    res1 =
      run_step("temporary_hold blocks overwrite/delete/compose-dest (403)", fn ->
        {:ok, st1, _} = Storage.put_object(st, bucket, "obj-temp", "v1")
        {:ok, st1, obj} = Storage.set_object_hold(st1, bucket, "obj-temp", %{temporary_hold: true})
        assert!(obj.temporary_hold == true, "temporary_hold not set")

        assert_403(Storage.put_object(st1, bucket, "obj-temp", "v2"), "overwrite under temp hold")
        assert_403(Storage.delete_object(st1, bucket, "obj-temp"), "delete under temp hold")

        assert_403(
          Storage.compose(st1, bucket, "obj-temp", [%{"name" => "src-a"}, %{"name" => "src-b"}]),
          "compose-dest under temp hold"
        )

        # Release hold allows delete
        {:ok, st1, _} = Storage.set_object_hold(st1, bucket, "obj-temp", %{temporary_hold: false})
        {:ok, _st1} = Storage.delete_object(st1, bucket, "obj-temp")
      end)

    failures = if match?({:fail, _, _}, res1), do: [res1 | failures], else: failures

    # 2. event_based_hold rejects overwrite, delete, compose-dest (403)
    res2 =
      run_step("event_based_hold blocks overwrite/delete/compose-dest (403)", fn ->
        {:ok, st2, _} = Storage.put_object(st, bucket, "obj-event", "v1")
        {:ok, st2, obj} = Storage.set_object_hold(st2, bucket, "obj-event", %{event_based_hold: true})
        assert!(obj.event_based_hold == true, "event_based_hold not set")

        assert_403(Storage.put_object(st2, bucket, "obj-event", "v2"), "overwrite under event hold")
        assert_403(Storage.delete_object(st2, bucket, "obj-event"), "delete under event hold")

        assert_403(
          Storage.compose(st2, bucket, "obj-event", [%{"name" => "src-a"}, %{"name" => "src-b"}]),
          "compose-dest under event hold"
        )

        # Release hold allows compose into dest
        {:ok, st2, _} = Storage.set_object_hold(st2, bucket, "obj-event", %{event_based_hold: false})
        {:ok, _st2, composed} = Storage.compose(st2, bucket, "obj-event", [%{"name" => "src-a"}, %{"name" => "src-b"}])
        assert!(composed.data == "alpha-beta", "composed payload mismatch")
      end)

    failures = if match?({:fail, _, _}, res2), do: [res2 | failures], else: failures

    # 3. set_object_retention ISO8601 extend (:ok), shorten (403), corrupt (403), clear (403)
    res3 =
      run_step("set_object_retention extend (:ok), shorten (403), corrupt (403)", fn ->
        {:ok, st3, _} = Storage.put_object(st, bucket, "obj-ret", "v1")
        {:ok, st3, o1} = Storage.set_object_retention(st3, bucket, "obj-ret", t_ret1_iso)
        assert!(o1.retention_expiration == t_ret1_iso, "initial retention mismatch")

        {:ok, st3, o2} = Storage.set_object_retention(st3, bucket, "obj-ret", t_ret2_iso)
        assert!(o2.retention_expiration == t_ret2_iso, "extended retention mismatch")

        assert_403(
          Storage.set_object_retention(st3, bucket, "obj-ret", t_ret_short_iso),
          "shorten retention"
        )

        assert_403(
          Storage.set_object_retention(st3, bucket, "obj-ret", "not-an-iso8601"),
          "corrupt retention"
        )
      end)

    failures = if match?({:fail, _, _}, res3), do: [res3 | failures], else: failures

    # 4. clear retention via set_object_retention(st, bucket, name, nil) -> 403
    res4 =
      run_step("set_object_retention clear (nil) returns 403", fn ->
        {:ok, st4, _} = Storage.put_object(st, bucket, "obj-ret-clear", "v1")
        {:ok, st4, _} = Storage.set_object_retention(st4, bucket, "obj-ret-clear", t_ret1_iso)

        assert_403(
          Storage.set_object_retention(st4, bucket, "obj-ret-clear", nil),
          "clear retention via set_object_retention/4"
        )

        assert_403(
          Storage.put_object(st4, bucket, "obj-ret-clear", "v2", %{"retentionExpirationTime" => nil}, %{"now" => t_after_ret1}),
          "clear retention via put_object meta"
        )
      end)

    failures = if match?({:fail, _, _}, res4), do: [res4 | failures], else: failures

    # 5. %DateTime{} and ISO8601 binary pre["now"] clock paths
    res5 =
      run_step("pre[\"now\"] %DateTime{} and ISO8601 binary clock paths", fn ->
        {:ok, st5, _} = Storage.put_object(st, bucket, "obj-clock", "v1")
        {:ok, st5, _} = Storage.set_object_retention(st5, bucket, "obj-clock", t_ret1_iso)

        # %DateTime{} before retention -> 403
        assert_403(
          Storage.put_object(st5, bucket, "obj-clock", "v2", %{}, %{"now" => t0}),
          "DateTime now before retention blocks overwrite"
        )
        assert_403(
          Storage.delete_object(st5, bucket, "obj-clock", %{"now" => t0}),
          "DateTime now before retention blocks delete"
        )
        assert_403(
          Storage.compose(st5, bucket, "obj-clock", [%{"name" => "src-a"}], %{}, %{"now" => t0}),
          "DateTime now before retention blocks compose-dest"
        )

        # ISO8601 binary before retention -> 403
        assert_403(
          Storage.put_object(st5, bucket, "obj-clock", "v2", %{}, %{"now" => t0_iso}),
          "ISO8601 now before retention blocks overwrite"
        )
        assert_403(
          Storage.delete_object(st5, bucket, "obj-clock", %{"now" => t0_iso}),
          "ISO8601 now before retention blocks delete"
        )
        assert_403(
          Storage.compose(st5, bucket, "obj-clock", [%{"name" => "src-a"}], %{}, %{"now" => t0_iso}),
          "ISO8601 now before retention blocks compose-dest"
        )

        # %DateTime{} after retention -> :ok
        {:ok, _} = Storage.delete_object(st5, bucket, "obj-clock", %{"now" => t_after_ret1})

        # ISO8601 binary after retention -> :ok
        {:ok, _st5b, _} = Storage.put_object(st5, bucket, "obj-clock", "v2", %{}, %{"now" => t_after_ret1_iso})
      end)

    failures = if match?({:fail, _, _}, res5), do: [res5 | failures], else: failures

    # 6. Invalid pre["now"] fails closed (403)
    res6 =
      run_step("invalid pre[\"now\"] fails closed (403)", fn ->
        {:ok, st6, _} = Storage.put_object(st, bucket, "obj-bad-clock", "v1")
        {:ok, st6, _} = Storage.set_object_retention(st6, bucket, "obj-bad-clock", t_ret1_iso)

        assert_403(
          Storage.delete_object(st6, bucket, "obj-bad-clock", %{"now" => "not-a-clock"}),
          "corrupt ISO8601 now"
        )
      end)

    failures = if match?({:fail, _, _}, res6), do: [res6 | failures], else: failures

    failures
  end

  def benchmark(iterations \\ 2_000) do
    bucket = "armstrong-bench-bucket"
    t_now_dt = ~U[2026-06-01 00:00:00Z]
    t_now_iso = DateTime.to_iso8601(t_now_dt)
    t_ret1 = "2027-01-01T00:00:00Z"
    t_ret2 = "2028-01-01T00:00:00Z"

    st0 = Storage.new()
    {:ok, st0, _} = Storage.create_bucket(st0, bucket)
    {:ok, st0, _} = Storage.put_object(st0, bucket, "part-1", "header:")
    {:ok, st0, _} = Storage.put_object(st0, bucket, "part-2", "payload")

    # Warmup
    for i <- 1..100 do
      cycle(st0, bucket, "warm-#{i}", t_now_dt, t_now_iso, t_ret1, t_ret2)
    end

    t_start = System.monotonic_time(:microsecond)

    samples =
      for i <- 1..iterations do
        s0 = System.monotonic_time(:microsecond)
        cycle(st0, bucket, "obj-#{i}", t_now_dt, t_now_iso, t_ret1, t_ret2)
        System.monotonic_time(:microsecond) - s0
      end

    t_total_us = System.monotonic_time(:microsecond) - t_start
    sorted = Enum.sort(samples)
    ops_per_cycle = 9
    total_ops = iterations * ops_per_cycle
    cycles_per_sec = iterations / (t_total_us / 1_000_000.0)
    ops_per_sec = total_ops / (t_total_us / 1_000_000.0)

    IO.puts("")
    IO.puts("=== Throughput Benchmark (iterations=#{iterations}, ops/iter=#{ops_per_cycle}, total_ops=#{total_ops}) ===")
    IO.puts("total_time_ms: #{Float.round(t_total_us / 1000.0, 2)}")
    IO.puts("cycles_per_sec: #{Float.round(cycles_per_sec, 1)}")
    IO.puts("ops_per_sec: #{Float.round(ops_per_sec, 1)}")
    IO.puts("latency_us_p50: #{percentile(sorted, 50)}")
    IO.puts("latency_us_p95: #{percentile(sorted, 95)}")
    IO.puts("latency_us_p99: #{percentile(sorted, 99)}")
    IO.puts("latency_us_min: #{List.first(sorted)}")
    IO.puts("latency_us_max: #{List.last(sorted)}")
  end

  defp cycle(st, bucket, name, t_now_dt, t_now_iso, t_ret1, t_ret2) do
    {:ok, st, _} = Storage.put_object(st, bucket, name, "seed")
    {:ok, st, _} = Storage.set_object_hold(st, bucket, name, %{temporary_hold: true})
    {:error, %{status: 403}} = Storage.delete_object(st, bucket, name)
    {:ok, st, _} = Storage.set_object_hold(st, bucket, name, %{temporary_hold: false, event_based_hold: true})
    {:error, %{status: 403}} = Storage.compose(st, bucket, name, [%{"name" => "part-1"}, %{"name" => "part-2"}])
    {:ok, st, _} = Storage.set_object_hold(st, bucket, name, %{event_based_hold: false})
    {:ok, st, _} = Storage.set_object_retention(st, bucket, name, t_ret1)
    {:ok, st, _} = Storage.set_object_retention(st, bucket, name, t_ret2)
    {:error, %{status: 403}} = Storage.put_object(st, bucket, name, "x", %{}, %{"now" => if(rem(:erlang.unique_integer([:positive]), 2) == 0, do: t_now_dt, else: t_now_iso)})
  end
end

failures = GcpStorageWormBench.verify_jtbd()
GcpStorageWormBench.benchmark(2_000)

if failures != [] do
  IO.puts("")
  IO.puts("VERIFICATION FAILED: #{length(failures)} failure(s)")
  System.halt(1)
end

IO.puts("")
IO.puts("VERIFICATION PASSED")
