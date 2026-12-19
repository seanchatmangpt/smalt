defmodule Smalt.Amqp.SasVerifier do
  @moduledoc """
  CBS put-token SharedAccessSignature verification for the Service Bus
  emulator dialect.

  Parses and verifies `SharedAccessSignature sr=..&sig=..&se=..&skn=..` tokens
  with exactly the four unique fields, constant-time HMAC-SHA256 signature
  compare, audience-scope validation and an expiry window of at most
  86_400 seconds.

  Returns `{:ok, claims}` or `{:error, {status_code, description}}`.
  """

  require Logger

  @max_token_bytes 8_192
  @max_audience_chars 1_024
  @max_token_lifetime 86_400
  @min_key_bytes 32
  @required_skn "RootManageSharedAccessKey"
  @default_endpoint "sb://127.0.0.1:5672"

  defmodule Audience do
    @moduledoc false
    defstruct [:scheme, :host, :port]

    @type t :: %__MODULE__{
            scheme: String.t() | nil,
            host: String.t() | nil,
            port: :inet.port_number() | nil
          }
  end

  @type audience_config :: Audience.t() | String.t()

  @type claims :: %{
          required(:sr) => String.t(),
          required(:sig) => String.t(),
          required(:se) => integer(),
          required(:skn) => String.t(),
          required(:audience) => String.t()
        }

  @doc """
  Verifies `token` against the configured endpoint (see `endpoint/0`) and
  shared key (see `shared_key/0`).
  """
  @spec verify(String.t()) :: {:ok, claims()} | {:error, {integer(), String.t()}}
  def verify(token), do: verify(token, endpoint(), System.system_time(:second))

  @spec verify(String.t(), audience_config(), integer()) ::
          {:ok, claims()} | {:error, {integer(), String.t()}}
  def verify(token, audience_config, now \\ System.system_time(:second))

  def verify(token, audience_config, now) when is_binary(token) do
    with :ok <- check_token_size(token),
         {:ok, fields} <- parse_fields(token),
         :ok <- check_skn(fields.skn, fields.sr),
         {:ok, se} <- parse_se(fields.se),
         :ok <- check_expiry(se, now),
         :ok <- check_audience_config(audience_config),
         {:ok, sr} <- check_audience(fields.sr, audience_config),
         :ok <- check_key_size(),
         # string-to-sign uses the URL-ENCODED sr, per the SAS spec (wire-lane
         # fix: signing the decoded sr broke every real-SDK token)
         :ok <- check_signature(URI.decode(fields.sig), fields.sr, se, fields.skn) do
      {:ok, %{sr: sr, sig: fields.sig, se: se, skn: fields.skn, audience: sr, rights: rights_for_skn(fields.skn)}}
    end
  end

  def verify(_token, _audience_config, _now), do: {:error, {400, "UNSUPPORTED_CBS_REQUEST"}}

  # -- parsing ---------------------------------------------------------------

  defp check_token_size(token) do
    if byte_size(token) <= @max_token_bytes, do: :ok, else: {:error, {400, "INVALID_LOCAL_SAS"}}
  end

  # Token body must be exactly the four unique fields sr/sig/se/skn with no
  # extra, duplicate, or malformed entries. Values are URL-decoded on use.
  defp parse_fields(token) do
    case String.split(token, " ", parts: 2) do
      ["SharedAccessSignature", body] ->
        fields =
          body
          |> String.split("&")
          |> Enum.reduce_while(%{}, fn pair, acc ->
            case String.split(pair, "=", parts: 2) do
              [k, v] when k in ["sr", "sig", "se", "skn"] ->
                key = String.to_existing_atom(k)

                if Map.has_key?(acc, key) do
                  {:halt, :duplicate}
                else
                  {:cont, Map.put(acc, key, v)}
                end

              _ ->
                {:halt, :malformed}
            end
          end)

        case fields do
          %{sr: sr, sig: sig, se: se, skn: skn} -> {:ok, %{sr: sr, sig: sig, se: se, skn: skn}}
          _ -> {:error, {400, "INVALID_LOCAL_SAS"}}
        end

      _ ->
        {:error, {400, "INVALID_LOCAL_SAS"}}
    end
  end

  defp check_skn(skn, sr) do
    # Namespace key by name, or a queue authorization-rule key
    # (Smalt.Amqp.SbAuthRules — w6am). Unknown skn is still 401.
    if skn == @required_skn or rule_skn?(skn, sr),
      do: :ok,
      else: {:error, {401, "INVALID_LOCAL_SAS"}}
  end

  # w6am: rule-derived keys verify with the rule's rights (nil rights on the
  # namespace path keeps the legacy full-access semantics).
  defp rights_for_skn(@required_skn), do: nil

  defp rights_for_skn(skn) do
    case Smalt.Amqp.SbAuthRules.rights_for_skn(skn) do
      {:ok, rights} -> rights
      :error -> nil
    end
  end

  defp parse_se(se) do
    case Integer.parse(se) do
      {int, ""} when int >= 0 -> {:ok, int}
      _ -> {:error, {400, "INVALID_LOCAL_SAS"}}
    end
  end

  # -- expiry -----------------------------------------------------------------

  # se must be strictly in the future and at most 24h out.
  defp check_expiry(se, now) when se > now and se - now <= @max_token_lifetime, do: :ok
  defp check_expiry(_se, _now), do: {:error, {401, "INVALID_LOCAL_SAS"}}

  # -- audience ---------------------------------------------------------------

  # The configured endpoint/audience itself must be well-formed before it can
  # be used to validate a token audience.
  defp check_audience_config(%Audience{scheme: s, host: h})
       when is_binary(s) and is_binary(h),
       do: :ok

  defp check_audience_config(config) when is_binary(config) do
    case parse_endpoint(config) do
      {:ok, _} -> :ok
      :error -> {:error, {400, "INVALID_LOCAL_AUDIENCE"}}
    end
  end

  defp check_audience_config(_), do: {:error, {400, "INVALID_LOCAL_AUDIENCE"}}

  defp parse_endpoint(config) when is_binary(config) do
    case URI.new(config) do
      {:ok, %URI{scheme: cs, host: ch}} when is_binary(cs) and is_binary(ch) ->
        {:ok, {cs, ch, URI.default_port(cs)}}

      _ ->
        :error
    end
  end

  defp check_audience(raw_sr, audience_config) do
    sr = URI.decode(raw_sr)

    if sr != "" and String.length(sr) <= @max_audience_chars do
      case URI.new(sr) do
        {:ok,
         %URI{scheme: scheme, userinfo: nil, query: nil, fragment: nil, host: host, port: port}}
        when is_binary(scheme) and is_binary(host) ->
          if audience_matches?(scheme, host, port, audience_config) do
            {:ok, sr}
          else
            {:error, {401, "INVALID_LOCAL_SAS"}}
          end

        _ ->
          {:error, {401, "INVALID_LOCAL_SAS"}}
      end
    else
      {:error, {401, "INVALID_LOCAL_SAS"}}
    end
  end

  # KD-COVERS: KD-172
  # An `sb:`-scheme audience is the Service Bus resource form. SDKs mint it
  # from the connection-string namespace, so the audience host must match the
  # configured endpoint's host (case-insensitive). A loopback endpoint
  # (127.0.0.1/localhost/::1) additionally accepts any loopback audience host,
  # preserving the loopback-only posture without re-opening the foreign-host
  # hole. Foreign `sb://<other-host>` is 401 (INVALID_LOCAL_SAS via
  # check_audience/2).
  defp audience_matches?("sb", host, _port, config) do
    endpoint_host = endpoint_host(config)
    host_eq?(host, endpoint_host) or (loopback_host?(host) and loopback_host?(endpoint_host))
  end

  defp audience_matches?(scheme, host, port, %Audience{scheme: cs, host: ch, port: cp}) do
    scheme == scheme_norm(cs) and String.downcase(host) == String.downcase(ch || "") and
      port_matches?(port, cp)
  end

  defp audience_matches?(scheme, host, port, config) when is_binary(config) do
    case parse_endpoint(config) do
      {:ok, {cs, ch, cp}} ->
        scheme == scheme_norm(cs) and String.downcase(host) == String.downcase(ch) and
          port_matches?(port, cp)

      :error ->
        false
    end
  end

  defp audience_matches?(_scheme, _host, _port, _config), do: false

  defp endpoint_host(%Audience{host: host}), do: host
  defp endpoint_host(config) when is_binary(config) do
    case parse_endpoint(config) do
      {:ok, {_cs, ch, _cp}} -> ch
      :error -> nil
    end
  end
  defp endpoint_host(_), do: nil

  defp host_eq?(nil, _), do: false
  defp host_eq?(_, nil), do: false
  defp host_eq?(a, b), do: String.downcase(a) == String.downcase(b)

  # BK-AMPSKEP F1 repair: the previous `String.starts_with?(h, "127.")`
  # prefix-match accepted attacker-resolvable domains like `127.evil.example`.
  # Loopback IPv4 is now an IP-literal check via :inet.parse_address — only
  # dotted-quad literals in 127/8 parse as {127,_,_,_}; hostnames with a "127."
  # prefix refuse typed 401. localhost/[::1]/::1 stay exact (case-insensitive).
  defp loopback_host?(host) when is_binary(host) do
    h = String.downcase(host)
    h == "localhost" or h == "::1" or h == "[::1]" or loopback_ipv4?(h)
  end

  defp loopback_host?(_), do: false

  defp loopback_ipv4?(h) do
    case :inet.parse_address(String.to_charlist(h)) do
      {:ok, {127, _, _, _}} -> true
      _ -> false
    end
  end

  defp scheme_norm(nil), do: nil
  defp scheme_norm(scheme), do: scheme

  defp port_matches?(_port, nil), do: true
  defp port_matches?(port, port), do: true
  defp port_matches?(_, _), do: false

  # -- key + signature ---------------------------------------------------------

  defp check_key_size do
    key = shared_key()

    if is_binary(key) and byte_size(key) >= @min_key_bytes do
      :ok
    else
      {:error, {500, "INVALID_LOCAL_SAS"}}
    end
  end

  @doc """
  The Service Bus endpoint used to validate token audiences:
  `Application.get_env(:smalt, :sb_endpoint)`, defaulting to
  `"sb://127.0.0.1:5672"`. Set `:sb_endpoint` to the `sb://`/`amqps://`
  endpoint your clients mint SAS tokens for.
  """
  @spec endpoint() :: String.t()
  def endpoint, do: Application.get_env(:smalt, :sb_endpoint, @default_endpoint)

  @doc """
  The shared key used for HMAC verification: `Application.get_env(:smalt, :sb_shared_key)`
  when set to a binary of at least 32 bytes; otherwise the deterministic dev
  key `base64(sha256(short_hostname <> "smalt-dev-sb"))` (44 bytes, identical to
  `scripts/dev_env.sh` / `scripts/substrate.sh`), cached in `:persistent_term`.
  A configured key below the #{@min_key_bytes}-byte floor is refused at boot by
  `validate_boot_key!/0` — it is never silently replaced here.
  """
  @spec shared_key() :: String.t()
  def shared_key do
    case Application.get_env(:smalt, :sb_shared_key) do
      key when is_binary(key) and byte_size(key) >= @min_key_bytes ->
        key

      _ ->
        case :persistent_term.get({__MODULE__, :dev_key}, nil) do
          nil -> generate_dev_key()
          key -> key
        end
    end
  end

  @doc """
  Boot guard: refuse a configured `:sb_shared_key` below the #{@min_key_bytes}-byte
  floor with a typed error (raised, so boot fails loudly instead of clients
  hitting 401 INVALID_LOCAL_SAS against an unverifiable key). `nil` and
  >=#{@min_key_bytes}-byte keys pass.
  """
  @spec validate_boot_key!() :: :ok
  def validate_boot_key! do
    case Application.get_env(:smalt, :sb_shared_key) do
      key when is_binary(key) and byte_size(key) >= @min_key_bytes -> :ok
      nil -> :ok
      other -> raise ArgumentError, message: "invalid :sb_shared_key (#{inspect(other)}): must be nil or at least #{@min_key_bytes} bytes"
    end
  end

  # Deterministic dev key: same derivation shape as scripts/dev_env.sh —
  # base64(sha256(short_hostname <> "smalt-dev-sb")), 44 chars >= @min_key_bytes.
  # Determinism is the fix for M4: a boot without an explicit :sb_shared_key
  # now yields the same key dev clients derive, so CBS SAS signing works
  # against a plain dev boot instead of 401 INVALID_LOCAL_SAS.
  # KD-S5/KD-W01: the host is normalized to its short form (domain stripped
  # at the first ".") on BOTH sides — this module and the shell scripts — so
  # `hostname` vs `hostname -s` variance (e.g. "Mac.lan" vs "Mac") can no
  # longer split producer and verifier onto different keys.
  defp generate_dev_key do
    key = dev_shared_key()
    :persistent_term.put({__MODULE__, :dev_key}, key)
    key
  end

  @doc """
  The canonical per-host dev key: `base64(sha256(short_hostname <>
  "smalt-dev-sb"))` — the single derivation consumed by the SAS verifier
  fallback (`shared_key/0`) and pinned by test/integration/dev_shared_key_
  derivation_test.exs. The host is normalized to its short form (text before
  the first "."), matching `hostname -s`, so FQDN vs short-hostname variance
  cannot desynchronize producer and verifier.
  """
  @spec dev_shared_key() :: String.t()
  def dev_shared_key do
    {:ok, hostname} = :inet.gethostname()
    host = normalize_host(to_string(hostname))
    Base.encode64(:crypto.hash(:sha256, host <> "smalt-dev-sb"))
  end

  # Normalize the local hostname to its short form: everything before the
  # first "." ("Mac.lan" -> "Mac"). A bare short hostname is returned as-is.
  defp normalize_host(host) when is_binary(host) do
    case String.split(host, ".", parts: 2) do
      [short | _] -> short
    end
  end

  # sig = Base64(HMAC-SHA256(key, "#{sr}\n#{se}")), compared constant-time.
  # w6am: non-namespace skn verifies against the rule's primary then secondary
  # key (SbAuthRules.lookup_by_name), each compared constant-time.
  defp check_signature(sig, sr, se, @required_skn) do
    case Base.decode64(sig, ignore: :whitespace) do
      {:ok, provided} ->
        expected = :crypto.mac(:hmac, :sha256, shared_key(), "#{sr}\n#{se}")

        if Plug.Crypto.secure_compare(provided, expected) do
          :ok
        else
          {:error, {401, "INVALID_LOCAL_SAS"}}
        end

      :error ->
        {:error, {401, "INVALID_LOCAL_SAS"}}
    end
  end

  defp check_signature(sig, sr, se, skn) do
    case Base.decode64(sig, ignore: :whitespace) do
      {:ok, provided} ->
        verify_rule_signature(provided, sr, se, skn)

      :error ->
        {:error, {401, "INVALID_LOCAL_SAS"}}
    end
  end

  defp verify_rule_signature(provided, sr, se, skn) do
    rules =
      try do
        Smalt.Amqp.SbAuthRules.rules_for_skn(skn)
      rescue
        e in ArgumentError ->
          if :ets.whereis(:smalt_sb_auth_rules) == :undefined do
            Logger.warning(
              "sas_verifier verify_rule_signature: SbAuthRules table uninitialized " <>
                "(skn=#{inspect(skn)}, sr=#{inspect(sr)}, exception=#{inspect(e.__struct__)})"
            )

            []
          else
            reraise e, __STACKTRACE__
          end
      end

    candidate_keys =
      Enum.flat_map(rules, fn rule -> [rule.primary_key, rule.secondary_key] end)

    if candidate_keys != [] do
      expected_sigs =
        Enum.map(candidate_keys, fn key -> :crypto.mac(:hmac, :sha256, key, "#{sr}\n#{se}") end)

      if Enum.any?(expected_sigs, fn expected -> Plug.Crypto.secure_compare(provided, expected) end) do
        :ok
      else
        {:error, {401, "INVALID_LOCAL_SAS"}}
      end
    else
      {:error, {401, "INVALID_LOCAL_SAS"}}
    end
  end

  defp rule_skn?(skn, sr) do
    try do
      Smalt.Amqp.SbAuthRules.skn_exists?(skn)
    rescue
      e in ArgumentError ->
        if :ets.whereis(:smalt_sb_auth_rules) == :undefined do
          Logger.warning(
            "sas_verifier rule_skn?: SbAuthRules table uninitialized " <>
              "(skn=#{inspect(skn)}, sr=#{inspect(sr)}, exception=#{inspect(e.__struct__)})"
          )

          false
        else
          reraise e, __STACKTRACE__
        end
    end
  end
end

defmodule Smalt.Amqp.SbAuthRules do
  @moduledoc """
  Service Bus queue-level authorization rules with SAS keys (real Azure
  parity: /queues/{q}/authorizationRules).

  A rule binds {queue, rule_name} to a rights set (Manage >= Send/Listen)
  plus server-minted primary/secondary SAS keys. The broker's CBS SAS
  verifier (Smalt.Amqp.SasVerifier) consults this module when a token's
  skn is not the namespace RootManageSharedAccessKey: a token signed with
  a rule key verifies with that rule's rights, which ride the CBS claim,
  and right_authorizes?/2 gates per direction (Manage implies Send+Listen).

  Rule keys sign/verify with the same scheme as the namespace key:
  sig = Base64(HMAC-SHA256(key, "sr\nse")) over the URL-encoded sr.
  """

  @table :smalt_sb_auth_rules
  @rights [:manage, :send, :listen]
  @max_rules_per_queue 16
  @max_name_bytes 128
  @max_queue_bytes 260

  defstruct [:queue, :name, :rights, :primary_key, :secondary_key, :created_at]

  @type right :: :manage | :send | :listen

  @type t :: %__MODULE__{
          queue: String.t(),
          name: String.t(),
          rights: [right(), ...],
          primary_key: String.t(),
          secondary_key: String.t(),
          created_at: integer()
        }

  # -- client API -------------------------------------------------------------

  @doc """
  PUT a rule: creates or replaces {queue, name} with FRESH key material
  (PUT = replace in real SB; keys rotate on every PUT).
  """
  @spec put_rule(String.t(), String.t(), [right(), ...]) ::
          {:ok, t()} | {:error, term()}
  def put_rule(queue, name, rights) when is_binary(queue) and is_binary(name) do
    ensure_table()

    with :ok <- check_name(name),
         :ok <- check_queue(queue),
         {:ok, rights} <- validate_rights(rights),
         :ok <- rule_capacity(queue) do
      rule = %__MODULE__{
        queue: queue,
        name: name,
        rights: rights,
        primary_key: mint_key(),
        secondary_key: mint_key(),
        created_at: System.system_time(:second)
      }

      true = :ets.insert(@table, {{queue, name}, rule})
      {:ok, rule}
    end
  end

  @doc "GET one rule. {:error, :not_found} when absent."
  @spec get_rule(String.t(), String.t()) :: {:ok, t()} | {:error, :not_found}
  def get_rule(queue, name) do
    ensure_table()

    case :ets.lookup(@table, {queue, name}) do
      [{_key, rule}] -> {:ok, rule}
      [] -> {:error, :not_found}
    end
  end

  @doc "LIST rules for a queue, name-ordered."
  @spec list_rules(String.t()) :: [t()]
  def list_rules(queue) do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.filter(fn {{q, _n}, _r} -> q == queue end)
    |> Enum.sort_by(fn {_k, r} -> r.name end)
    |> Enum.map(fn {_k, r} -> r end)
  end

  @doc """
  DELETE a rule. The last remaining rule on a queue is refused
  ({:error, :last_rule} - real SB requires at least one rule per entity).
  """
  @spec delete_rule(String.t(), String.t()) :: :ok | {:error, :not_found} | {:error, :last_rule}
  def delete_rule(queue, name) do
    with {:ok, _rule} <- get_rule(queue, name) do
      if length(list_rules(queue)) <= 1 do
        {:error, :last_rule}
      else
        :ets.delete(@table, {queue, name})
        :ok
      end
    end
  end

  @doc """
  POST regenerateKeys: fresh material for "primaryKey" (default) or
  "secondaryKey"; the other key is untouched.
  """
  @spec regenerate_keys(String.t(), String.t(), String.t() | nil) ::
          {:ok, t()} | {:error, :not_found} | {:error, {:bad_key_type, term()}}
  def regenerate_keys(queue, name, key_type \\ "primaryKey") do
    with {:ok, rule} <- get_rule(queue, name),
         {:ok, which} <- parse_key_type(key_type) do
      fresh = mint_key()
      updated = Map.put(rule, which, fresh)
      true = :ets.insert(@table, {{queue, name}, updated})
      {:ok, updated}
    end
  end

  # -- verification hook (called by SasVerifier for non-namespace skn) --------

  @doc """
  Look up a rule by skn (any queue) whose primary OR secondary key equals
  key_material (constant-time compare). Returns
  {:ok, rule, :primary | :secondary} or {:error, :unknown_skn}.
  """
  @spec lookup_by_name(String.t(), String.t()) ::
          {:ok, t(), :primary | :secondary} | {:error, :unknown_skn}
  def lookup_by_name(skn, key_material) when is_binary(skn) and is_binary(key_material) do
    ensure_table()

    rules =
      @table
      |> :ets.tab2list()
      |> Enum.filter(fn {{_q, n}, %__MODULE__{}} -> n == skn end)

    Enum.find_value(rules, {:error, :unknown_skn}, fn {_k, r} ->
      if key_matches?(r, key_material), do: {:ok, r, which_key(r, key_material)}
    end)
  end

  def lookup_by_name(_skn, _key_material), do: {:error, :unknown_skn}

  @doc """
  Rights check. nil rights = namespace key = full access (legacy path).
  Manage implies Send and Listen.
  """
  @spec right_authorizes?([right()] | nil, :send | :listen | :manage) :: boolean()
  def right_authorizes?(nil, _action), do: true

  def right_authorizes?(rights, :manage) when is_list(rights) do
    :manage in rights
  end

  def right_authorizes?(rights, :send) when is_list(rights) do
    :send in rights or :manage in rights
  end

  def right_authorizes?(rights, :listen) when is_list(rights) do
    :listen in rights or :manage in rights
  end

  def right_authorizes?(_rights, _action), do: false

  # -- key material -----------------------------------------------------------

  # 32 random bytes -> 44-char base64 (the real SB key shape).
  defp mint_key do
    Base.encode64(:crypto.strong_rand_bytes(32))
  end

  defp key_matches?(rule, key_material) do
    secure_compare?(rule.primary_key, key_material) or
      secure_compare?(rule.secondary_key, key_material)
  end

  defp which_key(rule, key_material) do
    if secure_compare?(rule.primary_key, key_material), do: :primary, else: :secondary
  end

  defp secure_compare?(a, b) when is_binary(a) and is_binary(b) and byte_size(a) == byte_size(b) do
    Plug.Crypto.secure_compare(a, b)
  end

  defp secure_compare?(_, _), do: false

  defp parse_key_type("primaryKey"), do: {:ok, :primary_key}
  defp parse_key_type("secondaryKey"), do: {:ok, :secondary_key}
  defp parse_key_type(other), do: {:error, {:bad_key_type, other}}

  # -- validation -------------------------------------------------------------

  defp check_name(name) do
    if is_binary(name) and name != "" and byte_size(name) <= @max_name_bytes,
      do: :ok,
      else: {:error, :bad_name}
  end

  defp check_queue(queue) do
    if is_binary(queue) and queue != "" and byte_size(queue) <= @max_queue_bytes,
      do: :ok,
      else: {:error, :bad_queue}
  end

  defp validate_rights(rights) when rights in [nil, []], do: {:error, :rights_required}

  defp validate_rights(rights) when is_list(rights) do
    uniq = Enum.uniq(rights)

    cond do
      rights != uniq ->
        {:error, :duplicate_rights}

      not Enum.all?(rights, &(&1 in @rights)) ->
        {:error, {:bad_rights, rights -- @rights}}

      true ->
        {:ok, uniq}
    end
  end

  defp validate_rights(_), do: {:error, :bad_rights}

  defp rule_capacity(queue) do
    if length(list_rules(queue)) >= @max_rules_per_queue do
      {:error, :rule_capacity}
    else
      :ok
    end
  end

  # -- table (shadow-table law: heir'd to init so request processes can die) --

  defp ensure_table do
    if :ets.info(@table) == :undefined do
      :ets.new(@table, [
        :set,
        :named_table,
        :public,
        {:heir, Process.whereis(:init), []},
        keypos: 1,
        read_concurrency: true
      ])
    end

    :ok
  end

  # -- SasVerifier hooks (w6am) ------------------------------------------------

  @doc false
  def rights_for_skn(skn) when is_binary(skn) do
    ensure_table()

    rights =
      @table
      |> :ets.tab2list()
      |> Enum.filter(fn {{_q, n}, _r} -> n == skn end)
      |> Enum.flat_map(fn {_k, r} -> r.rights end)
      |> Enum.uniq()

    case rights do
      [] -> :error
      rights -> {:ok, rights}
    end
  end

  def rights_for_skn(_), do: :error

  @doc false
  def rules_for_skn(skn) when is_binary(skn) do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.filter(fn {{_q, n}, _r} -> n == skn end)
    |> Enum.map(fn {_k, r} -> r end)
  end

  def rules_for_skn(_), do: []

  @doc false
  def skn_exists?(skn) when is_binary(skn) do
    ensure_table()
    rules_for_skn(skn) != []
  end

  def skn_exists?(_), do: false
end

defmodule Smalt.Amqp.CbsRouter do
  # Per-connection (per owner_ref) claim ceiling (F2 finding: a single total
  # cap let one connection's exhausted table block every NEW connection's
  # put-token — fail-closed DoS surface).
  @max_claims 128
  # Global ceiling across all connections: reaps dead-owner/expired claims
  # before refusing typed, so total memory stays bounded without letting one
  # connection starve another.
  @max_total_claims 4096

  @moduledoc """
  `$cbs` entity router for the Service Bus emulator dialect.

  Handles `put-token` / `delete-token` requests shaped as

      %{
        operation: "put-token" | "delete-token",
        type: "servicebus.windows.net:sastoken",
        name: binary(),          # audience / scope
        expiration: integer(),   # epoch seconds (optional)
        token: binary()          # SharedAccessSignature string
      }

  Validated claims are cached per `{owner_ref, audience}` with expiry; each
  connection holds at most #{@max_claims} active claims (per-connection, not
  total — see F2), and the whole table holds at most #{@max_total_claims}.
  Over-capacity put-token requests get `{429, "CLAIM_CAPACITY"}` after expired
  and dead-owner claims are reaped. Expired claims are reaped by `gc/0`.

  Status tuples: `{200, "LOCAL_SIGNATURE_VERIFIED_NOT_AZURE_AUTHORITY"}`,
  `{400, "UNSUPPORTED_CBS_REQUEST"}` | `{400, "INVALID_CBS_BODY"}`,
  `{401, "INVALID_LOCAL_SAS"}`, `{429, "CLAIM_CAPACITY"}`.
  """

  use GenServer

  alias Smalt.Amqp.SasVerifier

  defstruct [:table, :audience_config]
  @cbs_type "servicebus.windows.net:sastoken"

  @type request :: %{
          required(:operation) => binary(),
          optional(:type) => binary(),
          optional(:name) => term(),
          optional(:expiration) => term(),
          optional(:token) => term()
        }

  # -- client API ---------------------------------------------------------------

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Verifies and caches a put-token request."
  @spec put_token(GenServer.server(), request(), term()) ::
          {:ok, {200, binary()}} | {:error, {integer(), binary()}}
  def put_token(server, request, owner_ref \\ self()),
    do: GenServer.call(server, {:put_token, request, owner_ref})

  @doc "Deletes the cached claim for `{owner_ref, name}` (idempotent)."
  @spec delete_token(GenServer.server(), request(), term()) ::
          {:ok, {200, binary()}} | {:error, {integer(), binary()}}
  def delete_token(server, request, owner_ref \\ self()),
    do: GenServer.call(server, {:delete_token, request, owner_ref})

  @doc "Whether a live (unexpired) cached claim exists for `{owner_ref, audience}`."
  @spec authorized?(GenServer.server(), term(), term()) :: boolean()
  def authorized?(server \\ __MODULE__, owner_ref, audience) do
    GenServer.call(server, {:authorized?, owner_ref, audience})
  end

  # w6am: rights-aware gate. Legacy claims (namespace key, no rights) keep
  # full access; rule-key claims carry the rule's rights.
  @doc "Whether a live claim exists for `{owner_ref, audience}` AND its rights authorize `action` (:send | :listen | :manage)."
  @spec authorized_action?(GenServer.server(), term(), term(), :send | :listen | :manage) :: boolean()
  def authorized_action?(server \\ __MODULE__, owner_ref, audience, action) do
    GenServer.call(server, {:authorized_action?, owner_ref, audience, action})
  end

  @doc "Reaps expired claims. Returns the number removed."
  @spec gc(GenServer.server()) :: non_neg_integer()
  def gc(server \\ __MODULE__), do: GenServer.call(server, :gc)

  # -- server --------------------------------------------------------------------

  @impl true
  def init(opts) do
    Process.set_label(%{service: :amqp, role: :cbs_router})
    table =
      case opts[:table] do
        nil ->
          try do
            :ets.new(:smalt_cbs_claims, [
              :set,
              :private,
              {:heir, Process.whereis(:init) || self(), []},
              keypos: 1
            ])
          rescue
            ArgumentError ->
              case :ets.whereis(:smalt_cbs_claims) do
                :undefined ->
                  :ets.new(:smalt_cbs_claims, [
                    :set,
                    :private,
                    {:heir, self(), []},
                    keypos: 1
                  ])

                tid ->
                  tid
              end
          end

        t ->
          t
      end

    {:ok, %__MODULE__{table: table, audience_config: opts[:audience_config]}}
  end

  @impl true
  def handle_call({:put_token, request, owner_ref}, _from, state) do
    {reply, state} = do_put(request, owner_ref, state)
    {:reply, reply, state}
  end

  def handle_call({:delete_token, request, owner_ref}, _from, state) do
    {reply, state} = do_delete(request, owner_ref, state)
    {:reply, reply, state}
  end

  def handle_call({:authorized?, owner_ref, audience}, _from, state) do
    {:reply, live_claim?(state.table, {owner_ref, audience}), state}
  end

  # w6am: rights-aware lookup — nil rights (namespace key) = full access;
  # rule-key claims gate per direction via SbAuthRules.right_authorizes?/2.
  def handle_call({:authorized_action?, owner_ref, audience, action}, _from, state) do
    found =
      case :ets.lookup(state.table, {owner_ref, audience}) do
        [{{_owner, _aud}, %{expires: expires} = claim}] ->
          expires > System.system_time(:second) and
            Smalt.Amqp.SbAuthRules.right_authorizes?(Map.get(claim, :rights), action)

        _ ->
          false
      end

    {:reply, found, state}
  end

  def handle_call(:gc, _from, state) do
    {:reply, gc_claims(state.table, System.system_time(:second)), state}
  end

  defp live_claim?(table, key) do
    case :ets.lookup(table, key) do
      [{{_owner, _aud}, %{expires: expires}}] -> expires > System.system_time(:second)
      _ -> false
    end
  end

  defp gc_claims(table, now) do
    expired =
      table
      |> :ets.tab2list()
      |> Enum.filter(fn {{_, _}, %{expires: expires}} -> expires <= now end)

    Enum.each(expired, fn {key, _} -> :ets.delete(table, key) end)
    length(expired)
  end

  # Claims owned by dead connections are unreachable by delete-token (the
  # owner pid is gone); drop them during global-cap pressure.
  defp reap_dead_owners(table) do
    dead =
      table
      |> :ets.tab2list()
      |> Enum.map(fn {{owner, _}, _} -> owner end)
      |> Enum.uniq()
      |> Enum.filter(fn owner -> is_pid(owner) and not Process.alive?(owner) end)

    Enum.each(
      table |> :ets.tab2list() |> Enum.filter(fn {{owner, _}, _} -> owner in dead end),
      fn {key, _} ->
        :ets.delete(table, key)
      end
    )

    length(dead)
  end

  # -- request handling -----------------------------------------------------------

  defp do_put(request, owner_ref, state)

  defp do_put(request, owner_ref, state) when is_map(request) do
    with :ok <- check_operation(request, "put-token"),
         :ok <- check_type(request),
         {:ok, name} <- fetch_name(request),
         {:ok, token} <- fetch_field(request, :token),
         {:ok, claims} <- verify_token(request, name, token, state) do
      if :ets.member(state.table, {owner_ref, claims.audience}) do
        # refresh in place — always fits the cap
        insert_claim(state, owner_ref, claims.audience, expires_for(request, claims), claims.rights)
      else
        owner_count =
          :ets.select_count(state.table, [{{{owner_ref, :_}, :_}, [], [true]}])

        total = :ets.info(state.table, :size)

        cond do
          owner_count >= @max_claims ->
            {{:error, {429, "CLAIM_CAPACITY"}}, state}

          total >= @max_total_claims ->
            # Reap expired/dead-owner claims; refuse typed only if still full.
            gc_claims(state.table, System.system_time(:second))
            reap_dead_owners(state.table)

            if :ets.info(state.table, :size) >= @max_total_claims,
              do: {{:error, {429, "CLAIM_CAPACITY"}}, state},
              else: insert_claim(state, owner_ref, claims.audience, expires_for(request, claims), claims.rights)

          true ->
            insert_claim(state, owner_ref, claims.audience, expires_for(request, claims), claims.rights)
        end
      end
    else
      {:error, {_code, _desc}} = error -> {error, state}
    end
  end

  defp do_put(_request, _owner_ref, state), do: {{:error, {400, "INVALID_CBS_BODY"}}, state}

  defp do_delete(request, owner_ref, state) when is_map(request) do
    with :ok <- check_operation(request, "delete-token"),
         :ok <- check_type(request),
         {:ok, name} <- fetch_name(request) do
      :ets.delete(state.table, {owner_ref, name})
      {{:ok, {200, "LOCAL_SIGNATURE_VERIFIED_NOT_AZURE_AUTHORITY"}}, state}
    else
      {:error, {_code, _desc}} = error -> {error, state}
    end
  end

  defp do_delete(_request, _owner_ref, state), do: {{:error, {400, "INVALID_CBS_BODY"}}, state}

  defp check_operation(request, expected) do
    if Map.get(request, :operation) == expected,
      do: :ok,
      else: {:error, {400, "UNSUPPORTED_CBS_REQUEST"}}
  end

  # pyamqp dialect (S-1, disclosed in s1-amqp-shims receipt): the Python
  # azure-servicebus CBS client sends `type: "jwt"` where rhea sends
  # "servicebus.windows.net:sastoken". Same put-token semantics; the token
  # body is verified identically by SasVerifier.
  @pyamqp_cbs_types ["jwt"]

  defp check_type(request) do
    if Map.get(request, :type) == @cbs_type or Map.get(request, :type) in @pyamqp_cbs_types,
      do: :ok,
      else: {:error, {400, "UNSUPPORTED_CBS_REQUEST"}}
  end

  defp fetch_name(request) do
    case Map.get(request, :name) do
      name when is_binary(name) and name != "" -> {:ok, name}
      _ -> {:error, {400, "INVALID_CBS_BODY"}}
    end
  end

  defp fetch_field(request, key) do
    case Map.get(request, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, {400, "INVALID_CBS_BODY"}}
    end
  end

  # Request expiration wins when present and integer; the token's own `se`
  # claim bounds the cache entry otherwise.
  defp expires_for(request, claims) do
    case Map.get(request, :expiration) do
      exp when is_integer(exp) -> min(exp, claims.se)
      _ -> claims.se
    end
  end

  # Explicit per-router audience config wins; otherwise the configured Service
  # Bus endpoint (`:smalt, :sb_endpoint`) scopes the token audience.
  defp audience_for(_name, state), do: state.audience_config || SasVerifier.endpoint()

  @cbs_jwt_audiences [
    "https://servicebus.azure.net",
    "https://servicebus.azure.net/",
    "https://eventhubs.azure.net",
    "https://eventhubs.azure.net/",
    "https://management.azure.com",
    "https://management.azure.com/"
  ]

  defp verify_token(%{type: "jwt"}, name, token, state) when is_binary(token) do
    if String.starts_with?(token, "SharedAccessSignature ") do
      SasVerifier.verify(token, audience_for(name, state))
    else
      case Smalt.Identity.EntraToken.verify(token, aud: @cbs_jwt_audiences) do
        {:ok, jwt_claims} ->
          exp =
            case jwt_claims["exp"] do
              e when is_integer(e) -> e
              _ -> System.system_time(:second) + 3600
            end

          {:ok, %{audience: name, se: exp, rights: nil}}

        {:error, _reason} ->
          {:error, {401, "UNAUTHORIZED"}}
      end
    end
  end

  defp verify_token(_request, name, token, state) do
    SasVerifier.verify(token, audience_for(name, state))
  end

  defp insert_claim(state, owner_ref, audience, expires, rights) do
    :ets.insert(state.table, {{owner_ref, audience}, %{expires: expires, rights: rights}})
    {{:ok, {200, "LOCAL_SIGNATURE_VERIFIED_NOT_AZURE_AUTHORITY"}}, state}
  end
end
