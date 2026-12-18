# Self-contained benchmark: Enterprise S3 WORM Legal-Hold + Multipart JTBD
# Compiles lib/smalt/aws/s3.ex directly without Mix.

s3_path = Path.expand("../../lib/smalt/aws/s3.ex", __DIR__)
Code.compile_file(s3_path)

alias Smalt.AWS.S3
alias Smalt.AWS.S3.Server

defmodule BenchHelper do
  def assert!(true, counter), do: :counters.add(counter, 1, 1)

  def assert!(false, _counter) do
    raise "Assertion failed!"
  end

  def assert_eq!(actual, expected, counter, msg \\ "") do
    if actual == expected do
      :counters.add(counter, 1, 1)
    else
      raise "Assertion failed #{msg}: expected #{inspect(expected)}, got #{inspect(actual)}"
    end
  end

  def assert_err_status!(result, status, code, counter, msg \\ "") do
    case result do
      {:error, %{status: ^status, code: ^code}} ->
        :counters.add(counter, 1, 1)

      other ->
        raise "Assertion failed #{msg}: expected {:error, %{status: #{status}, code: #{inspect(code)}}}, got #{inspect(other)}"
    end
  end

  def percentile([], _p), do: 0.0

  def percentile(sorted, p) do
    n = length(sorted)
    idx = trunc(Float.ceil(p / 100.0 * n)) - 1
    idx = max(0, min(idx, n - 1))
    Enum.at(sorted, idx) * 1.0
  end

  def stats(samples_us, total_ops, elapsed_us) do
    sorted = Enum.sort(samples_us)
    ops_sec = if elapsed_us > 0, do: total_ops / (elapsed_us / 1_000_000.0), else: 0.0

    %{
      ops: total_ops,
      elapsed_ms: Float.round(elapsed_us / 1_000.0, 2),
      ops_per_sec: Float.round(ops_sec, 1),
      p50_us: Float.round(percentile(sorted, 50), 2),
      p95_us: Float.round(percentile(sorted, 95), 2),
      p99_us: Float.round(percentile(sorted, 99), 2)
    }
  end

  def print_stats(label, s) do
    IO.puts(
      "  #{String.pad_trailing(label, 42)} " <>
        "ops=#{String.pad_leading(Integer.to_string(s.ops), 6)}  " <>
        "elapsed=#{String.pad_leading(:erlang.float_to_binary(s.elapsed_ms, decimals: 2), 8)} ms  " <>
        "ops/s=#{String.pad_leading(:erlang.float_to_binary(s.ops_per_sec, decimals: 1), 10)}  " <>
        "p50=#{String.pad_leading(:erlang.float_to_binary(s.p50_us, decimals: 2), 7)} µs  " <>
        "p95=#{String.pad_leading(:erlang.float_to_binary(s.p95_us, decimals: 2), 7)} µs  " <>
        "p99=#{String.pad_leading(:erlang.float_to_binary(s.p99_us, decimals: 2), 7)} µs"
    )
  end
end

assertions = :counters.new(1, [:atomics])

base_now = ~U[2026-12-18 00:00:00Z]
ret_t1 = DateTime.add(base_now, 3600, :second)
ret_t2 = DateTime.add(base_now, 7200, :second)
ret_short = DateTime.add(base_now, 1800, :second)
ret_past = DateTime.add(base_now, -60, :second)

IO.puts("=== Smalt.AWS.S3 Enterprise WORM Legal-Hold + Multipart JTBD Benchmark ===")
IO.puts("Elixir #{System.version()} / OTP #{System.otp_release()}")
IO.puts("Schedulers: #{System.schedulers_online()}")
IO.puts("")

# ---------------------------------------------------------------------------
# 1. Pure functional WORM Legal-Hold + Multipart JTBD lifecycle benchmark
# ---------------------------------------------------------------------------
iterations_pure = 500
payload_v1 = :binary.copy("A", 1024)
payload_v2 = :binary.copy("B", 1024)
part1_body = :binary.copy("P", 512)
part2_body = :binary.copy("Q", 256)

# Warmup
for _ <- 1..10 do
  st = S3.new()
  {:ok, st} = S3.create_bucket(st, "worm-warmup")
  {:ok, st, _} = S3.put_object(st, "worm-warmup", "k", payload_v1, %{now: base_now})
  {:ok, st, _} = S3.put_object_legal_hold(st, "worm-warmup", "k", :ON)
  {:ok, st, _} = S3.put_object_legal_hold(st, "worm-warmup", "k", :OFF)
  {:ok, _st} = S3.delete_object(st, "worm-warmup", "k", %{now: base_now})
end

pure_start = System.monotonic_time(:microsecond)

pure_samples =
  Enum.map(1..iterations_pure, fn i ->
    t0 = System.monotonic_time(:microsecond)
    b = "worm-bkt-#{i}"
    k = "ledger/doc-#{i}.bin"

    # create_bucket -> put_object -> legal_hold(:ON)
    st = S3.new()
    {:ok, st} = S3.create_bucket(st, b)
    {:ok, st, o1} = S3.put_object(st, b, k, payload_v1, %{now: base_now, content_type: "application/octet-stream"})
    BenchHelper.assert_eq!(o1.legal_hold, false, assertions, "initial legal_hold")

    {:ok, st, o2} = S3.put_object_legal_hold(st, b, k, :ON)
    BenchHelper.assert_eq!(o2.legal_hold, true, assertions, "legal_hold ON")

    # Reject overwrite & delete under legal hold (403)
    BenchHelper.assert_err_status!(
      S3.put_object(st, b, k, payload_v2, %{now: base_now}),
      403,
      "AccessDenied",
      assertions,
      "overwrite rejected under legal hold"
    )

    BenchHelper.assert_err_status!(
      S3.delete_object(st, b, k, %{now: base_now}),
      403,
      "AccessDenied",
      assertions,
      "delete rejected under legal hold"
    )

    # Multipart upload targeting same key -> reject complete_multipart (403)
    {:ok, st, upl_id} = S3.create_multipart(st, b, k, %{content_type: "application/octet-stream"})
    {:ok, st, e1} = S3.upload_part(st, upl_id, 1, part1_body)
    {:ok, st, e2} = S3.upload_part(st, upl_id, 2, part2_body)

    BenchHelper.assert_err_status!(
      S3.complete_multipart(st, upl_id, [{1, e1}, {2, e2}], %{min_part: 0, now: base_now}),
      403,
      "AccessDenied",
      assertions,
      "multipart complete rejected under legal hold"
    )

    # put_object_retention: set -> extend (:ok) -> shorten (403) -> clear (403)
    {:ok, st, o3} = S3.put_object_retention(st, b, k, ret_t1)
    BenchHelper.assert_eq!(o3.retain_until, ret_t1, assertions, "set retention")

    {:ok, st, o4} = S3.put_object_retention(st, b, k, ret_t2)
    BenchHelper.assert_eq!(o4.retain_until, ret_t2, assertions, "extend retention")

    BenchHelper.assert_err_status!(
      S3.put_object_retention(st, b, k, ret_short),
      403,
      "AccessDenied",
      assertions,
      "shorten retention rejected"
    )

    BenchHelper.assert_err_status!(
      S3.put_object_retention(st, b, k, nil),
      403,
      "AccessDenied",
      assertions,
      "clear retention rejected"
    )

    # Legal hold OFF -> still blocked if retention is active in the future
    {:ok, st, o5} = S3.put_object_legal_hold(st, b, k, :OFF)
    BenchHelper.assert_eq!(o5.legal_hold, false, assertions, "legal_hold OFF")

    BenchHelper.assert_err_status!(
      S3.delete_object(st, b, k, %{now: base_now}),
      403,
      "AccessDenied",
      assertions,
      "delete rejected while retention active"
    )

    # After retention expires, clean delete succeeds (and multipart overwrite can succeed)
    after_expiry = DateTime.add(ret_t2, 1, :second)
    {:ok, st, o_mp} = S3.complete_multipart(st, upl_id, [{1, e1}, {2, e2}], %{min_part: 0, now: after_expiry})
    BenchHelper.assert_eq!(o_mp.body, part1_body <> part2_body, assertions, "multipart body after expiry")
    BenchHelper.assert_eq!(o_mp.retain_until, ret_t2, assertions, "retain_until preserved on merge")

    {:ok, st} = S3.delete_object(st, b, k, %{now: after_expiry})
    BenchHelper.assert_err_status!(S3.get_object(st, b, k), 404, "NoSuchKey", assertions, "object deleted")

    # Separate clean legal-hold ON -> OFF -> delete cycle with NO retention
    k2 = "clean/doc-#{i}.bin"
    {:ok, st, _} = S3.put_object(st, b, k2, payload_v1, %{now: ret_past})
    {:ok, st, _} = S3.put_object_legal_hold(st, b, k2, :ON)
    {:ok, st, _} = S3.put_object_legal_hold(st, b, k2, :OFF)
    {:ok, st} = S3.delete_object(st, b, k2, %{now: base_now})
    BenchHelper.assert_err_status!(S3.get_object(st, b, k2), 404, "NoSuchKey", assertions, "clean delete")

    t1 = System.monotonic_time(:microsecond)
    t1 - t0
  end)

pure_elapsed = System.monotonic_time(:microsecond) - pure_start
pure_stats = BenchHelper.stats(pure_samples, iterations_pure, pure_elapsed)

# ---------------------------------------------------------------------------
# 2. High-concurrency Smalt.AWS.S3.Server Agent benchmark (zero lost updates)
# ---------------------------------------------------------------------------
server_name = :s3_worm_jtbd_bench_server
{:ok, _pid} = Server.start_link(name: server_name)

bucket = "enterprise-worm-concurrent"
{:ok, _} = Server.update(server_name, &S3.create_bucket(&1, bucket))
BenchHelper.assert!(true, assertions)

workers = 16
ops_per_worker = 50
total_concurrent_ops = workers * ops_per_worker

conc_start = System.monotonic_time(:microsecond)

worker_samples =
  1..workers
  |> Enum.map(fn w ->
    Task.async(fn ->
      Enum.map(1..ops_per_worker, fn j ->
        t0 = System.monotonic_time(:microsecond)
        key = "w#{w}/obj-#{j}.bin"
        body = "worker-#{w}-item-#{j}"

        {:ok, _} =
          Server.update(server_name, fn st ->
            S3.put_object(st, bucket, key, body, %{now: base_now})
          end)

        {:ok, _} =
          Server.update(server_name, fn st ->
            S3.put_object_legal_hold(st, bucket, key, :ON)
          end)

        # Contested overwrite & delete must fail with 403
        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object(&1, bucket, key, "evil", %{now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "concurrent overwrite blocked"
        )

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.delete_object(&1, bucket, key, %{now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "concurrent delete blocked"
        )

        # Extend retention -> shorten 403 -> clear 403
        {:ok, _} =
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, ret_t1))

        {:ok, _} =
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, ret_t2))

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, ret_short)),
          403,
          "AccessDenied",
          assertions,
          "concurrent shorten blocked"
        )

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, nil)),
          403,
          "AccessDenied",
          assertions,
          "concurrent clear blocked"
        )

        # Multipart complete must fail with 403 while under hold
        {:ok, upl_id} =
          Server.update(server_name, &S3.create_multipart(&1, bucket, key))

        {:ok, e1} =
          Server.update(server_name, &S3.upload_part(&1, upl_id, 1, "part1"))

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.complete_multipart(&1, upl_id, [{1, e1}], %{min_part: 0, now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "concurrent multipart complete blocked"
        )

        {:ok, _} = Server.update(server_name, &S3.abort_multipart(&1, upl_id))

        # Turn off hold, keep retention set for verification
        {:ok, _} =
          Server.update(server_name, &S3.put_object_legal_hold(&1, bucket, key, :OFF))

        t1 = System.monotonic_time(:microsecond)
        t1 - t0
      end)
    end)
  end)
  |> Enum.flat_map(&Task.await(&1, 30_000))

conc_elapsed = System.monotonic_time(:microsecond) - conc_start
conc_stats = BenchHelper.stats(worker_samples, total_concurrent_ops, conc_elapsed)

# Verify zero lost updates: all 800 objects exist with exact body, legal_hold=false, retain_until=ret_t2
final_count = Server.read(server_name, fn st -> map_size(st.objects) end)
BenchHelper.assert_eq!(final_count, total_concurrent_ops, assertions, "zero lost objects")

final_uploads = Server.read(server_name, fn st -> map_size(st.uploads) end)
BenchHelper.assert_eq!(final_uploads, 0, assertions, "all aborted uploads cleaned")

missing_or_corrupt =
  Server.read(server_name, fn st ->
    for w <- 1..workers, j <- 1..ops_per_worker, reduce: 0 do
      acc ->
        key = "w#{w}/obj-#{j}.bin"
        expected_body = "worker-#{w}-item-#{j}"

        case st.objects[{bucket, key}] do
          %{body: ^expected_body, legal_hold: false, retain_until: ^ret_t2} -> acc
          _ -> acc + 1
        end
    end
  end)

BenchHelper.assert_eq!(missing_or_corrupt, 0, assertions, "zero corrupt/lost objects")

# Concurrent clean delete after retention expiry
del_start = System.monotonic_time(:microsecond)
after_expiry = DateTime.add(ret_t2, 1, :second)

del_samples =
  1..workers
  |> Enum.map(fn w ->
    Task.async(fn ->
      Enum.map(1..ops_per_worker, fn j ->
        t0 = System.monotonic_time(:microsecond)
        key = "w#{w}/obj-#{j}.bin"
        {:ok, _} = Server.update(server_name, &S3.delete_object(&1, bucket, key, %{now: after_expiry}))
        t1 = System.monotonic_time(:microsecond)
        t1 - t0
      end)
    end)
  end)
  |> Enum.flat_map(&Task.await(&1, 30_000))

del_elapsed = System.monotonic_time(:microsecond) - del_start
del_stats = BenchHelper.stats(del_samples, total_concurrent_ops, del_elapsed)

remaining = Server.read(server_name, fn st -> map_size(st.objects) end)
BenchHelper.assert_eq!(remaining, 0, assertions, "all objects cleanly deleted")

Agent.stop(server_name)

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
BenchHelper.print_stats("Pure WORM+Multipart JTBD (per cycle)", pure_stats)
BenchHelper.print_stats("Concurrent Server JTBD (#{workers}w x #{ops_per_worker})", conc_stats)
BenchHelper.print_stats("Concurrent Clean Delete (#{workers}w x #{ops_per_worker})", del_stats)

total_assertions = :counters.get(assertions, 1)
IO.puts("")
IO.puts("Assertions passed: #{total_assertions}")
IO.puts("Zero lost updates verified: #{total_concurrent_ops}/#{total_concurrent_ops} objects intact, #{remaining} remaining after delete")
IO.puts("STATUS: OK")
