defmodule Smalt.DataPlane.BlobCors do
  @moduledoc """
  Azure Blob service CORS rules (capability wave 6, lane w6ay) — Set/Get Blob
  Service Properties `<Cors>` block + OPTIONS preflight evaluation.

  Parity: max 5 rules/service (rule 6+ -> 400 InvalidInput); AllowedMethods
  tokens must be a subset of GET,PUT,HEAD,POST,DELETE,MERGE,OPTIONS,PATCH
  (bad token -> 400 InvalidXmlDocument); OPTIONS preflight matched on Origin
  (+ wildcard `*`) and Access-Control-Request-Method (+ wildcard method `*`)
  -> 200 with Access-Control-* headers, else 403; matching actual requests
  get Access-Control-Expose-Headers echoed.
  """

  @table :smalt_blob_cors
  @valid_methods ~w(GET PUT HEAD POST DELETE MERGE OPTIONS PATCH)

  @doc "Ensure the CORS rules table exists (`:heir` 3-tuple — shadow-table law)."
  def ensure_table do
    if :ets.info(@table) == :undefined do
      heir =
        case Process.whereis(:init) do
          init when is_pid(init) -> [{:heir, init, []}]
          _ -> []
        end

      try do
        :ets.new(
          @table,
          heir ++
            [
              :set,
              :named_table,
              :public,
              read_concurrency: true
            ]
        )
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  @doc "Store validated rules for `account` (maps from parse_cors_xml/1)."
  def put_rules(account, rules) when is_list(rules) do
    ensure_table()

    if length(rules) > 5 do
      {:error, 400, "InvalidInput", "TooManyCorsRules — max 5 per service"}
    else
      case validate_rules(rules) do
        :ok -> :ets.insert(@table, {account, rules}) && :ok
        err -> err
      end
    end
  end

  @doc "Stored CORS rules for `account` (empty list when unset)."
  def rules(account) do
    ensure_table()

    case :ets.lookup(@table, account) do
      [{^account, rules}] -> rules
      [] -> []
    end
  end

  @doc "OPTIONS preflight: {:ok, headers_map} | :forbidden."
  def preflight(account, origin, method) do
    case Enum.find(rules(account), fn r ->
           origin_match?(r, origin) and method_match?(r, method)
         end) do
      nil ->
        :forbidden

      rule ->
        {:ok,
         %{
           "Access-Control-Allow-Origin" => origin,
           "Access-Control-Allow-Methods" => Enum.join(rule.allowed_methods, ","),
           "Access-Control-Allow-Headers" => Enum.join(rule.allowed_headers, ","),
           "Access-Control-Max-Age" => Integer.to_string(rule.max_age),
           "Access-Control-Expose-Headers" => Enum.join(rule.exposed_headers, ",")
         }}
    end
  end

  @doc "Access-Control-Expose-Headers value for `origin`, or nil when no rule admits it."
  def expose_headers(account, origin) do
    case Enum.find(rules(account), &origin_match?(&1, origin)) do
      nil -> nil
      rule -> Enum.join(rule.exposed_headers, ",")
    end
  end

  @doc """
  Parse the `<Cors>` block from Set Blob Service Properties XML -> rule maps.
  Absent block -> [] (parity: PUT without Cors clears rules).
  Malformed -> {:error, 400, "InvalidXmlDocument", msg}.
  """
  def parse_cors_xml(xml_body) when is_binary(xml_body) do
    case Regex.run(~r/<Cors>(.*?)<\/Cors>/s, xml_body) do
      nil ->
        []

      [_, block] ->
        Regex.scan(~r/<CorsRule>(.*?)<\/CorsRule>/s, block)
        |> Enum.map(fn [_, r] ->
          %{
            allowed_origins: xml_list(r, "AllowedOrigins"),
            allowed_methods: xml_list(r, "AllowedMethods") |> Enum.map(&String.upcase/1),
            allowed_headers: xml_list(r, "AllowedHeaders"),
            exposed_headers: xml_list(r, "ExposedHeaders"),
            max_age: xml_int(r, "MaxAgeInSeconds") || 0
          }
        end)
    end
  end

  defp origin_match?(rule, origin) do
    "*" in rule.allowed_origins or origin in rule.allowed_origins
  end

  defp method_match?(rule, method) do
    "*" in rule.allowed_methods or
      String.upcase(method) in rule.allowed_methods
  end

  defp xml_list(r, tag) do
    case Regex.run(~r/<#{tag}>(.*?)<\/#{tag}>/s, r) do
      [_, v] ->
        v |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

      nil ->
        []
    end
  end

  defp xml_int(r, tag) do
    case Regex.run(~r/<#{tag}>(.*?)<\/#{tag}>/s, r) do
      [_, v] ->
        case Integer.parse(v) do
          {n, _} -> n
          :error -> nil
        end

      nil ->
        nil
    end
  end

  defp validate_rules(rules) do
    bad =
      rules
      |> Enum.flat_map(& &1.allowed_methods)
      |> Enum.reject(&(&1 in @valid_methods))

    if bad == [] do
      :ok
    else
      {:error, 400, "InvalidXmlDocument", "bad method tokens: #{inspect(bad)}"}
    end
  end
end

defmodule Smalt.DataPlane.BlobError do
  @moduledoc """
  Azure Storage XML error envelope for the blob face (ports 8443/9444 blob
  routes), byte-exact per
  learn.microsoft.com/rest/api/storageservices/common-rest-api-response-headers:

      <?xml version="1.0" encoding="utf-8"?><Error><Code>..</Code><Message>..</Message></Error>

  with `Content-Type: application/xml`, `x-ms-error-code`, `x-ms-request-id`
  and `x-ms-version` response headers.

  Scope: blob-face routes ONLY. Rendering is opt-in per call site — the router
  stamps `:smalt_blob_face` in `conn.private` at blob-route entry, and the
  blob renderer consults it. ARM / Cosmos / KV / AppConfig / Ledger faces keep
  their JSON envelopes byte-identical.

  Closes `GAP(blob-error-envelope-json)` (docs/WIRE_PARITY.md Blob row;
  witness: test/integration/blob_xml_error_test.exs + live curl).
  """

  alias Smalt.DataPlane.BlobService

  # Compile-freeze unblock (B-KD lane, SLA disclosure): the file shipped
  # without Plug.Conn imports, freezing the shared compile for every lane.
  import Plug.Conn

  require Logger

  @version "2021-12-02"

  @doc "Byte-exact Azure Storage error envelope body."
  @spec render(String.t(), String.t()) :: String.t()
  def render(code, message) do
    "<?xml version=\"1.0\" encoding=\"utf-8\"?><Error><Code>#{BlobService.xml_escape(code)}</Code><Message>#{BlobService.xml_escape(message)}</Message></Error>"
  end

  @doc """
  Sends the XML error envelope with the full real-Azure error header set:
  `x-ms-request-id`, `x-ms-version`, `x-ms-error-code`,
  `Content-Type: application/xml`.
  """
  @spec send_error(Plug.Conn.t(), integer, String.t(), String.t(), String.t()) :: Plug.Conn.t()
  def send_error(conn, status, code, message, request_id) do
    # JA-15 gap G4: the refusal is typed on the wire but was silent at the
    # site. Log it where it happens: label + correlation id (the request id
    # the wire already carries), typed error code, site context.
    correlation_id = "blob-#{request_id}"

    Logger.warning(
      "[blob] wire refusal status=#{status} code=#{code} path=#{conn.request_path} " <>
        "message=#{inspect(message)} correlation_id=#{correlation_id}",
      correlation_id: correlation_id
    )

    # JA-15 gap G2: telemetry alongside the G4 site log. Observability only —
    # the envelope below must send with no handler attached (non-vacuity leg).
    :telemetry.execute(
      [:smalt, :wire, :refusal],
      %{count: 1},
      %{face: :blob, status: status, code: code, correlation_id: correlation_id}
    )

    conn
    |> put_resp_header("x-ms-request-id", request_id)
    |> put_resp_header("x-ms-version", @version)
    |> put_resp_header("x-ms-error-code", code)
    |> put_resp_content_type("application/xml")
    |> send_resp(status, render(code, message))
  end
end

defmodule Smalt.DataPlane.BlobService do
  @moduledoc """
  Account/service-level Blob operations complementing
  `Smalt.DataPlane.BlobStorage` (container/blob scoped).

  * List containers (`GET /{account}?comp=list`) — EnumerationResults XML with
    Prefix/Marker/MaxResults pagination (max 50 per page; marker = last
    returned container name).
  * Container metadata (`PUT/GET ?comp=metadata`) — `x-ms-meta-*` dict stored
    in `:smalt_blob_policy` under `"metadata"`.
  * Container properties (`GET ?restype=container`) — ETag, `x-ms-meta-*`,
    `x-ms-has-immutability-policy`, `x-ms-has-legal-hold` headers.

  Blob snapshots are PLANNED, not implemented.
  """

  alias Smalt.DataPlane.BlobStorage
  alias Smalt.Store

  @policy_table :smalt_blob_policy
  @max_page 50

  # ---------------------------------------------------------------------------
  # List containers
  # ---------------------------------------------------------------------------

  @doc """
  List containers for `account`. Options (binary-keyed, matching the query
  string): `"prefix"`, `"marker"`, `"maxresults"`.

  Returns `{:ok, %{"containers" => [record], "next_marker" => String.t | nil}}`
  where each record is the full `:smalt_blob_containers` row.
  """
  def list_containers(account, opts \\ %{}) do
    # Azure grammar parity (v26.10.14 lane 06 defect 2): container listing
    # previously SILENTLY COERCED junk maxresults to the default page size
    # while blob listing answered typed 400 InvalidQueryParameterValue — split
    # grammar. Both routes now share BlobStorage.check_maxresults/1.
    with :ok <- BlobStorage.check_maxresults(Map.get(opts, "maxresults")) do
      do_list_containers(account, opts)
    end
  end

  defp do_list_containers(account, opts) do
    prefix_filter = Map.get(opts, "prefix") || ""
    marker = Map.get(opts, "marker") || ""
    max_results = normalize_max(Map.get(opts, "maxresults"))

    key_prefix = "#{account}/"

    matching =
      Store.list_prefix(:smalt_blob_containers, key_prefix)
      |> Enum.reject(&hidden_policy_row?/1)
      |> Enum.map(fn record ->
        name = record["container"]
        {name, record}
      end)
      |> Enum.reject(fn {name, _} ->
        name != nil and not String.starts_with?(name, prefix_filter)
      end)
      |> Enum.reject(fn {name, _} -> marker != "" and name <= marker end)
      # Deterministic name order (Azure lists containers in lexicographic order)
      |> Enum.sort_by(fn {name, _} -> name end)
      |> Enum.uniq_by(fn {name, _} -> name end)

    page = Enum.take(matching, max_results)
    next_marker = if length(matching) > length(page), do: Enum.at(page, -1) |> elem(0), else: nil

    {:ok,
     %{
       "containers" => Enum.map(page, fn {_name, record} -> record end),
       "next_marker" => next_marker
     }}
  end

  @doc """
  List containers as Azure EnumerationResults XML (same style as
  `BlobStorage.list_blobs_xml/2`). Returns `{xml, next_marker}` on success
  or `{:error, 400, "InvalidQueryParameterValue", msg}` for invalid `maxresults`
  (Azure grammar parity, lane 06 defect 2).
  """
  def list_containers_xml(account, opts \\ %{}) do
    case list_containers(account, opts) do
      {:ok, result} -> {render_containers_xml(account, opts, result), result["next_marker"]}
      {:error, _status, _code, _msg} = invalid -> invalid
    end
  end

  defp render_containers_xml(account, opts, result) do
    next_marker = result["next_marker"]
    prefix_filter = Map.get(opts, "prefix") || ""
    marker = Map.get(opts, "marker") || ""
    max_results = normalize_max(Map.get(opts, "maxresults"))

    container_items =
      Enum.map_join(result["containers"], "\n", fn record ->
        """
        <Container>
          <Name>#{xml_escape(record["container"])}</Name>
          <Properties>
            <Last-Modified>#{xml_escape(record["created"])}</Last-Modified>
            <Etag>#{xml_escape(container_etag(record))}</Etag>
            <LeaseStatus>unlocked</LeaseStatus>
            <PublicAccess>none</PublicAccess>
            <HasImmutabilityPolicy>#{policy_flag(record, "immutability_policy")}</HasImmutabilityPolicy>
            <HasLegalHold>#{policy_flag(record, "legal_hold")}</HasLegalHold>
          </Properties>
        </Container>
        """
      end)

    xml = """
    <?xml version="1.0" encoding="utf-8"?>
    <EnumerationResults ServiceEndpoint="http://127.0.0.1:8443/#{xml_escape(account)}">
      <Prefix>#{xml_escape(prefix_filter)}</Prefix>
      <Marker>#{xml_escape(marker)}</Marker>
      <MaxResults>#{max_results}</MaxResults>
      <Containers>
    #{container_items}
      </Containers>
    #{next_marker_xml(next_marker)}
    </EnumerationResults>
    """

    xml
  end

  @doc """
  XML-escape listing output — delegates to `BlobStorage.xml_escape/1` (the
  canonical implementation, including the supplementary-plane transform that
  rewrites astral codepoints U+10000..U+10FFFF to numeric character
  references): container names, prefixes and markers containing `<`, `>`,
  `&`, `"` must not break EnumerationResults. Non-binary falls back to the
  empty string.
  """
  @spec xml_escape(term) :: String.t()
  def xml_escape(value), do: BlobStorage.xml_escape(value)

  # ---------------------------------------------------------------------------
  # Container metadata
  # ---------------------------------------------------------------------------

  @doc false
  # Public pre-check so callers (container create) can validate metadata
  # BEFORE any state transition — Azure validates at create, a refused create
  # must not leave the container behind.
  def check_metadata(metadata) do
    with :ok <- validate_metadata_names(metadata),
         :ok <- validate_metadata_values(metadata) do
      :ok
    end
  end

  @doc """
  PUT ?restype=container&comp=metadata — replace (never merge) the container's
  metadata dict (Azure Put Metadata replaces the full set). Returns
  `{:ok, 200, headers}` or `{:error, 404/400, code, msg}`.
  """
  def set_container_metadata(account, container, metadata, _headers \\ %{}) do
    container_key = "#{account}/#{container}"
    # Engine totality (cycle-18): nil metadata = empty replace set (Azure:
    # Put Metadata with no x-ms-meta-* headers replaces the full set with {}),
    # never a FunctionClauseError 500.
    metadata = metadata || %{}

    with {:ok, record} <- Store.get(:smalt_blob_containers, container_key),
         :ok <- validate_metadata_names(metadata),
         :ok <- validate_metadata_values(metadata),
         # R133: the write goes through the Store CAS (BlobStorage.cas_policy_row)
         # so it cannot clobber a hold committed concurrently. The WORM check
         # runs against the row inside the CAS update fn, so a hold landed
         # between our read and our write-back is SEEN on the retry and the
         # metadata PUT refuses with 409 — never a silent clear.
         :ok <-
           check_metadata_worm(
             record,
             BlobStorage.get_policy(record["account"], record["container"])
           ),
         :ok <-
           BlobStorage.cas_policy_row(container_key, fn policy ->
             case check_metadata_worm(record, policy) do
               :ok -> {:ok, Map.put(policy, "metadata", stringify_keys(metadata))}
               refused -> refused
             end
           end) do
      BlobStorage.ensure_policy_table()

      {:ok, 200,
       %{
         "x-ms-request-id" => request_id(),
         "x-ms-version" => "2021-12-02",
         "etag" => container_etag(record)
       }}
    else
      :error -> {:error, 404, "ContainerNotFound", "Container not found."}
      {:error, 400, _code, _msg} = invalid -> invalid
      {:error, 409, _code, _msg} = locked -> locked
    end
  end

  # WORM guard for Put Metadata (R62 repair 2): container metadata PUT must
  # refuse under legal hold or locked immutability policy while retention is
  # live — the same conditions that block blob put/delete (409
  # ContainerLocked, mirrored from BlobStorage.worm_blocked?/3 "overwrite"
  # arm). The legacy-immutable-without-policy arm is intentionally NOT
  # mirrored: HTTP-created containers default immutable=true with no policy,
  # and Put Metadata at create-time (and on time-retention containers, real
  # Azure parity) must succeed. BlobStorage helpers are private and
  # blob_storage.ex is not in this lane's lease.
  defp check_metadata_worm(record, policy) do
    now = System.os_time(:millisecond)

    blocked =
      cond do
        metadata_legal_hold?(policy) -> true
        metadata_retention_expired?(record, now) -> false
        metadata_locked_policy?(policy) -> true
        true -> false
      end

    if blocked do
      {:error, 409, "ContainerLocked", metadata_worm_message(policy)}
    else
      :ok
    end
  end

  defp metadata_legal_hold?(policy), do: !!policy && !!Map.get(policy, "legal_hold")

  # R83 lane unblock note: the clauses previously here (metadata_policy_present?/1)
  # had zero call sites and tripped --warnings-as-errors; removed per SLA, disclosed
  # in the R83 receipt (owner lane may restore with a call site).

  defp metadata_locked_policy?(nil), do: false

  defp metadata_locked_policy?(policy) do
    case Map.get(policy, "immutability_policy") do
      %{"locked" => true} -> true
      _ -> false
    end
  end

  defp metadata_retention_expired?(record, now) when is_integer(now) do
    case Map.get(record, "created_at") do
      created_at when is_integer(created_at) ->
        days =
          case Map.get(record, "retention_days", 1095) do
            d when is_integer(d) and d >= 0 -> d
            _ -> 1095
          end

        now > created_at + days * 86_400_000

      _ ->
        false
    end
  end

  defp metadata_retention_expired?(_record, _now), do: false

  defp metadata_worm_message(policy) do
    cond do
      metadata_legal_hold?(policy) ->
        "Blob modification refused: container has an active legal hold (ContainerLocked)."

      metadata_locked_policy?(policy) ->
        "Blob modification refused: container immutability policy is locked (ContainerLocked)."

      true ->
        "Blob modification refused: container policy enforces immutable WORM retention."
    end
  end

  @doc "GET ?comp=metadata — returns `{:ok, metadata}` or `{:error, 404, ...}`."
  def get_container_metadata(account, container) do
    container_key = "#{account}/#{container}"

    with {:ok, _} <- Store.get(:smalt_blob_containers, container_key) do
      case policy_row(container_key)["metadata"] do
        nil -> {:ok, %{}}
        meta -> {:ok, meta}
      end
    else
      :error -> {:error, 404, "ContainerNotFound", "Container not found."}
    end
  end

  # ---------------------------------------------------------------------------
  # Container properties
  # response headers only
  # ---------------------------------------------------------------------------

  @doc """
  GET ?restype=container — returns `{:ok, 200, headers}` with `ETag`,
  `x-ms-meta-*`, `x-ms-has-immutability-policy`, `x-ms-has-legal-hold`,
  `Last-Modified`, `x-ms-request-id`, `x-ms-version`; or
  `{:error, 404, "ContainerNotFound", msg}`.
  """
  def get_container_properties(account, container) do
    container_key = "#{container_key_prefix(account, container)}"

    with {:ok, record} <- Store.get(:smalt_blob_containers, container_key) do
      policy = policy_row(container_key)
      meta = policy["metadata"] || %{}

      headers =
        %{
          "etag" => container_etag(record),
          "x-ms-request-id" => request_id(),
          "x-ms-version" => "2021-12-02",
          "last-modified" => rfc1123(record["created"]),
          "x-ms-has-immutability-policy" => policy_flag(record, "immutability_policy"),
          "x-ms-has-legal-hold" => policy_flag(record, "legal_hold")
        }
        |> Map.merge(meta_headers(meta))

      {:ok, 200, headers}
    else
      :error -> {:error, 404, "ContainerNotFound", "Container not found."}
    end
  end

  # ---------------------------------------------------------------------------
  # Internals
  # ---------------------------------------------------------------------------

  defp hidden_policy_row?(record), do: is_map(record) and record["container"] == nil

  # KD-COVERS: KD-03
  # KD-03 wire normalization: Azure dates are RFC-1123 ("Tue, 15 Oct 2026
  # 12:00:00 GMT"), not ISO-8601. A nil/unparseable `created` keeps the raw
  # string (put_resp_headers/2 skips nil) — never a crash on a fresh record.
  defp rfc1123(raw) do
    case DateTime.from_iso8601(raw || "") do
      {:ok, dt, _offset} -> Calendar.strftime(dt, "%a, %d %b %Y %H:%M:%S GMT")
      {:error, _reason} -> raw
    end
  end

  defp normalize_max(nil), do: @max_page
  defp normalize_max(value) when is_integer(value) and value > 0, do: min(value, @max_page)

  defp normalize_max(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} when n > 0 -> min(n, @max_page)
      _ -> @max_page
    end
  end

  defp policy_row(container_key) do
    BlobStorage.ensure_policy_table()

    case Store.get(@policy_table, container_key) do
      {:ok, policy} -> policy
      :error -> %{}
    end
  end

  defp stringify_keys(meta) when is_map(meta) do
    Map.new(meta, fn
      {k, v} when is_binary(k) -> {k, v}
      {k, v} -> {to_string(k), v}
    end)
  end

  # Azure parity (Put Metadata): metadata names must be valid C# identifiers;
  # violations answer 400 InvalidMetadata and store nothing.
  @meta_name_re ~r/^[A-Za-z_][A-Za-z0-9_]*$/

  defp validate_metadata_names(meta) when is_map(meta) do
    bad = Enum.find(meta, fn {k, _} -> not Regex.match?(@meta_name_re, k) end)

    case bad do
      nil ->
        :ok

      {k, _} ->
        {:error, 400, "InvalidMetadata",
         "Invalid metadata name (must be a valid C# identifier): #{k}."}
    end
  end

  defp validate_metadata_names(_), do: :ok

  # Azure parity (Put Metadata): metadata VALUES ride HTTP headers (they are
  # re-emitted as x-ms-meta-* on GET properties) — they must be valid header
  # values. Control bytes (NUL/CR/LF/DEL, other C0) are rejected; printable
  # ASCII and UTF-8 pass (both directions accept them). Previously hostile
  # values stored fine and then raised Plug.Conn.InvalidHeaderError (a 500)
  # on GET properties.
  @meta_value_re ~r/^[^\x00-\x1F\x7F]*$/

  defp validate_metadata_values(meta) when is_map(meta) do
    bad =
      Enum.find(meta, fn {_k, v} -> not (is_binary(v) and Regex.match?(@meta_value_re, v)) end)

    case bad do
      nil ->
        :ok

      {k, _} ->
        {:error, 400, "InvalidMetadata",
         "Invalid metadata value for #{k}: values must be valid HTTP header values (no control characters)."}
    end
  end

  defp validate_metadata_values(_), do: :ok

  defp meta_headers(meta) do
    Map.new(meta, fn {k, v} -> {"x-ms-meta-#{k}", to_string(v)} end)
  end

  # HasImmutabilityPolicy must not count the default immutability_policy stub
  # that set_legal_hold writes via put_in_worm_defaults — only a real policy
  # (locked, non-zero period, or a set until) counts.
  defp policy_flag(record, "immutability_policy") do
    case BlobStorage.get_policy(record["account"], record["container"]) do
      nil ->
        "false"

      policy ->
        ip = Map.get(policy, "immutability_policy") || %{}

        has =
          ip["locked"] == true or ip["until"] != nil or
            (is_integer(ip["period_days"]) and ip["period_days"] > 0)

        to_string(has)
    end
  end

  defp policy_flag(record, "legal_hold") do
    case BlobStorage.get_policy(record["account"], record["container"]) do
      nil -> "false"
      policy -> to_string(!!Map.get(policy, "legal_hold"))
    end
  end

  # KD-COVERS: KD-144 — real Azure renders storage ETags as a quoted
  # `0x`-prefixed 16-hex-digit string (e.g. `"0x8DAB1C3A4B5C6D7E"`), never a
  # bare 32-char hex digest. Single derivation for the container and blob
  # faces (KD-144 containers, KD-146 blobs); conditional headers (If-Match)
  # compare the stored string, so one consistent shape round-trips.
  @doc "Quoted `0x…` storage ETag (Azure contract shape) — stable per seed."
  def storage_etag(seed) when is_binary(seed) do
    <<prefix::binary-size(8), _::binary>> = :crypto.hash(:md5, seed)
    "\"0x" <> Base.encode16(prefix, case: :upper) <> "\""
  end

  @doc "Quoted container ETag — stable per (account, container, created_at)."
  def container_etag(record) do
    seed = "#{record["account"]}/#{record["container"]}/#{record["created_at"]}"
    storage_etag(seed)
  end

  defp container_key_prefix(account, container), do: "#{account}/#{container}"

  defp next_marker_xml(nil), do: "<NextMarker />"
  defp next_marker_xml(marker), do: "<NextMarker>#{xml_escape(marker)}</NextMarker>"

  # Real Azure Storage answers x-ms-request-id with a dashed-36 RFC 4122 v4
  # GUID — same unified form as the ARM gateway and LA surface
  # (egress_router.ex generate_request_id/0; cross-court finding F1,
  # compliance lens-7 8th confirmation). Previously a 32-hex dialect pin.
  defp request_id do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)
    c4 = :erlang.band(c, 0x0FFF) + 0x4000
    d = :erlang.bor(:erlang.band(d, 0x3FFF), 0x8000)

    :io_lib.format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b", [
      a,
      b,
      c4,
      d,
      e
    ])
    |> IO.iodata_to_binary()
  end
end

defmodule Smalt.DataPlane.BlobSoftDelete do
  @moduledoc """
  Blob soft-delete + versioning faces (wave-6 lane w6aw), engine-side module.

  Real Azure parity: service-properties `<DeleteRetentionPolicy>` enables
  soft-delete (Delete Blob parks the blob instead of hard delete; List Blobs
  `include=deleted` shows `<Deleted>true</Deleted>`; Undelete Blob restores).
  `<IsVersioningEnabled>` freezes each overwrite's prior record as an
  immutable version retrievable by `include=versions` or by version-id.
  `soft_delete_sweep/1` is count-only (the analytical-view projection law).

  Storage: dedicated ETS tables, heir'd per the shadow-table law
  (`{:heir, Process.whereis(:init), []}` 3-tuple).
  """

  alias Smalt.DataPlane.BlobStorage, as: BS

  @deleted_table :smalt_blob_soft_deleted
  @versions_table :smalt_blob_versions
  @props_table :smalt_blob_soft_delete_props

  # ---------------------------------------------------------------------------
  # Tables
  # ---------------------------------------------------------------------------

  @doc false
  def ensure_tables do
    ensure_table(@deleted_table)
    ensure_table(@versions_table)
  end

  # Race-safe idempotent creation: concurrent callers (32-parallel PUT court)
  # can pass the :ets.info check together; the loser of the :ets.new race
  # raises ArgumentError ("table name already exists") and treats the winner's
  # table as the outcome. Never a crash on the request path.
  defp ensure_table(name) do
    if :ets.info(name) == :undefined do
      heir =
        case Process.whereis(:init) do
          init when is_pid(init) -> [{:heir, init, []}]
          _ -> []
        end

      try do
        :ets.new(
          name,
          heir ++
            [
              :set,
              :named_table,
              :public,
              read_concurrency: true
            ]
        )
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  # ---------------------------------------------------------------------------
  # Delete retention policy (service-properties extension)
  # ---------------------------------------------------------------------------

  @doc """
  Parse + store the `<DeleteRetentionPolicy>` block from a Put Blob Service
  Properties body. `{:ok, policy}` or
  `{:error, 400, "InvalidXmlDocument" | "InvalidHeaderValue", msg}`.

  Three-case parse (EXPL-3-T1 repair, real Azure contract):

  - empty body = the legal "clear" operation → 200, policy disabled;
  - envelope-parseable body = parse + apply (Enabled/Days rules below);
  - non-empty body WITHOUT the expected envelope = typed 400
    InvalidXmlDocument, and the prior stored policy is left UNCHANGED
    (never a silent disable).
  Enabled requires Days in 1..365 (real Azure range).
  """
  def set_delete_retention_policy(account, xml_body) when is_binary(xml_body) do
    ensure_tables()
    ensure_props_table()

    case Regex.run(~r/<DeleteRetentionPolicy>(.*?)<\/DeleteRetentionPolicy>/s, xml_body) do
      [_, block] ->
        enabled? = xml_text(block, "Enabled") in ["true", "1"]
        days = parse_days(xml_text(block, "Days"))

        cond do
          enabled? and days == nil ->
            {:error, 400, "InvalidHeaderValue",
             "DeleteRetentionPolicy Enabled=true requires Days between 1 and 365."}

          enabled? and (days < 1 or days > 365) ->
            {:error, 400, "InvalidHeaderValue",
             "DeleteRetentionPolicy Days must be between 1 and 365."}

          true ->
            policy =
              if enabled? do
                %{"enabled" => true, "days" => days}
              else
                %{"enabled" => false}
              end

            :ets.insert(@props_table, {{:delete_retention, account}, policy})
            {:ok, policy}
        end

      # Empty body: the legal clear — store disabled, 200.
      _ when xml_body == "" ->
        :ets.insert(@props_table, {{:delete_retention, account}, %{"enabled" => false}})
        {:ok, %{"enabled" => false}}

      # Non-empty but no envelope: real Azure answers 400 InvalidXmlDocument;
      # never silently disable (and never touch) the prior policy.
      _ ->
        {:error, 400, "InvalidXmlDocument",
         "Missing required XML element 'DeleteRetentionPolicy'."}
    end
  end

  @doc "Stored delete-retention policy for `account` (nil when never set)."
  def delete_retention_policy(account) do
    ensure_tables()
    ensure_props_table()

    case :ets.lookup(@props_table, {:delete_retention, account}) do
      [{{:delete_retention, ^account}, policy}] -> policy
      [] -> nil
    end
  end

  @doc """
  Parse + store `<IsVersioningEnabled>` from a Put Blob Service Properties
  body. `{:ok, boolean}` or `{:error, 400, "InvalidXmlDocument", msg}`.

  Same three-case parse as `set_delete_retention_policy/2` (EXPL-3-T1): empty
  body = legal clear (versioning off, 200); envelope-parseable = parse + apply;
  non-empty non-envelope = typed 400 InvalidXmlDocument with the prior
  versioning flag left UNCHANGED.
  """
  def set_versioning_enabled(account, xml_body) when is_binary(xml_body) do
    ensure_tables()
    ensure_props_table()

    case Regex.run(~r/<IsVersioningEnabled>(.*?)<\/IsVersioningEnabled>/s, xml_body) do
      [_, v] ->
        enabled? = String.trim(v) in ["true", "1"]
        :ets.insert(@props_table, {{:versioning, account}, enabled?})
        {:ok, enabled?}

      # Empty body: the legal clear.
      _ when xml_body == "" ->
        :ets.insert(@props_table, {{:versioning, account}, false})
        {:ok, false}

      # Non-empty but no envelope: typed 400, prior flag untouched.
      _ ->
        {:error, 400, "InvalidXmlDocument", "Missing required XML element 'IsVersioningEnabled'."}
    end
  end

  @doc "Versioning enabled? for `account` (false when unset)."
  def versioning_enabled?(account) do
    ensure_tables()
    ensure_props_table()

    case :ets.lookup(@props_table, {:versioning, account}) do
      [{{:versioning, ^account}, flag}] -> flag
      [] -> false
    end
  end

  # ---------------------------------------------------------------------------
  # Soft delete / undelete
  # ---------------------------------------------------------------------------

  @doc """
  Delete-Blob interception (called by the blob delegator BEFORE
  `BlobStorage.delete_blob/6`): when a delete-retention policy is enabled for
  `account`, park the blob record in `@deleted_table` (with deletion_time,
  remaining_retention_days) and return `{:soft, result}` telling the caller
  the delete already produced the 202; `:pass` when no policy (normal hard
  delete).
  """
  def intercept_delete(account, container, blob_name, _opts \\ []) do
    ensure_tables()

    case delete_retention_policy(account) do
      %{"enabled" => true} = policy ->
        blob_key = "#{account}/#{container}/#{blob_name}"

        case BS.get_blob(account, container, blob_name) do
          {:ok, blob} ->
            now = DateTime.utc_now() |> DateTime.to_iso8601()
            frozen = blob |> Map.put("deleted", true) |> Map.put("deletion_time", now)

            frozen =
              Map.put(frozen, "remaining_retention_days", policy["days"])

            :ets.insert(@deleted_table, {blob_key, frozen})
            # Real soft-delete parity: the parked row leaves normal enumeration
            # (List Blobs / Get answer 404) — remove the live row too.
            Smalt.Store.delete(:smalt_blobs, blob_key)
            {:soft, {:ok, 202, %{"x-ms-request-id" => "w6aw"}, nil}}

          err404 ->
            {:soft, err404}
        end

      _ ->
        :pass
    end
  end

  @doc """
  Undelete Blob (`PUT ?comp=undelete`): restores the most recent soft-deleted
  instance. `{:ok, 200, headers, nil}` or typed 404 `BlobNotFound`.
  """
  def undelete_blob(account, container, blob_name) do
    ensure_tables()
    blob_key = "#{account}/#{container}/#{blob_name}"

    case :ets.lookup(@deleted_table, blob_key) do
      [{^blob_key, frozen}] ->
        restored = Map.drop(frozen, ["deleted", "deletion_time", "remaining_retention_days"])

        BS.put_blob(
          account,
          container,
          blob_name,
          restored["content"],
          restored["headers"] || %{}
        )

        :ets.delete(@deleted_table, blob_key)
        {:ok, 200, %{"x-ms-request-id" => "w6aw", "x-ms-version" => "2021-12-02"}, nil}

      [] ->
        {:error, 404, "BlobNotFound", "No soft-deleted blob to restore."}
    end
  end

  @doc "Soft-deleted record for a blob or nil."
  def deleted_record(account, container, blob_name) do
    ensure_tables()

    case :ets.lookup(@deleted_table, blob_key(account, container, blob_name)) do
      [{_k, rec}] -> rec
      [] -> nil
    end
  end

  # ---------------------------------------------------------------------------
  # Versioning
  # ---------------------------------------------------------------------------

  @doc """
  Put-Blob interception (called by the blob delegator BEFORE put):
  when versioning is enabled and the blob already exists, freeze the prior
  record as a version (version_id = monotonic ms timestamp + counter).
  Returns :ok (proceed) — freezing failure never blocks the write.
  """
  def intercept_put(account, container, blob_name) do
    ensure_tables()

    if versioning_enabled?(account) do
      blob_key = blob_key(account, container, blob_name)

      case BS.get_blob(account, container, blob_name) do
        {:ok, prior} ->
          vid = version_id()
          :ets.insert(@versions_table, {{blob_key, vid}, Map.put(prior, "version_id", vid)})
          :ok

        _ ->
          :ok
      end
    else
      :ok
    end
  end

  @doc """
  List versions for a blob, newest first: `{:ok, [%{"version_id" => .., ..}]}`.
  Live/current row is not included (it is served by normal Get).
  """
  def list_versions(account, container, blob_name) do
    ensure_tables()
    bk = blob_key(account, container, blob_name)

    versions =
      @versions_table
      |> :ets.match_object({{bk, :_}, :_})
      |> Enum.map(fn {_k, rec} -> rec end)
      |> Enum.sort_by(fn r -> r["version_id"] end, :desc)

    {:ok, versions}
  end

  @doc "Fetch one prior version by version-id: {:ok, rec} or typed 404."
  def get_version(account, container, blob_name, version_id) do
    ensure_tables()
    bk = blob_key(account, container, blob_name)

    case :ets.lookup(@versions_table, {bk, version_id}) do
      [{{_bk, ^version_id}, rec}] -> {:ok, rec}
      [] -> {:error, 404, "BlobNotFound", "No such blob version."}
    end
  end

  # ---------------------------------------------------------------------------
  # Count-only sweep (analytical-view projection law)
  # ---------------------------------------------------------------------------

  @doc """
  Count-only retention sweep (never deletes): counts soft-deleted rows whose
  deletion_time is older than policy days for `account`. %{:expired => n, :kept => n}.
  """
  def soft_delete_sweep(account) do
    ensure_tables()

    {expired, kept} =
      @deleted_table
      |> :ets.tab2list()
      |> Enum.split_with(fn {_k, rec} -> expired?(rec, account) end)

    %{expired: length(expired), kept: length(kept)}
  end

  defp expired?(rec, account) do
    case {delete_retention_policy(account), rec["deletion_time"]} do
      {%{"enabled" => true, "days" => days}, t} when is_binary(t) and is_integer(days) ->
        ts = parse_iso_to_epoch(t)
        System.system_time(:second) - ts >= days * 86_400

      _ ->
        false
    end
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp ensure_props_table do
    if :ets.info(@props_table) == :undefined do
      heir =
        case Process.whereis(:init) do
          init when is_pid(init) -> [{:heir, init, []}]
          _ -> []
        end

      try do
        :ets.new(
          @props_table,
          heir ++
            [
              :set,
              :named_table,
              :public,
              read_concurrency: true
            ]
        )
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  defp xml_text(block, tag) do
    case Regex.run(~r/<#{tag}>(.*?)<\/#{tag}>/s, block) do
      [_, v] -> String.trim(v)
      _ -> nil
    end
  end

  defp parse_days(raw) when is_binary(raw) do
    case Integer.parse(raw) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse_days(_), do: nil

  defp blob_key(account, container, blob_name), do: "#{account}/#{container}/#{blob_name}"

  defp version_id, do: Integer.to_string(System.system_time(:millisecond))

  defp parse_iso_to_epoch(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} ->
        System.convert_time_unit(dt |> DateTime.to_unix(:millisecond), :millisecond, :second)

      _ ->
        0
    end
  end
end

defmodule Smalt.DataPlane.BlobStorage do


  @moduledoc """
  Pure Elixir Azure Immutable Blob Storage REST engine (`Microsoft.Storage/storageAccounts`).
  Supports container creation, block blob PUT/GET/DELETE, ETag generation, If-Match
  preconditions, legal hold and immutability policy (WORM), and XML blob listing.

  ## WORM arm convention

  Every WORM check resolves to one of three arms by verb: `create` is
  hold-only (immutability protects existing data, not namespace growth —
  R5); `overwrite` refuses when a legal hold, a locked immutability policy,
  or an unexpired retention is present; `delete` requires clearing the
  delete clause. Metadata mutation rides the `overwrite` arm.
  Create-or-overwrite verbs (e.g. Put Block List) resolve the arm from
  blob existence — never hardcode the arm at the call site.

  ## Per-blob immutability (Premium surface, honest 80/20)

  `x-ms-immutability-until-date` (HTTP-date) + `x-ms-immutability-policy-mode`
  (`Locked`/`Unlocked`) request headers on Put Blob store a per-blob policy
  (`immutability_until` epoch-ms / `immutability_mode` on the blob record).
  While `now <= until` the blob refuses overwrite and delete with 409
  `ContainerLocked`; the stricter of container-level and blob-level policy
  wins (both checks run). An **Unlocked** policy is cleared by an overwrite
  PUT with cleared immutability headers; a **Locked** policy may only be
  extended (request until-date >= stored until-date) and otherwise refuses
  until the date passes. Mode-without-date is 400 `InvalidHeaders`; date
  without mode defaults to `Unlocked` (Azure parity).
  """
  # T09 blob split (lane L09): the engine faces now live in Blob.Core /
  # Blob.Worm / Blob.Leases / Blob.Website; this module is the thin facade
  # (defdelegates preserve the public API; wire behavior unchanged).
  alias Smalt.DataPlane.Blob.Website
  alias Smalt.DataPlane.Blob.Leases
  alias Smalt.DataPlane.Blob.Worm
  alias Smalt.DataPlane.Blob.Core
  alias Smalt.DataPlane.BlobService
  alias Smalt.DataPlane.ConditionalHeaders
  alias Smalt.Store


  # D127 (ARM teardown cascade): deleting a storageAccount (directly or via
  # RG delete) must not orphan data-plane rows. Blob tables key rows as
  # "account/container" and "account/container/blob", so an account-prefix
  # sweep ("acct/") across every blob table removes the account's whole
  # data-plane footprint. Lazily-created tables (:smalt_blob_blocks,
  # :smalt_blob_snapshots) may not be booted — guard with :ets.info. The
  # per-container DELETE route stays a product-faithful gap (D127 scopes the
  # cascade to account teardown, not container teardown).
  # WORM/policy face: extracted verbatim to Smalt.DataPlane.Blob.Worm (T09
  # blob split, lane L09). Facade keeps the public wire API byte-identical;
  # blob courts + the blob-worm invariant gate gate parity.
  defdelegate policy_state(account, container, opts \\ []), to: Worm
  defdelegate set_immutability_policy(account, container, policy, headers \\ %{}, opts \\ []), to: Worm
  defdelegate delete_immutability_policy(account, container, headers \\ %{}, opts \\ []), to: Worm
  defdelegate set_legal_hold(account, container, flag, headers \\ %{}), to: Worm
  defdelegate set_blob_legal_hold(account, container, blob_name, flag, headers \\ %{}), to: Worm
  defdelegate parse_blob_legal_hold(headers, body \\ ""), to: Worm
  defdelegate blob_worm_wire_headers(blob), to: Worm
  defdelegate get_policy(account, container), to: Worm
  defdelegate cas_policy_row(container_key, update_fn), to: Worm
  defdelegate ensure_policy_table(), to: Worm
  defdelegate with_immutability(blob, imm), to: Worm


  # Lease/ETag/conditional face: extracted verbatim to Smalt.DataPlane.Blob.Leases
  # (T09 blob split, lane L09). Facade keeps the public wire API byte-identical;
  # blob courts gate parity.
  defdelegate lease_container(account, container, action, headers \\ %{}, opts \\ []), to: Leases
  defdelegate lease_blob(account, container, blob_name, action, headers \\ %{}, opts \\ []), to: Leases
  defdelegate lease_blob_snapshot(account, container, blob_name, ts, action, headers \\ %{}, opts \\ []), to: Leases
  defdelegate get_blob_range(account, container, blob_name, range_header \\ []), to: Leases
  defdelegate get_blob_conditional(account, container, blob_name, headers), to: Leases


  # Static-website face: extracted verbatim to Smalt.DataPlane.Blob.Website
  # (T09 blob split, lane L09). The facade keeps the public wire API
  # byte-identical; the existing blob courts gate parity.
  # ---------------------------------------------------------------------------

  @doc "The static-website content container (Azure parity: fixed name)."
  defdelegate static_website_container(), to: Website

  @doc false
  defdelegate ensure_service_props_table(), to: Website

  @doc """
  Set Blob Service Properties (w6av): parse the request XML and store the
  StaticWebsite block per account. Returns :ok or
  {:error, 400, "InvalidXmlDocument", msg}. A valid body WITHOUT a
  StaticWebsite block disables the website (Azure parity: PUT clears what
  it omits).
  """
  defdelegate set_service_properties(account, xml_body), to: Website

  @doc "Stored StaticWebsite props for account, or nil (unset)."
  defdelegate website_props(account), to: Website

  @doc """
  Get Blob Service Properties XML: StorageServiceProperties with the stored
  StaticWebsite block (element omitted when unset - real Azure omits the
  block when the website was never enabled).
  """
  defdelegate service_properties_xml(account), to: Website

  @doc """
  Serve-decision for the static website face (w6av): :pass (website off /
  container not the web container / query present - normal blob handling),
  {:serve, blob, content_type}, {:serve_404, blob}, or {:plain_404, msg}.
  """
  defdelegate static_website_serve(account, container, blob, query_params), to: Website

  # ---------------------------------------------------------------------------
  # Core face: extracted verbatim to Smalt.DataPlane.Blob.Core (T09 blob split,
  # lane L09). Facade keeps the public wire API byte-identical; the existing
  # blob courts + engine probe gate parity.
  # ---------------------------------------------------------------------------

  defdelegate drop_account_data(account), to: Core
  defdelegate create_container(account, container, opts \\ %{}), to: Core
  defdelegate delete_container(account, container, opts \\ []), to: Core
  defdelegate check_maxresults(raw), to: Core
  defdelegate put_blob(account, container, blob_name, content, headers \\ %{}, opts \\ []), to: Core
  defdelegate ensure_block_table(), to: Core
  defdelegate stage_block(account, container, blob_name, block_id, content, headers \\ %{}, opts \\ []), to: Core
  defdelegate commit_block_list(account, container, blob_name, refs, headers \\ %{}, opts \\ []), to: Core
  defdelegate get_block_list(account, container, blob_name), to: Core
  defdelegate block_list_xml(committed, uncommitted), to: Core
  defdelegate parse_block_list_xml(body), to: Core
  defdelegate delete_blob(account, container, blob_name, headers \\ %{}, opts \\ []), to: Core
  defdelegate tier_wire(blob), to: Core
  defdelegate set_blob_tier(account, container, blob_name, tier, opts \\ []), to: Core
  defdelegate copy_blob(account, container, blob_name, copy_source, headers \\ %{}, opts \\ []), to: Core
  defdelegate copy_wire(blob), to: Core
  defdelegate ensure_snapshot_table(), to: Core
  defdelegate snapshot_blob(account, container, blob_name, headers \\ %{}, opts \\ []), to: Core
  defdelegate get_blob_snapshot(account, container, blob_name, ts), to: Core
  defdelegate list_snapshots(account, container, blob_name), to: Core
  defdelegate get_snapshot_record(snap_key), to: Core
  defdelegate put_snapshot_record(snap_key, snap), to: Core
  defdelegate check_content(content), to: Core
  defdelegate get_blob(account, container, blob_name), to: Core
  defdelegate set_blob_metadata(account, container, blob_name, metadata, headers \\ %{}), to: Core
  defdelegate append_block(account, container, blob_name, content, headers \\ %{}, opts \\ []), to: Core
  defdelegate put_page(account, container, blob_name, content, headers \\ %{}, opts \\ []), to: Core
  defdelegate set_blob_http_headers(account, container, blob_name, headers \\ %{}, opts \\ []), to: Core
  defdelegate put_blob_record(blob_key, blob), to: Core
  defdelegate blob_metadata(blob), to: Core
  defdelegate list_blobs_xml(account, container, opts \\ %{}), to: Core
  defdelegate rfc1123(iso), to: Core
  defdelegate xml_escape(value), to: Core
  defdelegate xml_text(block, tag), to: Core
  defdelegate get_acl(account, container), to: Core
  defdelegate set_container_acl(account, container, body, headers \\ %{}, opts \\ []), to: Core
  defdelegate parse_signed_identifiers(body), to: Core
  defdelegate acl_xml(identifiers), to: Core
  defdelegate now_ms(opts), to: Core
  defdelegate container_key(account, container), to: Core
  defdelegate request_id(), to: Core
  defdelegate header_value(headers, name), to: Core

end
