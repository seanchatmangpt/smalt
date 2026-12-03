defmodule Smalt.AWS.SigV4SkewTest do
  use ExUnit.Case, async: true

  import Plug.Test, only: [conn: 3]

  alias Smalt.AWS.SigV4

  @akid "AKIDSKEW"
  @secret "secretSkew"
  @creds %{@akid => @secret}
  @region "us-east-1"
  @service "sqs"
  @host "localhost"
  @path "/queue/skew"

  # Skew is enforced at sigv4.ex check_headers/3 (abs(now - t) <= max_skew,
  # default 900s), so no case below is EXPECTED-FAIL.

  defp amz_date(unix) do
    unix |> DateTime.from_unix!() |> Calendar.strftime("%Y%m%dT%H%M%SZ")
  end

  defp signed_conn(unix, signed_extra \\ true) do
    date = amz_date(unix)

    base = [{"host", @host}]
    signed_headers = if signed_extra, do: base ++ [{"x-amz-date", date}], else: base

    auth =
      SigV4.sign(%{
        method: "GET",
        path: @path,
        query: "",
        headers: signed_headers,
        body: "",
        access_key_id: @akid,
        secret: @secret,
        region: @region,
        service: @service,
        amz_date: date
      })

    # Plug refuses put_req_header("host", _): set the host through the struct.
    c = conn(:get, @path, nil)

    %{
      c
      | host: @host,
        req_headers: [
          {"host", @host},
          {"x-amz-date", date},
          {"authorization", auth}
        ]
    }
  end

  # config/test.exs sets :sigv4_max_skew to :infinity; the production bound
  # (900s) is the law under test, so every verify call pins it explicitly.
  test "current date is accepted (real clock)" do
    c = signed_conn(System.system_time(:second))
    assert {:ok, @akid} = SigV4.verify(c, "", @creds, max_skew: 900)
  end

  test "current date is accepted (injected now)" do
    now = 1_800_000_000
    assert {:ok, @akid} = SigV4.verify(signed_conn(now), "", @creds, now: now, max_skew: 900)
  end

  test "date at the skew boundary is accepted, one second beyond is refused" do
    now = 1_800_000_000
    assert {:ok, @akid} = SigV4.verify(signed_conn(now - 900), "", @creds, now: now, max_skew: 900)
    assert {:error, :mismatch} = SigV4.verify(signed_conn(now - 901), "", @creds, now: now, max_skew: 900)
  end

  test "date 1h in the past is refused" do
    now = System.system_time(:second)
    assert {:error, :mismatch} = SigV4.verify(signed_conn(now - 3600), "", @creds, max_skew: 900)
  end

  test "date 1h in the future is refused" do
    now = System.system_time(:second)
    assert {:error, :mismatch} = SigV4.verify(signed_conn(now + 3600), "", @creds, max_skew: 900)
  end

  test "x-amz-date absent from SignedHeaders is refused even with a valid signature" do
    now = System.system_time(:second)
    c = signed_conn(now, false)
    assert {:error, :mismatch} = SigV4.verify(c, "", @creds, max_skew: 900)
  end
end
