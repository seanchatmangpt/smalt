defmodule DataPlane.CosmosWireParityTest do
  @moduledoc """
  Azure Cosmos DB wire-parity tests covering:
  1. Partition-key-scoped doc_key (same id in different partitions are distinct).
  2. Partition-scoped A-IM Incremental change feed + continuation (quoted ETag).
  3. Per-document TTL eviction (defaultTtl=-1 + doc ttl: 1).
  4. Hierarchical partition keys (MultiHash v2, 2-part keys + prefix query).
  5. Atomic transactional batch (x-ms-cosmos-is-batch-request: True, 207 rollback).
  6. Master-key signature verification in :enforce mode (lowercase verb, '+' sigs, 401 on garbage).
  """
  use ExUnit.Case, async: false

  import Plug.Test
  import Plug.Conn

  alias Smalt.DataPlane.Cosmos
  alias Smalt.EgressRouter

  @pk_hdr "x-ms-documentdb-partitionkey"
  @cosmos_key "C2y6yDjf5/R+ob0N8A7Cgv30VRDJIWEHLM+4QDU5DE2nQ9nDuVTqobD4b8mGGyPMbIZnqyMsEcaGQy67XIw/Jw=="

  defp uid(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp post_json(path, body, headers \\ []) do
    conn =
      conn(:post, path, Jason.encode!(body))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-ms-version", "2018-12-31")

    conn =
      Enum.reduce(headers, conn, fn {k, v}, acc -> put_req_header(acc, k, v) end)
      |> EgressRouter.call([])

    {conn.status, conn.resp_headers, Jason.decode!(conn.resp_body)}
  end

  defp get_json(path, headers \\ []) do
    conn =
      conn(:get, path)
      |> put_req_header("x-ms-version", "2018-12-31")

    conn =
      Enum.reduce(headers, conn, fn {k, v}, acc -> put_req_header(acc, k, v) end)
      |> EgressRouter.call([])

    {conn.status, conn.resp_headers, Jason.decode!(conn.resp_body)}
  end

  defp resp_header(headers, name) do
    case List.keyfind(headers, name, 0) do
      {_, v} -> v
      nil -> nil
    end
  end

  test "1. same id in two different partitions are distinct docs (no collision)" do
    db = uid("pkdb")
    coll = "documents"
    assert {:ok, 201, _, _} = Cosmos.create_db(db)

    assert {:ok, 201, _, _} =
             Cosmos.create_collection(db, coll, %{
               "partitionKey" => %{"paths" => ["/matterId"], "kind" => "Hash"}
             })

    hdr_a = %{@pk_hdr => ~s(["matterA"]), "x-ms-documentdb-is-upsert" => "true"}
    hdr_b = %{@pk_hdr => ~s(["matterB"]), "x-ms-documentdb-is-upsert" => "true"}

    assert {:ok, 201, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "d1", "matterId" => "matterA", "body" => "alpha"}, hdr_a)

    assert {:ok, 201, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "d1", "matterId" => "matterB", "body" => "bravo"}, hdr_b)

    assert {:ok, 200, _, %{"body" => "alpha"}} =
             Cosmos.get_doc(db, coll, "d1", %{@pk_hdr => ~s(["matterA"])})

    assert {:ok, 200, _, %{"body" => "bravo"}} =
             Cosmos.get_doc(db, coll, "d1", %{@pk_hdr => ~s(["matterB"])})

    # Deleting B's doc leaves A's doc intact
    assert {:ok, 204, _, _} = Cosmos.delete_doc(db, coll, "d1", %{@pk_hdr => ~s(["matterB"])})

    assert {:ok, 200, _, %{"body" => "alpha"}} =
             Cosmos.get_doc(db, coll, "d1", %{@pk_hdr => ~s(["matterA"])})

    assert {:ok, 404, _, _} = Cosmos.get_doc(db, coll, "d1", %{@pk_hdr => ~s(["matterB"])})
  end

  test "2. A-IM change feed is partition-scoped and supports quoted ETag continuation" do
    db = uid("cfdb")
    coll = "extras"
    assert {:ok, 201, _, _} = Cosmos.create_db(db)

    assert {:ok, 201, _, _} =
             Cosmos.create_collection(db, coll, %{
               "partitionKey" => %{"paths" => ["/matterId"], "kind" => "Hash"}
             })

    assert {:ok, 201, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "a", "matterId" => "M1", "n" => 1}, %{
               @pk_hdr => ~s(["M1"]),
               "x-ms-documentdb-is-upsert" => "true"
             })

    assert {:ok, 201, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "b", "matterId" => "M1", "n" => 1}, %{
               @pk_hdr => ~s(["M1"]),
               "x-ms-documentdb-is-upsert" => "true"
             })

    assert {:ok, 201, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "other", "matterId" => "OTHER", "n" => 9}, %{
               @pk_hdr => ~s(["OTHER"]),
               "x-ms-documentdb-is-upsert" => "true"
             })

    {200, h1, body1} =
      get_json("/dbs/#{db}/colls/#{coll}/docs", [
        {"a-im", "Incremental feed"},
        {@pk_hdr, ~s(["M1"])}
      ])

    assert Enum.sort(Enum.map(body1["Documents"], & &1["id"])) == ["a", "b"]
    cont1 = resp_header(h1, "etag") || resp_header(h1, "x-ms-continuation")
    assert is_binary(cont1) and cont1 != ""

    # Idle read with echoed quoted ETag continuation returns empty
    {200, h2, body2} =
      get_json("/dbs/#{db}/colls/#{coll}/docs", [
        {"a-im", "Incremental feed"},
        {@pk_hdr, ~s(["M1"])},
        {"if-none-match", cont1},
        {"x-ms-continuation", cont1}
      ])

    assert body2["Documents"] == []
    cont2 = resp_header(h2, "etag") || resp_header(h2, "x-ms-continuation")
    assert is_binary(cont2)

    # Update 'a' -> re-surfaces only 'a' with n=2
    assert {:ok, 200, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "a", "matterId" => "M1", "n" => 2}, %{
               @pk_hdr => ~s(["M1"]),
               "x-ms-documentdb-is-upsert" => "true"
             })

    {200, _h3, body3} =
      get_json("/dbs/#{db}/colls/#{coll}/docs", [
        {"a-im", "Incremental feed"},
        {@pk_hdr, ~s(["M1"])},
        {"if-none-match", cont2},
        {"x-ms-continuation", cont2}
      ])

    assert Enum.map(body3["Documents"], &"#{&1["id"]}:#{&1["n"]}") == ["a:2"]
  end

  test "3. per-document TTL eviction when container defaultTtl=-1" do
    db = uid("ttldb")
    coll = "documents"
    assert {:ok, 201, _, _} = Cosmos.create_db(db)

    assert {:ok, 201, _, rec} =
             Cosmos.create_collection(db, coll, %{
               "partitionKey" => %{"paths" => ["/matterId"], "kind" => "Hash"},
               "defaultTtl" => -1
             })

    assert rec["defaultTtl"] == -1

    hdr = %{@pk_hdr => ~s(["M1"]), "x-ms-documentdb-is-upsert" => "true"}

    assert {:ok, 201, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "short", "matterId" => "M1", "ttl" => 1}, hdr)

    assert {:ok, 201, _, _} =
             Cosmos.create_doc(db, coll, %{"id" => "forever", "matterId" => "M1"}, hdr)

    # Wait just over 1s for TTL=1 expiry
    Process.sleep(1100)

    assert {:ok, 404, _, _} = Cosmos.get_doc(db, coll, "short", %{@pk_hdr => ~s(["M1"])})
    assert {:ok, 200, _, %{"id" => "forever"}} = Cosmos.get_doc(db, coll, "forever", %{@pk_hdr => ~s(["M1"])})
  end

  test "4. hierarchical partition keys (MultiHash v2): distinct docs + prefix query" do
    db = uid("hpkdb")
    coll = "extras"
    assert {201, _, _} = post_json("/dbs", %{"id" => db})

    assert {201, _, coll_rec} =
             post_json("/dbs/#{db}/colls", %{
               "id" => coll,
               "partitionKey" => %{
                 "paths" => ["/tenantId", "/matterId"],
                 "kind" => "MultiHash",
                 "version" => 2
               }
             })

    assert coll_rec["partitionKey"] == %{
             "paths" => ["/tenantId", "/matterId"],
             "kind" => "MultiHash",
             "version" => 2
           }

    assert {201, _, _} =
             post_json(
               "/dbs/#{db}/colls/#{coll}/docs",
               %{"id" => "d", "tenantId" => "T1", "matterId" => "mA", "v" => "a"},
               [{@pk_hdr, ~s(["T1","mA"])}, {"x-ms-documentdb-is-upsert", "true"}]
             )

    assert {201, _, _} =
             post_json(
               "/dbs/#{db}/colls/#{coll}/docs",
               %{"id" => "d", "tenantId" => "T1", "matterId" => "mB", "v" => "b"},
               [{@pk_hdr, ~s(["T1","mB"])}, {"x-ms-documentdb-is-upsert", "true"}]
             )

    assert {200, _, %{"v" => "a"}} =
             get_json("/dbs/#{db}/colls/#{coll}/docs/d", [{@pk_hdr, ~s(["T1","mA"])}])

    assert {200, _, %{"v" => "b"}} =
             get_json("/dbs/#{db}/colls/#{coll}/docs/d", [{@pk_hdr, ~s(["T1","mB"])}])

    assert {404, _, _} =
             get_json("/dbs/#{db}/colls/#{coll}/docs/d", [{@pk_hdr, ~s(["T1","none"])}])

    # Prefix query by tenantId returns both docs
    {200, _, q_tenant} =
      post_json(
        "/dbs/#{db}/colls/#{coll}/docs",
        %{"query" => "SELECT * FROM c WHERE c.tenantId = @p0", "parameters" => [%{"name" => "@p0", "value" => "T1"}]},
        [
          {"content-type", "application/query+json"},
          {"x-ms-documentdb-isquery", "true"},
          {"x-ms-documentdb-query-enablecrosspartition", "true"}
        ]
      )

    assert Enum.sort(Enum.map(q_tenant["Documents"], & &1["v"])) == ["a", "b"]

    # Full-key query returns only mA
    {200, _, q_full} =
      post_json(
        "/dbs/#{db}/colls/#{coll}/docs",
        %{
          "query" => "SELECT * FROM c WHERE c.tenantId = @p0 AND c.matterId = @p1",
          "parameters" => [%{"name" => "@p0", "value" => "T1"}, %{"name" => "@p1", "value" => "mA"}]
        },
        [
          {"content-type", "application/query+json"},
          {"x-ms-documentdb-isquery", "true"},
          {@pk_hdr, ~s(["T1","mA"])}
        ]
      )

    assert Enum.map(q_full["Documents"], & &1["v"]) == ["a"]
  end

  test "5. atomic transactional batch: 200 on success, 207 + full rollback on conflict" do
    db = uid("batchdb")
    coll = "extras"
    assert {201, _, _} = post_json("/dbs", %{"id" => db})

    assert {201, _, _} =
             post_json("/dbs/#{db}/colls", %{
               "id" => coll,
               "partitionKey" => %{"paths" => ["/matterId"], "kind" => "Hash"}
             })

    batch_headers = [
      {@pk_hdr, ~s(["M1"])},
      {"x-ms-cosmos-is-batch-request", "True"},
      {"x-ms-cosmos-batch-atomic", "True"},
      {"x-ms-cosmos-batch-continue-on-error", "False"}
    ]

    {200, _, res1} =
      post_json(
        "/dbs/#{db}/colls/#{coll}/docs",
        [
          %{"operationType" => "Create", "resourceBody" => %{"id" => "b1", "matterId" => "M1", "n" => 1}},
          %{"operationType" => "Create", "resourceBody" => %{"id" => "b2", "matterId" => "M1", "n" => 2}}
        ],
        batch_headers
      )

    assert Enum.map(res1, & &1["statusCode"]) == [201, 201]
    assert {200, _, %{"n" => 1}} = get_json("/dbs/#{db}/colls/#{coll}/docs/b1", [{@pk_hdr, ~s(["M1"])}])
    assert {200, _, %{"n" => 2}} = get_json("/dbs/#{db}/colls/#{coll}/docs/b2", [{@pk_hdr, ~s(["M1"])}])

    # Failing op at index 1 (duplicate Create b1 -> 409) must roll back fresh b3 at index 0
    {207, _, res2} =
      post_json(
        "/dbs/#{db}/colls/#{coll}/docs",
        [
          %{"operationType" => "Create", "resourceBody" => %{"id" => "b3", "matterId" => "M1"}},
          %{"operationType" => "Create", "resourceBody" => %{"id" => "b1", "matterId" => "M1"}}
        ],
        batch_headers
      )

    assert length(res2) == 2
    assert Enum.at(res2, 0)["statusCode"] == 424
    assert Enum.at(res2, 1)["statusCode"] == 409
    assert {404, _, _} = get_json("/dbs/#{db}/colls/#{coll}/docs/b3", [{@pk_hdr, ~s(["M1"])}])
  end

  test "6. master-key signature verification in :enforce mode (valid + '+' sigs -> 201, garbage -> 401)" do
    prev_mode = Application.get_env(:smalt, :auth_mode)
    prev_key = Application.get_env(:smalt, :cosmos_master_key)

    on_exit(fn ->
      if prev_mode == nil, do: Application.delete_env(:smalt, :auth_mode), else: Application.put_env(:smalt, :auth_mode, prev_mode)
      if prev_key == nil, do: Application.delete_env(:smalt, :cosmos_master_key), else: Application.put_env(:smalt, :cosmos_master_key, prev_key)
    end)

    Application.put_env(:smalt, :auth_mode, :enforce)
    Application.put_env(:smalt, :cosmos_master_key, @cosmos_key)

    key_bytes = Base.decode64!(@cosmos_key)

    # Find a date whose base64 HMAC signature contains '+'
    {date, sig} =
      Enum.find_value(0..200, fn i ->
        d = "Thu, 17 Dec 2026 12:#{String.pad_leading(Integer.to_string(div(i, 60)), 2, "0")}:#{String.pad_leading(Integer.to_string(rem(i, 60)), 2, "0")} GMT"
        payload = "post\ndbs\n\n#{String.downcase(d)}\n\n"
        s = :crypto.mac(:hmac, :sha256, key_bytes, payload) |> Base.encode64()
        if String.contains?(s, "+"), do: {d, s}, else: nil
      end)

    auth_hdr = URI.encode_www_form("type=master&ver=1.0&sig=#{sig}") |> String.replace("+", "%20")
    # Match JS encodeURIComponent exactly (encodes '=', '&', '+', '/', etc.)
    js_encoded_auth =
      "type=master&ver=1.0&sig=#{sig}"
      |> URI.encode(&URI.char_unreserved?/1)

    assert String.contains?(js_encoded_auth, "%2B")

    {201, _, _} =
      post_json(
        "/dbs",
        %{"id" => uid("sigdb")},
        [{"authorization", js_encoded_auth}, {"x-ms-date", date}]
      )

    # Garbage signature must return 401
    bad_sig = Base.encode64("not-a-real-signature")
    bad_auth = URI.encode("type=master&ver=1.0&sig=#{bad_sig}", &URI.char_unreserved?/1)

    {401, _, _} =
      post_json(
        "/dbs",
        %{"id" => uid("baddb")},
        [{"authorization", bad_auth}, {"x-ms-date", date}]
      )

    _ = auth_hdr
  end
end
