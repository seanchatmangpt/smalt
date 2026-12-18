# JTBD-Armstrong-10: Cross-Product Operational Readiness Benchmark
# Self-contained Elixir benchmark (stdlib + OTP 27+ :json only).
#
# Run:
#   elixir /Users/sac/smalt/bench/jtbd/cluster_health_cbom_bench.exs

defmodule JtbdBench do
  @root Path.expand("../..", __DIR__)
  @cluster_ex Path.join(@root, "lib/smalt/cluster.ex")
  @mix_lock Path.join(@root, "mix.lock")
  @cbom_sh Path.join(@root, "scripts/generate_sbom_cbom.sh")
  @seal_sh Path.join(@root, "adapters/exposure_lens/bin/seal_exposure_policy.sh")
  @seal_ttl Path.join(@root, "adapters/exposure_lens/schema/exposure_policy.ttl")
  @committed_policy_toml Path.join(@root, "adapters/exposure_lens/generated/exposure_policy.toml")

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

  ## Timing helpers (nanosecond monotonic clock; zero fabricated min/max)

  defp measure_ns(fun) do
    t0 = System.monotonic_time(:nanosecond)
    result = fun.()
    t1 = System.monotonic_time(:nanosecond)
    {t1 - t0, result}
  end

  defp stats_ns(samples_ns, ops_per_sample \\ 1) do
    n_samples = length(samples_ns)
    total_ns = Enum.sum(samples_ns)
    total_ops = n_samples * ops_per_sample
    per_op_ns = Enum.map(samples_ns, &(&1 / ops_per_sample))
    avg_ns = total_ns / total_ops
    min_ns = Enum.min(per_op_ns)
    max_ns = Enum.max(per_op_ns)
    ops_per_sec = if total_ns > 0, do: total_ops * 1_000_000_000 / total_ns, else: 0.0

    %{
      n: total_ops,
      batches: n_samples,
      batch_size: ops_per_sample,
      total_ns: total_ns,
      avg_us: avg_ns / 1000.0,
      min_us: min_ns / 1000.0,
      max_us: max_ns / 1000.0,
      ops_sec: ops_per_sec
    }
  end

  defp bench_batched(batches, batch_size, fun) do
    samples_ns =
      for _ <- 1..batches do
        {ns, _} =
          measure_ns(fn ->
            for _ <- 1..batch_size, do: fun.()
          end)

        ns
      end

    s = stats_ns(samples_ns, batch_size)
    assert!(s.min_us > 0.0, "batch min_us must be > 0 (got #{s.min_us})")
    assert!(s.min_us <= s.avg_us and s.avg_us <= s.max_us, "timing invariant min <= avg <= max")
    s
  end

  defp fmt_stats(label, s) do
    batch_info =
      if s.batches > 1 and s.batch_size > 1 do
        " (#{s.batches}x#{s.batch_size})"
      else
        ""
      end

    IO.puts(
      "  #{label}: n=#{s.n}#{batch_info} | avg=#{Float.round(s.avg_us, 3)} us (#{Float.round(s.avg_us / 1000, 3)} ms) " <>
        "| min=#{Float.round(s.min_us, 3)} us | max=#{Float.round(s.max_us, 3)} us | throughput=#{Float.round(s.ops_sec, 1)} ops/sec"
    )
  end

  defp read_committed_policy_digest! do
    toml = File.read!(@committed_policy_toml)

    case Regex.run(~r/^source_graph_sha512\s*=\s*"([^"]+)"/m, toml) do
      [_, digest] ->
        assert_valid_ni_sha512!(digest, "committed exposure_policy.toml source_graph_sha512")
        digest

      _ ->
        raise "ASSERTION FAILED: missing source_graph_sha512 in #{@committed_policy_toml}"
    end
  end

  defp assert_valid_ni_sha512!(digest, label) do
    assert!(is_binary(digest), "#{label} must be binary")
    assert!(String.starts_with?(digest, "ni:///sha-512;"), "#{label} prefix ni:///sha-512;")
    assert_eq!(byte_size(digest), 100, "#{label} length 100 chars")
    assert!(Regex.match?(~r/^ni:\/\/\/sha-512;[A-Za-z0-9_-]{86}$/, digest), "#{label} base64url charset")
  end

  ## 1. Smalt.Cluster verdict transitions

  defp bench_cluster do
    IO.puts("[1/3] Smalt.Cluster (cluster.ex) verdict transitions")

    {compile_ns, compiled} = measure_ns(fn -> Code.compile_file(@cluster_ex) end)
    modules = Enum.map(compiled, fn {mod, _} -> mod end)
    assert!(Smalt.Cluster in modules, "Smalt.Cluster compiled from #{@cluster_ex}")
    assert!(function_exported?(Smalt.Cluster, :cluster_status, 0), "cluster_status/0 exported")
    assert!(function_exported?(Smalt.Cluster, :start_link, 1), "start_link/1 exported")
    IO.puts("  compile: #{Float.round(compile_ns / 1000, 1)} us (#{Float.round(compile_ns / 1_000_000, 2)} ms)")

    # Ensure clean starting state
    stop_if_running()

    batches = 50
    batch_size = 400

    # Phase A: :disabled (real :noproc catch path; batched nanosecond wall-clock)
    s_disabled = Smalt.Cluster.cluster_status()
    assert_eq!(s_disabled.verdict, :disabled, "initial verdict")
    assert_eq!(s_disabled.enabled, false, "initial enabled")
    assert_eq!(s_disabled.joined, 0, "initial joined")
    assert_eq!(s_disabled.last_error, :not_started, "initial last_error")

    disabled_stats =
      bench_batched(batches, batch_size, fn ->
        st = Smalt.Cluster.cluster_status()
        if st.verdict != :disabled, do: raise("unexpected verdict #{inspect(st.verdict)}")
      end)

    fmt_stats("cluster_status/0 (:disabled, batch per-call)", disabled_stats)

    # Real unmocked transition: :disabled -> :joining (pre-poll) -> real DNS poll -> :degraded -> :disabled
    {real_poll_ns, {pid, st_initial, st_real_degraded}} =
      measure_ns(fn ->
        {:ok, pid} =
          Smalt.Cluster.start_link(
            enabled: true,
            dns_name: "nonexistent.invalid.example",
            poll_ms: 60_000,
            max_retries: 1
          )

        st_init = Smalt.Cluster.cluster_status()
        st = wait_for_verdict(:degraded, 5_000)
        {pid, st_init, st}
      end)

    assert!(Process.alive?(pid), "cluster GenServer alive after real poll")
    assert!(st_initial.verdict in [:joining, :degraded], "initial post-start verdict is :joining or :degraded")
    assert_eq!(st_real_degraded.verdict, :degraded, "real poll verdict")
    assert_eq!(st_real_degraded.enabled, true, "real poll enabled")
    assert!(!is_nil(st_real_degraded.last_error), "real poll recorded last_error")

    IO.puts(
      "  real transition :disabled -> #{inspect(st_initial.verdict)} -> :degraded: " <>
        "#{Float.round(real_poll_ns / 1000, 1)} us (#{Float.round(real_poll_ns / 1_000_000, 2)} ms) " <>
        "last_error=#{inspect(st_real_degraded.last_error)}"
    )

    # Steady-state :degraded reads (real GenServer state after real DNS failure)
    degraded_stats =
      bench_batched(batches, batch_size, fn ->
        st = Smalt.Cluster.cluster_status()
        if st.verdict != :degraded, do: raise("unexpected verdict #{inspect(st.verdict)}")
      end)

    fmt_stats("cluster_status/0 (:degraded, batch per-call)", degraded_stats)

    # SYNTHETIC steady-state :joining reads (uses :sys.replace_state with in_flight: true
    # to suppress background polling; NOT a real in-flight poll)
    :sys.replace_state(pid, fn s ->
      %{s | attempts: %{}, last_error: nil, in_flight: true}
    end)

    st_joining = Smalt.Cluster.cluster_status()
    assert_eq!(st_joining.verdict, :joining, "synthetic steady joining verdict")

    joining_stats =
      bench_batched(batches, batch_size, fn ->
        st = Smalt.Cluster.cluster_status()
        if st.verdict != :joining, do: raise("unexpected verdict #{inspect(st.verdict)}")
      end)

    fmt_stats("cluster_status/0 (:joining, SYNTHETIC :sys.replace_state, batch per-call)", joining_stats)

    # Stop -> :disabled
    GenServer.stop(pid, :normal)
    st_after_stop = Smalt.Cluster.cluster_status()
    assert_eq!(st_after_stop.verdict, :disabled, "post-stop verdict")

    # SYNTHETIC state-machine injection cycle benchmark:
    # Uses :sys.replace_state (in_flight: true) + fake send({:cluster_poll_done, ...}).
    # Does NOT execute real DNS resolution or real worker polling.
    cycles = 200

    cycle_samples_ns =
      for _ <- 1..cycles do
        {ns, :ok} =
          measure_ns(fn ->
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

            # Pin to :joining state synthetically (in_flight: true blocks real poll)
            :sys.replace_state(p, fn s ->
              %{s | attempts: %{}, last_error: nil, in_flight: true}
            end)

            if Smalt.Cluster.cluster_status().verdict != :joining do
              raise "expected :joining"
            end

            # Inject synthetic poll_done message (exhausted budget + fake error)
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

        ns
      end

    assert!(length(cycle_samples_ns) == cycles, "completed #{cycles} synthetic state-injection cycles")
    fmt_stats("SYNTHETIC cycle (:sys.replace_state + fake :cluster_poll_done)", stats_ns(cycle_samples_ns))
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

    committed_policy_digest = read_committed_policy_digest!()

    expected_lock_digest =
      "ni:///sha-512;" <>
        (@mix_lock |> File.read!() |> then(&:crypto.hash(:sha512, &1)) |> Base.url_encode64(padding: false))

    assert_valid_ni_sha512!(expected_lock_digest, "computed mix.lock digest")

    tmp_dir = Path.join(System.tmp_dir!(), "jtbd_armstrong10_cbom_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)
    out_file = Path.join(tmp_dir, "cbom.json")

    try do
      runs = 10

      samples_ns =
        for i <- 1..runs do
          {ns, {output, code}} =
            measure_ns(fn ->
              System.cmd("env", ["-i" | @env_i] ++ [@cbom_sh, out_file], stderr_to_stdout: true)
            end)

          assert_eq!(code, 0, "generate_sbom_cbom.sh run #{i} exit code (#{String.trim(output)})")
          ns
        end

      fmt_stats("generate_sbom_cbom.sh (env -i)", stats_ns(samples_ns))

      raw = File.read!(out_file)
      {cold_decode_ns, decoded} = measure_ns(fn -> :json.decode(raw) end)
      {warm_decode_ns, _} = measure_ns(fn -> :json.decode(raw) end)

      IO.puts(
        "  :json.decode/1 latency: cold=#{Float.round(cold_decode_ns / 1000, 3)} us " <>
          "| warm=#{Float.round(warm_decode_ns / 1000, 3)} us (#{byte_size(raw)} bytes)"
      )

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
      assert_valid_ni_sha512!(lock_digest, "cbom mix_lock_digest")
      assert_eq!(lock_digest, expected_lock_digest, "cbom mix_lock_digest matches actual mix.lock SHA-512")

      policy_digest = props["smalt:exposure_policy_digest"]
      assert_valid_ni_sha512!(policy_digest, "cbom exposure_policy_digest")
      assert_eq!(
        policy_digest,
        committed_policy_digest,
        "cbom exposure_policy_digest matches generated/exposure_policy.toml"
      )

      components = decoded["components"]
      assert!(is_list(components) and length(components) >= 2, "components non-empty")

      IO.puts(
        "  verified CycloneDX 1.6 | ga_eligible=#{props["smalt:ga_eligible"]} " <>
          "| fips_140_3_cmvp_validated=#{props["smalt:fips_140_3_cmvp_validated"]} " <>
          "| mix_lock_digest_len=#{byte_size(lock_digest)} " <>
          "| policy_digest_match=true"
      )
    after
      File.rm_rf!(tmp_dir)
    end

    assert!(!File.exists?(tmp_dir), "cbom tmp_dir cleaned up: #{tmp_dir}")
  end

  ## 3. seal_exposure_policy.sh latency & 100-char ni:///sha-512; check

  defp bench_seal_exposure_policy do
    IO.puts("[3/3] seal_exposure_policy.sh latency & 100-char ni:///sha-512; check")

    committed_policy_digest = read_committed_policy_digest!()

    tmp_dir = Path.join(System.tmp_dir!(), "jtbd_armstrong10_seal_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)
    out_toml = Path.join(tmp_dir, "exposure_policy.toml")

    try do
      runs = 5

      {samples_ns, last_out} =
        Enum.reduce(1..runs, {[], ""}, fn i, {acc, _} ->
          {ns, {output, code}} =
            measure_ns(fn ->
              System.cmd("env", ["-i" | @env_i] ++ [@seal_sh, @seal_ttl, out_toml],
                stderr_to_stdout: true
              )
            end)

          assert_eq!(code, 0, "seal_exposure_policy.sh run #{i} exit code (#{String.trim(output)})")
          {[ns | acc], output}
        end)

      fmt_stats("seal_exposure_policy.sh (env -i)", stats_ns(Enum.reverse(samples_ns)))

      toml = File.read!(out_toml)
      stat = File.stat!(out_toml)
      mode = Bitwise.band(stat.mode, 0o777)
      assert_eq!(mode, 0o444, "output TOML mode 0444")

      [_, toml_digest] = Regex.run(~r/^source_graph_sha512\s*=\s*"([^"]+)"/m, toml)
      [_, stdout_digest] = Regex.run(~r/^PASS \[0xE882\]: (ni:\/\/\/sha-512;[A-Za-z0-9_-]+)/m, last_out)

      assert_eq!(toml_digest, stdout_digest, "stdout digest matches TOML digest")
      assert_valid_ni_sha512!(toml_digest, "sealed TOML source_graph_sha512")
      assert_eq!(
        toml_digest,
        committed_policy_digest,
        "sealed TOML digest matches committed generated/exposure_policy.toml"
      )

      assert!(String.contains?(toml, "blank_nodes = 0"), "TOML blank_nodes = 0")
      assert!(String.contains?(toml, "private_http_iris = 0"), "TOML private_http_iris = 0")
      assert!(String.contains?(toml, "ga_eligible = false"), "TOML ga_eligible = false")

      IO.puts("  digest=#{toml_digest}")
      IO.puts("  len=#{byte_size(toml_digest)} | mode=#{Integer.to_string(mode, 8)} | committed_match=true | checks=PASS")
    after
      if File.exists?(out_toml), do: File.chmod!(out_toml, 0o644)
      File.rm_rf!(tmp_dir)
    end

    assert!(!File.exists?(tmp_dir), "seal tmp_dir cleaned up: #{tmp_dir}")
  end
end

JtbdBench.run()
