defmodule Smalt.Telemetry.AffidavitOcel do
  @moduledoc """
  Emits the `affidavit.seal` OCEL event (registry-gated, fail-safe) through
  `Smalt.Telemetry.OcelNdjson.append/3` into the NDJSON sink.

  ## Matter-isolation law

  Object ids only: the subject SHA-256 and the engine identity hash.
  NEVER receipt payloads, sealed bytes, or secret material.

  ## Fail-safe law

  A sealing caller must never fail because its telemetry failed: a failed
  append is logged and dropped, never raised into the caller.
  """

  require Logger

  alias Smalt.Telemetry.OcelNdjson

  @doc """
  Emits one `affidavit.seal` event for a completed admission-and-seal.

  `attrs` carries `:subject_sha` (hex SHA-256 of the canonical subject,
  ids only), `:verdict` ("admitted" | "refused"), and `:engine_hash`
  (engine identity hash string). Emits a `document` object keyed by the
  subject SHA. Unknown/extra keys are ignored; missing keys are emitted
  as-is (the registry gate refuses only off-vocabulary event types).
  """
  @spec seal(keyword()) :: {:ok, String.t()} | {:ok, :dropped} | {:error, term()}
  def seal(attrs) when is_list(attrs) do
    subject_sha = attrs |> Keyword.get(:subject_sha, "") |> to_string()
    verdict = attrs |> Keyword.get(:verdict, "unknown") |> to_string()
    engine_hash = attrs |> Keyword.get(:engine_hash, "") |> to_string()

    event = %{
      "id" => "ev-affidavit-seal-#{System.unique_integer([:positive])}",
      "type" => "affidavit.seal",
      "time" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "attributes" => %{
        "subject_sha" => subject_sha,
        "verdict" => verdict,
        "engine_hash" => engine_hash
      }
    }

    objects = [
      %{"id" => "document/affidavit/#{subject_sha}", "type" => "document", "attributes" => %{}}
    ]

    emit(event, objects)
  end

  # -- internals -------------------------------------------------------------

  defp emit(event, objects) do
    relationships = Enum.map(objects, &%{"objectId" => &1["id"], "qualifier" => &1["type"]})
    event = Map.put(event, "relationships", relationships)

    try do
      case OcelNdjson.append(event, objects) do
        {:ok, _} = ok ->
          # covers {:ok, :dropped} too (registry gate); pass through unchanged
          ok

        {:error, reason} ->
          Logger.warning(
            "Smalt.Telemetry.AffidavitOcel: append failed, dropping: #{inspect(reason)}"
          )

          {:error, reason}
      end
    rescue
      e ->
        Logger.warning(
          "Smalt.Telemetry.AffidavitOcel: emission failed: #{inspect(e.__struct__)}"
        )

        {:error, {:emission_failed, Exception.message(e)}}
    end
  end
end

defmodule Smalt.Telemetry.CourtOcel do
  @moduledoc """
  Emits the `doctor.receipt` and `court.run` OCEL events (closed vocabulary
  rows that previously had no emitter) through the registry gate
  (`Smalt.Ocel.EventRegistry` via `Smalt.Telemetry.OcelNdjson.append/3`)
  and the NDJSON sink.

  ## Matter-isolation law

  Object ids only: the enclave/receipt-path identifiers and the receipt
  file path. NEVER receipt payloads (check bodies, log contents).

  ## Fail-safe law

  A doctor run or court runner must never fail because its telemetry
  failed: every emission is wrapped — a failed append is logged and
  dropped, never raised into the caller.
  """

  require Logger

  alias Smalt.Telemetry.OcelNdjson

  @doc """
  Emits one `doctor.receipt` event for a completed doctor run.

  `receipt` is the full doctor receipt map (needs `"status"` and
  `"checks"`); `receipt_path` the path the JSON receipt was written to
  (or the empty string when stdout-only). Objects: the `enclave`
  diagnostic identity and a `document` object keyed by the receipt path.
  Attributes: aggregate `status` plus the per-check verdict summary
  (`code => status`, ids only — never check bodies).
  """
  @spec doctor_receipt(map(), String.t()) ::
          {:ok, String.t()} | {:ok, :dropped} | {:error, term()}
  def doctor_receipt(receipt, receipt_path) when is_map(receipt) and is_binary(receipt_path) do
    checks = Map.get(receipt, "checks", [])

    summary =
      checks
      |> Enum.flat_map(fn
        %{"code" => code, "status" => st} when is_binary(code) -> [{code, st}]
        _ -> []
      end)
      |> Map.new()

    event = %{
      "id" => "ev-doctor-receipt-#{System.unique_integer([:positive])}",
      "type" => "doctor.receipt",
      "time" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "attributes" => %{
        "status" => Map.get(receipt, "status"),
        "checks" => summary
      }
    }

    objects = [
      %{"id" => "enclave/doctor", "type" => "enclave", "attributes" => %{}},
      %{"id" => receipt_path_document_id(receipt_path), "type" => "document", "attributes" => %{}}
    ]

    emit(event, objects)
  end

  @doc """
  Emits one `court.run` event for a court run.

  `attrs` carries `:run` (run number), `:verdict` ("green" |
  "not-green"), and `:stages` (list or comma string of stage names).
  `receipt_path` is the court log/receipt path (document object).
  Attributes: stages, verdicts (verdict), run number.
  """
  @spec court_run(keyword(), String.t()) :: {:ok, String.t()} | {:ok, :dropped} | {:error, term()}
  def court_run(attrs, receipt_path) when is_list(attrs) and is_binary(receipt_path) do
    run = Keyword.get(attrs, :run, 0)
    verdict = Keyword.get(attrs, :verdict, "unknown")
    stages = attrs |> Keyword.get(:stages, []) |> stages_list()

    event = %{
      "id" => "ev-court-run-#{System.unique_integer([:positive])}",
      "type" => "court.run",
      "time" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "attributes" => %{
        "stages" => stages,
        "verdicts" => %{"court" => to_string(verdict)},
        "run" => run
      }
    }

    objects = [
      %{"id" => receipt_path_document_id(receipt_path), "type" => "document", "attributes" => %{}}
    ]

    emit(event, objects)
  end

  # -- internals -------------------------------------------------------------

  defp emit(event, objects) do
    relationships = Enum.map(objects, &%{"objectId" => &1["id"], "qualifier" => &1["type"]})
    event = Map.put(event, "relationships", relationships)

    try do
      case OcelNdjson.append(event, objects) do
        {:ok, _} = ok ->
          # covers {:ok, :dropped} too (registry gate); pass through unchanged
          ok

        {:error, reason} ->
          Logger.warning(
            "Smalt.Telemetry.CourtOcel: append failed, dropping " <>
              "(type=#{event["type"]} id=#{event["id"]} reason_class=#{inspect(Smalt.SafeLog.reason_class(reason))})"
          )

          {:error, reason}
      end
    rescue
      e ->
        Logger.warning(
          "Smalt.Telemetry.CourtOcel: emission failed " <>
            "(type=#{event["type"]} id=#{event["id"]} class=#{inspect(e.__struct__)})"
        )

        {:error, {:emission_failed, Exception.message(e)}}
    end
  end

  defp receipt_path_document_id(""), do: "document/receipt/stdout"
  defp receipt_path_document_id(path), do: "document/#{path}"

  defp stages_list(stages) when is_list(stages), do: for(s <- stages, is_binary(s), do: s)
  defp stages_list(stages) when is_binary(stages), do: String.split(stages, ",", trim: true)
  defp stages_list(_), do: []
end

defmodule Smalt.Telemetry.EnclaveOcel do
  @moduledoc """
  Emits `enclave.lifecycle.stage` OCEL 2.0 events from
  `Smalt.Enclave.Lifecycle.run/2` stage completions through the closed
  registry gate (`Smalt.Ocel.EventRegistry`) and the NDJSON sink
  (`Smalt.Telemetry.OcelNdjson.append/3`).

  ## Matter-isolation law

  Object ids only: the enclave id, the fixture basename, resource ARM ids
  from the engine outcomes. NEVER fixture contents or resource bodies.

  ## Fail-safe law

  A lifecycle run must never fail because its telemetry failed: every
  emission is wrapped — a failed append is logged and dropped.
  """

  require Logger

  alias Smalt.Telemetry.OcelNdjson

  @type ctx :: %{
          required(:enclave_id) => String.t(),
          required(:fixture_id) => String.t(),
          required(:resource_ids) => [String.t()]
        }

  @doc """
  Emits one `enclave.lifecycle.stage` event for a completed stage.

  `stage` is the lifecycle atom (e.g. `:apply`); `ms` the stage's
  elapsed milliseconds; `verdict` `"ok"` or `"failed"`; `ctx` carries the
  enclave/fixture identity and (after `:apply`) the resource ids the
  stage touched. Objects: `enclave`, `fixture`, and one `resource` object
  per resource id; relationships link the event to each.
  """
  @spec stage(atom(), non_neg_integer(), String.t(), ctx()) ::
          {:ok, String.t()} | {:ok, :dropped} | {:error, term()}
  def stage(stage, ms, verdict, ctx)
      when is_atom(stage) and is_integer(ms) and is_binary(verdict) do
    event = %{
      "id" => "ev-enclave-#{stage}-#{System.unique_integer([:positive])}",
      "type" => "enclave.lifecycle.stage",
      "time" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "attributes" => %{"stage" => to_string(stage), "duration_ms" => ms, "verdict" => verdict}
    }

    objects = objects_for(ctx)
    relationships = Enum.map(objects, &%{"objectId" => &1["id"], "qualifier" => &1["type"]})

    event = Map.put(event, "relationships", relationships)

    try do
      case OcelNdjson.append(event, objects) do
        {:ok, _} = ok ->
          # covers {:ok, :dropped} too (registry gate); pass through unchanged
          ok

        {:error, reason} ->
          Logger.warning(
            "Smalt.Telemetry.EnclaveOcel: append failed, dropping: #{inspect(reason)}"
          )

          {:error, reason}
      end
    rescue
      e ->
        Logger.warning("Smalt.Telemetry.EnclaveOcel: emission failed: #{inspect(e.__struct__)}")
        {:error, {:emission_failed, Exception.message(e)}}
    end
  end

  @doc "Builds the telemetry ctx for a lifecycle run over `fixture_path`."
  @spec ctx(String.t() | Path.t(), keyword()) :: ctx()
  def ctx(fixture_path, opts \\ []) do
    fixture_id = fixture_path |> Path.basename() |> to_string()

    %{
      enclave_id: Keyword.get(opts, :enclave_id, "enclave/#{Path.basename(fixture_id, ".tf")}"),
      fixture_id: fixture_id,
      resource_ids: []
    }
  end

  @doc """
  Records the applied resource ids (engine outcome `:id`s) into `ctx` so
  post-apply stages carry resource relationships.
  """
  @spec put_resource_ids(ctx(), [map()]) :: ctx()
  def put_resource_ids(%{resource_ids: _} = ctx, outcomes) when is_list(outcomes) do
    %{ctx | resource_ids: for(%{id: id} <- outcomes, is_binary(id), do: id)}
  end

  defp objects_for(ctx) when is_map(ctx) do
    eid = ctx[:enclave_id] || ctx[:run_id] || "enclave/unknown"
    fid = ctx[:fixture_id] || ctx[:fixture] || "fixture/unknown"

    rids =
      case Map.get(ctx, :resource_ids, []) do
        ids when is_list(ids) -> for id <- ids, is_binary(id), do: id
        %{} = m -> for {_k, v} <- m, is_binary(v), do: v
        _ -> []
      end

    [%{"id" => to_string(eid), "type" => "enclave", "attributes" => %{}}] ++
      [%{"id" => to_string(fid), "type" => "fixture", "attributes" => %{}}] ++
      for rid <- rids, do: %{"id" => rid, "type" => "resource", "attributes" => %{}}
  end
end
