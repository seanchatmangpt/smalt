defmodule Smalt.FFB.MsWireCompat do
  @moduledoc """
  Byte-for-byte wire-protocol compatibility response builders for Microsoft
  JS (`@azure/storage-blob`, `@microsoft/microsoft-graph-client`,
  `powerbi-client`, `botframework-directlinejs`, Dataverse OData v4) and Python
  (`azure-storage-blob`, `msgraph-sdk`, `azure-purview-catalog`, Fabric/OneLake
  REST, Power Automate/Logic Apps, Dataverse Web API) SDK clients.

  Every builder returns a deterministic `%{status, headers, body}` map with
  stable JSON key ordering and deterministic defaults for request IDs, ETags,
  and Content-MD5 digests. Zero external runtime dependencies.
  """

  @type header :: {String.t(), String.t()}
  @type response :: %{
          status: pos_integer(),
          headers: [header()],
          body: binary()
        }

  @default_dataverse_base "https://org.crm.dynamics.com"
  @default_graph_base "https://graph.microsoft.com"
  @azure_storage_version "2023-11-03"

  # ---------------------------------------------------------------------------
  # 1. Dataverse / Dynamics 365 OData v4 Web API
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `200 OK` Dataverse OData v4 collection response for
  `GET /api/data/v9.2/<entity_set>`.
  """
  @spec dataverse_list(String.t(), [map()], keyword()) :: response()
  def dataverse_list(entity_set, records, opts \\ [])
      when is_binary(entity_set) and is_list(records) do
    base_url = Keyword.get(opts, :base_url, @default_dataverse_base)
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"dataverse_list", entity_set}) end)
    odata_context = Keyword.get(opts, :odata_context, "#{base_url}/api/data/v9.2/$metadata##{entity_set}")

    fields = [
      {"@odata.context", odata_context},
      {"value", records}
    ]

    fields =
      case Keyword.get(opts, :next_link) || Keyword.get(opts, :odata_next_link) do
        nil -> fields
        next_link when is_binary(next_link) -> fields ++ [{"@odata.nextLink", next_link}]
      end

    payload = {:ordered_object, fields}

    %{
      status: 200,
      headers: [
        {"OData-Version", "4.0"},
        {"OData-MaxVersion", "4.0"},
        {"Content-Type", "application/json; odata.metadata=minimal; charset=utf-8"},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json(payload)
    }
  end

  @doc """
  Builds a `204 No Content` Dataverse OData v4 create response for
  `POST /api/data/v9.2/<entity_set>` with an exact `OData-EntityId` header.
  """
  @spec dataverse_create(String.t(), String.t(), keyword()) :: response()
  def dataverse_create(entity_set, entity_id, opts \\ [])
      when is_binary(entity_set) and is_binary(entity_id) do
    base_url = Keyword.get(opts, :base_url, @default_dataverse_base)
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"dataverse_create", entity_set, entity_id}) end)
    entity_uri = "#{base_url}/api/data/v9.2/#{entity_set}(#{entity_id})"

    %{
      status: 204,
      headers: [
        {"OData-Version", "4.0"},
        {"OData-MaxVersion", "4.0"},
        {"OData-EntityId", entity_uri},
        {"x-ms-request-id", request_id}
      ],
      body: ""
    }
  end

  # ---------------------------------------------------------------------------
  # 2. Power BI / Microsoft Fabric REST API
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `200 OK` Power BI `executeQueries` response for
  `POST /v1.0/myorg/groups/<groupId>/datasets/<datasetId>/executeQueries`.
  """
  @spec powerbi_execute_queries([map()], keyword()) :: response()
  def powerbi_execute_queries(rows, opts \\ []) when is_list(rows) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"powerbi_execute_queries", length(rows)}) end)

    payload =
      {:ordered_object,
       [
         {"results",
          [
            {:ordered_object,
             [
               {"tables",
                [
                  {:ordered_object,
                   [
                     {"rows", rows}
                   ]}
                ]}
             ]}
          ]}
       ]}

    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; charset=utf-8"},
        {"RequestId", request_id},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json(payload)
    }
  end

  @doc """
  Builds a `200 OK` Microsoft Fabric workspace items response for
  `GET /v1/workspaces/<workspaceId>/items`.
  """
  @spec fabric_list_items(String.t(), [map()], keyword()) :: response()
  def fabric_list_items(workspace_id, items, opts \\ [])
      when is_binary(workspace_id) and is_list(items) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"fabric_list_items", workspace_id}) end)

    fields = [{"value", items}]

    fields =
      case Keyword.get(opts, :continuation_token) do
        nil -> fields
        token -> fields ++ [{"continuationToken", token}]
      end

    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; charset=utf-8"},
        {"RequestId", request_id},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json({:ordered_object, fields})
    }
  end

  # ---------------------------------------------------------------------------
  # 3. Microsoft Graph / Purview REST API
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `200 OK` Microsoft Graph / Purview collection response for
  `GET /v1.0/<resource_path>`.
  """
  @spec graph_list(String.t(), [map()], keyword()) :: response()
  def graph_list(resource_path, values, opts \\ [])
      when is_binary(resource_path) and is_list(values) do
    base_url = Keyword.get(opts, :base_url, @default_graph_base)
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"graph_list", resource_path}) end)
    client_request_id = Keyword.get(opts, :client_request_id, request_id)
    odata_context = Keyword.get(opts, :odata_context, "#{base_url}/v1.0/$metadata##{resource_path}")

    fields = [
      {"@odata.context", odata_context},
      {"value", values}
    ]

    fields =
      case Keyword.get(opts, :next_link) || Keyword.get(opts, :odata_next_link) do
        nil -> fields
        next_link when is_binary(next_link) -> fields ++ [{"@odata.nextLink", next_link}]
      end

    payload = {:ordered_object, fields}

    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; odata.metadata=minimal; charset=utf-8"},
        {"request-id", request_id},
        {"client-request-id", client_request_id}
      ],
      body: encode_json(payload)
    }
  end

  # ---------------------------------------------------------------------------
  # 4. Azure Blob / OneLake DFS REST API
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `200 OK` Azure Blob / OneLake DFS `Get Blob` response with exact
  `x-ms-version: 2023-11-03`, `x-ms-request-id`, `x-ms-blob-type: BlockBlob`,
  `ETag`, and base64 `Content-MD5` headers.
  """
  @spec blob_get(binary(), keyword()) :: response()
  def blob_get(content, opts \\ []) when is_binary(content) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"blob_get", content}) end)
    content_type = Keyword.get(opts, :content_type, "application/octet-stream")
    etag = Keyword.get_lazy(opts, :etag, fn -> deterministic_etag(content) end)
    content_md5 = content_md5_base64(content)

    %{
      status: 200,
      headers: [
        {"x-ms-version", @azure_storage_version},
        {"x-ms-request-id", request_id},
        {"x-ms-blob-type", "BlockBlob"},
        {"ETag", etag},
        {"Content-MD5", content_md5},
        {"Content-Type", content_type},
        {"Content-Length", Integer.to_string(byte_size(content))}
      ],
      body: content
    }
  end

  @doc """
  Builds a `200 OK` Azure Blob Storage `List Blobs` XML response
  (`GET /<container>?restype=container&comp=list`) with `<EnumerationResults>`
  envelope, `<Blobs>`, and `<NextMarker>` pagination.
  """
  @spec blob_list(String.t(), [String.t() | map()], keyword()) :: response()
  def blob_list(container_name, blobs, opts \\ [])
      when is_binary(container_name) and is_list(blobs) do
    request_id =
      Keyword.get_lazy(opts, :request_id, fn ->
        deterministic_uuid({"blob_list", container_name, length(blobs)})
      end)

    service_endpoint =
      Keyword.get(opts, :service_endpoint, "https://account.blob.core.windows.net/")

    prefix = Keyword.get(opts, :prefix)
    marker = Keyword.get(opts, :marker)
    max_results = Keyword.get(opts, :max_results)
    next_marker = Keyword.get(opts, :next_marker, "")

    blobs_xml =
      blobs
      |> Enum.map(&encode_blob_xml/1)
      |> IO.iodata_to_binary()

    prefix_xml = if is_binary(prefix), do: "<Prefix>#{xml_escape(prefix)}</Prefix>", else: ""
    marker_xml = if is_binary(marker), do: "<Marker>#{xml_escape(marker)}</Marker>", else: ""

    max_results_xml =
      if is_integer(max_results), do: "<MaxResults>#{max_results}</MaxResults>", else: ""

    next_marker_xml =
      if is_binary(next_marker) and next_marker != "" do
        "<NextMarker>#{xml_escape(next_marker)}</NextMarker>"
      else
        "<NextMarker />"
      end

    body =
      ~s(<?xml version="1.0" encoding="utf-8"?>) <>
        ~s(<EnumerationResults ServiceEndpoint="#{xml_escape(service_endpoint)}" ContainerName="#{xml_escape(container_name)}">) <>
        prefix_xml <>
        marker_xml <>
        max_results_xml <>
        "<Blobs>" <>
        blobs_xml <>
        "</Blobs>" <>
        next_marker_xml <>
        "</EnumerationResults>"

    %{
      status: 200,
      headers: [
        {"x-ms-version", @azure_storage_version},
        {"x-ms-request-id", request_id},
        {"Content-Type", "application/xml"}
      ],
      body: body
    }
  end

  defp encode_blob_xml(name) when is_binary(name) do
    encode_blob_xml(%{name: name})
  end

  defp encode_blob_xml(blob) when is_map(blob) do
    name = Map.get(blob, :name) || Map.get(blob, "name") || ""
    size = Map.get(blob, :size) || Map.get(blob, "size") || 0
    content_type = Map.get(blob, :content_type) || Map.get(blob, "content_type") || "application/octet-stream"
    etag = Map.get(blob, :etag) || Map.get(blob, "etag") || deterministic_etag(name)
    content_md5 = Map.get(blob, :content_md5) || Map.get(blob, "content_md5") || content_md5_base64(name)
    blob_type = Map.get(blob, :blob_type) || Map.get(blob, "blob_type") || "BlockBlob"
    last_modified = Map.get(blob, :last_modified) || Map.get(blob, "last_modified")

    last_modified_xml =
      if is_binary(last_modified) and last_modified != "" do
        "<Last-Modified>#{xml_escape(last_modified)}</Last-Modified>"
      else
        ""
      end

    "<Blob>" <>
      "<Name>#{xml_escape(name)}</Name>" <>
      "<Properties>" <>
      last_modified_xml <>
      "<Content-Length>#{size}</Content-Length>" <>
      "<Content-Type>#{xml_escape(content_type)}</Content-Type>" <>
      "<Etag>#{xml_escape(etag)}</Etag>" <>
      "<Content-MD5>#{xml_escape(content_md5)}</Content-MD5>" <>
      "<BlobType>#{xml_escape(blob_type)}</BlobType>" <>
      "</Properties>" <>
      "</Blob>"
  end

  defp xml_escape(str) when is_binary(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  @doc """
  Builds a `201 Created` Azure Blob / OneLake DFS `Put Blob` response with exact
  `x-ms-version: 2023-11-03`, `x-ms-request-id`, `x-ms-blob-type: BlockBlob`,
  `ETag`, and base64 `Content-MD5` headers.
  """
  @spec blob_put(binary(), keyword()) :: response()
  def blob_put(content, opts \\ []) when is_binary(content) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"blob_put", content}) end)
    etag = Keyword.get_lazy(opts, :etag, fn -> deterministic_etag(content) end)
    content_md5 = content_md5_base64(content)

    headers = [
      {"x-ms-version", @azure_storage_version},
      {"x-ms-request-id", request_id},
      {"x-ms-blob-type", "BlockBlob"},
      {"ETag", etag},
      {"Content-MD5", content_md5}
    ]

    headers =
      case Keyword.get(opts, :last_modified) do
        lm when is_binary(lm) and lm != "" -> headers ++ [{"Last-Modified", lm}]
        _ -> headers
      end

    %{
      status: 201,
      headers: headers,
      body: ""
    }
  end

  @doc """
  Builds a `206 Partial Content` Azure Blob `Get Blob` range response with
  `Content-Range`, `Content-Length`, `x-ms-blob-content-md5`, and optional slice
  `Content-MD5` headers required by `azure-storage-blob` `download_blob()`.
  """
  @spec blob_get_range(binary(), keyword()) :: response()
  def blob_get_range(slice, opts) when is_binary(slice) do
    first = Keyword.fetch!(opts, :first)
    last = Keyword.fetch!(opts, :last)
    total = Keyword.fetch!(opts, :total)
    full_md5 = Keyword.fetch!(opts, :full_md5)
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"blob_get_range", first, last, total, full_md5}) end)
    content_type = Keyword.get(opts, :content_type, "application/octet-stream")
    etag = Keyword.get_lazy(opts, :etag, fn -> deterministic_etag(slice) end)
    last_modified = Keyword.get(opts, :last_modified, rfc1123_now())

    headers = [
      {"x-ms-version", @azure_storage_version},
      {"x-ms-request-id", request_id},
      {"x-ms-blob-type", "BlockBlob"},
      {"Accept-Ranges", "bytes"},
      {"ETag", etag},
      {"Last-Modified", last_modified},
      {"x-ms-blob-content-md5", full_md5},
      {"Content-Range", "bytes #{first}-#{last}/#{total}"},
      {"Content-Type", content_type},
      {"Content-Length", Integer.to_string(byte_size(slice))}
    ]

    headers =
      if Keyword.get(opts, :include_range_md5, false) do
        headers ++ [{"Content-MD5", content_md5_base64(slice)}]
      else
        headers
      end

    %{
      status: 206,
      headers: headers,
      body: slice
    }
  end

  @doc """
  Builds a `200 OK` Azure Blob `Get Blob Properties` (`HEAD`) response with
  exact `Content-Length`, `ETag`, `Content-MD5`, `Accept-Ranges`, and
  `Last-Modified` headers and an empty body.
  """
  @spec blob_head(binary(), keyword()) :: response()
  def blob_head(content, opts \\ []) when is_binary(content) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"blob_head", content}) end)
    content_type = Keyword.get(opts, :content_type, "application/octet-stream")
    etag = Keyword.get_lazy(opts, :etag, fn -> deterministic_etag(content) end)
    last_modified = Keyword.get(opts, :last_modified, rfc1123_now())
    content_md5 = content_md5_base64(content)

    %{
      status: 200,
      headers: [
        {"x-ms-version", @azure_storage_version},
        {"x-ms-request-id", request_id},
        {"x-ms-blob-type", "BlockBlob"},
        {"Accept-Ranges", "bytes"},
        {"ETag", etag},
        {"Last-Modified", last_modified},
        {"Content-MD5", content_md5},
        {"Content-Type", content_type},
        {"Content-Length", Integer.to_string(byte_size(content))}
      ],
      body: ""
    }
  end

  @doc """
  Builds a `202 Accepted` Azure Blob `Delete Blob` response.
  """
  @spec blob_delete(keyword()) :: response()
  def blob_delete(opts \\ []) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"blob_delete", opts[:key] || "default"}) end)

    %{
      status: 202,
      headers: [
        {"x-ms-version", @azure_storage_version},
        {"x-ms-request-id", request_id}
      ],
      body: ""
    }
  end

  @doc """
  Builds a `201 Created` Azure Blob Storage `Create Container` response.
  """
  @spec container_create(String.t(), keyword()) :: response()
  def container_create(container, opts \\ []) when is_binary(container) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"container_create", container}) end)
    etag = Keyword.get_lazy(opts, :etag, fn -> deterministic_etag(container) end)
    last_modified = Keyword.get(opts, :last_modified, rfc1123_now())

    %{
      status: 201,
      headers: [
        {"x-ms-version", @azure_storage_version},
        {"x-ms-request-id", request_id},
        {"ETag", etag},
        {"Last-Modified", last_modified}
      ],
      body: ""
    }
  end

  @doc """
  Builds a `202 Accepted` Azure Blob Storage `Delete Container` response.
  """
  @spec container_delete(String.t(), keyword()) :: response()
  def container_delete(container, opts \\ []) when is_binary(container) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"container_delete", container}) end)

    %{
      status: 202,
      headers: [
        {"x-ms-version", @azure_storage_version},
        {"x-ms-request-id", request_id}
      ],
      body: ""
    }
  end

  @doc """
  Builds an Azure Blob Storage XML error response with `x-ms-error-code`.
  """
  @spec blob_error(pos_integer(), String.t(), String.t(), [header()]) :: response()
  def blob_error(status, code, message, extra_headers \\ [])
      when is_integer(status) and is_binary(code) and is_binary(message) do
    request_id = deterministic_uuid({"blob_error", status, code, message})

    body =
      ~s(<?xml version="1.0" encoding="utf-8"?>) <>
        "<Error>" <>
        "<Code>#{xml_escape(code)}</Code>" <>
        "<Message>#{xml_escape(message)}\nRequestId:#{request_id}</Message>" <>
        "</Error>"

    %{
      status: status,
      headers:
        [
          {"x-ms-version", @azure_storage_version},
          {"x-ms-request-id", request_id},
          {"x-ms-error-code", code},
          {"Content-Type", "application/xml"}
        ] ++ extra_headers,
      body: body
    }
  end

  @doc false
  @spec rfc1123_now() :: String.t()
  def rfc1123_now do
    {{y, m, d}, {hh, mm, ss}} = :calendar.universal_time()
    dow = elem({"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"}, :calendar.day_of_the_week({y, m, d}) - 1)
    mon = elem({"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}, m - 1)
    "#{dow}, #{pad2(d)} #{mon} #{y} #{pad2(hh)}:#{pad2(mm)}:#{pad2(ss)} GMT"
  end

  defp pad2(n) when n < 10, do: "0#{n}"
  defp pad2(n), do: Integer.to_string(n)

  # ---------------------------------------------------------------------------
  # 5. Power Automate (RPA) / Logic Apps REST API
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `202 Accepted` Power Automate / Logic Apps trigger callback response
  with `x-ms-workflow-run-id` and `Location` headers.
  """
  @spec logic_apps_trigger_accepted(String.t(), String.t(), keyword()) :: response()
  def logic_apps_trigger_accepted(run_id, location, opts \\ [])
      when is_binary(run_id) and is_binary(location) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"logic_apps_trigger", run_id}) end)

    %{
      status: 202,
      headers: [
        {"x-ms-workflow-run-id", run_id},
        {"Location", location},
        {"x-ms-request-id", request_id}
      ],
      body: ""
    }
  end

  @doc """
  Builds a `200 OK` Power Automate / Logic Apps run history response with
  `name`, `type: "Microsoft.Logic/workflows/runs"`, and `properties`.
  """
  @spec logic_apps_run_history(String.t(), map(), keyword()) :: response()
  def logic_apps_run_history(run_name, outputs, opts \\ [])
      when is_binary(run_name) and is_map(outputs) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"logic_apps_run_history", run_name}) end)
    status = Keyword.get(opts, :status, "Succeeded")

    payload =
      {:ordered_object,
       [
         {"name", run_name},
         {"type", "Microsoft.Logic/workflows/runs"},
         {"properties",
          {:ordered_object,
           [
             {"status", status},
             {"outputs", outputs}
           ]}}
       ]}

    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; charset=utf-8"},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json(payload)
    }
  end

  # ---------------------------------------------------------------------------
  # 6. Power BI Embedded (`powerbi-client` JS SDK)
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `200 OK` Power BI Embedded `GenerateToken` response with exact
  `token`, `tokenId`, and `expiration` fields.
  """
  @spec powerbi_generate_token(keyword()) :: response()
  def powerbi_generate_token(opts \\ []) do
    token_id = Keyword.get_lazy(opts, :token_id, fn -> deterministic_uuid({"powerbi_token_id", opts[:token] || "default"}) end)
    token = Keyword.get(opts, :token, "H4sIAAAAAAAEAB_deterministic_embed_token")
    expiration = Keyword.get(opts, :expiration, "2026-12-31T23:59:59Z")
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"powerbi_generate_token", token_id}) end)

    payload =
      {:ordered_object,
       [
         {"token", token},
         {"tokenId", token_id},
         {"expiration", expiration}
       ]}

    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; charset=utf-8"},
        {"RequestId", request_id},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json(payload)
    }
  end

  # ---------------------------------------------------------------------------
  # 7. Copilot Studio / Bot Framework Direct Line 3.0
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `201 Created` Direct Line 3.0 response for
  `POST /v3/directline/conversations`.
  """
  @spec directline_start_conversation(String.t(), keyword()) :: response()
  def directline_start_conversation(conversation_id, opts \\ [])
      when is_binary(conversation_id) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"directline_start", conversation_id}) end)
    token = Keyword.get(opts, :token, "dl3-token-#{conversation_id}")
    expires_in = Keyword.get(opts, :expires_in, 1800)

    stream_url =
      Keyword.get(
        opts,
        :stream_url,
        "wss://directline.botframework.com/v3/directline/conversations/#{conversation_id}/stream?watermark=-"
      )

    payload =
      {:ordered_object,
       [
         {"conversationId", conversation_id},
         {"token", token},
         {"expires_in", expires_in},
         {"streamUrl", stream_url}
       ]}

    %{
      status: 201,
      headers: [
        {"Content-Type", "application/json; charset=utf-8"},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json(payload)
    }
  end

  @doc """
  Builds a `200 OK` Direct Line 3.0 response for
  `POST /v3/directline/conversations/:id/activities`.
  """
  @spec directline_post_activity(String.t(), String.t(), keyword()) :: response()
  def directline_post_activity(conversation_id, activity_id, opts \\ [])
      when is_binary(conversation_id) and is_binary(activity_id) do
    request_id =
      Keyword.get_lazy(opts, :request_id, fn ->
        deterministic_uuid({"directline_activity", conversation_id, activity_id})
      end)

    full_id =
      if String.contains?(activity_id, "|") do
        activity_id
      else
        "#{conversation_id}|#{activity_id}"
      end

    payload = {:ordered_object, [{"id", full_id}]}

    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; charset=utf-8"},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json(payload)
    }
  end

  # ---------------------------------------------------------------------------
  # 8. Microsoft Purview Atlas v2 (`azure-purview-catalog`)
  # ---------------------------------------------------------------------------

  @doc """
  Builds a `200 OK` Microsoft Purview Atlas v2 response for
  `GET /datamap/api/atlas/v2/entity/guid/:guid`.
  """
  @spec purview_atlas_entity(String.t(), String.t(), map(), keyword()) :: response()
  def purview_atlas_entity(guid, type_name, attributes, opts \\ [])
      when is_binary(guid) and is_binary(type_name) and is_map(attributes) do
    request_id = Keyword.get_lazy(opts, :request_id, fn -> deterministic_uuid({"purview_atlas_entity", guid}) end)
    status = Keyword.get(opts, :status, "ACTIVE")

    payload =
      {:ordered_object,
       [
         {"entity",
          {:ordered_object,
           [
             {"typeName", type_name},
             {"attributes", attributes},
             {"guid", guid},
             {"status", status}
           ]}}
       ]}

    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; charset=utf-8"},
        {"x-ms-request-id", request_id}
      ],
      body: encode_json(payload)
    }
  end

  # ---------------------------------------------------------------------------
  # Deterministic Helpers
  # ---------------------------------------------------------------------------

  @doc false
  @spec content_md5_base64(binary()) :: String.t()
  def content_md5_base64(content) when is_binary(content) do
    :crypto.hash(:md5, content) |> Base.encode64()
  end

  @doc false
  @spec deterministic_etag(binary()) :: String.t()
  def deterministic_etag(content) when is_binary(content) do
    hex =
      :crypto.hash(:sha256, content)
      |> Base.encode16(case: :upper)
      |> binary_part(0, 15)

    ~s("0x#{hex}")
  end

  @doc false
  @spec deterministic_uuid(term()) :: String.t()
  def deterministic_uuid(seed) do
    <<a::binary-size(4), b::binary-size(2), _ver::4, c::12, _var::2, d::14, e::binary-size(6), _::binary>> =
      :crypto.hash(:sha256, :erlang.term_to_binary(seed))

    <<
      Base.encode16(a, case: :lower)::binary,
      "-",
      Base.encode16(b, case: :lower)::binary,
      "-",
      Base.encode16(<<4::4, c::12>>, case: :lower)::binary,
      "-",
      Base.encode16(<<2::2, d::14>>, case: :lower)::binary,
      "-",
      Base.encode16(e, case: :lower)::binary
    >>
  end

  defp encode_json(term), do: IO.iodata_to_binary(encode_json_iodata(term))

  defp encode_json_iodata({:ordered_object, pairs}) do
    entries =
      Enum.map_intersperse(pairs, ",", fn {k, v} ->
        [JSON.encode_to_iodata!(to_string(k)), ":", encode_json_iodata(v)]
      end)

    ["{", entries, "}"]
  end

  defp encode_json_iodata(map) when is_map(map) do
    pairs =
      map
      |> Enum.map(fn {k, v} -> {to_string(k), v} end)
      |> Enum.sort_by(&elem(&1, 0))

    encode_json_iodata({:ordered_object, pairs})
  end

  defp encode_json_iodata(list) when is_list(list) do
    ["[", Enum.map_intersperse(list, ",", &encode_json_iodata/1), "]"]
  end

  defp encode_json_iodata(scalar), do: JSON.encode_to_iodata!(scalar)
end
