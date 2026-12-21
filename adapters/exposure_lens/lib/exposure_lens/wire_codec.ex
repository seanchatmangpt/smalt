defmodule ExposureLens.WireCodec do
  @moduledoc """
  Deterministic CBOR encoder (RFC 8949 §4.2 subset), `768B` `PccfV2` framing,
  `4,800B` `AOD2` footer framing, `Smalt.Affidavit.Seal` fail-closed seam, and
  FIPS 140-3 CMVP honesty gate (`0xEA16`).
  """

  @pccf_size 768
  @aod2_size 4_800
  @pccf_magic "PCCFV2\0\0"
  @aod2_magic "AOD2\0\0\0\0"

  @doc "Encode a term into RFC 8949 §4.2 Core Deterministic CBOR (no floats, `0xE896`)."
  @spec encode_cbor(term()) :: {:ok, binary()} | {:error, {non_neg_integer(), atom()}}
  def encode_cbor(term) do
    {:ok, do_encode(term)}
  catch
    {:refusal, code, reason} -> {:error, {code, reason}}
  end

  @doc "Build a fixed 768-byte Phase 0 PccfV2 envelope."
  @spec encode_pccf_v2(binary()) :: {:ok, <<_::6144>>} | {:error, {non_neg_integer(), atom()}}
  def encode_pccf_v2(payload) when is_binary(payload) do
    digest = :crypto.hash(:sha512, payload)
    len_bin = <<byte_size(payload)::unsigned-big-32>>
    header = @pccf_magic <> digest <> len_bin
    max_body = @pccf_size - byte_size(header)

    if byte_size(payload) > max_body do
      {:error, {0xE501, :pccf_payload_too_large}}
    else
      pad = :binary.copy(<<0>>, max_body - byte_size(payload))
      {:ok, header <> payload <> pad}
    end
  end

  def encode_pccf_v2(_), do: {:error, {0xE501, :invalid_pccf_payload}}

  @doc "Verify a 768-byte PccfV2 envelope digest and zero-padding."
  @spec verify_pccf_v2(binary()) :: {:ok, binary()} | {:error, {non_neg_integer(), atom()}}
  def verify_pccf_v2(
        <<@pccf_magic, digest::binary-size(64), len::unsigned-big-32, rest::binary>> = frame
      )
      when byte_size(frame) == @pccf_size do
    if len <= byte_size(rest) do
      payload = binary_part(rest, 0, len)
      pad_len = byte_size(rest) - len
      padding = binary_part(rest, len, pad_len)
      computed = :crypto.hash(:sha512, payload)

      cond do
        padding != :binary.copy(<<0>>, pad_len) ->
          {:error, {0xE501, :pccf_nonzero_padding}}

        not :crypto.hash_equals(computed, digest) ->
          {:error, {0xE503, :pccf_digest_mismatch}}

        true ->
          {:ok, payload}
      end
    else
      {:error, {0xE501, :pccf_truncated_payload}}
    end
  end

  def verify_pccf_v2(_), do: {:error, {0xE501, :invalid_pccf_frame}}

  @doc "Build a fixed 4,800-byte AOD2 footer over the serialized WAL digest."
  @spec encode_aod2_footer(binary(), non_neg_integer()) :: <<_::38400>>
  def encode_aod2_footer(wal_bytes, epoch)
      when is_binary(wal_bytes) and is_integer(epoch) and epoch >= 0 and
             epoch <= 0xFFFFFFFFFFFFFFFF do
    digest = :crypto.hash(:sha512, wal_bytes)
    header = @aod2_magic <> <<epoch::unsigned-big-64>> <> digest
    pad = :binary.copy(<<0>>, @aod2_size - byte_size(header))
    header <> pad
  end

  @doc """
  Bind receipt sealing to `Smalt.Affidavit.Seal` (fail-closed when engine is absent).
  Never fabricates mock seals (`0xE605`).
  """
  @spec seal_via_affidavit(map(), keyword()) ::
          {:ok, map()} | {:error, {non_neg_integer(), atom()}}
  def seal_via_affidavit(receipt, opts \\ []) when is_map(receipt) do
    cond do
      Keyword.get(opts, :claimed_cmvp_validated, false) and
          Keyword.get(opts, :key_custody_level, :PHASE0_WORKSTATION) == :PHASE0_WORKSTATION ->
        {:error, {0xEA16, :false_cmvp_claim_on_phase0}}

      Code.ensure_loaded?(Smalt.Affidavit.Seal) and
          function_exported?(Smalt.Affidavit.Seal, :admit_and_seal, 2) ->
        case apply(Smalt.Affidavit.Seal, :admit_and_seal, [receipt, opts]) do
          {:ok, sealed} -> {:ok, sealed}
          {:error, :engine_unavailable} -> {:error, {0xE605, :affidavit_engine_unavailable}}
          {:error, reason} -> {:error, {0xE502, reason}}
        end

      true ->
        {:error, {0xE605, :affidavit_engine_unavailable}}
    end
  end

  @doc "Validate crypto profile vs. custody level (`0xE824`, `0xE548`, `0xEA16`)."
  @spec validate_crypto_posture(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def validate_crypto_posture(posture) when is_map(posture) do
    profiles = Map.get(posture, :profiles, [Map.get(posture, :crypto_profile_oid)])
    custody = Map.get(posture, :key_custody_level, :PHASE0_WORKSTATION)
    ga_eligible = Map.get(posture, :ga_eligible, false)
    cmvp_claimed = Map.get(posture, :cmvp_validated_claimed, false)
    cmvp_cert = Map.get(posture, :cmvp_cert_id)

    cnsa2 = ExposureLens.profile_cnsa2_oid()
    eu_nato = ExposureLens.profile_eu_nato_oid()

    cond do
      cnsa2 in profiles and eu_nato in profiles ->
        {:error, {0xE824, :conflicting_crypto_profiles}}

      cnsa2 in profiles and custody == :PHASE0_WORKSTATION ->
        {:error, {0xE548, :cnsa2_forbidden_on_phase0_workstation}}

      ga_eligible and custody == :PHASE0_WORKSTATION ->
        {:error, {0xE548, :ga_forbidden_on_phase0_workstation}}

      cmvp_claimed and (custody == :PHASE0_WORKSTATION or is_nil(cmvp_cert)) ->
        {:error, {0xEA16, :fips_cmvp_claim_without_certificate}}

      true ->
        :ok
    end
  end

  @doc "Validate a canonical 100-char `ni:///sha-512;` URI (`0xE882`)."
  @spec validate_ni_sha512(term()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def validate_ni_sha512(<<"ni:///sha-512;", b64::binary-size(86)>>) do
    if String.match?(b64, ~r/\A[A-Za-z0-9_-]{86}\z/) do
      :ok
    else
      {:error, {0xE882, :invalid_ni_sha512_chars}}
    end
  end

  def validate_ni_sha512(_), do: {:error, {0xE882, :invalid_ni_sha512_length}}

  @doc "Validate a canonical 100-char `ni:///sha-512;` seal digest URI (`0xE882`)."
  @spec validate_ni_sha512_seal(term()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def validate_ni_sha512_seal(uri) do
    case validate_ni_sha512(uri) do
      :ok -> :ok
      {:error, {0xE882, _}} -> {:error, {0xE882, :invalid_digest_uri}}
    end
  end

  # ── Core Deterministic CBOR primitives ──────────────────────────────────────
  defp do_encode(n) when is_integer(n) and n >= 0 and n <= 0xFFFFFFFFFFFFFFFF,
    do: encode_head(0, n)

  defp do_encode(n) when is_integer(n) and n < 0 and n >= -0x10000000000000000,
    do: encode_head(1, -1 - n)

  defp do_encode(n) when is_integer(n),
    do: throw({:refusal, 0xE501, :cbor_integer_out_of_range})

  defp do_encode(f) when is_float(f), do: throw({:refusal, 0xE896, :binary_float_forbidden})
  defp do_encode(b) when is_binary(b) do
    if String.valid?(b) do
      encode_head(3, byte_size(b)) <> b
    else
      throw({:refusal, 0xE501, :invalid_utf8_cbor_string})
    end
  end
  defp do_encode(true), do: <<0xF5>>
  defp do_encode(false), do: <<0xF4>>
  defp do_encode(nil), do: <<0xF6>>

  defp do_encode(a) when is_atom(a), do: do_encode(Atom.to_string(a))

  defp do_encode(list) when is_list(list) do
    {count, body} = encode_list(list, 0, [])
    encode_head(4, count) <> IO.iodata_to_binary(body)
  end

  defp do_encode(map) when is_map(map) do
    # RFC 8949 §4.2.1 Core Deterministic Encoding: bytewise lexicographic order
    # of encoded keys, with no duplicate encoded keys permitted.
    entries =
      map
      |> Enum.map(fn {k, v} -> {do_encode(k), do_encode(v)} end)
      |> Enum.sort_by(fn {ek, _} -> ek end)

    ensure_unique_keys!(entries)
    body = entries |> Enum.map(fn {ek, ev} -> ek <> ev end) |> IO.iodata_to_binary()
    encode_head(5, map_size(map)) <> body
  end

  defp do_encode(_), do: throw({:refusal, 0xE501, :unsupported_cbor_term})

  defp encode_list([], count, acc), do: {count, Enum.reverse(acc)}

  defp encode_list([head | tail], count, acc) when is_list(tail),
    do: encode_list(tail, count + 1, [do_encode(head) | acc])

  defp encode_list(_, _, _), do: throw({:refusal, 0xE501, :unsupported_cbor_term})

  defp ensure_unique_keys!([]), do: :ok
  defp ensure_unique_keys!([_]), do: :ok
  defp ensure_unique_keys!([{k, _}, {k, _} | _]),
    do: throw({:refusal, 0xE501, :duplicate_cbor_map_key})
  defp ensure_unique_keys!([_ | rest]), do: ensure_unique_keys!(rest)

  defp encode_head(major, n) when n < 24, do: <<major::3, n::5>>
  defp encode_head(major, n) when n <= 0xFF, do: <<major::3, 24::5, n::8>>
  defp encode_head(major, n) when n <= 0xFFFF, do: <<major::3, 25::5, n::unsigned-big-16>>
  defp encode_head(major, n) when n <= 0xFFFFFFFF, do: <<major::3, 26::5, n::unsigned-big-32>>
  defp encode_head(major, n), do: <<major::3, 27::5, n::unsigned-big-64>>
end
