defmodule Smalt.FnoxHostRouter do
  @moduledoc """
  Host-aware Plug router for local zero-GCP `fnox.io` surfaces hosted on Smalt.

  Applies `Smalt.FnoxHeadersPlug` on every request, resolves and classifies the
  effective host fail-closed, and serves capability/probe endpoints without
  requiring any GCP infrastructure.
  """

  use Plug.Router

  @wire_calver "0x2612_2100"
  @sandbox_host_re ~r/\A([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)\.fnox\.(?:io|localhost)\z/
  @local_hosts ["localhost", "127.0.0.1", "::1", "[::1]"]
  @loopback_ips [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]

  plug(Smalt.FnoxHeadersPlug)
  plug(:resolve_and_classify_host)
  plug(:match)
  plug(:dispatch)

  @doc """
  Resolves the effective host for a `Plug.Conn`.

  The `"x-fnox-host"` override header is honored strictly for local zero-GCP
  testing when `conn.remote_ip` is loopback (`{127, 0, 0, 1}` or
  `{0, 0, 0, 0, 0, 0, 0, 1}`) and `conn.host` is a loopback host
  (`"localhost"`, `"127.0.0.1"`, `"::1"`, or `"[::1]"`).
  """
  @spec resolve_host(Plug.Conn.t()) :: String.t()
  def resolve_host(%Plug.Conn{} = conn) do
    conn_host = normalize_host(conn.host)

    if loopback_remote?(conn.remote_ip) and conn_host in @local_hosts do
      case Plug.Conn.get_req_header(conn, "x-fnox-host") do
        [override | _] when is_binary(override) ->
          case normalize_host(override) do
            "" -> conn_host
            normalized -> normalized
          end

        _ ->
          conn_host
      end
    else
      conn_host
    end
  end

  @doc """
  Classifies a normalized host string into an fnox surface atom/tuple.
  """
  @spec classify_host(String.t()) ::
          :platform | :clearing | {:sandbox, String.t()} | :root | :unknown
  def classify_host(host) when is_binary(host) do
    case normalize_host(host) do
      h when h in ["platform.fnox.io", "platform.fnox.localhost"] ->
        :platform

      h when h in ["clearing.fnox.io", "clearing.fnox.localhost"] ->
        :clearing

      h when h in ["fnox.io", "fnox.localhost"] ->
        :root

      normalized ->
        case Regex.run(@sandbox_host_re, normalized) do
          [_, subdomain] -> {:sandbox, subdomain}
          _ -> :unknown
        end
    end
  end

  @doc """
  Returns the string identifier for a classified surface.
  """
  @spec surface_name(:platform | :clearing | {:sandbox, String.t()} | :root | :unknown) ::
          String.t()
  def surface_name(:platform), do: "platform"
  def surface_name(:clearing), do: "clearing"
  def surface_name({:sandbox, subdomain}), do: "sandbox:#{subdomain}"
  def surface_name(:root), do: "root"
  def surface_name(:unknown), do: "unknown"

  get "/healthz" do
    surface = conn.assigns[:fnox_surface]

    send_json(conn, 200, %{
      "status" => "ok",
      "substrate" => "smalt",
      "gcp_required" => false,
      "surface" => surface_name(surface)
    })
  end

  get "/readyz" do
    send_json(conn, 200, %{
      "ready" => true,
      "substrate" => "smalt",
      "wire_calver" => @wire_calver,
      "gcp_required" => false
    })
  end

  get "/fnox/capabilities" do
    surface = conn.assigns[:fnox_surface]
    sandbox? = match?({:sandbox, _}, surface)

    human_escalation_verbs =
      if sandbox? do
        []
      else
        ["request_human_review", "escalate"]
      end

    send_json(conn, 200, %{
      "surface" => surface_name(surface),
      "sandbox_preview_only" => sandbox?,
      "human_escalation_verbs" => human_escalation_verbs,
      "coop_coep" => true,
      "noindex" => true,
      "hosting_mode" => "smalt_local_zero_gcp"
    })
  end

  match _ do
    send_json(conn, 404, %{"error" => "NOT_FOUND"})
  end

  defp resolve_and_classify_host(conn, _opts) do
    host = resolve_host(conn)
    surface = classify_host(host)

    conn =
      conn
      |> assign(:fnox_host, host)
      |> assign(:fnox_surface, surface)

    if surface == :unknown do
      conn
      |> send_json(404, %{"error" => "UNKNOWN_FNOX_HOST"})
      |> halt()
    else
      conn
    end
  end

  defp loopback_remote?(ip), do: ip in @loopback_ips

  defp normalize_host(nil), do: ""

  defp normalize_host(host) when is_binary(host) do
    host
    |> String.trim()
    |> String.downcase()
    |> strip_port()
  end

  defp strip_port("[" <> rest = ipv6) do
    case :binary.match(rest, "]") do
      {idx, 1} -> binary_part(ipv6, 0, idx + 2)
      :nomatch -> ipv6
    end
  end

  defp strip_port(host) do
    case String.split(host, ":") do
      [hostname, _port] -> hostname
      _ -> host
    end
  end

  defp send_json(conn, status, payload) do
    body = Jason.encode!(payload)

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, body)
  end
end
