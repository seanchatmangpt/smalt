defmodule Smalt.Mcp.Tool.Core do
  @moduledoc """
  MCP core/substrate family: `substrate.status`, `substrate.capabilities`,
  `doctor.summary`.

  References the generated TTL surface (`Smalt.Mcp.Descriptor`); never
  redefines tool metadata. Returns the standard tool envelope:
  `{:ok, result}` | `{:refusal, code, message}` — `nil` when the tool id is
  not in this family (the router falls through to the next family).
  """

  require Logger

  @doc """
  Input schemas for this family. `nil` for ids outside the family.
  """
  def input_schema("substrate.status"), do: %{"type" => "object", "properties" => %{}}

  def input_schema("substrate.capabilities"), do: %{"type" => "object", "properties" => %{}}

  def input_schema("doctor.summary"), do: %{"type" => "object", "properties" => %{}}

  def input_schema(_other), do: nil

  @doc """
  Dispatch this family's tools. Returns the standard tool envelope
  (`{:ok, result}` | `{:refusal, code, message}`), or `nil` when the tool id
  is not in this family.
  """
  def invoke("substrate.status", _args), do: {:ok, substrate_status()}

  def invoke("substrate.capabilities", _args), do: {:ok, substrate_capabilities()}

  def invoke("doctor.summary", _args), do: {:ok, doctor_summary()}

  def invoke(_other, _args), do: nil

  # ---------------------------------------------------------------------------
  # Tool bodies
  # ---------------------------------------------------------------------------

  defp substrate_status do
    %{
      "status" => if(substrate_alive?(), do: "ok", else: "degraded"),
      "otp_app" => "smalt",
      "version" => to_string(Application.spec(:smalt, :vsn) || "0.0.0"),
      "store_alive" => Process.whereis(Smalt.Store) != nil,
      "supervisor_alive" => Process.whereis(Smalt.Supervisor) != nil,
      "mcp_read_only_surface" => true,
      "ports" => %{
        "control_plane" => Smalt.Registry.control_plane_port(),
        "data_plane" => Smalt.Registry.data_plane_port(),
        "amqp" => Smalt.Registry.amqp_port(),
        "event_hubs" => Smalt.Registry.event_hubs_port()
      }
    }
  end

  defp substrate_alive? do
    Process.whereis(Smalt.Store) != nil and Process.whereis(Smalt.Supervisor) != nil
  end

  defp substrate_capabilities do
    types = Smalt.Registry.admitted_resource_types()

    %{
      "admitted_resource_types" => types,
      "admitted_resource_type_count" => length(types),
      "api_versions" =>
        Enum.reduce(types, %{}, fn type, acc ->
          case Smalt.Registry.latest_version(type) do
            nil -> acc
            v -> Map.put(acc, type, v)
          end
        end),
      "shape_bindings" =>
        types
        |> Enum.map(fn type -> {type, Smalt.Registry.shape_for(type)} end)
        |> Enum.reject(fn {_t, s} -> is_nil(s) end)
        |> Map.new(),
      "mcp_tools" =>
        Smalt.Mcp.Descriptor.capabilities()
        |> Enum.map(fn {id, _} -> id end)
        |> Enum.sort()
    }
  end

  defp doctor_summary do
    # Test seam (lens-4): the supervisor observed defaults to the real one; a
    # hostile-id real supervisor can be substituted to fuzz sanitize_child_id/1
    # through the public wire path. No other behavior changes.
    sup = Application.get_env(:smalt, :doctor_supervisor, Smalt.Supervisor)

    children =
      case sup do
        nil ->
          []

        sup ->
          flatten_children(sup, 0)
      end

    %{
      "status" => if(substrate_alive?(), do: "healthy", else: "degraded"),
      "supervisor_children" => children,
      "store_alive" => Process.whereis(Smalt.Store) != nil,
      "cosmos_store_ready" => Smalt.DataPlane.Cosmos.store_ready?(),
      "blob_policy_table_ready" => :ets.info(:smalt_blob_policy) != :undefined,
      "vault_keys_table_ready" => :ets.info(:smalt_vault_keys) != :undefined,
      "sb_queues_table_ready" => :ets.info(:smalt_sb_queues) != :undefined,
      "node_uptime_seconds" => elem(:erlang.statistics(:wall_clock), 1) |> div(1000)
    }
  end

  # AZB-09: the app tree is partitioned into plane supervisors (Data/Control/
  # Integration/Identity), so leaf services like Smalt.Store live one level
  # below the root. Flatten the plane subtrees (bounded depth) so the summary
  # reports every service, annotating each nested child with its plane. Only
  # :supervisor-typed children are descended into (a :worker pid is never a
  # supervisor, so the hostile-id fuzz supervisor's Task children are never
  # signalled), and the descent is exit-guarded: a dead or non-supervisor
  # subtree degrades to that plane's own row, never a crash.
  @doctor_flatten_depth 3

  defp flatten_children(sup, depth) when depth >= @doctor_flatten_depth,
    do: Enum.map(Supervisor.which_children(sup), &child_row(&1, nil))

  defp flatten_children(sup, depth) do
    Supervisor.which_children(sup)
    |> Enum.flat_map(fn {id, pid, type, _mods} ->
      row = child_row({id, pid, type, nil}, nil)

      nested =
        if type == :supervisor and is_pid(pid) and Process.alive?(pid) do
          try do
            plane = sanitize_child_id(id)
            flatten_children(pid, depth + 1) |> Enum.map(&put_plane(&1, plane))
          catch
            :exit, {:noproc, _} ->
              []

            :exit, :noproc ->
              []

            class, reason ->
              Logger.warning(
                "Smalt.Mcp.Tool.Core.flatten_children/2 failed descending into #{inspect(id)}: #{class} reason_class=#{inspect(Smalt.SafeLog.reason_class(reason))}"
              )

              []
          end
        else
          []
        end

      [row | nested]
    end)
  end

  defp child_row({id, pid, _type, _mods}, plane) do
    row = %{
      "id" => sanitize_child_id(id),
      "pid" => inspect(pid),
      "alive" => is_pid(pid) and Process.alive?(pid)
    }

    if plane, do: Map.put(row, "plane", plane), else: row
  end

  defp put_plane(%{} = row, plane), do: Map.put(row, "plane", plane)

  # ids (e.g. {Bandit, #Reference<...>}) keep the module name but collapse
  # session-local reference tokens so no ephemeral internals cross the wire.
  defp sanitize_child_id(id) when is_atom(id), do: inspect(id)

  defp sanitize_child_id(id) do
    String.replace(inspect(id), ~r/#Reference<[^>]+>/, "#Reference")
  end
end

defmodule Smalt.Mcp.Tool.Operations do
  @moduledoc """
  MCP operations read family: `cluster.status`, `health.readiness`,
  `lro.operations.list`, `monitor.alerts.list`.

  References the generated TTL surface (`Smalt.Mcp.Descriptor`); never
  redefines tool metadata. Returns the standard tool envelope:
  `{:ok, result}` | `{:refusal, code, message}` — `nil` when the tool id is
  not in this family (the router falls through to the next family).
  """

  @invalid_params_code "INVALID_PARAMS"
  @internal_code "MCP_INTERNAL"

  def input_schema("cluster.status"), do: %{"type" => "object", "properties" => %{}}

  def input_schema("health.readiness"), do: %{"type" => "object", "properties" => %{}}

  def input_schema("lro.operations.list") do
    %{
      "type" => "object",
      "properties" => %{
        "subscription" => %{
          "type" => "string",
          "description" =>
            "optional subscription id filter (Scopes to /subscriptions/<id>/operations)"
        }
      }
    }
  end

  def input_schema("monitor.alerts.list") do
    %{
      "type" => "object",
      "required" => ["sub", "rg"],
      "properties" => %{
        "sub" => %{"type" => "string"},
        "rg" => %{"type" => "string"}
      }
    }
  end

  def input_schema(_other), do: nil

  def invoke("cluster.status", _args), do: {:ok, Smalt.Cluster.cluster_status()}

  def invoke("health.readiness", _args),
    do: {:ok, Smalt.Health.to_json_map(Smalt.Health.readiness())}

  def invoke("lro.operations.list", args) do
    sub = args["subscription"]

    if sub != nil and not is_binary(sub) do
      {:refusal, @invalid_params_code,
       "refused: lro.operations.list subscription must be a string"}
    else
      ops =
        :smalt_operations
        |> Smalt.Store.list()
        |> Enum.filter(fn
          %{"id" => "/subscriptions/" <> rest} ->
            case sub do
              nil -> true
              ^sub -> true
              _ -> String.starts_with?(rest, "#{sub}/")
            end

          _ ->
            false
        end)
        |> Enum.sort_by(& &1["id"])

      {:ok, %{"operations" => ops, "count" => length(ops)}}
    end
  end

  def invoke("monitor.alerts.list", args) do
    case args do
      %{"sub" => sub, "rg" => rg} when is_binary(sub) and is_binary(rg) ->
        case Smalt.Monitor.MetricAlerts.list_alerts(sub, rg) do
          alerts when is_list(alerts) ->
            {:ok, %{"sub" => sub, "rg" => rg, "alerts" => alerts, "count" => length(alerts)}}

          other ->
            {:refusal, @internal_code, "monitor.alerts.list unexpected: #{inspect(other)}"}
        end

      _ ->
        {:refusal, @invalid_params_code, "refused: monitor.alerts.list requires sub and rg"}
    end
  end

  def invoke(_other, _args), do: nil
end

defmodule Smalt.Mcp.Tool.Arm do
  @moduledoc """
  MCP ARM resource-read family: `arm.get`.

  References the generated TTL surface (`Smalt.Mcp.Descriptor`); never
  redefines tool metadata. Returns the standard tool envelope:
  `{:ok, result}` | `{:refusal, code, message}` — `nil` when the tool id is
  not in this family (the router falls through to the next family).
  """

  @invalid_params_code "INVALID_PARAMS"
  @resource_not_found_code "RESOURCE_NOT_FOUND"

  def input_schema("arm.get") do
    %{
      "type" => "object",
      "required" => ["resource_group", "resource_type", "resource_name"],
      "properties" => %{
        "subscription_id" =>
          %{"type" => "string", "default" => Smalt.Mcp.Tool.Shared.default_subscription()},
        "resource_group" => %{"type" => "string"},
        "resource_type" => %{
          "type" => "string",
          "description" => "full type, e.g. Microsoft.Storage/storageAccounts"
        },
        "resource_name" => %{"type" => "string"}
      }
    }
  end

  def input_schema(_other), do: nil

  def invoke("arm.get", args) do
    with %{"resource_group" => rg, "resource_type" => type, "resource_name" => name}
         when is_binary(rg) and is_binary(type) and is_binary(name) <-
           args,
         sub when is_binary(sub) <-
           Map.get(args, "subscription_id", Smalt.Mcp.Tool.Shared.default_subscription()),
         res_id =
           String.downcase("/subscriptions/#{sub}/resourceGroups/#{rg}/providers/#{type}/#{name}"),
         {:ok, record} <- Smalt.Store.get(:smalt_resources, res_id) do
      {:ok, record}
    else
      :error ->
        {:refusal, @resource_not_found_code, "refused: resource not found in substrate store"}

      _ ->
        {:refusal, @invalid_params_code,
         "refused: arm.get requires resource_group, resource_type, resource_name"}
    end
  end

  def invoke(_other, _args), do: nil
end

defmodule Smalt.Mcp.Tool.Shared do
  @moduledoc """
  Cross-family helpers for the MCP tool families (`Smalt.Mcp.Tool.*`).

  The tool surface itself is defined by the generated
  `Smalt.Mcp.Descriptor` (projected from
  `lib/smalt/mcp/gen/smalt_mcp_surface.ttl`); families reference that TTL
  surface, they never redefine it — the drift fence
  (test/internal/mcpt1_dispatch_court_test.exs) pins
  length(Descriptor.capabilities()) to the TTL capabilityId count.
  """

  @doc "Default subscription id used by ARM-scope reads (was Router default_subscription/0)."
  @spec default_subscription() :: String.t()
  def default_subscription, do: "00000000-0000-0000-0000-000000000000"
end
