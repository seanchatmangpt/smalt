defmodule Smalt.CloudParity.AzureTenTest do
  use ExUnit.Case, async: true

  alias Smalt.CloudParity.AzureTen

  @expected_services [
    :key_vault,
    :entra_id,
    :sentinel_siem,
    :cosmos_db,
    :blob_storage,
    :service_bus,
    :communication_services,
    :ai_foundry,
    :resource_graph,
    :purview
  ]

  describe "registry" do
    test "exposes all 10 Azure enterprise cloud services with zero-egress alive parity" do
      assert AzureTen.service_ids() == @expected_services
      assert length(AzureTen.services()) == 10

      report = AzureTen.coverage_report()
      assert report.total_services == 10
      assert report.alive_services == 10
      assert report.zero_egress_enforced == true

      for id <- @expected_services do
        assert {:ok, spec} = AzureTen.service(id)
        assert spec.offline_parity == :alive
        assert spec.zero_egress == true
        assert is_binary(spec.arm_namespace)
        assert length(spec.operations) >= 3
      end
    end

    test "returns typed error for unknown service" do
      assert {:error, {:unknown_service, :nonexistent}} = AzureTen.service(:nonexistent)
    end
  end

  describe "zero-egress enforcement and typed refusals" do
    test "refuses external egress requests and emits a verifiable refusal receipt" do
      state = AzureTen.new()

      assert {:error, {:egress_refused, :external_egress_requested}, receipt} =
               AzureTen.dispatch(state, :key_vault, :list_secrets, %{}, egress: true)

      assert receipt.status == :refused
      assert receipt.egress == :zero_egress
      assert :ok == AzureTen.verify_receipt(receipt)

      assert {:error, {:egress_refused, :non_local_endpoint}, receipt2} =
               AzureTen.dispatch(state, :blob_storage, :list_blobs, %{
                 container: "c1",
                 endpoint: "https://account.blob.core.windows.net/c1"
               })

      assert receipt2.status == :refused
      assert :ok == AzureTen.verify_receipt(receipt2)
    end

    test "allows localhost endpoints under zero-egress policy" do
      state = AzureTen.new()

      assert {:ok, %{blobs: []}, _state, receipt} =
               AzureTen.dispatch(state, :blob_storage, :list_blobs, %{
                 container: "c1",
                 endpoint: "http://127.0.0.1:10000/c1"
               })

      assert receipt.status == :ok
    end

    test "refuses unknown service and unsupported operation" do
      state = AzureTen.new()

      assert {:error, {:unknown_service, :bogus}, r1} =
               AzureTen.dispatch(state, :bogus, :ping, %{})

      assert r1.status == :refused
      assert :ok == AzureTen.verify_receipt(r1)

      assert {:error, {:unsupported_operation, :key_vault, :drop_table}, r2} =
               AzureTen.dispatch(state, :key_vault, :drop_table, %{})

      assert r2.status == :refused
      assert :ok == AzureTen.verify_receipt(r2)
    end
  end

  describe "end-to-end offline execution across all 10 services" do
    test "executes and verifies receipts for all 10 services" do
      s0 = AzureTen.new(tenant_id: "tenant-test", subscription_id: "sub-test")

      # 1. Key Vault
      assert {:ok, %{status: :stored}, s1, r1} =
               AzureTen.dispatch(s0, :key_vault, :put_secret, %{name: "db-pass", value: "s3cr3t"})

      assert {:ok, %{value: "s3cr3t"}, s2, _} =
               AzureTen.dispatch(s1, :key_vault, :get_secret, %{name: "db-pass"})

      # 2. Entra ID
      assert {:ok, %{access_token: token}, s3, r2} =
               AzureTen.dispatch(s2, :entra_id, :issue_token, %{
                 subject: "user-1",
                 audience: "api://smalt"
               })

      assert {:ok, %{valid: true}, s4, _} =
               AzureTen.dispatch(s3, :entra_id, :verify_token, %{token: token})

      # 3. Sentinel SIEM
      assert {:ok, %{status: :ingested}, s5, r3} =
               AzureTen.dispatch(s4, :sentinel_siem, :ingest_event, %{
                 table: "SecurityEvent",
                 record: %{event_id: 4625}
               })

      assert {:ok, %{count: 1}, s6, _} =
               AzureTen.dispatch(s5, :sentinel_siem, :query_events, %{table: "SecurityEvent"})

      # 4. Cosmos DB
      assert {:ok, %{id: "doc-1"}, s7, r4} =
               AzureTen.dispatch(s6, :cosmos_db, :upsert_item, %{
                 container: "orders",
                 id: "doc-1",
                 document: %{status: "open"}
               })

      assert {:ok, %{document: %{status: "open"}}, s8, _} =
               AzureTen.dispatch(s7, :cosmos_db, :get_item, %{container: "orders", id: "doc-1"})

      # 5. Blob Storage
      assert {:ok, %{size: 5}, s9, r5} =
               AzureTen.dispatch(s8, :blob_storage, :put_blob, %{
                 container: "artifacts",
                 blob: "hello.txt",
                 body: "hello"
               })

      assert {:ok, %{body: "hello"}, s10, _} =
               AzureTen.dispatch(s9, :blob_storage, :get_blob, %{
                 container: "artifacts",
                 blob: "hello.txt"
               })

      # 6. Service Bus
      assert {:ok, %{status: :enqueued}, s11, r6} =
               AzureTen.dispatch(s10, :service_bus, :send_message, %{
                 queue: "jobs",
                 body: "run-1"
               })

      assert {:ok, %{message: %{body: "run-1"}}, s12, _} =
               AzureTen.dispatch(s11, :service_bus, :receive_message, %{queue: "jobs"})

      # 7. Communication Services
      assert {:ok, %{message_id: msg_id, status: :delivered_offline}, s13, r7} =
               AzureTen.dispatch(s12, :communication_services, :send_email, %{
                 to: "ops@example.local",
                 subject: "Alert",
                 body: "All clear"
               })

      assert {:ok, %{status: :delivered_offline}, s14, _} =
               AzureTen.dispatch(s13, :communication_services, :get_delivery_status, %{
                 message_id: msg_id
               })

      # 8. AI Foundry
      assert {:ok, %{content: content}, s15, r8} =
               AzureTen.dispatch(s14, :ai_foundry, :chat_completion, %{
                 deployment: "gpt-local",
                 prompt: "hello"
               })

      assert String.starts_with?(content, "offline-completion:gpt-local:")

      # 9. Resource Graph
      assert {:ok, %{id: "/subs/sub-test/rg/r1"}, s16, r9} =
               AzureTen.dispatch(s15, :resource_graph, :register_resource, %{
                 id: "/subs/sub-test/rg/r1",
                 type: "Microsoft.Storage/storageAccounts"
               })

      assert {:ok, %{count: 1}, s17, _} =
               AzureTen.dispatch(s16, :resource_graph, :query, %{
                 type: "Microsoft.Storage/storageAccounts"
               })

      # 10. Purview
      assert {:ok, %{qualified_name: "mssql://db/customers"}, s18, r10} =
               AzureTen.dispatch(s17, :purview, :register_asset, %{
                 qualified_name: "mssql://db/customers",
                 type_name: "azure_sql_table"
               })

      assert {:ok, %{classifications: ["PII"]}, _s19, _} =
               AzureTen.dispatch(s18, :purview, :classify_asset, %{
                 qualified_name: "mssql://db/customers",
                 classification: "PII"
               })

      for receipt <- [r1, r2, r3, r4, r5, r6, r7, r8, r9, r10] do
        assert :ok == AzureTen.verify_receipt(receipt)
        assert receipt.egress == :zero_egress
        assert receipt.tenant_id == "tenant-test"
      end
    end
  end

  describe "deterministic receipts and replay" do
    test "identical dispatches produce byte-identical receipts and detect tampering" do
      s0 = AzureTen.new()
      payload = %{name: "api-key", value: "abc123"}

      assert {:ok, _res, _s1, receipt} = AzureTen.dispatch(s0, :key_vault, :put_secret, payload)
      assert {:ok, :deterministic} == AzureTen.replay(s0, :key_vault, :put_secret, payload, receipt)
      assert :ok == AzureTen.verify_receipt(receipt)

      tampered = %{receipt | response_digest: "deadbeef"}
      assert {:error, :receipt_tampered} == AzureTen.verify_receipt(tampered)
    end
  end

  describe "disk-persisted .aod + 4-cloud SovereignRaid shard persistence" do
    test "persists audit.aod and 4 shard files on disk and reconstructs 100% losslessly when any 1 of 4 shard files is deleted" do
      base_dir =
        Path.join(
          System.tmp_dir!(),
          "smalt_azure_ten_raid_test_#{:erlang.unique_integer([:positive, :monotonic])}"
        )

      on_exit(fn -> File.rm_rf(base_dir) end)

      for missing_cloud <- Smalt.Raid.SovereignRaid.clouds() do
        dir = Path.join(base_dir, "outage_#{missing_cloud}")
        s0 = AzureTen.new(storage_dir: dir, tenant_id: "tenant-raid", subscription_id: "sub-raid")

        assert {:ok, _, s1, _} =
                 AzureTen.dispatch(s0, :key_vault, :put_secret, %{name: "k1", value: "v1-secret"})

        assert {:ok, _, s2, _} =
                 AzureTen.dispatch(s1, :blob_storage, :put_blob, %{
                   container: "c1",
                   blob: "b1.bin",
                   body: "raid-persisted-blob-payload"
                 })

        assert {:ok, _, s3, _} =
                 AzureTen.dispatch(s2, :cosmos_db, :upsert_item, %{
                   container: "items",
                   id: "id-1",
                   document: %{amount: 42}
                 })

        # Verify real .aod file on disk via Smalt.Storage.AOD
        aod_path = Path.join(dir, "audit.aod")
        assert File.exists?(aod_path)
        assert {:ok, aod} = Smalt.Storage.AOD.read_file(aod_path)
        assert aod.magic == "AOD0"
        assert aod.record_count == 3

        # Delete 1 of the 4 shard files on disk
        paths = AzureTen.shard_paths(dir)
        assert map_size(paths) == 4
        missing_path = Map.fetch!(paths, missing_cloud)
        assert File.exists?(missing_path)
        assert :ok == File.rm(missing_path)
        refute File.exists?(missing_path)

        # Reconstruct 100% of state losslessly from the remaining 3 shards
        assert {:ok, restored} = AzureTen.load(dir)
        assert restored == s3

        assert {:ok, %{value: "v1-secret"}, _, _} =
                 AzureTen.dispatch(restored, :key_vault, :get_secret, %{name: "k1"})

        assert {:ok, %{body: "raid-persisted-blob-payload"}, _, _} =
                 AzureTen.dispatch(restored, :blob_storage, :get_blob, %{
                   container: "c1",
                   blob: "b1.bin"
                 })

        assert {:ok, %{document: %{amount: 42}}, _, _} =
                 AzureTen.dispatch(restored, :cosmos_db, :get_item, %{
                   container: "items",
                   id: "id-1"
                 })
      end

      # Deleting 2 of 4 shard files on disk fails with :insufficient_shards
      two_dir = Path.join(base_dir, "outage_two")
      s0 = AzureTen.new(storage_dir: two_dir)
      assert {:ok, _, _s1, _} = AzureTen.dispatch(s0, :key_vault, :put_secret, %{name: "k2", value: "v2"})
      paths = AzureTen.shard_paths(two_dir)
      assert :ok == File.rm(paths.aws)
      assert :ok == File.rm(paths.gcp)
      assert {:error, :insufficient_shards} == AzureTen.load(two_dir)
    end
  end

  describe "TenantLaw cross-tenant isolation" do
    defp bearer_jwt_for_tenant(tid) do
      header = Base.url_encode64(~s({"alg":"RS256","typ":"JWT"}), padding: false)
      payload = Base.url_encode64(Jason.encode!(%{"tid" => tid, "sub" => "user-1"}), padding: false)
      "Bearer #{header}.#{payload}.sig"
    end

    test "refuses cross-tenant reads and writes via tenant_id opt, payload, and TenantLaw headers" do
      s0 = AzureTen.new(tenant_id: "tenant-alpha", subscription_id: "sub-alpha")

      # Same-tenant write succeeds
      assert {:ok, %{status: :stored}, s1, r_ok} =
               AzureTen.dispatch(
                 s0,
                 :key_vault,
                 :put_secret,
                 %{name: "alpha-secret", value: "top-secret"},
                 tenant_id: "tenant-alpha"
               )

      assert r_ok.status == :ok

      # Cross-tenant read via opts[:tenant_id] is refused
      assert {:error, {:tenant_refused, %{code: "Forbidden", caller_tenant: "tenant-beta"}}, r1} =
               AzureTen.dispatch(
                 s1,
                 :key_vault,
                 :get_secret,
                 %{name: "alpha-secret"},
                 tenant_id: "tenant-beta"
               )

      assert r1.status == :refused
      assert :ok == AzureTen.verify_receipt(r1)

      # Cross-tenant write via payload[:tenant_id] is refused and does not mutate store
      assert {:error, {:tenant_refused, %{code: "Forbidden", caller_tenant: "tenant-beta"}}, r2} =
               AzureTen.dispatch(s1, :cosmos_db, :upsert_item, %{
                 tenant_id: "tenant-beta",
                 container: "orders",
                 id: "injected-doc",
                 document: %{status: "pwned"}
               })

      assert r2.status == :refused
      assert :ok == AzureTen.verify_receipt(r2)

      # Cross-tenant read via Authorization Bearer JWT tid header is refused
      assert {:error, {:tenant_refused, %{code: "Forbidden", caller_tenant: "tenant-gamma"}}, r3} =
               AzureTen.dispatch(
                 s1,
                 :key_vault,
                 :get_secret,
                 %{name: "alpha-secret"},
                 headers: %{"authorization" => bearer_jwt_for_tenant("tenant-gamma")}
               )

      assert r3.status == :refused
      assert :ok == AzureTen.verify_receipt(r3)

      # Cross-tenant write via x-smalt-tenant header is refused
      assert {:error, {:tenant_refused, %{code: "Forbidden", caller_tenant: "tenant-delta"}}, r4} =
               AzureTen.dispatch(
                 s1,
                 :blob_storage,
                 :put_blob,
                 %{container: "c1", blob: "leak.txt", body: "nope"},
                 headers: %{"x-smalt-tenant" => "tenant-delta"}
               )

      assert r4.status == :refused
      assert :ok == AzureTen.verify_receipt(r4)

      # Same-tenant read via matching Bearer JWT tid succeeds
      assert {:ok, %{value: "top-secret"}, _s2, r5} =
               AzureTen.dispatch(
                 s1,
                 :key_vault,
                 :get_secret,
                 %{name: "alpha-secret"},
                 headers: %{"authorization" => bearer_jwt_for_tenant("tenant-alpha")}
               )

      assert r5.status == :ok
    end
  end
end
