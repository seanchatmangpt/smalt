defmodule Smalt.FnoxHeadersPlug do
  @moduledoc """
  Plug that attaches required cross-origin isolation, preview, and strict
  self-only WASM Content-Security-Policy headers to every response.

  ## Options

    * `:profile_id` - optional crypto profile identifier (`0x0014` or `0x0015`,
      default `nil`). When set, emits `"x-fnox-crypto-profile"` as `"0x0014"`
      or `"0x0015"`. Any other value or duplicate `:profile_id` entry raises
      `ArgumentError` (fail-closed).
  """

  @behaviour Plug

  import Plug.Conn

  @csp "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; object-src 'none'; form-action 'none'"

  @base_headers [
    {"cross-origin-opener-policy", "same-origin"},
    {"cross-origin-embedder-policy", "require-corp"},
    {"cross-origin-resource-policy", "same-origin"},
    {"x-robots-tag", "noindex, nofollow"},
    {"x-content-type-options", "nosniff"},
    {"content-security-policy", @csp}
  ]

  @type profile_id :: 0x0014 | 0x0015 | nil
  @type opts :: [profile_id: profile_id()] | %{optional(:profile_id) => profile_id()}
  @type normalized_opts :: %{profile_header: String.t() | nil}

  @impl Plug
  @spec init(opts() | normalized_opts()) :: normalized_opts()
  def init(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list or plain map options, got: #{inspect(opts)}"
    end

    case opts |> Keyword.keys() |> Enum.reject(&(&1 == :profile_id)) |> Enum.uniq() do
      [] ->
        :ok

      unknown_keys ->
        raise ArgumentError,
              "unknown option key(s): #{inspect(unknown_keys)}; only :profile_id is allowed"
    end

    case Keyword.get_values(opts, :profile_id) do
      [] ->
        %{profile_header: nil}

      [profile_id] ->
        %{profile_header: encode_profile_id!(profile_id)}

      values ->
        raise ArgumentError,
              "mixed or duplicate :profile_id values: #{inspect(values)}; expected a single 0x0014 or 0x0015"
    end
  end

  def init(%{profile_header: header} = normalized)
      when map_size(normalized) == 1 and header in [nil, "0x0014", "0x0015"] do
    normalized
  end

  def init(opts) when is_map(opts) and is_map_key(opts, :__struct__) do
    raise ArgumentError,
          "expected keyword list or plain map options, got struct: #{inspect(opts)}"
  end

  def init(opts) when is_map(opts) do
    case Map.to_list(opts) do
      [] ->
        %{profile_header: nil}

      [{:profile_id, profile_id}] ->
        %{profile_header: encode_profile_id!(profile_id)}

      _ ->
        unknown_keys =
          opts
          |> Map.keys()
          |> Enum.reject(&(&1 == :profile_id))

        raise ArgumentError,
              "unknown option key(s): #{inspect(unknown_keys)}; only :profile_id is allowed"
    end
  end

  def init(opts) do
    raise ArgumentError, "expected keyword list or plain map options, got: #{inspect(opts)}"
  end

  @impl Plug
  @spec call(Plug.Conn.t(), normalized_opts() | opts()) :: Plug.Conn.t()
  def call(conn, %{profile_header: header} = opts)
      when map_size(opts) == 1 and header in [nil, "0x0014", "0x0015"] do
    conn
    |> put_base_headers()
    |> maybe_put_profile_header(header)
  end

  def call(conn, opts) do
    call(conn, init(opts))
  end

  defp put_base_headers(conn) do
    Enum.reduce(@base_headers, conn, fn {name, value}, acc ->
      put_resp_header(acc, name, value)
    end)
  end

  defp maybe_put_profile_header(conn, nil), do: delete_resp_header(conn, "x-fnox-crypto-profile")

  defp maybe_put_profile_header(conn, header) do
    put_resp_header(conn, "x-fnox-crypto-profile", header)
  end

  defp encode_profile_id!(nil), do: nil
  defp encode_profile_id!(0x0014), do: "0x0014"
  defp encode_profile_id!(0x0015), do: "0x0015"

  defp encode_profile_id!(other) do
    raise ArgumentError,
          "invalid :profile_id #{inspect(other)}; expected 0x0014, 0x0015, or nil"
  end
end
