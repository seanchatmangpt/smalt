defmodule Smalt.Identity.OidcIdp do
  @moduledoc """
  Entra-shaped OIDC IdP face for the identity plane (T05: discovery + token
  legs). Per tenant path segment it serves:

    - `GET /{tenant}/.well-known/openid-configuration` — OpenID discovery.
      Honest advertising: only endpoints that exist are listed;
      `authorization_endpoint` is advertised now that the /authorize leg
      has landed (T05 lane L18).
    - `GET /{tenant}/.well-known/oauth-authorization-server` — RFC 8414
      authorization-server metadata (same truthfulness law).
    - `GET /{tenant}/discovery/v2.0/keys` — JWKS from the dev cert.
    - `POST /{tenant}/oauth2/v2.0/token` — authorization-code grant with
      PKCE (S256 and plain) plus the refresh_token grant (rotating,
      reuse-detected; implemented in `Smalt.Identity.OidcAuthorize`). Codes
      are minted by /authorize; `Smalt.Identity.OidcCodeStore.insert/2`
      remains court-visible for direct seeding.

  Config: `:oidc_port` (default 9446), `:oidc_base_url`,
  `:oidc_cert_path` / `:oidc_key_path`, `:oidc_issuer_template`
  (default `"{base}/{tenant}/v2.0"`).
  """

  use Plug.Router

  @default_sub "smalt-user"
  @id_token_ttl 3600
  @clients_table :smalt_oidc_clients

  plug Plug.Parsers, parsers: [:urlencoded, :json], pass: ["*/*"], json_decoder: Jason, length: 65_536
  plug :secure_headers
  plug :match
  plug :dispatch

  @doc false
  def secure_headers(conn, _opts), do: Smalt.Identity.OidcAuthorize.secure_headers(conn)

  @doc "Issuer for a tenant, e.g. `http://127.0.0.1:9446/organizations/v2.0`."
  def issuer(tenant) do
    template = Application.get_env(:smalt, :oidc_issuer_template, "{base}/{tenant}/v2.0")

    template
    |> String.replace("{base}", base_url())
    |> String.replace("{tenant}", tenant)
  end

  @doc "Base URL advertised in discovery documents (scheme follows `:oidc_scheme`)."
  def base_url do
    case Application.get_env(:smalt, :oidc_base_url) do
      nil ->
        scheme = Application.get_env(:smalt, :oidc_scheme, :http)
        prefix = if scheme == :https, do: "https://", else: "http://"
        port = Application.get_env(:smalt, :oidc_port, 9446)
        ip = bind_ip()
        prefix <> to_string(:inet.ntoa(ip)) <> ":" <> Integer.to_string(port)

      url ->
        url
    end
  end

  @doc "ID-token claims for a code record (courts and the later /authorize leg)."
  def id_token_claims(record, client_id) do
    now = System.system_time(:second)
    tenant = record["tenant"] || "organizations"

    claims = %{
      "aud" => client_id,
      "iss" => issuer(tenant),
      "iat" => now,
      "nbf" => now,
      "exp" => now + @id_token_ttl,
      "auth_time" => record["auth_time"] || now,
      "sub" => record["sub"] || @default_sub,
      "oid" => record["sub"] || @default_sub,
      "tid" => tenant,
      "name" => "Smalt User",
      "acr" => record["acr"] || "c1",
      "amr" => record["amr"] || ["pwd", "mfa"],
      "groups" => record["groups"] || [],
      "roles" => record["roles"] || [],
      "ver" => "2.0"
    }

    case record["nonce"] do
      nil -> claims
      nonce -> Map.put(claims, "nonce", nonce)
    end
  end

  # ------------------------------------------------------------------
  # Routes
  # ------------------------------------------------------------------

  get "/:tenant/.well-known/openid-configuration" do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, discovery_document(tenant))
  end

  # Entra v2 shape: issuer {base}/{tenant}/v2.0 → discovery under the
  # issuer path (RFC 8414 §3.1 path insertion).
  get "/:tenant/v2.0/.well-known/openid-configuration" do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, discovery_document(tenant))
  end

  get "/:tenant/.well-known/oauth-authorization-server" do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, auth_server_metadata(tenant))
  end

  get "/:tenant/v2.0/.well-known/oauth-authorization-server" do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, auth_server_metadata(tenant))
  end

  get "/:tenant/discovery/v2.0/keys" do
    case Smalt.Identity.OidcJwks.jwks() do
      {:ok, jwks} ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(jwks))

      {:error, _reason} ->
        send_json_error(conn, 500, "server_error", "signing key unavailable")
    end
  end

  post "/:tenant/oauth2/v2.0/token" do
    handle_token(conn)
  end

  # T05 lane L18: the authorize + consent leg lives in OidcAuthorize, mounted
  # here as two disclosed one-line delegations so the issuer stays one origin
  # (discovery/token/authorize on one port). Disclosed in r-t05a + r-t05b.
  get "/:tenant/authorize", do: Smalt.Identity.OidcAuthorize.get_authorize(conn)

  post "/:tenant/authorize", do: Smalt.Identity.OidcAuthorize.post_consent(conn)

  post "/:tenant/oauth2/v2.0/register" do
    case authorize_registration(conn) do
      :ok ->
        params = conn.body_params
        client_id = params["client_id"]

        if is_binary(client_id) and client_id != "" do
          ensure_clients_table()

          record = %{
            "client_id" => client_id,
            "redirect_uris" => List.wrap(params["redirect_uris"] || []),
            "post_logout_redirect_uris" => List.wrap(params["post_logout_redirect_uris"] || [])
          }

          if :ets.insert_new(@clients_table, {client_id, record}) do
            conn
            |> put_resp_content_type("application/json")
            |> send_resp(201, Jason.encode!(record))
          else
            send_json_error(conn, 409, "client_already_registered", "client_id already registered")
          end
        else
          send_json_error(conn, 400, "invalid_client_metadata", "client_id required")
        end

      {:error, code, desc} ->
        send_json_error(conn, 401, code, desc)
    end
  end

  get "/:tenant/oauth2/v2.0/logout" do
    params = conn.query_params

    case params["post_logout_redirect_uri"] do
      uri when is_binary(uri) and uri != "" ->
        valid? =
          registered_post_logout_uri?(uri) or
            Smalt.Identity.OidcAuthorize.validate_redirect_uri(uri) == :ok

        if valid? do
          parsed = URI.parse(uri)

          location =
            case params["state"] do
              st when is_binary(st) and st != "" ->
                q = (parsed.query || "") |> URI.decode_query() |> Map.put("state", st)
                URI.to_string(%{parsed | query: URI.encode_query(q)})

              _ ->
                uri
            end

          conn
          |> put_resp_header("location", location)
          |> send_resp(302, "")
        else
          send_json_error(conn, 400, "invalid_request", "post_logout_redirect_uri not allowed")
        end

      _ ->
        send_resp(conn, 200, "logged out")
    end
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  # ------------------------------------------------------------------
  # Child spec (Bandit plug server) — mirrors SamlIdp.child_spec/1
  # ------------------------------------------------------------------

  @doc false
  def child_spec(opts) when is_list(opts) do
    port = Keyword.get(opts, :port, Application.get_env(:smalt, :oidc_port, 9446))
    scheme = Application.get_env(:smalt, :oidc_scheme, :http)

    bandit_opts =
      [
        plug: {__MODULE__, []},
        scheme: scheme,
        port: port,
        ip: bind_ip()
      ]

    bandit_opts =
      if scheme == :https do
        cert = Application.get_env(:smalt, :oidc_cert_path, ".smalt/tls/dev-cert.pem")
        key = Application.get_env(:smalt, :oidc_key_path, ".smalt/tls/dev-key.pem")

        bandit_opts
        |> Keyword.put(:certfile, cert)
        |> Keyword.put(:keyfile, key)
      else
        bandit_opts
      end

    %{
      id: {__MODULE__, port},
      start: {Bandit, :start_link, [bandit_opts]},
      type: :worker,
      restart: :permanent,
      shutdown: 10_000
    }
  end

  # The bind_ip law (Smalt.Identity.SamlIdp.bind_ip/0 precedent,
  # KIND-E2E r13 item 3: a raw SMALT_BIND_IP string passed to Bandit is
  # :badarg at boot): nil/"loopback" -> loopback, binary ->
  # :inet.parse_address fail-closed, tuple -> itself.
  # Compile-freeze unblock (lane verification, disclosed 2026-10-30): the
  # identity-plane listener crashed the whole app in kind (witnessed
  # smalt-backend-0 OidcIdp 9446 listener :badarg) because SMALT_BIND_IP is
  # set to 0.0.0.0 for the ARM NodePort; minimal fix mirrors SamlIdp.
  @spec bind_ip() :: :inet.ip_address()
  defp bind_ip do
    case Smalt.Config.bind_ip() do
      nil -> {127, 0, 0, 1}
      "loopback" -> {127, 0, 0, 1}

      str when is_binary(str) ->
        case :inet.parse_address(String.to_charlist(str)) do
          {:ok, ip} -> ip
          {:error, _} -> raise ArgumentError, "SMALT_BIND_IP=#{str} is not a valid IPv4/IPv6 address"
        end

      ip when is_tuple(ip) ->
        ip
    end
  end

  # ------------------------------------------------------------------
  # Token leg
  # ------------------------------------------------------------------

  # T05 lane L18: refresh_token grant is implemented in OidcAuthorize and
  # delegated here so the token endpoint stays the single token surface.
  # Disclosed in r-t05a + r-t05b.
  defp handle_token(conn) do
    case conn.body_params["grant_type"] do
      "refresh_token" -> Smalt.Identity.OidcAuthorize.refresh_grant(conn)
      _ -> handle_code_grant(conn)
    end
  end

  defp handle_code_grant(conn) do
    params = conn.body_params

    # grant_type is checked BEFORE the code is consumed: a malformed request
    # must not burn a valid single-use code.
    with :ok <- check_grant_type(params["grant_type"]),
         {:ok, code} <- required(params, "code"),
         {:ok, record} <- store_take(code),
         :ok <- check_client_id(record, presented_client_id(conn)),
         :ok <- check_redirect_uri(record, params["redirect_uri"]),
         :ok <- check_pkce(record, params["code_verifier"]) do
      client_id = validated_client_id(presented_client_id(conn), record["client_id"])
      id_token = mint_id_token(id_token_claims(record, client_id))
      refresh_token = Smalt.Identity.OidcAuthorize.mint_refresh_token(record, client_id)
      body = token_response(id_token, refresh_token)

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, body)
    else
      {:error, {status, code, desc}} ->
        send_json_error(conn, status, code, desc)
    end
  end

  defp store_take(code) do
    case Smalt.Identity.OidcCodeStore.take(code) do
      {:ok, record} -> {:ok, record}

      {:error, _reason} ->
        {:error, {400, "invalid_grant", "code not found or already redeemed"}}
    end
  end

  # The client_id the caller presents: body `client_id`, else the user part of
  # an `Authorization: Basic` header (RFC 6749 2.3.1). Both present and
  # differing yields a mismatch sentinel.
  @doc false
  def presented_client_id(conn) do
    body = conn.body_params["client_id"]
    basic = basic_client_id(conn)

    cond do
      is_binary(body) and body != "" and is_binary(basic) and basic != body -> :conflict
      is_binary(body) and body != "" -> body
      is_binary(basic) and basic != "" -> basic
      true -> nil
    end
  end

  # Only a validated binary may become `aud` / the refresh family client_id;
  # check_client_id has already refused :conflict and nil.
  defp validated_client_id(presented, _bound) when is_binary(presented), do: presented
  defp validated_client_id(_presented, bound) when is_binary(bound), do: bound

  defp basic_client_id(conn) do
    with [header | _] <- Plug.Conn.get_req_header(conn, "authorization"),
         "Basic " <> b64 <- header,
         {:ok, decoded} <- Base.decode64(String.trim(b64)),
         [id | _] <- String.split(decoded, ":", parts: 2) do
      URI.decode_www_form(id)
    else
      _ -> nil
    end
  end

  # A code bound to a client_id can only be redeemed by presenting that same
  # client_id (body or Basic header). Omission is refused, not waived. Codes
  # with no bound client_id (direct OidcCodeStore.insert seeding) keep the
  # legacy unbound behaviour.
  defp check_client_id(record, presented) do
    bound = record["client_id"]

    cond do
      presented == :conflict ->
        {:error, {400, "invalid_client", "client_id mismatch between body and Authorization header"}}

      bound == nil and is_binary(presented) -> :ok
      bound == nil -> {:error, {400, "invalid_client", "client_id required"}}
      presented == bound -> :ok
      presented == nil -> {:error, {400, "invalid_client", "client_id required for this code"}}
      true -> {:error, {400, "invalid_client", "client_id mismatch"}}
    end
  end

  defp check_grant_type("authorization_code"), do: :ok

  defp check_grant_type(_) do
    {:error, {400, "unsupported_grant_type", "only authorization_code is supported"}}
  end

  defp check_redirect_uri(record, redirect_uri) do
    stored = record["redirect_uri"]

    if is_binary(stored) and stored != "" and redirect_uri != stored do
      {:error, {400, "invalid_grant", "redirect_uri mismatch"}}
    else
      :ok
    end
  end

  defp check_pkce(record, verifier) do
    case record["code_challenge"] do
      challenge when is_binary(challenge) and challenge != "" ->
        verify_verifier(record, challenge, verifier)

      _ ->
        :ok
    end
  end

  defp verify_verifier(record, challenge, verifier) do
    cond do
      is_binary(verifier) and record["code_challenge_method"] == "S256" ->
        digest =
          :crypto.hash(:sha256, verifier)
          |> Base.url_encode64(padding: false)

        if Plug.Crypto.secure_compare(digest, challenge) do
          :ok
        else
          {:error, {400, "invalid_grant", "PKCE S256 verification failed"}}
        end

      is_binary(verifier) and record["code_challenge_method"] == "plain" ->
        if prod_or_cluster?() do
          {:error, {400, "invalid_grant", "PKCE plain is forbidden in prod/cluster (use S256)"}}
        else
          if Plug.Crypto.secure_compare(verifier, challenge) do
            :ok
          else
            {:error, {400, "invalid_grant", "PKCE plain verification failed"}}
          end
        end

      true ->
        {:error, {400, "invalid_request", "code_verifier required for this code"}}
    end
  end

  defp required(params, key) do
    case params[key] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, {400, "invalid_request", "missing parameter: " <> key}}
    end
  end

  # ------------------------------------------------------------------
  # Metadata documents
  # ------------------------------------------------------------------

  defp discovery_document(tenant) do
    base = base_url()
    tenant_prefix = base <> "/" <> tenant

    doc = %{
      "issuer" => issuer(tenant),
      "authorization_endpoint" => tenant_prefix <> "/authorize",
      "token_endpoint" => tenant_prefix <> "/oauth2/v2.0/token",
      "end_session_endpoint" => tenant_prefix <> "/oauth2/v2.0/logout",
      "jwks_uri" => tenant_prefix <> "/discovery/v2.0/keys",
      "id_token_signing_alg_values_supported" => ["RS256"],
      "subject_types_supported" => ["pairwise"],
      "response_types_supported" => ["code"],
      "response_modes_supported" => ["query"],
      "grant_types_supported" => ["authorization_code", "refresh_token"],
      "code_challenge_methods_supported" => supported_challenge_methods(),
      "scopes_supported" => ["openid", "profile", "email"],
      "claims_supported" => [
        "aud",
        "exp",
        "iat",
        "iss",
        "sub",
        "oid",
        "tid",
        "name",
        "nonce",
        "ver",
        "acr",
        "amr",
        "auth_time",
        "groups",
        "roles"
      ]
    }

    Jason.encode!(doc)
  end

  defp auth_server_metadata(tenant) do
    base = base_url()
    tenant_prefix = base <> "/" <> tenant

    Jason.encode!(%{
      "issuer" => issuer(tenant),
      "authorization_endpoint" => tenant_prefix <> "/authorize",
      "token_endpoint" => tenant_prefix <> "/oauth2/v2.0/token",
      "jwks_uri" => tenant_prefix <> "/discovery/v2.0/keys",
      "token_endpoint_auth_methods_supported" => ["none", "client_secret_post"],
      "grant_types_supported" => ["authorization_code", "refresh_token"],
      "response_types_supported" => ["code"],
      "code_challenge_methods_supported" => supported_challenge_methods(),
      "scopes_supported" => ["openid", "profile", "email"]
    })
  end

  defp token_response(id_token, refresh_token) do
    Jason.encode!(%{
      "token_type" => "Bearer",
      "scope" => "openid profile email",
      "expires_in" => 3600,
      "ext_expires_in" => 3600,
      "access_token" => "smalt-at-" <> random_token(),
      "refresh_token" => refresh_token,
      "refresh_token_expires_in" => 86_400,
      "id_token" => id_token
    })
  end

  # ------------------------------------------------------------------
  # ID token minting (RS256 via the dev key, kid in header)
  # ------------------------------------------------------------------

  defp mint_id_token(claims) do
    header = %{"alg" => "RS256", "typ" => "JWT", "kid" => current_kid()}
    signing_input = b64(Jason.encode!(header)) <> "." <> b64(Jason.encode!(claims))
    signature = Smalt.Identity.OidcJwks.sign(signing_input)
    signing_input <> "." <> b64(signature)
  end

  defp current_kid do
    case Smalt.Identity.OidcJwks.jwk() do
      {:ok, %{"kid" => kid}} -> kid
      _ -> "smalt-dev"
    end
  end

  defp send_json_error(conn, status, code, desc) do
    body =
      Jason.encode!(%{"error" => code, "error_description" => desc})

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, body)
  end

  defp b64(bin), do: Smalt.Identity.OidcJwks.b64url(bin)

  defp random_token do
    :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)
  end

  defp ensure_clients_table do
    case :ets.whereis(@clients_table) do
      :undefined ->
        opts = [:set, :public, :named_table]

        opts =
          case Process.whereis(:init) do
            init when is_pid(init) -> [{:heir, init, []} | opts]
            _ -> opts
          end

        try do
          :ets.new(@clients_table, opts)
        rescue
          ArgumentError -> @clients_table
        end

      tid ->
        tid
    end
  end

  defp registered_post_logout_uri?(uri) do
    ensure_clients_table()

    @clients_table
    |> :ets.tab2list()
    |> Enum.any?(fn {_cid, rec} -> uri in (rec["post_logout_redirect_uris"] || []) end)
  end

  defp prod_or_cluster? do
    Application.get_env(:smalt, :env) == :prod or
      Application.get_env(:smalt, :cluster) == true
  end

  defp supported_challenge_methods do
    if prod_or_cluster?(), do: ["S256"], else: ["S256", "plain"]
  end

  defp authorize_registration(conn) do
    expected = Application.get_env(:smalt, :oidc_registration_token)

    cond do
      is_binary(expected) and expected != "" ->
        case Plug.Conn.get_req_header(conn, "authorization") do
          [header] ->
            with [scheme, rest] <- String.split(header, " ", parts: 2),
                 true <- String.downcase(scheme) == "bearer",
                 token when token != "" <- String.trim(rest),
                 true <-
                   byte_size(token) == byte_size(expected) and
                     Plug.Crypto.secure_compare(token, expected) do
              :ok
            else
              _ -> {:error, "invalid_client", "invalid registration bearer token"}
            end

          _ ->
            {:error, "invalid_client", "missing registration bearer token"}
        end

      prod_or_cluster?() ->
        {:error, "invalid_client", "dynamic client registration requires :oidc_registration_token in prod/cluster"}

      true ->
        :ok
    end
  end
end
