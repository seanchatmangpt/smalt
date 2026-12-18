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

  defp assert_error({:error, %{status: status, reason: reason, message: msg} = err}, exp_status, exp_reason, label) do
    assert!(status == exp_status, "#{label}: expected status #{exp_status}, got #{inspect(err)}")
    assert!(reason == exp_reason, "#{label}: expected reason #{exp_reason}, got #{inspect(err)}")
    assert!(is_binary(msg) and msg != "", "#{label}: expected non-empty binary message, got #{inspect(err)}")
    :ok
  end

  defp assert_error(other, exp_status, exp_reason, label) do
    raise("ASSERTION FAILED: #{label}: expected #{exp_status}/#{exp_reason} error, got #{inspect(other)}")
  end

  defp assert_403(res, label), do: assert_error(res, 403, "forbidden", label)
  defp assert_404(res, label), do: assert_error(res, 404, "notFound", label)
  defp assert_400(res, label), do: assert_error(res, 400, "invalid", label)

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
    t_ret1_offset_iso = "2027-01-01T02:00:00+02:00"
    t_ret2_iso = "2028-01-01T00:00:00Z"
    t_ret_short_iso = "2026-12-01T00:00:00Z"
    t_after_ret1 = ~U[2027-06-01 00:00:00Z]
    t_after_ret1_iso = DateTime.to_iso8601(t_after_ret1)

    failures = []

    st = Storage.new()
    {:ok, st, _b} = Storage.create_bucket(st, bucket, %{"location" => "US"})
    {:ok, st, _s1} = Storage.put_object(st, bucket, "src-a", "alpha-")
    {:ok, st, _s2} = Storage.put_object(st, bucket, "src-b", "beta")

    # 1. temporary_hold rejects overwrite, delete, compose-dest (403); non-boolean rejected (400)
    res1 =
      run_step("temporary_hold blocks overwrite/delete/compose-dest (403) + rejects non-bool (400)", fn ->
        {:ok, st1, _} = Storage.put_object(st, bucket, "obj-temp", "v1")
        {:ok, st1, obj} = Storage.set_object_hold(st1, bucket, "obj-temp", %{temporary_hold: true})
        assert!(obj.temporary_hold == true, "temporary_hold not set")
        assert!(obj.event_based_hold == false, "event_based_hold unexpectedly mutated")

        assert_403(Storage.put_object(st1, bucket, "obj-temp", "v2"), "overwrite under temp hold")
        assert_403(
          Storage.put_object(st1, bucket, "obj-temp", "v2", %{"temporaryHold" => false}),
          "overwrite trying to clear temp hold"
        )
        assert_403(Storage.delete_object(st1, bucket, "obj-temp"), "delete under temp hold")
        assert_403(
          Storage.compose(st1, bucket, "obj-temp", [%{"name" => "src-a"}, %{"name" => "src-b"}]),
          "compose-dest under temp hold"
        )

        # Non-boolean hold flags must fail closed with 400 (cannot bypass == true check)
        assert_400(
          Storage.set_object_hold(st1, bucket, "obj-temp", %{temporary_hold: "true"}),
          "non-boolean temporary_hold string"
        )
        assert_400(
          Storage.set_object_hold(st1, bucket, "obj-temp", %{event_based_hold: nil}),
          "non-boolean event_based_hold nil"
        )

        # Release hold allows delete and object is actually removed (404)
        {:ok, st1, rel} = Storage.set_object_hold(st1, bucket, "obj-temp", %{temporary_hold: false})
        assert!(rel.temporary_hold == false, "temporary_hold not released")
        {:ok, st1_after} = Storage.delete_object(st1, bucket, "obj-temp")
        assert_404(Storage.get_object(st1_after, bucket, "obj-temp"), "deleted object should be 404")
      end)

    failures = if match?({:fail, _, _}, res1), do: [res1 | failures], else: failures

    # 1b. set_object_hold rejects non-map opts and unknown keys (400, no crash, no silent pass)
    res1b =
      run_step("set_object_hold rejects non-map opts and unknown keys (400)", fn ->
        {:ok, st1b, _} = Storage.put_object(st, bucket, "obj-hold-opts", "v1")

        for bad_opts <- [nil, [], [temporary_hold: true], "true", 123] do
          assert_400(
            Storage.set_object_hold(st1b, bucket, "obj-hold-opts", bad_opts),
            "non-map hold opts #{inspect(bad_opts)}"
          )
        end

        for bad_map <- [
              %{"temporaryHold" => true},
              %{"eventBasedHold" => true},
              %{temp_hold: true},
              %{foo: true},
              %{temporary_hold: true, extra: false}
            ] do
          assert_400(
            Storage.set_object_hold(st1b, bucket, "obj-hold-opts", bad_map),
            "unknown key(s) in hold opts #{inspect(bad_map)}"
          )
        end
      end)

    failures = if match?({:fail, _, _}, res1b), do: [res1b | failures], else: failures

    # 2. event_based_hold sticky on overwrite, independent of temporary_hold, blocks overwrite/delete/compose
    res2 =
      run_step("event_based_hold sticky + independent + blocks overwrite/delete/compose-dest (403)", fn ->
        {:ok, st2, o0} = Storage.put_object(st, bucket, "obj-event", "v1", %{"eventBasedHold" => true})
        assert!(o0.event_based_hold == true, "event_based_hold not set via put_object meta")
        assert!(o0.temporary_hold == false, "temporary_hold unexpectedly true")

        assert_403(Storage.put_object(st2, bucket, "obj-event", "v2"), "overwrite under event hold")
        assert_403(
          Storage.put_object(st2, bucket, "obj-event", "v2", %{"eventBasedHold" => false}),
          "overwrite trying to clear sticky event_based_hold"
        )
        assert_403(Storage.delete_object(st2, bucket, "obj-event"), "delete under event hold")
        assert_403(
          Storage.compose(st2, bucket, "obj-event", [%{"name" => "src-a"}, %{"name" => "src-b"}]),
          "compose-dest under event hold"
        )

        # Releasing temporary_hold while both are set must NOT release event_based_hold
        {:ok, st2_both, both} = Storage.set_object_hold(st2, bucket, "obj-event", %{temporary_hold: true})
        assert!(both.temporary_hold == true and both.event_based_hold == true, "both holds should be active")
        {:ok, st2_only_ev, only_ev} = Storage.set_object_hold(st2_both, bucket, "obj-event", %{temporary_hold: false})
        assert!(only_ev.temporary_hold == false and only_ev.event_based_hold == true, "event_based_hold must remain active")
        assert_403(Storage.delete_object(st2_only_ev, bucket, "obj-event"), "delete still blocked by event_based_hold")

        # Release hold allows compose into dest and preserves shape
        {:ok, st2_rel, _} = Storage.set_object_hold(st2_only_ev, bucket, "obj-event", %{event_based_hold: false})
        {:ok, _st2, composed} = Storage.compose(st2_rel, bucket, "obj-event", [%{"name" => "src-a"}, %{"name" => "src-b"}])
        assert!(composed.data == "alpha-beta", "composed payload mismatch")
        assert!(composed.bucket == bucket, "composed bucket mismatch")
        assert!(composed.name == "obj-event", "composed name mismatch")
        assert!(composed.event_based_hold == false, "composed event_based_hold mismatch")
      end)

    failures = if match?({:fail, _, _}, res2), do: [res2 | failures], else: failures

    # 3. set_object_retention ISO8601 extend (:ok), shorten (403), corrupt (403), non-binary (403)
    res3 =
      run_step("set_object_retention extend (:ok), shorten (403), corrupt (403), non-binary (403)", fn ->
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
          "corrupt retention string"
        )
        assert_403(
          Storage.set_object_retention(st3, bucket, "obj-ret", 12345),
          "non-binary integer retention (no FunctionClauseError)"
        )
        assert_403(
          Storage.set_object_retention(st3, bucket, "obj-ret", t_ret1),
          "non-binary DateTime retention (no FunctionClauseError)"
        )
        assert_403(
          Storage.put_object(st3, bucket, "obj-ret", "v2", %{"retentionExpirationTime" => "not-an-iso8601"}, %{"now" => t_after_ret1}),
          "corrupt retention via put_object meta"
        )
        assert_403(
          Storage.put_object(st3, bucket, "obj-ret", "v2", %{"retentionExpirationTime" => 12345}, %{"now" => t_after_ret1}),
          "integer retention via put_object meta"
        )
        assert_403(
          Storage.put_object(st3, bucket, "obj-ret", "v2", %{"retentionExpirationTime" => t_ret_short_iso}, %{"now" => t_after_ret1}),
          "shorten retention via put_object meta after expiry"
        )
      end)

    failures = if match?({:fail, _, _}, res3), do: [res3 | failures], else: failures

    # 3b. corrupted retention_expiration already stored on object blocks delete, overwrite, compose, and update
    res3b =
      run_step("corrupted stored retention_expiration blocks delete/overwrite/compose/update (403)", fn ->
        {:ok, st_c, _} = Storage.put_object(st, bucket, "obj-corrupt", "v1")
        st_c = put_in(st_c.objects[{bucket, "obj-corrupt"}].retention_expiration, "CORRUPT-TIMESTAMP")

        assert_403(Storage.delete_object(st_c, bucket, "obj-corrupt"), "delete with corrupt stored retention")
        assert_403(Storage.put_object(st_c, bucket, "obj-corrupt", "v2"), "overwrite with corrupt stored retention")
        assert_403(
          Storage.compose(st_c, bucket, "obj-corrupt", [%{"name" => "src-a"}, %{"name" => "src-b"}]),
          "compose-dest with corrupt stored retention"
        )
        assert_403(
          Storage.set_object_retention(st_c, bucket, "obj-corrupt", t_ret2_iso),
          "set_object_retention with corrupt stored retention"
        )
        assert_403(
          Storage.set_object_retention(st_c, bucket, "obj-corrupt", nil),
          "clear corrupt stored retention"
        )
      end)

    failures = if match?({:fail, _, _}, res3b), do: [res3b | failures], else: failures

    # 4. clear retention via set_object_retention/4, put_object/6, compose/6 -> 403
    res4 =
      run_step("clear retention (nil) returns 403 on set_object_retention/put_object/compose", fn ->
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
        assert_403(
          Storage.compose(st4, bucket, "obj-ret-clear", [%{"name" => "src-a"}], %{"retentionExpirationTime" => nil}, %{"now" => t_after_ret1}),
          "clear retention via compose meta"
        )
      end)

    failures = if match?({:fail, _, _}, res4), do: [res4 | failures], else: failures

    # 5. %DateTime{} and ISO8601 binary pre["now"] clock paths + boundary + retention preservation
    res5 =
      run_step("pre[\"now\"] %DateTime{}, ISO8601, offset, boundary, and retention preservation", fn ->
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

        # Exact boundary equality (with non-Z offset equal to t_ret1) -> :ok
        {:ok, _} = Storage.delete_object(st5, bucket, "obj-clock", %{"now" => t_ret1_offset_iso})

        # %DateTime{} after retention -> :ok
        {:ok, _} = Storage.delete_object(st5, bucket, "obj-clock", %{"now" => t_after_ret1})

        # ISO8601 binary after retention -> :ok, and retention_expiration MUST be preserved
        {:ok, _st5b, ov} = Storage.put_object(st5, bucket, "obj-clock", "v2", %{}, %{"now" => t_after_ret1_iso})
        assert!(ov.data == "v2", "overwrite data mismatch")
        assert!(ov.retention_expiration == t_ret1_iso, "retention_expiration must be preserved across overwrite")

        # Compose after retention -> :ok
        {:ok, _st5c, cmp} = Storage.compose(st5, bucket, "obj-clock", [%{"name" => "src-a"}, %{"name" => "src-b"}], %{}, %{"now" => t_after_ret1_iso})
        assert!(cmp.data == "alpha-beta", "post-retention compose data mismatch")
        assert!(cmp.retention_expiration == t_ret1_iso, "retention_expiration must be preserved across compose")
      end)

    failures = if match?({:fail, _, _}, res5), do: [res5 | failures], else: failures

    # 6. Invalid pre["now"] fails closed (403) across delete, put_object, and compose
    res6 =
      run_step("invalid pre[\"now\"] fails closed (403) on delete/overwrite/compose", fn ->
        {:ok, st6, _} = Storage.put_object(st, bucket, "obj-bad-clock", "v1")
        {:ok, st6, _} = Storage.set_object_retention(st6, bucket, "obj-bad-clock", t_ret1_iso)

        for bad_now <- ["not-a-clock", 12345] do
          assert_403(
            Storage.delete_object(st6, bucket, "obj-bad-clock", %{"now" => bad_now}),
            "corrupt now #{inspect(bad_now)} on delete"
          )
          assert_403(
            Storage.put_object(st6, bucket, "obj-bad-clock", "v2", %{}, %{"now" => bad_now}),
            "corrupt now #{inspect(bad_now)} on overwrite"
          )
          assert_403(
            Storage.compose(st6, bucket, "obj-bad-clock", [%{"name" => "src-a"}], %{}, %{"now" => bad_now}),
            "corrupt now #{inspect(bad_now)} on compose"
          )
        end
      end)

    failures = if match?({:fail, _, _}, res6), do: [res6 | failures], else: failures

    # 6b. compose validates dest/sources (400), blocks held self-dest (403), preserves held source
    res6b =
      run_step("compose rejects empty dest/invalid sources (400) + blocks held self-dest (403) + preserves held source", fn ->
        {:ok, st_c, _} = Storage.set_object_hold(st, bucket, "src-a", %{temporary_hold: true})

        assert_400(
          Storage.compose(st_c, bucket, "", [%{"name" => "src-a"}]),
          "compose with empty destination"
        )
        assert_400(
          Storage.compose(st_c, bucket, "dest-bad", nil),
          "compose with non-list sources"
        )
        assert_400(
          Storage.compose(st_c, bucket, "dest-bad", ["src-a"]),
          "compose with non-map source entry"
        )
        assert_403(
          Storage.compose(st_c, bucket, "src-a", [%{"name" => "src-a"}, %{"name" => "src-b"}]),
          "compose self-dest under temporary_hold"
        )

        {:ok, st_c2, composed} = Storage.compose(st_c, bucket, "dest-from-held", [%{"name" => "src-a"}, %{"name" => "src-b"}])
        assert!(composed.data == "alpha-beta", "composed data mismatch")
        {:ok, src_after} = Storage.get_object(st_c2, bucket, "src-a")
        assert!(src_after.temporary_hold == true, "held source must remain held after compose")
      end)

    failures = if match?({:fail, _, _}, res6b), do: [res6b | failures], else: failures

    failures
  end

  def benchmark(batches \\ 20, batch_size \\ 500) do
    bucket = "armstrong-bench-bucket"
    obj_name = "bench-obj"
    t_now_dt = ~U[2026-06-01 00:00:00Z]
    t_now_iso = DateTime.to_iso8601(t_now_dt)
    t_ret1 = "2027-01-01T00:00:00Z"
    t_ret2 = "2028-01-01T00:00:00Z"
    sources = [%{"name" => "part-1"}, %{"name" => "part-2"}]

    st0 = Storage.new()
    {:ok, st0, _} = Storage.create_bucket(st0, bucket)
    {:ok, st0, _} = Storage.put_object(st0, bucket, "part-1", "header:")
    {:ok, st0, _} = Storage.put_object(st0, bucket, "part-2", "payload")

    # Warmup
    Enum.each(1..200, fn i ->
      now = if(rem(i, 2) == 0, do: t_now_dt, else: t_now_iso)
      cycle(st0, bucket, obj_name, sources, now, t_ret1, t_ret2)
    end)

    t_start = System.monotonic_time(:microsecond)

    batch_samples =
      for _b <- 1..batches do
        b0 = System.monotonic_time(:microsecond)

        Enum.each(1..batch_size, fn i ->
          now = if(rem(i, 2) == 0, do: t_now_dt, else: t_now_iso)
          cycle(st0, bucket, obj_name, sources, now, t_ret1, t_ret2)
        end)

        System.monotonic_time(:microsecond) - b0
      end

    t_total_us = System.monotonic_time(:microsecond) - t_start
    sorted = Enum.sort(batch_samples)
    iterations = batches * batch_size
    ops_per_cycle = 9
    total_ops = iterations * ops_per_cycle
    cycles_per_sec = iterations / (t_total_us / 1_000_000.0)
    ops_per_sec = total_ops / (t_total_us / 1_000_000.0)
    cycle_us_mean = t_total_us / iterations

    IO.puts("")
    IO.puts("=== Throughput Benchmark (state_model=fresh_immutable_2_objects, batches=#{batches}, batch_size=#{batch_size}, iterations=#{iterations}, ops/iter=#{ops_per_cycle}, total_ops=#{total_ops}) ===")
    IO.puts("total_time_ms: #{Float.round(t_total_us / 1000.0, 2)}")
    IO.puts("cycles_per_sec: #{Float.round(cycles_per_sec, 1)}")
    IO.puts("ops_per_sec: #{Float.round(ops_per_sec, 1)}")
    IO.puts("cycle_us_mean: #{Float.round(cycle_us_mean, 3)}")
    IO.puts("batch_latency_us_p50: #{percentile(sorted, 50)}")
    IO.puts("batch_latency_us_p95: #{percentile(sorted, 95)}")
    IO.puts("batch_latency_us_p99: #{percentile(sorted, 99)}")
    IO.puts("batch_latency_us_min: #{List.first(sorted)}")
    IO.puts("batch_latency_us_max: #{List.last(sorted)}")
  end

  defp cycle(st, bucket, name, sources, now, t_ret1, t_ret2) do
    {:ok, st, %{data: "seed"}} = Storage.put_object(st, bucket, name, "seed")
    {:ok, st, %{temporary_hold: true}} = Storage.set_object_hold(st, bucket, name, %{temporary_hold: true})
    {:error, %{status: 403, reason: "forbidden"}} = Storage.delete_object(st, bucket, name)
    {:ok, st, %{temporary_hold: false, event_based_hold: true}} = Storage.set_object_hold(st, bucket, name, %{temporary_hold: false, event_based_hold: true})
    {:error, %{status: 403, reason: "forbidden"}} = Storage.compose(st, bucket, name, sources)
    {:ok, st, %{event_based_hold: false}} = Storage.set_object_hold(st, bucket, name, %{event_based_hold: false})
    {:ok, st, %{retention_expiration: ^t_ret1}} = Storage.set_object_retention(st, bucket, name, t_ret1)
    {:ok, st, %{retention_expiration: ^t_ret2}} = Storage.set_object_retention(st, bucket, name, t_ret2)
    {:error, %{status: 403, reason: "forbidden"}} = Storage.put_object(st, bucket, name, "x", %{}, %{"now" => now})
  end
end

failures = GcpStorageWormBench.verify_jtbd()
GcpStorageWormBench.benchmark(20, 500)

if failures != [] do
  IO.puts("")
  IO.puts("VERIFICATION FAILED: #{length(failures)} failure(s)")
  System.halt(1)
end

IO.puts("")
IO.puts("VERIFICATION PASSED")
