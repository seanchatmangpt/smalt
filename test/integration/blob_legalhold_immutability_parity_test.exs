defmodule Smalt.Integration.BlobLegalHoldImmutabilityParityTest do
  # Wire-parity tests for per-blob legal hold (PUT ?comp=legalhold) and
  # per-blob immutability (x-ms-immutability-policy-until-date / -mode)
  # through the real EgressRouter + ETS store.
  use ExUnit.Case, async: false

  @account "acct-lh-imm"

  defp call(method, path, opts \\ []) do
    headers = opts[:headers] || []
    body = opts[:body]

    headers =
      if body do
        [{"content-length", body |> byte_size() |> Integer.to_string()} | headers]
      else
        headers
      end

    conn =
      Plug.Test.conn(method, path, body)
      |> Plug.Conn.put_req_header("x-ms-version", "2021-12-02")
      |> then(fn c ->
        Enum.reduce(headers, c, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
      end)

    Smalt.EgressRouter.call(conn, [])
  end

  defp error_code(conn) do
    case Regex.run(~r/<Code>([^<]+)<\/Code>/, conn.resp_body) do
      [_, code] ->
        code

      _ ->
        case Jason.decode(conn.resp_body) do
          {:ok, %{"error" => %{"code" => code}}} -> code
          _ -> nil
        end
    end
  end

  defp uid(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp put_container(container) do
    conn = call(:put, "/#{@account}/#{container}?restype=container")
    assert conn.status in [201, 409]
    container
  end

  defp put_blob(container, blob, body, headers \\ []) do
    call(:put, "/#{@account}/#{container}/#{blob}",
      body: body,
      headers: [{"x-ms-blob-type", "BlockBlob"} | headers]
    )
  end

  defp hold_xml(flag) do
    ~s(<?xml version="1.0" encoding="utf-8"?><LegalHold><HasLegalHold>#{flag}</HasLegalHold></LegalHold>)
  end

  # ---- Per-blob legal hold (PUT ?comp=legalhold) ----

  test "per-blob legal hold: header + XML sets/clears hold, exposes x-ms-legal-hold on HEAD/GET, blocks DELETE/PUT/metadata with 409 BlobImmutableDueToLegalHold" do
    c = put_container(uid("lh"))
    assert put_blob(c, "exhibit.txt", "original").status == 201
    assert put_blob(c, "sibling.txt", "other").status == 201

    # Before hold: HEAD/GET report x-ms-legal-hold: false
    h0 = call(:head, "/#{@account}/#{c}/exhibit.txt")
    assert h0.status == 200
    assert Plug.Conn.get_resp_header(h0, "x-ms-legal-hold") == ["false"]

    # Place legal hold (Athena blob/index.mjs wire shape: header + XML body)
    on =
      call(:put, "/#{@account}/#{c}/exhibit.txt?comp=legalhold",
        headers: [{"content-type", "application/xml"}, {"x-ms-legal-hold", "true"}],
        body: hold_xml(true)
      )

    assert on.status == 200
    assert Plug.Conn.get_resp_header(on, "x-ms-legal-hold") == ["true"]

    # HEAD and GET expose x-ms-legal-hold: true
    h1 = call(:head, "/#{@account}/#{c}/exhibit.txt")
    assert h1.status == 200
    assert Plug.Conn.get_resp_header(h1, "x-ms-legal-hold") == ["true"]

    g1 = call(:get, "/#{@account}/#{c}/exhibit.txt")
    assert g1.status == 200
    assert g1.resp_body == "original"
    assert Plug.Conn.get_resp_header(g1, "x-ms-legal-hold") == ["true"]

    # DELETE blocked with 409 BlobImmutableDueToLegalHold
    del = call(:delete, "/#{@account}/#{c}/exhibit.txt")
    assert del.status == 409
    assert error_code(del) == "BlobImmutableDueToLegalHold"

    # PUT overwrite blocked with 409 BlobImmutableDueToLegalHold
    ow = put_blob(c, "exhibit.txt", "tampered")
    assert ow.status == 409
    assert error_code(ow) == "BlobImmutableDueToLegalHold"

    # PUT ?comp=metadata blocked with 409 BlobImmutableDueToLegalHold
    meta =
      call(:put, "/#{@account}/#{c}/exhibit.txt?comp=metadata",
        headers: [{"x-ms-meta-foo", "bar"}]
      )

    assert meta.status == 409
    assert error_code(meta) == "BlobImmutableDueToLegalHold"

    # PUT ?comp=properties blocked with 409 BlobImmutableDueToLegalHold
    props =
      call(:put, "/#{@account}/#{c}/exhibit.txt?comp=properties",
        headers: [{"x-ms-blob-content-type", "text/plain"}]
      )

    assert props.status == 409
    assert error_code(props) == "BlobImmutableDueToLegalHold"

    # Content intact
    assert call(:get, "/#{@account}/#{c}/exhibit.txt").resp_body == "original"

    # Hold is per-blob: sibling in same container is unaffected
    assert call(:delete, "/#{@account}/#{c}/sibling.txt").status == 202

    # Release legal hold
    off =
      call(:put, "/#{@account}/#{c}/exhibit.txt?comp=legalhold",
        headers: [{"content-type", "application/xml"}, {"x-ms-legal-hold", "false"}],
        body: hold_xml(false)
      )

    assert off.status == 200
    assert Plug.Conn.get_resp_header(off, "x-ms-legal-hold") == ["false"]

    h2 = call(:head, "/#{@account}/#{c}/exhibit.txt")
    assert h2.status == 200
    assert Plug.Conn.get_resp_header(h2, "x-ms-legal-hold") == ["false"]

    # Delete now succeeds
    assert call(:delete, "/#{@account}/#{c}/exhibit.txt").status == 202
  end

  test "per-blob legal hold: XML-only body (without x-ms-legal-hold header) sets and clears hold" do
    c = put_container(uid("lh-xml"))
    assert put_blob(c, "held.txt", "v1").status == 201

    on =
      call(:put, "/#{@account}/#{c}/held.txt?comp=legalhold",
        headers: [{"content-type", "application/xml"}],
        body: hold_xml(true)
      )

    assert on.status == 200
    assert Plug.Conn.get_resp_header(on, "x-ms-legal-hold") == ["true"]

    del = call(:delete, "/#{@account}/#{c}/held.txt")
    assert del.status == 409
    assert error_code(del) == "BlobImmutableDueToLegalHold"

    off =
      call(:put, "/#{@account}/#{c}/held.txt?comp=legalhold",
        headers: [{"content-type", "application/xml"}],
        body: hold_xml(false)
      )

    assert off.status == 200
    assert Plug.Conn.get_resp_header(off, "x-ms-legal-hold") == ["false"]

    assert call(:delete, "/#{@account}/#{c}/held.txt").status == 202
  end

  test "per-blob legal hold: header-only (no body) sets and clears hold" do
    c = put_container(uid("lh-hdr"))
    assert put_blob(c, "h.txt", "v1").status == 201

    on =
      call(:put, "/#{@account}/#{c}/h.txt?comp=legalhold",
        headers: [{"x-ms-legal-hold", "true"}]
      )

    assert on.status == 200
    assert Plug.Conn.get_resp_header(on, "x-ms-legal-hold") == ["true"]

    off =
      call(:put, "/#{@account}/#{c}/h.txt?comp=legalhold",
        headers: [{"x-ms-legal-hold", "false"}]
      )

    assert off.status == 200
    assert Plug.Conn.get_resp_header(off, "x-ms-legal-hold") == ["false"]
  end

  test "per-blob legal hold: missing blob -> 404, missing container -> 404, invalid flag -> 400" do
    c = put_container(uid("lh-err"))
    assert put_blob(c, "exists.txt", "v1").status == 201

    missing_blob =
      call(:put, "/#{@account}/#{c}/missing.txt?comp=legalhold",
        headers: [{"x-ms-legal-hold", "true"}]
      )

    assert missing_blob.status == 404
    assert error_code(missing_blob) == "BlobNotFound"

    missing_container =
      call(:put, "/#{@account}/no-such-container/x.txt?comp=legalhold",
        headers: [{"x-ms-legal-hold", "true"}]
      )

    assert missing_container.status == 404
    assert error_code(missing_container) == "ContainerNotFound"

    bad_hdr =
      call(:put, "/#{@account}/#{c}/exists.txt?comp=legalhold",
        headers: [{"x-ms-legal-hold", "maybe"}]
      )

    assert bad_hdr.status == 400
    assert error_code(bad_hdr) == "InvalidHeaderValue"

    missing_both = call(:put, "/#{@account}/#{c}/exists.txt?comp=legalhold")
    assert missing_both.status == 400
    assert error_code(missing_both) == "InvalidHeaderValue"
  end

  test "per-blob legal hold on container A does not freeze same-named blob in container B" do
    ca = put_container(uid("lha"))
    cb = put_container(uid("lhb"))
    assert put_blob(ca, "f", "a").status == 201
    assert put_blob(cb, "f", "b").status == 201

    assert call(:put, "/#{@account}/#{ca}/f?comp=legalhold",
             headers: [{"x-ms-legal-hold", "true"}]
           ).status == 200

    assert call(:delete, "/#{@account}/#{cb}/f").status == 202
    assert call(:get, "/#{@account}/#{ca}/f").resp_body == "a"
  end

  # ---- Per-blob immutability (x-ms-immutability-policy-until-date / -mode) ----

  test "per-blob immutability: PUT with x-ms-immutability-policy-until-date + Locked exposes headers on HEAD/GET and refuses DELETE/overwrite with 409" do
    c = put_container(uid("imm"))

    until_rfc1123 =
      DateTime.utc_now()
      |> DateTime.add(3600, :second)
      |> Calendar.strftime("%a, %d %b %Y %H:%M:%S GMT")

    put =
      put_blob(c, "locked.txt", "v1", [
        {"x-ms-immutability-policy-until-date", until_rfc1123},
        {"x-ms-immutability-policy-mode", "Locked"}
      ])

    assert put.status == 201

    h = call(:head, "/#{@account}/#{c}/locked.txt")
    assert h.status == 200
    assert Plug.Conn.get_resp_header(h, "x-ms-immutability-policy-until-date") == [until_rfc1123]
    assert Plug.Conn.get_resp_header(h, "x-ms-immutability-policy-mode") == ["Locked"]

    g = call(:get, "/#{@account}/#{c}/locked.txt")
    assert g.status == 200
    assert g.resp_body == "v1"
    assert Plug.Conn.get_resp_header(g, "x-ms-immutability-policy-until-date") == [until_rfc1123]
    assert Plug.Conn.get_resp_header(g, "x-ms-immutability-policy-mode") == ["Locked"]

    # DELETE refused with 409
    del = call(:delete, "/#{@account}/#{c}/locked.txt")
    assert del.status == 409

    # PUT overwrite refused with 409
    ow = put_blob(c, "locked.txt", "v2")
    assert ow.status == 409

    # PUT ?comp=metadata refused with 409
    meta =
      call(:put, "/#{@account}/#{c}/locked.txt?comp=metadata",
        headers: [{"x-ms-meta-k", "v"}]
      )

    assert meta.status == 409

    # Content intact
    assert call(:get, "/#{@account}/#{c}/locked.txt").resp_body == "v1"
  end

  test "per-blob immutability: mode without until-date returns 400 InvalidHeaders; invalid date returns 400 InvalidHeaderValue" do
    c = put_container(uid("imm-err"))

    no_until =
      put_blob(c, "bad1.txt", "v1", [
        {"x-ms-immutability-policy-mode", "Locked"}
      ])

    assert no_until.status == 400
    assert error_code(no_until) == "InvalidHeaders"

    bad_date =
      put_blob(c, "bad2.txt", "v1", [
        {"x-ms-immutability-policy-until-date", "not-a-date"},
        {"x-ms-immutability-policy-mode", "Unlocked"}
      ])

    assert bad_date.status == 400
    assert error_code(bad_date) == "InvalidHeaderValue"
  end

  # ---- User Delegation Key + User Delegation SAS ----

  test "userdelegationkey mints key; UDSAS reads target blob and refuses cross-blob, tampered sig, mutated skoid, and write" do
    c = put_container(uid("udsas"))
    assert put_blob(c, "a.txt", "body-a").status == 201
    assert put_blob(c, "b.txt", "body-b").status == 201

    now = DateTime.utc_now()
    start_s = now |> DateTime.add(-300, :second) |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    expiry_s = now |> DateTime.add(3600, :second) |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    xml =
      ~s(<?xml version="1.0"?><KeyInfo><Start>#{start_s}</Start><Expiry>#{expiry_s}</Expiry></KeyInfo>)

    kr =
      call(:post, "/#{@account}?restype=service&comp=userdelegationkey",
        headers: [{"content-type", "application/xml"}],
        body: xml
      )

    assert kr.status == 200
    field = fn tag -> Regex.run(~r/<#{tag}>([^<]*)<\/#{tag}>/, kr.resp_body) |> Enum.at(1) end
    oid = field.("SignedOid")
    tid = field.("SignedTid")
    skt = field.("SignedStart")
    ske = field.("SignedExpiry")
    sks = field.("SignedService")
    skv = field.("SignedVersion")
    val = field.("Value")
    assert oid != "" and val != ""

    raw_key = Base.decode64!(val)
    sv = "2023-11-03"
    spr = "https,http"
    canon = "/blob/#{@account}/#{c}/a.txt"

    sts =
      [
        "r", start_s, expiry_s, canon,
        oid, tid, skt, ske, sks, skv,
        "", "", "", "", spr, sv, "b",
        "", "", "", "", "", "", ""
      ]
      |> Enum.join("\n")

    sig = :crypto.mac(:hmac, :sha256, raw_key, sts) |> Base.encode64()

    qs =
      URI.encode_query(%{
        "sv" => sv, "sr" => "b", "sp" => "r", "st" => start_s, "se" => expiry_s, "spr" => spr,
        "skoid" => oid, "sktid" => tid, "skt" => skt, "ske" => ske, "sks" => sks, "skv" => skv,
        "sig" => sig
      })

    # Target blob read succeeds
    ok = call(:get, "/#{@account}/#{c}/a.txt?#{qs}")
    assert ok.status == 200
    assert ok.resp_body == "body-a"

    # Cross-blob reuse refused (401/403)
    cross = call(:get, "/#{@account}/#{c}/b.txt?#{qs}")
    assert cross.status in [401, 403]

    # Write with read-only SAS refused (403)
    wr = call(:put, "/#{@account}/#{c}/a.txt?#{qs}", headers: [{"x-ms-blob-type", "BlockBlob"}], body: "x")
    assert wr.status in [401, 403]

    # Mutated skoid refused (401/403)
    bad_skoid_qs =
      URI.encode_query(%{
        "sv" => sv, "sr" => "b", "sp" => "r", "st" => start_s, "se" => expiry_s, "spr" => spr,
        "skoid" => "00000000-0000-0000-0000-000000000000", "sktid" => tid,
        "skt" => skt, "ske" => ske, "sks" => sks, "skv" => skv, "sig" => sig
      })

    assert call(:get, "/#{@account}/#{c}/a.txt?#{bad_skoid_qs}").status in [401, 403]

    # Tampered sig refused (401/403)
    bad_sig_qs = String.replace(qs, ~r/sig=[^&]+/, "sig=AAAA")
    assert call(:get, "/#{@account}/#{c}/a.txt?#{bad_sig_qs}").status in [401, 403]
  end

  # ---- Table Storage under /{account}/Tables ----

  test "Table Storage under /{account}/Tables: create table, insert/get/delete entity, 404 after delete" do
    tname = "e2etbl#{System.unique_integer([:positive])}"
    json_hdr = [{"content-type", "application/json"}, {"accept", "application/json;odata=nometadata"}]

    mk = call(:post, "/#{@account}/Tables", headers: json_hdr, body: Jason.encode!(%{"TableName" => tname}))
    assert mk.status == 201

    ent =
      call(:post, "/#{@account}/#{tname}",
        headers: json_hdr,
        body: Jason.encode!(%{"PartitionKey" => "p", "RowKey" => "r", "v" => "one"})
      )

    assert ent.status == 201

    got = call(:get, "/#{@account}/#{tname}(PartitionKey='p',RowKey='r')", headers: json_hdr)
    assert got.status == 200
    assert Jason.decode!(got.resp_body)["v"] == "one"

    q = call(:get, "/#{@account}/#{tname}()", headers: json_hdr)
    assert q.status == 200
    assert length(Jason.decode!(q.resp_body)["value"]) == 1

    del =
      call(:delete, "/#{@account}/#{tname}(PartitionKey='p',RowKey='r')",
        headers: [{"if-match", "*"} | json_hdr]
      )

    assert del.status == 204

    gone = call(:get, "/#{@account}/#{tname}(PartitionKey='p',RowKey='r')", headers: json_hdr)
    assert gone.status == 404
  end
end
