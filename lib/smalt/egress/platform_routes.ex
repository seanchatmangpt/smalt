defmodule Smalt.Egress.AttestRoutes do
  @moduledoc """
  w6R structural split of Smalt.EgressRouter (BEAM implementation limit,
  function '__MODULE__'/1+14): Attestation+Ledger (/attest, /app/transactions) arm, verbatim relocation.
  Fallthrough router — unmatched conns pass through un-halted; the main
  router's blob splat + 404 catch-all handle everything else, unchanged.
  """
  use Plug.Router
  import Smalt.EgressRouter, except: [match: 2, match: 3, dispatch: 2]
  alias Smalt.Security.Attestation
  alias Smalt.Security.ConfidentialLedger
  plug :match
  plug :dispatch



  post "/attest/:type" do
    if not_ready?(conn, [Attestation]) do
      route_not_ready(conn)
    else
      with_valid_body(conn, fn conn ->
        attest_dispatch(conn, type, conn.body_params)
      end)
    end
  end

  # AZ-2 (v26.10.22): MAA wire shape (`Smalt.Attestation.Maa` moduledoc cites
  # the REST doc): POST /attest/:type?api-version=2022-08-01 with
  # {report, runtimeData}. A body carrying "report" routes to the MAA face
  # (andon refusal leaves ride the 400 body under "andon"); the legacy
  # baseline body shape keeps its existing contract.
  defp attest_dispatch(conn, type, %{"report" => _} = params) do
    case Smalt.Attestation.Maa.attest(type, params) do
      {:ok, token, claims} ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(%{"jwt-token" => token, "claims" => claims}))

      {:error, status, body, andon} ->
        error =
          body
          |> Map.put("andon", andon.json_ld)
          |> Map.update!("error", fn e -> Map.put(e, "andon_ntriples", Smalt.Powl2.Andon.ntriples(andon)) end)

        blob_error(conn, status, error)
    end
  end

  defp attest_dispatch(conn, type, params) do
    case Attestation.attest_enclave(params, type) do
      {:ok, token, claims} ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(%{"token" => token, "claims" => claims}))

      {:error, status, code} ->
        blob_error(conn, status, %{"error" => %{"code" => code}})
    end
  end

  # ---------------------------------------------------------------------------
  # Azure Confidential Ledger (/app/transactions)
  # ---------------------------------------------------------------------------
  get "/app/transactions" do
    if not_ready?(conn, [ConfidentialLedger]) or not tables_ready?([:smalt_ledger_transactions]) do
      route_not_ready(conn)
    else
      send_json(conn, 200, ConfidentialLedger.list_transactions("default_ledger"))
    end
  end

  get "/app/transactions/latest" do
    if not_ready?(conn, [ConfidentialLedger]) or
         not tables_ready?([:smalt_ledger_transactions, :smalt_ledger_meta]) do
      route_not_ready(conn)
    else
      case ConfidentialLedger.get_latest("default_ledger") do
        {:ok, receipt} -> send_json(conn, 200, receipt)
        :error -> blob_error(conn, 404, not_found_error("TransactionNotFound"))
      end
    end
  end

  get "/app/transactions/:tx_id" do
    if not_ready?(conn, [ConfidentialLedger]) do
      route_not_ready(conn)
    else
      case ConfidentialLedger.get_transaction("default_ledger", tx_id) do
        {:ok, receipt} -> send_json(conn, 200, receipt)
        :error -> blob_error(conn, 404, not_found_error("TransactionNotFound"))
      end
    end
  end
end


defmodule Smalt.Egress.SyncRoutes do
  @moduledoc """
  w6R-split delegator (ATH-1, v26.10.22): POST /sync/journal/batch — the
  domain-blind binary sync ingress.

  Body: raw `application/octet-stream` — a concatenation of
  `Smalt.Sync.Frame` frames. Per-frame pipeline: integrity (CRC32) ->
  governance (`Smalt.Sync.Guard.run_guard/2` — the `Smalt.Wasm.Bridge`
  seam; an unset guard admits, same as `Powl2.Executor.run_guard`'s nil
  arm) -> CAS commit (`Smalt.Sync.Store.commit/3`) or ANDON refusal (zero
  store mutation for that frame).

  Wire contract (pinned to the landed ATH-2/PAT-B client):

    * SUCCESS — `200` `{"lastSeq":N,"receiptToken":"<640 hex chars>",
      "frames":[...]}`: `receiptToken` is the 320-byte seal
      (`Smalt.Sync.Receipt`, sha256-chain over admitted frame bytes, the
      exact mirror of `workspace/lib/engine/receipt.ts` `mintReceiptToken`);
      `frames` carries one `{"seq":S,"verdict":"admit"}` per frame in wire
      order.
    * REFUSAL — non-2xx `{"refusal":"<code>","serverHeadSeq":N}`: the typed
      code (`EMPTY` / `SHORT_FRAME` / `BAD_MAGIC` / `BAD_LEN` batch-fatal on
      decode; `BAD_CRC32` per-frame; `SEQ_REGRESSION` per-frame vs the
      per-client committed head; guard ANDON reasons) and the canonical
      committed head the client snaps back to. Processing stops at the
      first refusal; commits already fired stand (prior admits stand). For
      an undecodable header the reported head is 0.

  Kill-on-corrupt face: the batch-fatal decode class answers the typed
  refusal frame + `connection: close`. Documented deviation: a hard
  connection-process kill is not reachable from plug-land (Bandit owns the
  conn process; aborting it would also abort the typed refusal frame), so
  the refusal goes out and the connection closes immediately.

  Fallthrough router — unmatched conns pass through un-halted.
  """

  use Plug.Router
  plug :match
  plug :dispatch

  alias Smalt.Sync.Batch
  alias Smalt.Sync.Guard
  alias Smalt.Sync.Receipt
  alias Smalt.Sync.Store

  @max_batch_bytes 16 * 1024 * 1024

  post "/sync/journal/batch" do
    result = read_full_body(conn, <<>>, @max_batch_bytes)
    route_batch(conn, result)
    halt_if_sent(conn)
  end

  # This delegator is LAST in the w6r_fallthrough chain: a sent response
  # that returns un-halted falls through to the main router's blob splat
  # (kd07 class, witnessed). Halt the moment a response is on the wire.
  defp halt_if_sent(conn) do
    if conn.state in [:sent, :chunked] or conn.halted do
      Plug.Conn.halt(conn)
    else
      conn
    end
  end

  # -- pipeline --------------------------------------------------------------

  defp read_full_body(conn, acc, limit) do
    case Plug.Conn.read_body(conn, length: limit, read_length: 65_536) do
      {:ok, body, _conn} ->
        {:ok, acc <> body}

      {:more, partial, conn} ->
        acc = acc <> partial

        if byte_size(acc) > limit do
          {:error, :too_large}
        else
          read_full_body(conn, acc, limit)
        end

      {:error, _} ->
        {:error, :body_read_failed}
    end
  end

  defp route_batch(conn, {:error, :too_large}), do: refuse(conn, 413, "TOO_LARGE", 0)
  defp route_batch(conn, {:error, :body_read_failed}), do: refuse(conn, 400, "BODY_READ_FAILED", 0)

  defp route_batch(conn, {:ok, body}) do
    client_id = client_id_from(body)

    case Store.baseline(client_id) do
      {:ok, last_seq, _chain} ->
        case Batch.decode(body, last_seq) do
          {:ok, frames} -> process(conn, client_id, frames, [])
          {:error, {:bad_batch, code}} -> refuse(conn, 400, code, client_id)
        end
    end
  end

  # Integrity -> governance -> CAS, in wire order. Processing STOPS at the
  # first refusal (typed non-2xx); commits already fired stand.
  defp process(conn, client_id, [], results), do: finish(conn, client_id, results)

  defp process(conn, client_id, [frame | rest], results) do
    cond do
      Map.get(frame, :refusal) == "BAD_CRC32" ->
        refuse(conn, 400, "BAD_CRC32", client_id)

      Map.get(frame, :refusal) == "SEQ_REGRESSION" ->
        refuse(conn, 409, "SEQ_REGRESSION", client_id)

      true ->
        case Guard.run_guard(frame.payload, nil) do
          {:admit, _} ->
            case Store.commit(client_id, frame.seq, frame.wire) do
              {:ok, _} ->
                process(conn, client_id, rest, [admitted(frame.seq) | results])

              {:error, :seq_regression} ->
                refuse(conn, 409, "SEQ_REGRESSION", client_id)
            end

          {:andon, <<1::8, _len::16, reason::binary>>} ->
            refuse(conn, 422, reason, client_id)
        end
    end
  end

  defp finish(conn, client_id, results_rev) do
    results = Enum.reverse(results_rev)
    {:ok, last_seq, chain} = Store.baseline(client_id)

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      200,
      Jason.encode!(%{
        "lastSeq" => last_seq,
        "receiptToken" => Receipt.mint(chain),
        "frames" => results
      })
    )
  end

  # The canonical committed head at refusal time — the client snaps back to
  # it. An undecodable header class reports head 0.
  defp refuse(conn, status, code, client_id) do
    head =
      case Store.baseline(client_id) do
        {:ok, last_seq, _} -> last_seq
      end

    conn
    |> put_resp_header("connection", "close")
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{"refusal" => code, "serverHeadSeq" => head}))
  end

  # The client identity is the first frame header's CLIENT_ID field — the
  # leading 8 bytes after magic+len; an unreadable header reports 0.
  defp client_id_from(body) do
    case body do
      <<_magic::32, _len::32, client_id::64, _rest::binary>> -> client_id
      _ -> 0
    end
  end

  defp admitted(seq), do: %{"seq" => seq, "verdict" => "admit"}
end


defmodule Smalt.Egress.ObservabilityRoutes do
  @moduledoc """
  w6R structural split of Smalt.EgressRouter (BEAM implementation limit,
  function '__MODULE__'/1+14): /topics, /dataCollectionRules, /v1/workspaces, /v2/track, ResourceGraph, /atlas arm, verbatim relocation.
  Fallthrough router — unmatched conns pass through un-halted; the main
  router's blob splat + 404 catch-all handle everything else, unchanged.
  """
  use Plug.Router
  import Smalt.EgressRouter, except: [match: 2, match: 3, dispatch: 2]
  alias Smalt.DataPlane.Purview
  alias Smalt.DataPlane.ResourceGraph
  alias Smalt.DataPlane.Sentinel
  alias Smalt.Messaging.EventStream
  plug :match
  plug :dispatch



  post "/topics/:topic/events" do
    if not_ready?(conn, [EventStream]) do
      route_not_ready(conn)
    else
      case events_content_type(conn) do
        :json ->
          events_post(conn, topic)

        :unsupported ->
          send_json(conn, 415, %{
            "error" => %{
              "code" => "UnsupportedMediaType",
              "message" =>
                "CloudEvents ingestion requires a JSON content-type " <>
                  "(application/json, application/cloudevents+json, " <>
                  "application/cloudevents-batch+json)."
            }
          })
      end
    end
  end

  get "/topics/:topic/events" do
    if not_ready?(conn, [EventStream]) or
         not tables_ready?([:smalt_event_messages, :smalt_eg_topics]) do
      route_not_ready(conn)
    else
      # SHIM-COURT-adjacent readback merge (EG1 lane): CloudEvents events live
      # in :smalt_event_messages (EventStream), EG1 events in :smalt_eg_topics;
      # the readback merges both by stored seq so one topic's feed is one feed.
      send_json(
        conn,
        200,
        EventStream.list_events(topic)
        |> Kernel.++(Smalt.ArmGateway.Router.eg_topic_events(topic))
        |> Enum.sort_by(fn ev -> (is_map(ev) && ev["seq"]) || 0 end)
      )
    end
  end

  # ---------------------------------------------------------------------------
  # Azure Monitor Sentinel / Log Analytics
  # ---------------------------------------------------------------------------
  post "/dataCollectionRules/:dcr/streams/:stream" do
    with_route(conn, Sentinel, fn conn ->
      with_valid_body(conn, fn conn ->
        api_version = Map.get(conn.query_params, "api-version", "")

        case normalize_list_body(conn) do
          {:ok, batch} ->
            case Sentinel.ingest(dcr, stream, batch, api_version) do
              {:ok, 204, _body} ->
                conn
                |> put_resp_header("x-ms-request-id", generate_request_id())
                |> send_resp(204, "")

              {:ok, status, body} ->
                blob_error(conn, status, body)

              {:error, status, body} ->
                blob_error(conn, status, body)
            end

          {:error, :invalid_body} ->
            blob_error(conn, 400, invalid_body_error())
        end
      end)
    end)
  end

  post "/v1/workspaces/:workspace_id/query" do
    with_route(conn, Sentinel, fn conn ->
      with_valid_body(conn, fn conn ->
        # R143 (GAP D8, repaired R173): reject an explicitly-wrong api-version
        # on the KQL query route; absence is the SDK's real wire shape (v1 in
        # path is the version discriminator).
        case check_sentinel_api_version(conn) do
          :ok ->
            case Sentinel.query(workspace_id, conn.body_params) do
              {:ok, status, body} -> blob_error(conn, status, body)
              {:error, status, body} -> blob_error(conn, status, body)
            end

          {:error, status, body} ->
            blob_error(conn, status, body)
        end
      end)
    end)
  end

  # ---------------------------------------------------------------------------
  # Application Insights Breeze ingest (v26.10.20 wave-6, lane w6s)
  # ---------------------------------------------------------------------------
  post "/v2/track" do
    with_route(conn, Smalt.Monitor.AppInsights, fn conn ->
      with_valid_body(conn, fn conn ->
        body = conn.body_params || %{}

        case Smalt.Monitor.AppInsights.track(body) do
          {:ok, status, body} -> blob_error(conn, status, body)
          {:error, status, body} -> blob_error(conn, status, body)
        end
      end)
    end)
  end

  get "/v2/track/summary" do
    with_route(conn, Smalt.Monitor.AppInsights, fn conn ->
      case Smalt.Monitor.AppInsights.summary() do
        {:ok, body} ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(200, Jason.encode!(body))
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Azure Resource Graph
  # ---------------------------------------------------------------------------
  post "/providers/Microsoft.ResourceGraph/resources" do
    with_route(conn, ResourceGraph, fn conn ->
      with_valid_body(conn, fn conn ->
        body = conn.body_params || %{}
        subscriptions = Map.get(body, "subscriptions")

        case ResourceGraph.query(
               subscriptions,
               body,
               Map.get(conn.query_params, "api-version", "")
             ) do
          {:ok, status, resp} -> blob_error(conn, status, resp)
          {:error, status, resp} -> blob_error(conn, status, resp)
        end
      end)
    end)
  end

  # ---------------------------------------------------------------------------
  # Microsoft Purview Catalog (Atlas v2)
  # ---------------------------------------------------------------------------
  # POST /atlas/v2/relationship: mints a lineage edge via Purview.put_edge
  # (Atlas v2 wire shape: {"relationship": {"end1": {"guid"...},
  # "end2": {...}, "typeName": ...}}). The edge lands in :smalt_purview_edges,
  # which GET /atlas/v2/lineage already BFSes — lineage relations become
  # wire-visible immediately.
  post "/atlas/v2/relationship" do
    with_route(conn, Purview, fn conn ->
      with_valid_body(conn, fn conn ->
        rel = conn.body_params["relationship"] || conn.body_params
        from = rel["end1"]["guid"] || rel["end1"]["id"] || rel["fromEntityId"]
        to = rel["end2"]["guid"] || rel["end2"]["id"] || rel["toEntityId"]
        type_name = rel["typeName"] || "smalt_lineage"

        if is_binary(from) and is_binary(to) do
          relationship_id = rel["id"] || "#{from}->#{to}:#{type_name}"

          edge =
            Purview.put_edge(from, to, type_name, %{
              "relationshipId" => relationship_id,
              "id" => relationship_id,
              "linkType" => rel["linkType"] || "Child"
            })

          send_json(conn, 201, %{"guid" => edge["relationshipId"], "id" => edge["id"]})
        else
          blob_error(conn, 400, %{
            "error" => %{
              "code" => "ATLAS-400-00-001",
              "message" => "relationship requires end1/end2 guids"
            }
          })
        end
      end)
    end)
  end

  post "/atlas/v2/entity" do
    with_route(conn, Purview, fn conn ->
      with_valid_body(conn, fn conn ->
        case Purview.create_entity(conn.body_params, header_map(conn)) do
          {:ok, status, entity} -> blob_error(conn, status, entity)
          {:error, status, body} -> blob_error(conn, status, body)
        end
      end)
    end)
  end

  post "/atlas/v2/entity/bulk" do
    with_route(conn, Purview, fn conn ->
      with_valid_body(conn, fn conn ->
        case Purview.bulk_entities(conn.body_params, header_map(conn)) do
          {:ok, status, body} -> blob_error(conn, status, body)
          {:error, status, body} -> blob_error(conn, status, body)
        end
      end)
    end)
  end

  get "/atlas/v2/entity/guid/:guid" do
    with_route(conn, Purview, fn conn ->
      case Purview.get_entity(guid, header_map(conn)) do
        {:ok, status, entity} -> blob_error(conn, status, entity)
        {:error, status, body} -> blob_error(conn, status, body)
      end
    end)
  end

  get "/atlas/v2/lineage/:direction/:guid" do
    with_route(conn, Purview, fn conn ->
      depth = Map.get(conn.query_params, "depth", "1")

      case Purview.lineage(guid, direction, depth) do
        {:ok, status, body} -> blob_error(conn, status, body)
        {:error, status, body} -> blob_error(conn, status, body)
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Cosmos DB account bootstrap (GET "/") — the @azure/cosmos SDK's
  # ClientContext.create → getDatabaseAccount reads the account root. Minimal
  # DatabaseAccount body: id (must NOT be "localhost" — the SDK skips location
  # parsing for that id), writable/readableLocations with a
  # databaseAccountEndpoint pointing back at this egress plane.
  # ---------------------------------------------------------------------------
end


defmodule Smalt.Egress.SqlIngestRoutes do
  @moduledoc """
  w6R-split delegator (lane GLD-3, v26.10.21): POST /sql-ingest — the SQL
  ingestion wire face.

  Accepts `%{"format" => ..., "mapping_iri" => ..., "data_b64" => ...}` and
  drives the `Smalt.SqlIngest` pipeline (SQLD-2's COPY-block parser) into an
  OCEL 2.0 projection (`Smalt.Ocel` envelope shapes), answering:

    * `201` with the OCEL projection summary — per-table name/columns/rowCount
      plus `ocel.eventCount` / `ocel.objectCount`. The envelope is validated
      with `Smalt.Ocel.validate_envelope/2` before the 201 is sent, so a
      structurally-dangling projection cannot leave over the wire.
    * `422` with the GL-8 `GraphlawRefusal` andon envelope
      (`Smalt.Powl2.AndonWire.http_envelope/2`) when the SHACL/identifier law
      fires on the ingested content — the injection-token refusal travels to
      the ingestion wire face intact: rule_id, diagnostic, agent_message,
      repair_hint, context_digest. Status 422 is the andon pinion: the
      request syntax is well-formed, the *content* is unlawful, and
      satisfying the named rule makes the identical request processable.
    * `400` for malformed requests: invalid JSON, missing/ill-typed fields,
      non-base64 `data_b64`, or an unsupported `format` (only
      `postgres_dump` is wired; `csv`/`sqlite` are loud typed refusals, not
      silent 404s — they become 201-capable when the pipeline gains them).

  Fallthrough router — unmatched conns pass through un-halted; the main
  router's blob splat + 404 catch-all handle everything else, unchanged.
  """

  use Plug.Router
  import Smalt.EgressRouter, except: [match: 2, match: 3, dispatch: 2]
  plug :match
  plug :dispatch

  alias Smalt.SqlIngest
  alias Smalt.Powl2.AndonWire
  alias Smalt.Ocel

  @supported_formats ~w(postgres_dump)

  post "/sql-ingest" do
    conn
    |> with_valid_body(fn conn ->
      ingest(conn, conn.body_params)
    end)
    |> halt_if_sent()
  end

  # Fallthrough catch-all — the moduledoc contract ("unmatched conns pass
  # through un-halted") requires this arm: without it a fallthrough conn
  # raises a FunctionClauseError in do_match/4 (witnessed by probe,
  # 2026-10-29), which a mounted chain renders as a 500. Return the conn
  # untouched so the main router's blob splat + 404 catch-all answer.
  match _ do
    conn
  end

  # This delegator is LAST in the w6r_fallthrough chain: a sent response that
  # returns un-halted falls through to the main router's blob splat and
  # AlreadySentErrors there (kd07 class, witnessed). Halt the moment a
  # response is on the wire.
  defp halt_if_sent(conn) do
    if conn.state in [:sent, :chunked] or conn.halted do
      Plug.Conn.halt(conn)
    else
      conn
    end
  end

  # -- internals --------------------------------------------------------------

  defp ingest(
         conn,
         %{
           "format" => format,
           "mapping_iri" => mapping_iri,
           "data_b64" => data_b64
         }
       )
       when is_binary(format) and is_binary(mapping_iri) and is_binary(data_b64) do
    cond do
      format not in @supported_formats ->
        send_json(conn, 400, %{
          "error" => %{
            "code" => "UnsupportedSqlFormat",
            "message" =>
              "format #{inspect(format)} is not wired; supported: #{Enum.join(@supported_formats, ", ")}"
          }
        })

      true ->
        run_pipeline(conn, format, mapping_iri, data_b64)
    end
  end

  defp ingest(conn, _body) do
    send_json(conn, 400, %{
      "error" => %{
        "code" => "InvalidSqlIngestRequest",
        "message" =>
          "body must be {\"format\", \"mapping_iri\", \"data_b64\"} with string values"
      }
    })
  end

  defp run_pipeline(conn, format, mapping_iri, data_b64) do
    with {:ok, sql_text} <- decode_data(data_b64),
         {:ok, tables} <- SqlIngest.parse_dump(sql_text),
         # GLD-6: the SHACL gate rides the DATA itself (per-row, over the
         # SQLD-5 auto-shapes) — refusal precedes any projection.
         :ok <- Smalt.GraphLaw.SqlRowGate.check(sql_text, tables) do
      respond_projected(conn, format, mapping_iri, tables)
    else
      {:error, {:injection_token, name}} ->
        andon_refusal(
          conn,
          mapping_iri,
          "sql.injection_token",
          "COPY target \"#{name}\" carries SQL metacharacters",
          "table name \"#{name}\" failed the identifier guard; " <>
            "rename the table to ^[a-zA-Z_][a-zA-Z0-9_]*$ (optionally schema-qualified) " <>
            "and re-POST",
          {:injection_token, mapping_iri, name}
        )

      {:error, :unterminated_copy_block} ->
        andon_refusal(
          conn,
          mapping_iri,
          "sql.unterminated_copy_block",
          "a COPY ... FROM stdin block has no \\. terminator",
          "terminate every COPY block with a \\. line and re-POST",
          {:unterminated_copy_block, mapping_iri}
        )

      {:refusal, refusal} ->
        andon_refusal(
          conn,
          mapping_iri,
          refusal.rule_id,
          refusal.diagnostic,
          refusal.repair_hint,
          refusal.digest_term
        )

      {:error, :not_base64} ->
        send_json(conn, 400, %{
          "error" => %{
            "code" => "InvalidDataEncoding",
            "message" => "data_b64 is not valid base64"
          }
        })
    end
  end

  defp decode_data(data_b64) do
    case Base.decode64(data_b64) do
      {:ok, text} -> {:ok, text}
      :error -> {:error, :not_base64}
    end
  end

  # -- OCEL projection ---------------------------------------------------------

  # One sql_table object + one SqlTableIngested event per ingested table, plus
  # one mapping object; every relationship points at an emitted object, so the
  # envelope satisfies Smalt.Ocel.validate_envelope/2 by construction.
  defp project(mapping_iri, tables) do
    ts = DateTime.utc_now() |> DateTime.to_iso8601()

    mapping_object = %{
      "id" => mapping_iri,
      "type" => "sql_mapping",
      "attributes" => %{"iri" => mapping_iri, "recordedAt" => ts}
    }

    {events, table_objects} =
      Enum.reduce(tables, [], fn {name, %{columns: columns, rows: rows}}, acc ->
        object_id = "urn:smalt:sql:#{mapping_iri}:#{name}"

        object = %{
          "id" => object_id,
          "type" => "sql_table",
          "attributes" => %{
            "name" => name,
            "columns" => columns,
            "rowCount" => length(rows),
            "mappingIri" => mapping_iri
          }
        }

        event = %{
          "id" => "evt-sql-ingest-#{object_id}-#{System.unique_integer([:positive])}",
          "type" => "SqlTableIngested",
          "time" => ts,
          "attributes" => %{"tableName" => name, "rowCount" => length(rows)},
          "relationships" => [
            %{"objectId" => mapping_iri, "qualifier" => "conformsTo"},
            %{"objectId" => object_id, "qualifier" => "derivedFrom"}
          ]
        }

        [{event, object} | acc]
      end)
      |> Enum.unzip()

    objects = [mapping_object | Enum.reverse(table_objects)]
    {Enum.reverse(events), objects}
  end

  defp respond_projected(conn, format, mapping_iri, tables) do
    {events, objects} = project(mapping_iri, tables)

    # Never answer 201 with a structurally-dangling projection.
    :ok = Ocel.validate_envelope(events, objects)

    send_json(conn, 201, %{
      "status" => "ingested",
      "format" => format,
      "mappingIri" => mapping_iri,
      "tables" =>
        Enum.map(objects -- [hd(objects)], fn obj ->
          %{
            "name" => obj["attributes"]["name"],
            "columns" => obj["attributes"]["columns"],
            "rowCount" => obj["attributes"]["rowCount"]
          }
        end),
      "ocel" => %{"eventCount" => length(events), "objectCount" => length(objects)}
    })
  end

  # -- andon refusal (GL-8 wire face) ------------------------------------------

  defp andon_refusal(conn, _mapping_iri, rule_id, diagnostic, repair_hint, digest_term) do
    receipt = %{
      rule_id: rule_id,
      diagnostic: diagnostic,
      agent_message: "SQL ingestion refused by law #{rule_id}: #{diagnostic}",
      repair_hint: repair_hint,
      context_digest: andon_digest(digest_term),
      session: to_string(node())
    }

    case AndonWire.http_envelope(receipt) do
      %{status: status, headers: headers, content_type: ct, body: body} ->
        conn
        |> reduce_headers(headers)
        |> put_resp_header("content-type", ct)
        |> send_resp(status, body)

      {:error, :unwirable_shape} ->
        # Unreachable for receipts this module constructs; fail closed loudly
        # rather than emitting a non-andon shape the consumer would trust.
        send_json(conn, 500, %{
          "error" => %{"code" => "AndonWireShapeError", "message" => "internal refusal envelope"}
        })
    end
  end

  defp andon_digest(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term))
    |> Base.encode16(case: :lower)
  end

  defp reduce_headers(conn, headers) do
    Enum.reduce(headers, conn, fn {k, v}, c -> put_resp_header(c, k, v) end)
  end
end

