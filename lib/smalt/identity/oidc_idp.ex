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

      nil ->
        if prod_or_cluster?() or Application.get_env(:smalt, :oidc_require_pkce, false) == true do
          {:error, {400, "invalid_grant", "PKCE code_challenge is required"}}
        else
          :ok
        end

      _ ->
        {:error, {400, "invalid_grant", "invalid PKCE code_challenge"}}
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

      not prod_or_cluster?() and
          Application.get_env(:smalt, :oidc_allow_unauthenticated_registration, false) == true and
          loopback_peer?(conn) ->
        :ok

      true ->
        {:error, "invalid_client", "dynamic client registration requires :oidc_registration_token"}
    end
  end

  defp loopback_peer?(conn) do
    case conn.remote_ip do
      {127, _, _, _} -> true
      {0, 0, 0, 0, 0, 0, 0, 1} -> true
      _ -> false
    end
  end
end

defmodule Smalt.Identity.OidcJwks do
  @moduledoc """
  JWKS face for the OIDC IdP: loads the dev RSA key pair
  (`.smalt/tls/dev-key.pem` / `dev-cert.pem` — same material the SAML IdP
  uses) and renders a single-key `keys` document (`kty RSA`, `n`, `e`, `kid`,
  `use sig`, `alg RS256`).

  `kid` is SHA-256 over the DER RSAPublicKey, base64url unpadded. Key
  material is loaded lazily and cached in `:persistent_term` (same law as
  `Smalt.Security.ReceiptSigner` and `Smalt.Identity.SamlIdp`).
  """

  @key_ref {__MODULE__, :key_material}

  @doc """
  Returns `{:ok, jwk}` — a single JWK map for the dev key — or
  `{:error, reason}` when the PEM files are missing/unreadable.
  """
  @spec jwk() :: %{optional(String.t()) => String.t()} | {:error, term}
  def jwk do
    case key_material() do
      {:ok, material} -> {:ok, material.jwk}
      error -> error
    end
  end

  @doc "Full JWKS document: `%{\"keys\" => [jwk]}`."
  @spec jwks() :: {:ok, map()} | {:error, term}
  def jwks do
    case jwk() do
      {:ok, jwk} -> {:ok, %{"keys" => [jwk]}}
      error -> error
    end
  end

  @doc """
  Signs the JWS compact serialization `signing_input` (RSA-SHA256) with the
  dev private key. Byte-shape mirrors `Smalt.Security.ReceiptSigner.sign/1`
  but carries `kid` in the header — ReceiptSigner's fixed header
  (`%{"alg" => "RS256", "typ" => "JWT"}`) has no `kid`, and a JWKS-verifying
  client needs it.
  """
  @spec sign(binary()) :: binary()
  def sign(signing_input) when is_binary(signing_input) do
    {:ok, material} = key_material()
    :public_key.sign(signing_input, :sha256, material.private)
  end

  @doc "base64url, no padding."
  @spec b64url(binary()) :: String.t()
  def b64url(binary), do: Base.url_encode64(binary, padding: false)

  ## Internals

  defp key_material do
    case :persistent_term.get(@key_ref, :missing) do
      :missing -> load_and_cache()
      material -> {:ok, material}
    end
  end

  defp load_and_cache do
    cert_path = Application.get_env(:smalt, :oidc_cert_path, ".smalt/tls/dev-cert.pem")
    key_path = Application.get_env(:smalt, :oidc_key_path, ".smalt/tls/dev-key.pem")

    with {:ok, cert_pem} <- File.read(cert_path),
         {:ok, key_pem} <- File.read(key_path),
         {:ok, private} <- decode_private_key(key_pem),
         {:ok, cert_der} <- first_cert_der(cert_pem),
         {:ok, jwk} <- jwk_from_private(private, cert_der) do
      material = %{private: private, jwk: jwk}
      :persistent_term.put(@key_ref, material)
      {:ok, material}
    end
  end

  defp decode_private_key(pem) do
    case :public_key.pem_decode(pem) do
      [entry | _] ->
        case :public_key.pem_entry_decode(entry) do
          {:RSAPrivateKey, _v, n, e, _d, _p, _q, _dp, _dq, _qi, _other} = key
          when is_integer(n) and is_integer(e) ->
            {:ok, key}

          other ->
            # EC or wrapped key: not usable for RS256 here.
            {:error, {:unsupported_key, elem(other, 0)}}
        end

      [] ->
        {:error, :no_pem_entries}
    end
  rescue
    e -> {:error, {:key_decode_failed, Exception.message(e)}}
  end

  defp first_cert_der(pem) do
    entries = :public_key.pem_decode(pem)

    case Enum.find(entries, fn {type, _der, _not_encrypted} -> type == :Certificate end) do
      {_, der, _} ->
        _ = :public_key.pem_entry_decode({:Certificate, der, :not_encrypted})
        {:ok, der}

      nil ->
        {:error, :no_certificate}
    end
  rescue
    e -> {:error, {:cert_decode_failed, Exception.message(e)}}
  end

  # RSAPrivateKey record: version(1), modulus(2), publicExponent(3) — same
  # element positions ReceiptSigner.derive_public/1 relies on.
  defp jwk_from_private(private, cert_der) do
    n = elem(private, 2)
    e = elem(private, 3)

    rsa_pub_der = :public_key.der_encode(:RSAPublicKey, {:RSAPublicKey, n, e})
    kid = Base.url_encode64(:crypto.hash(:sha256, rsa_pub_der), padding: false)
    _unused = cert_der

    {:ok,
     %{
       "kty" => "RSA",
       "use" => "sig",
       "alg" => "RS256",
       "kid" => kid,
       "n" => b64url(int_to_bytes(n)),
       "e" => b64url(int_to_bytes(e))
     }}
  end

  defp int_to_bytes(int) when int > 0 do
    int
    |> :binary.encode_unsigned()
  end

  defp int_to_bytes(int) when int < 0 do
    int
    |> abs()
    |> :binary.encode_unsigned()
  end
end

defmodule Smalt.Identity.OidcCodeStore do
  @moduledoc """
  Lazy shadow ETS store for issued-but-unredeemed authorization codes
  (T05 scope: /authorize lands in a later lane; codes are seeded directly
  through `insert/2` — court-visible, honest standing).

  The table is created lazily under a :global trans lock and uses
  `heir: :init` so codes survive the death of the creating process.
  Single-use is atomic via `:ets.take`.

  Codes expire: each record carries `inserted_at` / `expires_at` (unix
  seconds; TTL from `config :smalt, :oidc_code_ttl`, default 600). An expired
  code is indistinguishable from an unknown one on `take/2` / `peek/2`.
  Every insert lazily sweeps expired rows (bounded per call) and enforces a
  hard cap (`config :smalt, :oidc_code_max`, default 10_000) by evicting the
  oldest rows.

  The clock is injectable: `now` may be an integer (unix seconds) or a
  0-arity fun; default `System.system_time(:second)`.
  """

  @table :smalt_oidc_codes
  @default_ttl 600
  @default_max 10_000
  @sweep_batch 1_000

  @doc """
  Seeds an authorization code. `attrs` carries `client_id`, `redirect_uri`,
  optional `code_challenge` / `code_challenge_method` ("S256" or "plain"),
  `sub`, `tenant`, `nonce`. `opts`: `:now` (integer | fun), `:ttl`, `:max`.
  """
  @spec insert(String.t(), map(), keyword()) :: :ok
  def insert(code, attrs, opts \\ []) when is_binary(code) and byte_size(code) > 0 do
    ensure_table()
    now = resolve_now(Keyword.get(opts, :now))
    ttl = Keyword.get(opts, :ttl) || Application.get_env(:smalt, :oidc_code_ttl, @default_ttl)
    max = Keyword.get(opts, :max) || Application.get_env(:smalt, :oidc_code_max, @default_max)

    sweep_expired(now)

    record =
      attrs
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.merge(%{
        "code" => code,
        "inserted_at" => now,
        "expires_at" => now + ttl,
        "used" => false
      })

    :ets.insert(@table, {code, record})
    enforce_cap(max)
    :ok
  end

  @doc """
  Atomically consumes a code (take-and-delete, single-use).
  Returns `{:ok, record}` or `{:error, :unknown_code}` (also for expired).
  """
  @spec take(String.t(), integer() | (-> integer()) | nil) ::
          {:ok, map()} | {:error, :unknown_code}
  def take(code, now \\ nil) when is_binary(code) do
    ensure_table()
    now = resolve_now(now)

    case :ets.take(@table, code) do
      [{^code, record}] -> if live?(record, now), do: {:ok, record}, else: {:error, :unknown_code}
      [] -> {:error, :unknown_code}
    end
  end

  @doc """
  Non-destructive peek (courts and diagnostics; never consumes).
  """
  @spec peek(String.t(), integer() | (-> integer()) | nil) ::
          {:ok, map()} | {:error, :unknown_code}
  def peek(code, now \\ nil) when is_binary(code) do
    ensure_table()
    now = resolve_now(now)

    case :ets.lookup(@table, code) do
      [{^code, record}] -> if live?(record, now), do: {:ok, record}, else: {:error, :unknown_code}
      [] -> {:error, :unknown_code}
    end
  end

  @doc "Number of stored codes (including not-yet-swept expired rows)."
  @spec count() :: non_neg_integer()
  def count do
    ensure_table()
    :ets.info(@table, :size)
  end

  defp live?(%{"expires_at" => exp}, now) when is_integer(exp), do: now < exp
  defp live?(_record, _now), do: false

  defp resolve_now(nil) do
    case Application.get_env(:smalt, :oidc_now_fun) do
      f when is_function(f, 0) -> f.()
      _ -> System.system_time(:second)
    end
  end

  defp resolve_now(n) when is_integer(n), do: n
  defp resolve_now(f) when is_function(f, 0), do: f.()

  # Bounded lazy sweep: delete up to @sweep_batch expired rows.
  defp sweep_expired(now) do
    ms = [{{:_, %{"expires_at" => :"$1"}}, [{:<, :"$1", now}], [true]}]

    case :ets.select(@table, ms |> Enum.map(fn {h, g, _} -> {h, g, [:"$_"]} end), @sweep_batch) do
      {rows, _cont} -> Enum.each(rows, fn {k, _} -> :ets.delete(@table, k) end)
      :"$end_of_table" -> :ok
    end
  end

  # Hard cap: evict oldest by inserted_at until size <= max.
  defp enforce_cap(max) do
    size = :ets.info(@table, :size)

    if size > max do
      @table
      |> :ets.tab2list()
      |> Enum.sort_by(fn {_k, r} -> Map.get(r, "inserted_at", 0) end)
      |> Enum.take(size - max)
      |> Enum.each(fn {k, _} -> :ets.delete(@table, k) end)
    end

    :ok
  end

  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      create_table()
    end
  end

  defp create_table do
    :global.trans({{__MODULE__, :table_lock}, node()}, fn ->
      if :ets.whereis(@table) == :undefined do
        # `{:heir, :init, nil}` (atom shorthand) is refused by erts-17.1
        # option validation ("invalid options"); the same semantics — heir
        # to the init process — hold by handing the real pid.
        opts = [
          :named_table,
          :public,
          :set,
          {:read_concurrency, true}
        ]

        opts =
          case Process.whereis(:init) do
            init when is_pid(init) -> [{:heir, init, []} | opts]
            _ -> opts
          end

        try do
          :ets.new(@table, opts)
        rescue
          ArgumentError -> :ok
        end
      end
    end)

    :ok
  end
end
