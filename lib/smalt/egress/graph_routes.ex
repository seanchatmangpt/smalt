defmodule Smalt.Egress.GraphRoutes do
  @moduledoc """
  Microsoft Graph v1.0 stub surface (AZURE-FIDELITY lane 13) — the minimal
  read-only Graph face the portal console depends on, documented-conformant
  envelope shapes per learn.microsoft.com Graph v1.0 API reference:

    - `GET /v1.0/servicePrincipals`        — list the emulator's SPs
    - `GET /v1.0/servicePrincipals/{id}`   — single SP (typed Graph 404)
    - `GET /v1.0/applications`             — list application registrations
    - `GET /v1.0/oauth2PermissionGrants`   — list delegated permission grants

  Bearer auth composes with the existing STS (`Smalt.Auth.Bearer.verify_bearer/1`,
  the same verifier the ARM gateway mints for) — no new crypto. Auth refusals
  render the documented Graph error envelope
  (`{"error":{"code","message","innerError":{...}}}`, HTTP 401).

  ## Seeding

  The SP/application seed is derived from the existing STS client
  registrations: the identity the STS mints for (mint claims
  `appid: 00000000-0000-0000-0000-000000000000`, display name
  `workspace-console`) is always present, and operators can register further
  clients via

      config :smalt, :graph, service_principals: [%{"appId" => "...", ...}, ...]

  (string-keyed Graph `servicePrincipal` objects; rendered verbatim into the
  `value` array). The registry is read per request — a config flip is live
  without restart.

  Fallthrough router: unmatched conns pass through un-halted (same contract as
  the other `Smalt.Egress.*Routes` sub-routers; mounting into the
  `w6r_fallthrough` mods list in `Smalt.EgressRouter` is the coordinator's
  one-line integration step, deliberately outside this lane's lease).
  """

  use Plug.Router
  import Smalt.EgressRouter, except: [match: 2, match: 3, dispatch: 2]

  # STS mint identity (lib/smalt/arm_gateway/router.ex issue_token/2):
  # the emulator STS mints every token with this appid — the console SP.
  @sts_mint_app_id "00000000-0000-0000-0000-000000000000"
  @console_sp_id "11111111-1111-1111-1111-111111111111"
  @console_app_id "22222222-2222-2222-2222-222222222222"

  plug :match
  plug :dispatch

  # -- servicePrincipals --------------------------------------------------------

  get "/v1.0/servicePrincipals" do
    authorized(conn, fn c -> list(c, :servicePrincipals) end)
  end

  get "/v1.0/servicePrincipals/:id" do
    authorized(conn, fn c ->
      case Enum.find(service_principals(), &(&1["id"] == id)) do
        nil -> graph_error(c, 404, "NotFoundError", "Resource '#{id}' does not exist or one of its queried reference-property objects is missing.")
        sp -> graph_json(c, 200, sp)
      end
    end)
  end

  # -- applications -------------------------------------------------------------

  get "/v1.0/applications" do
    authorized(conn, fn c -> list(c, :applications) end)
  end

  # -- auditLogs/signIns (AF-L14-GAP-1 closure) ---------------------------------

  # Documented Graph sign-in logs surface, assembled from the STS mint ring
  # (Smalt.Egress.SignIns). $filter subset: createdDateTime ge/le.
  get "/v1.0/auditLogs/signIns" do
    authorized(conn, fn c -> sign_ins(c) end)
  end

  # -- oauth2PermissionGrants ---------------------------------------------------

  # Tenant-prefixed forms (real Graph clients mint per-tenant authorities):
  # /{tenantId}/v1.0/* admits the same surfaces — the tenant segment is
  # informational (the bearer's tid remains the scope law).
  get "/:tenant_id/v1.0/servicePrincipals" do
    authorized(conn, fn c -> list(c, :servicePrincipals) end)
  end

  get "/:tenant_id/v1.0/auditLogs/signIns" do
    authorized(conn, fn c -> sign_ins(c) end)
  end

  get "/v1.0/oauth2PermissionGrants" do
    authorized(conn, fn c -> list(c, :oauth2PermissionGrants) end)
  end

  # -- users / delta / getMemberObjects (Entra Directory v1.0) ------------------

  get "/v1.0/users/delta" do
    authorized(conn, fn c ->
      c = fetch_query_params(c)
      users = filter_and_project_users(all_users(), c.query_params)
      token = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

      graph_json(c, 200, %{
        "@odata.context" => "#{odata_authority(c)}/v1.0/$metadata#users",
        "@odata.deltaLink" => "#{odata_authority(c)}/v1.0/users/delta?$deltatoken=#{token}",
        "value" => users
      })
    end)
  end

  get "/v1.0/users" do
    authorized(conn, fn c ->
      c = fetch_query_params(c)
      users = filter_and_project_users(all_users(), c.query_params)
      odata_list(c, "#users", users)
    end)
  end

  get "/v1.0/users/:id" do
    authorized(conn, fn c ->
      case find_user(id) do
        nil ->
          graph_error(c, 404, "Request_ResourceNotFound", "Resource '#{id}' does not exist.")

        user ->
          graph_json(c, 200, user)
      end
    end)
  end

  post "/v1.0/users/:id/getMemberObjects" do
    authorized(conn, fn c ->
      case find_user(id) do
        nil ->
          graph_error(c, 404, "Request_ResourceNotFound", "Resource '#{id}' does not exist.")

        user ->
          groups = Map.get(user, "memberOf", [])
          odata_list(c, "#Collection(Edm.String)", groups)
      end
    end)
  end

  # -- B2B guest invitations ----------------------------------------------------

  post "/v1.0/invitations" do
    authorized(conn, fn c ->
      body = read_json_body(c)
      email = body["invitedUserEmailAddress"]
      redirect_url = body["inviteRedirectUrl"]

      cond do
        not is_binary(email) or email == "" ->
          graph_error(c, 400, "Request_BadRequest", "invitedUserEmailAddress is required.")

        not is_binary(redirect_url) or redirect_url == "" ->
          graph_error(c, 400, "Request_BadRequest", "inviteRedirectUrl is required.")

        true ->
          inv = create_invitation(email, redirect_url, body["invitedUserDisplayName"])
          graph_json(c, 201, inv)
      end
    end)
  end

  # -- $batch -------------------------------------------------------------------

  post "/v1.0/$batch" do
    authorized(conn, fn c ->
      body = read_json_body(c)
      reqs = body["requests"]

      cond do
        not is_list(reqs) ->
          graph_error(c, 400, "BadRequest", "requests array is required.")

        length(reqs) > 20 ->
          graph_error(c, 400, "BadRequest", "Batch request count exceeds limit of 20.")

        true ->
          responses = Enum.map(reqs, &execute_batch_item(c, &1))
          graph_json(c, 200, %{"responses" => responses})
      end
    end)
  end

  # -- PIM roleManagement/directory ---------------------------------------------

  get "/v1.0/roleManagement/directory/roleAssignmentScheduleInstances" do
    authorized(conn, fn c ->
      c = fetch_query_params(c)
      items = pim_instances(:assignment, c.query_params)
      odata_list(c, "#roleManagement/directory/roleAssignmentScheduleInstances", items)
    end)
  end

  get "/v1.0/roleManagement/directory/roleEligibilityScheduleInstances" do
    authorized(conn, fn c ->
      c = fetch_query_params(c)
      items = pim_instances(:eligibility, c.query_params)
      odata_list(c, "#roleManagement/directory/roleEligibilityScheduleInstances", items)
    end)
  end

  match _ do
    conn
  end

  # -- internals ------------------------------------------------------------------

  defp authorized(conn, fun) do
    case Smalt.Auth.Bearer.verify_bearer(conn) do
      :ok ->
        fun.(conn)

      {:refuse, code, msg} ->
        # Documented Graph 401 shape (learn.microsoft.com/graph/errors):
        # error.code / error.message / error.innerError with request ids.
        graph_error(conn, 401, code, msg)
    end
  end

  defp graph_error(conn, status, code, msg) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      status,
      Jason.encode!(%{
        "error" => %{
          "code" => code,
          "message" => msg,
          "innerError" => %{
            "request-id" => request_id(conn),
            "client-request-id" =>
              conn |> get_req_header("client-request-id") |> List.first() || request_id(conn)
          }
        }
      })
    )
    |> halt()
  end

  defp request_id(conn) do
    case get_req_header(conn, "request-id") do
      [v | _] -> v
      [] -> "smalt-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))
    end
  end

  # Documented collection envelope: {"@odata.context": ..., "value": [...]}.
  defp list(conn, :servicePrincipals) do
    odata_list(conn, "#servicePrincipals", service_principals())
  end

  defp list(conn, :applications) do
    odata_list(conn, "#applications", applications())
  end

  defp list(conn, :oauth2PermissionGrants) do
    # No delegated grants are seeded by the emulator STS (client-credentials
    # flow only) — the documented conformant empty envelope.
    odata_list(conn, "#oauth2PermissionGrants", [])
  end

  # Sign-in logs: the mint ring newest-first, under the documented collection
  # envelope. $filter subset: `createdDateTime ge <dt>` / `le <dt>` joined by
  # `and`. Any other property/operator -> documented Graph 400 BadRequest.
  defp sign_ins(conn) do
    filter = conn |> fetch_query_params() |> Map.get(:query_params) |> Map.get("$filter")

    case parse_created_filter(filter) do
      {:ok, filter} ->
        rows =
          Smalt.Egress.SignIns.events()
          |> Enum.filter(filter)
          |> Enum.map(&Smalt.Egress.SignIns.to_row/1)

        odata_list(conn, "#signIns", rows)

      :error ->
        graph_error(
          conn,
          400,
          "BadRequest",
          "Unsupported $filter. Only 'createdDateTime ge/le <datetime>' (conjunctive) is supported."
        )
    end
  end

  defp parse_created_filter(nil), do: {:ok, fn _ -> true end}

  defp parse_created_filter(raw) when is_binary(raw) do
    raw
    |> String.split(" and ")
    |> Enum.reduce_while({:ok, []}, fn clause, {:ok, acc} ->
      case String.split(clause, " ") do
        ["createdDateTime", op, val] when op in ["ge", "le"] ->
          case DateTime.from_iso8601(String.trim(val, "'")) do
            {:ok, dt, _} -> {:cont, {:ok, [{op, dt} | acc]}}
            _ -> {:halt, :error}
          end

        _ ->
          {:halt, :error}
      end
    end)
    |> case do
      :error ->
        :error

      {:ok, clauses} ->
        {:ok,
         fn event ->
           Enum.all?(clauses, fn
             {"ge", dt} -> DateTime.compare(event.created_at, dt) != :lt
             {"le", dt} -> DateTime.compare(event.created_at, dt) != :gt
           end)
         end}
    end
  end

  defp parse_created_filter(_), do: :error

  defp odata_list(conn, fragment, value) do
    graph_json(conn, 200, %{
      "@odata.context" => "#{odata_authority(conn)}/v1.0/$metadata#{fragment}",
      "value" => value
    })
  end

  defp graph_json(conn, status, body) do
    conn
    |> send_json(status, body)
    |> halt()
  end

  defp odata_authority(conn) do
    "#{conn.scheme}://#{conn.host}:#{conn.port}"
  end

  # -- directory & invitations ETS store ----------------------------------------

  @users_table :smalt_graph_users

  defp ensure_users_table do
    case :ets.whereis(@users_table) do
      :undefined ->
        try do
          :ets.new(@users_table, [:set, :public, :named_table, {:heir, Process.whereis(:init), nil}])
        rescue
          ArgumentError -> @users_table
        end

      tid ->
        tid
    end
  end

  defp seeded_users do
    [
      %{
        "id" => "smalt-user",
        "userPrincipalName" => "smalt-user@smalt.local",
        "displayName" => "Smalt User",
        "mail" => "smalt-user@smalt.local",
        "accountEnabled" => true,
        "userType" => "Member"
      }
    ]
  end

  defp all_users do
    ensure_users_table()

    stored =
      @users_table
      |> :ets.tab2list()
      |> Enum.map(fn {_id, user} -> user end)

    seeded_ids = MapSet.new(stored, & &1["id"])
    seeded = Enum.reject(seeded_users(), &MapSet.member?(seeded_ids, &1["id"]))
    seeded ++ stored
  end

  defp find_user(id) when is_binary(id) do
    down = String.downcase(id)

    Enum.find(all_users(), fn u ->
      String.downcase(u["id"] || "") == down or
        String.downcase(u["userPrincipalName"] || "") == down
    end)
  end

  defp create_invitation(email, redirect_url, display_name) do
    ensure_users_table()
    email_down = String.downcase(email)

    existing =
      all_users()
      |> Enum.find(fn u -> String.downcase(u["mail"] || "") == email_down end)

    guest_id =
      case existing do
        %{"id" => id} -> id
        _ -> random_guid()
      end

    upn = String.replace(email, "@", "_") <> "#EXT#@smalt.local"

    guest_user = %{
      "id" => guest_id,
      "userPrincipalName" => upn,
      "displayName" => if(is_binary(display_name) and display_name != "", do: display_name, else: email),
      "mail" => email,
      "accountEnabled" => true,
      "userType" => "Guest"
    }

    :ets.insert(@users_table, {guest_id, guest_user})
    inv_id = random_guid()

    %{
      "id" => inv_id,
      "invitedUserEmailAddress" => email,
      "inviteRedirectUrl" => redirect_url,
      "inviteRedeemUrl" => "https://login.microsoftonline.com/redeem?rd=#{inv_id}&user=#{guest_id}",
      "status" => "PendingAcceptance",
      "invitedUser" => %{"id" => guest_id}
    }
  end

  defp filter_and_project_users(users, query_params) do
    users
    |> apply_user_filter(query_params["$filter"])
    |> apply_top(query_params["$top"])
    |> apply_select(query_params["$select"])
  end

  defp apply_user_filter(users, nil), do: users

  defp apply_user_filter(users, filter) when is_binary(filter) do
    case Regex.run(~r/userType\s+eq\s+'([^']+)'/i, filter) do
      [_, want] ->
        want_down = String.downcase(want)
        Enum.filter(users, fn u -> String.downcase(u["userType"] || "") == want_down end)

      _ ->
        users
    end
  end

  defp apply_top(items, nil), do: items

  defp apply_top(items, raw) when is_binary(raw) do
    case Integer.parse(raw) do
      {n, ""} when n >= 0 -> Enum.take(items, n)
      _ -> items
    end
  end

  defp apply_select(items, nil), do: items
  defp apply_select(items, ""), do: items

  defp apply_select(items, raw) when is_binary(raw) do
    fields = raw |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    if fields == [] do
      items
    else
      Enum.map(items, fn item -> Map.take(item, ["id" | fields]) end)
    end
  end

  defp pim_instances(kind, query_params) do
    cfg = Application.get_env(:smalt, :graph, [])

    items =
      case Keyword.get(cfg, if(kind == :assignment, do: :pim_assignments, else: :pim_eligibilities)) do
        list when is_list(list) -> list
        _ -> []
      end

    apply_top(items, query_params["$top"])
  end

  defp execute_batch_item(conn, %{"id" => id, "method" => method, "url" => url})
       when is_binary(url) do
    if String.upcase(to_string(method)) != "GET" do
      %{"id" => id, "status" => 405, "body" => %{"error" => %{"code" => "MethodNotAllowed"}}}
    else
      uri = URI.parse(url)
      path = String.trim_leading(uri.path || "", "/")
      q = URI.decode_query(uri.query || "")

      case path do
        "users" ->
          %{
            "id" => id,
            "status" => 200,
            "body" => %{
              "@odata.context" => "#{odata_authority(conn)}/v1.0/$metadata#users",
              "value" => filter_and_project_users(all_users(), q)
            }
          }

        "users/delta" ->
          token = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

          %{
            "id" => id,
            "status" => 200,
            "body" => %{
              "@odata.context" => "#{odata_authority(conn)}/v1.0/$metadata#users",
              "@odata.deltaLink" => "#{odata_authority(conn)}/v1.0/users/delta?$deltatoken=#{token}",
              "value" => filter_and_project_users(all_users(), q)
            }
          }

        "users/" <> uid ->
          case find_user(URI.decode(uid)) do
            nil -> %{"id" => id, "status" => 404, "body" => %{"error" => %{"code" => "Request_ResourceNotFound"}}}
            u -> %{"id" => id, "status" => 200, "body" => u}
          end

        "servicePrincipals" ->
          %{
            "id" => id,
            "status" => 200,
            "body" => %{
              "@odata.context" => "#{odata_authority(conn)}/v1.0/$metadata#servicePrincipals",
              "value" => apply_top(service_principals(), q["$top"])
            }
          }

        _ ->
          %{"id" => id, "status" => 404, "body" => %{"error" => %{"code" => "NotFound"}}}
      end
    end
  end

  defp execute_batch_item(_conn, item) do
    %{"id" => item["id"] || "0", "status" => 400, "body" => %{"error" => %{"code" => "BadRequest"}}}
  end

  defp read_json_body(conn) do
    case conn.body_params do
      %Plug.Conn.Unfetched{} ->
        case Plug.Conn.read_body(conn) do
          {:ok, raw, _conn} ->
            case Jason.decode(raw) do
              {:ok, map} when is_map(map) -> map
              _ -> %{}
            end

          _ ->
            %{}
        end

      map when is_map(map) ->
        map

      _ ->
        %{}
    end
  end

  defp random_guid do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower) |> dash_guid()
  end

  # -- seed registry ----------------------------------------------------------------

  @doc "Graph servicePrincipal objects served by /v1.0/servicePrincipals."
  def service_principals do
    case Application.get_env(:smalt, :graph, []) do
      kw when is_list(kw) ->
        case Keyword.get(kw, :service_principals) do
          sps when is_list(sps) and sps != [] -> sps
          _ -> default_sps()
        end

      _ ->
        default_sps()
    end
  end

  @doc "Graph application objects served by /v1.0/applications."
  def applications do
    Enum.map(service_principals(), fn sp ->
      %{
        "id" => sp["appId"] |> console_app_id(),
        "appId" => sp["appId"],
        "displayName" => sp["displayName"],
        "signInAudience" => "AzureADMultipleOrgs",
        "identifierUris" => [],
        "requiredResourceAccess" => []
      }
    end)
  end

  defp console_app_id(@sts_mint_app_id), do: @console_app_id
  defp console_app_id(app_id) when is_binary(app_id), do: deterministic_app_id(app_id)

  # Deterministic derived GUID (app registrations need their own object id);
  # md5-of-appId keeps the listing stable across restarts without storing it.
  defp deterministic_app_id(app_id) do
    :md5 |> :crypto.hash(app_id) |> Base.encode16(case: :lower) |> dash_guid()
  end

  defp dash_guid(hex32) do
    <<a::binary-size(8), b::binary-size(4), c::binary-size(4), d::binary-size(4), e::binary-size(12)>> =
      hex32

    "#{a}-#{b}-#{c}-#{d}-#{e}"
  end

  # Default seed: the identity the emulator STS mints for — the portal's
  # workspace-console service principal (appId == the STS mint appid).
  defp default_sps do
    [
      %{
        "id" => @console_sp_id,
        "appId" => @sts_mint_app_id,
        "displayName" => "workspace-console",
        "servicePrincipalType" => "Application",
        "accountEnabled" => true,
        "appOwnerOrganizationId" => @sts_mint_app_id,
        "appRoles" => []
      }
    ]
  end
end
