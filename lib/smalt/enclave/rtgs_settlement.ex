defmodule Smalt.Enclave.RtgsSettlement do
  @moduledoc """
  Air-gapped Sigma_PQC RTGS settlement state machine for the enclave.

      propose -> quorum_sealed -> settled
         \\           \\
          +-----------+--> refused   (terminal)

  ## Laws

    * Zero network. This module opens no sockets and speaks to no remote host; the only
      collaborator is the in-process `Smalt.Fmam.Wafer` (fmam.wasm over the 5-pin ABI, zero
      preopened dirs, zero WASI sockets). A source-scan court in the test file enforces this.
    * The settlement terms (id, payer, payee, integer cents, currency) are hashed with
      SHA-256 and that digest is embedded at offset 64 of a 736-byte `PCCF0001` frame sealed
      by fmam (`0x0502`). Every party ML-DSA-65-signs the frame digest through the multi-party
      PCCf court (`court: "pccf-multiparty"`, op `0x0503`, module `pccf_multiparty.rs`).
    * `seal/3` admits only when N-of-M distinct roster parties verify. fmam returns the
      order-independent aggregate digest; the settlement receipt is bound to it.
    * `settle/2` re-verifies the quorum against the stored frame and re-derives the terms
      digest, so any mutation of amount/payer/payee after sealing refuses.
    * Pairwise $0.00 gas: settlement between two enclave parties is an in-process state
      transition with no fee-bearing transport; `gas_cents` is pinned to `0` at propose time
      and `settle/2` refuses (`:gas_not_zero`) any settlement whose gas is not exactly `0`.
      Amounts are integer cents; floats are refused at propose.

  ## Typed refusals

  `{:error, {:refused, %{reason: reason, code: code}}}` where `code` is the fmam refusal
  (`0xE502` bad envelope, `0xE503` witness invalid / quorum failure) or `nil` for local
  shape refusals. A refusal from `seal/3` or `settle/2` moves the settlement to the terminal
  `:refused` state (returned inside the error tuple as `:settlement`). Illegal transitions
  return `{:error, {:illegal_transition, from, to}}` and leave the state untouched.
  """

  alias Smalt.Fmam.Wafer

  @op_pccf 0x0502
  @op_court 0x0503
  @frame_len 736
  @terms_offset 64
  @receipt_domain "smalt-rtgs-settlement-receipt-v1"
  @terms_domain "smalt-rtgs-settlement-terms-v1"
  @statement_domain "fmam-pccf-multiparty-stmt-v1"

  @e502 0xE502
  @e503 0xE503

  @type state :: :proposed | :quorum_sealed | :settled | :refused

  @type t :: %__MODULE__{
          id: String.t(),
          state: state(),
          payer: String.t(),
          payee: String.t(),
          amount_cents: pos_integer(),
          currency: String.t(),
          gas_cents: non_neg_integer(),
          threshold: pos_integer(),
          roster_pk_hex: [String.t()],
          frame_hex: String.t(),
          seals: [map()],
          aggregate_hex: String.t() | nil,
          receipt_hex: String.t() | nil,
          refusal: map() | nil
        }

  @enforce_keys [:id, :payer, :payee, :amount_cents, :currency, :threshold, :roster_pk_hex]
  defstruct [
    :id,
    :payer,
    :payee,
    :amount_cents,
    :currency,
    :threshold,
    :roster_pk_hex,
    state: :proposed,
    gas_cents: 0,
    frame_hex: nil,
    seals: [],
    aggregate_hex: nil,
    receipt_hex: nil,
    refusal: nil
  ]

  @doc "The byte string every party must sign for a given sealed frame digest."
  @spec statement(binary()) :: binary()
  def statement(<<_::binary-size(32)>> = frame_digest), do: @statement_domain <> frame_digest

  @doc "Extracts the 32-byte PCCF digest (offset 24) from a sealed frame."
  @spec frame_digest(String.t()) :: binary()
  def frame_digest(frame_hex) do
    <<_::binary-size(24), digest::binary-size(32), _::binary>> = Base.decode16!(frame_hex, case: :lower)
    digest
  end

  @doc """
  Proposes a settlement and seals its terms into a PCCF0001 frame via fmam.

  Attrs: `:id`, `:payer`, `:payee`, `:amount_cents` (positive integer), `:currency`,
  `:threshold`, `:roster_pk_hex` (list of ML-DSA-65 public keys, hex).
  Opts: `:wafer` (required Wafer server).
  """
  @spec propose(map(), keyword()) :: {:ok, t()} | {:error, term()}
  def propose(attrs, opts) when is_map(attrs) do
    wafer = Keyword.fetch!(opts, :wafer)

    with :ok <- validate_attrs(attrs) do
      s = %__MODULE__{
        id: attrs.id,
        payer: attrs.payer,
        payee: attrs.payee,
        amount_cents: attrs.amount_cents,
        currency: attrs.currency,
        threshold: attrs.threshold,
        roster_pk_hex: attrs.roster_pk_hex,
        gas_cents: 0
      }

      raw = build_raw_frame(terms_digest(s))

      case Wafer.call(wafer, @op_pccf, "SEAL" <> raw) do
        {:ok, %{status: 0, payload: <<_::binary-size(@frame_len)>> = frame}} ->
          {:ok, %{s | frame_hex: Base.encode16(frame, case: :lower)}}

        {:ok, %{status: code}} ->
          {:error, refusal(:frame_seal_refused, code)}

        {:error, reason} ->
          {:error, {:wafer_error, reason}}
      end
    end
  end

  @doc """
  Admits a quorum: `seals` is a list of `%{public_key_hex, signature_hex}` over
  `statement(frame_digest)`. `:proposed -> :quorum_sealed` or terminal `:refused`.
  """
  @spec seal(t(), [map()], keyword()) :: {:ok, t()} | {:error, term()}
  def seal(%__MODULE__{state: :proposed} = s, seals, opts) when is_list(seals) do
    wafer = Keyword.fetch!(opts, :wafer)

    case verify_quorum(s, seals, wafer) do
      {:ok, aggregate_hex} ->
        {:ok, %{s | state: :quorum_sealed, seals: seals, aggregate_hex: aggregate_hex}}

      {:refused, ref} ->
        {:error, refuse(s, ref)}

      {:error, _} = err ->
        err
    end
  end

  def seal(%__MODULE__{state: from}, _seals, _opts), do: {:error, {:illegal_transition, from, :quorum_sealed}}

  @doc """
  Settles a quorum-sealed settlement. Re-verifies the quorum, re-derives the terms digest
  from the stored frame, enforces `gas_cents == 0`, and binds the receipt to the aggregate
  digest. `:quorum_sealed -> :settled` or terminal `:refused`.
  """
  @spec settle(t(), keyword()) :: {:ok, t()} | {:error, term()}
  def settle(%__MODULE__{state: :quorum_sealed} = s, opts) do
    wafer = Keyword.fetch!(opts, :wafer)

    with :ok <- check_gas(s),
         :ok <- check_terms_bound(s),
         {:ok, aggregate_hex} <- reverify(s, wafer),
         true <- aggregate_hex == s.aggregate_hex || {:refused, ref(:aggregate_drift, @e503)} do
      receipt = receipt_digest(s, aggregate_hex)
      {:ok, %{s | state: :settled, receipt_hex: Base.encode16(receipt, case: :lower)}}
    else
      {:refused, ref} -> {:error, refuse(s, ref)}
      {:error, _} = err -> err
    end
  end

  def settle(%__MODULE__{state: from}, _opts), do: {:error, {:illegal_transition, from, :settled}}

  @doc "Recomputes the receipt digest for a settled settlement (replay check)."
  @spec receipt_digest(t(), String.t()) :: binary()
  def receipt_digest(%__MODULE__{} = s, aggregate_hex) do
    :crypto.hash(:sha256, [
      @receipt_domain,
      terms_digest(s),
      Base.decode16!(aggregate_hex, case: :lower)
    ])
  end

  @doc "SHA-256 over the canonical settlement terms."
  @spec terms_digest(t()) :: binary()
  def terms_digest(%__MODULE__{} = s) do
    :crypto.hash(:sha256, [
      @terms_domain,
      lp(s.id),
      lp(s.payer),
      lp(s.payee),
      <<s.amount_cents::unsigned-64-big>>,
      lp(s.currency),
      <<s.gas_cents::unsigned-64-big>>
    ])
  end

  # -- internals ---------------------------------------------------------------

  defp lp(bin) when is_binary(bin), do: <<byte_size(bin)::unsigned-32-big, bin::binary>>

  defp validate_attrs(a) do
    cond do
      not (is_binary(a[:id]) and a[:id] != "") -> local_refusal(:bad_id)
      not (is_binary(a[:payer]) and a[:payer] != "") -> local_refusal(:bad_payer)
      not (is_binary(a[:payee]) and a[:payee] != "") -> local_refusal(:bad_payee)
      a[:payer] == a[:payee] -> local_refusal(:self_settlement)
      not (is_integer(a[:amount_cents]) and a[:amount_cents] > 0) -> local_refusal(:amount_not_positive_integer_cents)
      not (is_binary(a[:currency]) and a[:currency] != "") -> local_refusal(:bad_currency)
      not (is_list(a[:roster_pk_hex]) and a[:roster_pk_hex] != []) -> local_refusal(:bad_roster)
      not (is_integer(a[:threshold]) and a[:threshold] >= 1 and a[:threshold] <= length(a[:roster_pk_hex])) ->
        local_refusal(:bad_threshold)

      true -> :ok
    end
  end

  defp local_refusal(reason), do: {:error, {:refused, %{reason: reason, code: nil}}}

  defp refusal(reason, code), do: {:refused, %{reason: reason, code: code}}

  defp ref(reason, code), do: %{reason: reason, code: code}

  defp refuse(%__MODULE__{} = s, ref),
    do: {:refused, Map.put(ref, :settlement, %{s | state: :refused, refusal: ref})}

  defp build_raw_frame(terms_digest) do
    head = :binary.copy(<<0>>, @terms_offset)
    tail_len = @frame_len - @terms_offset - 32
    tail = :binary.copy(<<0xA5>>, tail_len)
    head <> terms_digest <> tail
  end

  defp check_gas(%__MODULE__{gas_cents: 0}), do: :ok
  defp check_gas(_), do: {:refused, ref(:gas_not_zero, nil)}

  defp check_terms_bound(%__MODULE__{frame_hex: frame_hex} = s) do
    frame = Base.decode16!(frame_hex, case: :lower)
    <<_::binary-size(@terms_offset), embedded::binary-size(32), _::binary>> = frame

    if embedded == terms_digest(s), do: :ok, else: {:refused, ref(:terms_not_bound_to_frame, @e503)}
  end

  defp reverify(s, wafer), do: verify_quorum(s, s.seals, wafer)

  defp verify_quorum(%__MODULE__{} = s, seals, wafer) do
    body =
      Jason.encode!(%{
        court: "pccf-multiparty",
        frame_hex: s.frame_hex,
        threshold: s.threshold,
        roster_pk_hex: s.roster_pk_hex,
        seals:
          Enum.map(seals, fn seal ->
            %{
              public_key_hex: Map.fetch!(seal, :public_key_hex),
              signature_hex: Map.fetch!(seal, :signature_hex)
            }
          end)
      })

    case Wafer.call(wafer, @op_court, body) do
      {:ok, %{status: 0, payload: payload}} ->
        case Jason.decode(payload) do
          {:ok, %{"ok" => true, "aggregate_hex" => agg}} -> {:ok, agg}
          _ -> {:refused, ref(:court_response_malformed, @e502)}
        end

      {:ok, %{status: @e503}} ->
        {:refused, ref(:quorum_or_witness_invalid, @e503)}

      {:ok, %{status: @e502}} ->
        {:refused, ref(:bad_envelope, @e502)}

      {:ok, %{status: code}} ->
        {:refused, ref(:court_refused, code)}

      {:error, reason} ->
        {:error, {:wafer_error, reason}}
    end
  end
end
