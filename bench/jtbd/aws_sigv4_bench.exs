# Self-contained JTBD Benchmark: AWS SigV4 Request Signing & Verification (JTBD-Armstrong-09)
#
# Run with:
#   elixir bench/jtbd/aws_sigv4_bench.exs

# Provide a minimal Plug.Conn shim when executed standalone outside Mix.
unless Code.ensure_loaded?(Plug.Conn) do
  defmodule Plug.Conn do
    defstruct method: "GET", request_path: "/", query_string: "", req_headers: []

    # Match real Plug.Conn.get_req_header/2: exact case-sensitive binary match.
    def get_req_header(%__MODULE__{req_headers: headers}, key) when is_binary(key) do
      for {^key, value} <- headers, do: value
    end
  end
end

sigv4_path = Path.expand("../../lib/smalt/aws/sigv4.ex", __DIR__)
Code.compile_file(sigv4_path)

alias Smalt.AWS.SigV4

defmodule SigV4Bench do
  @amz_date "20260101T000000Z"
  @now 1_767_225_600
  @akid "AKIDBENCH"
  @secret "secretBenchKeyForSigV4JTBD"
  @creds %{@akid => @secret}
  @region "us-east-1"

  def run do
    IO.puts("=== JTBD-Armstrong-09: AWS SigV4 Benchmark ===")
    IO.puts("Elixir: #{System.version()} | OTP: #{System.otp_release()}")
    IO.puts("Module: #{SigV4} compiled via Code.compile_file(#{inspect(Path.expand("../../lib/smalt/aws/sigv4.ex", __DIR__))})")
    IO.puts("")

    assertions = run_assertions()
    IO.puts("Assertions passed: #{assertions}")
    IO.puts("")

    benchmarks = [
      {"sign (s3, single-encoded '/a b')", 5_000, 500, fn ->
        SigV4.sign(%{
          method: "PUT",
          path: "/a b",
          query: "x=1&a=2",
          headers: [{"host", "bucket.s3.amazonaws.com"}, {"x-amz-date", @amz_date}],
          body: "hello world",
          access_key_id: @akid,
          secret: @secret,
          region: @region,
          service: "s3",
          amz_date: @amz_date
        })
      end},
      {"sign (sqs, double-encoded '/a b')", 5_000, 500, fn ->
        SigV4.sign(%{
          method: "POST",
          path: "/a b",
          query: "Action=SendMessage&Version=2012-11-05",
          headers: [{"host", "sqs.us-east-1.amazonaws.com"}, {"x-amz-date", @amz_date}],
          body: "payload",
          access_key_id: @akid,
          secret: @secret,
          region: @region,
          service: "sqs",
          amz_date: @amz_date
        })
      end},
      {"sign (empty path '' + nil body)", 5_000, 500, fn ->
        SigV4.sign(%{
          method: "GET",
          path: "",
          query: "",
          headers: [{"host", "bucket.s3.amazonaws.com"}, {"x-amz-date", @amz_date}],
          body: nil,
          access_key_id: @akid,
          secret: @secret,
          region: @region,
          service: "s3",
          amz_date: @amz_date
        })
      end},
      {"verify (valid s3 request)", 5_000, 500,
        build_valid_verify_fn("PUT", "/a b", "x=1&a=2", "hello world", "s3")},
      {"verify (valid sqs double-encoded)", 5_000, 500,
        build_valid_verify_fn("POST", "/a b", "a=1&b=2", "payload", "sqs")},
      {"verify (tampered signature refused)", 5_000, 500,
        build_tampered_sig_fn()},
      {"verify (tampered body w/ sha256 hdr refused)", 5_000, 500,
        build_tampered_body_fn()},
      {"verify (short credential date refused)", 5_000, 500,
        build_short_date_fn()},
      {"verify (clock-skew >900s refused)", 5_000, 500,
        build_clock_skew_fn()}
    ]

    IO.puts(String.pad_trailing("Benchmark", 46) <>
      String.pad_leading("ops/sec", 12) <>
      String.pad_leading("p50 µs", 10) <>
      String.pad_leading("p95 µs", 10) <>
      String.pad_leading("p99 µs", 10))
    IO.puts(String.duplicate("-", 88))

    for {name, iters, warmup, fun} <- benchmarks do
      {ops_sec, p50, p95, p99} = bench(iters, warmup, fun)
      IO.puts(
        String.pad_trailing(name, 46) <>
          String.pad_leading(:erlang.float_to_binary(ops_sec, decimals: 1), 12) <>
          String.pad_leading(:erlang.float_to_binary(p50, decimals: 2), 10) <>
          String.pad_leading(:erlang.float_to_binary(p95, decimals: 2), 10) <>
          String.pad_leading(:erlang.float_to_binary(p99, decimals: 2), 10)
      )
    end
  end

  defp bench(iters, warmup, fun) do
    for _ <- 1..warmup, do: fun.()

    t_start = System.monotonic_time(:nanosecond)

    samples =
      for _ <- 1..iters do
        t0 = System.monotonic_time(:nanosecond)
        _ = fun.()
        t1 = System.monotonic_time(:nanosecond)
        (t1 - t0) / 1000.0
      end

    t_end = System.monotonic_time(:nanosecond)
    total_s = max((t_end - t_start) / 1_000_000_000.0, 1.0e-9)
    ops_sec = iters / total_s

    sorted = Enum.sort(samples)
    {ops_sec, percentile(sorted, 0.50), percentile(sorted, 0.95), percentile(sorted, 0.99)}
  end

  defp percentile(sorted, p) do
    n = length(sorted)
    idx = min(max(trunc(Float.ceil(p * n)) - 1, 0), n - 1)
    Enum.at(sorted, idx)
  end

  defp assert_eq!(actual, expected, label, count) do
    if actual === expected do
      count + 1
    else
      raise "Assertion failed (#{label}): expected #{inspect(expected)}, got #{inspect(actual)}"
    end
  end

  defp assert_true!(val, label, count) do
    if val do
      count + 1
    else
      raise "Assertion failed (#{label}): expected truthy, got #{inspect(val)}"
    end
  end

  defp make_conn(method, path, qs, body, service, opts \\ []) do
    amz_date = Keyword.get(opts, :amz_date, @amz_date)
    secret = Keyword.get(opts, :secret, @secret)
    include_ph = Keyword.get(opts, :include_payload_hash, false)
    ph = Keyword.get(opts, :payload_hash, SigV4.sha256_hex(body || ""))

    base_headers = [{"host", "localhost"}, {"x-amz-date", amz_date}]
    headers = if include_ph, do: base_headers ++ [{"x-amz-content-sha256", ph}], else: base_headers

    auth =
      SigV4.sign(%{
        method: method,
        path: path,
        query: qs,
        headers: headers,
        body: body,
        payload_hash: if(include_ph, do: ph, else: nil),
        access_key_id: @akid,
        secret: secret,
        region: @region,
        service: service,
        amz_date: amz_date
      })

    %Plug.Conn{
      method: method,
      request_path: path,
      query_string: qs,
      req_headers: headers ++ [{"authorization", auth}]
    }
  end

  defp build_valid_verify_fn(method, path, qs, body, service) do
    c = make_conn(method, path, qs, body, service)
    fn -> SigV4.verify(c, body, @creds, now: @now) end
  end

  defp build_tampered_sig_fn do
    c = make_conn("PUT", "/a b", "", "hello", "s3")
    tampered_headers =
      Enum.map(c.req_headers, fn
        {"authorization", auth} -> {"authorization", String.slice(auth, 0..-2//1) <> flip_hex(String.last(auth))}
        pair -> pair
      end)
    tc = %{c | req_headers: tampered_headers}
    fn -> SigV4.verify(tc, "hello", @creds, now: @now) end
  end

  defp build_tampered_body_fn do
    c = make_conn("PUT", "/a b", "", "hello", "s3", include_payload_hash: true)
    fn -> SigV4.verify(c, "hello!", @creds, now: @now) end
  end

  defp build_short_date_fn do
    c = make_conn("GET", "/item", "", "", "s3")
    short_headers =
      Enum.map(c.req_headers, fn
        {"authorization", auth} ->
          {"authorization", String.replace(auth, "20260101/", "2026/")}
        pair -> pair
      end)
    sc = %{c | req_headers: short_headers}
    fn -> SigV4.verify(sc, "", @creds, now: @now) end
  end

  defp build_clock_skew_fn do
    c = make_conn("GET", "/item", "", "", "s3")
    fn -> SigV4.verify(c, "", @creds, now: @now + 901) end
  end

  defp flip_hex("0"), do: "1"
  defp flip_hex(_), do: "0"

  defp run_assertions do
    n = 0
    empty_sha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    # 1. S3 single-encoded vs non-S3 double-encoded canonical paths
    cr_s3 = SigV4.canonical_request("GET", "/a b", "", [{"host", "h"}], ["host"], empty_sha, "s3")
    cr_sqs = SigV4.canonical_request("GET", "/a b", "", [{"host", "h"}], ["host"], empty_sha, "sqs")
    n = assert_eq!(Enum.at(String.split(cr_s3, "\n"), 1), "/a%20b", "s3 single-encoded path", n)
    n = assert_eq!(Enum.at(String.split(cr_sqs, "\n"), 1), "/a%2520b", "non-s3 double-encoded path", n)

    c_s3 = make_conn("GET", "/a b", "", "", "s3")
    c_sqs = make_conn("GET", "/a b", "", "", "sqs")
    n = assert_eq!(SigV4.verify(c_s3, "", @creds, now: @now), {:ok, @akid}, "verify s3 '/a b'", n)
    n = assert_eq!(SigV4.verify(c_sqs, "", @creds, now: @now), {:ok, @akid}, "verify sqs '/a b'", n)

    # 2. Empty path normalization ("" -> "/") and nil body safety
    cr_empty_s3 = SigV4.canonical_request("GET", "", "", [{"host", "h"}], ["host"], empty_sha, "s3")
    cr_empty_sqs = SigV4.canonical_request("GET", "", "", [{"host", "h"}], ["host"], empty_sha, "sqs")
    n = assert_eq!(Enum.at(String.split(cr_empty_s3, "\n"), 1), "/", "empty path s3 -> /", n)
    n = assert_eq!(Enum.at(String.split(cr_empty_sqs, "\n"), 1), "/", "empty path sqs -> /", n)

    auth_nil_body =
      SigV4.sign(%{
        method: "GET",
        path: "",
        query: "",
        headers: [{"host", "localhost"}, {"x-amz-date", @amz_date}],
        body: nil,
        access_key_id: @akid,
        secret: @secret,
        region: @region,
        service: "s3",
        amz_date: @amz_date
      })

    auth_empty_body =
      SigV4.sign(%{
        method: "GET",
        path: "/",
        query: "",
        headers: [{"host", "localhost"}, {"x-amz-date", @amz_date}],
        body: "",
        access_key_id: @akid,
        secret: @secret,
        region: @region,
        service: "s3",
        amz_date: @amz_date
      })

    n = assert_eq!(auth_nil_body, auth_empty_body, "sign empty path + nil body == '/' + ''", n)

    c_nil = make_conn("GET", "", "", nil, "s3")
    n = assert_eq!(SigV4.verify(c_nil, "", @creds, now: @now), {:ok, @akid}, "verify empty path w/ ''", n)
    n = assert_eq!(SigV4.verify(c_nil, nil, @creds, now: @now), {:ok, @akid}, "verify empty path w/ nil body", n)

    # 3. Constant-time signature & payload-hash verification
    # AWS official GET-object vector
    aws_auth =
      SigV4.sign(%{
        method: "GET",
        path: "/test.txt",
        query: "",
        headers: [
          {"host", "examplebucket.s3.amazonaws.com"},
          {"range", "bytes=0-9"},
          {"x-amz-content-sha256", empty_sha},
          {"x-amz-date", "20130524T000000Z"}
        ],
        payload_hash: empty_sha,
        access_key_id: "AKIAIOSFODNN7EXAMPLE",
        secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
        region: "us-east-1",
        service: "s3",
        amz_date: "20130524T000000Z"
      })

    n =
      assert_true!(
        String.ends_with?(aws_auth, "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"),
        "AWS official S3 vector signature",
        n
      )

    # UNSIGNED-PAYLOAD & STREAMING-* payload headers accepted
    c_unsigned = make_conn("PUT", "/obj", "", "anything", "s3", include_payload_hash: true, payload_hash: "UNSIGNED-PAYLOAD")
    n = assert_eq!(SigV4.verify(c_unsigned, "different-body", @creds, now: @now), {:ok, @akid}, "UNSIGNED-PAYLOAD accepts different body", n)
    tampered_unsigned_hdrs =
      Enum.map(c_unsigned.req_headers, fn
        {"authorization", auth} -> {"authorization", String.slice(auth, 0..-2//1) <> flip_hex(String.last(auth))}
        pair -> pair
      end)
    n = assert_eq!(SigV4.verify(%{c_unsigned | req_headers: tampered_unsigned_hdrs}, "different-body", @creds, now: @now), {:error, :mismatch}, "UNSIGNED-PAYLOAD tampered sig refused", n)
    hdrs_no_ph = [{"host", "localhost"}, {"x-amz-date", @amz_date}]
    auth_unsigned_no_hdr =
      SigV4.sign(%{
        method: "PUT",
        path: "/obj",
        query: "",
        headers: hdrs_no_ph,
        body: "anything",
        payload_hash: "UNSIGNED-PAYLOAD",
        access_key_id: @akid,
        secret: @secret,
        region: @region,
        service: "s3",
        amz_date: @amz_date
      })
    c_unsigned_no_hdr = %Plug.Conn{
      method: "PUT",
      request_path: "/obj",
      query_string: "",
      req_headers: hdrs_no_ph ++ [{"authorization", auth_unsigned_no_hdr}]
    }
    n = assert_eq!(SigV4.verify(c_unsigned_no_hdr, "anything", @creds, now: @now), {:error, :mismatch}, "UNSIGNED-PAYLOAD w/o header refused", n)
    c_stream = make_conn("PUT", "/obj", "", "chunked", "s3", include_payload_hash: true, payload_hash: "STREAMING-AWS4-HMAC-SHA256-PAYLOAD")
    n = assert_eq!(SigV4.verify(c_stream, "chunked", @creds, now: @now), {:ok, @akid}, "STREAMING-* accepted", n)

    # 4. Tampered signature / body / payload-hash refusal
    n = assert_eq!(build_tampered_sig_fn().(), {:error, :mismatch}, "tampered signature refused", n)
    n = assert_eq!(build_tampered_body_fn().(), {:error, :mismatch}, "tampered body w/ sha256 header refused", n)

    c_body_no_hdr = make_conn("PUT", "/obj", "", "orig", "s3")
    n = assert_eq!(SigV4.verify(c_body_no_hdr, "tampered", @creds, now: @now), {:error, :mismatch}, "tampered body w/o header refused", n)

    c_bad_ph = make_conn("PUT", "/obj", "", "orig", "s3", include_payload_hash: true, payload_hash: empty_sha)
    n = assert_eq!(SigV4.verify(c_bad_ph, "orig", @creds, now: @now), {:error, :mismatch}, "mismatched x-amz-content-sha256 refused", n)

    # 5. Short credential date prefix refusal
    n = assert_eq!(build_short_date_fn().(), {:error, :mismatch}, "short credential date prefix refused", n)

    # 6. Clock-skew refusal (boundary 900 ok, expired/future 901s refused, custom max_skew)
    c_skew = make_conn("GET", "/item", "", "", "s3")
    n = assert_eq!(SigV4.verify(c_skew, "", @creds, now: @now + 900), {:ok, @akid}, "clock-skew expired +900s accepted", n)
    n = assert_eq!(SigV4.verify(c_skew, "", @creds, now: @now - 900), {:ok, @akid}, "clock-skew future -900s accepted", n)
    n = assert_eq!(SigV4.verify(c_skew, "", @creds, now: @now + 901), {:error, :mismatch}, "clock-skew expired (now=@now+901) refused", n)
    n = assert_eq!(SigV4.verify(c_skew, "", @creds, now: @now - 901), {:error, :mismatch}, "clock-skew future x-amz-date (+901s ahead of now) refused", n)
    n = assert_eq!(SigV4.verify(c_skew, "", @creds, now: @now + 61, max_skew: 60), {:error, :mismatch}, "custom max_skew refused", n)
    n = assert_eq!(SigV4.verify(c_skew, "", @creds, now: @now + 999_999, max_skew: :infinity), {:ok, @akid}, "infinity max_skew accepted", n)

    # 7. Missing / unknown key / malformed auth
    n = assert_eq!(SigV4.verify(%Plug.Conn{method: "GET", request_path: "/"}, "", @creds, now: @now), {:error, :missing}, "missing auth refused", n)
    n = assert_eq!(SigV4.verify(c_skew, "", %{}, now: @now), {:error, :unknown_key}, "unknown key refused", n)
    n = assert_eq!(SigV4.verify(%Plug.Conn{method: "GET", request_path: "/", req_headers: [{"authorization", "Bearer foo"}]}, "", @creds, now: @now), {:error, :malformed}, "malformed auth refused", n)

    # 8. Real Plug.Conn case-sensitivity & duplicate header refusal
    auth_skew = c_skew.req_headers |> List.keyfind("authorization", 0) |> elem(1)
    c_mixed = %Plug.Conn{
      method: "GET",
      request_path: "/item",
      query_string: "",
      req_headers: [{"Host", "localhost"}, {"X-Amz-Date", @amz_date}, {"Authorization", auth_skew}]
    }
    n = assert_eq!(SigV4.verify(c_mixed, "", @creds, now: @now), {:error, :missing}, "mixed-case headers refused (real Plug.Conn semantics)", n)
    n = assert_eq!(SigV4.verify(%{c_skew | req_headers: c_skew.req_headers ++ [{"authorization", auth_skew}]}, "", @creds, now: @now), {:error, :malformed}, "duplicate authorization refused", n)
    n = assert_eq!(SigV4.verify(%{c_skew | req_headers: c_skew.req_headers ++ [{"x-amz-date", @amz_date}]}, "", @creds, now: @now), {:error, :malformed}, "duplicate x-amz-date refused", n)
    ph_hello = SigV4.sha256_hex("hello")
    c_dup_ph_base = make_conn("PUT", "/item", "", "hello", "s3", include_payload_hash: true, payload_hash: ph_hello)
    c_dup_ph = %{c_dup_ph_base | req_headers: c_dup_ph_base.req_headers ++ [{"x-amz-content-sha256", "UNSIGNED-PAYLOAD"}]}
    n = assert_eq!(SigV4.verify(c_dup_ph, "hello", @creds, now: @now), {:error, :malformed}, "duplicate x-amz-content-sha256 refused", n)

    # 9. Duplicate query params & percent-encoding (+, ~, %7E, %2F, %2B, %20)
    n = assert_eq!(SigV4.canonical_query("a=2&a=1&b=3&a=0"), "a=0&a=1&a=2&b=3", "duplicate query params sorted by key then value", n)
    n = assert_eq!(SigV4.canonical_query("a=&a=1"), "a=&a=1", "duplicate query param empty value sorts first", n)
    n = assert_eq!(SigV4.canonical_query("k=a+b&m=~&n=%7E&p=%2F&q=%2B"), "k=a%20b&m=~&n=~&p=%2F&q=%2B", "query percent-encoding + ~ %7E %2F %2B", n)
    cr_s3_pct = SigV4.canonical_request("GET", "/a%2Fb/c~d/e+f/g%20h", "", [{"host", "h"}], ["host"], empty_sha, "s3")
    cr_sqs_pct = SigV4.canonical_request("GET", "/a%2Fb/c~d/e+f/g%20h", "", [{"host", "h"}], ["host"], empty_sha, "sqs")
    n = assert_eq!(Enum.at(String.split(cr_s3_pct, "\n"), 1), "/a%2Fb/c~d/e%2Bf/g%20h", "s3 path %2F ~ + %20", n)
    n = assert_eq!(Enum.at(String.split(cr_sqs_pct, "\n"), 1), "/a%252Fb/c~d/e%252Bf/g%2520h", "sqs path %2F ~ + %20 double-encoded", n)

    # 10. Wrong region / service / access key refused
    replace_auth = fn conn, from, to ->
      hdrs =
        Enum.map(conn.req_headers, fn
          {"authorization", a} -> {"authorization", String.replace(a, from, to)}
          pair -> pair
        end)
      %{conn | req_headers: hdrs}
    end
    n = assert_eq!(SigV4.verify(replace_auth.(c_skew, "/us-east-1/", "/eu-west-1/"), "", @creds, now: @now), {:error, :mismatch}, "wrong region refused", n)
    n = assert_eq!(SigV4.verify(replace_auth.(c_skew, "/s3/", "/sqs/"), "", @creds, now: @now), {:error, :mismatch}, "wrong service refused", n)
    n = assert_eq!(SigV4.verify(replace_auth.(c_skew, @akid <> "/", "OTHERKEY/"), "", @creds, now: @now), {:error, :unknown_key}, "wrong access key (unknown) refused", n)
    n = assert_eq!(SigV4.verify(replace_auth.(c_skew, @akid <> "/", "OTHERKEY/"), "", Map.put(@creds, "OTHERKEY", "otherSecret"), now: @now), {:error, :mismatch}, "wrong access key (known, wrong secret) refused", n)

    n
  end
end

SigV4Bench.run()
