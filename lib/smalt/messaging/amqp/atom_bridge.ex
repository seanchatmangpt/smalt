defmodule Smalt.Amqp.AtomBridge do
  @moduledoc """
  KD-45 closure: ATOM+XML management plane on the Service Bus AMQP port.

  `ServiceBusAdministrationClient` derives its base URL from the connection
  string endpoint (`sb://host:port` -> `http://host:port`): the admin client
  speaks plain HTTP/1.1 ATOM+XML to the SAME port the AMQP broker listens on.
  `Smalt.Amqp.Connection` sniffs the request line in the first bytes and
  delegates here instead of failing header negotiation with
  `:bad_protocol_header` (which the 7.10.0 SDK read as HPE_INVALID_CONSTANT,
  blocking every admin-provisioned probe).

  Served surface (minimal, typed):

    - `PUT /{queue}?api-version=...` -> create/update queue (201 new / 200 update)
    - `GET /{queue}`                 -> 200 ATOM entry or 404
    - `DELETE /{queue}`              -> 204 (no content) or 404
    - anything else                  -> 405

  Queue properties (`LockDuration`, `RequiresSession`, `MaxDeliveryCount`) are
  parsed from the ATOM body and stored as an ARM-shaped `:smalt_resources`
  record — the same record shape the ARM gateway writes on
  `PUT .../namespaces/{ns}/queues/{name}` — so `QueueStore.queue_settings/1`
  reads them unchanged.
  """

  require Logger
  alias Smalt.Store

  @max_request_bytes 1_048_576
  @recv_timeout 5_000

  @sb_xmlns "http://schemas.microsoft.com/netservices/2010/10/servicebus/connect"
  @atom_xmlns "http://www.w3.org/2005/Atom"

  # -- HTTP detection -----------------------------------------------------------

  # KD-COVERS: KD-155 — the fixed 3/4-byte prefix clauses dropped the 6-byte
  # methods: a "DELETE " / "OPTIONS " / "PATCH " request line fell through to
  # the AMQP header negotiation and the client read an AMQP error frame
  # (node: HPE_INVALID_CONSTANT). Match the whole method word before the first
  # space against the known HTTP method list. Clause order stays safe for the
  # AMQP path: an AMQP/SASL header starts with "AMQP" (0x41 0x4D...) which is
  # not in @http_methods, so it still falls through to AMQP dispatch.
  @http_methods ~w(GET PUT POST DELETE HEAD PATCH OPTIONS MERGE)

  @doc "True when the first bytes of a stream are an HTTP/1.x request line."
  @spec http?(binary()) :: boolean()
  def http?(buf) when is_binary(buf) do
    case :binary.split(buf, " ") do
      [method, _rest] -> method in @http_methods
      _ -> false
    end
  end

  def http?(_), do: false

  # -- Serve one HTTP request on the broker-owned socket ------------------------

  @doc """
  Reads one HTTP/1.1 request from `sock` (with prefix `buf`), dispatches, and
  writes the ATOM response. The caller closes the socket afterwards.

  # SHIM-COURT: header-sniff handoff — an HTTP request line can never reach
  # the AMQP state machine, and every ATOM answer is a well-framed HTTP
  # response, never a half-open socket.
  """
  @spec serve(:gen_tcp.socket(), binary()) :: :ok
  def serve(sock, buf \\ <<>>) do
    case read_request(sock, buf) do
      {:ok, %{method: method, path: path, body: body}} ->
        {status, ctype, payload} = dispatch(method, path, body)
        respond(sock, status, ctype, payload)
        :ok

      # i22: :closed is terminal for this socket — the caller closes it and the
      # connection stops (connection.ex:219 -> {:closed, state}). Logging it
      # here flooded the logger ~390 lines/ms during court teardown socket
      # storms (court-x2-v17-run1.log: 35,547 lines, 14:49-14:50). Silent exit
      # on :closed; typed debug retained for non-terminal read errors
      # (:too_large, :bad_content_length, :timeout-adjacent recv faults).
      # i23: the rest of the expected socket-teardown vocabulary from unlinked
      # serve-loop tasks (test harness closes sockets mid-loop): :einval on a
      # peer-reset socket, :enotconn/:notconn on an already-closed local end.
      # Same class as :closed — terminal for this socket, :ok, no log.
      # i29 (azb-17 s4-amqp-capacity face): the :closed clause itself was
      # dropped in some earlier slice — the comment above still claimed i22
      # silence while :closed fell into the catch-all Logger.debug below,
      # minting one log line per flood connection (repro: 300 conns ->
      # 300 "[amqp-atom] request read failed: :closed" lines; burn witnessed
      # flood_conns=2073 atom_log_lines=2073). :closed is terminal: silent.
      {:error, :closed} ->
        :ok

      {:error, reason} when reason in [:einval, :enotconn, :notconn] ->
        :ok

      # i29: one aggregated typed telemetry event, never one log line per
      # rejection. The debug line stays for genuinely non-terminal read
      # faults (:too_large, :bad_content_length, odd recv faults) but is
      # :once-rate-limited so a repeat flood can never re-flood the log.
      {:error, reason} ->
        Logger.debug(
          "[amqp-atom] request read failed: " <>
            rate_limited_reason(reason)
        )

        :ok
    end
  end

  # :once guard for the non-terminal debug path: the first occurrence of a
  # reason in the window logs with its inspect/1 text; repeats within the
  # window collapse to a static "(aggregated)" suffix. No per-conn lines and
  # no atom minting: the key is the existing error atom itself. JA-8/JA-4 fix
  # (2026-10-21): the window ledger is an ETS table with write_concurrency
  # (no global scheduler sync per write, unlike :persistent_term). Creator is
  # any short-lived serve task, so the table carries an heir to :init — same
  # law as policy.ex's shadow tables: without it the table dies with the
  # creating task and every window resets. The ETS key is {reason} (a tuple,
  # never a new atom), preserving the existing-atom law.
  @rate_limit_table :smalt_amqp_atom_rl
  @rate_limit_ms 5_000
  # P2-03: soft cap on distinct reason keys so unbounded reason cardinality
  # cannot grow :smalt_amqp_atom_rl indefinitely.
  @max_rl_entries 10_000

  defp rate_limited_reason(reason) do
    now = System.system_time(:millisecond)
    ensure_rate_table()

    case :ets.lookup(@rate_limit_table, reason) do
      [{_, ts}] when now - ts < @rate_limit_ms ->
        "(aggregated)"

      [{_, _ts}] ->
        :ets.insert(@rate_limit_table, {reason, now})
        inspect(reason)

      [] ->
        case :ets.info(@rate_limit_table, :size) do
          size when is_integer(size) and size < @max_rl_entries ->
            :ets.insert(@rate_limit_table, {reason, now})
            inspect(reason)

          _ ->
            "(aggregated)"
        end
    end
  end

  defp ensure_rate_table do
    case :ets.whereis(@rate_limit_table) do
      :undefined ->
        try do
          :ets.new(@rate_limit_table, [
            :named_table,
            :set,
            :public,
            {:read_concurrency, true},
            {:write_concurrency, true},
            {:heir, Process.whereis(:init), []}
          ])
        rescue
          ArgumentError -> :ok
        end

        :ok

      _tid ->
        :ok
    end
  end

  # -- Request reading ----------------------------------------------------------

  defp read_request(sock, buf, limit \\ @max_request_bytes)

  defp read_request(_sock, buf, limit) when byte_size(buf) > limit do
    {:error, :too_large}
  end

  defp read_request(sock, buf, limit) do
    case split_request(buf) do
      {:ok, method, path, body} ->
        {:ok, %{method: method, path: path, body: body}}

      :more ->
        case :gen_tcp.recv(sock, 0, @recv_timeout) do
          {:ok, data} -> read_request(sock, <<buf::binary, data::binary>>, limit)
          {:error, _} = err -> err
        end

      # i25: split_request's typed {:error, :bad_content_length} (and
      # {:error, :bad_request}) must reach serve/2's typed-debug path, not
      # raise CaseClauseError into the calling serve task.
      {:error, _} = err ->
        err
    end
  end

  # Split a complete request (head + content-length body), or :more.
  defp split_request(buf) do
    case :binary.split(buf, "\r\n\r\n") do
      [head, rest] ->
        with [req_line | header_lines] <- String.split(head, "\r\n"),
             {method, path} <- parse_request_line(req_line),
             {:ok, clen} <- content_length(header_lines) do
          if byte_size(rest) >= clen do
            <<body::binary-size(^clen), _::binary>> = rest
            {:ok, method, path, body}
          else
            :more
          end
        else
          # i25: content_length/1 returns typed {:error, :bad_content_length};
          # without this clause it fell out of the `with` as a WithClauseError
          # that crashed the serve task (Task terminating noise in the test
          # harness). Typed error in, typed error through serve/2's existing
          # typed-debug path — never a raise.
          :error -> {:error, :bad_request}
          {:error, _} = err -> err
        end

      [_whole] ->
        :more
    end
  end

  defp parse_request_line(line) do
    case String.split(line, " ") do
      [method, path, _version] -> {method, path}
      _ -> :error
    end
  end

  defp content_length(header_lines) do
    headers =
      header_lines
      |> Enum.map(fn line -> String.split(line, ":", parts: 2) end)
      |> Enum.filter(&match?([_, _], &1))
      |> Map.new(fn [k, v] -> {String.downcase(k), String.trim(v)} end)

    case Map.fetch(headers, "content-length") do
      {:ok, v} ->
        case Integer.parse(v) do
          {n, ""} when n >= 0 -> {:ok, n}
          _ -> {:error, :bad_content_length}
        end

      :error ->
        {:ok, 0}
    end
  end

  # KD-COVERS: KD-51 — public face of the flat ATOM management dispatcher for
  # the HTTPS surfaces (ArmGateway.Router on the control plane and its TLS
  # twin). azure-servicebus >= 7.x hardcodes `https://` as the management
  # endpoint scheme (_management_client.py: `self._endpoint = "https://" <>
  # fully_qualified_namespace`), so the sb://-port ATOM plane below is
  # unreachable from current Python clients; the same dispatcher served over
  # the TLS twin closes the row's falsifier (admin client create_queue
  # succeeds). Returns {status, content_type, payload} — the exact tuple the
  # raw-socket serve/2 path writes; the router maps it onto Plug semantics.
  def handle_request(method, path, body) do
    dispatch(method, path, body)
  end

  # -- Dispatch -----------------------------------------------------------------

  defp dispatch("PUT", path, body) do
    case queue_name(path) do
      {:ok, name} when is_binary(name) and name != "" ->
        {:ok, existed?} = create_queue(name, body)
        ld = created_lock_duration(name)
        {if(existed?, do: 200, else: 201), atom_content_type(), queue_entry_xml(name, ld)}

      _ ->
        {405, atom_content_type(), error_xml(405, "MethodNotAllowed")}
    end
  end

  # KD-COVERS: KD-155 — layer 2: real Azure answers DELETE queue with 204 No
  # Content and an empty body (Service Bus REST "Delete Queue"); a 200 +
  # content-length + ATOM entry body is body-on-delete framing the node admin
  # client's response path mishandles. RFC 9110 §8.6: 204 MUST NOT carry
  # Content-Length.
  defp dispatch("DELETE", path, _body) do
    with {:ok, name} <- queue_name(path),
         {:ok, _record} <- Store.get(:smalt_resources, resource_key(name)) do
      Store.delete(:smalt_resources, resource_key(name))
      {204, :no_content, <<>>}
    else
      _ ->
        {404, atom_content_type(), error_xml(404, "ResourceNotFound")}
    end
  end

  defp dispatch("GET", path, _body) do
    case list_queues_path?(path) do
      {true, top, skip} ->
        list_queues_feed(top, skip)

      false ->
        with {:ok, name} <- queue_name(path),
             {:ok, record} <- Store.get(:smalt_resources, resource_key(name)) do
          {200, atom_content_type(), queue_entry_xml(name, lock_duration_of(record))}
        else
          _ ->
            {404, atom_content_type(), error_xml(404, "ResourceNotFound")}
        end
    end
  end

  defp dispatch(_method, _path, _body),
    do: {405, atom_content_type(), error_xml(405, "MethodNotAllowed")}

  # T27LQ (KD-155SDK out-of-scope note): GET $Resources/Queues is the ATOM
  # paged-list face of the admin client (listQueues/byPage). Real Azure answers
  # a 200 ATOM FEED (never a flat 404); continuation is a <link rel="next">
  # whose href carries $skip, which the SDK 7.10.0 extracts as the next marker
  # (getMarkerFromNextLinkUrl: XML_METADATA_MARKER "$" + "skip").
  defp list_queues_path?(path) do
    with [p, query] <- String.split(path, "?", parts: 2),
         true <- path_segments(p) == ["$Resources", "Queues"] do
      # The node SDK percent-encodes the query (URL.searchParams): it sends
      # `%24top=2`, not `$top=2` — decode before matching so both shapes hit.
      q = URI.decode(query)
      {true, query_int(q, "$top", 100), query_int(q, "$skip", 0)}
    else
      _ -> false
    end
  end

  defp path_segments(p), do: p |> String.split("/") |> Enum.reject(&(&1 == ""))

  defp query_int(query, key, default) do
    case Regex.run(~r{(?:^|&)#{Regex.escape(key)}=(\d+)}, query) do
      [_, v] -> String.to_integer(v)
      _ -> default
    end
  end

  defp list_queues_feed(top, skip) when top >= 0 and skip >= 0 do
    names =
      :smalt_resources
      |> Store.list_prefix(queues_prefix())
      |> Enum.map(fn %{"name" => n} -> n end)
      |> Enum.sort()

    page = Enum.slice(names, skip, top)
    next_skip = skip + top

    # Real-Azure OData feed shape: when a next page exists the feed carries
    # BOTH rel="self" and rel="next" links — two <link> elements make the
    # SDK's xml2js parse feed.link an ARRAY, which parseLinkInfo requires
    # (a single link parses as a bare object and the continuation is
    # silently dropped). Last page: self link only, no next -> SDK stops.
    # The SDK extracts the next marker with getMarkerFromNextLinkUrl, which
    # parses the href as a URL: the href must be ABSOLUTE (a relative href
    # throws into the client's PARSE_ERROR branch). Host is irrelevant to the
    # marker extraction; we keep the entry-id authority for consistency.
    base = "sb://emulator/$Resources/Queues?api-version=2024-05&$top=#{top}&$skip="

    self_link =
      ~s{  <link rel="self" href="#{base}#{skip}"/>}

    links =
      if next_skip < length(names) and page != [] do
        [
          self_link,
          ~s{\n  <link rel="next" href="#{base}#{next_skip}"/>}
        ]
      else
        [self_link]
      end

    feed =
      [feed_head(), for(n <- page, do: feed_entry(n)), links, feed_tail()]
      |> :erlang.iolist_to_binary()

    {200, "application/atom+xml;type=feed;charset=utf-8", feed}
  end

  defp list_queues_feed(_top, _skip) do
    {400, atom_content_type(), error_xml(400, "BadRequest")}
  end

  defp queues_prefix do
    String.downcase(
      "/subscriptions/emulator-atom/resourceGroups/emulator/providers/Microsoft.ServiceBus/namespaces/emulator/queues/"
    )
  end

  defp feed_head do
    """
    <?xml version="1.0" encoding="utf-8"?>
    <feed xmlns="#{@atom_xmlns}">
      <id>sb://emulator/$Resources/Queues</id>
      <title type="text">Queues</title>
      <updated>#{DateTime.utc_now() |> DateTime.to_iso8601()}</updated>
    """
    |> String.replace_trailing("\n", "")
  end

  defp feed_entry(name) do
    ["\n  ", entry_body(name, created_lock_duration(name))]
  end

  defp feed_tail, do: "\n</feed>"

  # -- Queue records ------------------------------------------------------------

  # Strip query string; accept bare "/{queue}" only (ATOM admin URL space).
  defp queue_name(path) do
    [p | _] = String.split(path, "?", parts: 2)
    segs = p |> String.split("/") |> Enum.reject(&(&1 == ""))

    case segs do
      [name] -> {:ok, name}
      _ -> :error
    end
  end

  # Mirrors handle_child_put's record shape; keyed so
  # QueueStore.queue_settings/1's "/queues/<downcased name>" suffix scan hits.
  defp create_queue(name, body) do
    props = atom_queue_properties(body)

    record = %{
      "id" =>
        "/subscriptions/emulator-atom/resourceGroups/emulator/providers/Microsoft.ServiceBus/namespaces/emulator/queues/#{name}",
      "name" => name,
      "type" => "Microsoft.ServiceBus/namespaces/queues",
      "location" => "eastus",
      "properties" => props,
      "tags" => %{},
      "systemData" => %{}
    }

    key = resource_key(name)
    existed? = match?({:ok, _}, Store.get(:smalt_resources, key))
    Store.put(:smalt_resources, key, record)
    {:ok, existed?}
  end

  defp resource_key(name) do
    String.downcase(
      "/subscriptions/emulator-atom/resourceGroups/emulator/providers/Microsoft.ServiceBus/namespaces/emulator/queues/#{name}"
    )
  end

  # Pull Service Bus queue properties out of the ATOM+XML body. The SDK sends
  # QueueDescription XML inside <content>; both the ARM-JSON names used by the
  # :smalt_resources record (camelCase) are what queue_settings/1 reads.
  defp atom_queue_properties(body) when is_binary(body) do
    %{
      "lockDuration" => xml_tag(body, "LockDuration") || "PT30S",
      "requiresSession" => xml_tag(body, "RequiresSession") == "true",
      "maxDeliveryCount" => int_or(xml_tag(body, "MaxDeliveryCount"), 10),
      "forwardTo" => xml_tag(body, "ForwardTo"),
      "provisioningState" => "Succeeded"
    }
  end

  defp atom_queue_properties(_), do: %{"provisioningState" => "Succeeded"}

  defp xml_tag(body, tag) do
    case Regex.run(~r{<#{tag}>([^<]*)</#{tag}>}, body) do
      [_, value] -> value
      _ -> nil
    end
  end

  defp int_or(v, _default) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> 10
    end
  end

  defp int_or(nil, default), do: default

  # -- Response rendering -------------------------------------------------------

  defp respond(sock, _status, :no_content = _ctype, <<>> = _payload) do
    :gen_tcp.send(sock, ["HTTP/1.1 204 No Content\r\n", "connection: close\r\n\r\n"])

    :ok
  end

  defp respond(sock, status, ctype, payload) do
    reason = reason_phrase(status)

    :gen_tcp.send(
      sock,
      [
        "HTTP/1.1 #{status} #{reason}\r\n",
        "content-type: ",
        ctype,
        "\r\n",
        "content-length: ",
        Integer.to_string(byte_size(payload)),
        "\r\n",
        "connection: close\r\n\r\n",
        payload
      ]
    )

    :ok
  end

  defp atom_content_type, do: "application/atom+xml;type=entry;charset=utf-8"

  defp reason_phrase(200), do: "OK"
  defp reason_phrase(201), do: "Created"
  defp reason_phrase(404), do: "Not Found"
  defp reason_phrase(405), do: "Method Not Allowed"
  defp reason_phrase(_), do: "Internal Server Error"

  # The 7.10.0 admin client's buildQueue requires (getString/getInteger/
  # getBoolean THROW on undefined): QueueName, LockDuration, MaxSizeInMegabytes,
  # MaxDeliveryCount, EnablePartitioning, RequiresSession,
  # EnableBatchedOperations, DefaultMessageTimeToLive,
  # RequiresDuplicateDetection, DuplicateDetectionHistoryTimeWindow,
  # DeadLetteringOnMessageExpiration, EnableExpress. Emit the full shape.
  # w6ae: the queue's ForwardTo target (case-sensitive, "" when unset) read
  # back from the stored ARM record so the admin GET echoes it.
  defp forward_to_xml(name) do
    case Store.get(:smalt_resources, resource_key(name)) do
      {:ok, %{"properties" => %{"forwardTo" => t}}} when is_binary(t) -> t
      _ -> ""
    end
  end

  defp queue_entry_xml(name, lock_duration) do
    IO.iodata_to_binary(["<?xml version=\"1.0\" encoding=\"utf-8\"?>\n", entry_body(name, lock_duration)])
  end

  # Feed entries carry no XML declaration (one declaration per document only,
  # in feed_head/0) — the node SDK parseXML chokes on a repeated declaration.
  # T27LQ-r: the SDK's setName derives the resource name from the entry-id
  # URL PATHNAME (atomXmlHelper.setName: pathname.substring(firstIndexOfDelimiter+1)),
  # so the id must be a SINGLE path segment — `sb://emulator/<name>`. The old
  # `/queues/<name>` id made listQueues report every queue as "queues/<name>".
  defp entry_body(name, lock_duration) do
    """
    <entry xmlns="#{@atom_xmlns}">
      <id>sb://emulator/#{name}</id>
      <title>#{name}</title>
      <updated>#{DateTime.utc_now() |> DateTime.to_iso8601()}</updated>
      <content type="application/xml">
        <QueueDescription xmlns="#{@sb_xmlns}">
          <QueueName>#{name}</QueueName>
          <LockDuration>#{lock_duration}</LockDuration>
          <MaxSizeInMegabytes>1024</MaxSizeInMegabytes>
          <MaxDeliveryCount>10</MaxDeliveryCount>
          <EnablePartitioning>false</EnablePartitioning>
          <RequiresSession>false</RequiresSession>
          <EnableBatchedOperations>true</EnableBatchedOperations>
          <DefaultMessageTimeToLive>PT10M</DefaultMessageTimeToLive>
          <RequiresDuplicateDetection>false</RequiresDuplicateDetection>
          <DuplicateDetectionHistoryTimeWindow>PT10M</DuplicateDetectionHistoryTimeWindow>
          <DeadLetteringOnMessageExpiration>false</DeadLetteringOnMessageExpiration>
          <ForwardTo>#{forward_to_xml(name)}</ForwardTo>
          <EnableExpress>false</EnableExpress>
        </QueueDescription>
      </content>
    </entry>
    """
    |> String.replace_trailing("\n", "")
  end

  # Minimal unblock fix (lane 240, compile-freeze SLA, disclosed): GET leg
  # references lock_duration_of/1 but the definition was missing mid-edit.
  defp lock_duration_of(%{"properties" => %{"lockDuration" => ld}}) when is_binary(ld), do: ld
  defp lock_duration_of(_), do: "PT30S"

  defp created_lock_duration(name) do
    case Store.get(:smalt_resources, resource_key(name)) do
      {:ok, %{"properties" => %{"lockDuration" => ld}}} when is_binary(ld) -> ld
      _ -> "PT30S"
    end
  end

  defp error_xml(status, code) do
    """
    <?xml version="1.0" encoding="utf-8"?>
    <error xmlns="http://schemas.microsoft.com/netservices/2010/10/servicebus/connect">
      <code>#{code}</code>
      <detail>HTTP #{status}</detail>
    </error>
    """
    |> String.replace_trailing("\n", "")
  end
end
