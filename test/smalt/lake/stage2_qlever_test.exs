defmodule Smalt.Lake.Stage2QLeverTest do
  use ExUnit.Case, async: true

  alias Smalt.Lake.Stage2QLever
  alias Smalt.Lake.Stage2QLever.IdTable

  @sample_nquads """
  # Sealed Stage 1 snapshot
  <urn:entity:sf> <urn:pred:label> "San Francisco" <urn:graph:cities> .
  <urn:entity:sf> <urn:pred:geom> "POINT(-122.4194 37.7749)"^^<http://www.opengis.net/ont/geosparql#wktLiteral> <urn:graph:cities> .
  <urn:entity:oak> <urn:pred:label> "Oakland" <urn:graph:cities> .
  <urn:entity:oak> <urn:pred:geom> "POINT(-122.2711 37.8044)"^^<http://www.opengis.net/ont/geosparql#wktLiteral> <urn:graph:cities> .
  <urn:entity:nyc> <urn:pred:label> "New York" <urn:graph:cities> .
  <urn:entity:nyc> <urn:pred:geom> "POINT(-74.0060 40.7128)"^^<http://www.opengis.net/ont/geosparql#wktLiteral> <urn:graph:cities> .
  """

  defp build_aod_binary(records) do
    {:ok, bin} = Smalt.Storage.AOD.encode(records)
    bin
  end

  test "bulk_ingest indexes sealed N-Quads and AOD0 shards into immutable IdTable deterministically" do
    aod_bin = build_aod_binary([%{"epoch" => 7, "score" => 99.5, "ok" => true}])

    assert {:ok, %IdTable{} = table1} =
             Stage2QLever.bulk_ingest([{:nquads, @sample_nquads}, {:aod, aod_bin}])

    assert {:ok, %IdTable{} = table2} =
             Stage2QLever.bulk_ingest([{:aod, aod_bin}, {:nquads, @sample_nquads}])

    assert table1.sealed == true
    assert table1.quad_count == 9
    assert table1.index_digest == table2.index_digest
    assert length(table1.spo) == 9
    assert length(table1.pos) == 9
    assert length(table1.osp) == 9

    assert {:ok, sf_id} = Stage2QLever.intern_id(table1, "<urn:entity:sf>")
    assert is_integer(sf_id) and sf_id >= 0 and sf_id < 18_446_744_073_709_551_616
    assert {:ok, "<urn:entity:sf>"} = Stage2QLever.resolve_id(table1, sf_id)
  end

  test "bulk_ingest refuses unsealed shards and corrupt AOD0 binaries" do
    assert {:error, %{standing: "REFUSED", reason: :unsealed_shard}} =
             Stage2QLever.bulk_ingest([{:nquads, @sample_nquads, %{sealed: false}}])

    assert {:error, %{standing: "REFUSED", reason: :invalid_aod_magic}} =
             Stage2QLever.bulk_ingest([{:aod, <<"BAD0", 0, 0, 0, 0, 0, 0>>}])
  end

  test "executes bounded SELECT slices returning 64-bit interned IDs and packed u64 frames" do
    {:ok, table} = Stage2QLever.bulk_ingest([{:nquads, @sample_nquads}])

    sparql = """
    SELECT ?city ?label WHERE {
      ?city <urn:pred:label> ?label .
    } LIMIT 2 OFFSET 0
    """

    assert {:ok, res} = Stage2QLever.query(table, sparql)
    assert res.standing == :candidate
    assert res.authority == :none
    assert res.row_count == 2
    assert res.total_matched == 3
    assert res.truncated == true
    assert res.vars == ["city", "label"]
    assert byte_size(res.packed_ids) == 2 * 2 * 8

    for row <- res.rows do
      assert is_integer(row["city"])
      assert is_integer(row["label"])
      assert {:ok, _} = Stage2QLever.resolve_id(table, row["city"])
      assert {:ok, _} = Stage2QLever.resolve_id(table, row["label"])
    end
  end

  test "executes GeoSPARQL geof:distance and geof:within filters" do
    {:ok, table} = Stage2QLever.bulk_ingest([{:nquads, @sample_nquads}])

    dist_query = """
    SELECT ?city WHERE {
      ?city <urn:pred:geom> ?geom .
      FILTER(geof:distance(?geom, "POINT(-122.4194 37.7749)"^^<http://www.opengis.net/ont/geosparql#wktLiteral>) <= 25.0)
    }
    """

    assert {:ok, res} = Stage2QLever.query(table, dist_query)
    cities = Enum.map(res.rows, fn r -> elem(Stage2QLever.resolve_id(table, r["city"]), 1) end)
    assert Enum.sort(cities) == ["<urn:entity:oak>", "<urn:entity:sf>"]

    within_query = """
    SELECT ?city WHERE {
      ?city <urn:pred:geom> ?geom .
      FILTER(geof:within(?geom, -75.0, 40.0, -73.0, 41.0))
    }
    """

    assert {:ok, res2} = Stage2QLever.query(table, within_query)
    cities2 = Enum.map(res2.rows, fn r -> elem(Stage2QLever.resolve_id(table, r["city"]), 1) end)
    assert cities2 == ["<urn:entity:nyc>"]
  end

  test "structurally refuses live UPDATE, INSERT, DELETE, and mutate/update calls" do
    {:ok, table} = Stage2QLever.bulk_ingest([{:nquads, @sample_nquads}])

    refused = {:error, %{standing: "REFUSED", reason: :stage2_write_forbidden}}

    assert ^refused =
             Stage2QLever.query(table, "INSERT DATA { <urn:a> <urn:b> <urn:c> . }")

    assert ^refused =
             Stage2QLever.query(table, "DELETE WHERE { ?s ?p ?o . }")

    assert ^refused =
             Stage2QLever.query(table, "UPDATE <urn:g> SET ?o = \"x\"")

    assert ^refused = Stage2QLever.mutate(table, {:insert, []})
    assert ^refused = Stage2QLever.update(table, "CLEAR ALL")
  end

  test "encodes and decodes 64-byte-aligned HYD1 ShmRing hydration frames with EOS" do
    {:ok, table} = Stage2QLever.bulk_ingest([{:nquads, @sample_nquads}])
    {:ok, res} = Stage2QLever.query(table, "SELECT ?city WHERE { ?city <urn:pred:label> ?l . }")

    assert {:ok, frames} = Stage2QLever.encode_hyd1_frames(res.packed_ids)
    assert length(frames) == 1
    [frame] = frames
    assert rem(byte_size(frame), 64) == 0

    assert {:ok, decoded} = Stage2QLever.decode_hyd1_frame(frame)
    assert decoded.magic == Stage2QLever.hyd1_magic()
    assert decoded.count == 3
    assert decoded.eos == true
    assert length(decoded.ids) == 3

    assert {:error, %{standing: "REFUSED", reason: {:hydration_limit_exceeded, 3, 2}}} =
             Stage2QLever.encode_hyd1_frames(res.packed_ids, max_hydration_ids: 2)
  end

  test "persists to disk with .aod + 4-cloud SovereignRaid shards and reconstructs 100% losslessly when any 1 of 4 shard files is deleted" do
    base_dir =
      Path.join(
        System.tmp_dir!(),
        "smalt_stage2_raid_test_#{:erlang.unique_integer([:positive, :monotonic])}"
      )

    on_exit(fn -> File.rm_rf(base_dir) end)

    aod_bin = build_aod_binary([%{"epoch" => 7, "score" => 99.5, "ok" => true}])

    assert {:ok, %IdTable{} = table} =
             Stage2QLever.bulk_ingest(
               [{:nquads, @sample_nquads}, {:aod, aod_bin}],
               persist_dir: base_dir
             )

    # Verify real .aod file on disk via Smalt.Storage.AOD
    aod_path = Path.join(base_dir, "index.aod")
    assert File.exists?(aod_path)
    assert {:ok, aod_decoded} = Smalt.Storage.AOD.read_file(aod_path)
    assert aod_decoded.magic == "AOD0"
    assert aod_decoded.record_count == table.quad_count

    # Verify all 4 sovereign cloud shard files exist on disk
    paths = Stage2QLever.shard_paths(base_dir)
    assert map_size(paths) == 4

    for {_cloud, path} <- paths do
      assert File.exists?(path)
    end

    # Deleting ANY 1 of the 4 shard files on disk still reconstructs 100% of data losslessly
    for missing_cloud <- Smalt.Raid.SovereignRaid.clouds() do
      cloud_dir = Path.join(base_dir, "outage_#{missing_cloud}")
      assert {:ok, _manifest} = Stage2QLever.persist_to_disk(table, cloud_dir)

      cloud_paths = Stage2QLever.shard_paths(cloud_dir)
      missing_path = Map.fetch!(cloud_paths, missing_cloud)
      assert :ok == File.rm(missing_path)
      refute File.exists?(missing_path)

      assert {:ok, %IdTable{} = restored} = Stage2QLever.load_from_disk(cloud_dir)
      assert restored == table
      assert restored.index_digest == table.index_digest
      assert restored.quad_count == table.quad_count

      assert {:ok, res} =
               Stage2QLever.query(restored, "SELECT ?city WHERE { ?city <urn:pred:label> ?l . }")

      assert res.row_count == 3
    end

    # Deleting 2 of 4 shard files on disk fails with :insufficient_shards
    two_missing_dir = Path.join(base_dir, "outage_two")
    assert {:ok, _} = Stage2QLever.persist_to_disk(table, two_missing_dir)
    two_paths = Stage2QLever.shard_paths(two_missing_dir)
    assert :ok == File.rm(two_paths.aws)
    assert :ok == File.rm(two_paths.oci)
    assert {:error, :insufficient_shards} == Stage2QLever.load_from_disk(two_missing_dir)
  end

  describe "TenantLaw cross-tenant isolation" do
    defp bearer_jwt_for_tenant(tid) do
      header = Base.url_encode64(~s({"alg":"RS256","typ":"JWT"}), padding: false)
      payload = Base.url_encode64(Jason.encode!(%{"tid" => tid, "sub" => "user-1"}), padding: false)
      "Bearer #{header}.#{payload}.sig"
    end

    test "refuses cross-tenant reads via tenant_id opt and TenantLaw headers" do
      assert {:ok, %IdTable{tenant_id: "tenant-alpha"} = table} =
               Stage2QLever.bulk_ingest([{:nquads, @sample_nquads}], tenant_id: "tenant-alpha")

      sparql = "SELECT ?city WHERE { ?city <urn:pred:label> ?l . }"

      # Same-tenant read succeeds (opt and Bearer JWT header)
      assert {:ok, %{row_count: 3}} =
               Stage2QLever.query(table, sparql, tenant_id: "tenant-alpha")

      assert {:ok, %{row_count: 3}} =
               Stage2QLever.query(table, sparql,
                 headers: %{"authorization" => bearer_jwt_for_tenant("tenant-alpha")}
               )

      # Cross-tenant read via tenant_id opt is refused
      assert {:error,
              %{
                standing: "REFUSED",
                reason: :tenant_mismatch,
                code: "Forbidden",
                expected_tenant: "tenant-alpha",
                caller_tenant: "tenant-beta"
              }} = Stage2QLever.query(table, sparql, tenant_id: "tenant-beta")

      # Cross-tenant read via Authorization Bearer JWT tid header is refused
      assert {:error,
              %{
                standing: "REFUSED",
                reason: :tenant_mismatch,
                code: "Forbidden",
                expected_tenant: "tenant-alpha",
                caller_tenant: "tenant-gamma"
              }} =
               Stage2QLever.query(table, sparql,
                 headers: %{"authorization" => bearer_jwt_for_tenant("tenant-gamma")}
               )

      # Cross-tenant read via x-smalt-tenant header is refused
      assert {:error,
              %{
                standing: "REFUSED",
                reason: :tenant_mismatch,
                code: "Forbidden",
                expected_tenant: "tenant-alpha",
                caller_tenant: "tenant-delta"
              }} =
               Stage2QLever.query(table, sparql, headers: %{"x-smalt-tenant" => "tenant-delta"})
    end

    test "refuses cross-tenant shard writes during bulk_ingest" do
      assert {:error,
              %{
                standing: "REFUSED",
                reason: :tenant_mismatch,
                code: "Forbidden",
                expected_tenant: "tenant-alpha",
                caller_tenant: "tenant-beta"
              }} =
               Stage2QLever.bulk_ingest(
                 [{:nquads, @sample_nquads, %{sealed: true, tenant_id: "tenant-beta"}}],
                 tenant_id: "tenant-alpha"
               )

      # Same-tenant shard metadata succeeds
      assert {:ok, %IdTable{tenant_id: "tenant-alpha", quad_count: 6}} =
               Stage2QLever.bulk_ingest(
                 [{:nquads, @sample_nquads, %{sealed: true, tenant_id: "tenant-alpha"}}],
                 tenant_id: "tenant-alpha"
               )
    end
  end
end
