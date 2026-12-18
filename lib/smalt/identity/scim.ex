defmodule Smalt.Identity.Scim do
  @moduledoc """
  SCIM 2.0 provisioning surface (RFC 7643 / RFC 7644 subset).

  Implements `/scim/v2/ServiceProviderConfig`, `/scim/v2/Users`, and
  `/scim/v2/Groups` with fail-closed Bearer token checking against
  `:smalt, :scim_bearer_token` (refuses requests when unconfigured in
  `:prod`/`:cluster` mode) and ETS-backed storage.
  """

  @behaviour Plug
  import Plug.Conn

  @users_table :smalt_scim_users
  @groups_table :smalt_scim_groups

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: method, path_info: path} = conn, _opts) do
    ensure_tables()

    with :ok <- authorize(conn) do
      dispatch(conn, method, path)
    else
      {:error, status, detail} ->
        send_scim_error(conn, status, detail)
    end
  end

  def ensure_tables do
    Enum.each([@users_table, @groups_table], fn t ->
      if :ets.whereis(t) == :undefined do
        opts = [:named_table, :public, :set, {:write_concurrency, true}]

        opts =
          case Process.whereis(:init) do
            init when is_pid(init) -> [{:heir, init, []} | opts]
            _ -> opts
          end

        try do
          :ets.new(t, opts)
        rescue
          e in ArgumentError ->
            if :ets.whereis(t) == :undefined, do: reraise(e, __STACKTRACE__), else: :ok
        end
      end
    end)
  end

  defp authorize(conn) do
    expected = Application.get_env(:smalt, :scim_bearer_token)

    cond do
      is_binary(expected) and expected != "" ->
        case get_req_header(conn, "authorization") do
          [header] ->
            case extract_bearer_token(header) do
              {:ok, token} ->
                if byte_size(token) == byte_size(expected) and
                     Plug.Crypto.secure_compare(token, expected) do
                  :ok
                else
                  {:error, 401, "Invalid SCIM bearer token."}
                end

              :empty ->
                {:error, 401, "Missing Bearer token."}

              :missing ->
                {:error, 401, "Missing Bearer authorization header."}
            end

          _ ->
            {:error, 401, "Missing Bearer authorization header."}
        end

      Application.get_env(:smalt, :env) == :prod or
          Application.get_env(:smalt, :cluster) == true ->
        {:error, 401, "SCIM bearer token not configured for prod/cluster."}

      true ->
        :ok
    end
  end

  defp extract_bearer_token(header) when is_binary(header) do
    case String.split(header, " ", parts: 2) do
      [scheme, rest] ->
        if String.downcase(scheme) == "bearer" do
          token = String.trim(rest)
          if token != "", do: {:ok, token}, else: :empty
        else
          :missing
        end

      _ ->
        :missing
    end
  end

  defp dispatch(conn, "GET", ["scim", "v2", "ServiceProviderConfig"]) do
    send_scim_json(conn, 200, %{
      "schemas" => ["urn:ietf:params:scim:schemas:core:2.0:ServiceProviderConfig"],
      "patch" => %{"supported" => false},
      "bulk" => %{"supported" => false},
      "filter" => %{"supported" => false},
      "changePassword" => %{"supported" => false},
      "sort" => %{"supported" => false},
      "etag" => %{"supported" => false},
      "authenticationSchemes" => [
        %{
          "type" => "oauthbearertoken",
          "name" => "OAuth Bearer Token",
          "description" => "Authentication scheme using the OAuth Bearer Token Standard"
        }
      ]
    })
  end

  defp dispatch(conn, "GET", ["scim", "v2", "Users"]) do
    list_resources(conn, @users_table)
  end

  defp dispatch(conn, "POST", ["scim", "v2", "Users"]) do
    create_resource(conn, @users_table, "urn:ietf:params:scim:schemas:core:2.0:User")
  end

  defp dispatch(conn, "GET", ["scim", "v2", "Users", id]) do
    get_resource(conn, @users_table, id)
  end

  defp dispatch(conn, "DELETE", ["scim", "v2", "Users", id]) do
    delete_resource(conn, @users_table, id)
  end

  defp dispatch(conn, "GET", ["scim", "v2", "Groups"]) do
    list_resources(conn, @groups_table)
  end

  defp dispatch(conn, "POST", ["scim", "v2", "Groups"]) do
    create_resource(conn, @groups_table, "urn:ietf:params:scim:schemas:core:2.0:Group")
  end

  defp dispatch(conn, "GET", ["scim", "v2", "Groups", id]) do
    get_resource(conn, @groups_table, id)
  end

  defp dispatch(conn, "DELETE", ["scim", "v2", "Groups", id]) do
    delete_resource(conn, @groups_table, id)
  end

  defp dispatch(conn, _method, _path) do
    send_scim_error(conn, 404, "SCIM endpoint not found.")
  end

  defp list_resources(conn, table) do
    resources = table |> :ets.tab2list() |> Enum.map(&elem(&1, 1))

    send_scim_json(conn, 200, %{
      "schemas" => ["urn:ietf:params:scim:api:messages:2.0:ListResponse"],
      "totalResults" => length(resources),
      "startIndex" => 1,
      "itemsPerPage" => length(resources),
      "Resources" => resources
    })
  end

  defp get_resource(conn, table, id) do
    case :ets.lookup(table, id) do
      [{^id, resource}] -> send_scim_json(conn, 200, resource)
      [] -> send_scim_error(conn, 404, "Resource #{id} not found.")
    end
  end

  defp delete_resource(conn, table, id) do
    case :ets.take(table, id) do
      [_] -> send_resp(conn, 204, "")
      [] -> send_scim_error(conn, 404, "Resource #{id} not found.")
    end
  end

  defp create_resource(conn, table, schema) do
    with {:ok, raw, conn} <- read_body(conn),
         {:ok, body} <- Jason.decode(raw),
         true <- is_map(body),
         :ok <- validate_required_fields(body, schema),
         {:ok, id} <- resolve_resource_id(body) do
      resource = body |> Map.put("id", id) |> Map.put_new("schemas", [schema])
      :ets.insert(table, {id, resource})
      send_scim_json(conn, 201, resource)
    else
      {:error, detail} when is_binary(detail) -> send_scim_error(conn, 400, detail)
      _ -> send_scim_error(conn, 400, "Invalid SCIM JSON payload.")
    end
  end

  defp validate_required_fields(body, "urn:ietf:params:scim:schemas:core:2.0:User") do
    require_non_empty_string(body, "userName")
  end

  defp validate_required_fields(body, "urn:ietf:params:scim:schemas:core:2.0:Group") do
    require_non_empty_string(body, "displayName")
  end

  defp validate_required_fields(_body, _schema), do: :ok

  defp require_non_empty_string(body, field) do
    case Map.get(body, field) do
      val when is_binary(val) ->
        if String.trim(val) != "",
          do: :ok,
          else: {:error, "Field '#{field}' must be a non-empty string."}

      _ ->
        {:error, "Missing or invalid required field '#{field}'."}
    end
  end

  defp resolve_resource_id(body) do
    case Map.fetch(body, "id") do
      :error ->
        {:ok, Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)}

      {:ok, nil} ->
        {:ok, Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)}

      {:ok, id} when is_binary(id) ->
        if String.trim(id) != "",
          do: {:ok, id},
          else: {:error, "Field 'id' must be a non-empty string."}

      {:ok, _} ->
        {:error, "Field 'id' must be a non-empty string."}
    end
  end

  defp send_scim_json(conn, status, payload) do
    conn
    |> put_resp_content_type("application/scim+json")
    |> send_resp(status, Jason.encode!(payload))
  end

  defp send_scim_error(conn, status, detail) do
    send_scim_json(conn, status, %{
      "schemas" => ["urn:ietf:params:scim:api:messages:2.0:Error"],
      "status" => Integer.to_string(status),
      "detail" => detail
    })
  end
end
