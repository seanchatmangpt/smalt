defmodule Smalt.EventGrid.BlobNotifier do
  @moduledoc """
  Loopback Event Grid webhook delivery for `Microsoft.Storage.BlobCreated`
  events emitted on successful PutBlob (HTTP 201) on the egress data plane.

  Delivers ONLY to verified loopback webhook URLs (`127.0.0.1`, `localhost`,
  `::1`) registered under `Microsoft.EventGrid/systemTopics/.../eventSubscriptions`
  in `:smalt_eg_topics` (`Smalt.Store`). Non-loopback URLs are refused
  fail-closed.
  """

  @behaviour Plug
  import Plug.Conn

  alias Smalt.Store

  @eg_table :smalt_eg_topics
  @event_type "Microsoft.Storage.BlobCreated"
  @loopback_hosts MapSet.new(["127.0.0.1", "localhost", "::1", "[::1]"])
  @reserved_prefixes MapSet.new([
                       "kv",
                       "dbs",
                       "attest",
                       "snapshots",
                       "segments",
                       "subscriptions",
                       "metadata",
                       "v1.0",
                       "v2",
                       "schemas",
                       "revisions",
                       "managedstorage",
                       "$schemagroups",
                       "apim-gw",
                       "topics",
                       "eventgrid",
                       "healthz",
                       "openai",
                       "cognitiveservices",
                       "acr",
                       "saas"
                     ])

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "PUT", path_info: [account, container | blob_parts]} = conn, _opts)
      when blob_parts != [] do
    if MapSet.member?(@reserved_prefixes, String.downcase(account)) or
         Map.has_key?(conn.query_params, "comp") or
         Map.has_key?(conn.query_params, "restype") do
      conn
    else
      blob_name = Enum.join(blob_parts, "/")
      content_type = List.first(get_req_header(conn, "content-type")) || "application/octet-stream"
      content_length = parse_content_length(get_req_header(conn, "content-length"))
      blob_url = "#{conn.scheme}://#{conn.host}:#{conn.port}#{conn.request_path}"

      register_before_send(conn, fn resp_conn ->
        if resp_conn.status == 201 do
          etag = List.first(get_resp_header(resp_conn, "etag")) || ""

          Task.start(fn ->
            deliver_blob_created(account, container, blob_name, %{
              content_type: content_type,
              content_length: content_length,
              etag: etag,
              url: blob_url
            })
          end)
        end

        resp_conn
      end)
    end
  end

  def call(conn, _opts), do: conn

  @doc "Delivers a `Microsoft.Storage.BlobCreated` event to matching loopback Event Grid webhooks."
  @spec deliver_blob_created(String.t(), String.t(), String.t(), map()) :: :ok
  def deliver_blob_created(account, container, blob_name, meta \\ %{}) do
    if :ets.whereis(@eg_table) != :undefined do
      matching_webhooks(account)
      |> Enum.each(fn {source, endpoint_url} ->
        event = build_event(source, container, blob_name, meta)
        post_loopback_webhook(endpoint_url, [event])
      end)
    end

    :ok
  end

  defp matching_webhooks(account) do
    acct_suffix = "/storageaccounts/" <> String.downcase(account)
    all = Store.list_prefix(@eg_table, "")

    topics_by_id =
      all
      |> Enum.filter(fn rec ->
        is_map(rec) and
          rec["type"] == "Microsoft.EventGrid/systemTopics" and
          storage_source_match?(get_in(rec, ["properties", "source"]), acct_suffix)
      end)
      |> Map.new(fn rec -> {downcase_or_empty(rec["id"]), rec} end)

    if map_size(topics_by_id) == 0 do
      []
    else
      all
      |> Enum.filter(fn rec ->
        is_map(rec) and rec["type"] == "Microsoft.EventGrid/systemTopics/eventSubscriptions"
      end)
      |> Enum.flat_map(fn sub ->
        topic_id = downcase_or_empty(get_in(sub, ["properties", "topic"]))
        dest = if is_map(get_in(sub, ["properties", "destination"])), do: get_in(sub, ["properties", "destination"]), else: %{}
        url = get_in(dest, ["properties", "endpointUrl"])

        with %{} = topic <- Map.get(topics_by_id, topic_id),
             "WebHook" <- dest["endpointType"],
             true <- loopback_url?(url),
             true <- event_type_admitted?(get_in(sub, ["properties", "filter"]), @event_type) do
          [{get_in(topic, ["properties", "source"]) || topic["id"], url}]
        else
          _ -> []
        end
      end)
    end
  end

  defp storage_source_match?(source, suffix) when is_binary(source) do
    String.ends_with?(String.downcase(source), suffix)
  end

  defp storage_source_match?(_, _), do: false

  defp event_type_admitted?(%{"includedEventTypes" => types}, event_type) when is_list(types) do
    types == [] or Enum.member?(types, event_type) or Enum.member?(types, "All")
  end

  defp event_type_admitted?(_, _), do: true

  defp downcase_or_empty(val) when is_binary(val), do: String.downcase(val)
  defp downcase_or_empty(_), do: ""

  defp loopback_url?(url) when is_binary(url) do
    if String.contains?(url, ["\\", "\r", "\n", "\0"]) do
      false
    else
      case URI.new(url) do
        {:ok, %URI{scheme: scheme, userinfo: nil, host: host, port: port}}
        when is_binary(scheme) and is_binary(host) ->
          String.downcase(scheme) in ["http", "https"] and
            (is_nil(port) or (is_integer(port) and port in 1..65_535)) and
            MapSet.member?(@loopback_hosts, String.downcase(host))

        _ ->
          false
      end
    end
  end

  defp loopback_url?(_), do: false

  defp build_event(source, container, blob_name, meta) do
    now = DateTime.utc_now() |> DateTime.to_iso8601()

    %{
      "specversion" => "1.0",
      "type" => @event_type,
      "eventType" => @event_type,
      "source" => source,
      "topic" => source,
      "subject" => "/blobServices/default/containers/#{container}/blobs/#{blob_name}",
      "id" => random_uuid(),
      "time" => now,
      "eventTime" => now,
      "datacontenttype" => "application/json",
      "dataVersion" => "1.0",
      "data" => %{
        "api" => "PutBlob",
        "contentType" => Map.get(meta, :content_type, "application/octet-stream"),
        "contentLength" => Map.get(meta, :content_length, 0),
        "blobType" => "BlockBlob",
        "url" => Map.get(meta, :url, ""),
        "eTag" => Map.get(meta, :etag, "")
      }
    }
  end

  defp post_loopback_webhook(url, events) do
    if loopback_url?(url) do
      _ = :inets.start()
      body = Jason.encode!(events)

      headers = [
        {~c"aeg-event-type", ~c"Notification"},
        {~c"aeg-data-version", ~c"1.0"}
      ]

      _ =
        :httpc.request(
          :post,
          {String.to_charlist(url), headers, ~c"application/cloudevents-batch+json; charset=utf-8", body},
          [{:timeout, 3000}, {:connect_timeout, 1500}, {:autoredirect, false}],
          []
        )
    end

    :ok
  end

  defp parse_content_length([val | _]) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {n, ""} when n >= 0 -> n
      _ -> 0
    end
  end

  defp parse_content_length(_), do: 0

  defp random_uuid do
    <<a::binary-size(8), b::binary-size(4), c::binary-size(4), d::binary-size(4), e::binary-size(12)>> =
      :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

    "#{a}-#{b}-#{c}-#{d}-#{e}"
  end
end
