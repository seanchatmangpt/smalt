defmodule Smalt.Auth.Sas do
  @moduledoc """
  Azure Blob service SAS (Shared Access Signature) query-token verification
  (GAP-AUD1-03).

  Verifies a service SAS token presented as query parameters (`sp`, `st`,
  `se`, `spr`, `sv`, `sr`, `sig`) against the storage account key, per the
  real Azure service-SAS string-to-sign (version 2018-11-09 shape):

      sp \n st \n se \n canonicalizedresource \n signedidentifier \n
      sip \n spr \n sv \n sr \n rscc \n rscd \n rsce \n rscl \n rsct

  The canonicalized resource is the lowercased `/blob/{account}/{container}`
  (plus `/{blob}` when the request names a blob) taken from the request
  path — never from the token, so a token minted for one container cannot be
  replayed against another.

  Fail-closed: a missing account key, a bad signature, an unparsable or
  lapsed expiry each refuse. The egress router's `blob_route_guarded/2`
  maps `:bad_signature`/`:no_key`/`:malformed` to 401 with the KD-15-
  enriched `WWW-Authenticate` challenge class, and a live-signature
  permission mismatch to 403 `AuthorizationPermissionMismatch`.
  """

  @valid_permissions ~w(r c w d l a p)

  @doc """
  Verifies the SAS query token on `conn`.

  Returns:

    * `{:ok, permissions}` — signed permission letters; the request is
      admitted with those permissions only (also stored in
      `conn.private[:smalt_sas_permissions]`)
    * `{:error, :not_sas}` — no `sig` query param (caller falls through to
      the x-ms-version guard, behaviour unchanged)
    * `{:error, :no_key}` — no account key configured (fail-closed)
    * `{:error, :bad_signature}`
    * `{:error, :expired}` — signed window refusal: expiry `se` in the past
      or start `st` in the future (both bounds of the signed validity window)
    * `{:error, :ip_mismatch}` — the signed IP constraint (`sip`) does not
      cover the request's source address (403 AuthorizationSourceIPMismatch)
    * `{:error, :protocol_mismatch}` — the signed protocol constraint (`spr`)
      does not admit the request scheme (403 AuthorizationProtocolMismatch)
    * `{:error, :malformed}` — missing required params / bad base64 / bad sp
      / unparsable `st` or `sip`
  """
  @spec verify(Plug.Conn.t()) ::
          {:ok, String.t()}
          | {:error, :not_sas | :no_key | :bad_signature | :expired | :malformed}
  def verify(%Plug.Conn{} = conn) do
    verify(conn, [])
  end

  @doc """
  Verify with options. `:peer_ip` (a `{a, b, c, d}` IPv4 tuple) overrides
  `conn.remote_ip` as the effective source address — the synthetic-peer seam
  for courts: on the real wire the caller omits it and `conn.remote_ip`
  (Populated by Plug from `:peer_data`) is the real origin. Every other
  check is unchanged.
  """
  @spec verify(Plug.Conn.t(), keyword()) ::
          {:ok, String.t()}
          | {:error,
             :not_sas | :no_key | :bad_signature | :expired | :malformed | :ip_mismatch | :protocol_mismatch}
  def verify(%Plug.Conn{} = conn, opts) when is_list(opts) do
    params = conn.query_params

    if is_binary(params["sig"]) and params["sig"] != "" do
      peer_ip = Keyword.get(opts, :peer_ip, conn.remote_ip)
      verify_token(params, conn, peer_ip)
    else
      {:error, :not_sas}
    end
  end

  @doc """
  Maps an HTTP method to the SAS permission letter it requires:
  GET/HEAD → `r`, DELETE → `d`, PUT/POST → `w` (`authorized?/2` also accepts
  `c` for a PUT requirement — create implies create, write implies create).
  """
  def required_permission(m) when m in ["GET", "HEAD"], do: "r"
  def required_permission("DELETE"), do: "d"
  def required_permission(m) when m in ["PUT", "POST"], do: "w"

  @doc """
  True when the signed permission string `sp` covers the required letter.
  `w` implies `c` (write grants create on the blob surface).
  """
  def authorized?(sp, required) when is_binary(sp) do
    perms = MapSet.new(String.graphemes(sp))
    MapSet.member?(perms, required) or (required == "c" and MapSet.member?(perms, "w"))
  end

  @doc """
  Independent mint side for tests and tooling: builds the same
  string-to-sign the verification path builds and signs it with the given
  account key, exactly as real Azure client libraries do. Kept public so the
  wire courts can construct tokens without importing the verifier's private
  signer.
  """
  def mint(params, account_key, _opts \\ []) when is_map(params) do
    account = Map.get(params, "account", "")
    container = Map.get(params, "container", "")
    blob = Map.get(params, "blob")

    canonical =
      "/blob/" <> Enum.join(Enum.reject([account, container, blob], &(&1 in [nil, ""])), "/")

    sp = Map.get(params, "sp", "r")
    st = Map.get(params, "st", "")
    se = Map.get(params, "se") || raise ArgumentError, "params must include se"
    sv = Map.get(params, "sv", "2021-12-02")
    spr = Map.get(params, "spr", "")
    sr = Map.get(params, "sr", if(container == "", do: "account", else: "c"))
    # sip (signed IP range) — signed, same slot the verifier reads
    sip = Map.get(params, "sip", "")

    string_to_sign =
      Enum.join(
        [
          sp,
          st,
          se,
          String.downcase(canonical),
          "",
          sip,
          spr,
          sv,
          sr,
          "",
          "",
          "",
          "",
          ""
        ],
        "\n"
      )

    :crypto.mac(:hmac, :sha256, account_key, string_to_sign)
    |> Base.encode64()
  end

  # -- internals ------------------------------------------------------------

  # Signature verification happens FIRST (audit A13 #3): window/IP checks only
  # run after a valid HMAC, so timing/error channels never leak window state
  # for an unsigned token.
  defp verify_token(params, conn, peer_ip) do
    if is_binary(params["skoid"]) and params["skoid"] != "" do
      verify_user_delegation_token(params, conn, peer_ip)
    else
      verify_service_token(params, conn, peer_ip)
    end
  end

  defp verify_user_delegation_token(params, conn, peer_ip) do
    account = List.first(conn.path_info) || ""

    with {:ok, udk} <-
           Smalt.DataPlane.Blob.UserDelegationKey.lookup(
             account,
             params["skoid"],
             params["sktid"],
             params["skt"],
             params["ske"],
             params["sks"],
             params["skv"]
           ),
         {:ok, sig} <- decode_sig(params["sig"]),
         :ok <- required_params(params) do
      string_to_sign =
        Enum.join(
          [
            params["sp"] || "",
            params["st"] || "",
            params["se"],
            udsas_canonical_resource_from_conn(conn),
            params["skoid"] || "",
            params["sktid"] || "",
            params["skt"] || "",
            params["ske"] || "",
            params["sks"] || "",
            params["skv"] || "",
            params["saoid"] || "",
            params["suoid"] || "",
            params["scid"] || "",
            params["sip"] || "",
            params["spr"] || "",
            params["sv"] || "",
            params["sr"] || "",
            params["snapshot"] || "",
            params["ses"] || "",
            params["rscc"] || "",
            params["rscd"] || "",
            params["rsce"] || "",
            params["rscl"] || "",
            params["rsct"] || ""
          ],
          "\n"
        )

      expected = Base.encode64(:crypto.mac(:hmac, :sha256, udk.raw_key, string_to_sign))

      if Plug.Crypto.secure_compare(expected, sig) do
        with :ok <- check_udk_expiry(udk.expiry),
             :ok <- check_window(params),
             :ok <- check_signed_ip(params, peer_ip),
             :ok <- check_protocol(params, conn.scheme) do
          validate_permissions(params)
        end
      else
        {:error, :bad_signature}
      end
    else
      :error -> {:error, :bad_signature}
      {:error, _} = err -> err
    end
  end

  defp check_udk_expiry(expiry) do
    if DateTime.compare(expiry, DateTime.utc_now()) == :lt do
      {:error, :expired}
    else
      :ok
    end
  end

  defp udsas_canonical_resource_from_conn(conn) do
    case conn.path_info do
      [account, container | blob_segs] ->
        acct = account |> URI.decode() |> String.split("/") |> List.last() |> String.downcase()
        cont = container |> URI.decode() |> String.downcase()
        rest = Enum.map(blob_segs, &URI.decode/1)
        "/blob/" <> Enum.join([acct, cont | rest], "/")

      other ->
        "/blob/" <> (other |> Enum.map(&(&1 |> URI.decode() |> String.downcase())) |> Enum.join("/"))
    end
  end

  defp verify_service_token(params, conn, peer_ip) do
    with {:ok, key} <- account_key(),
         {:ok, sig} <- decode_sig(params["sig"]),
         :ok <- required_params(params) do
      string_to_sign =
        Enum.join(
          [
            params["sp"] || "",
            params["st"] || "",
            params["se"],
            canonical_resource_from_conn(conn),
            # signedIdentifier (container-level ACL policy id) — not modelled
            "",
            # sip (signed IP range) — signed AND enforced post-verify
            # (audit A13 #2)
            params["sip"] || "",
            params["spr"] || "",
            params["sv"] || "",
            params["sr"] || "",
            params["rscc"] || "",
            params["rscd"] || "",
            params["rsce"] || "",
            params["rscl"] || "",
            params["rsct"] || ""
          ],
          "\n"
        )

      expected = Base.encode64(:crypto.mac(:hmac, :sha256, key, string_to_sign))

      if Plug.Crypto.secure_compare(expected, sig) do
        with :ok <- check_window(params),
             :ok <- check_signed_ip(params, peer_ip),
             :ok <- check_protocol(params, conn.scheme) do
          validate_permissions(params)
        end
      else
        {:error, :bad_signature}
      end
    end
  end

  defp validate_permissions(params) do
    sp = params["sp"] || ""

    if sp != "" and Enum.all?(String.graphemes(sp), &(&1 in @valid_permissions)) do
      {:ok, sp}
    else
      {:error, :malformed}
    end
  end

  defp decode_sig(sig) do
    case Base.decode64(sig) do
      {:ok, _} -> {:ok, sig}
      :error -> {:error, :malformed}
    end
  end

  defp account_key do
    case Application.get_env(:smalt, :blob_account_key) ||
           System.get_env("SMALT_BLOB_ACCOUNT_KEY") do
      nil -> {:error, :no_key}
      key when is_binary(key) -> {:ok, key}
      _ -> {:error, :no_key}
    end
  end

  defp required_params(params) do
    if is_binary(params["se"]) and params["se"] != "" do
      :ok
    else
      {:error, :malformed}
    end
  end

  # Enforces BOTH bounds of the signed validity window (audit A13 #1): `se`
  # in the past → :expired, `st` in the future → :expired (same typed shape;
  # the router's 403 AuthorizationFailure covers window refusals either way).
  # An unparsable st is :malformed, fail-closed.
  defp check_window(params) do
    with {:ok, se, _offset} <- parse_iso(params["se"]),
         {:ok, window_start, _offset} <- parse_start(params["st"]) do
      now = DateTime.utc_now()

      st_ok =
        is_nil(window_start) or DateTime.compare(now, window_start) in [:gt, :eq]

      if DateTime.compare(se, now) == :lt or not st_ok do
        {:error, :expired}
      else
        :ok
      end
    end
  end

  defp parse_iso(value) when is_binary(value) and value != "" do
    case DateTime.from_iso8601(value) do
      {:ok, dt, offset} -> {:ok, dt, offset}
      {:error, _reason} -> {:error, :malformed}
    end
  end

  defp parse_iso(_), do: {:error, :malformed}

  # st is optional (empty == no signed start bound).
  defp parse_start(st) when is_binary(st) and st != "", do: parse_iso(st)
  defp parse_start(_), do: {:ok, nil, 0}

  # Enforces the signed IP constraint `sip` (audit A13 #2) AFTER signature
  # verification. Supported syntax: comma-separated single IPv4 addresses or
  # IPv4 CIDR ranges (a.b.c.d/nn). The signature still folds the RAW `sip`
  # string in, so a token minted with an IPv6 range still fails here on
  # comparison rather than being accepted — limitation documented, no
  # dependencies added.
  # Enforces the signed IP constraint `sip` AFTER signature verification.
  # Out-of-range → typed `:ip_mismatch` (surfaced as 403
  # AuthorizationSourceIPMismatch by the egress mapping — real Azure parity,
  # distinct from the signature face). Supported syntax: comma-separated
  # single IPv4 addresses or IPv4 CIDR ranges (a.b.c.d/nn).
  defp check_signed_ip(params, peer_ip) do
    case params["sip"] do
      sip when is_binary(sip) and sip != "" ->
        if Enum.any?(String.split(sip, ","), &ip_in_range?(peer_ip, &1)) do
          :ok
        else
          {:error, :ip_mismatch}
        end

      _ ->
        :ok
    end
  end

  # Enforces the signed protocol constraint `spr` AFTER signature
  # verification. Token values are comma-separated subsets of
  # {"https", "http"} (Azure canonical order "https,https,http" tolerated by
  # set semantics). Request scheme :https is admitted by any token listing
  # "https"; scheme :http requires an explicit "http" entry. A malformed
  # token (any element not http/https) is fail-closed :malformed.
  defp check_protocol(params, scheme) do
    case params["spr"] do
      spr when is_binary(spr) and spr != "" ->
        entries = spr |> String.split(",") |> Enum.map(&String.trim/1)

        if Enum.all?(entries, &(&1 in ["https", "http"])) do
          cond do
            scheme == :https and "https" in entries -> :ok
            scheme == :http and "http" in entries -> :ok
            true -> {:error, :protocol_mismatch}
          end
        else
          {:error, :malformed}
        end

      _ ->
        :ok
    end
  end

  defp ip_in_range?(remote, range) do
    range = String.trim(range)

    case String.split(range, "/", parts: 2) do
      [ip] -> parse_ipv4(ip) == {:ok, remote}
      [ip, prefix] -> cidr_match?(remote, ip, prefix)
      _ -> false
    end
  end

  defp parse_ipv4(s) when is_binary(s) do
    case String.split(s, ".") do
      [a, b, c, d] ->
        octets = [a, b, c, d] |> Enum.map(&Integer.parse/1) |> Enum.map(&elem(&1, 0))

        if length(octets) == 4 and Enum.all?(octets, &(&1 in 0..255)) and
             Enum.all?(String.split(s, "."), &Regex.match?(~r/^\d+$/, &1)) do
          {:ok, List.to_tuple(octets)}
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp parse_ipv4(_), do: :error

  defp cidr_match?(remote, ip, prefix) do
    with {:ok, base} <- parse_ipv4(ip),
         {p, ""} <- Integer.parse(prefix),
         true <- p in 0..32,
         {:ok, mask} <- cidr_mask(p) do
      :erlang.band(ipv4_to_int(base), mask) == :erlang.band(ipv4_to_int(remote), mask)
    else
      _ -> false
    end
  end

  defp cidr_mask(0), do: {:ok, 0}

  defp cidr_mask(p) when p in 1..32,
    do: {:ok, :erlang.band(:erlang.bsl(0xFFFFFFFF, 32 - p), 0xFFFFFFFF)}

  defp ipv4_to_int({a, b, c, d}), do: a * 16_777_216 + b * 65_536 + c * 256 + d

  defp canonical_resource_from_conn(conn) do
    "/blob/" <>
      (conn.path_info |> Enum.map(&(&1 |> URI.decode() |> String.downcase())) |> Enum.join("/"))
  end
end
