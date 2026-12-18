# JTBD-Armstrong-10: Cross-Product Operational Readiness Benchmark
# Self-contained Elixir benchmark (stdlib + OTP 27+ :json only).
#
# Run:
#   elixir /Users/sac/smalt/bench/jtbd/cluster_health_cbom_bench.exs

defmodule JtbdBench do
  @root Path.expand("../..", __DIR__)
  @cluster_ex Path.join(@root, "lib/smalt/cluster.ex")
  @cbom_sh Path.join(@root, "scripts/generate_sbom_cbom.sh")
  @seal_sh Path.join(@root, "adapters/exposure_lens/bin/seal_exposure_policy.sh")
  @seal_ttl Path.join(@root, "adapters/exposure_lens/schema/exposure_policy.ttl")

  @env_i [
    "HOME=/tmp",
    "LC_ALL=C",
    "PATH=/usr/bin:/bin:/opt/homebrew/bin:/Users/sac/.local/bin"
  ]

  def run do
    Process.put(:assertions, 0)

    IO.puts("=== JTBD-Armstrong-10: Operational Readiness Benchmark ===")
    IO.puts("Elixir: #{System.version()} | OTP: #{:erlang.system_info(:otp_release)}")
    IO.puts("")

    bench_cluster()
    IO.puts("")
    bench_cbom()
    IO.puts("")
    bench_seal_exposure_policy()

    total_assertions = Process.get(:assertions, 0)
    IO.puts("")
    IO.puts("=== SUMMARY ===")
    IO.puts("TOTAL_ASSERTIONS=#{total_assertions}")
    IO.puts("STATUS=PASS")
  end

  ## Assertions

  defp assert!(cond_val, msg) do
    if cond_val do
      Process.put(:assertions, Process.get(:assertions, 0) + 1)
    else
      raise "ASSERTION FAILED: #{msg}"
    end
  end

  defp assert_eq!(actual, expected, label) do
    assert!(actual == expected, "#{label}: expected #{inspect(expected)}, got #{inspect(actual)}")
  end

  ## Timing helpers

  defp measure_us(fun) do
    t0 = System.monotonic_time(:microsecond)
    result = fun.()
    t1 = System.monotonic_time(:microsecond)
    {t1 - t0, result}
  end

  defp stats(samples_us) do
    n = length(samples_us)
    total = Enum.sum(samples_us)
    avg_us = total / n
    min_us = Enum.min(samples_us)
    max_us = Enum.max(samples_us)
    ops_per_sec = if total > 0, do: n * 1_000_000 / total, else: 0.0
    %{n: n, total_us: total, avg_us: avg_us, min_us: min_us, max_us: max_us, ops_sec: ops_per_sec}
  end

  defp fmt_stats(label, s) do
    IO.puts(
      "  #{label}: n=#{s.n} | avg=#{Float.round(s.avg_us, 2)} us (#{Float.round(s.avg_us / 1000, 3)} ms) " <>
        "| min=#{s.min_us} us | max=#{s.max_us} us | throughput=#{Float.round(s.ops_sec, 1)} ops/sec"
    )
  end

  ## 1. Smalt.Cluster verdict transitions

  defp bench_cluster do
    IO.puts("[1/3] Smalt.Cluster (cluster.ex) verdict transitions")

    {compile_us, compiled} = measure_us(fn -> Code.compile_file(@cluster_ex) end)
    modules = Enum.map(compiled, fn {mod, _} -> mod end)
    assert!(Smalt.Cluster in modules, "Smalt.Cluster compiled from #{@cluster_ex}")
    assert!(function_exported?(Smalt.Cluster, :cluster_status, 0), "cluster_status/0 exported")
    assert!(function_exported?(Smalt.Cluster, :start_link, 1), "start_link/1 exported")
    IO.puts("  compile: #{compile_us} us (#{Float.round(compile_us / 1000, 2)} ms)")

    # Ensure clean starting state
    stop_if_running()

    # Phase A: :disabled
    s_disabled = Smalt.Cluster.cluster_status()
    assert_eq!(s_disabled.verdict, :disabled, "initial verdict")
    assert_eq!(s_disabled.enabled, false, "initial enabled")
    assert_eq!(s_disabled.joined, 0, "initial joined")
    assert_eq!(s_disabled.last_error, :not_started, "initial last_error")

    disabled_iters = 20_000

    {disabled_us, _} =
      measure_us(fn ->
        for _ <- 1..disabled_iters do
          st = Smalt.Cluster.cluster_status()
          if st.verdict != :disabled, do: raise("unexpected verdict #{inspect(st.verdict)}")
        end
      end)

    fmt_stats(
      "cluster_status/0 (:disabled)",
      %{
        n: disabled_iters,
        total_us: disabled_us,
        avg_us: disabled_us / disabled_iters,
        min_us: 0,
        max_us: 0,
        ops_sec: disabled_iters * 1_000_000 / max(disabled_us, 1)
      }
    )

    # Real unmocked transition: start -> wait for real poll -> :degraded
    {real_poll_us, degraded_status} =
      measure_us(fn ->
        {:ok, pid} =
          Smalt.Cluster.start_link(
            enabled: true,
            dns_name: "nonexistent.invalid.example",
            poll_ms: 60_000,
            max_retries: 1
          )

        st = wait_for_verdict(:degraded, 5_000)
        {pid, st}
      end)

    {pid, st_real_degraded} = degraded_status
    assert!(Process.alive?(pid), "cluster GenServer alive after real poll")
    assert_eq!(st_real_degraded.verdict, :degraded, "real poll verdict")
    assert_eq!(st_real_degraded.enabled, true, "real poll enabled")
    assert!(!is_nil(st_real_degraded.last_error), "real poll recorded last_error")

    IO.puts(
      "  real start -> poll -> :degraded: #{real_poll_us} us (#{Float.round(real_poll_us / 1000, 2)} ms) " <>
        "last_error=#{inspect(st_real_degraded.last_error)}"
    )

    # Steady-state :degraded reads
    running_iters = 20_000

    {degraded_us, _} =
      measure_us(fn ->
        for _ <- 1..running_iters do
          st = Smalt.Cluster.cluster_status()
          if st.verdict != :degraded, do: raise("unexpected verdict #{inspect(st.verdict)}")
        end
      end)

    fmt_stats(
      "cluster_status/0 (:degraded)",
      %{
        n: running_iters,
        total_us: degraded_us,
        avg_us: degraded_us / running_iters,
        min_us: 0,
        max_us: 0,
        ops_sec: running_iters * 1_000_000 / max(degraded_us, 1)
      }
    )

    # Steady-state :joining reads (in_flight: true prevents background poll interference)
    :sys.replace_state(pid, fn s ->
      %{s | attempts: %{}, last_error: nil, in_flight: true}
    end)

    st_joining = Smalt.Cluster.cluster_status()
    assert_eq!(st_joining.verdict, :joining, "steady joining verdict")

    {joining_us, _} =
      measure_us(fn ->
        for _ <- 1..running_iters do
          st = Smalt.Cluster.cluster_status()
          if st.verdict != :joining, do: raise("unexpected verdict #{inspect(st.verdict)}")
        end
      end)

    fmt_stats(
      "cluster_status/0 (:joining)",
      %{
        n: running_iters,
        total_us: joining_us,
        avg_us: joining_us / running_iters,
        min_us: 0,
        max_us: 0,
        ops_sec: running_iters * 1_000_000 / max(joining_us, 1)
      }
    )

    # Stop -> :disabled
    GenServer.stop(pid, :normal)
    st_after_stop = Smalt.Cluster.cluster_status()
    assert_eq!(st_after_stop.verdict, :disabled, "post-stop verdict")

    # Deterministic full transition cycle benchmark: :disabled -> :joining -> :degraded -> :disabled
    cycles = 200

    cycle_samples =
      for _ <- 1..cycles do
        {us, :ok} =
          measure_us(fn ->
            if Smalt.Cluster.cluster_status().verdict != :disabled do
              raise "expected :disabled at cycle start"
            end

            {:ok, p} =
              Smalt.Cluster.start_link(
                enabled: true,
                dns_name: "nonexistent.invalid.example",
                poll_ms: 60_000,
                max_retries: 1
              )

            # Pin to :joining state deterministically (in_flight: true)
            :sys.replace_state(p, fn s ->
              %{s | attempts: %{}, last_error: nil, in_flight: true}
            end)

            if Smalt.Cluster.cluster_status().verdict != :joining do
              raise "expected :joining"
            end

            # Transition to :degraded via poll_done message (exhausted budget + error)
            send(p, {:cluster_poll_done, %{{192, 0, 2, 1} => 1}, {:connect_failed, :smalt@bad}})

            if Smalt.Cluster.cluster_status().verdict != :degraded do
              raise "expected :degraded"
            end

            GenServer.stop(p, :normal)

            if Smalt.Cluster.cluster_status().verdict != :disabled do
              raise "expected :disabled at cycle end"
            end

            :ok
          end)

        us
      end

    assert!(length(cycle_samples) == cycles, "completed #{cycles} verdict transition cycles")
    fmt_stats("cycle :disabled->:joining->:degraded->:disabled", stats(cycle_samples))
  end

  defp stop_if_running do
    case Process.whereis(Smalt.Cluster) do
      nil -> :ok
      pid -> GenServer.stop(pid, :normal)
    end
  end

  defp wait_for_verdict(target, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_for_verdict(target, deadline)
  end

  defp do_wait_for_verdict(target, deadline) do
    st = Smalt.Cluster.cluster_status()

    cond do
      st.verdict == target ->
        st

      System.monotonic_time(:millisecond) >= deadline ->
        raise "timed out waiting for verdict #{inspect(target)}, last=#{inspect(st)}"

      true ->
        Process.sleep(10)
        do_wait_for_verdict(target, deadline)
    end
  end

  ## 2. CycloneDX 1.6 CBOM generation under env -i

  defp bench_cbom do
    IO.puts("[2/3] generate_sbom_cbom.sh under env -i + OTP :json.decode/1")

    tmp_dir = Path.join(System.tmp_dir!(), "jtbd_armstrong10_cbom_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)
    out_file = Path.join(tmp_dir, "cbom.json")

    try do
      runs = 10

      samples =
        for i <- 1..runs do
          {us, {output, code}} =
            measure_us(fn ->
              System.cmd("env", ["-i" | @env_i] ++ [@cbom_sh, out_file], stderr_to_stdout: true)
            end)

          assert_eq!(code, 0, "generate_sbom_cbom.sh run #{i} exit code (#{String.trim(output)})")
          us
        end

      fmt_stats("generate_sbom_cbom.sh (env -i)", stats(samples))

      raw = File.read!(out_file)
      {decode_us, decoded} = measure_us(fn -> :json.decode(raw) end)
      IO.puts("  :json.decode/1 latency: #{decode_us} us (#{byte_size(raw)} bytes)")

      assert_eq!(decoded["bomFormat"], "CycloneDX", "bomFormat")
      assert_eq!(decoded["specVersion"], "1.6", "specVersion")
      assert_eq!(decoded["version"], 1, "version")

      props =
        decoded["metadata"]["component"]["properties"]
        |> Map.new(fn %{"name" => k, "value" => v} -> {k, v} end)

      assert_eq!(props["smalt:key_custody_level"], "PHASE0_WORKSTATION", "key_custody_level")
      assert_eq!(props["smalt:ga_eligible"], "false", "ga_eligible")
      assert_eq!(props["smalt:fips_140_3_cmvp_validated"], "false", "fips_140_3_cmvp_validated")

      lock_digest = props["smalt:mix_lock_digest"]
      assert!(String.starts_with?(lock_digest, "ni:///sha-512;"), "mix_lock_digest prefix")
      assert_eq!(byte_size(lock_digest), 100, "mix_lock_digest length")

      policy_digest = props["smalt:exposure_policy_digest"]
      assert!(is_binary(policy_digest) and policy_digest != "", "exposure_policy_digest present")

      components = decoded["components"]
      assert!(is_list(components) and length(components) >= 2, "components non-empty")

      IO.puts(
        "  verified CycloneDX 1.6 | ga_eligible=#{props["smalt:ga_eligible"]} " <>
          "| fips_140_3_cmvp_validated=#{props["smalt:fips_140_3_cmvp_validated"]} " <>
          "| mix_lock_digest_len=#{byte_size(lock_digest)}"
      )
    after
      File.rm_rf!(tmp_dir)
    end
  end

  ## 3. seal_exposure_policy.sh latency & 100-char ni:///sha-512; check

  defp bench_seal_exposure_policy do
    IO.puts("[3/3] seal_exposure_policy.sh latency & 100-char ni:///sha-512; check")

    tmp_dir = Path.join(System.tmp_dir!(), "jtbd_armstrong10_seal_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)
    out_toml = Path.join(tmp_dir, "exposure_policy.toml")

    try do
      runs = 5

      {samples, last_out} =
        Enum.reduce(1..runs, {[], ""}, fn i, {acc, _} ->
          {us, {output, code}} =
            measure_us(fn ->
              System.cmd("env", ["-i" | @env_i] ++ [@seal_sh, @seal_ttl, out_toml],
                stderr_to_stdout: true
              )
            end)

          assert_eq!(code, 0, "seal_exposure_policy.sh run #{i} exit code (#{String.trim(output)})")
          {[us | acc], output}
        end)

      fmt_stats("seal_exposure_policy.sh (env -i)", stats(Enum.reverse(samples)))

      toml = File.read!(out_toml)
      stat = File.stat!(out_toml)
      mode = Bitwise.band(stat.mode, 0o777)
      assert_eq!(mode, 0o444, "output TOML mode 0444")

      [_, toml_digest] = Regex.run(~r/^source_graph_sha512\s*=\s*"([^"]+)"/m, toml)
      [_, stdout_digest] = Regex.run(~r/^PASS \[0xE882\]: (ni:\/\/\/sha-512;[A-Za-z0-9_-]+)/m, last_out)

      assert_eq!(toml_digest, stdout_digest, "stdout digest matches TOML digest")
      assert!(String.starts_with?(toml_digest, "ni:///sha-512;"), "digest prefix ni:///sha-512;")
      assert_eq!(byte_size(toml_digest), 100, "digest length 100 chars")
      assert!(Regex.match?(~r/^ni:\/\/\/sha-512;[A-Za-z0-9_-]{86}$/, toml_digest), "digest base64url charset")

      assert!(String.contains?(toml, "blank_nodes = 0"), "TOML blank_nodes = 0")
      assert!(String.contains?(toml, "private_http_iris = 0"), "TOML private_http_iris = 0")
      assert!(String.contains?(toml, "ga_eligible = false"), "TOML ga_eligible = false")

      IO.puts("  digest=#{toml_digest}")
      IO.puts("  len=#{byte_size(toml_digest)} | mode=#{Integer.to_string(mode, 8)} | checks=PASS")
    after
      if File.exists?(out_toml), do: File.chmod!(out_toml, 0o644)
      File.rm_rf!(tmp_dir)
    end
  end
end

JtbdBench.run()
