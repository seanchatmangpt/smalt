defmodule Smalt.GCP.IAM do
  @moduledoc """
  IAM v1 (serviceAccounts, get/set IamPolicy with etag CAS, testIamPermissions)
  and Resource Manager v3 (projects get/search). State in :persistent_term,
  RMW serialized by `:global.trans/2`.
  """
  alias Smalt.GCP.Identity

  @lock_retries 50

  @roles %{
    "roles/viewer" => ~w(resourcemanager.projects.get iam.serviceAccounts.get iam.serviceAccounts.list),
    "roles/editor" => ~w(resourcemanager.projects.get iam.serviceAccounts.get iam.serviceAccounts.list iam.serviceAccounts.create)
  }

  defp with_lock(key, fun) do
    case :global.trans({{__MODULE__, key}, self()}, fun, [node()], @lock_retries) do
      :aborted -> {:error, :aborted}
      result -> result
    end
  end

  def register_project(id, number \\ nil) do
    with_lock({:project, id}, fn ->
      :persistent_term.put({__MODULE__, :project, id}, %{
        "name" => "projects/#{number || :erlang.phash2(id, 900_000_000) + 100_000_000}",
        "projectId" => id,
        "displayName" => id,
        "state" => "ACTIVE",
        "parent" => "organizations/0"
      })

      :ok
    end)
  end

  def projects do
    for {{__MODULE__, :project, _}, v} <- :persistent_term.get(), do: v
  end

  def create_service_account(project, account_id) do
    email = "#{account_id}@#{project}.iam.gserviceaccount.com"

    with_lock({:sa, email}, fn ->
      sa = %{
        "name" => "projects/#{project}/serviceAccounts/#{email}",
        "email" => email,
        "projectId" => project,
        "uniqueId" => Integer.to_string(:erlang.phash2(email, 4_294_967_296)),
        "displayName" => account_id
      }

      :persistent_term.put({__MODULE__, :sa, email}, sa)
      sa
    end)
  end

  def get_policy(resource) do
    :persistent_term.get({__MODULE__, :policy, resource}, nil) || with_etag(%{"version" => 1, "bindings" => []})
  end

  defp with_etag(p) do
    etag = :crypto.hash(:sha256, :erlang.term_to_binary(p["bindings"])) |> binary_part(0, 8) |> Base.encode64()
    Map.put(p, "etag", etag)
  end

  @doc "CAS set: {:ok, policy} | {:error, :aborted | :invalid_policy}"
  def set_policy(resource, policy) when is_map(policy) do
    bindings = Map.get(policy, "bindings", [])

    if valid_bindings?(bindings) do
      with_lock(resource, fn ->
        cur = get_policy(resource)
        etag = Map.get(policy, "etag")

        if etag == nil or etag == cur["etag"] do
          version = Map.get(policy, "version", 1)
          new = with_etag(%{"version" => version, "bindings" => bindings})
          :persistent_term.put({__MODULE__, :policy, resource}, new)
          {:ok, new}
        else
          {:error, :aborted}
        end
      end)
    else
      {:error, :invalid_policy}
    end
  end

  def set_policy(_resource, _policy), do: {:error, :invalid_policy}

  defp valid_bindings?(bindings) when is_list(bindings) do
    Enum.all?(bindings, fn
      %{"role" => role} = b when is_binary(role) and role != "" ->
        case Map.get(b, "members") do
          nil -> true
          ms when is_list(ms) -> Enum.all?(ms, &(is_binary(&1) and &1 != ""))
          _ -> false
        end

      _ ->
        false
    end)
  end

  defp valid_bindings?(_), do: false

  def test_permissions(resource, perms, member) when is_list(perms) do
    bindings =
      case get_policy(resource)["bindings"] do
        bs when is_list(bs) -> bs
        _ -> []
      end

    granted =
      for %{"role" => role} = b <- bindings,
          is_binary(role),
          members = Map.get(b, "members"),
          is_list(members),
          member in members,
          p <- Map.get(@roles, role, []),
          do: p

    Enum.filter(perms, &(&1 in granted))
  end

  def err(conn, status, code, msg),
    do: Identity.json(conn, status, %{error: %{code: status, message: msg, status: code}})

  ## ---- dispatch (host already resolved by Router) ----

  def serve(conn, :iam, ["v1", "projects", proj, "serviceAccounts"]) do
    case conn.method do
      "POST" ->
        id = conn.body_params["accountId"]

        if is_binary(id) and String.trim(id) != "" do
          case create_service_account(proj, id) do
            {:error, :aborted} ->
              err(conn, 409, "ABORTED", "Concurrent update conflict. Please retry.")

            sa ->
              Identity.json(conn, 200, sa)
          end
        else
          err(conn, 400, "INVALID_ARGUMENT", "accountId required")
        end

      _ ->
        accts = for {{__MODULE__, :sa, _}, %{"projectId" => ^proj} = v} <- :persistent_term.get(), do: v
        Identity.json(conn, 200, %{"accounts" => accts})
    end
  end

  def serve(conn, :iam, ["v1", "projects", proj, "serviceAccounts", rest]) do
    {email, action} = split_action(rest)

    case {conn.method, action, :persistent_term.get({__MODULE__, :sa, email}, nil)} do
      {_, _, %{"projectId" => ^proj} = sa} ->
        case {conn.method, action} do
          {"GET", nil} -> Identity.json(conn, 200, sa)
          {"POST", "getIamPolicy"} -> Identity.json(conn, 200, get_policy("sa:#{proj}/#{email}"))
          {"POST", "setIamPolicy"} -> do_set(conn, "sa:#{proj}/#{email}")
          {"POST", "testIamPermissions"} -> do_test(conn, "sa:#{proj}/#{email}")
          _ -> err(conn, 404, "NOT_FOUND", "no such method")
        end

      _ ->
        err(conn, 404, "NOT_FOUND", "Unknown service account")
    end
  end

  def serve(conn, :crm, ["v3", "projects:search"]) do
    Identity.json(conn, 200, %{"projects" => projects()})
  end

  def serve(conn, :crm, ["v3", "projects", rest]) do
    {id, action} = split_action(rest)

    case {action, :persistent_term.get({__MODULE__, :project, id}, nil)} do
      {_, nil} -> err(conn, 403, "PERMISSION_DENIED", "Permission denied on resource project #{id}.")
      {nil, p} -> Identity.json(conn, 200, p)
      {"getIamPolicy", _} -> Identity.json(conn, 200, get_policy("project:#{id}"))
      {"setIamPolicy", _} -> do_set(conn, "project:#{id}")
      {"testIamPermissions", _} -> do_test(conn, "project:#{id}")
      _ -> err(conn, 404, "NOT_FOUND", "no such method")
    end
  end

  def serve(conn, _, _), do: err(conn, 404, "NOT_FOUND", "Method not found.")

  defp split_action(seg) do
    case String.split(seg, ":", parts: 2) do
      [a, b] -> {a, b}
      [a] -> {a, nil}
    end
  end

  defp do_set(conn, res) do
    policy =
      case Map.get(conn.body_params, "policy") do
        nil -> %{}
        p -> p
      end

    case set_policy(res, policy) do
      {:ok, p} -> Identity.json(conn, 200, p)
      {:error, :invalid_policy} -> err(conn, 400, "INVALID_ARGUMENT", "Invalid IAM policy bindings.")
      {:error, :aborted} -> err(conn, 409, "ABORTED", "There were concurrent policy changes. Please retry the whole read-modify-write with exponential backoff.")
    end
  end

  defp do_test(conn, res) do
    member = conn.params["member"] || conn.body_params["member"] || ""

    case Map.get(conn.body_params, "permissions") do
      nil ->
        Identity.json(conn, 200, %{"permissions" => []})

      perms when is_list(perms) ->
        Identity.json(conn, 200, %{"permissions" => test_permissions(res, perms, member)})

      _ ->
        err(conn, 400, "INVALID_ARGUMENT", "permissions must be a list")
    end
  end
end
