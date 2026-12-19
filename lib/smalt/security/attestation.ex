defmodule Smalt.Security.ReceiptSigner do
  @moduledoc """
  RS256 (RSA-SHA256) detached-JWS signing and verification for ledger receipts
  and attestation tokens, via `:public_key`.

  The RSA key pair comes from `Application.get_env(:smalt, :receipt_signing_key)`
  (`%{private: pem, public: pem}`) when configured; otherwise a 2048-bit key is
  generated once per VM lifetime and cached in `:persistent_term`.

  Alg-confusion safe: tokens whose `alg` is not exactly `"RS256"` (HS256,
  `none`, ...) are rejected before any key material is touched.
  """

  @alg "RS256"
  @key_ref {__MODULE__, :keypair}

  @doc """
  Signs `claims` (a string-keyed map) as a JWS compact serialization:
  `base64url(header).base64url(payload).base64url(signature)`.
  """
  @spec sign(map()) :: String.t()
  def sign(claims) when is_map(claims) do
    {private_key, _public} = keypair()

    header = %{"alg" => @alg, "typ" => "JWT"}
    signing_input = b64url(Jason.encode!(header)) <> "." <> b64url(Jason.encode!(claims))

    signature =
      :public_key.sign(signing_input, :sha256, wrap_private(private_key))
      |> b64url()

    signing_input <> "." <> signature
  end

  @doc """
  Verifies a JWS compact token. Returns `{:ok, claims}` or `{:error, reason}`.

  Rejects non-RS256 `alg` headers, malformed tokens, bad signatures, and
  (in `verify_token/2`) expired claims.
  """
  @spec verify(String.t()) :: {:ok, map()} | {:error, term}
  def verify(token) when is_binary(token) do
    with {:ok, header, claims, signing_input, sig_bytes} <- split(token),
         :ok <- check_alg(header),
         :ok <- check_typ(header),
         :ok <- check_signature(signing_input, sig_bytes) do
      {:ok, claims}
    end
  end

  def verify(_other), do: {:error, :invalid_token}

  @doc """
  Verifies a token and its `exp` claim (epoch seconds). Expired or missing-`exp`
  tokens are rejected with `{:error, :token_expired}` / `{:error, :invalid_claims}`.
  A present-but-future `nbf` claim is rejected with `{:error, :token_not_yet_valid}`
  (`nbf == now` is accepted; the claim is optional).
  """
  @spec verify_token(String.t()) :: {:ok, map()} | {:error, term}
  def verify_token(token) do
    with {:ok, claims} <- verify(token),
         :ok <- check_exp(claims),
         :ok <- check_nbf(claims) do
      {:ok, claims}
    end
  end

  ## Internals

  defp split(token) do
    case String.split(token, ".", parts: 3) do
      [h, p, s] ->
        with {:ok, header_bin} <- un_b64url(h),
             {:ok, claims_bin} <- un_b64url(p),
             {:ok, header} <- decode_json(header_bin),
             {:ok, claims} <- decode_json(claims_bin),
             {:ok, sig_bytes} <- un_b64url(s) do
          {:ok, header, claims, h <> "." <> p, sig_bytes}
        end

      _ ->
        {:error, :invalid_token}
    end
  rescue
    _ -> {:error, :invalid_token}
  end

  defp check_alg(%{"alg" => @alg}), do: :ok
  defp check_alg(%{"alg" => other}) when is_binary(other), do: {:error, {:bad_alg, other}}
  defp check_alg(_), do: {:error, :bad_alg}

  # RFC 8725 §3.11 explicit typing (lens-3): when `typ` is present it must be
  # exactly "JWT". ReceiptSigner always emits typ "JWT"; a foreign envelope that
  # declares its own type (e.g. TrustProfile's "ctp-envelope-v1") is refused
  # STRUCTURALLY — before the key is touched — so cross-surface non-interop no
  # longer depends on the two surfaces holding different keypairs. Absent `typ`
  # stays admitted (RFC 7519: typ is optional; legacy tokens).
  defp check_typ(%{"typ" => "JWT"}), do: :ok
  defp check_typ(%{"typ" => other}) when is_binary(other), do: {:error, {:bad_typ, other}}
  defp check_typ(%{"typ" => other}), do: {:error, {:bad_typ, other}}
  defp check_typ(_), do: :ok

  defp check_signature(signing_input, sig_bytes) do
    {_private, public} = keypair()

    if :public_key.verify(signing_input, :sha256, sig_bytes, wrap_public(public)) do
      :ok
    else
      {:error, :bad_signature}
    end
  end

  defp check_exp(claims) when is_map(claims) do
    now = System.system_time(:second)

    case claims do
      %{"exp" => exp} when is_integer(exp) and exp >= now -> :ok
      %{"exp" => _} -> {:error, :token_expired}
      _ -> {:error, :invalid_claims}
    end
  end


  # nbf (not-before) is optional; when present it must not be in the future.
  # Same integer/other split as exp: a non-integer nbf is uninterpretable and
  # refused rather than ignored.
  defp check_nbf(claims) when is_map(claims) do
    now = System.system_time(:second)

    case claims do
      %{"nbf" => nbf} when is_integer(nbf) and nbf <= now -> :ok
      %{"nbf" => _} -> {:error, :token_not_yet_valid}
      _ -> :ok
    end
  end


  defp keypair do
    case :persistent_term.get(@key_ref, :missing) do
      :missing -> generate_and_cache()
      pair -> pair
    end
  end

  defp generate_and_cache do
    # Persistent-term write is a global GC scan; serialize so only one writer pays it.
    global_key = {__MODULE__, :keygen_lock}

    case :global.trans(
           {global_key, node()},
           fn ->
             case :persistent_term.get(@key_ref, :missing) do
               :missing ->
                 pair =
                   case Application.get_env(:smalt, :receipt_signing_key) do
                     %{private: priv_pem, public: pub_pem}
                     when is_binary(priv_pem) and is_binary(pub_pem) ->
                       {pem_decode(priv_pem), pem_decode(pub_pem)}

                     nil ->
                       if prod_or_cluster?() do
                         raise """
                         Smalt.Security.ReceiptSigner refused to generate an ephemeral RSA-2048 key
                         in :prod/:cluster mode. Configure :smalt, :receipt_signing_key with
                         %{private: priv_pem, public: pub_pem} before starting.
                         """
                       end

                       priv = :public_key.generate_key({:rsa, 2048, 65_537})
                       {priv, derive_public(priv)}

                     other ->
                       raise ArgumentError,
                             "Smalt.Security.ReceiptSigner received malformed :receipt_signing_key config: " <>
                               "expected %{private: priv_pem, public: pub_pem} with binary PEMs, got: #{inspect(other)}"
                   end

                 :persistent_term.put(@key_ref, pair)
                 pair

               pair ->
                 pair
             end
           end,
           [node() | Node.list()],
           5
         ) do
      :aborted ->
        raise "Smalt.Security.ReceiptSigner: lock contended while initializing receipt signing key"

      pair ->
        pair
    end
  end

  defp prod_or_cluster? do
    env = Application.get_env(:smalt, :env)
    cluster = Application.get_env(:smalt, :cluster)

    env in [:prod, "prod"] or
      (function_exported?(Mix, :env, 0) and Mix.env() == :prod) or
      truthy_cluster?(cluster)
  end

  defp truthy_cluster?(val) when val in [nil, false, "false", "0", ""], do: false
  defp truthy_cluster?(_val), do: true

  defp derive_public(key) when is_tuple(key) and elem(key, 0) == :RSAPrivateKey do
    # RSAPrivateKey record: version(1), modulus(2), publicExponent(3), ...
    modulus = elem(key, 2)
    public_exponent = elem(key, 3)

    :public_key.der_encode(:RSAPublicKey, {:RSAPublicKey, modulus, public_exponent})
    |> then(&:public_key.der_decode(:RSAPublicKey, &1))
  end

  defp derive_public(%{modulus: modulus, publicExponent: public_exponent}) do
    :public_key.der_encode(:RSAPublicKey, {:RSAPublicKey, modulus, public_exponent})
    |> then(&:public_key.der_decode(:RSAPublicKey, &1))
  end

  defp wrap_private(key), do: key
  defp wrap_public(key), do: key

  defp pem_decode(pem) do
    pem
    |> :public_key.pem_decode()
    |> hd()
    |> :public_key.pem_entry_decode()
  end

  defp b64url(binary) do
    binary
    |> Base.url_encode64(padding: false)
  end

  defp un_b64url(string) do
    case Base.url_decode64(string, padding: false) do
      {:ok, bin} -> {:ok, bin}
      :error -> {:error, :invalid_base64}
    end
  rescue
    _ -> {:error, :invalid_base64}
  end

  defp decode_json(string) do
    case Jason.decode(string) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> {:error, :invalid_json}
    end
  rescue
    _ -> {:error, :invalid_json}
  end
end

defmodule Smalt.Security.Attestation do
  @moduledoc """
  Microsoft Azure Attestation (MAA) service emulator
  (`Microsoft.Attestation/attestationProviders`).

  Issues RS256-signed JWT attestation tokens with `azure-compliant-cvm` and
  `sevsnpvm` claims, but only for measurements present in the configured
  baseline (`Application.get_env(:smalt, :maa_measurement_baseline)` or
  `Smalt.Store` rows in `:smalt_attestation_baseline`).
  """

  alias Smalt.Security.ReceiptSigner

  @compliance_status "azure-compliant-cvm"
  @attestation_type "sevsnpvm"
  @tee_type "AMD-SEV-SNP"
  @ttl_seconds 7200

  @doc """
  Evaluates quote `measurement_params` (expects a hex64 `"measurement"` key)
  against the baseline and issues a signed MAA token.

  Returns `{:ok, token, claims}` when the measurement is attested, or
  `{:error, 400, "attestationFailedVerdict"}` when it is not in the baseline.
  """
  @spec attest_enclave(map(), String.t() | nil) ::
          {:ok, String.t(), map()} | {:error, 400, String.t()}
  def attest_enclave(measurement_params, type \\ @attestation_type)
      when is_map(measurement_params) do
    measurement =
      Map.get(measurement_params, "measurement") || Map.get(measurement_params, :measurement)

    # Crash-class law (lens-10): the attestation TYPE rides into the signed
    # claims and is JSON-encoded on the success path — a hostile shape (tuple/
    # integer) must be a typed 400 refusal, never a Jason.Encoder raise
    # escaping a public API whose contract is {:ok,t,c} | {:error,400,_}.
    # nil/false keep the documented default (`type || @attestation_type`).
    type = attestation_type(type)

    cond do
      type == :error ->
        {:error, 400, "attestationFailedVerdict"}

      not is_binary(measurement) or not hex64?(measurement) ->
        {:error, 400, "attestationFailedVerdict"}

      not baseline_member?(measurement) ->
        {:error, 400, "attestationFailedVerdict"}

      true ->
        # Crash-class law (lens-5): a hostile measurement_params shape (e.g. a
        # tuple value) must be a typed refusal, never an encode raise escaping
        # the attest path. Same 400 envelope as every other failed verdict.
        with {:ok, payload_hash} <- payload_hash(measurement_params) do
          now = System.system_time(:second)

          claims = %{
            "iss" => "https://smalt-attestation.local/",
            "iat" => now,
            "exp" => now + @ttl_seconds,
            "x-ms-attestation-type" => type,
            "x-ms-compliance-status" => @compliance_status,
            "x-ms-isolation-tee" => @tee_type,
            "x-ms-runtime" => %{
              "jti" => System.unique_integer([:positive]) |> to_string(),
              "client_payload_hash" => payload_hash
            }
          }

          token = ReceiptSigner.sign(claims)
          {:ok, token, claims}
        else
          {:error, :invalid_payload} -> {:error, 400, "attestationFailedVerdict"}
        end
    end
  end

  # Lens-10 totalization: binary type admitted as-is; nil/false fall back to
  # the documented default; every other shape is a typed :error refusal.
  defp attestation_type(type) when is_binary(type) do
    if String.valid?(type), do: type, else: :error
  end
  defp attestation_type(nil), do: @attestation_type
  defp attestation_type(false), do: @attestation_type
  defp attestation_type(_), do: :error

  @doc """
  Verifies an attestation token: RS256 signature only (alg-confusion safe) plus
  `exp` freshness. Returns `{:ok, claims}` or `{:error, reason}`.
  """
  @spec verify_token(String.t()) :: {:ok, map()} | {:error, term}
  def verify_token(token), do: ReceiptSigner.verify_token(token)

  ## Baseline

  defp baseline_member?(measurement) do
    config_member?(measurement) or store_member?(measurement)
  end

  defp config_member?(measurement) do
    case Application.get_env(:smalt, :maa_measurement_baseline) do
      nil -> false
      baseline -> Enum.member?(baseline_list(baseline), measurement)
    end
  end

  defp baseline_list(%{} = map), do: Map.values(map)
  defp baseline_list(list) when is_list(list), do: list
  defp baseline_list(single) when is_binary(single), do: [single]
  defp baseline_list(_), do: []

  defp store_member?(measurement) do
    case Smalt.Store.get(:smalt_attestation_baseline, measurement) do
      {:ok, _} ->
        true

      :error ->
        # Baseline rows may also be stored under arbitrary keys with the
        # measurement as a value; scan them before declaring failure.
        Smalt.Store.keys(:smalt_attestation_baseline)
        |> Enum.any?(fn key ->
          match?({:ok, ^measurement}, Smalt.Store.get(:smalt_attestation_baseline, key)) or
            match?({:ok, %{^measurement => _}}, Smalt.Store.get(:smalt_attestation_baseline, key))
        end)
    end
  end

  defp hex64?(s) do
    is_binary(s) and byte_size(s) == 64 and Regex.match?(~r/^[0-9a-fA-F]{64}$/, s)
  end

  defp canonical(map) when is_map(map) do
    map
    |> Enum.map(fn {k, v} -> {to_string(k), canonical(v)} end)
    |> Map.new()
  end

  defp canonical(other), do: other

  # Total: canonicalization + encode of hostile shapes (tuple keys/values)
  # raises; the attest path must refuse typed, never raise (lens-5).
  defp payload_hash(measurement_params) do
    {:ok,
     measurement_params
     |> canonical()
     |> Jason.encode!()
     |> then(&:crypto.hash(:sha256, &1))
     |> Base.encode16(case: :lower)}
  rescue
    _ -> {:error, :invalid_payload}
  end
end
