defmodule Smalt.CloudParity.AzureTen do
  @moduledoc """
  Unified offline parity registry and zero-egress request dispatcher for all 10
  Azure enterprise cloud services in Smalt (v27.1.1).

  Services:
  1. `:key_vault` — Azure Key Vault (`Microsoft.KeyVault`)
  2. `:entra_id` — Microsoft Entra ID (`Microsoft.Graph`)
  3. `:sentinel_siem` — Microsoft Sentinel SIEM (`Microsoft.SecurityInsights`)
  4. `:cosmos_db` — Azure Cosmos DB (`Microsoft.DocumentDB`)
  5. `:blob_storage` — Azure Blob Storage (`Microsoft.Storage`)
  6. `:service_bus` — Azure Service Bus (`Microsoft.ServiceBus`)
  7. `:communication_services` — Azure Communication Services (`Microsoft.Communication`)
  8. `:ai_foundry` — Azure AI Foundry (`Microsoft.CognitiveServices`)
  9. `:resource_graph` — Azure Resource Graph (`Microsoft.ResourceGraph`)
  10. `:purview` — Microsoft Purview (`Microsoft.Purview`)

  All operations execute locally in-memory with zero network egress and emit
  deterministic SHA-256 receipts suitable for replay verification.
  """

  alias Smalt.Auth.TenantLaw
  alias Smalt.Raid.SovereignRaid
  alias Smalt.Storage.AOD

  @type service_id ::
          :key_vault
          | :entra_id
          | :sentinel_siem
          | :cosmos_db
          | :blob_storage
          | :service_bus
          | :communication_services
          | :ai_foundry
          | :resource_graph
          | :purview

  @type service_spec :: %{
          id: service_id(),
          name: String.t(),
          arm_namespace: String.t(),
          plane: :control_plane | :data_plane | :dual_plane,
          emulator_module: String.t(),
          operations: [atom()],
          offline_parity: :alive,
          zero_egress: true
        }

  @type receipt :: %{
          receipt_id: String.t(),
          service: atom(),
          operation: atom(),
          arm_namespace: String.t() | nil,
          tenant_id: String.t(),
          subscription_id: String.t(),
          egress: :zero_egress,
          status: :ok | :refused,
          sequence: non_neg_integer(),
          request_digest: String.t(),
          response_digest: String.t()
        }

  @type state :: %{
          tenant_id: String.t(),
          subscription_id: String.t(),
          egress_policy: :zero_egress,
          sequence: non_neg_integer(),
          storage_dir: Path.t(),
          stores: map(),
          receipts: [receipt()]
        }

  @services [
    %{
      id: :key_vault,
      name: "Azure Key Vault",
      arm_namespace: "Microsoft.KeyVault",
      plane: :dual_plane,
      emulator_module: "Smalt.DataPlane.KeyVault.Secrets",
      operations: [:put_secret, :get_secret, :delete_secret, :list_secrets, :create_key],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :entra_id,
      name: "Microsoft Entra ID",
      arm_namespace: "Microsoft.Graph",
      plane: :control_plane,
      emulator_module: "Smalt.Auth.EntraId",
      operations: [
        :issue_token,
        :verify_token,
        :create_principal,
        :get_principal,
        :list_principals
      ],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :sentinel_siem,
      name: "Microsoft Sentinel SIEM",
      arm_namespace: "Microsoft.SecurityInsights",
      plane: :data_plane,
      emulator_module: "Smalt.DataPlane.Sentinel",
      operations: [:ingest_event, :query_events, :create_incident, :list_incidents],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :cosmos_db,
      name: "Azure Cosmos DB",
      arm_namespace: "Microsoft.DocumentDB",
      plane: :data_plane,
      emulator_module: "Smalt.DataPlane.Cosmos",
      operations: [:upsert_item, :get_item, :delete_item, :query_items],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :blob_storage,
      name: "Azure Blob Storage",
      arm_namespace: "Microsoft.Storage",
      plane: :data_plane,
      emulator_module: "Smalt.DataPlane.BlobStorage",
      operations: [:put_blob, :get_blob, :delete_blob, :list_blobs],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :service_bus,
      name: "Azure Service Bus",
      arm_namespace: "Microsoft.ServiceBus",
      plane: :data_plane,
      emulator_module: "Smalt.DataPlane.ServiceBus",
      operations: [:send_message, :receive_message, :peek_messages, :queue_depth],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :communication_services,
      name: "Azure Communication Services",
      arm_namespace: "Microsoft.Communication",
      plane: :data_plane,
      emulator_module: "Smalt.DataPlane.CommunicationServices",
      operations: [:send_email, :send_sms, :get_delivery_status, :list_messages],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :ai_foundry,
      name: "Azure AI Foundry",
      arm_namespace: "Microsoft.CognitiveServices",
      plane: :dual_plane,
      emulator_module: "Smalt.DataPlane.AiFoundry",
      operations: [:chat_completion, :embed, :register_deployment, :list_deployments],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :resource_graph,
      name: "Azure Resource Graph",
      arm_namespace: "Microsoft.ResourceGraph",
      plane: :control_plane,
      emulator_module: "Smalt.Arm.ResourceProviders",
      operations: [:register_resource, :query, :list_resources],
      offline_parity: :alive,
      zero_egress: true
    },
    %{
      id: :purview,
      name: "Microsoft Purview",
      arm_namespace: "Microsoft.Purview",
      plane: :data_plane,
      emulator_module: "Smalt.DataPlane.PurviewAtlas",
      operations: [:register_asset, :classify_asset, :get_lineage, :search_catalog],
      offline_parity: :alive,
      zero_egress: true
    }
  ]

  @services_by_id Map.new(@services, &{&1.id, &1})

  @doc "Returns the ordered list of all 10 Azure enterprise cloud service specs."
  @spec services() :: [service_spec()]
  def services, do: @services

  @doc "Returns the list of all 10 service IDs."
  @spec service_ids() :: [service_id()]
  def service_ids, do: Enum.map(@services, & &1.id)

  @doc "Looks up a service spec by ID."
  @spec service(atom()) :: {:ok, service_spec()} | {:error, {:unknown_service, atom()}}
  def service(id) do
    case Map.fetch(@services_by_id, id) do
      {:ok, spec} -> {:ok, spec}
      :error -> {:error, {:unknown_service, id}}
    end
  end

  @doc "Returns a summary coverage report for all 10 services."
  @spec coverage_report() :: map()
  def coverage_report do
    %{
      total_services: length(@services),
      alive_services: Enum.count(@services, &(&1.offline_parity == :alive)),
      zero_egress_enforced: Enum.all?(@services, & &1.zero_egress),
      services: service_ids()
    }
  end

  @doc """
  Creates a fresh isolated offline state for dispatching AzureTen requests,
  backed by real disk-persisted `.aod` (`Smalt.Storage.AOD`) and 4-cloud
  `Smalt.Raid.SovereignRaid` erasure-coded shard files under `:storage_dir`.
  """
  @spec new(keyword()) :: state()
  def new(opts \\ []) do
    storage_dir =
      Keyword.get_lazy(opts, :storage_dir, fn ->
        Path.join(
          System.tmp_dir!(),
          "smalt_azure_ten_#{:erlang.unique_integer([:positive, :monotonic])}"
        )
      end)

    state = %{
      tenant_id: Keyword.get(opts, :tenant_id, "00000000-0000-0000-0000-000000000001"),
      subscription_id: Keyword.get(opts, :subscription_id, "sub-offline-0001"),
      egress_policy: :zero_egress,
      sequence: 0,
      storage_dir: storage_dir,
      stores: %{
        key_vault: %{secrets: %{}, keys: %{}},
        entra_id: %{principals: %{}, tokens: %{}},
        sentinel_siem: %{events: [], incidents: %{}},
        cosmos_db: %{containers: %{}},
        blob_storage: %{containers: %{}},
        service_bus: %{queues: %{}},
        communication_services: %{messages: %{}},
        ai_foundry: %{deployments: %{}},
        resource_graph: %{resources: %{}},
        purview: %{assets: %{}, lineage: []}
      },
      receipts: []
    }

    :ok = persist_state!(state)
    state
  end

  @doc """
  Returns the 4 on-disk sovereign cloud shard paths (`:aws`, `:azure`, `:gcp`, `:oci`)
  inside `storage_dir`.
  """
  @spec shard_paths(Path.t()) :: %{SovereignRaid.cloud() => Path.t()}
  def shard_paths(storage_dir) when is_binary(storage_dir) do
    Map.new(SovereignRaid.clouds(), fn cloud ->
      {cloud, Path.join(storage_dir, "shard_#{cloud}.bin")}
    end)
  end

  @doc """
  Loads an `AzureTen` state from `storage_dir`, verifying `audit.aod` via
  `Smalt.Storage.AOD` and reconstructing all service stores and receipts from
  the 4-cloud `Smalt.Raid.SovereignRaid` shard files (tolerating any 1 deleted
  shard file on disk losslessly).
  """
  @spec load(Path.t()) :: {:ok, state()} | {:error, term()}
  def load(storage_dir) when is_binary(storage_dir) do
    aod_path = Path.join(storage_dir, "audit.aod")
    manifest_path = Path.join(storage_dir, "raid_manifest.bin")
    paths = shard_paths(storage_dir)

    with {:ok, aod} <- AOD.read_file(aod_path),
         {:ok, manifest_bin} <- File.read(manifest_path),
         manifest <- :erlang.binary_to_term(manifest_bin, [:safe]),
         shards = read_available_shards(paths),
         stripe = %{
           k: manifest.k,
           m: manifest.m,
           original_size: manifest.original_size,
           shard_size: manifest.shard_size,
           checksum: manifest.checksum,
           shards: shards
         },
         {:ok, payload} <- SovereignRaid.decode(stripe),
         snapshot when is_map(snapshot) <- :erlang.binary_to_term(payload, [:safe]) do
      if aod.record_count == length(snapshot.receipts) do
        {:ok, Map.put(snapshot, :storage_dir, storage_dir)}
      else
        {:error, :aod_receipt_count_mismatch}
      end
    end
  end

  @doc """
  Dispatches an offline request to one of the 10 Azure services.

  Enforces zero-egress policy, validates service/operation membership, executes
  deterministically, persists state to `.aod` + 4-cloud `SovereignRaid` shards
  on disk, and returns a deterministic receipt.
  """
  @spec dispatch(state(), atom(), atom(), map(), keyword()) ::
          {:ok, map(), state(), receipt()} | {:error, term(), receipt()}
  def dispatch(state, service_id, operation, payload \\ %{}, opts \\ [])
      when is_map(state) and is_atom(service_id) and is_atom(operation) and is_map(payload) do
    next_seq = state.sequence + 1

    with :ok <- check_zero_egress(payload, opts),
         :ok <- check_tenant_law(state, payload, opts),
         {:ok, spec} <- service(service_id),
         :ok <- check_operation(spec, operation),
         {:ok, result, new_stores} <- execute(service_id, operation, payload, state) do
      receipt =
        build_receipt(
          state,
          spec.arm_namespace,
          service_id,
          operation,
          payload,
          :ok,
          result,
          next_seq
        )

      new_state = %{
        state
        | sequence: next_seq,
          stores: new_stores,
          receipts: [receipt | state.receipts]
      }

      :ok = persist_state!(new_state)

      {:ok, result, new_state, receipt}
    else
      {:error, reason} ->
        arm_ns =
          case Map.fetch(@services_by_id, service_id) do
            {:ok, spec} -> spec.arm_namespace
            :error -> nil
          end

        receipt =
          build_receipt(
            state,
            arm_ns,
            service_id,
            operation,
            payload,
            :refused,
            %{error: reason},
            next_seq
          )

        {:error, reason, receipt}
    end
  end

  defp persist_state!(%{storage_dir: storage_dir} = state) when is_binary(storage_dir) do
    File.mkdir_p!(storage_dir)

    aod_records =
      state.receipts
      |> Enum.reverse()
      |> Enum.map(fn r ->
        %{
          "sequence" => r.sequence,
          "ok" => r.status == :ok
        }
      end)

    :ok = AOD.write_file(Path.join(storage_dir, "audit.aod"), aod_records)

    snapshot = Map.delete(state, :storage_dir)
    payload = :erlang.term_to_binary(snapshot)
    {:ok, stripe} = SovereignRaid.encode(payload)

    paths = shard_paths(storage_dir)

    Enum.each(SovereignRaid.clouds(), fn cloud ->
      :ok = AOD.atomic_write(Map.fetch!(paths, cloud), Map.fetch!(stripe.shards, cloud))
    end)

    manifest = %{
      k: stripe.k,
      m: stripe.m,
      original_size: stripe.original_size,
      shard_size: stripe.shard_size,
      checksum: stripe.checksum,
      sequence: state.sequence
    }

    :ok =
      AOD.atomic_write(
        Path.join(storage_dir, "raid_manifest.bin"),
        :erlang.term_to_binary(manifest)
      )

    :ok
  end

  defp read_available_shards(paths) do
    Enum.reduce(SovereignRaid.clouds(), %{}, fn cloud, acc ->
      case File.read(Map.fetch!(paths, cloud)) do
        {:ok, bin} -> Map.put(acc, cloud, bin)
        {:error, _} -> acc
      end
    end)
  end

  @doc "Verifies that a receipt's `receipt_id` matches its canonical fields."
  @spec verify_receipt(receipt()) :: :ok | {:error, :receipt_tampered}
  def verify_receipt(receipt) when is_map(receipt) do
    expected =
      compute_receipt_id(
        receipt.service,
        receipt.operation,
        receipt.tenant_id,
        receipt.subscription_id,
        receipt.status,
        receipt.sequence,
        receipt.request_digest,
        receipt.response_digest
      )

    if receipt.receipt_id == expected do
      :ok
    else
      {:error, :receipt_tampered}
    end
  end

  @doc "Replays a dispatch against `initial_state` and verifies deterministic receipt equality."
  @spec replay(state(), atom(), atom(), map(), receipt()) ::
          {:ok, :deterministic} | {:error, :non_deterministic | term()}
  def replay(initial_state, service_id, operation, payload, expected_receipt) do
    case dispatch(initial_state, service_id, operation, payload) do
      {:ok, _result, _state, replay_receipt} ->
        if replay_receipt == expected_receipt do
          {:ok, :deterministic}
        else
          {:error, :non_deterministic}
        end

      {:error, _reason, replay_receipt} ->
        if replay_receipt == expected_receipt do
          {:ok, :deterministic}
        else
          {:error, :non_deterministic}
        end
    end
  end

  # ---------------------------------------------------------------------------
  # Zero-egress & admission checks
  # ---------------------------------------------------------------------------

  defp check_zero_egress(payload, opts) do
    cond do
      Keyword.get(opts, :egress, false) == true or Map.get(payload, :egress) == true ->
        {:error, {:egress_refused, :external_egress_requested}}

      remote_endpoint?(Keyword.get(opts, :endpoint) || Map.get(payload, :endpoint)) ->
        {:error, {:egress_refused, :non_local_endpoint}}

      true ->
        :ok
    end
  end

  defp remote_endpoint?(nil), do: false

  defp remote_endpoint?(endpoint) when is_binary(endpoint) do
    uri = URI.parse(endpoint)

    case uri.host do
      nil -> false
      "localhost" -> false
      "127.0.0.1" -> false
      "::1" -> false
      _other -> true
    end
  end

  defp remote_endpoint?(_), do: false

  defp check_tenant_law(state, payload, opts) do
    case extract_caller_tenant(payload, opts) do
      nil ->
        :ok

      caller_tenant ->
        if normalize_tenant(caller_tenant) == normalize_tenant(state.tenant_id) do
          :ok
        else
          {:error,
           {:tenant_refused,
            %{
              code: "Forbidden",
              message: TenantLaw.mismatch_message(),
              expected_tenant: state.tenant_id,
              caller_tenant: caller_tenant
            }}}
        end
    end
  end

  defp extract_caller_tenant(payload, opts) do
    cond do
      is_binary(Keyword.get(opts, :tenant_id)) ->
        Keyword.get(opts, :tenant_id)

      is_binary(Map.get(payload, :tenant_id)) ->
        Map.get(payload, :tenant_id)

      is_binary(Map.get(payload, "tenant_id")) ->
        Map.get(payload, "tenant_id")

      is_map(Keyword.get(opts, :headers)) ->
        TenantLaw.tenant_from_headers(Keyword.get(opts, :headers))

      is_map(Map.get(payload, :headers)) ->
        TenantLaw.tenant_from_headers(Map.get(payload, :headers))

      true ->
        nil
    end
  end

  defp normalize_tenant(tid) do
    if tid == TenantLaw.home_tenant() or tid in TenantLaw.legacy_tenants() do
      TenantLaw.home_tenant()
    else
      tid
    end
  end

  defp check_operation(spec, operation) do
    if operation in spec.operations do
      :ok
    else
      {:error, {:unsupported_operation, spec.id, operation}}
    end
  end

  # ---------------------------------------------------------------------------
  # Service executors (10 Azure enterprise services)
  # ---------------------------------------------------------------------------

  # 1. Azure Key Vault
  defp execute(:key_vault, :put_secret, %{name: name, value: value} = payload, state) do
    vault = Map.get(payload, :vault, "default-vault")
    version = sha256_hex({vault, name, value}) |> binary_part(0, 12)
    entry = %{vault: vault, name: name, value: value, version: version}

    new_stores = put_in(state.stores, [:key_vault, :secrets, {vault, name}], entry)
    {:ok, %{vault: vault, name: name, version: version, status: :stored}, new_stores}
  end

  defp execute(:key_vault, :get_secret, %{name: name} = payload, state) do
    vault = Map.get(payload, :vault, "default-vault")

    case get_in(state.stores, [:key_vault, :secrets, {vault, name}]) do
      nil -> {:error, {:not_found, :secret, name}}
      entry -> {:ok, entry, state.stores}
    end
  end

  defp execute(:key_vault, :delete_secret, %{name: name} = payload, state) do
    vault = Map.get(payload, :vault, "default-vault")
    {deleted, new_stores} = pop_in(state.stores, [:key_vault, :secrets, {vault, name}])

    case deleted do
      nil -> {:error, {:not_found, :secret, name}}
      _ -> {:ok, %{vault: vault, name: name, status: :deleted}, new_stores}
    end
  end

  defp execute(:key_vault, :list_secrets, payload, state) do
    vault = Map.get(payload, :vault, "default-vault")

    names =
      state.stores.key_vault.secrets
      |> Map.values()
      |> Enum.filter(&(&1.vault == vault))
      |> Enum.map(& &1.name)
      |> Enum.sort()

    {:ok, %{vault: vault, secrets: names}, state.stores}
  end

  defp execute(:key_vault, :create_key, %{name: name} = payload, state) do
    vault = Map.get(payload, :vault, "default-vault")
    kty = Map.get(payload, :kty, "RSA")

    kid =
      "https://#{vault}.vault.local/keys/#{name}/#{sha256_hex({vault, name, kty}) |> binary_part(0, 12)}"

    entry = %{vault: vault, name: name, kty: kty, kid: kid}

    new_stores = put_in(state.stores, [:key_vault, :keys, {vault, name}], entry)
    {:ok, entry, new_stores}
  end

  # 2. Microsoft Entra ID
  defp execute(
         :entra_id,
         :create_principal,
         %{id: id, display_name: display_name} = payload,
         state
       ) do
    roles = Map.get(payload, :roles, []) |> Enum.sort()
    principal = %{id: id, display_name: display_name, roles: roles, tenant_id: state.tenant_id}

    new_stores = put_in(state.stores, [:entra_id, :principals, id], principal)
    {:ok, principal, new_stores}
  end

  defp execute(:entra_id, :get_principal, %{id: id}, state) do
    case get_in(state.stores, [:entra_id, :principals, id]) do
      nil -> {:error, {:not_found, :principal, id}}
      principal -> {:ok, principal, state.stores}
    end
  end

  defp execute(:entra_id, :list_principals, _payload, state) do
    principals =
      state.stores.entra_id.principals
      |> Map.values()
      |> Enum.sort_by(& &1.id)

    {:ok, %{principals: principals}, state.stores}
  end

  defp execute(:entra_id, :issue_token, %{subject: subject, audience: audience} = payload, state) do
    scopes = Map.get(payload, :scopes, []) |> Enum.sort()
    claims = %{sub: subject, aud: audience, tid: state.tenant_id, scp: scopes}
    token = "smalt.entra." <> sha256_hex(claims)

    new_stores = put_in(state.stores, [:entra_id, :tokens, token], claims)
    {:ok, %{access_token: token, token_type: "Bearer", claims: claims}, new_stores}
  end

  defp execute(:entra_id, :verify_token, %{token: token}, state) do
    case get_in(state.stores, [:entra_id, :tokens, token]) do
      nil -> {:error, {:invalid_token, :unknown}}
      claims -> {:ok, %{valid: true, claims: claims}, state.stores}
    end
  end

  # 3. Microsoft Sentinel SIEM
  defp execute(:sentinel_siem, :ingest_event, %{table: table, record: record}, state) do
    event_id = "evt-" <> (sha256_hex({table, record, state.sequence + 1}) |> binary_part(0, 12))
    event = %{id: event_id, table: table, record: record}
    new_events = state.stores.sentinel_siem.events ++ [event]
    new_stores = put_in(state.stores, [:sentinel_siem, :events], new_events)

    {:ok, %{event_id: event_id, table: table, status: :ingested}, new_stores}
  end

  defp execute(:sentinel_siem, :query_events, payload, state) do
    table = Map.get(payload, :table)

    events =
      state.stores.sentinel_siem.events
      |> Enum.filter(fn ev -> is_nil(table) or ev.table == table end)

    {:ok, %{count: length(events), events: events}, state.stores}
  end

  defp execute(
         :sentinel_siem,
         :create_incident,
         %{title: title, severity: severity} = payload,
         state
       ) do
    id = "inc-" <> (sha256_hex({title, severity, state.sequence + 1}) |> binary_part(0, 10))

    incident = %{
      id: id,
      title: title,
      severity: severity,
      status: Map.get(payload, :status, "New")
    }

    new_stores = put_in(state.stores, [:sentinel_siem, :incidents, id], incident)

    {:ok, incident, new_stores}
  end

  defp execute(:sentinel_siem, :list_incidents, _payload, state) do
    incidents =
      state.stores.sentinel_siem.incidents
      |> Map.values()
      |> Enum.sort_by(& &1.id)

    {:ok, %{incidents: incidents}, state.stores}
  end

  # 4. Azure Cosmos DB
  defp execute(:cosmos_db, :upsert_item, %{container: container, id: id, document: doc}, state) do
    etag = sha256_hex({container, id, doc}) |> binary_part(0, 16)
    item = %{id: id, container: container, document: doc, etag: etag}

    existing = Map.get(state.stores.cosmos_db.containers, container, %{})

    new_stores =
      put_in(state.stores, [:cosmos_db, :containers, container], Map.put(existing, id, item))

    {:ok, item, new_stores}
  end

  defp execute(:cosmos_db, :get_item, %{container: container, id: id}, state) do
    case get_in(state.stores, [:cosmos_db, :containers, container, id]) do
      nil -> {:error, {:not_found, :cosmos_item, {container, id}}}
      item -> {:ok, item, state.stores}
    end
  end

  defp execute(:cosmos_db, :delete_item, %{container: container, id: id}, state) do
    case get_in(state.stores, [:cosmos_db, :containers, container, id]) do
      nil ->
        {:error, {:not_found, :cosmos_item, {container, id}}}

      _item ->
        existing = Map.get(state.stores.cosmos_db.containers, container, %{})

        new_stores =
          put_in(state.stores, [:cosmos_db, :containers, container], Map.delete(existing, id))

        {:ok, %{container: container, id: id, status: :deleted}, new_stores}
    end
  end

  defp execute(:cosmos_db, :query_items, %{container: container} = payload, state) do
    filter = Map.get(payload, :filter, %{})

    items =
      state.stores.cosmos_db.containers
      |> Map.get(container, %{})
      |> Map.values()
      |> Enum.filter(fn item ->
        Enum.all?(filter, fn {k, v} -> Map.get(item.document, k) == v end)
      end)
      |> Enum.sort_by(& &1.id)

    {:ok, %{container: container, count: length(items), items: items}, state.stores}
  end

  # 5. Azure Blob Storage
  defp execute(
         :blob_storage,
         :put_blob,
         %{container: container, blob: blob, body: body} = payload,
         state
       )
       when is_binary(body) do
    content_type = Map.get(payload, :content_type, "application/octet-stream")
    etag = sha256_hex(body)

    entry = %{
      container: container,
      blob: blob,
      body: body,
      content_type: content_type,
      etag: etag,
      size: byte_size(body)
    }

    existing = Map.get(state.stores.blob_storage.containers, container, %{})

    new_stores =
      put_in(
        state.stores,
        [:blob_storage, :containers, container],
        Map.put(existing, blob, entry)
      )

    {:ok, %{container: container, blob: blob, etag: etag, size: byte_size(body)}, new_stores}
  end

  defp execute(:blob_storage, :get_blob, %{container: container, blob: blob}, state) do
    case get_in(state.stores, [:blob_storage, :containers, container, blob]) do
      nil -> {:error, {:not_found, :blob, {container, blob}}}
      entry -> {:ok, entry, state.stores}
    end
  end

  defp execute(:blob_storage, :delete_blob, %{container: container, blob: blob}, state) do
    case get_in(state.stores, [:blob_storage, :containers, container, blob]) do
      nil ->
        {:error, {:not_found, :blob, {container, blob}}}

      _ ->
        existing = Map.get(state.stores.blob_storage.containers, container, %{})

        new_stores =
          put_in(
            state.stores,
            [:blob_storage, :containers, container],
            Map.delete(existing, blob)
          )

        {:ok, %{container: container, blob: blob, status: :deleted}, new_stores}
    end
  end

  defp execute(:blob_storage, :list_blobs, %{container: container}, state) do
    blobs =
      state.stores.blob_storage.containers
      |> Map.get(container, %{})
      |> Map.keys()
      |> Enum.sort()

    {:ok, %{container: container, blobs: blobs}, state.stores}
  end

  # 6. Azure Service Bus
  defp execute(:service_bus, :send_message, %{queue: queue, body: body} = payload, state) do
    msg_id = "sb-" <> (sha256_hex({queue, body, state.sequence + 1}) |> binary_part(0, 12))

    msg = %{
      message_id: msg_id,
      queue: queue,
      body: body,
      properties: Map.get(payload, :properties, %{})
    }

    existing = Map.get(state.stores.service_bus.queues, queue, [])
    new_stores = put_in(state.stores, [:service_bus, :queues, queue], existing ++ [msg])

    {:ok, %{message_id: msg_id, queue: queue, status: :enqueued}, new_stores}
  end

  defp execute(:service_bus, :receive_message, %{queue: queue}, state) do
    case Map.get(state.stores.service_bus.queues, queue, []) do
      [] ->
        {:ok, %{queue: queue, message: nil}, state.stores}

      [head | rest] ->
        new_stores = put_in(state.stores, [:service_bus, :queues, queue], rest)
        {:ok, %{queue: queue, message: head}, new_stores}
    end
  end

  defp execute(:service_bus, :peek_messages, %{queue: queue}, state) do
    messages = Map.get(state.stores.service_bus.queues, queue, [])
    {:ok, %{queue: queue, messages: messages}, state.stores}
  end

  defp execute(:service_bus, :queue_depth, %{queue: queue}, state) do
    depth = state.stores.service_bus.queues |> Map.get(queue, []) |> length()
    {:ok, %{queue: queue, depth: depth}, state.stores}
  end

  # 7. Azure Communication Services
  defp execute(
         :communication_services,
         :send_email,
         %{to: to, subject: subject, body: body} = payload,
         state
       ) do
    id =
      "acs-email-" <> (sha256_hex({to, subject, body, state.sequence + 1}) |> binary_part(0, 12))

    record = %{
      id: id,
      channel: :email,
      to: to,
      subject: subject,
      body: body,
      from: Map.get(payload, :from, "noreply@smalt.local"),
      status: :delivered_offline
    }

    new_stores = put_in(state.stores, [:communication_services, :messages, id], record)

    {:ok, %{message_id: id, channel: :email, status: :delivered_offline}, new_stores}
  end

  defp execute(:communication_services, :send_sms, %{to: to, body: body} = payload, state) do
    id = "acs-sms-" <> (sha256_hex({to, body, state.sequence + 1}) |> binary_part(0, 12))

    record = %{
      id: id,
      channel: :sms,
      to: to,
      body: body,
      from: Map.get(payload, :from, "+10000000000"),
      status: :delivered_offline
    }

    new_stores = put_in(state.stores, [:communication_services, :messages, id], record)

    {:ok, %{message_id: id, channel: :sms, status: :delivered_offline}, new_stores}
  end

  defp execute(:communication_services, :get_delivery_status, %{message_id: id}, state) do
    case get_in(state.stores, [:communication_services, :messages, id]) do
      nil ->
        {:error, {:not_found, :communication_message, id}}

      record ->
        {:ok, %{message_id: id, channel: record.channel, status: record.status}, state.stores}
    end
  end

  defp execute(:communication_services, :list_messages, _payload, state) do
    messages =
      state.stores.communication_services.messages
      |> Map.values()
      |> Enum.sort_by(& &1.id)

    {:ok, %{messages: messages}, state.stores}
  end

  # 8. Azure AI Foundry
  defp execute(:ai_foundry, :register_deployment, %{name: name, model: model}, state) do
    dep = %{name: name, model: model, status: :ready_offline}
    new_stores = put_in(state.stores, [:ai_foundry, :deployments, name], dep)
    {:ok, dep, new_stores}
  end

  defp execute(:ai_foundry, :list_deployments, _payload, state) do
    deployments =
      state.stores.ai_foundry.deployments
      |> Map.values()
      |> Enum.sort_by(& &1.name)

    {:ok, %{deployments: deployments}, state.stores}
  end

  defp execute(:ai_foundry, :chat_completion, %{deployment: deployment, prompt: prompt}, state) do
    digest = sha256_hex({deployment, prompt}) |> binary_part(0, 16)

    {:ok,
     %{
       deployment: deployment,
       content: "offline-completion:#{deployment}:#{digest}",
       finish_reason: "stop",
       usage: %{prompt_tokens: byte_size(prompt), completion_tokens: 16}
     }, state.stores}
  end

  defp execute(:ai_foundry, :embed, %{deployment: deployment, input: input}, state) do
    <<a::unsigned-16, b::unsigned-16, c::unsigned-16, d::unsigned-16, _::binary>> =
      :crypto.hash(:sha256, :erlang.term_to_binary({deployment, input}))

    vector = Enum.map([a, b, c, d], &Float.round(&1 / 65535.0, 6))
    {:ok, %{deployment: deployment, dimensions: 4, embedding: vector}, state.stores}
  end

  # 9. Azure Resource Graph
  defp execute(:resource_graph, :register_resource, %{id: id, type: type} = payload, state) do
    resource = %{
      id: id,
      type: type,
      location: Map.get(payload, :location, "eastus"),
      tags: Map.get(payload, :tags, %{})
    }

    new_stores = put_in(state.stores, [:resource_graph, :resources, id], resource)
    {:ok, resource, new_stores}
  end

  defp execute(:resource_graph, :query, payload, state) do
    type_filter = Map.get(payload, :type)
    location_filter = Map.get(payload, :location)

    resources =
      state.stores.resource_graph.resources
      |> Map.values()
      |> Enum.filter(fn r ->
        (is_nil(type_filter) or r.type == type_filter) and
          (is_nil(location_filter) or r.location == location_filter)
      end)
      |> Enum.sort_by(& &1.id)

    {:ok, %{count: length(resources), data: resources}, state.stores}
  end

  defp execute(:resource_graph, :list_resources, _payload, state) do
    resources =
      state.stores.resource_graph.resources
      |> Map.values()
      |> Enum.sort_by(& &1.id)

    {:ok, %{resources: resources}, state.stores}
  end

  # 10. Microsoft Purview
  defp execute(
         :purview,
         :register_asset,
         %{qualified_name: qn, type_name: type_name} = payload,
         state
       ) do
    guid = "purview-" <> (sha256_hex({qn, type_name}) |> binary_part(0, 12))

    asset = %{
      guid: guid,
      qualified_name: qn,
      type_name: type_name,
      classifications: Map.get(payload, :classifications, []) |> Enum.sort()
    }

    new_stores = put_in(state.stores, [:purview, :assets, qn], asset)
    {:ok, asset, new_stores}
  end

  defp execute(
         :purview,
         :classify_asset,
         %{qualified_name: qn, classification: classification},
         state
       ) do
    case get_in(state.stores, [:purview, :assets, qn]) do
      nil ->
        {:error, {:not_found, :purview_asset, qn}}

      asset ->
        updated = %{
          asset
          | classifications: Enum.uniq([classification | asset.classifications]) |> Enum.sort()
        }

        new_stores = put_in(state.stores, [:purview, :assets, qn], updated)
        {:ok, updated, new_stores}
    end
  end

  defp execute(:purview, :get_lineage, %{qualified_name: qn}, state) do
    case get_in(state.stores, [:purview, :assets, qn]) do
      nil ->
        {:error, {:not_found, :purview_asset, qn}}

      asset ->
        {:ok, %{guid: asset.guid, qualified_name: qn, upstream: [], downstream: []}, state.stores}
    end
  end

  defp execute(:purview, :search_catalog, payload, state) do
    query = Map.get(payload, :query, "")

    matches =
      state.stores.purview.assets
      |> Map.values()
      |> Enum.filter(fn asset ->
        query == "" or String.contains?(asset.qualified_name, query) or
          query in asset.classifications
      end)
      |> Enum.sort_by(& &1.qualified_name)

    {:ok, %{count: length(matches), assets: matches}, state.stores}
  end

  defp execute(service_id, operation, _payload, _state) do
    {:error, {:invalid_payload, service_id, operation}}
  end

  # ---------------------------------------------------------------------------
  # Deterministic receipt generation
  # ---------------------------------------------------------------------------

  defp build_receipt(state, arm_ns, service_id, operation, payload, status, response, seq) do
    request_digest = sha256_hex(canonicalize(payload))
    response_digest = sha256_hex(canonicalize(response))

    receipt_id =
      compute_receipt_id(
        service_id,
        operation,
        state.tenant_id,
        state.subscription_id,
        status,
        seq,
        request_digest,
        response_digest
      )

    %{
      receipt_id: receipt_id,
      service: service_id,
      operation: operation,
      arm_namespace: arm_ns,
      tenant_id: state.tenant_id,
      subscription_id: state.subscription_id,
      egress: :zero_egress,
      status: status,
      sequence: seq,
      request_digest: request_digest,
      response_digest: response_digest
    }
  end

  defp compute_receipt_id(
         service_id,
         operation,
         tenant_id,
         subscription_id,
         status,
         seq,
         req_digest,
         resp_digest
       ) do
    sha256_hex(
      {:azure_ten_receipt_v1, service_id, operation, tenant_id, subscription_id, status, seq,
       req_digest, resp_digest}
    )
  end

  defp canonicalize(map) when is_map(map) do
    map
    |> Enum.map(fn {k, v} -> {k, canonicalize(v)} end)
    |> Enum.sort_by(fn {k, _} -> to_string(k) end)
  end

  defp canonicalize(list) when is_list(list), do: Enum.map(list, &canonicalize/1)
  defp canonicalize(other), do: other

  defp sha256_hex(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term))
    |> Base.encode16(case: :lower)
  end
end
