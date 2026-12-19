defmodule Smalt.Mcp.Tool.Catalog do
  @moduledoc """
  MCP catalog/metadata read family: `atlas.lineage.get` (Purview),
  `appconfig.snapshots.list`, `appconfig.snapshots.kv`, `dns.zones.list`.

  References the generated TTL surface (`Smalt.Mcp.Descriptor`); never
  redefines tool metadata. Returns the standard tool envelope:
  `{:ok, result}` | `{:refusal, code, message}` — `nil` when the tool id is
  not in this family (the router falls through to the next family).
  """

  @invalid_params_code "INVALID_PARAMS"
  @internal_code "MCP_INTERNAL"

  def input_schema("atlas.lineage.get") do
    %{
      "type" => "object",
      "required" => ["guid"],
      "properties" => %{
        "guid" => %{"type" => "string"},
        "direction" => %{
          "type" => "string",
          "enum" => ["input", "output", "both"],
          "default" => "both"
        },
        "depth" => %{"type" => "integer", "minimum" => 1, "maximum" => 10, "default" => 1}
      }
    }
  end

  def input_schema("appconfig.snapshots.list"), do: %{"type" => "object", "properties" => %{}}

  def input_schema("appconfig.snapshots.kv") do
    %{
      "type" => "object",
      "required" => ["name"],
      "properties" => %{
        "name" => %{"type" => "string", "description" => "snapshot name"}
      }
    }
  end

  def input_schema("dns.zones.list") do
    %{
      "type" => "object",
      "required" => ["rg"],
      "properties" => %{"rg" => %{"type" => "string"}}
    }
  end

  def input_schema(_other), do: nil

  def invoke("atlas.lineage.get", args) do
    case args do
      %{"guid" => guid} when is_binary(guid) ->
        direction = args["direction"] || "both"
        depth = args["depth"] || 1

        cond do
          direction not in ["input", "output", "both"] ->
            {:refusal, @invalid_params_code,
             "refused: atlas.lineage.get direction must be one of input, output, both"}

          not is_integer(depth) or depth < 1 or depth > 10 ->
            {:refusal, @invalid_params_code,
             "refused: atlas.lineage.get depth must be an integer between 1 and 10"}

          true ->
            case Smalt.DataPlane.Purview.lineage(guid, direction, depth) do
              {:ok, 200, body} ->
                {:ok, body}

              {:error, 400, %{"error" => %{"code" => code, "message" => message}}} ->
                {:refusal, code, "atlas.lineage.get: #{message}"}

              other ->
                {:refusal, @internal_code, "atlas.lineage.get unexpected: #{inspect(other)}"}
            end
        end

      _ ->
        {:refusal, @invalid_params_code, "refused: atlas.lineage.get requires guid"}
    end
  end

  def invoke("appconfig.snapshots.list", _args) do
    snapshots = Smalt.DataPlane.AppConfigSnapshots.list()

    {:ok, %{"snapshots" => snapshots, "count" => length(snapshots)}}
  end

  def invoke("appconfig.snapshots.kv", args) do
    case args do
      %{"name" => name} when is_binary(name) ->
        case Smalt.DataPlane.AppConfigSnapshots.kv_view(name) do
          {:ok, items} ->
            {:ok, %{"name" => name, "items" => items, "count" => length(items)}}

          {:error, {code, message}} ->
            {:refusal, code, "appconfig.snapshots.kv: #{message}"}
        end

      _ ->
        {:refusal, @invalid_params_code, "refused: appconfig.snapshots.kv requires name"}
    end
  end

  def invoke("dns.zones.list", args) do
    case args do
      %{"rg" => rg} when is_binary(rg) ->
        case Smalt.Arm.Dns.list_zones("sub", rg) do
          {:ok, zones} when is_list(zones) ->
            {:ok, %{"rg" => rg, "zones" => zones, "count" => length(zones)}}

          other ->
            {:refusal, @internal_code, "dns.zones.list unexpected: #{inspect(other)}"}
        end

      _ ->
        {:refusal, @invalid_params_code, "refused: dns.zones.list requires rg"}
    end
  end

  def invoke(_other, _args), do: nil
end

defmodule Smalt.Mcp.Tool.Policy do
  @moduledoc """
  MCP Azure Policy read family: `policy.exemptions.list`,
  `policy.remediations.list`, `policy.locks.list`,
  `policy.setdefinitions.list`.

  References the generated TTL surface (`Smalt.Mcp.Descriptor`); never
  redefines tool metadata. Returns the standard tool envelope:
  `{:ok, result}` | `{:refusal, code, message}` — `nil` when the tool id is
  not in this family (the router falls through to the next family).
  """

  @invalid_params_code "INVALID_PARAMS"

  def input_schema("policy.exemptions.list") do
    %{
      "type" => "object",
      "required" => ["scope"],
      "properties" => %{
        "scope" => %{
          "type" => "string",
          "description" =>
            "scope prefix, e.g. /subscriptions/<sub> or /subscriptions/<sub>/resourceGroups/<rg>"
        }
      }
    }
  end

  def input_schema("policy.remediations.list"), do: %{"type" => "object", "properties" => %{}}

  def input_schema("policy.locks.list") do
    %{
      "type" => "object",
      "required" => ["scope"],
      "properties" => %{
        "scope" => %{
          "type" => "string",
          "description" =>
            "scope prefix, e.g. /subscriptions/<sub> or /subscriptions/<sub>/resourceGroups/<rg>"
        }
      }
    }
  end

  def input_schema("policy.setdefinitions.list") do
    %{
      "type" => "object",
      "required" => ["subscription_id"],
      "properties" => %{
        "subscription_id" => %{"type" => "string"}
      }
    }
  end

  def input_schema(_other), do: nil

  def invoke("policy.exemptions.list", args) do
    case args do
      %{"scope" => scope} when is_binary(scope) ->
        exemptions = Smalt.Policy.list_policy_exemptions(scope)

        {:ok, %{"scope" => scope, "value" => exemptions, "count" => length(exemptions)}}

      _ ->
        {:refusal, @invalid_params_code, "refused: policy.exemptions.list requires scope"}
    end
  end

  def invoke("policy.remediations.list", _args) do
    remediations =
      Smalt.Enclave.Remediations.table()
      |> Enum.sort_by(fn {code, _} -> code end)
      |> Enum.map(fn {code, command} ->
        %{"code" => code, "command" => command}
      end)

    {:ok,
     %{
       "remediations" => remediations,
       "count" => length(remediations),
       "severities" => ["BLOCKING_GATE", "ADVISORY"]
     }}
  end

  def invoke("policy.locks.list", args) do
    case args do
      %{"scope" => scope} when is_binary(scope) ->
        locks = Smalt.Policy.list_locks(scope)

        {:ok, %{"scope" => scope, "value" => locks, "count" => length(locks)}}

      _ ->
        {:refusal, @invalid_params_code, "refused: policy.locks.list requires scope"}
    end
  end

  def invoke("policy.setdefinitions.list", args) do
    case args do
      %{"subscription_id" => sub} when is_binary(sub) ->
        defs = Smalt.Policy.list_policy_set_definitions(sub)

        {:ok,
         %{
           "subscription_id" => sub,
           "value" => defs,
           "count" => length(defs)
         }}

      _ ->
        {:refusal, @invalid_params_code,
         "refused: policy.setdefinitions.list requires subscription_id"}
    end
  end

  def invoke(_other, _args), do: nil
end
