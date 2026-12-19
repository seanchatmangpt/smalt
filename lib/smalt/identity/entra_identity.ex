defmodule Smalt.Identity.EntraToken do
  @moduledoc """
  Entra JWT verification for the Azure Cache Entra-ID AUTH path (lane S3,
  r16, task (c)) and for courts proving the MSI/ACA mint
  (`Smalt.Identity.AcaIdentity`).

  The real Azure Cache for Redis Entra mechanism: the client obtains an
  Entra access token for the `https://redis.azure.com/` audience (workload
  identity / managed identity / interactive user), then authenticates the
  redis connection with `AUTH <oid> <token>` (2-arg) — or the combined
  `AUTH <user>=<token>` form. `Smalt.DataPlane.RedisWire.Conn` routes a
  JWT-shaped AUTH password here instead of the legacy access-key path.

  Signature verification is mode-gated through `Smalt.Auth.StsKey.signer/0`
  (RS256 by default, legacy HS256 dev mode respected) — a token is admitted
  only when it verifies under the SAME key/mode the emulator's STS mints
  with. Claims law: `exp` in the future, `nbf` in the past (with clock
  skew), and `aud` covering the required audience.
  """

  @default_skew_seconds 60
  @redis_audience_default "https://redis.azure.com/"
  @redis_audiences_default ["https://redis.azure.com/", "https://redis.azure.com"]

  # ------------------------------------------------------------------
  # Shape test (routing only — NEVER admission)
  # ------------------------------------------------------------------

  @doc """
  True when `token` has the JWT shape: three dot-separated base64url
  segments, each non-empty. ROUTING test for the wire's AUTH clause, not
  admission (admission is `verify/2`).
  """
  def jwt?(token) when is_binary(token) do
    case String.split(token, ".", parts: 3) do
      [h, p, s] -> h != "" and p != "" and s != "" and base64url?(h) and base64url?(p) and base64url?(s)
      _ -> false
    end
  end

  def jwt?(_), do: false

  defp base64url?(seg) do
    case Base.url_decode64(seg, padding: false) do
      {:ok, _} -> true
      :error -> false
    end
  end

  # ------------------------------------------------------------------
  # Verify
  # ------------------------------------------------------------------

  @doc """
  Verifies signature + claims of an Entra-shaped JWT minted by the emulator
  STS. `opts`:
    * `:aud`   - required audience (string or list). No default: callers
      name the resource they admit.
    * `:skew`  - clock-skew seconds for exp/nbf (default 60).
    * `:now`   - override the current unix second (courts).

  Returns `{:ok, claims}` or `{:error, :malformed | :bad_signature |
  :expired | :not_yet_valid | :bad_audience}`.
  """
  def verify(token, opts \\ []) when is_binary(token) do
    now = Keyword.get(opts, :now) || System.system_time(:second)
    skew = Keyword.get(opts, :skew, @default_skew_seconds)

    with {:ok, claims} <- signature_ok?(token),
         :ok <- times_ok?(claims, now, skew),
         :ok <- audience_ok?(claims, Keyword.fetch(opts, :aud)) do
      {:ok, claims}
    end
  end

  # A JWT whose signature does not verify is refused BEFORE any claim
  # reason is surfaced (typed single refusal - the token bytes are
  # attacker-controlled, the reason is not).
  defp signature_ok?(token) do
    case Joken.Signer.verify(token, Smalt.Auth.StsKey.signer()) do
      # Joken.Signer.verify/2 shape varies by Joken generation: accept both.
      {:ok, claims, _jws} -> {:ok, claims}
      {:ok, claims} when is_map(claims) -> {:ok, claims}
      {:error, _reason} -> {:error, :bad_signature}
      :error -> {:error, :bad_signature}
    end
  end

  defp times_ok?(claims, now, skew) do
    cond do
      not time_claim_ok?(claims["exp"], fn exp -> exp > now - skew end) ->
        {:error, :expired}

      not time_claim_ok?(claims["nbf"], fn nbf -> nbf <= now + skew end) ->
        {:error, :not_yet_valid}

      true ->
        :ok
    end
  end

  defp time_claim_ok?(nil, _pred), do: true
  defp time_claim_ok?(exp, pred) when is_integer(exp), do: pred.(exp)
  defp time_claim_ok?(_other, _pred), do: false

  defp audience_ok?(_claims, :error), do: :ok

  defp audience_ok?(claims, {:ok, required}) do
    required_list = List.wrap(required)
    token_auds = claims["aud"] |> List.wrap() |> Enum.map(&to_string/1)

    if Enum.any?(token_auds, &(&1 in required_list)) do
      :ok
    else
      {:error, :bad_audience}
    end
  end

  # ------------------------------------------------------------------
  # Redis AUTH path
  # ------------------------------------------------------------------

  @doc """
  The audiences the redis wire admits for AAD token AUTH (the real Azure
  Cache resource, with and without the trailing slash).
  """
  def redis_audiences do
    cfg = Application.get_env(:smalt, :entra_redis, [])

    case Keyword.get(cfg, :audiences) do
      list when is_list(list) and list != [] -> list
      _ -> @redis_audiences_default
    end
  end

  @doc """
  Verifies an Azure-Cache-style redis AUTH token (`<token>` from either
  AUTH wire form) against the redis audience. Returns `{:ok, claims}` or
  `{:error, reason}` — the wire maps every error class to the real Redis
  WRONGPASS refusal.
  """
  def verify_redis_auth(token, opts \\ []) when is_binary(token) do
    opts = Keyword.put_new(opts, :aud, redis_audiences())
    verify(token, opts)
  end

  @doc "The default redis audience (real Azure Cache resource)."
  def redis_audience_default, do: @redis_audience_default
end

defmodule Smalt.Identity.EntraClaims do
  @moduledoc """
  Entra claim-shaping for the consumer contract (lane S3, r16; census row R7).

  The downstream consumer reads EXACTLY the attribute URIs in its claims
  reader's claim-URI map. This module mints those claim
  shapes so the consumer's `mapProfile/authorizationDenial` sees the real
  Entra attribute surface: groups with GUID casing (the consumer lowercases
  for its policy compare), the app-role `role` claim, objectidentifier and
  tenantid (the tid claim scopes the consumer's tenant-fence law:
  `tenant_mismatch` when the minted tenantid differs from the configured
  `ENTRA_TENANT_ID`), `authnmethodsreferences`, and the `groups.link`
  overage signal.

  ## Delegation contract (R7 integration point)

  `SamlIdp.assertion_xml/3` (L16-owned file, read-only for this lane) still
  mints its single `Name="groups"` basic attribute. This module is the
  Entra-shaped shaping the mint path can delegate to; the one-line swap in
  `SamlIdp` is:

      attributes = Smalt.Identity.EntraClaims.attribute_statement_xml(%{})

  `Smalt.Identity.EntraSaml` already mints through this module.

  Config `config :smalt, :entra_identity, ...`:

    * `:tenant_id`  - tenant GUID minted into tenantid (default
      `"11111111-1111-4111-8111-111111111111"`). The consumer lowercases
      and fences on it.
    * `:object_id`  - the user's Entra objectId GUID.
    * `:upn` / `:display_name` / `:email` / `:given_name` / `:surname`
    * `:groups`     - group GUID list (GUID casing preserved; the consumer
      lowercases for its policy compare).
    * `:roles`      - app-role values for the role claim (case preserved;
      the consumer compares `AUTH_ALLOWED_ROLES` verbatim).
    * `:auth_methods` - authnmethodsreferences values (Entra emits
      `http://schemas.microsoft.com/claims/pwd` for password sign-in).
    * `:groups_overage` - when true, mint `groups.link` (the consumer's
      groupsOverage signal; its denial law requires the assertion to carry
      `groups.link` with NO `groups`).
  """

  @displayname_uri "http://schemas.microsoft.com/identity/claims/displayname"
  @name_uri "http://schemas.xmlsoap.org/ws/2005/05/identity/claims/name"
  @email_uri "http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress"
  @givenname_uri "http://schemas.xmlsoap.org/ws/2005/05/identity/claims/givenname"
  @surname_uri "http://schemas.xmlsoap.org/ws/2005/05/identity/claims/surname"
  @objectidentifier_uri "http://schemas.microsoft.com/identity/claims/objectidentifier"
  @tenantid_uri "http://schemas.microsoft.com/identity/claims/tenantid"
  @amr_uri "http://schemas.microsoft.com/claims/authnmethodsreferences"
  @groups_uri "http://schemas.microsoft.com/ws/2008/06/identity/claims/groups"
  @groups_link_uri "http://schemas.microsoft.com/claims/groups.link"
  @role_uri "http://schemas.microsoft.com/ws/2008/06/identity/claims/role"

  @tenant_default "11111111-1111-4111-8111-111111111111"
  @object_default "22222222-2222-4222-8222-222222222222"
  @upn_default "smalt.user@tenanta.example"
  @display_default "Smalt User"
  @email_default "smalt.user@tenanta.example"
  @given_default "Smalt"
  @surname_default "User"
  @groups_default [
    "33333333-3333-4333-8333-333333333331",
    "33333333-3333-4333-8333-333333333332"
  ]
  @roles_default ["Admin"]
  @auth_methods_default ["http://schemas.microsoft.com/claims/pwd"]

  @spec claim_uris() :: %{optional(atom()) => String.t()}
  @doc "The exact claim URIs the consumer reads - mirror of the consumer's claim-URI map."
  def claim_uris do
    %{
      displayname: @displayname_uri,
      name: @name_uri,
      email: @email_uri,
      givenname: @givenname_uri,
      surname: @surname_uri,
      objectidentifier: @objectidentifier_uri,
      tenantid: @tenantid_uri,
      authnmethodsreferences: @amr_uri,
      groups: @groups_uri,
      groups_link: @groups_link_uri,
      role: @role_uri
    }
  end

  @doc """
  Resolves the effective Entra user shape: `opts` overrides over
  `config :smalt, :entra_identity` over defaults. Returns the normalized
  claim-set map used by the SAML attribute mint (`attribute_statement_xml/1`)
  and by the MSI/ACA token face (`Smalt.Identity.AcaIdentity`).
  """
  @spec resolve(keyword()) :: map()
  def resolve(opts \\ []) when is_list(opts) do
    cfg = Application.get_env(:smalt, :entra_identity, [])

    %{
      tenant_id: Keyword.get(cfg, :tenant_id, @tenant_default),
      object_id: Keyword.get(cfg, :object_id, @object_default),
      upn: Keyword.get(cfg, :upn, shape_upn()),
      display_name: Keyword.get(cfg, :display_name, @display_default),
      email: Keyword.get(cfg, :email, @email_default),
      given_name: Keyword.get(cfg, :given_name, @given_default),
      surname: Keyword.get(cfg, :surname, @surname_default),
      groups: Keyword.get(cfg, :groups, @groups_default),
      roles: Keyword.get(cfg, :roles, @roles_default),
      auth_methods: Keyword.get(cfg, :auth_methods, @auth_methods_default),
      groups_overage: Keyword.get(cfg, :groups_overage, false)
    }
    |> merge_overrides(opts)
  end

  defp shape_upn, do: @upn_default

  defp merge_overrides(claims, opts) do
    Enum.reduce(opts, claims, fn
      {k, v}, acc
      when k in [:tenant_id, :object_id, :upn, :display_name, :email, :given_name, :surname] and is_binary(v) ->
        Map.put(acc, k, v)

      {k, v}, acc when k in [:groups, :roles, :auth_methods] and is_list(v) ->
        Map.put(acc, k, v)

      {:groups_overage, v}, acc when is_boolean(v) ->
        Map.put(acc, :groups_overage, v)

      _other, acc ->
        acc
    end)
  end

  @doc """
  The full Entra-shaped `<saml:AttributeStatement>` for the claim set.
  Multi-valued claims (groups, role, authnmethodsreferences) emit ONE
  `<saml:Attribute>` with multiple `<saml:AttributeValue>` children - the
  Entra wire shape node-saml maps to profile arrays.
  """
  @spec attribute_statement_xml(keyword() | map()) :: String.t()
  def attribute_statement_xml(opts \\ [])

  def attribute_statement_xml(opts) when is_list(opts) do
    opts |> resolve() |> attribute_xml()
  end

  def attribute_statement_xml(%{} = claims) do
    attribute_xml(claims)
  end

  defp attribute_xml(claims) do
    inner =
      claims
      |> attribute_list()
      |> Enum.map(&attribute_element/1)
      |> Enum.join()

    "<saml:AttributeStatement>" <> inner <> "</saml:AttributeStatement>"
  end

  @doc """
  The resolved claims as `%{name => values}` bundles (multi-valued claims
  keep all values, order preserved). Empty-valued claims are dropped.
  """
  @spec attribute_list(keyword() | map()) :: [%{name: String.t(), values: [String.t()]}]
  def attribute_list(opts \\ [])

  def attribute_list(opts) when is_list(opts), do: opts |> resolve() |> attribute_list()

  def attribute_list(%{} = claims) do
    Enum.reject(
      [
        %{name: @displayname_uri, values: [claims.display_name]},
        %{name: @name_uri, values: [claims.upn]},
        %{name: @email_uri, values: [claims.email]},
        %{name: @givenname_uri, values: [claims.given_name]},
        %{name: @surname_uri, values: [claims.surname]},
        %{name: @objectidentifier_uri, values: [claims.object_id]},
        %{name: @tenantid_uri, values: [claims.tenant_id]},
        %{name: @amr_uri, values: claims.auth_methods},
        %{name: @groups_uri, values: claims.groups},
        %{name: @groups_link_uri, values: overage_values(claims)},
        %{name: @role_uri, values: claims.roles}
      ],
      fn %{values: values} -> values in [[], nil] end
    )
  end

  defp overage_values(%{groups_overage: true}), do: ["1"]
  defp overage_values(_), do: []

  defp attribute_element(%{name: name, values: values}) do
    children =
      values
      |> Enum.map(&~s(<saml:AttributeValue>#{xml_escape(&1)}</saml:AttributeValue>))
      |> Enum.join()

    ~s(<saml:Attribute Name="#{xml_escape(name)}" NameFormat="urn:oasis:names:tc:SAML:2.0:attrname-format:basic">#{children}</saml:Attribute>)
  end

  defp xml_escape(v) when is_binary(v) do
    v
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end
end

defmodule Smalt.Identity.AcaIdentity do
  @moduledoc """
  Azure Container Apps managed-identity token surface (lane S3, r16; task b,
  census R10-adjacent): the `IDENTITY_ENDPOINT` (`:17001` identity proxy)
  shape ACA injects into every container, so a workload obtains Entra tokens
  from smalt exactly the way @azure/identity `ManagedIdentityCredential` asks
  for them.

  Two wire forms served by the same handler:

    * `GET /?api-version=2019-08-01&resource=<aud>` with header
      `x-identity-header: <IDENTITY_HEADER>` - the ACA / App Service
      2019-08-01 MSI shape (env: IDENTITY_ENDPOINT/IDENTITY_HEADER).
    * `GET /metadata/identity/oauth2/token?api-version=2018-02-01&resource=<aud>`
      with header `Metadata: true` - the IMDS shape (same mint).

  Unknown api-version and missing identity proof are typed 400s (the
  `Smalt.Auth.Imds` admission law). The mint is `Smalt.Auth.StsKey`
  RS256-first with Entra-realistic managed-identity claims (tid = the Entra
  tenant GUID from `Smalt.Identity.EntraClaims`, xms_mirid, string
  expires_on - the real MSI wire shape). Config `config :smalt,
  :aca_identity, ...`: `:identity_header_secret` (exact-match when set; any
  non-empty header admits when unset - the Imds disclosed divergence),
  `:client_id`, `:mi_resource_id`. Port: `config :smalt, :aca_identity_port`
  (default 17001).

  Mounting note (r16): the face is child_spec-ready (Bandit, contained
  port bind NOT yet required - see child_spec/1) but is NOT yet in the
  application supervision tree; courts boot it directly. The one-line
  application.ex child add is the disclosed integration follow-up.
  """

  use Plug.Router

  import Plug.Conn

  alias Smalt.Identity.EntraClaims

  @default_client_id "00000000-0000-0000-0000-000000000004"
  @known_api_versions ["2018-02-01", "2019-08-01"]
  @default_ttl 3600

  plug :fetch_query_params
  plug :match
  plug :dispatch

  get "/" do
    handle_token(conn)
  end

  get "/metadata/identity/oauth2/token" do
    handle_token(conn)
  end

  match _ do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(404, Jason.encode!(%{"error" => "not_found"}))
  end

  # ------------------------------------------------------------------
  # Child spec (Bandit plug server)
  # ------------------------------------------------------------------

  @doc false
  def child_spec(opts) when is_list(opts) do
    port = Keyword.get(opts, :port, Application.get_env(:smalt, :aca_identity_port, 17_001))

    %{
      id: {__MODULE__, port},
      start:
        {Bandit, :start_link,
         [
           [
             plug: {__MODULE__, []},
             scheme: :http,
             port: port,
             ip: Smalt.Config.bind_ip() || {127, 0, 0, 1}
           ]
         ]},
      type: :worker,
      restart: :permanent,
      shutdown: 10_000
    }
  end

  # ------------------------------------------------------------------
  # Token handler (both wire forms)
  # ------------------------------------------------------------------

  def handle_token(conn) do
    cond do
      conn.query_params["api-version"] not in @known_api_versions ->
        msi_error(conn, "invalid api-version (known: 2018-02-01 | 2019-08-01)")

      not identity_admitted?(conn) ->
        msi_error(conn, "x-identity-header required")

      blank?(conn.query_params["resource"]) ->
        msi_error(conn, "resource query parameter required")

      true ->
        respond(conn)
    end
  end

  defp identity_admitted?(conn) do
    identity_header_admitted?(get_req_header(conn, "x-identity-header")) or
      metadata_header_admitted?(get_req_header(conn, "metadata"))
  end

  defp identity_header_admitted?([v | _]) when v != "" do
    case Application.get_env(:smalt, :aca_identity, [])[:identity_header_secret] do
      secret when is_binary(secret) and secret != "" ->
        Plug.Crypto.secure_compare(v, secret)

      _ ->
        true
    end
  end

  defp identity_header_admitted?(_), do: false

  defp metadata_header_admitted?([v | _]), do: String.downcase(String.trim(v)) == "true"
  defp metadata_header_admitted?([]), do: false

  # ------------------------------------------------------------------
  # Mint + response (real MSI wire shape: epoch fields are STRINGS)
  # ------------------------------------------------------------------

  @doc "Mints the managed-identity access token map for `resource` (public for courts)."
  def mint_token(resource, now \\ System.system_time(:second)) do
    ttl = Application.get_env(:smalt, :aca_identity, []) |> Keyword.get(:token_ttl_seconds, @default_ttl)
    claims = identity_claims(resource, now, ttl)
    {:ok, token} = Smalt.Auth.StsKey.mint(claims)
    %{token: token, claims: claims, ttl: ttl, now: now}
  end

  defp identity_claims(resource, now, ttl) do
    entra = EntraClaims.resolve()
    client_id = client_id()

    %{
      "aud" => resource,
      "iss" => "https://sts.windows.net/#{entra.tenant_id}/",
      "iat" => now,
      "nbf" => now,
      "exp" => now + ttl,
      "appid" => client_id,
      "azp" => client_id,
      "oid" => object_id(),
      "sub" => object_id(),
      "tid" => entra.tenant_id,
      "uti" => Base.encode32(:crypto.strong_rand_bytes(10), padding: false),
      "xms_mirid" => mi_resource_id(),
      "idtyp" => "app"
    }
  end

  defp respond(conn) do
    resource = conn.query_params["resource"]
    minted = mint_token(resource)
    client_id = client_id()

    body =
      Jason.encode!(%{
        "access_token" => minted.token,
        "token_type" => "Bearer",
        "expires_in" => Integer.to_string(minted.ttl),
        "expires_on" => Integer.to_string(minted.now + minted.ttl),
        "ext_expires_in" => Integer.to_string(minted.ttl),
        "not_before" => Integer.to_string(minted.now),
        "resource" => resource,
        "client_id" => client_id
      })

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(200, body)
  end

  defp client_id do
    case Application.get_env(:smalt, :aca_identity, [])[:client_id] do
      cid when is_binary(cid) and cid != "" -> cid
      _ -> @default_client_id
    end
  end

  defp object_id do
    case Application.get_env(:smalt, :aca_identity, [])[:object_id] do
      oid when is_binary(oid) and oid != "" -> oid
      _ -> "33333333-3333-4333-8333-333333333301"
    end
  end

  defp mi_resource_id do
    case Application.get_env(:smalt, :aca_identity, [])[:mi_resource_id] do
      rid when is_binary(rid) and rid != "" -> rid
      _ ->
        "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/example-rg/" <>
          "providers/Microsoft.ManagedIdentity/userAssignedIdentities/smalt-mi"
    end
  end

  defp msi_error(conn, msg) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(400, Jason.encode!(%{"error" => "invalid_request", "error_description" => msg}))
  end

  defp blank?(v), do: not is_binary(v) or v == ""
end
