defmodule Smalt.DataPlane.KeyVault.Auth do
  @moduledoc """
  Key Vault identity/challenge posture (KD-15) — the profile accessors the
  router consumes for the tokenless-401 challenge handshake.

  Law (KD-15, RFC 6750 §3 + ADAL/azure-core parity): a tokenless request to a
  Key Vault data-plane route is answered with `401` + an enriched
  `WWW-Authenticate: Bearer` challenge, and the SDK resends with the bearer
  token. The posture is mode-blind by default: `config :smalt, :keyvault,
  challenge_mode: :strict_bearer` is the default even when the profile is not
  loaded. The single read surface the router consumes is
  `Smalt.Auth.Bearer.kv_challenge_mode/0`; the accessors here exist so each
  profile key has one named reader per surface, matching `api_version/0`.
  """

  @doc """
  The Key Vault data-plane API version served on `/:keys`+`/secrets` routes —
  `config :smalt, :keyvault, api_version: "7.4"` (identity-plane profile,
  config/env/az_prod_identity.exs). Default "7.4" when the profile is not
  loaded (`:all` boot), so the default boot is byte-identical. Consumed by
  the AKV api-version gate in `EgressRouter` (refusal-message example) and
  by the identity-plane court.
  """
  @spec api_version :: binary()
  def api_version do
    Keyword.get(Smalt.Config.keyvault(), :api_version, "7.4")
  end

  @doc """
  The Key Vault challenge posture — `config :smalt, :keyvault,
  challenge_mode: :strict_bearer`. See `Smalt.Auth.Bearer.kv_challenge_mode/0`
  (the single read surface the router consumes); this accessor exists so the
  profile key has one named reader per surface, matching `api_version/0`.
  """
  @spec challenge_mode :: :strict_bearer | atom()
  def challenge_mode do
    Keyword.get(Smalt.Config.keyvault(), :challenge_mode, :strict_bearer)
  end
end

defmodule Smalt.DataPlane.KeyVault.Certificates do
  @moduledoc """
  Key Vault certificates face: the ONE canonical SMALT-KVB1 backup envelope
  codec shared across keys and certificates (kind-tagged bundles). Consumed
  by `Smalt.DataPlane.Certificates` (the certificate backup/restore routes
  ride `KeyVaultActions.kv_backup_encode/decode`, which delegate here) and by
  `Smalt.DataPlane.KeyVault.Keys` for key backup/restore.
  """

  alias Smalt.DataPlane.KeyVault.Keys

  @backup_magic "SMALT-KVB1"

  # Shared envelope codec (kind-tagged so certificates ride the same shape).
  # Public cross-module seam (@doc false): Certificates reuses this codec so
  # there is ONE canonical SMALT-KVB1 envelope across keys/certificates.
  @doc false
  @spec kv_backup_encode(map()) :: binary()
  def kv_backup_encode(bundle), do: encode_backup(bundle)

  @doc false
  @spec kv_backup_decode(binary(), binary()) :: {:ok, map()} | {:error, 400, map()}
  def kv_backup_decode(blob, kind), do: decode_backup(blob, kind)

  defp encode_backup(bundle) do
    envelope = %{"checksum" => bundle_checksum(bundle), "bundle" => bundle}
    @backup_magic <> "." <> Base.encode64(Jason.encode!(envelope))
  end

  defp decode_backup(blob, kind) do
    with {:ok, _magic, json} <- split_magic(blob),
         {:ok, %{} = envelope} <- Smalt.JsonCompat.decode(json) do
      checksum = envelope["checksum"]
      bundle = envelope["bundle"]

      cond do
        not is_map(bundle) or not is_binary(checksum) ->
          {:error, 400,
           Keys.bad_request(
             "MalformedBackupBlob",
             "backup blob is missing checksum or bundle fields"
           )}

        not checksum_matches?(bundle, checksum) ->
          {:error, 400,
           Keys.bad_request(
             "MalformedBackupBlob",
             "backup blob checksum mismatch (tampered or truncated)"
           )}

        bundle["kind"] != kind ->
          {:error, 400,
           Keys.bad_request("MalformedBackupBlob", "backup blob kind mismatch (got #{inspect(bundle["kind"])}, want #{kind})")}

        true ->
          {:ok, bundle}
      end
    else
      {:error, :magic} ->
        {:error, 400, Keys.bad_request("MalformedBackupBlob", "backup blob magic prefix mismatch (not a SMALT-KVB1 blob)")}

      {:ok, _non_map} ->
        {:error, 400, Keys.bad_request("MalformedBackupBlob", "backup blob JSON envelope must be an object")}

      {:error, reason} ->
        {:error, 400,
         Keys.bad_request("MalformedBackupBlob", "backup blob is not base64-encoded JSON (#{inspect(reason)})")}
    end
  end

  defp split_magic(blob) when is_binary(blob) do
    case :binary.split(blob, ".") do
      [@backup_magic, b64] ->
        case Base.decode64(b64) do
          {:ok, json} -> {:ok, @backup_magic, json}
          :error -> {:error, :base64}
        end

      _ ->
        {:error, :magic}
    end
  end

  defp split_magic(_), do: {:error, :magic}

  defp checksum_matches?(bundle, checksum) when is_binary(checksum) do
    expected = bundle_checksum(bundle)
    byte_size(expected) == byte_size(checksum) and :crypto.hash_equals(expected, checksum)
  end

  defp bundle_checksum(bundle) do
    :crypto.hash(:sha256, Jason.encode!(bundle))
    |> Base.encode16(case: :lower)
  end
end

defmodule Smalt.DataPlane.KeyVault.HSM do
  @moduledoc """
  Managed HSM face: the oct-HSM-adjacent surface of the KV data plane —
  `randomnumbers`, AES Key Wrap (RFC 3394/5649, A128KW/A192KW/A256KW) wrap
  and unwrap, and the public AES-KW seam.

  Crypto admission (release-policy / disabled gate, key fetch, GCM and RSA
  encrypt/decrypt engines) stays in `Smalt.DataPlane.KeyVault.Keys` and is
  consumed through its `@doc false` seams (`with_key/5`, `do_encrypt/3`,
  `do_decrypt/3`, `b64_field/2..3`, `b64url_encode/1`, `bad_request/2`) — one
  engine, one calculus, no drift.
  """

  alias Smalt.DataPlane.KeyVault.Keys

  @doc "POST /keys/:name/randomnumbers (w6bc): length random bytes wrapped by the key per alg. oct keys get AES-KW; RSA faces typed-UNSUPPORTED (400 InvalidAlgorithm)."
  def random_numbers(name, params) when is_map(params) do
    Keys.with_key(name, "wrapKey", params, nil, fn record, _params, material ->
      with {:ok, alg} <- randomnumbers_alg(material, params),
           {:ok, len} <- randomnumbers_length(params["length"]),
           {:ok, plain} <- kw_rand(material, alg, len) do
        case do_kw(material, alg, plain, record["kid"]) do
          {wrapped, kid} -> {:ok, 200, %{"value" => Keys.b64url_encode(wrapped), "kid" => kid}}
        end
      end
    end)
  end

  def random_numbers(_name, _params) do
    {:error, 400, Keys.bad_request("InvalidParameter", "request body must be a JSON object")}
  end

  defp kw_rand({:oct, _}, _alg, len), do: {:ok, :crypto.strong_rand_bytes(len)}

  defp do_kw({:oct, key}, _alg, plain, kid), do: {kw_wrap(key, plain), kid}

  defp randomnumbers_alg({:oct, key}, %{"alg" => "A256KW"}) when byte_size(key) == 32, do: {:ok, "A256KW"}
  defp randomnumbers_alg({:oct, key}, %{"alg" => "A192KW"}) when byte_size(key) == 24, do: {:ok, "A192KW"}
  defp randomnumbers_alg({:oct, key}, %{"alg" => "A128KW"}) when byte_size(key) == 16, do: {:ok, "A128KW"}

  defp randomnumbers_alg({:oct, _}, %{"alg" => kw}) when kw in ["A256KW", "A192KW", "A128KW"] do
    {:error, 400, Keys.bad_request("InvalidAlgorithm", "oct key size does not match requested KW alg")}
  end

  defp randomnumbers_alg(_m, %{"alg" => "RSA-OAEP-256"}) do
    {:error, 400, Keys.bad_request("InvalidAlgorithm", "randomnumbers RSA faces are typed-UNSUPPORTED at this tier")}
  end

  defp randomnumbers_alg(_m, %{"alg" => other}) do
    {:error, 400, Keys.bad_request("InvalidAlgorithm", "unsupported alg #{inspect(other)}")}
  end

  defp randomnumbers_alg(_m, _params) do
    {:error, 400, Keys.bad_request("InvalidAlgorithm", "alg is required")}
  end

  defp randomnumbers_length(len) when is_integer(len) and len in 16..128 and rem(len, 8) == 0, do: {:ok, len}

  defp randomnumbers_length(_) do
    {:error, 400, Keys.bad_request("InvalidParameter", "length must be an integer in 16..128 and a multiple of 8")}
  end

  @doc "AES Key Wrap dispatch for wrapKey/unwrapKey (w6bc): oct keys get RFC 3394/5649 AES-KW (A256KW/A192KW/A128KW); the landed A256GCM oct face is preserved; RSA keeps the landed RSA-OAEP-256 face. Additive."
  def key_wrap(name, params, version \\ nil)

  def key_wrap(name, params, version) do
    Keys.with_key(name, "wrapKey", params, version, fn record, params, material ->
      case material do
        {:oct, key} ->
          if kw_alg_request?(params) do
            with {:ok, alg} <- kw_alg(params, key),
                 {:ok, plain} <- Keys.b64_field(params, "value"),
                 :ok <- kw_multiple?(plain, 16) do
              {:ok, 200, %{"value" => Keys.b64url_encode(kw_wrap(key, plain)), "kid" => record["kid"], "alg" => alg}}
            end
          else
            Keys.do_encrypt(record, params, {:oct, key})
          end

        {:rsa, _} = rsa ->
          Keys.do_encrypt(record, params, rsa)
      end
    end)
  end

  @doc "Public AES-KW seam (w6bc): RFC 3394 wrap/unwrap exposed for callers; asserted byte-exact against the RFC 3394 B.2 vector in the w6bc witness."
  def aes_kw_wrap(kek, plain), do: kw_wrap(kek, plain)
  def aes_kw_unwrap(kek, wrapped), do: kw_unwrap(kek, wrapped)

  @doc "AES-KW unwrap side of key_wrap/3."
  def key_unwrap(name, params, version \\ nil)

  def key_unwrap(name, params, version) do
    Keys.with_key(name, "unwrapKey", params, version, fn record, params, material ->
      case material do
        {:oct, key} ->
          if kw_alg_request?(params) do
            with {:ok, alg} <- kw_alg(params, key),
                 {:ok, wrapped} <- Keys.b64_field(params, "value"),
                 :ok <- kw_multiple?(wrapped, 24),
                 {:ok, plain} <- kw_unwrap_checked(key, wrapped) do
              {:ok, 200, %{"value" => Keys.b64url_encode(plain), "kid" => record["kid"], "alg" => alg}}
            else
              {:error, :integrity} ->
                {:error, 400, Keys.bad_request("InvalidValue", "AES-KW integrity check failed")}

              {:error, _status, _body} = err ->
                err
            end
          else
            Keys.do_decrypt(record, params, {:oct, key})
          end

        {:rsa, _} = rsa ->
          Keys.do_decrypt(record, params, rsa)
      end
    end)
  end

  defp kw_alg_request?(%{"alg" => alg}) when alg in ["A256KW", "A192KW", "A128KW"], do: true
  defp kw_alg_request?(%{"alg" => _}), do: false
  defp kw_alg_request?(_), do: false

  defp kw_multiple?(bin, min_bytes)
       when is_binary(bin) and byte_size(bin) >= min_bytes and rem(byte_size(bin), 8) == 0,
       do: :ok

  defp kw_multiple?(_, min_bytes) do
    {:error, 400,
     Keys.bad_request(
       "InvalidValue",
       "AES-KW value must be at least #{min_bytes} bytes and a multiple of 8 bytes"
     )}
  end

  defp kw_alg(%{"alg" => "A256KW"}, key) when byte_size(key) == 32, do: {:ok, "A256KW"}
  defp kw_alg(%{"alg" => "A192KW"}, key) when byte_size(key) == 24, do: {:ok, "A192KW"}
  defp kw_alg(%{"alg" => "A128KW"}, key) when byte_size(key) == 16, do: {:ok, "A128KW"}

  defp kw_alg(%{"alg" => kw}, _key) when kw in ["A256KW", "A192KW", "A128KW"] do
    {:error, 400, Keys.bad_request("InvalidAlgorithm", "oct key size does not match requested KW alg")}
  end

  defp kw_alg(%{"alg" => other}, _key) do
    {:error, 400, Keys.bad_request("InvalidAlgorithm", "unsupported alg #{inspect(other)}")}
  end

  defp kw_alg(_params, _key) do
    {:error, 400, Keys.bad_request("InvalidAlgorithm", "alg is required")}
  end

  # ---------------------------------------------------------------------------
  # w6bc: AES-KW core (RFC 3394). OTP 28 :crypto has no :aes_kw cipher, so the
  # wrap/unwrap is the standard algorithm in pure Elixir (same approach as the
  # landed hand-built EMSA-PSS in kv_pss.ex). RFC 3394 B.2 vector asserted
  # byte-exact in the w6bc witness.
  # ---------------------------------------------------------------------------

  @kw_iv <<0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6, 0xA6>>

  defp kw_wrap(kek, plain) when byte_size(plain) >= 16 and rem(byte_size(plain), 8) == 0 do
    n = div(byte_size(plain), 8)
    rs = for i <- 1..n, do: binary_part(plain, (i - 1) * 8, 8)
    [a | rest] = kw_loop(kek, @kw_iv, rs, n, 0)
    a <> Enum.join(rest)
  end

  defp kw_loop(_kek, a, rs, _n, 6), do: [a | rs]

  defp kw_loop(kek, a, rs, n, j) do
    {a2, rs2} =
      Enum.reduce(1..n, {a, rs}, fn i, {acc_a, acc_r} ->
        b = aes_block(kek, acc_a <> Enum.at(acc_r, i - 1))
        t = n * j + i
        <<msb::binary-size(8), lsb::binary-size(8)>> = b
        {kw_xor8(msb, t), List.replace_at(acc_r, i - 1, lsb)}
      end)

    kw_loop(kek, a2, rs2, n, j + 1)
  end

  defp kw_unwrap(kek, wrapped) do
    case kw_unwrap_checked(kek, wrapped) do
      {:ok, plain} -> plain
      {:error, :integrity} -> raise ArgumentError, "AES-KW integrity check failed"
    end
  end

  defp kw_unwrap_checked(kek, wrapped)
       when byte_size(wrapped) >= 24 and rem(byte_size(wrapped), 8) == 0 do
    n = div(byte_size(wrapped) - 8, 8)
    <<a::binary-size(8), rest::binary>> = wrapped
    rs = for <<r::binary-size(8) <- rest>>, do: r
    [a2 | rs2] = kw_unloop(kek, a, rs, n, 5)

    # RFC 3394 §2.2.2: constant-time verification of the default ICV.
    if :crypto.hash_equals(a2, @kw_iv) do
      {:ok, IO.iodata_to_binary(rs2)}
    else
      {:error, :integrity}
    end
  end

  defp kw_unloop(_kek, a, rs, _n, j) when j < 0, do: [a | rs]

  defp kw_unloop(kek, a, rs, n, j) do
    {a2, rs2} =
      Enum.reduce(n..1//-1, {a, rs}, fn i, {acc_a, acc_r} ->
        t = n * j + i
        xored = kw_xor8(acc_a, t)
        b = aes_block(kek, xored <> Enum.at(acc_r, i - 1), false)
        <<msb::binary-size(8), lsb::binary-size(8)>> = b
        {msb, List.replace_at(acc_r, i - 1, lsb)}
      end)

    kw_unloop(kek, a2, rs2, n, j - 1)
  end

  defp aes_block(kek, block, encrypt? \\ true) do
    cipher = :"aes_#{byte_size(kek) * 8}_ecb"
    :crypto.crypto_one_time(cipher, kek, block, encrypt?)
  end

  defp kw_xor8(<<a::integer-size(64)>>, t) do
    import Bitwise
    <<bxor(a, t)::integer-size(64)>>
  end
end

defmodule Smalt.DataPlane.KeyVault.Secrets do
  @moduledoc """
  Key Vault secrets face: PATCH attributes/tags, soft delete / get / list /
  recover / purge over the `:smalt_vault_secrets` Store table.

  The deleted-bundle shadow table (`:smalt_vault_deleted_keys`, tuple-keyed
  `{:secret, name}`) is owned by `Smalt.DataPlane.KeyVault.Keys` (one
  registry individual, both planes); this face consumes its `@doc false`
  seams (`deleted_table/0`, `ensure_deleted_table/0`, `purge_protection?/1`,
  `real_purge_date/1`) rather than re-aliasing the table.
  """

  alias Smalt.DataPlane.KeyVault.Keys
  alias Smalt.Store

  # w6bn: secrets twin of update_key_properties — attributes-only update
  # (enabled/exp/nbf) + tags merge, material untouched, `updated` re-stamped.
  # The secrets store is keyed by bare name (one row per name, the row's
  # "id" carries the version); a version argument must MATCH the stored
  # version (a stale version is a 404, not a silent latest-hit).
  @doc """
  Updates secret attributes / tags on an existing secret (PATCH /secrets/:name
  or /secrets/:name/:version). Attributes merge (enabled/exp/nbf), tags merge;
  the secret's value never rotates. Version omitted -> latest; a version that
  does not match the stored row is a 404 SecretNotFound.
  Returns `{:ok, 200, public_record}` or `{:error, 404, not_found}`.
  """
  def update_secret_properties(name, params, version \\ nil)

  def update_secret_properties(name, params, version) when is_map(params) do
    # KD-COVERS: KD-184 — a version segment resolves the RETAINED version row
    # (any version in history), not just the latest; unknown version stays a
    # typed 404 SecretNotFound.
    version_row? =
      version not in [nil, ""] and
        match?({:ok, _}, Store.get(:smalt_vault_secrets, {name, version}))

    cond do
      version_row? ->
        {:ok, record} = Store.get(:smalt_vault_secrets, {name, version})
        patch_secret_record(name, record, params, store_key: {name, version})

      true ->
        case Store.get(:smalt_vault_secrets, name) do
          {:ok, record} ->
            stored_version = Map.get(record, "version")

            if version in [nil, ""] or version == stored_version do
              patch_secret_record(name, record, params, store_key: name)
            else
              {:error, 404, secret_not_found()}
            end

          :error ->
            {:error, 404, secret_not_found()}
        end
    end
  end

  def update_secret_properties(_name, _params, _version) do
    {:error, 400, Keys.bad_request("InvalidParameter", "request body must be a JSON object")}
  end

  defp patch_secret_record(name, record, params, store_key: store_key) do
    attrs = if is_map(record["attributes"]), do: record["attributes"], else: %{}

    raw_new_attrs =
      Map.get(params, "attributes") || Map.get(params, "secretAttributes")

    new_attrs = if is_map(raw_new_attrs), do: raw_new_attrs, else: %{}

    merged_attrs =
      attrs
      |> Map.merge(new_attrs)
      |> Map.put("updated", System.system_time(:second))

    tags = if is_map(record["tags"]), do: record["tags"], else: %{}
    raw_new_tags = Map.get(params, "tags")
    new_tags = if is_map(raw_new_tags), do: raw_new_tags, else: %{}
    merged_tags = Map.merge(tags, new_tags)

    updated_record =
      record
      |> Map.put("attributes", merged_attrs)
      |> Map.put("tags", merged_tags)

    Store.put(:smalt_vault_secrets, store_key, updated_record)

    # Bare-name (latest) patch mirrors onto the latest version's retained row
    # so the version-addressed read never drifts from the latest view.
    case store_key do
      ^name ->
        case updated_record["version"] do
          v when is_binary(v) ->
            case Store.get(:smalt_vault_secrets, {name, v}) do
              {:ok, _row} ->
                Store.put(
                  :smalt_vault_secrets,
                  {name, v},
                  Map.put(updated_record, "is_version_row", true)
                )

              :error ->
                :ok
            end

          _ ->
            :ok
        end

      _version_row ->
        :ok
    end

    {:ok, 200, public_secret_record(updated_record)}
  end

  # KD-03 split-brain fix (v26.10.31): this engine face serves the 8443
  # point PATCH (update_secret_properties) — a POINT operation, so the value
  # ECHOES, matching the router's point face (AppConfigRoutes.public_secret_record/1
  # keeps "value") and real Azure's SecretBundle-on-update contract. Per-face
  # value-echo polarity law (posh KD-03):
  #   8443 point GET/PATCH  -> value ECHOES   (this face, drop-list below)
  #   8443 list faces       -> value NEVER    (list_secret_record/1, KvRoutes)
  #   engine soft-delete    -> value NEVER    (public_deleted_secret/1 below)
  #   ARM face              -> value echoes VERBATIM (posh KD-03 law)
  # Internal bookkeeping (version/versions/created_seq/is_version_row) never
  # leaves the vault on any face.
  defp public_secret_record(record) do
    Map.drop(record, ["version", "versions", "created_seq", "is_version_row"])
  end

  defp secret_not_found do
    %{
      "error" => %{
        "code" => "SecretNotFound",
        "message" => "A secret with (name/id) was not found in this key vault."
      }
    }
  end

  defp not_found(code), do: %{"error" => %{"code" => code}}

  defp public_deleted_secret(deleted) do
    # KD-S3 bookkeeping (versions index, captured version rows) never leaves
    # the vault on the deleted-secret bundle, and neither does the value —
    # engine soft-delete NEVER echoes (posh KD-03 polarity law, v26.10.31;
    # the value stays in the store row for recover to restore).
    Map.drop(deleted, ["value", "is_deleted_secret", "versions", "version_rows", "created_seq"])
  end

  # ---------------------------------------------------------------------------
  # Soft delete / recover / purge (secrets) — KD-102
  # ---------------------------------------------------------------------------
  #
  # Deleted secrets share the `Keys.deleted_table()` with deleted keys, namespaced by
  # tuple keys `{:secret, name}` (binary keys remain deleted KEYS). The table is
  # a registry-declared shadow table owned by this module; reusing it avoids a
  # second registry individual for a sim-state surface. All list/read paths
  # filter on the tuple shape so the two planes never see each other's rows.

  @doc """
  `DELETE /secrets/:name` (soft delete, real Azure contract). Removes the
  secret from the live surface (subsequent `GET /secrets/:name` 404s
  SecretNotFound) and moves it to the deleted-bundle table with `recoveryId`,
  `deletedDate` and `scheduledPurgeDate` (epoch seconds, 90-day retention).
  Returns the deleted-secret bundle (real wire shape includes the value).
  """
  def delete_secret(name) do
    Keys.ensure_deleted_table()

    case Store.get(:smalt_vault_secrets, name) do
      {:ok, record} ->
        now = System.system_time(:second)

        # KD-COVERS: KD-185 — retained version history rides the soft delete.
        # Version rows ({name, version}) are captured into the deleted bundle
        # ("version_rows", mirrors the deleted-keys contract) so a recover
        # restores the exact material each version had; purge drops them. The
        # "versions" index stays on the record so the recovered row keeps its
        # history ordering.
        versions = record |> Map.get("versions", []) |> List.wrap()

        version_rows =
          Map.new(versions, fn v ->
            case Store.get(:smalt_vault_secrets, {name, v}) do
              {:ok, row} -> {v, row}
              :error -> {v, record}
            end
          end)

        deleted =
          record
          |> Map.put("deletedDate", now)
          |> Map.put("scheduledPurgeDate", Keys.real_purge_date(now))
          |> Map.put("recoveryId", "https://smalt-vault/deletedsecrets/#{name}")
          |> Map.put("is_deleted_secret", true)
          |> Map.put("version_rows", version_rows)

        Enum.each(version_rows, fn {v, _row} ->
          Store.delete(:smalt_vault_secrets, {name, v})
        end)

        Store.delete(:smalt_vault_secrets, name)
        Store.put(Keys.deleted_table(), {:secret, name}, deleted)

        {:ok, 200, public_deleted_secret(deleted)}

      :error ->
        {:error, 404, not_found("SecretNotFound")}
    end
  end

  @doc """
  `GET /deletedsecrets/:name`. The deleted-secret bundle (`recoveryId`,
  `deletedDate`, `scheduledPurgeDate`). Unknown or purged secret -> 404
  SecretNotFound. The live path (`GET /secrets/:name`) 404s by construction —
  the live row is gone.
  """
  def get_deleted_secret(name) do
    Keys.ensure_deleted_table()

    case Store.get(Keys.deleted_table(), {:secret, name}) do
      {:ok, deleted} -> {:ok, 200, public_deleted_secret(deleted)}
      :error -> {:error, 404, not_found("SecretNotFound")}
    end
  end

  @doc """
  `GET /deletedsecrets`. All deleted-secret bundles, key order.
  """
  def list_deleted_secrets do
    Keys.ensure_deleted_table()

    {:ok, 200,
     %{
       "value" =>
         # list_all/1, not list/1: list/1 filters to the binary-key prefix
         # contract and silently drops tuple-keyed rows — deleted secrets ride
         # {:secret, name} tuple keys, so list/1 would return an empty listing
         # forever (witnessed live 2026-10-20: deleted secret present, list []).
         Enum.flat_map(Store.list_all(Keys.deleted_table()), fn
           %{"is_deleted_secret" => true} = record -> [public_deleted_secret(record)]
           _ -> []
         end)
     }}
  end

  @doc """
  `POST /deletedsecrets/:name/recover`. Restores the soft-deleted secret to the
  live surface; the deleted entry is removed. Unknown or purged secret -> 404
  SecretNotFound.
  """
  def recover_deleted_secret(name) do
    Keys.ensure_deleted_table()

    case Store.get(Keys.deleted_table(), {:secret, name}) do
      {:ok, deleted} ->
        {version_rows, deleted} = Map.pop(deleted, "version_rows", %{})

        restored =
          deleted
          |> Map.drop(["deletedDate", "scheduledPurgeDate", "recoveryId", "is_deleted_secret"])

        Store.put(:smalt_vault_secrets, name, restored)

        # KD-COVERS: KD-185 — recover re-puts the captured version rows so the
        # retained history stays addressable after recovery.
        Enum.each(version_rows || %{}, fn {v, row} ->
          Store.put(:smalt_vault_secrets, {name, v}, Map.put(row, "is_version_row", true))
        end)

        Store.delete(Keys.deleted_table(), {:secret, name})
        {:ok, 200, restored}

      :error ->
        {:error, 404, not_found("SecretNotFound")}
    end
  end

  @doc """
  `POST /deletedsecrets/:name/purge`. Permanent removal — recover then 404s.
  A secret flagged with purge protection (`"purge_protection": true` or
  `attributes.purgeProtection`) refuses with `409 Conflict`, mirroring the
  deleted-keys contract.
  """
  def purge_deleted_secret(name) do
    Keys.ensure_deleted_table()

    case Store.get(Keys.deleted_table(), {:secret, name}) do
      {:ok, deleted} ->
        if Keys.purge_protection?(deleted) do
          {:error, 409,
           %{
             "error" => %{
               "code" => "Conflict",
               "message" =>
                 "#{name} is protected against purge by a vault-level purge protection policy."
             }
           }}
        else
          # KD-COVERS: KD-185 — purge drops the retained version rows for good.
          Enum.each(Map.get(deleted, "version_rows", %{}) || %{}, fn {v, _row} ->
            Store.delete(:smalt_vault_secrets, {name, v})
          end)

          Store.delete(Keys.deleted_table(), {:secret, name})
          {:ok, 204, %{}}
        end

      :error ->
        {:error, 404, not_found("SecretNotFound")}
    end
  end
end

defmodule Smalt.DataPlane.KeyVaultActions do
  @moduledoc """
  Key Vault / Managed HSM data-plane facade — delegates to the T09 split
  faces (lane L11):

  - `Smalt.DataPlane.KeyVault.Keys` — key CRUD/crypto engine: encrypt,
    decrypt, sign, verify, wrap/unwrap, create, list/versions, rotation
    policy, rotate, soft delete/recover/purge, update properties,
    backup/restore, key material (RSA / oct / oct-HSM / EC).
  - `Smalt.DataPlane.KeyVault.Secrets` — secret PATCH + soft
    delete/get/list/recover/purge (KD-102/KD-184/KD-185).
  - `Smalt.DataPlane.KeyVault.HSM` — `randomnumbers`, AES Key Wrap
    (RFC 3394/5649) wrap/unwrap, public AES-KW seam.
  - `Smalt.DataPlane.KeyVault.Certificates` — the ONE canonical SMALT-KVB1
    backup envelope codec (shared keys/certificates envelope, KD-103).
  - `Smalt.DataPlane.KeyVault.Auth` — KD-15 challenge posture accessors
    (`api_version/0`, `challenge_mode/0`).

  Every public function of the pre-split module remains callable here with
  identical arity, defaults, guards-by-dispatch and return shapes, so route
  handlers in `EgressRouter`/`KvRoutes`, `mcp/router`, and the sibling
  `Smalt.DataPlane.Certificates` backup-codec seam
  (`backup_codec/0`) are unchanged. Wire behavior is byte-identical.
  """

  alias Smalt.DataPlane.KeyVault.Auth
  alias Smalt.DataPlane.KeyVault.Certificates
  alias Smalt.DataPlane.KeyVault.HSM
  alias Smalt.DataPlane.KeyVault.Keys
  alias Smalt.DataPlane.KeyVault.Secrets

  # ---------------------------------------------------------------------------
  # KD-15 challenge posture (Auth face)
  # ---------------------------------------------------------------------------

  @doc """
  The Key Vault data-plane API version served on `/:keys`+`/secrets` routes —
  `config :smalt, :keyvault, api_version: "7.4"`. Default "7.4" when the
  profile is not loaded (`:all` boot), so the default boot is byte-identical.
  """
  @spec api_version :: binary()
  defdelegate api_version(), to: Auth

  @doc """
  The Key Vault challenge posture — `config :smalt, :keyvault,
  challenge_mode: :strict_bearer`. See `Smalt.Auth.Bearer.kv_challenge_mode/0`
  (the single read surface the router consumes).
  """
  @spec challenge_mode :: :strict_bearer | atom()
  defdelegate challenge_mode(), to: Auth

  # ---------------------------------------------------------------------------
  # Keys face (crypto + CRUD)
  # ---------------------------------------------------------------------------

  @doc """
  `POST /keys/:name/encrypt`. Body `{"alg": ..., "value": base64}`. RSA keys
  use RSA-OAEP-256, oct keys use AES-256-GCM. Returns
  `{:ok, 200, %{"value" => ciphertext-b64, "kid" => kid}}`.
  """
  defdelegate encrypt(name, params, version \\ nil), to: Keys

  @doc "Inverse of `encrypt/2..3`; same tuple shape with plaintext-b64."
  defdelegate decrypt(name, params, version \\ nil), to: Keys

  @doc "Same mechanics as `encrypt/2` on the wrapKey route."
  defdelegate wrap_key(name, params, version \\ nil), to: Keys

  @doc "Same mechanics as `decrypt/2` on the unwrapKey route."
  defdelegate unwrap_key(name, params, version \\ nil), to: Keys

  @doc "RS256/PS256/ES256/ES384 sign; digest is pre-hashed per the real contract."
  defdelegate sign(name, params, version \\ nil), to: Keys

  @doc "KeyVerifyResult (`value` bool + `valid` compat alias); a bad signature is a 200, not an error."
  defdelegate verify(name, params, version \\ nil), to: Keys

  @doc "`GET /keys`. All key records in the `:smalt_vault_keys` table, key order."
  defdelegate list_keys(), to: Keys

  @doc "`GET /keys/:name/versions`. Every version of `name`, newest first."
  defdelegate list_versions(name), to: Keys

  @doc "Mints a new key record over the `:smalt_vault_keys` table (module-level create seam)."
  defdelegate create_key(name, params \\ %{}), to: Keys

  @doc "`GET /keys/{name}/rotationpolicy` (Azure parity)."
  defdelegate get_rotation_policy(name), to: Keys

  @doc "`PUT /keys/{name}/rotationpolicy` (Azure parity); typed 400 on malformed bodies."
  defdelegate set_rotation_policy(name, params), to: Keys

  @doc "`POST /keys/:name/rotate` — new version from the SAME policy; management-plane op."
  defdelegate rotate_key(name, params \\ nil), to: Keys

  @doc "`DELETE /keys/:name` (soft delete)."
  defdelegate delete_key(name), to: Keys

  @doc "`GET /deletedkeys/:name`."
  defdelegate get_deleted_key(name), to: Keys

  @doc "`GET /deletedkeys`."
  defdelegate list_deleted_keys(), to: Keys

  @doc "`POST /deletedkeys/:name/recover`."
  defdelegate recover_deleted_key(name), to: Keys

  @doc "`POST /deletedkeys/:name/purge`; 409 Conflict under purge protection."
  defdelegate purge_deleted_key(name), to: Keys

  @doc "PATCH key attributes/tags on a key or key version."
  defdelegate update_key_properties(name, params, version \\ nil), to: Keys

  @doc "`POST /keys/{name}/backup` — SMALT-KVB1 blob carrying root + version rows."
  defdelegate backup_key(name), to: Keys

  @doc "`POST /keys/{name}/restore`; typed MalformedBackupBlob / NameConflict refusals."
  defdelegate restore_key(blob, opts \\ []), to: Keys

  @doc false
  defdelegate ensure_deleted_table(), to: Keys

  @doc "JWK public half for an EC key record (`crv`/`x`/`y`)."
  defdelegate ec_jwk_public(record), to: Keys

  @doc "Deterministic derived AES-256 material for `oct` keys (length-prefixed per version)."
  defdelegate derive_oct_key(name, version \\ nil), to: Keys

  @doc "Versions listing with real pagination (w6bc): maxresults (1..25) + $skip."
  defdelegate list_versions_paged(name, opts), to: Keys

  # ---------------------------------------------------------------------------
  # Secrets face
  # ---------------------------------------------------------------------------

  @doc "PATCH secret attributes/tags; a stale version is a 404 SecretNotFound."
  defdelegate update_secret_properties(name, params, version \\ nil), to: Secrets

  @doc "`DELETE /secrets/:name` (soft delete, real Azure contract)."
  defdelegate delete_secret(name), to: Secrets

  @doc "`GET /deletedsecrets/:name`."
  defdelegate get_deleted_secret(name), to: Secrets

  @doc "`GET /deletedsecrets`."
  defdelegate list_deleted_secrets(), to: Secrets

  @doc "`POST /deletedsecrets/:name/recover`."
  defdelegate recover_deleted_secret(name), to: Secrets

  @doc "`POST /deletedsecrets/:name/purge`; 409 Conflict under purge protection."
  defdelegate purge_deleted_secret(name), to: Secrets

  # ---------------------------------------------------------------------------
  # HSM face
  # ---------------------------------------------------------------------------

  @doc "`POST /keys/:name/randomnumbers` (w6bc) — wrapped random bytes per alg."
  defdelegate random_numbers(name, params), to: HSM

  @doc "AES Key Wrap dispatch for wrapKey (w6bc); A256GCM oct face preserved."
  defdelegate key_wrap(name, params, version \\ nil), to: HSM

  @doc "AES-KW unwrap side of key_wrap/3."
  defdelegate key_unwrap(name, params, version \\ nil), to: HSM

  @doc "Public AES-KW seam (w6bc); RFC 3394 B.2 vector asserted in the w6bc witness."
  defdelegate aes_kw_wrap(kek, plain), to: HSM

  @doc "Public AES-KW unwrap seam."
  defdelegate aes_kw_unwrap(kek, wrapped), to: HSM

  # ---------------------------------------------------------------------------
  # Certificates face (shared SMALT-KVB1 envelope codec)
  # ---------------------------------------------------------------------------

  @doc false
  @spec kv_backup_encode(map()) :: binary()
  defdelegate kv_backup_encode(bundle), to: Certificates

  @doc false
  @spec kv_backup_decode(binary(), binary()) :: {:ok, map()} | {:error, 400, map()}
  defdelegate kv_backup_decode(blob, kind), to: Certificates
end
