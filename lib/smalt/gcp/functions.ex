defmodule Smalt.GCP.Functions do
  @moduledoc """
  Cloud Functions v2 + Cloud Run invocation engine (lane SM4). Wire-free.

  Closes the "no container execution" gap of `Smalt.GCP.CloudRun`: a function
  (or a Run service, via `invoke_service/5`) names an in-VM handler
  `"Elixir.Mod.fun"` (arity 1, receives a request map, returns
  `{:ok, term}` or `{:error, term}`). Rows live in `:smalt_resources` under
  `gcp:fn:`.

  Typed divergences: handlers are BEAM functions, not containers; no cold
  start, no scaling, no timeouts enforced; `call/4` is the
  `functions:call` analogue and returns `executionId` + `result`/`error`.
  """

  alias Smalt.Store

  @table :smalt_resources

  defp fkey(p, l, f), do: "gcp:fn:#{p}/#{l}/#{f}"
  defp okey(id), do: "gcp:fn:op:#{id}"
  defp name(p, l, f), do: "projects/#{p}/locations/#{l}/functions/#{f}"

  def create_function(project, loc, id, body) when is_map(body) do
    ep = extract_entry_point(body)

    cond do
      not is_binary(ep) or ep == "" ->
        {:error, {400, "INVALID_ARGUMENT", "entryPoint required"}}

      not Regex.match?(~r/^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$/, id) ->
        {:error, {400, "INVALID_ARGUMENT", "invalid functionId"}}

      match?({:ok, _}, Store.get(@table, fkey(project, loc, id))) ->
        {:error, {409, "ALREADY_EXISTS", "function #{id} already exists"}}

      true ->
        with :ok <- validate_entry_point(ep) do
          fun = build_function(project, loc, id, ep, body, nil)
          Store.put(@table, fkey(project, loc, id), fun)
          {:ok, fun}
        end
    end
  end

  def create_function(_, _, _, _),
    do: {:error, {400, "INVALID_ARGUMENT", "entryPoint required"}}

  def update_function(project, loc, id, body) when is_map(body) do
    with {:ok, old} <- get_function(project, loc, id),
         ep = extract_entry_point(body) || old["entryPoint"],
         :ok <- validate_entry_point(ep) do
      fun = build_function(project, loc, id, ep, body, old)
      Store.put(@table, fkey(project, loc, id), fun)
      {:ok, fun}
    end
  end

  def update_function(_, _, _, _),
    do: {:error, {400, "INVALID_ARGUMENT", "function body must be a JSON object"}}

  def get_function(project, loc, id) do
    case Store.get(@table, fkey(project, loc, id)) do
      {:ok, f} -> {:ok, f}
      :error -> {:error, {404, "NOT_FOUND", "function #{id} not found"}}
    end
  end

  def list_functions(project, loc), do: Store.list_prefix(@table, "gcp:fn:#{project}/#{loc}/")

  def delete_function(project, loc, id) do
    with {:ok, _} <- get_function(project, loc, id) do
      Store.delete(@table, fkey(project, loc, id))
      {:ok, %{}}
    end
  end

  def create_function_lro(project, loc, id, body) do
    with {:ok, fun} <- create_function(project, loc, id, body) do
      {:ok, op(project, loc, name(project, loc, id), "CREATE_FUNCTION", fun)}
    end
  end

  def update_function_lro(project, loc, id, body) do
    with {:ok, fun} <- update_function(project, loc, id, body) do
      {:ok, op(project, loc, name(project, loc, id), "UPDATE_FUNCTION", fun)}
    end
  end

  def delete_function_lro(project, loc, id) do
    with {:ok, _} <- delete_function(project, loc, id) do
      {:ok, op(project, loc, name(project, loc, id), "DELETE_FUNCTION", %{})}
    end
  end

  def get_operation(id) do
    case Store.get(@table, okey(id)) do
      {:ok, o} -> {:ok, o}
      :error -> {:error, {404, "NOT_FOUND", "operation #{id} not found"}}
    end
  end

  defp extract_entry_point(body) do
    Map.get(body, "entryPoint") || get_in(body, ["buildConfig", "entryPoint"])
  end

  defp build_function(project, loc, id, ep, body, old) do
    now = DateTime.to_iso8601(DateTime.utc_now())
    uri = "https://#{loc}-#{project}.cloudfunctions.smalt.local/#{id}"
    old_build = (old && old["buildConfig"]) || %{}
    old_svc = (old && old["serviceConfig"]) || %{}

    build_config =
      old_build
      |> Map.merge(Map.get(body, "buildConfig") || %{})
      |> Map.put("entryPoint", ep)

    service_config =
      %{"uri" => uri, "service" => "projects/#{project}/locations/#{loc}/services/#{id}"}
      |> Map.merge(old_svc)
      |> Map.merge(Map.get(body, "serviceConfig") || %{})

    base = %{
      "name" => name(project, loc, id),
      "state" => "ACTIVE",
      "entryPoint" => ep,
      "environment" => "GEN_2",
      "url" => uri,
      "buildConfig" => build_config,
      "serviceConfig" => service_config,
      "createTime" => (old && old["createTime"]) || now,
      "updateTime" => now
    }

    Enum.reduce(~w(description labels eventTrigger kmsKeyName), base, fn k, acc ->
      case Map.get(body, k) || (old && old[k]) do
        nil -> acc
        v -> Map.put(acc, k, v)
      end
    end)
  end

  defp op(project, loc, target, verb, response) do
    id = "op-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
    opname = "projects/#{project}/locations/#{loc}/operations/#{id}"

    resp =
      if map_size(response) == 0 do
        %{"@type" => "type.googleapis.com/google.protobuf.Empty"}
      else
        Map.put(response, "@type", "type.googleapis.com/google.cloud.functions.v2.Function")
      end

    o = %{
      "name" => opname,
      "done" => true,
      "metadata" => %{
        "@type" => "type.googleapis.com/google.cloud.functions.v2.OperationMetadata",
        "target" => target,
        "verb" => verb,
        "apiVersion" => "v2"
      },
      "response" => resp
    }

    Store.put(@table, okey(id), o)
    o
  end

  @doc "functions:call analogue. `data` is the request payload."
  def call(project, loc, id, data) do
    with {:ok, f} <- get_function(project, loc, id) do
      {:ok, run_handler(f["entryPoint"], data)}
    end
  end

  @doc "Invoke a Cloud Run service by registering a handler entry point on it."
  def invoke_service(project, loc, service, entry_point, data) do
    with {:ok, _svc} <- Smalt.GCP.CloudRun.get_service(project, loc, service) do
      {:ok, run_handler(entry_point, data)}
    end
  end

  @doc false
  def run_handler(entry_point, data) do
    exec = "exec-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)

    case resolve(entry_point) do
      {:ok, {m, f}} ->
        try do
          case apply(m, f, [data]) do
            {:ok, r} -> %{"executionId" => exec, "result" => r}
            {:error, e} -> %{"executionId" => exec, "error" => inspect(e)}
            other -> %{"executionId" => exec, "result" => other}
          end
        rescue
          e -> %{"executionId" => exec, "error" => Exception.message(e)}
        end

      :error ->
        %{"executionId" => exec, "error" => "entry point #{entry_point} not resolvable"}
    end
  end

  # Handler namespace allowlist. Only modules under `Smalt.GCP.Handlers.` or
  # the exact in-tree test handler modules below are invocable; anything else
  # (File, System, :os, ...) is refused before any atom is minted.
  @handler_namespace ["Smalt", "GCP", "Handlers"]
  @allowed_handler_prefixes [
    ["Smalt", "GCP", "FunctionsTest", "Handlers"],
    ["Smalt", "GCP", "CloudTasksTest", "Handlers"],
    ["Smalt", "GCP", "EgressRouterGcpTest", "Handlers"]
  ]
  @part_re ~r/\A[A-Za-z][A-Za-z0-9_]{0,63}\z/
  @max_module_parts 6

  defp parse_entry_point(ep) when is_binary(ep) do
    parts = String.split(ep, ".")
    {mod_parts, fun} = Enum.split(parts, -1)
    mod_parts =
      case mod_parts do
        ["Elixir" | rest] -> rest
        other -> other
      end

    if mod_parts != [] and length(mod_parts) <= @max_module_parts and
         Enum.all?(mod_parts ++ fun, &Regex.match?(@part_re, &1)) do
      {:ok, mod_parts, hd(fun)}
    else
      :error
    end
  end

  defp parse_entry_point(_), do: :error

  defp allowed_module_parts?(mod_parts) do
    (List.starts_with?(mod_parts, @handler_namespace) and length(mod_parts) > 3) or
      mod_parts in @allowed_handler_prefixes
  end

  defp safe_module(mod_parts) do
    {:ok, Module.safe_concat(mod_parts)}
  rescue
    ArgumentError -> :error
  end

  @doc """
  Create-time admission of an entry point. Refuses malformed names and any
  entry point naming an already-loaded module outside the handler allowlist.
  Names of modules that do not exist are stored dormant; `run_handler/2`
  re-checks the allowlist strictly. `nil` is admitted (no handler bound).
  """
  def validate_entry_point(nil), do: :ok

  def validate_entry_point(ep) do
    case parse_entry_point(ep) do
      :error ->
        {:error, {400, "INVALID_ARGUMENT", "invalid entryPoint"}}

      {:ok, mod_parts, _fun} ->
        with false <- allowed_module_parts?(mod_parts),
             {:ok, mod} <- safe_module(mod_parts),
             true <- Code.ensure_loaded?(mod) do
          {:error,
           {400, "INVALID_ARGUMENT", "entryPoint module outside handler namespace Smalt.GCP.Handlers"}}
        else
          _ -> :ok
        end
    end
  end

  defp resolve(ep) do
    with {:ok, mod_parts, fun} <- parse_entry_point(ep),
         true <- allowed_module_parts?(mod_parts),
         {:ok, mod} <- safe_module(mod_parts),
         true <- Code.ensure_loaded?(mod),
         {:ok, fun_atom} <- existing_atom(fun),
         true <- function_exported?(mod, fun_atom, 1) do
      {:ok, {mod, fun_atom}}
    else
      _ -> :error
    end
  end

  defp existing_atom(fun) do
    {:ok, String.to_existing_atom(fun)}
  rescue
    ArgumentError -> :error
  end
end

defmodule Smalt.GCP.CloudTasks do
  @moduledoc """
  Cloud Tasks v2 minimal engine (lane SM4). Wire-free. Queues and tasks in
  `:smalt_resources` under `gcp:tasks:`. `run_task/3` dispatches a task
  synchronously to a function entry point (`Smalt.GCP.Functions.run_handler/2`)
  named in `"functionEntryPoint"`; success deletes the task (as Cloud Tasks
  does), failure increments `dispatchCount`/`responseCount` and keeps it.

  Typed divergences: no scheduler, rate limits, or retry backoff; tasks run
  only when `run_task/3` or `drain/2` is called; HTTP targets are not sent.
  """

  alias Smalt.Store
  alias Smalt.GCP.Functions

  @table :smalt_resources

  defp qkey(p, l, q), do: "gcp:tasks:q:#{p}/#{l}/#{q}"
  defp tkey(p, l, q, t), do: "gcp:tasks:t:#{p}/#{l}/#{q}/#{t}"

  def create_queue(project, loc, id) do
    if match?({:ok, _}, Store.get(@table, qkey(project, loc, id))) do
      {:error, {409, "ALREADY_EXISTS", "queue #{id} already exists"}}
    else
      q = %{"name" => "projects/#{project}/locations/#{loc}/queues/#{id}", "state" => "RUNNING"}
      Store.put(@table, qkey(project, loc, id), q)
      {:ok, q}
    end
  end

  def get_queue(project, loc, id) do
    case Store.get(@table, qkey(project, loc, id)) do
      {:ok, q} -> {:ok, q}
      :error -> {:error, {404, "NOT_FOUND", "queue #{id} not found"}}
    end
  end

  def create_task(project, loc, queue, body) do
    with {:ok, q} <- get_queue(project, loc, queue),
         :ok <- Functions.validate_entry_point(body["functionEntryPoint"]) do
      tid = Map.get(body, "name") |> task_id()
      key = tkey(project, loc, queue, tid)

      if match?({:ok, _}, Store.get(@table, key)) do
        {:error, {409, "ALREADY_EXISTS", "task #{tid} already exists"}}
      else
        t = %{
          "name" => "#{q["name"]}/tasks/#{tid}",
          "functionEntryPoint" => body["functionEntryPoint"],
          "payload" => body["payload"],
          "dispatchCount" => 0,
          "responseCount" => 0,
          "createTime" => DateTime.to_iso8601(DateTime.utc_now())
        }

        Store.put(@table, key, t)
        {:ok, t}
      end
    end
  end

  def list_tasks(project, loc, queue),
    do: Store.list_prefix(@table, "gcp:tasks:t:#{project}/#{loc}/#{queue}/")

  def run_task(project, loc, queue, tid) do
    key = tkey(project, loc, queue, tid)

    case Store.get(@table, key) do
      :error ->
        {:error, {404, "NOT_FOUND", "task #{tid} not found"}}

      {:ok, t} ->
        res = Functions.run_handler(t["functionEntryPoint"], t["payload"])
        t = %{t | "dispatchCount" => t["dispatchCount"] + 1}

        if Map.has_key?(res, "error") do
          Store.put(@table, key, %{t | "responseCount" => t["responseCount"] + 1})
          {:ok, {:failed, res}}
        else
          Store.delete(@table, key)
          {:ok, {:done, res}}
        end
    end
  end

  def drain(project, loc, queue) do
    for tname <- task_ids(project, loc, queue), do: {tname, run_task(project, loc, queue, tname)}
  end

  defp task_ids(project, loc, queue) do
    prefix = "gcp:tasks:t:#{project}/#{loc}/#{queue}/"
    Store.keys(@table) |> Enum.filter(&String.starts_with?(&1, prefix)) |> Enum.map(&String.replace_prefix(&1, prefix, ""))
  end

  defp task_id(nil), do: "t-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
  defp task_id(n), do: n |> String.split("/") |> List.last()
end
