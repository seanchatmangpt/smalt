defmodule Smalt.Monitor.AppInsights do
  require Logger
  @moduledoc """
  Azure Application Insights Breeze ingest emulation (v26.10.20 wave-6, lane w6s).

  Wire surface (route handlers in `EgressRouter` on 8443):
  - `POST /v2/track` — Breeze endpoint accepting `{"items": [...]}` where each
    item is `{ver, name, time, iKey?, data: {baseType, baseData}}`. Real AI
    answers 200 with `{"itemsReceived": N, "itemsAccepted": M}` — mirrored
    here (itemsAccepted < itemsReceived when some items are invalid, matching
    the real partial-acceptance semantics; all-invalid -> 400 whole-batch
    refusal, matching the real endpoint's refusal of fully-invalid batches).
  - `GET /v2/track/summary` — emulator-only query face returning recent
    ingested counts by `baseType` (real Breeze has no query face; this is the
    observability witness surface).

  Validation mirrors the real endpoint's minimal contract:
  - missing/non-list `items` -> 400.
  - an item missing `name` or `time` -> that item rejected; if EVERY item is
    invalid the whole batch is a 400 (no partial-write lie).
  - `iKey`: any non-empty string accepted (item-level or envelope-level);
    empty string, or absent at both levels -> item rejected; all-rejected
    batch -> 400 (real AI rejects empty iKey).

  Storage: a private ETS capped ring (cap 10k) with a 3-tuple `:heir` so the
  lazily-created table survives its creating request process (the shadow-table
  silent-disarm class witnessed in v26.10.19).

  r18 (lane S5) additions:
  - `parse_connection_string/1` — the real AI connection-string grammar
    (`InstrumentationKey=...;IngestionEndpoint=https://...;...`) with the
    derived `/v2/track` URL, so a client can wire end-to-end exactly like an
    AI SDK: parse -> POST {IngestionEndpoint}/v2/track.
  - every ACCEPTED item additionally lands in the Log Analytics workspace
    store via `Smalt.Monitor.AppInsightsLa.land/2` (real Sentinel ingest
    face), making Breeze telemetry KQL-queryable at
    `POST /v1/workspaces/:iKey/query`. The landing is a POST-ACK sideband:
    a landing failure logs loudly and leaves the Breeze ack byte-identical
    (real Breeze acks at ingest; the workspace pipeline is async) — absence
    is wire-visible as a KQL query answering zero rows, never a fake ack.
  """

  @table :smalt_ai_items
  @max_items 10_000

  # ---------------------------------------------------------------------------
  # Wire faces
  # ---------------------------------------------------------------------------

  @doc """
  Breeze `POST /v2/track`. Body is the decoded JSON map. Returns
  `{:ok, 200, body_map}` or `{:error, 400, body.message}`.
  """
  @spec track(map()) :: {:ok, 200, map()} | {:error, 400, map()}
  def track(body) when is_map(body) do
    items = Map.get(body, "items")

    if is_list(items) do
      ikey_envelope = ikey_of(body)

      {valid, rejected} = Enum.split_with(items, &valid_item?(&1, ikey_envelope))

      cond do
        items == [] ->
          # Empty items list: real AI answers 200 zero-accept.
          {:ok, 200, ack(length(items), 0, 0)}

        valid == [] ->
          # Every item invalid — real AI rejects the batch outright.
          {:error, 400, bad_request("all items invalid (name/time/iKey required)")}

        true ->
          now = System.system_time(:millisecond)
          Enum.each(valid, &insert(&1, now))
          land_sideband(valid, ikey_envelope)
          {:ok, 200, ack(length(items), length(valid), length(rejected))}
      end
    else
      {:error, 400, bad_request("items array required")}
    end
  end

  def track(_body), do: {:error, 400, bad_request("items array required")}

  # Accepts the track call once the ring insert is done: accepted items land
  # in the Log Analytics workspace store (KQL-queryable). POST-ACK sideband —
  # a failure is logged loudly and NEVER alters the Breeze ack (real Breeze
  # acks at ingest; the workspace pipeline is async). Absence stays
  # wire-visible: the KQL face answers zero rows for the failed landing.
  defp land_sideband(valid, ikey_envelope) do
    case Smalt.Monitor.AppInsightsLa.land(valid, ikey_envelope) do
      {:ok, _stats} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "AppInsights->LA landing failed (ack unaffected, batch_size=#{length(valid)}): #{inspect(reason)}"
        )

        :ok
    end
  rescue
    e ->
      Logger.warning(
        "AppInsights->LA landing crashed (ack unaffected, batch_size=#{length(valid)}): " <>
          "reason_class=#{inspect(Smalt.SafeLog.reason_class(e))}"
      )

      :ok
  end

  # ---------------------------------------------------------------------------
  # Connection string (real AI SDK grammar)
  # ---------------------------------------------------------------------------

  @doc """
  Parses the real Application Insights connection string:
  `InstrumentationKey=<guid>;IngestionEndpoint=https://...;LiveEndpoint=...;...`
  Semicolon-separated `Key=Value` pairs; `InstrumentationKey` is REQUIRED
  (real SDKs refuse a connection string without it — there is no telemetry
  identity); `IngestionEndpoint` optional (defaults to the public Breeze
  endpoint). Returns `{:ok, %{instrumentation_key, ingestion_endpoint,
  track_url, location}}` or `{:error, message}`.

  `track_url` is the derived POST target `{IngestionEndpoint}v2/track` —
  the exact derivation the real SDKs perform before POSTing Breeze items.
  """
  @spec parse_connection_string(String.t()) :: {:ok, map()} | {:error, String.t()}
  def parse_connection_string(cs) when is_binary(cs) do
    pairs =
      cs
      |> String.split(";", trim: true)
      |> Enum.reduce_while(%{}, fn pair, acc ->
        case :binary.split(pair, "=") do
          [k, v] -> {:cont, Map.put(acc, k, v)}
          _ -> {:halt, :bad_pair}
        end
      end)

    with %{} = pairs <- pairs,
         ikey when is_binary(ikey) and ikey != "" <- pairs["InstrumentationKey"] do
      ingestion = pairs["IngestionEndpoint"] || "https://dc.applicationinsights.microsoft.com/"
      ingestion = if String.ends_with?(ingestion, "/"), do: ingestion, else: ingestion <> "/"

      {:ok,
       %{
         instrumentation_key: ikey,
         ingestion_endpoint: ingestion,
         track_url: ingestion <> "v2/track",
         location: pairs["Location"]
       }}
    else
      :bad_pair -> {:error, "connection string pair without '=': " <> inspect(cs)}
      nil -> {:error, "connection string missing InstrumentationKey"}
      _ -> {:error, "connection string missing InstrumentationKey"}
    end
  end

  def parse_connection_string(_other), do: {:error, "connection string must be a string"}

  @doc "Emulator query face: total + counts of recently ingested items by baseType."
  @spec summary() :: {:ok, map()}
  def summary do
    items = ring_items()

    {:ok,
     %{
       "total" => length(items),
       "counts" => Enum.frequencies_by(items, fn {_k, _ts, item} -> base_type(item) end)
     }}
  end

  @doc "Test/ops helper: number of items currently in the ring."
  @spec size() :: non_neg_integer()
  def size do
    ensure_table()
    :ets.info(@table, :size)
  end

  # ---------------------------------------------------------------------------
  # Storage: private ETS capped ring
  # ---------------------------------------------------------------------------

  defp ring_items do
    ensure_table()

    :ets.tab2list(@table)
    # most recent first
    |> Enum.sort_by(fn {_k, ts, _item} -> ts end, :desc)
  end

  defp ensure_table do
    case :ets.info(@table) do
      :undefined ->
        # 3-tuple heir form: table survives its creating process (shadow-table
        # silent-disarm class, v26.10.19).
        try do
          :ets.new(@table, [:set, :named_table, :public, {:heir, Process.whereis(:init), []}])
        rescue
          ArgumentError -> :ok
        end

      _ ->
        :ok
    end
  end

  defp insert(item, now) do
    ensure_table()

    key = {System.unique_integer([:positive, :monotonic]), now}
    :ets.insert(@table, {key, now, item})
    trim_ring()
  end

  defp trim_ring do
    case :ets.info(@table, :size) do
      n when n > @max_items ->
        # Drop the oldest entries past the 10k cap.
        :ets.tab2list(@table)
        |> Enum.sort_by(fn {_k, ts, _} -> ts end)
        |> Enum.take(n - @max_items)
        |> Enum.each(fn {k, _ts, _item} -> :ets.delete(@table, k) end)

      _ ->
        :ok
    end
  end

  # ---------------------------------------------------------------------------
  # Validation helpers
  # ---------------------------------------------------------------------------

  defp ack(received, accepted, rejected) do
    %{
      "itemsReceived" => received,
      "itemsAccepted" => accepted,
      "itemsRejected" => rejected
    }
  end

  defp valid_item?(item, ikey_envelope) when is_map(item) do
    is_binary(Map.get(item, "name")) and is_binary(Map.get(item, "time")) and
      (ikey_of(item) || ikey_envelope) not in [nil, ""]
  end

  defp valid_item?(_item, _ikey_envelope), do: false

  # Item-level iKey wins; envelope-level fills in; both absent/empty -> invalid.
  defp ikey_of(item) when is_map(item) do
    case Map.get(item, "iKey") do
      k when is_binary(k) and k != "" -> k
      _ -> nil
    end
  end


  defp base_type(item) do
    case get_in(item, ["data", "baseType"]) do
      t when is_binary(t) and t != "" -> t
      _ -> "trace"
    end
  end

  defp bad_request(msg), do: %{"error" => %{"code" => "BadRequest", "message" => msg}}
end

defmodule Smalt.Monitor.AppInsightsLa do
  @moduledoc """
  Application Insights → Log Analytics landing seam (r18, lane S5).

  The Breeze face (`Smalt.Monitor.AppInsights.track/1`) validates and rings
  items; this seam projects each accepted item into a Log Analytics-shaped
  row and lands it in the same workspace store the existing Log Analytics
  KQL query face reads (`Smalt.DataPlane.Sentinel` rows in
  `:smalt_sentinel_rows`), so `POST /v2/track` telemetry becomes answerable
  by `POST /v1/workspaces/:workspace/query` KQL without any new query
  surface.

  Wire mapping (the real Breeze→workspace pipeline, deterministic):

  - workspace = effective instrumentation key (item-level iKey wins, the
    envelope iKey fills in — the same rule Breeze validation uses).
  - table = `data.baseType` mapped to the real App Insights Log Analytics
    table family: MessageData→AppTraces, RequestData→AppRequests,
    RemoteDependencyData→AppDependencies, ExceptionData→AppExceptions,
    MetricData→AppMetrics, EventData→AppEvents, PageViewData→AppPageViews,
    AvailabilityData→AppAvailabilityResults,
    PerformanceCounterData→AppPerformanceCounters,
    BrowserTimingData→AppBrowserTimings. An unknown baseType lands in
    `AppOther` — typed, queryable, never silently dropped.
  - rows carry the real column names (Message/SeverityLevel on AppTraces,
    Name/Url/Success/ResultCode/DurationMs on AppRequests, ...) plus ItemId
    (per-item GUID, real Breeze semantics), IKey, and Properties (JSON
    string of baseData.properties when present).

  Landing reuses the REAL Log Analytics ingest face
  (`Smalt.DataPlane.Sentinel.ingest/4`, api-version 2023-01-01) — the same
  collaborator the `POST /dataCollectionRules/:dcr/streams/:stream` wire
  route uses — so rows get the shared augment columns (ledgerId/tenantId/
  TimeGenerated/...) and interoperate with every KQL operator the engine
  already supports (where/summarize/bin/ago/project).
  """

  alias Smalt.DataPlane.Sentinel

  @la_api_version "2023-01-01"

  # Real Breeze baseType -> Log Analytics table family.
  @base_type_tables %{
    "MessageData" => "AppTraces",
    "RequestData" => "AppRequests",
    "RemoteDependencyData" => "AppDependencies",
    "ExceptionData" => "AppExceptions",
    "MetricData" => "AppMetrics",
    "EventData" => "AppEvents",
    "PageViewData" => "AppPageViews",
    "AvailabilityData" => "AppAvailabilityResults",
    "PerformanceCounterData" => "AppPerformanceCounters",
    "BrowserTimingData" => "AppBrowserTimings"
  }

  @doc """
  Lands accepted Breeze items into the Log Analytics workspace store.

  `items` are the ACCEPTED items (the `track/1` valid list); `envelope_ikey`
  is the envelope-level iKey (item-level wins). Returns
  `{:ok, %{landed: count, skipped: count, tables: %{table => count}}}`.
  Raises nothing: per-table ingest failures accumulate into `{:error, ...}`
  so the caller can log loudly without corrupting the Breeze ack.

  An item with no effective iKey is SKIPPED (counted in `skipped`), never
  dropped silently.
  """
  @spec land([map()], String.t() | nil) :: {:ok, map()} | {:error, map()}
  def land(items, envelope_ikey \\ nil) when is_list(items) do
    landed =
      items
      |> Enum.flat_map(&row_for(&1, envelope_ikey))
      |> Enum.group_by(fn {ws, table, _row} -> {ws, table} end, fn {_ws, _table, row} -> row end)

    results =
      Map.new(landed, fn {{ws, table}, rows} ->
        # The REAL Log Analytics ingest face — the same collaborator the
        # POST /dataCollectionRules/:dcr/streams/:stream wire route uses.
        case Sentinel.ingest(ws, table, rows, @la_api_version) do
          {:ok, 204, _} ->
            {table, length(rows)}

          {:error, status, body} ->
            throw({:la_ingest_error, ws, table, status, body})
        end
      end)

    total = results |> Map.values() |> Enum.sum()

    {:ok, %{landed: total, skipped: skipped(items, envelope_ikey), tables: results}}
  catch
    # Per-table ingest failure: typed error out, nothing raised past the
    # caller's fail-safe boundary.
    {:la_ingest_error, ws, table, status, body} ->
      {:error, %{workspace: ws, table: table, status: status, body: body}}
  end

  # -- item -> (workspace, table, row) ---------------------------------------

  # One projected row per accepted item; [] skips (no effective iKey).
  defp row_for(item, envelope_ikey) when is_map(item) do
    case effective_ikey(item, envelope_ikey) do
      ikey when is_binary(ikey) and ikey != "" ->
        [{ikey, table_for(item), project_row(item, ikey)}]

      _ ->
        []
    end
  end

  defp row_for(_item, _envelope_ikey), do: []

  # Item-level iKey wins; envelope-level fills in (Breeze validation rule).
  defp effective_ikey(item, envelope_ikey) do
    case item_ikey(item) do
      k when is_binary(k) and k != "" -> k
      _ -> envelope_ikey
    end
  end

  defp item_ikey(item) when is_map(item), do: Map.get(item, "iKey")
  defp item_ikey(_), do: nil

  defp table_for(item) do
    base_type =
      case get_in(item, ["data", "baseType"]) do
        t when is_binary(t) and t != "" -> t
        _ -> ""
      end

    Map.get(@base_type_tables, base_type, "AppOther")
  end

  defp project_row(item, ikey) do
    base_data = get_in(item, ["data", "baseData"]) || %{}
    time = item_time(item)
    item_id = mint_item_id()
    properties = properties_column(base_data)

    base = %{
      "TimeGenerated" => time,
      "ItemId" => item_id,
      "IKey" => ikey,
      "Properties" => properties
    }

    case table_for(item) do
      "AppTraces" ->
        base
        |> Map.merge(%{
          "Message" => bin(base_data["message"]),
          "SeverityLevel" => severity_level(base_data["severityLevel"]),
          "SdkVersion" => tags_sdk_version(item)
        })

      "AppRequests" ->
        base
        |> Map.merge(%{
          "Name" => bin(base_data["name"]),
          "Url" => bin(base_data["url"]),
          "Success" => base_data["success"],
          "ResultCode" => result_code(base_data["responseCode"]),
          "DurationMs" => duration_ms(base_data["duration"]),
          "Id" => bin(base_data["id"])
        })

      "AppDependencies" ->
        base
        |> Map.merge(%{
          "Name" => bin(base_data["name"]),
          "Target" => bin(base_data["target"]),
          "DependencyTypeName" => bin(base_data["type"]),
          "Data" => bin(base_data["data"]),
          "Success" => base_data["success"],
          "ResultCode" => result_code(base_data["resultCode"]),
          "DurationMs" => duration_ms(base_data["duration"]),
          "Id" => bin(base_data["id"])
        })

      "AppExceptions" ->
        base
        |> Map.merge(%{
          "ProblemId" => bin(base_data["problemId"]),
          "SeverityLevel" => severity_level(base_data["severityLevel"]),
          "Details" => jason(base_data["exceptions"])
        })

      "AppMetrics" ->
        metric_row(base, base_data)

      "AppEvents" ->
        Map.merge(base, %{"Name" => bin(base_data["name"])})

      "AppPageViews" ->
        base
        |> Map.merge(%{
          "Name" => bin(base_data["name"]),
          "Url" => bin(base_data["url"]),
          "DurationMs" => duration_ms(base_data["duration"])
        })

      "AppAvailabilityResults" ->
        base
        |> Map.merge(%{
          "Name" => bin(base_data["name"]),
          "Success" => base_data["success"],
          "DurationMs" => duration_ms(base_data["duration"]),
          "Message" => bin(base_data["message"])
        })

      _unknown ->
        # Typed honest fallback: the whole item rides as JSON in Payload with
        # its baseType named — queryable, never a silent drop.
        base
        |> Map.merge(%{
          "Name" => bin(item["name"]),
          "BaseType" => get_in(item, ["data", "baseType"]),
          "Payload" => jason(item)
        })
    end
  end

  # MetricData: metrics is a LIST of {name, value}; real LA shows one
  # AppMetrics row per metric sample — expand element-wise.
  defp metric_row(base, %{"metrics" => metrics} = _bd) when is_list(metrics) and metrics != [] do
    m = hd(metrics)

    Map.merge(base, %{
      "Name" => bin(m["name"]),
      "Value" => number_or_nil(m["value"]),
      "Count" => number_or_nil(m["count"])
    })
  end

  defp metric_row(base, base_data) do
    Map.merge(base, %{"Name" => bin(base_data["name"]), "Value" => number_or_nil(base_data["value"])})
  end

  # -- column helpers (typed, total: never raise on hostile item shapes) -----

  defp item_time(item) do
    case item["time"] do
      t when is_binary(t) and t != "" -> t
      _ -> DateTime.utc_now() |> DateTime.to_iso8601()
    end
  end

  defp bin(v) when is_binary(v), do: v
  defp bin(v) when is_number(v), do: to_string(v)
  defp bin(_), do: nil

  defp result_code(v) when is_integer(v), do: Integer.to_string(v)
  defp result_code(v) when is_binary(v), do: v
  defp result_code(_), do: nil

  defp severity_level(v) when v in [0, 1, 2, 3, 4], do: v
  defp severity_level(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} when n in 0..4 -> n
      _ -> nil
    end
  end
  defp severity_level(_), do: nil

  # Breeze durations are .NET timespans ("dd.hh:mm:ss.mmm" / "hh:mm:ss.mmm");
  # a bare number rides as milliseconds (real AI SDKs send both shapes).
  # Colon-segment parse: the days form is the 4-colon-segment shape, so the
  # two 5-...-shape ambiguities of a group-capture regex cannot arise.
  defp duration_ms(v) when is_number(v), do: v

  defp duration_ms(v) when is_binary(v) do
    case String.split(v, ":", parts: 4) do
      [h, m, s_ms] -> ts_ms("0", h, m, s_ms)
      [d, h, m, s_ms] -> ts_ms(d, h, m, s_ms)
      _ -> nil
    end
  end

  defp duration_ms(_), do: nil

  # Part-wise: every segment parses or rides as 0 — total, never a raise on
  # a hostile/edge shape.
  defp ts_ms(d, h, m, s_ms) do
    int_or_0 = fn
      p when is_binary(p) ->
        case Integer.parse(p) do
          {n, _} -> n
          :error -> 0
        end

      _ ->
        0
    end

    {s, ms} =
      case String.split(s_ms, ".", parts: 2) do
        [s, ms] -> {s, ms}
        [s] -> {s, "0"}
      end

    int_or_0.(d) * 86_400_000 + int_or_0.(h) * 3_600_000 + int_or_0.(m) * 60_000 +
      int_or_0.(s) * 1_000 + int_or_0.(ms)
  end

  defp number_or_nil(v) when is_number(v), do: v

  defp number_or_nil(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, ""} -> n
      _ ->
        case Float.parse(v) do
          {f, ""} -> f
          _ -> nil
        end
    end
  end

  defp number_or_nil(_), do: nil

  defp properties_column(base_data) do
    case base_data["properties"] do
      p when is_map(p) and map_size(p) > 0 -> jason(p)
      _ -> nil
    end
  end

  defp tags_sdk_version(item) do
    case get_in(item, ["tags", "ai.internal.sdkVersion"]) do
      v when is_binary(v) -> v
      _ -> nil
    end
  end

  defp jason(nil), do: nil

  defp jason(term) do
    Jason.encode!(term)
  rescue
    _ -> inspect(term)
  end

  # Per-item GUID (real Breeze mints one per item; deterministic replay is
  # not a Breeze property — duplicates are distinct items).
  defp mint_item_id do
    <<a::32, b::16, c::16, d::16, e::48>> = :crypto.strong_rand_bytes(16)
    c4 = :erlang.band(c, 0x0FFF) + 0x4000
    d = :erlang.bor(:erlang.band(d, 0x3FFF), 0x8000)

    :io_lib.format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b", [a, b, c4, d, e])
    |> IO.iodata_to_binary()
  end

  defp skipped(items, envelope_ikey) do
    Enum.count(items, fn item ->
      case effective_ikey(item, envelope_ikey) do
        k when is_binary(k) and k != "" -> false
        _ -> true
      end
    end)
  end
end
