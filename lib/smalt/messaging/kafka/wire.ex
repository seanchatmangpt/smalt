defmodule Smalt.Messaging.Kafka.Wire do
  @moduledoc """
  AZ-1 — Kafka binary protocol wire codec (AZ-1 minimal real face).

  Terminates the Kafka wire protocol directly (no PaaS wrapper). Protocol
  reference: Kafka protocol guide —
  https://kafka.apache.org/protocol#The_Messaging_Protocol (request header:
  int32 size | int16 api_key | int16 api_version | int32 correlation_id |
  client_id nullable string; response header: int32 size | int32
  correlation_id | body). All integers big-endian.

  Version matrix (AZ-1 scope, honest): we ADVERTISE only the versions this
  face serves. Flexible versions (KIP-482 compact types + tag sections)
  begin at ApiVersions v3 / Metadata v9 / Produce v9 / Fetch v12 — we cap
  every API strictly below its flexible threshold, so the whole served
  surface is classic fixed-width framing (no compact strings, no tags).

  Served matrix:

  | api | key | versions served | flexible from |
  |---|---|---|---|
  | Produce | 0 | 0..3 | v9 |
  | Fetch | 1 | 0..3 | v12 |
  | ListOffsets | 2 | 0..1 | v7 |
  | Metadata | 3 | 0..3 | v9 |
  | OffsetCommit | 8 | 0..3 | v6 |
  | OffsetFetch | 9 | 0..1 | v6 |
  | FindCoordinator | 10 | 0..1 | v4 |
  | JoinGroup | 11 | 0..2 | v5 |
  | Heartbeat | 12 | 0..1 | v4 |
  | LeaveGroup | 13 | 0..1 | v2 |
  | SyncGroup | 14 | 0..1 | v3 |
  | SaslHandshake | 17 | 0..0 | v1 |
  | SaslAuthenticate | 36 | 0..1 | v2 |
  | ApiVersions | 18 | 0..2 | v3 |
  | SaslHandshake | 17 | 0..0 | v1 |
  | SaslAuthenticate | 36 | 0..1 | v1 |

  Everything outside the matrix — transactions, compaction, ACLs, groups,
  compact/flexible encodings, unknown api_keys — gets the crash-only face:
  typed log + connection killed, socket closed. Named falsifier: a raw-TCP
  probe sending Produce (api 0) v9 (first flexible version) must be
  disconnected, never answered with a parse guess.

  SASL face (SaslHandshake 17 / SaslAuthenticate 36): an UNADVERTISED
  mechanism on SaslHandshake answers error 33 (UNSUPPORTED_SASL_MECHANISM)
  followed by a connection kill — never a parse guess of an unconfigured
  mechanism. Under `sasl_required: true`, any non-SASL api_key before a
  successful SaslAuthenticate is killed typed ({:sasl_required, key}),
  never served. (Falsifier corpus: scripts/az1/kafka_sasl_negative_probe.py.)
  """

  import Bitwise

  @typedoc "Kafka error codes this face emits (protocol guide §2, Error Codes)."
  @type error :: :none | :corrupt_message | :unknown_topic_or_partition | :policy_violation

  @doc "api_key numbers per the protocol guide."
  @spec api_keys() :: %{
          required(:produce) => 0,
          required(:fetch) => 1,
          required(:list_offsets) => 2,
          required(:metadata) => 3,
          required(:offset_commit) => 8,
          required(:offset_fetch) => 9,
          required(:find_coordinator) => 10,
          required(:join_group) => 11,
          required(:heartbeat) => 12,
          required(:leave_group) => 13,
          required(:sync_group) => 14
        }
  def api_keys do
    %{
      produce: 0,
      fetch: 1,
      list_offsets: 2,
      metadata: 3,
      # KD-COVERS: KD-190 — group-family keys, verified against the vendored
      # client's own protocol module (tmp/kafkalib/kafka/protocol/commit.py:
      # OffsetCommit=8 OffsetFetch=9 FindCoordinator=10; group.py:
      # JoinGroup=11 Heartbeat=12 LeaveGroup=13 SyncGroup=14).
      offset_commit: 8,
      offset_fetch: 9,
      find_coordinator: 10,
      join_group: 11,
      heartbeat: 12,
      leave_group: 13,
      sync_group: 14,
      # KD-COVERS: KD-191 — SASL face (SaslHandshake=17, SaslAuthenticate=36
      # per the Kafka protocol guide §4.2/4.3; the vendored kafka-python-ng
      # protocol module carries the same numbers).
      sasl_handshake: 17,
      sasl_authenticate: 36,
      api_versions: 18
    }
  end

  @doc "Advertised {min, max} per api_key — projected from kafka-wire-pack ontology via WireProjection (single source of truth; pack gates 010-090 govern the matrix)."
  @spec version_matrix() :: %{non_neg_integer() => {non_neg_integer(), non_neg_integer()}}
  def version_matrix do
    # KD-COVERS: KD-190, KD-206, KD-208 — served version matrix projected from
    # the pack ontology (see lib/smalt/messaging/kafka/wire_projection.ex header).
    # Adapter preserves the exact %{api_key => {min, max}} shape the wire face
    # has always served (pinned by test/internal/kafka_sasl_court_test.exs:
    # [17] == {0, 0}, [36] == {0, 1}).
    Map.new(Smalt.Messaging.Kafka.WireProjection.version_matrix_rows(), fn row ->
      {row.key, {row.min, row.max}}
    end)
  end

  @doc "Kafka error codes used by this face."
  @spec error_code(atom()) :: non_neg_integer()
  def error_code(:none), do: 0
  def error_code(:corrupt_message), do: 2
  def error_code(:unknown_topic_or_partition), do: 3
  def error_code(:policy_violation), do: 44
  # KD-COVERS: KD-191 — SASL error codes (protocol guide §2 Error Codes:
  # 33 UNSUPPORTED_SASL_MECHANISM, 34 ILLEGAL_SASL_STATE,
  # 58 SASL_AUTHENTICATION_FAILED).
  def error_code(:unsupported_sasl_mechanism), do: 33
  def error_code(:illegal_sasl_state), do: 34
  def error_code(:sasl_authentication_failed), do: 58

  @doc """
  CRC32C (Castagnoli, poly 0x1EDC6F41 reflected = 0x82F63B78) — the Kafka
  RecordBatch magic-2 CRC, computed over the batch bytes from the
  `attributes` field to the end of the batch. Table-driven, no NIF.
  """
  @spec crc32c(binary()) :: non_neg_integer()
  def crc32c(data) when is_binary(data) do
    bxor(crc32c_loop(data, crc32c_table(), 0xFFFF_FFFF), 0xFFFF_FFFF)
  end

  defp crc32c_loop(<<>>, _table, crc), do: crc

  defp crc32c_loop(<<b, rest::binary>>, table, crc) do
    crc32c_loop(rest, table, bxor(band(crc >>> 8, 0x00FF_FFFF), elem(table, band(bxor(crc, b), 0xFF))))
  end

  defp crc32c_table do
    :persistent_term.get({__MODULE__, :crc32c_table}, nil) || build_crc32c_table()
  end

  defp build_crc32c_table do
    poly = 0x82F6_3B78

    table =
      for i <- 0..255 do
        Enum.reduce(1..8, i, fn _, acc ->
          if band(acc, 1) == 1, do: bxor(acc >>> 1, poly), else: acc >>> 1
        end)
      end

    table = List.to_tuple(table)
    :persistent_term.put({__MODULE__, :crc32c_table}, table)
    table
  end
end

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
