defmodule Smalt.GCP.Identity do
  @moduledoc """
  GCP identity plane: OAuth2 token endpoint (jwt-bearer + refresh-less
  client grants), tokeninfo, and the GCE metadata server. Stateless tokens:
  `ya29.<RS256 JWS>` signed by a per-VM RSA key, so tokeninfo verifies by
  signature, not by a table.
  """
  import Plug.Conn
  require Logger

  @token_uri "https://oauth2.googleapis.com/token"
  @ttl 3600
  @default_sa "default@smalt-local.iam.gserviceaccount.com"

  def token_uri, do: @token_uri

  def key do
    case :persistent_term.get({__MODULE__, :key}, nil) do
      nil ->
        case :global.trans(
               {{__MODULE__, :key}, self()},
               fn ->
                 case :persistent_term.get({__MODULE__, :key}, nil) do
                   nil ->
                     k = JOSE.JWK.generate_key({:rsa, 2048})
                     :persistent_term.put({__MODULE__, :key}, k)
                     k

                   k ->
                     k
                 end
               end,
               [node() | Node.list()],
               5
             ) do
          :aborted ->
            raise "Smalt.GCP.Identity: lock contended while initializing signing key"

          k ->
            k
        end

      k ->
        k
    end
  end

  @doc "Register a service account's public key PEM (for jwt-bearer verification)."
  def register_service_account(email, public_pem) when is_binary(email) do
    :persistent_term.put({__MODULE__, :sa, email}, JOSE.JWK.from_pem(public_pem))
    :ok
  end

  def mint(email, scope, ttl \\ @ttl) do
    now = System.os_time(:second)

    claims = %{
      "iss" => "https://accounts.google.com",
      "sub" => email,
      "email" => email,
      "azp" => email,
      "aud" => email,
      "scope" => scope,
      "iat" => now,
      "exp" => now + ttl
    }

    {_, jws} = JOSE.JWT.sign(key(), %{"alg" => "RS256", "typ" => "JWT"}, claims) |> JOSE.JWS.compact()
    %{access_token: "ya29." <> jws, expires_in: ttl, token_type: "Bearer", scope: scope}
  end

  def mint_identity(email, audience) do
    now = System.os_time(:second)

    claims = %{
      "iss" => "https://accounts.google.com",
      "sub" => email,
      "email" => email,
      "email_verified" => true,
      "aud" => audience,
      "iat" => now,
      "exp" => now + @ttl
    }

    {_, jws} = JOSE.JWT.sign(key(), %{"alg" => "RS256", "typ" => "JWT"}, claims) |> JOSE.JWS.compact()
    jws
  end

  @doc "Verify a `ya29.` access token. {:ok, claims} | {:error, reason}"
  def verify("ya29." <> jws) do
    with {true, %JOSE.JWT{fields: f}, _} <- safe_verify(key(), jws),
         true <- is_integer(f["exp"]),
         true <- f["exp"] > System.os_time(:second) || {:error, :expired} do
      {:ok, f}
    else
      {:error, _} = e -> e
      _ -> {:error, :invalid_token}
    end
  end

  def verify(_), do: {:error, :invalid_token}

  defp safe_verify(jwk, jws) do
    case JOSE.JWT.verify_strict(jwk, ["RS256"], jws) do
      {true, _, _} = ok -> ok
      _ -> :error
    end
  rescue
    e in [ArgumentError, FunctionClauseError, MatchError, CaseClauseError] ->
      Logger.debug("gcp identity: JWT verify rejected: #{e.__struct__}")
      :error

    e ->
      Logger.warning("gcp identity: unexpected JWT verify error: #{e.__struct__}")
      :error
  catch
    kind, reason ->
      Logger.warning("gcp identity: JWT verify #{kind}: #{Smalt.SafeLog.reason_class(reason)}")
      :error
  end

  ## ---- OAuth2 token endpoint ----

  def token(conn) do
    {:ok, conn} = ensure_body(conn)
    p = conn.body_params

    case p["grant_type"] do
      "urn:ietf:params:oauth:grant-type:jwt-bearer" -> jwt_bearer(conn, p["assertion"])
      _ -> json(conn, 400, %{error: "unsupported_grant_type", error_description: "Invalid grant_type"})
    end
  end

  defp jwt_bearer(conn, assertion) when is_binary(assertion) do
    with {:ok, email} <- peek_iss(assertion),
         %JOSE.JWK{} = jwk <- :persistent_term.get({__MODULE__, :sa, email}, nil),
         {true, %JOSE.JWT{fields: f}, _} <- safe_verify(jwk, assertion),
         true <- f["iss"] == email,
         true <- f["aud"] == @token_uri,
         true <- is_integer(f["exp"]) and f["exp"] > System.os_time(:second),
         true <- is_binary(f["scope"]) and String.trim(f["scope"]) != "" do
      json(conn, 200, mint(email, f["scope"]))
    else
      _ -> json(conn, 400, %{error: "invalid_grant", error_description: "Invalid JWT Signature."})
    end
  end

  defp jwt_bearer(conn, _),
    do: json(conn, 400, %{error: "invalid_request", error_description: "Missing required parameter: assertion"})

  defp peek_iss(jws) do
    %JOSE.JWT{fields: %{"iss" => iss}} = JOSE.JWT.peek_payload(jws)
    if is_binary(iss) and iss != "", do: {:ok, iss}, else: :error
  rescue
    e in [ArgumentError, FunctionClauseError, MatchError, CaseClauseError] ->
      Logger.debug("gcp identity: unreadable JWT payload: #{e.__struct__}")
      :error

    e ->
      Logger.warning("gcp identity: unexpected peek_iss error: #{e.__struct__}")
      :error
  end

  def tokeninfo(conn) do
    {:ok, conn} = ensure_body(conn)
    t = conn.params["access_token"] || conn.body_params["access_token"]

    case verify(t || "") do
      {:ok, f} ->
        json(conn, 200, %{
          "azp" => f["azp"],
          "aud" => f["aud"],
          "scope" => f["scope"],
          "exp" => Integer.to_string(f["exp"]),
          "expires_in" => Integer.to_string(max(f["exp"] - System.os_time(:second), 0)),
          "email" => f["email"],
          "email_verified" => "true",
          "access_type" => "online"
        })

      _ ->
        json(conn, 400, %{error: "invalid_token", error_description: "Invalid Value"})
    end
  end

  ## ---- GCE metadata server ----

  def metadata(conn, segments) do
    cond do
      get_req_header(conn, "metadata-flavor") != ["Google"] ->
        conn |> put_resp_header("metadata-flavor", "Google") |> send_resp(403, "Missing Metadata-Flavor:Google header.\n")

      true ->
        conn = conn |> fetch_query_params() |> put_resp_header("metadata-flavor", "Google")
        email = Application.get_env(:smalt, :gcp_default_sa, @default_sa)

        case segments do
          ["computeMetadata", "v1"] ->
            text(conn, "instance/\nproject/\n")

          ["computeMetadata", "v1", "instance", "service-accounts", "default", "token"] ->
            t = mint(email, "https://www.googleapis.com/auth/cloud-platform")
            json(conn, 200, %{access_token: t.access_token, expires_in: t.expires_in, token_type: "Bearer"})

          ["computeMetadata", "v1", "instance", "service-accounts", "default", "email"] ->
            text(conn, email)

          ["computeMetadata", "v1", "instance", "service-accounts", "default", "identity"] ->
            case conn.params["audience"] do
              a when is_binary(a) and a != "" -> text(conn, mint_identity(email, a))
              _ -> send_resp(conn, 400, "non-empty audience parameter required\n")
            end

          ["computeMetadata", "v1", "project", "project-id"] ->
            text(conn, Application.get_env(:smalt, :gcp_project_id, "smalt-local"))

          _ ->
            send_resp(conn, 404, "not found\n")
        end
    end
  end

  defp text(conn, body),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(200, body)

  def json(conn, status, body),
    do: conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))

  defp ensure_body(%Plug.Conn{body_params: %Plug.Conn.Unfetched{}} = conn) do
    opts = Plug.Parsers.init(parsers: [:urlencoded, :json], json_decoder: Jason, pass: ["*/*"])
    {:ok, Plug.Parsers.call(fetch_query_params(conn), opts)}
  end

  defp ensure_body(conn), do: {:ok, fetch_query_params(conn)}
end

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

defmodule Smalt.GCP.Router do
  @moduledoc """
  Host-based GCP dialect router. `dialect/1` maps a Host header to a dialect;
  as a Plug, non-GCP hosts pass through untouched (Azure ARM stays default).
  """
  @behaviour Plug
  alias Smalt.GCP.{Identity, IAM}

  def dialect(host) when is_binary(host) do
    case host |> String.split(":") |> hd() |> String.downcase() do
      "oauth2.googleapis.com" -> :oauth2
      "iam.googleapis.com" -> :iam
      "cloudresourcemanager.googleapis.com" -> :crm
      "metadata.google.internal" -> :metadata
      "169.254.169.254" -> :metadata
      _ -> :none
    end
  end

  def init(o), do: o

  def call(conn, _) do
    case dialect(conn.host) do
      :none -> conn
      d -> route(d, conn, conn.path_info) |> Plug.Conn.halt()
    end
  end

  defp route(:oauth2, conn, ["token"]), do: Identity.token(conn)
  defp route(:oauth2, conn, ["tokeninfo"]), do: Identity.tokeninfo(conn)
  defp route(:oauth2, conn, ["v3", "tokeninfo"]), do: Identity.tokeninfo(conn)
  defp route(:metadata, conn, segs), do: Identity.metadata(Plug.Conn.fetch_query_params(conn), segs)
  defp route(d, conn, segs) when d in [:iam, :crm] do
    conn = Plug.Conn.fetch_query_params(conn)

    case Identity.verify(bearer(conn)) do
      {:ok, _} -> IAM.serve(parse(conn), d, segs)
      _ -> IAM.err(conn, 401, "UNAUTHENTICATED", "Request had invalid authentication credentials.")
    end
  end

  defp route(_, conn, _), do: IAM.err(conn, 404, "NOT_FOUND", "Method not found.")

  defp bearer(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bearer " <> t] -> t
      _ -> ""
    end
  end

  defp parse(%{body_params: %Plug.Conn.Unfetched{}} = conn) do
    Plug.Parsers.call(conn, Plug.Parsers.init(parsers: [:json], json_decoder: Jason, pass: ["*/*"]))
  end

  defp parse(conn), do: conn
end
