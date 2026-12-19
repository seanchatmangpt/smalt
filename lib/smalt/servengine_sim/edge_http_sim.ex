defmodule Smalt.ServengineSim.EdgeHeadersSim do
  @moduledoc """
  GCP External Application Load Balancer (ALB) edge response header and
  HTTP-to-HTTPS redirect simulator for DuckDB-Wasm + AoQ.

  Enforces the edge policy required to boot `SharedArrayBuffer`-backed
  DuckDB-Wasm alongside Popcorn BEAM (cross-origin isolation) and advertise
  HTTP/3 / QUIC for AoQ over the same origin:

    * Plaintext HTTP requests (`scheme == :http` or `x-forwarded-proto: http`)
      receive a `301 Moved Permanently` redirect to `https://...` (preserving
      host, path, and query string) and halt the Plug pipeline.
    * HTTPS (or `x-forwarded-proto: https`, or `redirect_http?: false`)
      responses carry:
        * `cross-origin-opener-policy: same-origin`
        * `cross-origin-embedder-policy: credentialless`
        * `alt-svc: h3=":443"`

  Can be mounted directly in a `Plug.Builder` / `Plug.Router` chain (`plug
  Smalt.ServengineSim.EdgeHeadersSim`), invoked standalone in unit tests, or
  configured with `plug: DownstreamPlug` to wrap a router under Bandit.
  """

  @behaviour Plug

  import Plug.Conn

  @default_coop "same-origin"
  @default_coep "credentialless"
  @default_h3_port 443
  @default_https_port 443

  @impl true
  def init(opts) when is_list(opts) do
    opts
  end

  @impl true
  def call(%Plug.Conn{halted: true} = conn, _opts), do: conn

  def call(%Plug.Conn{} = conn, opts) do
    opts = if is_list(opts), do: opts, else: []

    if Keyword.get(opts, :redirect_http?, true) and effective_scheme(conn) == :http do
      conn
      |> put_resp_header("location", redirect_url(conn, opts))
      |> send_resp(301, "")
      |> halt()
    else
      conn =
        Enum.reduce(edge_headers(opts), conn, fn {name, value}, acc ->
          put_resp_header(acc, name, value)
        end)

      dispatch_downstream(conn, Keyword.get(opts, :plug))
    end
  end

  @doc """
  Returns the canonical list of GCP ALB edge response headers for `opts`.

  Defaults:
    * `cross-origin-opener-policy`: `"same-origin"`
    * `cross-origin-embedder-policy`: `"credentialless"`
    * `alt-svc`: `"h3=\\":443\\""`
  """
  @spec edge_headers(keyword()) :: [{String.t(), String.t()}]
  def edge_headers(opts \\ []) do
    coop = Keyword.get(opts, :coop, @default_coop)
    coep = Keyword.get(opts, :coep, @default_coep)
    alt_svc = Keyword.get(opts, :alt_svc) || format_alt_svc(opts)

    [
      {"cross-origin-opener-policy", coop},
      {"cross-origin-embedder-policy", coep},
      {"alt-svc", alt_svc}
    ]
  end

  @doc """
  Resolves the effective request scheme (`:http` or `:https`), honoring the
  `x-forwarded-proto` header when present before falling back to `conn.scheme`.
  """
  @spec effective_scheme(Plug.Conn.t()) :: :http | :https
  def effective_scheme(%Plug.Conn{} = conn) do
    case get_req_header(conn, "x-forwarded-proto") do
      [raw | _] ->
        case raw |> String.split(",") |> hd() |> String.trim() |> String.downcase() do
          "https" -> :https
          "http" -> :http
          _ -> normalize_scheme(conn.scheme)
        end

      [] ->
        normalize_scheme(conn.scheme)
    end
  end

  @doc """
  Builds the `https://` target URL for an HTTP-to-HTTPS 301 redirect.
  """
  @spec redirect_url(Plug.Conn.t(), keyword()) :: String.t()
  def redirect_url(%Plug.Conn{} = conn, opts \\ []) do
    https_port = Keyword.get(opts, :https_port, @default_https_port)
    host = conn |> extract_host() |> strip_port()

    port_suffix =
      if https_port == 443 do
        ""
      else
        ":#{https_port}"
      end

    path =
      case conn.request_path do
        p when is_binary(p) and p != "" -> p
        _ -> "/"
      end

    query =
      case conn.query_string do
        q when is_binary(q) and q != "" -> "?" <> q
        _ -> ""
      end

    "https://#{host}#{port_suffix}#{path}#{query}"
  end

  @doc """
  Verifies that a `Plug.Conn` or header enumerable carries all required GCP ALB
  edge headers (`COOP`, `COEP`, `alt-svc`) with their expected values.
  """
  @spec verify_edge_headers(Plug.Conn.t() | Enumerable.t(), keyword()) ::
          :ok | {:error, [{String.t(), term()}]}
  def verify_edge_headers(conn_or_headers, opts \\ [])

  def verify_edge_headers(%Plug.Conn{resp_headers: headers}, opts) do
    verify_edge_headers(headers, opts)
  end

  def verify_edge_headers(headers, opts) do
    normalized =
      Enum.reduce(headers, %{}, fn {k, v}, acc ->
        Map.put_new(acc, k |> to_string() |> String.downcase(), to_string(v))
      end)

    failures =
      Enum.flat_map(edge_headers(opts), fn {name, expected} ->
        case Map.fetch(normalized, name) do
          :error -> [{name, {:missing, expected}}]
          {:ok, ^expected} -> []
          {:ok, actual} -> [{name, {:mismatch, expected, actual}}]
        end
      end)

    case failures do
      [] -> :ok
      list -> {:error, list}
    end
  end

  defp format_alt_svc(opts) do
    h3_port = Keyword.get(opts, :h3_port, @default_h3_port)
    base = ~s(h3=":#{h3_port}")

    case Keyword.get(opts, :alt_svc_max_age) do
      ma when is_integer(ma) and ma >= 0 -> "#{base}; ma=#{ma}"
      _ -> base
    end
  end

  defp normalize_scheme(:https), do: :https
  defp normalize_scheme(_), do: :http

  defp extract_host(conn) do
    with nil <- first_header_host(conn, "x-forwarded-host"),
         nil <- first_header_host(conn, "host") do
      case conn.host do
        h when is_binary(h) and h != "" -> h
        _ -> "localhost"
      end
    end
  end

  defp first_header_host(conn, header) do
    case get_req_header(conn, header) do
      [raw | _] ->
        case raw |> String.split(",") |> hd() |> String.trim() do
          "" -> nil
          val -> val
        end

      [] ->
        nil
    end
  end

  defp strip_port("[" <> _ = ipv6_host) do
    case String.split(ipv6_host, "]", parts: 2) do
      [addr, _rest] -> addr <> "]"
      _ -> ipv6_host
    end
  end

  defp strip_port(host) do
    case String.split(host, ":") do
      # Bare IPv6 address from Plug.Conn.host (e.g. "::1") has >= 2 colons
      [_, _, _ | _] -> "[#{host}]"
      [hostname | _] -> hostname
    end
  end

  defp dispatch_downstream(conn, nil), do: conn
  defp dispatch_downstream(conn, fun) when is_function(fun, 1), do: fun.(conn)
  defp dispatch_downstream(conn, mod) when is_atom(mod), do: mod.call(conn, mod.init([]))
  defp dispatch_downstream(conn, {mod, plug_opts}), do: mod.call(conn, mod.init(plug_opts))
end

defmodule Smalt.ServengineSim.WsOriginGuard do
  @moduledoc """
  Simulates Phoenix `/live` and `/socket` `check_origin` enforcement when
  `PHX_HOST=xaas.fnox.io` runs behind an AWS ALB serving `servengine.fnox.io`
  and `servegine.fnox.io`.

  Models `Phoenix.Socket.Transport.check_origin/5` semantics:

    * Only transport paths (`/live`, `/live/*`, `/socket`, `/socket/*`) are
      origin-checked; regular HTTP routes (e.g. `/healthz`) pass untouched.
    * Requests without an `origin` header pass through unless
      `require_origin: true` is configured.
    * Malformed or hostless origins (e.g. `"null"`, `""`) are rejected `403`.
    * `check_origin: :allowlist` (default) admits `https://<PHX_HOST>` plus the
      configured ALB virtual hosts (`https://servengine.fnox.io`,
      `https://servegine.fnox.io`), rejecting untrusted origins such as
      `https://evil.example` with HTTP `403` and halting the `Plug.Conn`.
    * `check_origin: true` simulates Phoenix's single-host default (`PHX_HOST`
      only), demonstrating why `servengine.fnox.io` / `servegine.fnox.io` fail
      `403` behind an ALB unless explicitly admitted.
    * `check_origin: :conn` simulates `:conn` matching against ALB-forwarded
      headers when `rewrite_on_alb: true` is enabled vs raw HTTP backend
      connection fields when TLS is terminated at the ALB.
    * Explicit list (`["https://...", "//...", "https://*.domain"]`), MFA
      `{mod, fun, args}`, and `false` modes match Phoenix's `:check_origin`
      contract.
  """

  @behaviour Plug

  import Plug.Conn

  @default_phx_host "xaas.fnox.io"
  @default_alb_hosts ["servengine.fnox.io", "servegine.fnox.io"]
  @default_socket_prefixes ["/live", "/socket"]
  @default_schemes ["https"]

  @type check_origin_opt ::
          :allowlist
          | :conn
          | boolean()
          | [String.t()]
          | {module(), atom(), list()}

  @impl Plug
  @spec init(keyword()) :: keyword()
  def init(opts \\ []), do: opts

  @impl Plug
  @spec call(Plug.Conn.t(), keyword()) :: Plug.Conn.t()
  def call(%Plug.Conn{halted: true} = conn, _opts), do: conn

  def call(%Plug.Conn{} = conn, opts) do
    prefixes = Keyword.get(opts, :socket_paths, @default_socket_prefixes)

    if guarded_path?(conn.request_path, prefixes) do
      check_origin(conn, opts)
    else
      conn
    end
  end

  @doc """
  Enforces Phoenix `check_origin` on `conn` regardless of request path.
  Returns `conn` unchanged when allowed, or sends `403` and halts when rejected.
  """
  @spec check_origin(Plug.Conn.t(), keyword()) :: Plug.Conn.t()
  def check_origin(%Plug.Conn{halted: true} = conn, _opts), do: conn

  def check_origin(%Plug.Conn{} = conn, opts) do
    mode = Keyword.get(opts, :check_origin, :allowlist)
    require_origin? = Keyword.get(opts, :require_origin, false)
    origin = conn |> get_req_header("origin") |> List.first()

    cond do
      mode == false ->
        conn

      is_nil(origin) and not require_origin? ->
        conn

      is_nil(origin) ->
        forbid(conn)

      origin_allowed?(origin, conn, opts) ->
        conn

      true ->
        forbid(conn)
    end
  end

  @doc """
  Returns the effective list of allowed origin strings for `:allowlist` mode.
  """
  @spec allowed_origins(keyword()) :: [String.t()]
  def allowed_origins(opts \\ []) do
    case Keyword.get(opts, :check_origin, :allowlist) do
      origins when is_list(origins) ->
        origins

      :allowlist ->
        hosts = [phx_host(opts) | Keyword.get(opts, :alb_hosts, @default_alb_hosts)]
        schemes = Keyword.get(opts, :schemes, @default_schemes)

        for scheme <- schemes,
            host <- Enum.uniq(hosts),
            is_binary(host) and host != "" do
          "#{scheme}://#{host}"
        end

      true ->
        schemes = Keyword.get(opts, :schemes, @default_schemes)
        host = phx_host(opts)
        Enum.map(schemes, &"#{&1}://#{host}")

      _other ->
        []
    end
  end

  @doc """
  Returns `true` if `origin` is admitted under `opts` (and `conn` for `:conn` mode).
  """
  @spec origin_allowed?(String.t(), Plug.Conn.t(), keyword()) :: boolean()
  def origin_allowed?(origin, %Plug.Conn{} = conn, opts \\ []) when is_binary(origin) do
    uri = URI.parse(origin)
    mode = Keyword.get(opts, :check_origin, :allowlist)

    if empty_host?(uri.host) do
      false
    else
      do_origin_allowed?(mode, uri, conn, opts)
    end
  end

  @doc """
  Returns `true` if `path` targets a Phoenix socket or LiveView mount prefix.
  Matches exact prefix (`/live`, `/socket`) or subpath (`/live/...`, `/socket/...`),
  excluding lookalike paths such as `/livez`.
  """
  @spec guarded_path?(String.t(), [String.t()]) :: boolean()
  def guarded_path?(path, prefixes \\ @default_socket_prefixes) when is_binary(path) do
    Enum.any?(prefixes, fn prefix ->
      path == prefix or String.starts_with?(path, prefix <> "/")
    end)
  end

  @doc """
  Resolves the effective `PHX_HOST` from `:phx_host` option, `PHX_HOST` env var,
  or the default `"#{@default_phx_host}"`.
  """
  @spec phx_host(keyword()) :: String.t()
  def phx_host(opts \\ []) do
    case Keyword.get(opts, :phx_host) || System.get_env("PHX_HOST") do
      host when is_binary(host) and host != "" -> host
      _ -> @default_phx_host
    end
  end

  # -- Private helpers ---------------------------------------------------------

  defp do_origin_allowed?(false, _uri, _conn, _opts), do: true

  defp do_origin_allowed?({mod, fun, args}, uri, _conn, _opts) do
    apply(mod, fun, [uri | args])
  end

  defp do_origin_allowed?(true, uri, _conn, opts) do
    # Phoenix `check_origin: true` compares only against endpoint url[:host] (PHX_HOST).
    compare_host?(normalize_host(uri.host), normalize_host(phx_host(opts)))
  end

  defp do_origin_allowed?(:conn, uri, conn, opts) do
    {conn_scheme, conn_host, conn_port} = effective_conn_origin(conn, opts)

    normalize_host(uri.host) == normalize_host(conn_host) and
      uri.scheme == conn_scheme and
      uri.port == conn_port
  end

  defp do_origin_allowed?(:allowlist, uri, _conn, opts) do
    parsed = Enum.map(allowed_origins(opts), &parse_origin!/1)
    match_allowed_origins?(uri, parsed)
  end

  defp do_origin_allowed?(origins, uri, _conn, _opts) when is_list(origins) do
    parsed = Enum.map(origins, &parse_origin!/1)
    match_allowed_origins?(uri, parsed)
  end

  defp do_origin_allowed?(invalid, _uri, _conn, _opts) do
    raise ArgumentError,
          ":check_origin expects :allowlist, :conn, boolean, list of origins, or MFA tuple, got: #{inspect(invalid)}"
  end

  defp effective_conn_origin(conn, opts) do
    if Keyword.get(opts, :rewrite_on_alb, false) do
      scheme = header_first(conn, "x-forwarded-proto") || Atom.to_string(conn.scheme)
      host = header_first(conn, "x-forwarded-host") || conn.host
      port = parse_forwarded_port(conn, scheme)
      {scheme, host, port}
    else
      {Atom.to_string(conn.scheme), conn.host, conn.port}
    end
  end

  defp parse_forwarded_port(conn, scheme) do
    case header_first(conn, "x-forwarded-port") do
      nil ->
        default_port_for_scheme(scheme) || conn.port

      port_str ->
        case Integer.parse(port_str) do
          {port, ""} -> port
          _ -> conn.port
        end
    end
  end

  defp default_port_for_scheme("https"), do: 443
  defp default_port_for_scheme("http"), do: 80
  defp default_port_for_scheme(_), do: nil

  defp header_first(conn, name) do
    conn |> get_req_header(name) |> List.first()
  end

  defp parse_origin!(origin) when is_binary(origin) do
    case URI.parse(origin) do
      %{host: host} when host in [nil, ""] ->
        raise ArgumentError,
              "invalid :check_origin entry: #{inspect(origin)} (expected parsable host)"

      %{scheme: scheme, host: host, port: port} ->
        {scheme, normalize_host(host), port}
    end
  end

  defp match_allowed_origins?(uri, allowed_origins) do
    origin_scheme = uri.scheme
    origin_host = normalize_host(uri.host)
    origin_port = uri.port

    Enum.any?(allowed_origins, fn {allowed_scheme, allowed_host, allowed_port} ->
      compare_nullable?(origin_scheme, allowed_scheme) and
        compare_nullable?(origin_port, allowed_port) and
        compare_host?(origin_host, allowed_host)
    end)
  end

  defp compare_nullable?(_request_val, nil), do: true
  defp compare_nullable?(request_val, allowed_val), do: request_val == allowed_val

  defp compare_host?(_request_host, nil), do: true

  defp compare_host?(request_host, "*." <> allowed_host) do
    request_host == allowed_host or String.ends_with?(request_host, "." <> allowed_host)
  end

  defp compare_host?(request_host, allowed_host), do: request_host == allowed_host

  defp empty_host?(host), do: is_nil(host) or host == ""

  defp normalize_host(nil), do: nil
  defp normalize_host(host), do: String.downcase(host)

  defp forbid(conn) do
    conn
    |> send_resp(:forbidden, "")
    |> halt()
  end
end

defmodule Smalt.ServengineSim.WsOriginGuard.Endpoint do
  @moduledoc """
  Simulated Phoenix Endpoint router behind an AWS ALB exposing `/live`
  (LiveView transport) and `/socket` (Channel socket transport) protected by
  `Smalt.ServengineSim.WsOriginGuard`.
  """

  use Plug.Router

  plug(:match)
  plug(Smalt.ServengineSim.WsOriginGuard)
  plug(:dispatch)

  get "/live" do
    transport_ok(conn, :live, "/live")
  end

  match "/live/*subpath" do
    transport_ok(conn, :live, "/live/" <> Enum.join(subpath, "/"))
  end

  get "/socket" do
    transport_ok(conn, :socket, "/socket")
  end

  match "/socket/*subpath" do
    transport_ok(conn, :socket, "/socket/" <> Enum.join(subpath, "/"))
  end

  get "/healthz" do
    send_json(conn, 200, %{"status" => "ok"})
  end

  match _ do
    send_json(conn, 404, %{"error" => "not_found"})
  end

  defp transport_ok(conn, transport, path) do
    origin = conn |> get_req_header("origin") |> List.first()
    xfp = conn |> get_req_header("x-forwarded-proto") |> List.first()
    xfh = conn |> get_req_header("x-forwarded-host") |> List.first()

    send_json(conn, 200, %{
      "status" => "admitted",
      "transport" => Atom.to_string(transport),
      "path" => path,
      "phx_host" => Smalt.ServengineSim.WsOriginGuard.phx_host(),
      "host" => conn.host,
      "origin" => origin,
      "x_forwarded_proto" => xfp,
      "x_forwarded_host" => xfh
    })
  end

  defp send_json(conn, status, payload) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(payload))
  end
end

defmodule Smalt.ServengineSim.SpaFallbackTrap do
  @moduledoc """
  Simulates Phoenix's `/*path` SPA fallback trap vs. API `Accept: application/json`
  content negotiation, and provides wire-level detectors for both failure modes.

  ## The two halves of the SPA fallback trap

  In Phoenix routers that combine JSON API endpoints with a catch-all SPA shell
  (`get "/*path", PageController, :index` piped through `:browser` with
  `plug :accepts, ["html"]`), any API route that is missing, mis-scoped, or
  shadowed by `/*path` falls into the `:browser` pipeline:

  1. **`406 Not Acceptable` trap** (exemplar: `/entity/validate-sub-domain`):
     When the caller sends strict `Accept: application/json`, `:browser`'s
     `accepts(["html"])` rejects the request with HTTP `406 Not Acceptable`
     because neither `text/html` nor `*/*` is present in `Accept`.

  2. **`200` HTML leak** (exemplars: `/s3` and `/device-tokens`):
     When the caller sends `Accept: */*`, `Accept: application/json, text/plain, */*`
     (Axios default), `Accept: text/html`, or omits `Accept`, `:browser`'s
     `accepts(["html"])` accepts the request and `/*path` returns HTTP `200 OK`
     with `content-type: text/html` and the SPA shell instead of API JSON.

  ## Usage

  As a `Plug` simulator (`:mode` is `:trap`, `:shadowed`, or `:fixed`):

      conn =
        Plug.Test.conn(:get, "/entity/validate-sub-domain")
        |> Plug.Conn.put_req_header("accept", "application/json")
        |> Smalt.ServengineSim.SpaFallbackTrap.call(mode: :trap)

      {:detected, finding} = Smalt.ServengineSim.SpaFallbackTrap.detect_406(conn)

  As an active prober / audit against any `Plug`:

      report = Smalt.ServengineSim.SpaFallbackTrap.audit({Smalt.ServengineSim.SpaFallbackTrap, [mode: :trap]})
      :trapped = report.verdict
  """

  @behaviour Plug
  import Plug.Conn

  @default_api_paths ["/entity/validate-sub-domain", "/s3", "/device-tokens"]
  @default_api_prefixes ["/api"]
  @default_fallback_methods ["GET", "HEAD"]
  @default_spa_html "<!doctype html><html><head><meta charset=\"utf-8\"><title>ServEngine</title></head><body><div id=\"root\"></div></body></html>"

  @type mode :: :trap | :shadowed | :fixed
  @type trap_kind :: :spa_406_not_acceptable | :spa_200_html_leak

  @type finding :: %{
          trap: trap_kind(),
          status: pos_integer(),
          path: String.t(),
          method: String.t(),
          accept: String.t() | nil,
          content_type: String.t() | nil,
          reason: atom()
        }

  @doc "Default API paths guarded by the simulator and audit."
  @spec default_api_paths() :: [String.t()]
  def default_api_paths, do: @default_api_paths

  @doc "Default API prefixes guarded from falling through to the SPA fallback."
  @spec default_api_prefixes() :: [String.t()]
  def default_api_prefixes, do: @default_api_prefixes

  @doc "Default SPA `index.html` shell body returned by the `/*path` fallback."
  @spec spa_html() :: String.t()
  def spa_html, do: @default_spa_html

  @impl true
  @spec init(keyword()) :: map()
  def init(opts \\ []) do
    %{
      mode: Keyword.get(opts, :mode, :trap),
      fallback_methods: Keyword.get(opts, :fallback_methods, @default_fallback_methods),
      api_paths: Keyword.get(opts, :api_paths, @default_api_paths),
      api_prefixes: Keyword.get(opts, :api_prefixes, @default_api_prefixes),
      spa_html: Keyword.get(opts, :spa_html, @default_spa_html),
      api_routes: Keyword.get(opts, :api_routes, nil)
    }
  end

  @impl true
  @spec call(Plug.Conn.t(), keyword() | map()) :: Plug.Conn.t()
  def call(conn, opts) when is_list(opts), do: call(conn, init(opts))

  def call(%Plug.Conn{} = conn, %{} = cfg) do
    case cfg.mode do
      :shadowed ->
        # `/*path` was mounted above the API scope, shadowing every matching HTTP method.
        dispatch_spa_then_api(conn, cfg)

      :trap ->
        # Only non-trapped baseline API routes (e.g. `/health`) are mounted;
        # `/entity/validate-sub-domain`, `/s3`, and `/device-tokens` fall through to `/*path`.
        dispatch_api_then_spa(conn, cfg, trapped_routes())

      :fixed ->
        # All API routes mount above `/*path`, and API paths/prefixes have a JSON 404 fence.
        dispatch_api_then_spa(conn, cfg, fixed_routes(cfg))
    end
  end

  # --- Content negotiation (Phoenix.Controller.accepts/2 semantics) ---

  @doc """
  Parses an HTTP `Accept` header string into a list of media ranges with quality factors.
  """
  @spec parse_accept(String.t() | nil) :: [%{type: String.t(), subtype: String.t(), q: float()}]
  def parse_accept(nil), do: []
  def parse_accept(""), do: []

  def parse_accept(header) when is_binary(header) do
    header
    |> String.split(",", trim: true)
    |> Enum.flat_map(&parse_media_range/1)
  end

  defp parse_media_range(raw) do
    [media | params] = raw |> String.trim() |> String.split(";", trim: true)

    case String.split(String.trim(media), "/", parts: 2) do
      [type, subtype] when type != "" and subtype != "" ->
        q = parse_quality(params)

        [
          %{
            type: String.downcase(String.trim(type)),
            subtype: String.downcase(String.trim(subtype)),
            q: q
          }
        ]

      _ ->
        []
    end
  end

  defp parse_quality(params) do
    params
    |> Enum.find_value(1.0, fn param ->
      case String.split(String.trim(param), "=", parts: 2) do
        [k, v] ->
          if String.downcase(String.trim(k)) == "q" do
            parse_q_float(String.trim(v))
          else
            nil
          end

        _ ->
          nil
      end
    end)
  end

  defp parse_q_float(v) do
    case Float.parse(v) do
      {q, ""} when q >= 0.0 and q <= 1.0 -> q
      {q, ""} when q > 1.0 -> 1.0
      _ -> 0.0
    end
  end

  @doc """
  Returns `true` when the `Plug.Conn` or `Accept` header string negotiates the
  requested Phoenix format (`"html"` / `:html` or `"json"` / `:json`).

  Missing or empty `Accept` headers pass negotiation (matching `Phoenix.Controller.accepts/2`).
  """
  @spec accepts_format?(Plug.Conn.t() | String.t() | nil, String.t() | atom()) :: boolean()
  def accepts_format?(%Plug.Conn{} = conn, format) do
    conn |> accept_header() |> accepts_format?(format)
  end

  def accepts_format?(nil, _format), do: true
  def accepts_format?("", _format), do: true

  def accepts_format?(header, format) when is_atom(format) do
    accepts_format?(header, Atom.to_string(format))
  end

  def accepts_format?(header, format) when is_binary(header) and format in ["html", "json"] do
    ranges = parse_accept(header)

    if ranges == [] do
      false
    else
      target_candidates(format)
      |> Enum.any?(fn {type, subtype, suffix} ->
        negotiate_media_type(ranges, type, subtype, suffix)
      end)
    end
  end

  defp target_candidates("html"), do: [{"text", "html", nil}]
  defp target_candidates("json"), do: [{"application", "json", "+json"}]

  defp negotiate_media_type(ranges, type, subtype, suffix) do
    exact = Enum.filter(ranges, &(&1.type == type and &1.subtype == subtype))

    structured =
      if suffix do
        Enum.filter(ranges, &(&1.type == type and String.ends_with?(&1.subtype, suffix)))
      else
        []
      end

    type_wild = Enum.filter(ranges, &(&1.type == type and &1.subtype == "*"))
    any_wild = Enum.filter(ranges, &(&1.type == "*" and &1.subtype == "*"))

    # RFC 9110 §12.5.1: most specific matching media range governs `q`.
    cond do
      exact != [] -> max_q(exact) > 0.0
      structured != [] -> max_q(structured) > 0.0
      type_wild != [] -> max_q(type_wild) > 0.0
      any_wild != [] -> max_q(any_wild) > 0.0
      true -> false
    end
  end

  defp max_q(ranges), do: ranges |> Enum.map(& &1.q) |> Enum.max()

  # --- Detectors ---

  @doc """
  Detects the `406 Not Acceptable` SPA fallback trap on an executed `Plug.Conn`.

  By default, restricts detection to API paths (`:api_paths` and `:api_prefixes`)
  so genuine browser SPA pages returning `406` to `Accept: application/json` do not
  trigger false positives. Pass `api_only: false` to evaluate any path.
  """
  @spec detect_406(Plug.Conn.t(), keyword()) :: {:detected, finding()} | :ok
  def detect_406(%Plug.Conn{} = conn, opts \\ []) do
    api_only? = Keyword.get(opts, :api_only, true)
    path = conn.request_path
    accept = accept_header(conn)

    if conn.status == 406 and (not api_only? or api_path?(path, opts)) and
         json_requested?(accept, opts) do
      {:detected,
       %{
         trap: :spa_406_not_acceptable,
         status: 406,
         path: path,
         method: conn.method,
         accept: accept,
         content_type: resp_content_type(conn),
         reason: :browser_fallback_rejected_json_accept
       }}
    else
      :ok
    end
  end

  @doc """
  Detects a `200 OK` HTML leak on an API path in an executed `Plug.Conn`.

  Flags responses with HTTP `200` whose `content-type` or body is HTML when the
  request targets an API path (`:api_paths` / `:api_prefixes`, defaulting to
  `/entity/validate-sub-domain`, `/s3`, `/device-tokens`, and `/api/*`).
  Non-API SPA routes (e.g. `/`, `/dashboard`) returning `200 text/html` return `:ok`.
  """
  @spec detect_html_leak(Plug.Conn.t(), keyword()) :: {:detected, finding()} | :ok
  def detect_html_leak(%Plug.Conn{} = conn, opts \\ []) do
    api_only? = Keyword.get(opts, :api_only, true)
    path = conn.request_path

    if conn.status == 200 and (not api_only? or api_path?(path, opts)) and html_response?(conn) do
      {:detected,
       %{
         trap: :spa_200_html_leak,
         status: 200,
         path: path,
         method: conn.method,
         accept: accept_header(conn),
         content_type: resp_content_type(conn),
         reason: :api_route_served_spa_html
       }}
    else
      :ok
    end
  end

  @doc """
  Runs both the `406` detector and the `200` HTML leak detector against `conn`.
  """
  @spec inspect_conn(Plug.Conn.t(), keyword()) :: {:detected, finding()} | :ok
  def inspect_conn(%Plug.Conn{} = conn, opts \\ []) do
    case detect_406(conn, opts) do
      {:detected, _} = hit -> hit
      :ok -> detect_html_leak(conn, opts)
    end
  end

  # --- Active Probers & Audit ---

  @doc """
  Actively probes `plug` at `path` (default `"/entity/validate-sub-domain"`) with
  `Accept: application/json` and runs `detect_406/2`.
  """
  @spec probe_406(
          module() | {module(), term()} | (Plug.Conn.t() -> Plug.Conn.t()),
          String.t(),
          keyword()
        ) ::
          {:detected, finding()} | :ok
  def probe_406(plug, path \\ "/entity/validate-sub-domain", opts \\ []) do
    method = Keyword.get(opts, :method, :get)
    accept = Keyword.get(opts, :accept, "application/json")
    conn = dispatch(plug, method, path, accept)
    detect_406(conn, Keyword.put_new(opts, :api_only, false))
  end

  @doc """
  Actively probes `plug` at `path` (e.g. `"/s3"` or `"/device-tokens"`) with a
  wildcard/browser `Accept` header (default `"*/*"`) and runs `detect_html_leak/2`.
  """
  @spec probe_html_leak(
          module() | {module(), term()} | (Plug.Conn.t() -> Plug.Conn.t()),
          String.t(),
          keyword()
        ) :: {:detected, finding()} | :ok
  def probe_html_leak(plug, path, opts \\ []) do
    method = Keyword.get(opts, :method, :get)
    accept = Keyword.get(opts, :accept, "*/*")
    conn = dispatch(plug, method, path, accept)
    detect_html_leak(conn, Keyword.put_new(opts, :api_only, false))
  end

  @doc """
  Dispatches a simulated `Plug.Test.conn` request with the given `Accept` header
  (or `nil` to omit `Accept`) through `plug`.
  """
  @spec dispatch(
          module() | {module(), term()} | (Plug.Conn.t() -> Plug.Conn.t()),
          atom() | String.t(),
          String.t(),
          String.t() | nil
        ) :: Plug.Conn.t()
  def dispatch(plug, method, path, accept) do
    conn = Plug.Test.conn(method, path)

    conn =
      if is_binary(accept) do
        put_req_header(conn, "accept", accept)
      else
        conn
      end

    invoke_plug(plug, conn)
  end

  @doc """
  Runs the full ServEngine SPA fallback audit matrix against `plug`:

  - `406` trap probe on `/entity/validate-sub-domain` (`Accept: application/json`)
  - `200` HTML leak probes on `/s3` and `/device-tokens` (`Accept: */*` and
    `Accept: application/json, text/plain, */*`)
  - Anti-false-positive SPA check on `/` (`Accept: text/html`)

  Returns a deterministic report map with `:verdict` (`:trapped | :clean`),
  `:findings`, `:checked`, and `:by_trap`.
  """
  @spec audit(module() | {module(), term()} | (Plug.Conn.t() -> Plug.Conn.t()), keyword()) ::
          map()
  def audit(plug, opts \\ []) do
    validate_path = Keyword.get(opts, :validate_path, "/entity/validate-sub-domain")
    leak_paths = Keyword.get(opts, :leak_paths, ["/s3", "/device-tokens"])
    spa_routes = Keyword.get(opts, :spa_routes, ["/"])

    validate_findings =
      case probe_406(plug, validate_path, opts) do
        {:detected, f} -> [f]
        :ok -> []
      end

    leak_accepts = Keyword.get(opts, :leak_accepts, ["*/*", "application/json, text/plain, */*"])

    leak_findings =
      for path <- leak_paths, accept <- leak_accepts do
        probe_html_leak(plug, path, Keyword.put(opts, :accept, accept))
      end
      |> Enum.flat_map(fn
        {:detected, f} -> [f]
        :ok -> []
      end)

    spa_false_positives =
      for path <- spa_routes do
        conn = dispatch(plug, :get, path, "text/html")
        inspect_conn(conn, opts)
      end
      |> Enum.flat_map(fn
        {:detected, f} -> [f]
        :ok -> []
      end)

    findings = validate_findings ++ leak_findings ++ spa_false_positives
    checked = 1 + length(leak_paths) * length(leak_accepts) + length(spa_routes)

    by_trap = %{
      spa_406_not_acceptable: Enum.count(findings, &(&1.trap == :spa_406_not_acceptable)),
      spa_200_html_leak: Enum.count(findings, &(&1.trap == :spa_200_html_leak))
    }

    %{
      verdict: if(findings == [], do: :clean, else: :trapped),
      findings: findings,
      checked: checked,
      by_trap: by_trap
    }
  end

  @doc """
  Returns `true` if `path` matches one of the configured `:api_paths` or `:api_prefixes`
  on a segment boundary.
  """
  @spec api_path?(String.t(), keyword()) :: boolean()
  def api_path?(path, opts \\ []) when is_binary(path) do
    api_paths = Keyword.get(opts, :api_paths, @default_api_paths)
    api_prefixes = Keyword.get(opts, :api_prefixes, @default_api_prefixes)

    Enum.any?(api_paths ++ api_prefixes, &segment_match?(path, &1))
  end

  # --- Internal router simulation ---

  defp dispatch_spa_then_api(conn, cfg) do
    if fallback_method?(conn.method, cfg.fallback_methods) do
      serve_spa_fallback(conn, cfg)
    else
      case match_api(conn, fixed_routes(cfg)) do
        {:ok, conn} ->
          conn

        :nomatch ->
          send_json(conn, 404, %{"error" => "route_not_found", "path" => conn.request_path})
      end
    end
  end

  defp dispatch_api_then_spa(conn, cfg, routes) do
    case match_api(conn, routes) do
      {:ok, conn} ->
        conn

      :nomatch ->
        cond do
          cfg.mode == :fixed and
              api_path?(conn.request_path,
                api_paths: cfg.api_paths,
                api_prefixes: cfg.api_prefixes
              ) ->
            send_json(conn, 404, %{"error" => "not_found", "path" => conn.request_path})

          fallback_method?(conn.method, cfg.fallback_methods) ->
            serve_spa_fallback(conn, cfg)

          true ->
            send_json(conn, 404, %{"error" => "route_not_found", "path" => conn.request_path})
        end
    end
  end

  defp trapped_routes do
    %{
      "/health" => fn conn -> %{"ok" => true, "path" => conn.request_path} end
    }
  end

  defp fixed_routes(%{api_routes: custom}) when is_map(custom),
    do: Map.merge(default_fixed_routes(), custom)

  defp fixed_routes(_cfg), do: default_fixed_routes()

  defp default_fixed_routes do
    %{
      "/health" => fn conn -> %{"ok" => true, "path" => conn.request_path} end,
      "/entity/validate-sub-domain" => fn conn ->
        conn = fetch_query_params(conn)
        %{"valid" => true, "sub_domain" => conn.query_params["sub_domain"] || "default"}
      end,
      "/s3" => fn conn ->
        %{"service" => "s3", "presigned" => true, "path" => conn.request_path}
      end,
      "/device-tokens" => fn conn ->
        %{"tokens" => [], "path" => conn.request_path}
      end
    }
  end

  defp match_api(conn, routes) do
    case Enum.find(routes, fn {prefix, _handler} -> segment_match?(conn.request_path, prefix) end) do
      nil ->
        :nomatch

      {_prefix, handler} ->
        if accepts_format?(conn, "json") do
          {:ok, send_json(conn, 200, handler.(conn))}
        else
          {:ok,
           send_json(conn, 406, %{
             "error" => "not_acceptable",
             "expected" => ["json"],
             "accept" => accept_header(conn),
             "path" => conn.request_path
           })}
        end
    end
  end

  defp serve_spa_fallback(conn, cfg) do
    if accepts_format?(conn, "html") do
      conn
      |> put_resp_content_type("text/html")
      |> send_resp(200, cfg.spa_html)
      |> halt()
    else
      send_json(conn, 406, %{
        "error" => "not_acceptable",
        "expected" => ["html"],
        "accept" => accept_header(conn),
        "path" => conn.request_path
      })
    end
  end

  defp send_json(conn, status, payload) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(payload))
    |> halt()
  end

  defp fallback_method?(_method, :all), do: true
  defp fallback_method?(method, methods) when is_list(methods), do: method in methods

  defp segment_match?(path, prefix) do
    norm_path = normalize_path(path)
    norm_prefix = normalize_path(prefix)

    norm_path == norm_prefix or String.starts_with?(norm_path, norm_prefix <> "/")
  end

  defp normalize_path("/"), do: "/"
  defp normalize_path(path), do: String.trim_trailing(path, "/")

  defp accept_header(conn) do
    case get_req_header(conn, "accept") do
      [val | _] -> val
      [] -> nil
    end
  end

  defp resp_content_type(conn) do
    case get_resp_header(conn, "content-type") do
      [val | _] -> val
      [] -> nil
    end
  end

  defp json_requested?(nil, opts), do: not Keyword.get(opts, :require_json_accept, false)

  defp json_requested?(accept, opts) do
    if Keyword.get(opts, :require_json_accept, true) do
      accepts_format?(accept, "json")
    else
      true
    end
  end

  defp html_response?(conn) do
    ct = resp_content_type(conn) || ""
    ct_lower = String.downcase(ct)

    html_ct? =
      String.starts_with?(ct_lower, "text/html") or
        String.starts_with?(ct_lower, "application/xhtml+xml")

    body = conn.resp_body |> IO.iodata_to_binary() |> String.trim_leading() |> String.downcase()

    html_body? =
      String.starts_with?(body, "<!doctype html") or
        String.starts_with?(body, "<html") or
        String.contains?(body, "<div id=\"root\"")

    html_ct? or html_body?
  end

  defp invoke_plug(fun, conn) when is_function(fun, 1), do: fun.(conn)
  defp invoke_plug({mod, opts}, conn) when is_atom(mod), do: mod.call(conn, mod.init(opts))
  defp invoke_plug(mod, conn) when is_atom(mod), do: mod.call(conn, mod.init([]))
end

defmodule Smalt.ServengineSim.CorsParity do
  @moduledoc """
  Simulates `CORS_ORIGINS` preflight handling and verifies CORS parity for all
  `servengine-frontend` request headers.

  Models the browser preflight (`OPTIONS`) and actual-request CORS contract
  across the ALB/backend boundary:

    * `CORS_ORIGINS` (comma-separated env var, explicit `:cors_origins`/`:origins`
      opt, or default `servengine` origins `https://servengine.fnox.io`,
      `https://servegine.fnox.io`, `https://xaas.fnox.io`) controls which
      `Origin` values receive `access-control-allow-origin`.
    * Empty `CORS_ORIGINS=""` fails closed (`[]`, no origins admitted).
    * Disallowed or absent `Origin` headers receive zero `access-control-allow-*`
      headers (and optionally `403` when `halt_on_disallowed: true` or routed
      through `Smalt.ServengineSim.CorsParity.Endpoint`).
    * Allowed `OPTIONS` preflights answer `204 No Content`, halt the `Plug.Conn`,
      and emit `access-control-allow-origin`, `access-control-allow-methods`,
      `access-control-allow-headers`, and `access-control-max-age`.
    * All six `servengine-frontend` headers (`X-Location`, `x-avion-action`,
      `acting-entity-id`, `X-Tenant-Id`, `Authorization`,
      `impersonation-session-id`) are included in the default header allowlist
      and verified case-insensitively by `verify_preflight/2` and
      `verify_matrix/2`.
  """

  @behaviour Plug

  import Plug.Conn

  @servengine_frontend_headers [
    "X-Location",
    "x-avion-action",
    "acting-entity-id",
    "X-Tenant-Id",
    "Authorization",
    "impersonation-session-id"
  ]

  @standard_headers [
    "content-type",
    "accept",
    "x-requested-with"
  ]

  @default_allowed_origins [
    "https://servengine.fnox.io",
    "https://servegine.fnox.io",
    "https://xaas.fnox.io"
  ]

  @default_allowed_methods [
    "GET",
    "POST",
    "PUT",
    "PATCH",
    "DELETE",
    "OPTIONS"
  ]

  @default_max_age 86_400

  @type preflight_report :: %{
          status: :ok | :refused,
          http_status: integer() | nil,
          halted: boolean(),
          origin: String.t(),
          path: String.t(),
          request_method: String.t(),
          requested_headers: [String.t()],
          allow_origin: String.t() | nil,
          allow_methods: [String.t()],
          allow_headers: [String.t()],
          allow_credentials: String.t() | nil,
          missing_headers: [String.t()],
          reasons: [atom() | {atom(), term()}],
          conn: Plug.Conn.t()
        }

  @type matrix_report :: %{
          status: :ok | :refused,
          origins_tested: [String.t()],
          untrusted_origin: String.t(),
          untrusted_rejected?: boolean(),
          results: [preflight_report()],
          failures: [preflight_report()]
        }

  @doc "Canonical list of custom and auth headers sent by `servengine-frontend`."
  @spec servengine_frontend_headers() :: [String.t()]
  def servengine_frontend_headers, do: @servengine_frontend_headers

  @doc "Default `Access-Control-Allow-Headers` list (standard + all `servengine-frontend` headers)."
  @spec default_allowed_headers() :: [String.t()]
  def default_allowed_headers, do: @standard_headers ++ @servengine_frontend_headers

  @doc "Default allowed origins when `CORS_ORIGINS` is unset."
  @spec default_allowed_origins() :: [String.t()]
  def default_allowed_origins, do: @default_allowed_origins

  @doc "Default `Access-Control-Allow-Methods` list."
  @spec default_allowed_methods() :: [String.t()]
  def default_allowed_methods, do: @default_allowed_methods

  @impl Plug
  @spec init(keyword()) :: keyword()
  def init(opts \\ []), do: opts

  @impl Plug
  @spec call(Plug.Conn.t(), keyword()) :: Plug.Conn.t()
  def call(%Plug.Conn{halted: true} = conn, _opts), do: conn

  def call(%Plug.Conn{} = conn, opts) when is_list(opts) do
    case first_req_header(conn, "origin") do
      nil ->
        conn

      origin ->
        origins = allowed_origins(opts)
        allow_credentials? = Keyword.get(opts, :allow_credentials, false)

        case match_origin(origins, origin, allow_credentials?) do
          nil ->
            maybe_halt_disallowed(conn, opts)

          allow_origin ->
            if preflight_method_refused?(conn, opts) do
              conn |> send_resp(:forbidden, "") |> halt()
            else
              conn
              |> put_cors_base_headers(allow_origin, allow_credentials?, opts)
              |> maybe_handle_preflight(opts)
            end
        end
    end
  end

  @doc """
  Parses a `CORS_ORIGINS` value (comma-separated string or list of origin strings)
  into normalized origin patterns. Returns `nil` when given `nil`.
  """
  @spec parse_cors_origins(nil | String.t() | [String.t()]) :: [String.t()] | nil
  def parse_cors_origins(nil), do: nil

  def parse_cors_origins(raw) when is_binary(raw) do
    raw
    |> String.split(",")
    |> normalize_origin_list()
  end

  def parse_cors_origins(list) when is_list(list) do
    normalize_origin_list(list)
  end

  @doc """
  Resolves the effective allowed origins from `:cors_origins`/`:origins` option,
  `CORS_ORIGINS` environment variable, or `default_allowed_origins/0`.

  An explicit empty `CORS_ORIGINS=""` resolves to `[]` (fail-closed).
  """
  @spec allowed_origins(keyword()) :: [String.t()]
  def allowed_origins(opts \\ []) do
    opt_origins =
      cond do
        Keyword.has_key?(opts, :cors_origins) -> Keyword.get(opts, :cors_origins)
        Keyword.has_key?(opts, :origins) -> Keyword.get(opts, :origins)
        true -> nil
      end

    case opt_origins do
      nil ->
        case System.get_env("CORS_ORIGINS") do
          nil -> @default_allowed_origins
          env_val -> parse_cors_origins(env_val)
        end

      explicit ->
        parse_cors_origins(explicit) || @default_allowed_origins
    end
  end

  @doc """
  Returns `true` if `origin` is admitted by `origins_or_opts` (a keyword list of
  plug opts or an explicit list of origin strings).
  """
  @spec origin_allowed?(String.t(), keyword() | [String.t()]) :: boolean()
  def origin_allowed?(origin, origins_or_opts \\ [])

  def origin_allowed?(origin, opts) when is_binary(origin) and is_list(opts) do
    origins =
      if Keyword.keyword?(opts) do
        allowed_origins(opts)
      else
        normalize_origin_list(opts)
      end

    match_origin(origins, origin, false) != nil
  end

  @doc """
  Simulates a browser CORS `OPTIONS` preflight request against `target` (a Plug
  module, `{module, opts}`, or `fun/1`) with `Access-Control-Request-Method` and
  `Access-Control-Request-Headers`.
  """
  @spec simulate_preflight(
          module() | {module(), term()} | (Plug.Conn.t() -> Plug.Conn.t()),
          keyword()
        ) ::
          Plug.Conn.t()
  def simulate_preflight(target \\ __MODULE__.Endpoint, opts \\ []) do
    path = Keyword.get(opts, :path, "/api/rpc")
    origin = Keyword.get(opts, :origin, hd(@default_allowed_origins))
    method = opts |> Keyword.get(:request_method, "POST") |> to_string() |> String.upcase()
    req_headers_list = Keyword.get(opts, :request_headers, @servengine_frontend_headers)

    base_headers =
      []
      |> maybe_put_header("origin", origin)
      |> maybe_put_header("access-control-request-method", method)
      |> maybe_put_req_headers(req_headers_list)

    extra_headers = Keyword.get(opts, :extra_headers, [])

    conn =
      Plug.Test.conn(:options, path)
      |> Map.put(:req_headers, base_headers ++ extra_headers)

    invoke_target(target, conn)
  end

  @doc """
  Runs a simulated `OPTIONS` preflight against `target` and verifies:

    * preflight response status (`200` or `204`) and halted pipeline (configurable)
    * `access-control-allow-origin` admits `origin` (and does not pair `"*"`
      with `access-control-allow-credentials: "true"`)
    * `access-control-allow-methods` admits `request_method`
    * `access-control-allow-headers` admits every header in `:expected_headers`
      (defaults to `servengine_frontend_headers/0`)

  Returns `{:ok, report}` or `{:refused, report}`.
  """
  @spec verify_preflight(
          module() | {module(), term()} | (Plug.Conn.t() -> Plug.Conn.t()),
          keyword()
        ) ::
          {:ok, preflight_report()} | {:refused, preflight_report()}
  def verify_preflight(target \\ __MODULE__.Endpoint, opts \\ []) do
    expected_headers = Keyword.get(opts, :expected_headers, @servengine_frontend_headers)
    opts_with_req = Keyword.put_new(opts, :request_headers, expected_headers)

    origin = Keyword.get(opts_with_req, :origin, hd(@default_allowed_origins))
    path = Keyword.get(opts_with_req, :path, "/api/rpc")

    method =
      opts_with_req |> Keyword.get(:request_method, "POST") |> to_string() |> String.upcase()

    require_halted? = Keyword.get(opts_with_req, :require_halted, true)
    require_allow_methods? = Keyword.get(opts_with_req, :require_allow_methods, true)

    conn = simulate_preflight(target, opts_with_req)

    allow_origin = first_resp_header(conn, "access-control-allow-origin")
    allow_credentials = first_resp_header(conn, "access-control-allow-credentials")

    allow_methods =
      split_resp_header_tokens(conn, "access-control-allow-methods", &String.upcase/1)

    allow_headers =
      split_resp_header_tokens(conn, "access-control-allow-headers", &String.downcase/1)

    missing_headers =
      compute_missing_headers(expected_headers, allow_headers, allow_credentials)

    reasons =
      []
      |> add_if(conn.status not in [200, 204], {:bad_status, conn.status})
      |> add_if(require_halted? and not conn.halted, :not_halted)
      |> add_origin_reasons(origin, allow_origin, allow_credentials)
      |> add_method_reasons(method, allow_methods, require_allow_methods?)
      |> add_if(missing_headers != [], {:missing_headers, missing_headers})
      |> Enum.reverse()

    report = %{
      status: if(reasons == [], do: :ok, else: :refused),
      http_status: conn.status,
      halted: conn.halted,
      origin: origin,
      path: path,
      request_method: method,
      requested_headers: expected_headers,
      allow_origin: allow_origin,
      allow_methods: allow_methods,
      allow_headers: allow_headers,
      allow_credentials: allow_credentials,
      missing_headers: missing_headers,
      reasons: reasons,
      conn: conn
    }

    if reasons == [] do
      {:ok, report}
    else
      {:refused, report}
    end
  end

  @doc """
  Verifies CORS preflight parity across every admitted origin (combined and
  per-header checks for all six `servengine-frontend` headers) and performs an
  anti-vacuity check confirming an untrusted origin receives no allow headers.
  """
  @spec verify_matrix(module() | {module(), term()} | (Plug.Conn.t() -> Plug.Conn.t()), keyword()) ::
          {:ok, matrix_report()} | {:refused, matrix_report()}
  def verify_matrix(target \\ __MODULE__.Endpoint, opts \\ []) do
    origins = resolve_matrix_origins(opts)
    untrusted_origin = Keyword.get(opts, :untrusted_origin, "https://evil.example")
    expected_headers = Keyword.get(opts, :expected_headers, @servengine_frontend_headers)

    results =
      for origin <- origins,
          header_group <- [expected_headers | Enum.map(expected_headers, &[&1])] do
        {_status, report} =
          verify_preflight(
            target,
            opts
            |> Keyword.put(:origin, origin)
            |> Keyword.put(:request_headers, header_group)
            |> Keyword.put(:expected_headers, header_group)
          )

        report
      end

    untrusted_conn =
      simulate_preflight(
        target,
        opts
        |> Keyword.put(:origin, untrusted_origin)
        |> Keyword.put(:request_headers, expected_headers)
      )

    untrusted_rejected? =
      is_nil(first_resp_header(untrusted_conn, "access-control-allow-origin")) and
        is_nil(first_resp_header(untrusted_conn, "access-control-allow-headers"))

    failures = Enum.filter(results, &(&1.status == :refused))
    ok? = origins != [] and failures == [] and untrusted_rejected?

    summary = %{
      status: if(ok?, do: :ok, else: :refused),
      origins_tested: origins,
      untrusted_origin: untrusted_origin,
      untrusted_rejected?: untrusted_rejected?,
      results: results,
      failures: failures
    }

    if ok?, do: {:ok, summary}, else: {:refused, summary}
  end

  # -- Private helpers ---------------------------------------------------------

  defp resolve_matrix_origins(opts) do
    case Keyword.get(opts, :origins) do
      nil ->
        case allowed_origins(opts) do
          ["*"] -> @default_allowed_origins
          other -> expand_probe_origins(other)
        end

      explicit ->
        parse_cors_origins(explicit) || []
    end
  end

  defp expand_probe_origins(origins) do
    Enum.map(origins, fn
      "*" -> hd(@default_allowed_origins)
      origin -> String.replace(origin, "*.", "app.")
    end)
  end

  defp invoke_target({mod, plug_opts}, conn), do: mod.call(conn, mod.init(plug_opts))
  defp invoke_target(fun, conn) when is_function(fun, 1), do: fun.(conn)
  defp invoke_target(mod, conn) when is_atom(mod), do: mod.call(conn, mod.init([]))

  defp maybe_halt_disallowed(conn, opts) do
    if Keyword.get(opts, :halt_on_disallowed, false) do
      conn
      |> send_resp(:forbidden, "")
      |> halt()
    else
      conn
    end
  end

  defp put_cors_base_headers(conn, allow_origin, allow_credentials?, opts) do
    expose = Keyword.get(opts, :expose_headers, [])

    conn
    |> put_resp_header("access-control-allow-origin", allow_origin)
    |> maybe_put_vary(allow_origin)
    |> maybe_put_credentials(allow_credentials?)
    |> maybe_put_expose_headers(expose)
  end

  defp maybe_put_vary(conn, "*"), do: conn

  defp maybe_put_vary(conn, _origin) do
    existing = get_resp_header(conn, "vary")

    tokens =
      existing
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&(&1 |> String.trim() |> String.downcase()))

    cond do
      "origin" in tokens or "*" in tokens -> conn
      existing == [] -> put_resp_header(conn, "vary", "origin")
      true -> put_resp_header(conn, "vary", Enum.join(existing, ", ") <> ", origin")
    end
  end

  # An OPTIONS request carrying Access-Control-Request-Method is a preflight;
  # its requested method must be in the configured allow-list.
  defp preflight_method_refused?(%Plug.Conn{method: "OPTIONS"} = conn, opts) do
    case first_req_header(conn, "access-control-request-method") do
      nil ->
        false

      requested ->
        methods = Keyword.get(opts, :methods, @default_allowed_methods)
        not ("*" in methods or String.trim(requested) in methods)
    end
  end

  defp preflight_method_refused?(_conn, _opts), do: false

  defp maybe_put_credentials(conn, true),
    do: put_resp_header(conn, "access-control-allow-credentials", "true")

  defp maybe_put_credentials(conn, _), do: conn

  defp maybe_put_expose_headers(conn, []), do: conn

  defp maybe_put_expose_headers(conn, headers) when is_list(headers) do
    put_resp_header(conn, "access-control-expose-headers", Enum.join(headers, ","))
  end

  defp maybe_handle_preflight(%Plug.Conn{method: "OPTIONS"} = conn, opts) do
    if first_req_header(conn, "access-control-request-method") == nil do
      conn
    else
      send_preflight(conn, opts)
    end
  end

  defp maybe_handle_preflight(conn, _opts), do: conn

  defp send_preflight(conn, opts) do
    methods = Keyword.get(opts, :methods, @default_allowed_methods)
    headers = Keyword.get(opts, :headers, default_allowed_headers())
    max_age = Keyword.get(opts, :max_age, @default_max_age)

    conn
    |> put_resp_header("access-control-allow-methods", Enum.join(methods, ","))
    |> put_allow_headers(headers)
    |> put_max_age(max_age)
    |> send_resp(:no_content, "")
    |> halt()
  end

  defp put_allow_headers(conn, ["*"]) do
    case first_req_header(conn, "access-control-request-headers") do
      nil -> put_resp_header(conn, "access-control-allow-headers", "*")
      echo -> put_resp_header(conn, "access-control-allow-headers", echo)
    end
  end

  defp put_allow_headers(conn, headers) when is_list(headers) do
    put_resp_header(conn, "access-control-allow-headers", Enum.join(headers, ","))
  end

  defp put_allow_headers(conn, _other), do: conn

  defp put_max_age(conn, nil), do: conn

  defp put_max_age(conn, max_age) when is_integer(max_age) and max_age >= 0 do
    put_resp_header(conn, "access-control-max-age", Integer.to_string(max_age))
  end

  defp put_max_age(conn, max_age) when is_binary(max_age) do
    put_resp_header(conn, "access-control-max-age", max_age)
  end

  defp normalize_origin_list(list) do
    list
    |> Enum.map(&to_string/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&normalize_origin_pattern/1)
    |> Enum.uniq()
  end

  defp normalize_origin_pattern("*"), do: "*"

  defp normalize_origin_pattern(origin) do
    trimmed = String.trim_trailing(origin, "/")

    case URI.parse(trimmed) do
      %URI{scheme: scheme, host: host, port: port}
      when is_binary(scheme) and is_binary(host) and host != "" ->
        norm_scheme = String.downcase(scheme)
        norm_host = String.downcase(host)
        format_origin(norm_scheme, norm_host, port)

      _ ->
        trimmed
    end
  end

  defp format_origin(scheme, host, nil), do: "#{scheme}://#{host}"
  defp format_origin("https", host, 443), do: "https://#{host}"
  defp format_origin("http", host, 80), do: "http://#{host}"
  defp format_origin(scheme, host, port), do: "#{scheme}://#{host}:#{port}"

  defp match_origin(origins, origin, allow_credentials?) do
    with {:ok, req_parts} <- parse_request_origin(origin) do
      Enum.find_value(origins, fn allowed ->
        match_single_origin(allowed, origin, req_parts, allow_credentials?)
      end)
    else
      :error -> nil
    end
  end

  defp parse_request_origin(origin) when is_binary(origin) do
    case URI.parse(origin) do
      %URI{scheme: scheme, host: host, port: port}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok, {String.downcase(scheme), String.downcase(host), effective_port(scheme, port)}}

      _ ->
        :error
    end
  end

  defp effective_port(scheme, nil), do: default_port(String.downcase(scheme))
  defp effective_port(_scheme, port), do: port

  defp default_port("https"), do: 443
  defp default_port("http"), do: 80
  defp default_port(_), do: nil

  defp match_single_origin("*", origin, _req_parts, true), do: origin
  defp match_single_origin("*", _origin, _req_parts, false), do: "*"

  defp match_single_origin(allowed, origin, {req_scheme, req_host, req_port}, _creds?) do
    case URI.parse(allowed) do
      %URI{scheme: a_scheme, host: a_host, port: a_port}
      when is_binary(a_scheme) and is_binary(a_host) and a_host != "" ->
        norm_scheme = String.downcase(a_scheme)
        norm_host = String.downcase(a_host)
        eff_port = effective_port(norm_scheme, a_port)

        if norm_scheme == req_scheme and eff_port == req_port and host_match?(req_host, norm_host) do
          origin
        end

      _ ->
        nil
    end
  end

  defp host_match?(req_host, "*." <> domain) do
    req_host != domain and String.ends_with?(req_host, "." <> domain)
  end

  defp host_match?(req_host, exact), do: req_host == exact

  defp compute_missing_headers(expected_headers, allow_headers, allow_credentials) do
    wildcard_headers? = "*" in allow_headers
    creds_on? = allow_credentials == "true"

    Enum.reject(expected_headers, fn header ->
      down = String.downcase(header)

      down in allow_headers or
        (wildcard_headers? and not (creds_on? and down == "authorization"))
    end)
  end

  defp add_origin_reasons(reasons, _origin, nil, _creds),
    do: [:missing_allow_origin | reasons]

  defp add_origin_reasons(reasons, _origin, "*", "true"),
    do: [:wildcard_origin_with_credentials | reasons]

  defp add_origin_reasons(reasons, _origin, "*", _creds),
    do: reasons

  defp add_origin_reasons(reasons, origin, allow_origin, _creds) do
    if String.downcase(allow_origin) == String.downcase(origin) do
      reasons
    else
      [{:origin_mismatch, {origin, allow_origin}} | reasons]
    end
  end

  defp add_method_reasons(reasons, _method, [], true),
    do: [:missing_allow_methods | reasons]

  defp add_method_reasons(reasons, _method, [], false),
    do: reasons

  defp add_method_reasons(reasons, method, allow_methods, _req?) do
    if "*" in allow_methods or method in allow_methods do
      reasons
    else
      [{:method_not_allowed, method} | reasons]
    end
  end

  defp add_if(list, true, item), do: [item | list]
  defp add_if(list, false, _item), do: list

  defp maybe_put_header(headers, _k, nil), do: headers
  defp maybe_put_header(headers, k, v), do: headers ++ [{k, v}]

  defp maybe_put_req_headers(headers, nil), do: headers
  defp maybe_put_req_headers(headers, []), do: headers

  defp maybe_put_req_headers(headers, list) when is_list(list) do
    headers ++ [{"access-control-request-headers", Enum.join(list, ",")}]
  end

  defp maybe_put_req_headers(headers, val) when is_binary(val) do
    headers ++ [{"access-control-request-headers", val}]
  end

  defp first_req_header(conn, name) do
    conn |> get_req_header(name) |> List.first()
  end

  defp first_resp_header(conn, name) do
    conn |> get_resp_header(name) |> List.first()
  end

  defp split_resp_header_tokens(conn, name, normalize_fn) do
    conn
    |> get_resp_header(name)
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&(&1 |> String.trim() |> normalize_fn.()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end
end

defmodule Smalt.ServengineSim.CorsParity.Endpoint do
  @moduledoc """
  Simulated servengine API Plug.Router behind an AWS ALB, mounting
  `Smalt.ServengineSim.CorsParity` before `:match`/`:dispatch` so browser
  `OPTIONS` preflights succeed for `CORS_ORIGINS` and all `servengine-frontend`
  headers.
  """

  use Plug.Router, init_mode: :runtime

  plug(Smalt.ServengineSim.CorsParity)
  plug(:match)
  plug(:dispatch)

  get "/healthz" do
    send_json(conn, 200, %{"status" => "ok"})
  end

  post "/api/rpc" do
    echo_frontend_headers(conn, "/api/rpc")
  end

  get "/api/session" do
    echo_frontend_headers(conn, "/api/session")
  end

  options _ do
    send_json(conn, 403, %{"error" => "cors_origin_denied"})
  end

  match _ do
    send_json(conn, 404, %{"error" => "not_found"})
  end

  defp echo_frontend_headers(conn, path) do
    headers =
      Map.new(Smalt.ServengineSim.CorsParity.servengine_frontend_headers(), fn name ->
        val = conn |> get_req_header(String.downcase(name)) |> List.first()
        {name, val}
      end)

    send_json(conn, 200, %{"status" => "ok", "path" => path, "headers" => headers})
  end

  defp send_json(conn, status, payload) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(payload))
  end
end
