defmodule Smalt.Messaging.Kafka.Sasl do
  @moduledoc """
  AZ-1 — Kafka SASL admission kernel (pure module, no socket ownership).

  Config posture (fail-closed): with no `config :smalt, kafka: [...]`
  entry `required?/0` is true and every connection boots in phase
  `:await_sasl`. Only an explicit `sasl_required: false` (dev opt-out)
  restores the open pre-SASL surface.

  Config read site (raw Application reads by law — `lib/smalt/config.ex`
  is GENERATED, never hand-edited):

  - `config :smalt, kafka: [sasl_required: true, sasl_mechanisms: [:plain]]`
    → every new connection boots in phase `:await_sasl` and only
    SaslHandshake (17) / SaslAuthenticate (36) / ApiVersions (18) are
    routable until authentication succeeds.

  Mechanisms: `:plain` (RFC 4616 — non-blank authcid + password, dev-STS
  posture: with explicit `sasl_required: false` any non-blank pair is
  admitted; otherwise (default) the pair must match `sasl_credentials` (constant-time,
  none configured => refused). Blank is refused
  `{:refused, :invalid_client}`); `:anonymous` admitted only when
  configured AND `Smalt.Config.auth_mode()` is not `:enforce`.

  Named falsifier: an UNADVERTISED mechanism on SaslHandshake must answer
  error 33 (UNSUPPORTED_SASL_MECHANISM) followed by a connection kill —
  never a parse guess of an unconfigured mechanism.
  """

  alias Smalt.Config

  @type plain_creds :: {:ok, binary(), binary(), binary()} | {:error, :malformed_plain}

  @doc "Configured SASL mechanisms (atoms); default [:plain] (default-off posture)."
  @spec mechanisms() :: [atom()]
  def mechanisms do
    Application.get_env(:smalt, :kafka, [])[:sasl_mechanisms] || [:plain]
  end

  @doc """
  SASL-required posture — fail-closed: required unless config explicitly sets
  `sasl_required: false` (loud dev opt-out).
  """
  @spec required?() :: boolean()
  def required? do
    Application.get_env(:smalt, :kafka, [])[:sasl_required] != false
  end

  @doc "Wire mechanism name for a configured mechanism atom."
  @spec wire_name(atom()) :: String.t()
  def wire_name(:plain), do: "PLAIN"
  def wire_name(:anonymous), do: "ANONYMOUS"

  @doc """
  RFC 4616 SASL PLAIN auth message: one i32 length prefix over
  `authzid <<0>> authcid <<0>> password`. Exactly three nul-separated
  fields; a shape violation is `{:error, :malformed_plain}` (crash-only,
  never a best-effort guess).
  """
  @spec parse_plain(binary()) :: plain_creds()
  def parse_plain(
        <<len::unsigned-integer-size(32), blob::binary-size(len)-unit(8)>> = auth_bytes
      )
      when byte_size(auth_bytes) == len + 4 do
    case :binary.split(blob, <<0>>, [:global]) do
      [authzid, authcid, password] ->
        {:ok, authzid, authcid, password}

      _ ->
        {:error, :malformed_plain}
    end
  end

  def parse_plain(_), do: {:error, :malformed_plain}

  @doc """
  Admit or refuse one mechanism/credential pair. `:ok`-class returns are
  `{:ok, principal}`; refusals are typed `{:refused, reason}`.
  """
  @spec authenticate(atom(), term()) :: {:ok, term()} | {:refused, atom()} | {:error, :malformed_plain}
  def authenticate(:plain, {:ok, _authzid, authcid, password}) do
    cond do
      blank?(authcid) or blank?(password) -> {:refused, :invalid_client}
      not required?() -> {:ok, authcid}
      true -> verify_plain(authcid, password)
    end
  end

  def authenticate(:plain, {:error, :malformed_plain}), do: {:error, :malformed_plain}

  def authenticate(:anonymous, _token) do
    cond do
      :anonymous not in mechanisms() -> {:refused, :anonymous_not_configured}
      Config.auth_mode() == :enforce -> {:refused, :anonymous_under_enforce}
      true -> {:ok, :anonymous}
    end
  end

  def authenticate(_mechanism, _creds), do: {:refused, :unsupported_mechanism}

  @doc """
  Configured PLAIN credential store: `config :smalt, kafka: [sasl_credentials:
  %{"user" => "password"}]` (map or keyword/list of `{user, password}`).
  Empty when unconfigured.
  """
  @spec credentials() :: [{binary(), binary()}]
  def credentials do
    case Application.get_env(:smalt, :kafka, [])[:sasl_credentials] do
      m when is_map(m) -> Enum.map(m, fn {u, p} -> {to_string(u), to_string(p)} end)
      l when is_list(l) -> Enum.map(l, fn {u, p} -> {to_string(u), to_string(p)} end)
      _ -> []
    end
  end

  # With sasl_required: true the pair must match the configured store
  # (V2611-2435). No store configured => refuse (fail closed). Every entry is
  # compared (no early exit) with a constant-time compare.
  defp verify_plain(authcid, password) do
    matched =
      Enum.reduce(credentials(), false, fn {u, p}, acc ->
        user_ok = secure_eq?(u, authcid)
        pass_ok = secure_eq?(p, password)
        (user_ok and pass_ok) or acc
      end)

    if matched, do: {:ok, authcid}, else: {:refused, :invalid_client}
  end

  defp secure_eq?(a, b) do
    # hash first so unequal lengths do not leak through compare timing
    :crypto.hash_equals(:crypto.hash(:sha256, a), :crypto.hash(:sha256, b))
  end

  defp blank?(b) when is_binary(b), do: b == ""
  defp blank?(nil), do: true
end
