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

  def assert_mailbox_empty!(pid, counter, label) do
    {:message_queue_len, len} = Process.info(pid, :message_queue_len)
    assert_eq!(len, 0, counter, "mailbox empty (#{label})")
  end

  def percentile([], _p), do: 0.0

  def percentile(sorted, p) do
    n = length(sorted)
    idx = trunc(Float.ceil(p / 100.0 * n)) - 1
    idx = max(0, min(idx, n - 1))
    Enum.at(sorted, idx) * 1.0
  end

  def stats(samples_us, total_cycles, rpcs_per_cycle, wall_elapsed_us) do
    sorted = Enum.sort(samples_us)
    total_rpcs = total_cycles * rpcs_per_cycle
    wall_s = if wall_elapsed_us > 0, do: wall_elapsed_us / 1_000_000.0, else: 0.0
    sum_worker_us = Enum.sum(samples_us)
    cycles_sec = if wall_s > 0.0, do: total_cycles / wall_s, else: 0.0
    rpcs_sec = if wall_s > 0.0, do: total_rpcs / wall_s, else: 0.0
    par_ratio = if wall_elapsed_us > 0, do: sum_worker_us / wall_elapsed_us, else: 0.0

    %{
      cycles: total_cycles,
      total_rpcs: total_rpcs,
      wall_ms: Float.round(wall_elapsed_us / 1_000.0, 2),
      sum_worker_ms: Float.round(sum_worker_us / 1_000.0, 2),
      par_ratio: Float.round(par_ratio, 2),
      cycles_per_sec: Float.round(cycles_sec, 1),
      rpcs_per_sec: Float.round(rpcs_sec, 1),
      p50_us: Float.round(percentile(sorted, 50), 2),
      p95_us: Float.round(percentile(sorted, 95), 2),
      p99_us: Float.round(percentile(sorted, 99), 2)
    }
  end

  def print_stats(label, s) do
    IO.puts(
      "  #{String.pad_trailing(label, 42)} " <>
        "cyc=#{String.pad_leading(Integer.to_string(s.cycles), 5)}  " <>
        "rpcs=#{String.pad_leading(Integer.to_string(s.total_rpcs), 6)}  " <>
        "wall=#{String.pad_leading(:erlang.float_to_binary(s.wall_ms, decimals: 2), 7)}ms  " <>
        "sum_w=#{String.pad_leading(:erlang.float_to_binary(s.sum_worker_ms, decimals: 2), 8)}ms  " <>
        "wait=#{String.pad_leading(:erlang.float_to_binary(s.par_ratio, decimals: 2), 5)}x  " <>
        "cyc/s=#{String.pad_leading(:erlang.float_to_binary(s.cycles_per_sec, decimals: 1), 9)}  " <>
        "rpc/s=#{String.pad_leading(:erlang.float_to_binary(s.rpcs_per_sec, decimals: 1), 10)}  " <>
        "p50=#{String.pad_leading(:erlang.float_to_binary(s.p50_us, decimals: 2), 7)}us  " <>
        "p95=#{String.pad_leading(:erlang.float_to_binary(s.p95_us, decimals: 2), 7)}us  " <>
        "p99=#{String.pad_leading(:erlang.float_to_binary(s.p99_us, decimals: 2), 7)}us"
    )
  end
end

assertions = :counters.new(1, [:atomics])
initial_proc_count = length(Process.list())
BenchHelper.assert_mailbox_empty!(self(), assertions, "startup")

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
#    (Fresh S3 state per cycle; 28 S3 calls per cycle)
# ---------------------------------------------------------------------------
iterations_pure = 500
pure_calls_per_cycle = 28
payload_v1 = :binary.copy("A", 1024)
payload_v2 = :binary.copy("B", 1024)
part1_body = :binary.copy("P", 512)
part2_body = :binary.copy("Q", 256)
expected_mp_digest =
  :crypto.hash(:md5, :crypto.hash(:md5, part1_body) <> :crypto.hash(:md5, part2_body))
  |> Base.encode16(case: :lower)
expected_mp_etag = "\"#{expected_mp_digest}-2\""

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

    # 1..3: create_bucket -> put_object -> legal_hold(:ON)
    st = S3.new()
    {:ok, st} = S3.create_bucket(st, b)
    {:ok, st, o1} = S3.put_object(st, b, k, payload_v1, %{now: base_now, content_type: "application/octet-stream"})
    BenchHelper.assert_eq!(o1.legal_hold, false, assertions, "initial legal_hold")
    BenchHelper.assert_eq!(o1.size, byte_size(payload_v1), assertions, "initial size")

    {:ok, st, o2} = S3.put_object_legal_hold(st, b, k, :ON)
    BenchHelper.assert_eq!(o2.legal_hold, true, assertions, "legal_hold ON")

    # 4..5: Reject overwrite & delete under legal hold (403 AccessDenied)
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

    # 6..12: Multipart upload validation paths + reject complete_multipart under hold (403)
    {:ok, st, upl_id} = S3.create_multipart(st, b, k, %{content_type: "application/octet-stream"})
    {:ok, st, e1} = S3.upload_part(st, upl_id, 1, part1_body)
    {:ok, st, e2} = S3.upload_part(st, upl_id, 2, part2_body)

    BenchHelper.assert_err_status!(
      S3.complete_multipart(st, upl_id, [{2, e2}, {1, e1}], %{min_part: 0, now: base_now}),
      400,
      "InvalidPartOrder",
      assertions,
      "multipart out-of-order parts rejected"
    )

    BenchHelper.assert_err_status!(
      S3.complete_multipart(st, upl_id, [{1, e1}, {1, e1}], %{min_part: 0, now: base_now}),
      400,
      "InvalidPartOrder",
      assertions,
      "multipart duplicate part numbers rejected"
    )

    BenchHelper.assert_err_status!(
      S3.complete_multipart(st, upl_id, [{1, "\"bad-etag\""}, {2, e2}], %{min_part: 0, now: base_now}),
      400,
      "InvalidPart",
      assertions,
      "multipart bad etag rejected"
    )

    BenchHelper.assert_err_status!(
      S3.complete_multipart(st, upl_id, [{1, e1}, {2, e2}], %{now: base_now}),
      400,
      "EntityTooSmall",
      assertions,
      "multipart default 5MiB min_part enforced"
    )

    BenchHelper.assert_err_status!(
      S3.complete_multipart(st, upl_id, [{1, e1}, {2, e2}], %{min_part: 0, now: base_now}),
      403,
      "AccessDenied",
      assertions,
      "multipart complete rejected under legal hold"
    )

    # 13..16: put_object_retention: set -> extend (:ok) -> shorten (403) -> clear (403)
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

    # 17..18: Legal hold OFF -> still blocked if retention is active in the future
    {:ok, st, o5} = S3.put_object_legal_hold(st, b, k, :OFF)
    BenchHelper.assert_eq!(o5.legal_hold, false, assertions, "legal_hold OFF")

    BenchHelper.assert_err_status!(
      S3.delete_object(st, b, k, %{now: base_now}),
      403,
      "AccessDenied",
      assertions,
      "delete rejected while retention active"
    )

    # 19..21: After retention expires, multipart complete succeeds, consumes upload, preserves retain_until
    after_expiry = DateTime.add(ret_t2, 1, :second)
    {:ok, st, o_mp} = S3.complete_multipart(st, upl_id, [{1, e1}, {2, e2}], %{min_part: 0, now: after_expiry})
    BenchHelper.assert_eq!(o_mp.body, part1_body <> part2_body, assertions, "multipart body after expiry")
    BenchHelper.assert_eq!(o_mp.size, byte_size(part1_body) + byte_size(part2_body), assertions, "multipart size")
    BenchHelper.assert_eq!(o_mp.legal_hold, false, assertions, "multipart legal_hold preserved")
    BenchHelper.assert_eq!(o_mp.retain_until, ret_t2, assertions, "retain_until preserved on merge")
    BenchHelper.assert_eq!(o_mp.etag, expected_mp_etag, assertions, "multipart exact etag")
    BenchHelper.assert_eq!(o_mp.content_type, "application/octet-stream", assertions, "multipart content_type preserved")
    BenchHelper.assert_eq!(map_size(st.uploads), 0, assertions, "multipart upload consumed")

    BenchHelper.assert_err_status!(
      S3.complete_multipart(st, upl_id, [{1, e1}, {2, e2}], %{min_part: 0, now: after_expiry}),
      404,
      "NoSuchUpload",
      assertions,
      "replay complete_multipart rejected"
    )

    {:ok, st} = S3.delete_object(st, b, k, %{now: after_expiry})

    # 22..24: Verify deleted + clean hold ON/OFF/delete cycle with NO retention
    BenchHelper.assert_err_status!(S3.get_object(st, b, k), 404, "NoSuchKey", assertions, "object deleted")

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
pure_stats = BenchHelper.stats(pure_samples, iterations_pure, pure_calls_per_cycle, pure_elapsed)

# ---------------------------------------------------------------------------
# 1b. Explicit Impl-05 regression assertions (multipart WORM option merge)
# ---------------------------------------------------------------------------
impl05_st = S3.new()
{:ok, impl05_st} = S3.create_bucket(impl05_st, "impl05-worm")

# (a) Duplicate part numbers -> exact 400 InvalidPartOrder
{:ok, impl05_st, dup_upl} = S3.create_multipart(impl05_st, "impl05-worm", "dup-parts.bin")
{:ok, impl05_st, dup_e1} = S3.upload_part(impl05_st, dup_upl, 1, "dup-part-body")
BenchHelper.assert_err_status!(
  S3.complete_multipart(impl05_st, dup_upl, [{1, dup_e1}, {1, dup_e1}], %{min_part: 0, now: base_now}),
  400,
  "InvalidPartOrder",
  assertions,
  "impl05 duplicate part numbers"
)
{:ok, impl05_st} = S3.abort_multipart(impl05_st, dup_upl)
BenchHelper.assert_eq!(map_size(impl05_st.uploads), 0, assertions, "impl05 dup upload aborted")

# (b) complete_multipart/4 with longer u.opts[:retain_until] and shorter opts[:retain_until]
#     must keep the LONGER timestamp.
{:ok, impl05_st, ret_upl} =
  S3.create_multipart(impl05_st, "impl05-worm", "ret-merge.bin", %{retain_until: ret_t2})
{:ok, impl05_st, ret_e1} = S3.upload_part(impl05_st, ret_upl, 1, "ret-merge-body")
{:ok, impl05_st, ret_obj} =
  S3.complete_multipart(impl05_st, ret_upl, [{1, ret_e1}], %{
    min_part: 0,
    now: base_now,
    retain_until: ret_short
  })
BenchHelper.assert_eq!(ret_obj.retain_until, ret_t2, assertions, "impl05 keeps longer u.opts retain_until over shorter opts retain_until")
BenchHelper.assert_err_status!(
  S3.delete_object(impl05_st, "impl05-worm", "ret-merge.bin", %{now: base_now}),
  403,
  "AccessDenied",
  assertions,
  "impl05 retained multipart delete blocked"
)

# (c) complete_multipart/4 with u.opts[:legal_hold] == :ON and opts[:legal_hold] == false
#     must keep legal_hold: true.
{:ok, impl05_st, hold_upl} =
  S3.create_multipart(impl05_st, "impl05-worm", "hold-merge.bin", %{legal_hold: :ON})
{:ok, impl05_st, hold_e1} = S3.upload_part(impl05_st, hold_upl, 1, "hold-merge-body")
{:ok, impl05_st, hold_obj} =
  S3.complete_multipart(impl05_st, hold_upl, [{1, hold_e1}], %{
    min_part: 0,
    now: base_now,
    legal_hold: false
  })
BenchHelper.assert_eq!(hold_obj.legal_hold, true, assertions, "impl05 keeps u.opts legal_hold :ON over opts legal_hold false")
BenchHelper.assert_err_status!(
  S3.delete_object(impl05_st, "impl05-worm", "hold-merge.bin", %{now: base_now}),
  403,
  "AccessDenied",
  assertions,
  "impl05 legal-hold multipart delete blocked"
)
BenchHelper.assert_eq!(map_size(impl05_st.uploads), 0, assertions, "impl05 all uploads consumed")

# ---------------------------------------------------------------------------
# 2a. Concurrent Smalt.AWS.S3.Server Agent benchmark (DISJOINT keys)
#     Tests serialized Agent throughput and zero dropped inserts across 16w.
# ---------------------------------------------------------------------------
server_name = :s3_worm_jtbd_bench_server
{:ok, server_pid} = Server.start_link(name: server_name)
server_ref = Process.monitor(server_pid)

bucket = "enterprise-worm-concurrent"
{:ok, nil} = Server.update(server_name, &S3.create_bucket(&1, bucket))
BenchHelper.assert_eq!(Server.read(server_name, &map_size(&1.buckets)), 1, assertions, "bucket created")

workers = 16
ops_per_worker = 50
total_concurrent_cycles = workers * ops_per_worker
rpcs_per_disjoint_cycle = 13

conc_start = System.monotonic_time(:microsecond)

worker_samples =
  1..workers
  |> Enum.map(fn w ->
    Task.async(fn ->
      Enum.map(1..ops_per_worker, fn j ->
        t0 = System.monotonic_time(:microsecond)
        key = "w#{w}/obj-#{j}.bin"
        body = "worker-#{w}-item-#{j}"

        {:ok, o_put} =
          Server.update(server_name, fn st ->
            S3.put_object(st, bucket, key, body, %{now: base_now})
          end)
        BenchHelper.assert_eq!(o_put.body, body, assertions, "disjoint put body")

        {:ok, o_hold} =
          Server.update(server_name, fn st ->
            S3.put_object_legal_hold(st, bucket, key, :ON)
          end)
        BenchHelper.assert_eq!(o_hold.legal_hold, true, assertions, "disjoint hold ON")

        # Contested overwrite & delete must fail with exact 403 AccessDenied
        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object(&1, bucket, key, "evil", %{now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "disjoint overwrite blocked"
        )

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.delete_object(&1, bucket, key, %{now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "disjoint delete blocked"
        )

        # Extend retention -> shorten 403 -> clear 403
        {:ok, o_r1} =
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, ret_t1))
        BenchHelper.assert_eq!(o_r1.retain_until, ret_t1, assertions, "disjoint ret t1")

        {:ok, o_r2} =
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, ret_t2))
        BenchHelper.assert_eq!(o_r2.retain_until, ret_t2, assertions, "disjoint ret t2")

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, ret_short)),
          403,
          "AccessDenied",
          assertions,
          "disjoint shorten blocked"
        )

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object_retention(&1, bucket, key, nil)),
          403,
          "AccessDenied",
          assertions,
          "disjoint clear blocked"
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
          "disjoint multipart complete blocked"
        )

        {:ok, nil} = Server.update(server_name, &S3.abort_multipart(&1, upl_id))

        # Turn off hold, keep retention set for verification
        {:ok, o_off} =
          Server.update(server_name, &S3.put_object_legal_hold(&1, bucket, key, :OFF))
        BenchHelper.assert_eq!(o_off.legal_hold, false, assertions, "disjoint hold OFF")

        t1 = System.monotonic_time(:microsecond)
        t1 - t0
      end)
    end)
  end)
  |> Enum.flat_map(&Task.await(&1, 30_000))

conc_elapsed = System.monotonic_time(:microsecond) - conc_start
conc_stats = BenchHelper.stats(worker_samples, total_concurrent_cycles, rpcs_per_disjoint_cycle, conc_elapsed)

# Verify disjoint inserts: all 800 objects exist with exact body, legal_hold=false, retain_until=ret_t2
final_count = Server.read(server_name, fn st -> map_size(st.objects) end)
BenchHelper.assert_eq!(final_count, total_concurrent_cycles, assertions, "disjoint objects count")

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

BenchHelper.assert_eq!(missing_or_corrupt, 0, assertions, "zero corrupt/lost disjoint objects")
BenchHelper.assert_mailbox_empty!(server_pid, assertions, "server after disjoint phase")

# Concurrent clean delete after retention expiry (disjoint keys)
del_start = System.monotonic_time(:microsecond)
after_expiry = DateTime.add(ret_t2, 1, :second)

del_samples =
  1..workers
  |> Enum.map(fn w ->
    Task.async(fn ->
      Enum.map(1..ops_per_worker, fn j ->
        t0 = System.monotonic_time(:microsecond)
        key = "w#{w}/obj-#{j}.bin"
        {:ok, nil} = Server.update(server_name, &S3.delete_object(&1, bucket, key, %{now: after_expiry}))
        t1 = System.monotonic_time(:microsecond)
        t1 - t0
      end)
    end)
  end)
  |> Enum.flat_map(&Task.await(&1, 30_000))

del_elapsed = System.monotonic_time(:microsecond) - del_start
del_stats = BenchHelper.stats(del_samples, total_concurrent_cycles, 1, del_elapsed)

remaining = Server.read(server_name, fn st -> map_size(st.objects) end)
BenchHelper.assert_eq!(remaining, 0, assertions, "all disjoint objects cleanly deleted")
BenchHelper.assert_mailbox_empty!(server_pid, assertions, "server after delete phase")

# ---------------------------------------------------------------------------
# 2b. TRUE SAME-KEY CONTENTION & RACE TORTURE TEST (16 workers on 1 hot key)
# ---------------------------------------------------------------------------
hot_key = "hot/shared-worm.bin"
hot_body = "genesis-immutable-payload"

# Race 1: 16 workers race if_none_match: "*" on the exact same key.
# Exactly 1 must win (:ok), exactly 15 must fail with 412 PreconditionFailed.
race1_results =
  1..workers
  |> Enum.map(fn w ->
    Task.async(fn ->
      Server.update(server_name, fn st ->
        S3.put_object(st, bucket, hot_key, "winner-#{w}", %{if_none_match: "*", now: base_now})
      end)
    end)
  end)
  |> Enum.map(&Task.await(&1, 10_000))

race1_ok = Enum.count(race1_results, &match?({:ok, _}, &1))
race1_412 = Enum.count(race1_results, &match?({:error, %{status: 412, code: "PreconditionFailed"}}, &1))
BenchHelper.assert_eq!(race1_ok, 1, assertions, "same-key if_none_match exactly 1 winner")
BenchHelper.assert_eq!(race1_412, workers - 1, assertions, "same-key if_none_match exactly 15 412s")

# Reset hot key with canonical body + legal_hold ON + baseline retention
{:ok, hot_obj} =
  Server.update(server_name, fn st ->
    S3.put_object(st, bucket, hot_key, hot_body, %{now: base_now, legal_hold: :ON, retain_until: ret_t1})
  end)
BenchHelper.assert_eq!(hot_obj.legal_hold, true, assertions, "hot key hold ON")
BenchHelper.assert_eq!(hot_obj.retain_until, ret_t1, assertions, "hot key initial retention")

# Race 2: 16 workers x 20 ops all contend on the EXACT SAME hot key simultaneously:
#   - overwrite (must ALL fail 403 AccessDenied)
#   - delete (must ALL fail 403 AccessDenied)
#   - shorten retention (must ALL fail 403 AccessDenied)
#   - clear retention (must ALL fail 403 AccessDenied)
#   - multipart create/upload/complete (complete must ALL fail 403 AccessDenied) -> abort
#   - retention extend with staggered future timestamps (monotonic max must win!)
race_iters = 20
max_offset = workers * 100 + race_iters
expected_max_ret = DateTime.add(ret_t1, max_offset, :second)
state_before_race = Server.read(server_name, fn st -> st.objects[{bucket, hot_key}] end)
race_start = System.monotonic_time(:microsecond)

race_samples =
  1..workers
  |> Enum.map(fn w ->
    Task.async(fn ->
      Enum.map(1..race_iters, fn j ->
        t0 = System.monotonic_time(:microsecond)
        target_ret = DateTime.add(ret_t1, w * 100 + j, :second)

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object(&1, bucket, hot_key, "tamper-#{w}-#{j}", %{now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "same-key overwrite blocked"
        )

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.delete_object(&1, bucket, hot_key, %{now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "same-key delete blocked"
        )

        # Extend may succeed (if >= current max) or fail 403 (if a faster worker already raised it).
        case Server.update(server_name, &S3.put_object_retention(&1, bucket, hot_key, target_ret)) do
          {:ok, o} ->
            BenchHelper.assert_eq!(
              DateTime.compare(o.retain_until, target_ret) in [:eq, :gt],
              true,
              assertions,
              "same-key retention monotonic on ok"
            )

          {:error, %{status: 403, code: "AccessDenied"}} ->
            :counters.add(assertions, 1, 1)

          other ->
            raise "Unexpected retention race result: #{inspect(other)}"
        end

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object_retention(&1, bucket, hot_key, ret_short)),
          403,
          "AccessDenied",
          assertions,
          "same-key shorten blocked"
        )

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.put_object_retention(&1, bucket, hot_key, nil)),
          403,
          "AccessDenied",
          assertions,
          "same-key clear blocked"
        )

        {:ok, upl_id} = Server.update(server_name, &S3.create_multipart(&1, bucket, hot_key))
        {:ok, e1} = Server.update(server_name, &S3.upload_part(&1, upl_id, 1, "evil-part"))

        BenchHelper.assert_err_status!(
          Server.update(server_name, &S3.complete_multipart(&1, upl_id, [{1, e1}], %{min_part: 0, now: base_now})),
          403,
          "AccessDenied",
          assertions,
          "same-key multipart complete blocked"
        )

        {:ok, nil} = Server.update(server_name, &S3.abort_multipart(&1, upl_id))

        t1 = System.monotonic_time(:microsecond)
        t1 - t0
      end)
    end)
  end)
  |> Enum.flat_map(&Task.await(&1, 30_000))

race_elapsed = System.monotonic_time(:microsecond) - race_start
race_stats = BenchHelper.stats(race_samples, workers * race_iters, 9, race_elapsed)

hot_after = Server.read(server_name, fn st -> st.objects[{bucket, hot_key}] end)
BenchHelper.assert_eq!(hot_after.body, state_before_race.body, assertions, "same-key body unchanged")
BenchHelper.assert_eq!(hot_after.etag, state_before_race.etag, assertions, "same-key etag unchanged")
BenchHelper.assert_eq!(hot_after.legal_hold, true, assertions, "same-key hold still ON")
BenchHelper.assert_eq!(hot_after.retain_until, expected_max_ret, assertions, "same-key retention reached global max")
BenchHelper.assert_eq!(Server.read(server_name, &map_size(&1.uploads)), 0, assertions, "same-key uploads cleaned")

# Race 3: 16 workers simultaneously call complete_multipart on the EXACT SAME upload id.
# Exactly 1 must succeed (:ok), exactly 15 must fail with 404 NoSuchUpload.
mp_key = "hot/shared-multipart.bin"
{:ok, shared_upl} = Server.update(server_name, &S3.create_multipart(&1, bucket, mp_key))
{:ok, mp_e1} = Server.update(server_name, &S3.upload_part(&1, shared_upl, 1, "shared-p1"))
{:ok, mp_e2} = Server.update(server_name, &S3.upload_part(&1, shared_upl, 2, "shared-p2"))

race3_results =
  1..workers
  |> Enum.map(fn _ ->
    Task.async(fn ->
      Server.update(server_name, &S3.complete_multipart(&1, shared_upl, [{1, mp_e1}, {2, mp_e2}], %{min_part: 0, now: base_now}))
    end)
  end)
  |> Enum.map(&Task.await(&1, 10_000))

race3_ok = Enum.count(race3_results, &match?({:ok, %{body: "shared-p1shared-p2"}}, &1))
race3_404 = Enum.count(race3_results, &match?({:error, %{status: 404, code: "NoSuchUpload"}}, &1))
BenchHelper.assert_eq!(race3_ok, 1, assertions, "same-upload complete_multipart exactly 1 winner")
BenchHelper.assert_eq!(race3_404, workers - 1, assertions, "same-upload complete_multipart exactly 15 404s")
BenchHelper.assert_eq!(Server.read(server_name, &map_size(&1.uploads)), 0, assertions, "shared upload consumed")

# Clean teardown & process/mailbox hygiene checks
{:ok, _} = Server.update(server_name, &S3.put_object_legal_hold(&1, bucket, hot_key, :OFF))
after_max = DateTime.add(expected_max_ret, 1, :second)
{:ok, nil} = Server.update(server_name, &S3.delete_object(&1, bucket, hot_key, %{now: after_max}))
{:ok, nil} = Server.update(server_name, &S3.delete_object(&1, bucket, mp_key, %{now: after_max}))
BenchHelper.assert_eq!(Server.read(server_name, &map_size(&1.objects)), 0, assertions, "all objects removed")
BenchHelper.assert_mailbox_empty!(server_pid, assertions, "server before stop")

:ok = Agent.stop(server_name)

receive do
  {:DOWN, ^server_ref, :process, ^server_pid, :normal} ->
    :counters.add(assertions, 1, 1)
after
  5_000 -> raise "Server process did not exit cleanly!"
end

BenchHelper.assert_eq!(Process.alive?(server_pid), false, assertions, "server stopped")
BenchHelper.assert_mailbox_empty!(self(), assertions, "caller after stop")
final_proc_count = length(Process.list())
BenchHelper.assert_eq!(final_proc_count, initial_proc_count, assertions, "zero leaked processes")

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
BenchHelper.print_stats("Pure WORM+Multipart JTBD (fresh state)", pure_stats)
BenchHelper.print_stats("Concurrent Disjoint Keys (16w x 50)", conc_stats)
BenchHelper.print_stats("Concurrent Disjoint Delete (16w x 50)", del_stats)
BenchHelper.print_stats("Concurrent SAME-KEY Race (16w x 20)", race_stats)

total_assertions = :counters.get(assertions, 1)
IO.puts("")
IO.puts("Assertions passed: #{total_assertions}")
IO.puts("Impl-05 checks: dup_parts=400 InvalidPartOrder, retain_until=max(u.opts,opts), legal_hold=u.opts(:ON) overrides opts(false)")
IO.puts("Disjoint keys verified: #{total_concurrent_cycles}/#{total_concurrent_cycles} objects intact")
IO.puts("Same-key race verified: if_none_match=#{race1_ok} ok/#{race1_412} 412, retention_max=#{DateTime.to_iso8601(expected_max_ret)}, shared_multipart=#{race3_ok} ok/#{race3_404} 404")
IO.puts("Note: wait=sum_w/wall measures client queue wait stacking on a single serialized Agent, NOT parallel speedup.")
IO.puts("Process hygiene: mailboxes=0, proc_delta=#{final_proc_count - initial_proc_count}, server_exit=normal")
IO.puts("STATUS: OK")
