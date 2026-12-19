defmodule Smalt.GCP.CloudRun do
  @moduledoc """
  Cloud Run Admin v2 plane engine (GS6). Wire-free: a router maps
  `/v2/projects/{p}/locations/{l}/services[...]` onto these functions.

  Rows live in `:smalt_resources` under keys prefixed `gcp:run:`. Mutations
  (create/replace/delete) return a done `operations/{id}` LRO (simulated:
  completes synchronously; NO container execution). Each template change
  mints a new immutable revision `{service}-{NNNNN}-{suffix}`.

  Typed divergences: ingress defaults to INGRESS_TRAFFIC_ALL; URIs are
  `https://{svc}-{project}.{region}.run.smalt.local`; IAM policy is stored
  per service with `roles/run.invoker` bindings, no condition evaluation.
  """

  alias Smalt.Store

  @table :smalt_resources
  @ingress ~w(INGRESS_TRAFFIC_ALL INGRESS_TRAFFIC_INTERNAL_ONLY
              INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER)

  def valid_ingress, do: @ingress

  defp skey(p, l, s), do: "gcp:run:svc:#{p}/#{l}/#{s}"
  defp rkey(p, l, s, r), do: "gcp:run:rev:#{p}/#{l}/#{s}/#{r}"
  defp okey(id), do: "gcp:run:op:#{id}"
  defp name(p, l, s), do: "projects/#{p}/locations/#{l}/services/#{s}"

  @spec create_service(String.t(), String.t(), String.t(), map) ::
          {:ok, map} | {:error, {integer, String.t(), String.t()}}
  def create_service(project, loc, service_id, body) do
    cond do
      not Regex.match?(~r/^[a-z]([a-z0-9-]{0,47}[a-z0-9])?$/, service_id) ->
        {:error, {400, "INVALID_ARGUMENT", "invalid serviceId"}}

      match?({:ok, _}, Store.get(@table, skey(project, loc, service_id))) ->
        {:error, {409, "ALREADY_EXISTS", "service #{service_id} already exists"}}

      true ->
        ingress = Map.get(body, "ingress") || "INGRESS_TRAFFIC_ALL"

        with :ok <- validate_ingress(ingress),
             :ok <- validate_template(Map.get(body, "template")) do
          svc = build(project, loc, service_id, body, ingress, 1, nil)
          Store.put(@table, skey(project, loc, service_id), svc)
          {:ok, op(name(project, loc, service_id), svc)}
        end
    end
  end

  def get_service(project, loc, service_id) do
    case Store.get(@table, skey(project, loc, service_id)) do
      {:ok, svc} -> {:ok, svc}
      :error -> {:error, {404, "NOT_FOUND", "service #{service_id} not found"}}
    end
  end

  def list_services(project, loc) do
    Store.list_prefix(@table, "gcp:run:svc:#{project}/#{loc}/")
  end

  @doc "Replace (PUT/PATCH semantics of UpdateService); template change => new revision."
  def replace_service(project, loc, service_id, body) do
    with {:ok, old} <- get_service(project, loc, service_id) do
      ingress = Map.get(body, "ingress") || old["ingress"]

      with :ok <- validate_ingress(ingress),
           :ok <- validate_template(Map.get(body, "template")) do
        gen = old["generation"] + 1
        incoming_template = Map.get(body, "template")
        changed = not is_nil(incoming_template) and incoming_template != old["template"]
        seq = if changed, do: old["_revSeq"] + 1, else: old["_revSeq"]
        svc = build(project, loc, service_id, Map.put(body, "iam", old["_iam"]), ingress, seq, old)
        svc = %{svc | "generation" => gen, "observedGeneration" => gen, "createTime" => old["createTime"]}
        Store.put(@table, skey(project, loc, service_id), svc)
        {:ok, op(name(project, loc, service_id), svc)}
      end
    end
  end

  def delete_service(project, loc, service_id) do
    with {:ok, svc} <- get_service(project, loc, service_id) do
      Store.delete(@table, skey(project, loc, service_id))

      for r <- list_revisions(project, loc, service_id) do
        Store.delete(@table, rkey(project, loc, service_id, r["name"] |> Path.basename()))
      end

      {:ok, op(name(project, loc, service_id), Map.put(svc, "deleteTime", now()))}
    end
  end

  def list_revisions(project, loc, service_id),
    do: Store.list_prefix(@table, "gcp:run:rev:#{project}/#{loc}/#{service_id}/")

  def get_revision(project, loc, service_id, rev) do
    case Store.get(@table, rkey(project, loc, service_id, rev)) do
      {:ok, r} -> {:ok, r}
      :error -> {:error, {404, "NOT_FOUND", "revision #{rev} not found"}}
    end
  end

  def get_operation(id) do
    case Store.get(@table, okey(id)) do
      {:ok, o} -> {:ok, o}
      :error -> {:error, {404, "NOT_FOUND", "operation #{id} not found"}}
    end
  end

  # --- invoker IAM -----------------------------------------------------------

  def get_iam_policy(project, loc, service_id) do
    with {:ok, svc} <- get_service(project, loc, service_id) do
      {:ok, svc["_iam"]}
    end
  end

  def set_iam_policy(project, loc, service_id, %{"bindings" => bindings})
      when is_list(bindings) do
    with {:ok, svc} <- get_service(project, loc, service_id) do
      pol = %{"version" => 1, "etag" => etag(bindings), "bindings" => bindings}
      Store.put(@table, skey(project, loc, service_id), %{svc | "_iam" => pol})
      {:ok, pol}
    end
  end

  def set_iam_policy(_, _, _, _), do: {:error, {400, "INVALID_ARGUMENT", "policy.bindings required"}}

  @doc "Invoker check: allUsers or exact member holding roles/run.invoker (or run.admin)."
  def invoker?(project, loc, service_id, member) do
    case get_iam_policy(project, loc, service_id) do
      {:ok, %{"bindings" => bs}} ->
        Enum.any?(bs, fn b ->
          b["role"] in ["roles/run.invoker", "roles/run.admin"] and
            (member in b["members"] or "allUsers" in b["members"])
        end)

      _ ->
        false
    end
  end

  # --- internals -------------------------------------------------------------

  defp validate_ingress(ingress) when ingress in @ingress, do: :ok
  defp validate_ingress(ingress), do: {:error, {400, "INVALID_ARGUMENT", "invalid ingress #{ingress}"}}

  defp validate_template(nil), do: :ok

  defp validate_template(%{"containers" => containers}) when is_list(containers) do
    loopback_names =
      containers
      |> Enum.filter(fn c ->
        c["name"] == "wireproxy" or String.contains?(to_string(c["image"]), "wireproxy")
      end)
      |> MapSet.new(&(&1["name"] || "wireproxy"))

    Enum.reduce_while(containers, :ok, fn c, :ok ->
      cname = c["name"] || ""
      envs = c["env"] || []
      deps = MapSet.new(c["dependsOn"] || c["depends_on"] || [])
      has_probe = not is_nil(c["startupProbe"] || c["startup_probe"])

      cond do
        Enum.any?(envs, &(&1["name"] == "PORT")) ->
          {:halt, {:error, {400, "INVALID_ARGUMENT", "reserved environment variable PORT cannot be set in container #{cname}"}}}

        MapSet.member?(loopback_names, cname) and has_probe ->
          {:halt, {:error, {400, "INVALID_ARGUMENT", "loopback sidecar #{cname} cannot use startup_probe (probes pod IP)"}}}

        not MapSet.disjoint?(deps, loopback_names) ->
          {:halt, {:error, {400, "INVALID_ARGUMENT", "container #{cname} depends_on loopback sidecar without pod-IP probe"}}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  defp validate_template(_), do: :ok

  defp build(project, loc, sid, body, ingress, seq, old) do
    template =
      Map.get(body, "template") ||
        (old && old["template"]) ||
        %{"containers" => [%{"image" => "scratch"}]}

    rev = "#{sid}-#{String.pad_leading(Integer.to_string(seq), 5, "0")}-#{suffix(template)}"
    svc_name = name(project, loc, sid)
    rev_name = svc_name <> "/revisions/" <> rev

    unless match?({:ok, _}, Store.get(@table, rkey(project, loc, sid, rev))) do
      Store.put(@table, rkey(project, loc, sid, rev), %{
        "name" => rev_name,
        "service" => svc_name,
        "containers" => template["containers"],
        "createTime" => now(),
        "conditions" => [%{"type" => "Ready", "state" => "CONDITION_SUCCEEDED"}]
      })
    end

    iam = Map.get(body, "iam", %{"version" => 1, "etag" => etag([]), "bindings" => []})
    uri = "https://#{sid}-#{project}.#{loc}.run.smalt.local"
    cond_ready = [%{"type" => "Ready", "state" => "CONDITION_SUCCEEDED"}]

    traffic =
      Map.get(body, "traffic") ||
        (old && old["traffic"]) ||
        [%{"type" => "TRAFFIC_TARGET_ALLOCATION_TYPE_LATEST", "percent" => 100}]

    traffic_statuses = [
      %{
        "type" => "TRAFFIC_TARGET_ALLOCATION_TYPE_LATEST",
        "percent" => 100,
        "revision" => rev_name,
        "uri" => uri
      }
    ]

    base = %{
      "name" => svc_name,
      "uid" => uuid(project <> loc <> sid),
      "generation" => 1,
      "observedGeneration" => 1,
      "createTime" => (old && old["createTime"]) || now(),
      "updateTime" => now(),
      "ingress" => ingress,
      "template" => template,
      "traffic" => traffic,
      "trafficStatuses" => traffic_statuses,
      "latestReadyRevision" => rev_name,
      "latestCreatedRevision" => rev_name,
      "uri" => uri,
      "urls" => [uri],
      "reconciling" => false,
      "etag" => etag({svc_name, seq, template, ingress}),
      "conditions" => cond_ready,
      "terminalCondition" => hd(cond_ready),
      "_revSeq" => seq,
      "_iam" => iam
    }

    Enum.reduce(~w(description labels annotations launchStage client clientVersion), base, fn k, acc ->
      case Map.get(body, k) || (old && old[k]) do
        nil -> acc
        v -> Map.put(acc, k, v)
      end
    end)
  end

  defp op(resource_name, svc) do
    id = "op-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
    parts = String.split(resource_name, "/")
    opname = "projects/#{Enum.at(parts, 1)}/locations/#{Enum.at(parts, 3)}/operations/#{id}"

    o = %{
      "name" => opname,
      "done" => true,
      "metadata" => %{"@type" => "type.googleapis.com/google.cloud.run.v2.Service", "name" => resource_name},
      "response" =>
        svc
        |> Map.reject(fn {k, _} -> String.starts_with?(k, "_") end)
        |> Map.put("@type", "type.googleapis.com/google.cloud.run.v2.Service")
    }

    Store.put(@table, okey(id), o)
    o
  end

  defp suffix(t),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(t)) |> Base.encode16(case: :lower) |> binary_part(0, 3)

  defp etag(b), do: :crypto.hash(:sha256, :erlang.term_to_binary(b)) |> Base.url_encode64(padding: false) |> binary_part(0, 12)

  defp uuid(s) do
    <<a::32, b::16, c::16, d::16, e::48, _::binary>> = :crypto.hash(:sha256, s)
    :io_lib.format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b", [a, b, c, d, e]) |> IO.iodata_to_binary()
  end

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()
end

defmodule Smalt.GCP.Logging do
  @moduledoc """
  Cloud Logging v2 plane engine (GS6): `entries:write` / `entries:list`.
  Wire-free. Rows in `:smalt_resources` keyed
  `gcp:log:{project}/{ts_ns zero-padded}/{insertId}` (ordered => deterministic list).

  Filter subset (typed divergence, anything else => 400 INVALID_ARGUMENT):
  clauses joined by AND of `severity>=X`, `severity=X`, `logName="..."`,
  `resource.type="..."`, `textPayload:"substr"`. orderBy `timestamp asc|desc`.
  """

  alias Smalt.Store

  @table :smalt_resources
  @sev ~w(DEFAULT DEBUG INFO NOTICE WARNING ERROR CRITICAL ALERT EMERGENCY)

  def write_entries(%{"entries" => entries} = req) when is_list(entries) do
    base = Map.take(req, ["logName", "resource", "labels"])

    rows =
      Enum.map(entries, fn e ->
        e = Map.merge(base, e)
        project = project_of(e["logName"])
        sev = Map.get(e, "severity", "DEFAULT")

        cond do
          is_nil(project) -> {:error, "logName must be projects/{p}/logs/{id}"}
          sev not in @sev -> {:error, "invalid severity #{sev}"}
          true -> {:ok, project, normalize(e, sev)}
        end
      end)

    case Enum.find(rows, &match?({:error, _}, &1)) do
      {:error, m} ->
        {:error, {400, "INVALID_ARGUMENT", m}}

      nil ->
        Enum.each(rows, fn {:ok, p, e} ->
          Store.put(@table, "gcp:log:#{p}/#{pad(e["_ns"])}/#{e["insertId"]}", e)
        end)

        {:ok, %{}}
    end
  end

  def write_entries(_), do: {:error, {400, "INVALID_ARGUMENT", "entries required"}}

  def list_entries(%{"resourceNames" => names} = req) when is_list(names) do
    with {:ok, preds} <- parse_filter(Map.get(req, "filter") || "") do
      rows =
        names
        |> Enum.map(&String.replace_prefix(&1, "projects/", ""))
        |> Enum.flat_map(&Store.list_prefix(@table, "gcp:log:#{&1}/"))
        |> Enum.filter(fn e -> Enum.all?(preds, & &1.(e)) end)

      rows = if desc?(req), do: Enum.reverse(rows), else: rows

      size =
        case Map.get(req, "pageSize") do
          n when is_integer(n) and n > 0 -> n
          _ -> 1000
        end

      out = rows |> Enum.take(size) |> Enum.map(&Map.delete(&1, "_ns"))
      {:ok, %{"entries" => out}}
    end
  end

  def list_entries(_), do: {:error, {400, "INVALID_ARGUMENT", "resourceNames required"}}

  defp desc?(%{"orderBy" => o}) when is_binary(o), do: String.downcase(o) =~ "desc"
  defp desc?(_), do: false

  defp normalize(e, sev) do
    ns = System.os_time(:nanosecond)
    id = e["insertId"] || "i" <> String.pad_leading(Integer.to_string(System.unique_integer([:positive, :monotonic])), 20, "0")

    e
    |> Map.put("severity", sev)
    |> Map.put("insertId", id)
    |> Map.put_new("timestamp", DateTime.utc_now() |> DateTime.to_iso8601())
    |> Map.put("receiveTimestamp", DateTime.utc_now() |> DateTime.to_iso8601())
    |> Map.put("_ns", ns)
  end

  defp project_of("projects/" <> rest) do
    case String.split(rest, "/logs/", parts: 2) do
      [p, l] when p != "" and l != "" -> p
      _ -> nil
    end
  end

  defp project_of(_), do: nil

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(20, "0")

  defp parse_filter(f) do
    f
    |> String.split(~r/\s+AND\s+/, trim: true)
    |> Enum.reduce_while({:ok, []}, fn c, {:ok, acc} ->
      case clause(String.trim(c)) do
        {:ok, p} -> {:cont, {:ok, [p | acc]}}
        :error -> {:halt, {:error, {400, "INVALID_ARGUMENT", "unsupported filter clause: #{c}"}}}
      end
    end)
  end

  defp clause(""), do: {:ok, fn _ -> true end}

  defp clause(c) do
    cond do
      m = Regex.run(~r/^severity\s*>=\s*(\w+)$/, c) ->
        sev_clause(m, fn a, b -> a >= b end)

      m = Regex.run(~r/^severity\s*=\s*(\w+)$/, c) ->
        sev_clause(m, fn a, b -> a == b end)

      m = Regex.run(~r/^logName\s*=\s*"([^"]*)"$/, c) ->
        {:ok, fn e -> e["logName"] == Enum.at(m, 1) end}

      m = Regex.run(~r/^resource\.type\s*=\s*"([^"]*)"$/, c) ->
        {:ok, fn e -> get_in(e, ["resource", "type"]) == Enum.at(m, 1) end}

      m = Regex.run(~r/^textPayload\s*:\s*"([^"]*)"$/, c) ->
        {:ok, fn e -> String.contains?(to_string(e["textPayload"]), Enum.at(m, 1)) end}

      true ->
        :error
    end
  end

  defp sev_clause([_, s], cmp) do
    case Enum.find_index(@sev, &(&1 == s)) do
      nil -> :error
      i -> {:ok, fn e -> cmp.(Enum.find_index(@sev, &(&1 == e["severity"])), i) end}
    end
  end
end

defmodule Smalt.GCP.RunLoggingRouter do
  @moduledoc """
  Wire seam for Cloud Run Admin v2 + Cloud Logging v2 (lane SW4).
  `route/1` takes a `Plug.Conn`, answers it and returns the halted conn when
  the path belongs to this face, else returns `nil` so the host dispatcher
  falls through. Reads the JSON body itself (run before any body parser).

  Run: `/v2/projects/{p}/locations/{l}/services[/{s}[/revisions[/{r}]]]`,
  `services/{s}:getIamPolicy|:setIamPolicy`, `operations/{id}`.
  Logging: `/v2/entries:write`, `/v2/entries:list`,
  `/v2/projects/{p}/sinks[/{id}]` (sinks stored as plain rows, no export).
  """

  import Plug.Conn

  alias Smalt.GCP.{CloudRun, Logging}
  alias Smalt.Store

  @table :smalt_resources

  def route(%Plug.Conn{path_info: ["v2", "projects", p, "locations", l | rest]} = conn),
    do: run(conn, conn.method, p, l, rest)

  def route(%Plug.Conn{path_info: ["v2", "entries:" <> verb]} = conn) when verb in ["write", "list"],
    do: entries(conn, conn.method, verb)

  def route(%Plug.Conn{path_info: ["v2", "projects", p, "sinks" | rest]} = conn),
    do: sinks(conn, conn.method, p, rest)

  def route(_), do: nil

  # ---- Cloud Run
  defp run(conn, "POST", p, l, ["services"]) do
    conn = fetch_query_params(conn)
    sid = conn.query_params["serviceId"] || ""
    with_body(conn, &CloudRun.create_service(p, l, sid, &1))
  end

  defp run(conn, "GET", p, l, ["services"]) do
    svcs = CloudRun.list_services(p, l) |> Enum.map(&public/1)
    reply(conn, {:ok, %{"services" => svcs}})
  end

  defp run(conn, "GET", p, l, ["services", s]) do
    reply(conn, with({:ok, svc} <- CloudRun.get_service(p, l, s), do: {:ok, public(svc)}))
  end

  defp run(conn, m, p, l, ["services", s]) when m in ["PATCH", "PUT"],
    do: with_body(conn, &CloudRun.replace_service(p, l, s, &1))

  defp run(conn, "DELETE", p, l, ["services", s]), do: reply(conn, CloudRun.delete_service(p, l, s))

  defp run(conn, "GET", p, l, ["services", s, "revisions"]),
    do: reply(conn, {:ok, %{"revisions" => CloudRun.list_revisions(p, l, s)}})

  defp run(conn, "GET", p, l, ["services", s, "revisions", r]),
    do: reply(conn, CloudRun.get_revision(p, l, s, r))

  defp run(conn, "GET", _p, _l, ["operations", id]), do: reply(conn, CloudRun.get_operation(id))

  defp run(conn, "POST", p, l, ["services", seg]) do
    case String.split(seg, ":", parts: 2) do
      [s, "getIamPolicy"] -> reply(conn, CloudRun.get_iam_policy(p, l, s))
      [s, "setIamPolicy"] -> with_body(conn, &CloudRun.set_iam_policy(p, l, s, &1["policy"] || %{}))
      _ -> nil
    end
  end

  defp run(_conn, _m, _p, _l, _rest), do: nil

  defp public(svc), do: Map.reject(svc, fn {k, _} -> String.starts_with?(k, "_") end)

  # ---- Logging entries
  defp entries(conn, "POST", "write"), do: with_body(conn, &Logging.write_entries/1)
  defp entries(conn, "POST", "list"), do: with_body(conn, &Logging.list_entries/1)
  defp entries(_conn, _m, _v), do: nil

  # ---- Logging sinks
  defp sinks(conn, "GET", p, []) do
    reply(conn, {:ok, %{"sinks" => Store.list_prefix(@table, "gcp:logsink:#{p}/")}})
  end

  defp sinks(conn, "POST", p, []) do
    with_body(conn, fn body ->
      id = body["name"]

      cond do
        not is_binary(id) or id == "" ->
          {:error, {400, "INVALID_ARGUMENT", "sink name required"}}

        match?({:ok, _}, Store.get(@table, skey(p, id))) ->
          {:error, {409, "ALREADY_EXISTS", "sink #{id} already exists"}}

        true ->
          sink = Map.put(body, "name", id) |> Map.put_new("destination", "") |> Map.put("writerIdentity", "serviceAccount:smalt-log@#{p}.iam.gserviceaccount.com")
          Store.put(@table, skey(p, id), sink)
          {:ok, sink}
      end
    end)
  end

  defp sinks(conn, "GET", p, [id]), do: reply(conn, fetch_sink(p, id))

  defp sinks(conn, m, p, [id]) when m in ["PUT", "PATCH"] do
    with_body(conn, fn body ->
      with {:ok, old} <- fetch_sink(p, id) do
        sink = old |> Map.merge(body) |> Map.put("name", id)
        Store.put(@table, skey(p, id), sink)
        {:ok, sink}
      end
    end)
  end

  defp sinks(conn, "DELETE", p, [id]) do
    case fetch_sink(p, id) do
      {:ok, _} ->
        Store.delete(@table, skey(p, id))
        reply(conn, {:ok, %{}})

      err ->
        reply(conn, err)
    end
  end

  defp sinks(_conn, _m, _p, _r), do: nil

  defp skey(p, id), do: "gcp:logsink:#{p}/#{id}"

  defp fetch_sink(p, id) do
    case Store.get(@table, skey(p, id)) do
      {:ok, s} -> {:ok, s}
      :error -> {:error, {404, "NOT_FOUND", "sink #{id} not found"}}
    end
  end

  # ---- plumbing
  @max_body 10 * 1024 * 1024

  defp with_body(conn, fun) do
    case Smalt.HTTP.CappedBody.read_json(conn, @max_body) do
      {:ok, body, conn} when is_map(body) ->
        reply(conn, fun.(body))

      {:ok, _, conn} ->
        reply(conn, {:error, {400, "INVALID_ARGUMENT", "request body is not valid JSON"}})

      {:bad_json, conn} ->
        reply(conn, {:error, {400, "INVALID_ARGUMENT", "request body is not valid JSON"}})

      {:too_large, conn} ->
        reply(conn, {:error, {413, "FAILED_PRECONDITION", "request body too large"}})

      {:error, _, conn} ->
        reply(conn, {:error, {400, "INVALID_ARGUMENT", "request body could not be read"}})
    end
  end

  defp reply(conn, {:ok, body}), do: json(conn, 200, body)

  defp reply(conn, {:error, {http, status, msg}}),
    do: json(conn, http, %{"error" => %{"code" => http, "message" => msg, "status" => status}})

  defp json(conn, code, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(code, Jason.encode!(body))
    |> halt()
  end
end
