defmodule Smalt.HTTP.CORS do
  @moduledoc """
  Vendor-inline CORS face (disclosed compile-freeze unblock, kv7 lane,
  v26.10.31): the cors_plug hex dep was removed at 9a3d0a79 while its three
  router consumers (egress_router.ex:61, arm_gateway/router.ex:57,
  mcp/router.ex:111) still called `CORSPlug` — every 8443/9443/9545 request
  answered runtime-500 at HEAD (witnessed live: "egress_router crash 500 ...
  CORSPlug.init/1 is undefined"). This module restores cors_plug's PINNED
  wire law byte-identical, without re-adding the dep. The law lives in
  test/integration/cors_headers_knob_test.exs (preflight 204, allow-origin
  "*" under default ["*"], allow-headers echo for ["*"], allowlist join ",")
  and test/integration/healthz_cors_test.exs (disallowed origin -> NO header,
  no-Origin pass-through untouched).
  """
  import Plug.Conn

  def init(opts), do: opts

  # cors_plug wire law (pinned by cors_headers_knob_test.exs):
  #   * no Origin header  -> pass-through untouched (never halted)
  #   * disallowed Origin -> NO allow headers, pass-through
  #   * allowed Origin    -> access-control-allow-origin ("*" under the
  #     default ["*"], else the request origin echoed)
  #   * headers ["*"]     -> access-control-allow-headers echoes the request's
  #     access-control-request-headers verbatim
  #   * headers allowlist -> access-control-allow-headers is the CONFIGURED
  #     list joined with "," (pinned: "authorization,x-ms-version")
  #   * preflight (OPTIONS + allowed Origin) -> 204, halted
  @loopback_hosts ["localhost", "127.0.0.1", "[::1]", "::1"]

  @doc """
  Default CORS allowlist marker: loopback origins (any port, http or https).
  Pass `origin: :loopback` to `init/1`, or use `resolve_origins/1`.
  """
  def loopback_origin?(origin) when is_binary(origin) do
    case URI.parse(origin) do
      %URI{scheme: s, host: h, path: p}
      when s in ["http", "https"] and h != nil and p in [nil, ""] ->
        h in @loopback_hosts

      _ ->
        false
    end
  end

  def loopback_origin?(_), do: false

  @doc """
  Resolves a configured origin list. `nil` or `:loopback` yields `:loopback`
  (loopback-only default); a list passes through, including an explicit `["*"]`.

      iex> Smalt.HTTP.CORS.resolve_origins(nil)
      :loopback
      iex> Smalt.HTTP.CORS.resolve_origins(["https://a.example"])
      ["https://a.example"]
  """
  def resolve_origins(nil), do: :loopback
  def resolve_origins(:loopback), do: :loopback
  def resolve_origins(list) when is_list(list), do: list

  @doc """
  Request-path origin resolution. Precedence: the surface-specific key
  (`legacy_key`, e.g. `:egress_cors_origins`) when explicitly set, then
  `config :smalt, :cors_allowed_origins`, else `:loopback`. `["*"]` is only
  produced by explicit config.
  """
  def configured_origins(legacy_key \\ nil) do
    specific = if legacy_key, do: Application.get_env(:smalt, legacy_key)
    resolve_origins(specific || Application.get_env(:smalt, :cors_allowed_origins))
  end

  @doc """
  Host allowlist check. `hosts` defaults to `:smalt, :allowed_hosts`, falling
  back to loopback hosts. An entry `"*"` admits any host (explicit opt-in).

      iex> Smalt.HTTP.CORS.host_allowed?("localhost", nil)
      true
      iex> Smalt.HTTP.CORS.host_allowed?("evil.example", nil)
      false
      iex> Smalt.HTTP.CORS.host_allowed?("a.example", ["a.example"])
      true
  """
  def host_allowed?(host, hosts \\ nil) when is_binary(host) do
    hosts = hosts || Application.get_env(:smalt, :allowed_hosts) || @loopback_hosts
    h = String.downcase(host)
    Enum.any?(hosts, fn a -> a == "*" or String.downcase(a) == h end)
  end

  def call(conn, opts) do
    origins = Keyword.get(opts, :origin, [])
    headers = Keyword.get(opts, :headers, [])

    # With an allowlist the response depends on Origin on EVERY branch
    # (listed, non-listed, absent): a cache must never serve one origin's
    # answer to another.
    conn = if wildcard?(origins), do: conn, else: add_vary(conn, "origin")

    case get_req_header(conn, "origin") do
      [] ->
        conn

      [origin | _] ->
        case origin_allowed(origins, origin) do
          nil ->
            conn

          allow_origin ->
            conn
            |> put_resp_header("access-control-allow-origin", allow_origin)
            |> put_allow_headers(headers, conn)
            |> maybe_preflight()
        end
    end
  end

  @doc """
  Merge-aware Vary: appends `token` unless an existing Vary already names it
  (case-insensitive, or `*`). Never clobbers an existing value.
  """
  def add_vary(conn, token) do
    existing =
      conn
      |> get_resp_header("vary")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    lower = String.downcase(token)

    if Enum.any?(existing, &(&1 == "*" or String.downcase(&1) == lower)) do
      conn
    else
      put_resp_header(conn, "vary", Enum.join(existing ++ [token], ", "))
    end
  end

  defp wildcard?(["*" | _]), do: true
  defp wildcard?(_), do: false

  # Returns the access-control-allow-origin value, or nil when the origin is
  # not admitted.
  defp origin_allowed(:loopback, origin),
    do: if(loopback_origin?(origin), do: origin, else: nil)

  defp origin_allowed(["*" | _], _origin), do: "*"

  defp origin_allowed([allowed | rest], origin) do
    if allowed == origin do
      origin
    else
      origin_allowed(rest, origin)
    end
  end

  defp origin_allowed([], _origin), do: nil

  defp put_allow_headers(conn, ["*"], req) do
    case get_req_header(req, "access-control-request-headers") do
      [] -> conn
      [echo | _] ->
        conn
        |> put_resp_header("access-control-allow-headers", echo)
        |> add_vary("access-control-request-headers")
    end
  end

  defp put_allow_headers(conn, list, _req) when is_list(list) do
    put_resp_header(conn, "access-control-allow-headers", Enum.join(list, ","))
  end

  defp put_allow_headers(conn, _other, _req), do: conn

  # Preflight = OPTIONS carrying an admitted Origin: answer 204 and halt.
  # A plain OPTIONS without an Origin passed through above untouched.
  defp maybe_preflight(%Plug.Conn{method: "OPTIONS"} = conn) do
    conn
    |> send_resp(:no_content, "")
    |> halt()
  end

  defp maybe_preflight(conn), do: conn
end
