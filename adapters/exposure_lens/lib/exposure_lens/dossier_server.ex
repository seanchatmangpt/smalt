defmodule ExposureLens.DossierServer do
  @moduledoc """
  Serialized single-writer FSM (`wip_ceiling = 1`, `0xE54B`) owning dossier state,
  monotonic `lease_epoch`, preservation hold freeze (`0xEA12`), and WAL/AOD2
  crash-recovery persistence.

  Every refusal leaves `lease_epoch` unchanged (`+0`).
  """

  use GenServer

  require Logger

  alias ExposureLens.{
    DisclosureSealer,
    ExitSafetyGate,
    ExposureGate,
    RoleFence,
    WireCodec
  }

  @type phase :: :OPEN | :REVIEWED | :DISCLOSURE_SEALED | :CLOSED_ATTESTED

  @mutable_phases [:OPEN, :REVIEWED, :DISCLOSURE_SEALED]
  @aod2_magic "AOD2\0\0\0\0"
  @aod2_pad_bytes 4_720
  @aod2_footer_bytes 4_800
  @zero_pad :binary.copy(<<0>>, @aod2_pad_bytes)
  @zero_digest :binary.copy(<<0>>, 64)

  defstruct dossier_id: nil,
            phase: :OPEN,
            lease_epoch: 0,
            original_signatory: nil,
            reviewing_executive: nil,
            assurance_principal: nil,
            preservation_hold_active: false,
            worm_parity_verified: false,
            gdpr_art28_receipt_verified: false,
            key_exportable_verified: false,
            idp_fallback_tested: false,
            source_graph_sha512: nil,
            wal_path: nil,
            aod2_path: nil,
            history: []

  # ── Client API ──────────────────────────────────────────────────────────────
  def start_link(opts) do
    name = Keyword.get(opts, :name)
    gen_opts = if name, do: [name: name], else: []
    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  def get_state(server), do: GenServer.call(server, :get_state)
  def engage_preservation_hold(server, ref), do: GenServer.call(server, {:hold, ref})

  def engage_preservation_hold(server, ref, expected_epoch),
    do: GenServer.call(server, {:hold, ref, expected_epoch})

  def attempt_delete(server), do: GenServer.call(server, :attempt_delete)
  def attempt_delete(server, expected_epoch), do: GenServer.call(server, {:attempt_delete, expected_epoch})
  def attempt_waiver(server, principal), do: GenServer.call(server, {:waiver, principal})

  def attempt_waiver(server, principal, expected_epoch),
    do: GenServer.call(server, {:waiver, principal, expected_epoch})

  def request_teardown(server), do: GenServer.call(server, :request_teardown)

  def request_teardown(server, expected_epoch),
    do: GenServer.call(server, {:request_teardown, expected_epoch})

  def request_cutover(server), do: GenServer.call(server, :request_cutover)

  def request_cutover(server, expected_epoch),
    do: GenServer.call(server, {:request_cutover, expected_epoch})

  def complete_review(server, attrs), do: GenServer.call(server, {:review, attrs})
  def seal_disclosure(server, channels), do: GenServer.call(server, {:seal, channels})
  def attest_close(server, counsel_attrs), do: GenServer.call(server, {:close, counsel_attrs})

  # ── Callbacks ───────────────────────────────────────────────────────────────
  @impl true
  def init(opts) do
    wal_path = Keyword.get(opts, :wal_path)
    aod2_path = Keyword.get(opts, :aod2_path)

    state =
      case recover_from_wal(wal_path, aod2_path) do
        {:ok, recovered} ->
          {:ok, %{recovered | wal_path: wal_path, aod2_path: aod2_path}}

        :none ->
          {:ok,
           %__MODULE__{
             dossier_id: Keyword.fetch!(opts, :dossier_id),
             original_signatory: Keyword.fetch!(opts, :original_signatory),
             reviewing_executive: Keyword.get(opts, :reviewing_executive),
             assurance_principal: Keyword.get(opts, :assurance_principal),
             preservation_hold_active: Keyword.get(opts, :preservation_hold_active, false),
             worm_parity_verified: Keyword.get(opts, :worm_parity_verified, false),
             gdpr_art28_receipt_verified: Keyword.get(opts, :gdpr_art28_receipt_verified, false),
             key_exportable_verified: Keyword.get(opts, :key_exportable_verified, false),
             idp_fallback_tested: Keyword.get(opts, :idp_fallback_tested, false),
             source_graph_sha512: Keyword.get(opts, :source_graph_sha512),
             wal_path: wal_path,
             aod2_path: aod2_path
           }}

        {:error, _} = err ->
          err
      end

    case state do
      {:ok, s} ->
        persist_wal(s)
        {:ok, s}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:get_state, _from, state), do: {:reply, state, state}

  def handle_call({:hold, ref}, _from, %__MODULE__{phase: phase} = state)
      when phase in @mutable_phases do
    do_hold(ref, state)
  end

  def handle_call({:hold, ref, expected_epoch}, _from, %__MODULE__{phase: phase, lease_epoch: epoch} = state)
      when phase in @mutable_phases and expected_epoch === epoch do
    do_hold(ref, state)
  end

  def handle_call({:hold, _ref}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:hold, _ref, _expected_epoch}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call(:attempt_delete, _from, %__MODULE__{phase: phase} = state)
      when phase in @mutable_phases do
    do_attempt_delete(state)
  end

  def handle_call({:attempt_delete, expected_epoch}, _from, %__MODULE__{phase: phase, lease_epoch: epoch} = state)
      when phase in @mutable_phases and expected_epoch === epoch do
    do_attempt_delete(state)
  end

  def handle_call(:attempt_delete, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:attempt_delete, _expected_epoch}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:waiver, principal}, _from, %__MODULE__{phase: phase} = state)
      when phase in @mutable_phases do
    do_waiver(principal, state)
  end

  def handle_call({:waiver, principal, expected_epoch}, _from, %__MODULE__{phase: phase, lease_epoch: epoch} = state)
      when phase in @mutable_phases and expected_epoch === epoch do
    do_waiver(principal, state)
  end

  def handle_call({:waiver, _principal}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:waiver, _principal, _expected_epoch}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call(:request_teardown, _from, %__MODULE__{phase: phase} = state)
      when phase in @mutable_phases do
    do_request_teardown(state)
  end

  def handle_call({:request_teardown, expected_epoch}, _from, %__MODULE__{phase: phase, lease_epoch: epoch} = state)
      when phase in @mutable_phases and expected_epoch === epoch do
    do_request_teardown(state)
  end

  def handle_call(:request_teardown, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:request_teardown, _expected_epoch}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call(:request_cutover, _from, %__MODULE__{phase: phase} = state)
      when phase in @mutable_phases do
    do_request_cutover(state)
  end

  def handle_call({:request_cutover, expected_epoch}, _from, %__MODULE__{phase: phase, lease_epoch: epoch} = state)
      when phase in @mutable_phases and expected_epoch === epoch do
    do_request_cutover(state)
  end

  def handle_call(:request_cutover, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:request_cutover, _expected_epoch}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:review, attrs}, _from, %__MODULE__{phase: :OPEN} = state)
      when is_map(attrs) do
    with :ok <-
           RoleFence.validate_three_roles(
             state.original_signatory,
             Map.get(attrs, :reviewing_executive, state.reviewing_executive),
             Map.get(attrs, :assurance_principal, state.assurance_principal)
           ),
         :ok <- ExposureGate.check_ias_ordering(attrs),
         {:ok, _} <-
           ExposureGate.route_lease_classification(
             Map.get(attrs, :lease_class),
             Map.get(attrs, :accounting_standard)
           ),
         :ok <-
           ExposureGate.check_eu_switching_fee(
             Map.get(attrs, :now_utc),
             Map.get(attrs, :eu_switching_fee_minor),
             eu_switching_opts(attrs)
           ),
         :ok <- ExposureGate.check_bundle_exit_completeness(attrs),
         :ok <- ExposureGate.check_tax_and_credits(attrs) do
      next =
        state
        |> Map.put(
          :reviewing_executive,
          Map.get(attrs, :reviewing_executive, state.reviewing_executive)
        )
        |> Map.put(
          :assurance_principal,
          Map.get(attrs, :assurance_principal, state.assurance_principal)
        )
        |> Map.put(:phase, :REVIEWED)
        |> advance(:reviewed)

      persist_wal(next)
      {:reply, {:ok, next.lease_epoch}, next}
    else
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:review, _}, _from, %__MODULE__{phase: :OPEN} = state),
    do: {:reply, {:error, {0xE541, :invalid_review_attrs}}, state}

  def handle_call({:review, _}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call(
        {:seal, channels},
        _from,
        %__MODULE__{
          phase: :REVIEWED,
          original_signatory: orig,
          reviewing_executive: exec,
          assurance_principal: assurance
        } = state
      )
      when is_list(channels) and channels != [] and is_binary(orig) and is_binary(exec) and
             is_binary(assurance) do
    with :ok <- authorize_seal(state),
         :ok <-
           Enum.reduce_while(channels, :ok, fn c, :ok ->
             if is_map(c) do
               case DisclosureSealer.verify_no_vault_leak(c) do
                 :ok -> {:cont, :ok}
                 err -> {:halt, err}
               end
             else
               {:halt, {:error, {0xEA07, :invalid_channel_list}}}
             end
           end),
         {:ok, digest} <- DisclosureSealer.verify_cross_channel_lock(channels) do
      next =
        state
        |> Map.put(:source_graph_sha512, digest)
        |> Map.put(:phase, :DISCLOSURE_SEALED)
        |> advance(:disclosure_sealed)

      persist_wal(next)
      {:reply, {:ok, %{epoch: next.lease_epoch, source_graph_sha512: digest}}, next}
    else
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:seal, channels}, _from, %__MODULE__{phase: :REVIEWED} = state)
      when not is_list(channels) or channels == [],
      do: {:reply, {:error, {0xEA07, :invalid_channel_list}}, state}

  def handle_call({:seal, _}, _from, %__MODULE__{phase: :REVIEWED} = state),
    do: {:reply, {:error, {0xE541, :unauthorized_seal_roles}}, state}

  def handle_call({:seal, _}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  def handle_call({:close, counsel_attrs}, _from, %__MODULE__{phase: :DISCLOSURE_SEALED} = state) do
    with :ok <- RoleFence.check_human_opinion(counsel_attrs),
         :ok <- ExitSafetyGate.check_teardown(state),
         :ok <- ExitSafetyGate.check_cutover(state) do
      next =
        state
        |> Map.put(:phase, :CLOSED_ATTESTED)
        |> advance(:closed_attested)

      persist_wal(next)
      {:reply, {:ok, %{phase: :CLOSED_ATTESTED, epoch: next.lease_epoch}}, next}
    else
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call({:close, _}, _from, state),
    do: {:reply, {:error, {0xE546, :invalid_epoch_or_phase}}, state}

  # ── Persistence Helpers ─────────────────────────────────────────────────────
  defp authorize_seal(%__MODULE__{
         original_signatory: orig,
         reviewing_executive: exec,
         assurance_principal: assurance
       }) do
    RoleFence.validate_three_roles(orig, exec, assurance)
  end

  defp do_hold(ref, state) do
    next =
      state
      |> advance({:preservation_hold, ref})
      |> Map.put(:preservation_hold_active, true)

    persist_wal(next)
    {:reply, {:ok, next.lease_epoch}, next}
  end

  defp do_attempt_delete(state) do
    case ExitSafetyGate.check_destructive_op(state) do
      :ok ->
        next = advance(state, :delete_authorized)
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  defp do_waiver(principal, state) do
    case RoleFence.check_waiver(state.original_signatory, principal) do
      :ok ->
        next = advance(state, {:waiver_granted, principal})
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  defp do_request_teardown(state) do
    case ExitSafetyGate.check_teardown(state) do
      :ok ->
        next = advance(state, :teardown_cleared)
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  defp do_request_cutover(state) do
    case ExitSafetyGate.check_cutover(state) do
      :ok ->
        next = advance(state, :cutover_cleared)
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  defp advance(%__MODULE__{lease_epoch: e, history: h} = state, event) do
    %{state | lease_epoch: e + 1, history: [{e + 1, event} | h]}
  end

  defp persist_wal(%__MODULE__{wal_path: nil}), do: :ok

  defp persist_wal(%__MODULE__{wal_path: wal_path, aod2_path: aod2_path, lease_epoch: epoch} = s) do
    payload = :erlang.term_to_binary(%{s | wal_path: nil, aod2_path: nil})
    footer = WireCodec.encode_aod2_footer(payload, epoch)
    envelope = footer <> payload

    # Commit the mirror AOD2 footer first so a crash before the WAL rename leaves
    # a complete, self-authenticated WAL envelope at the previous epoch instead of
    # a permanently wedged mismatch.
    if aod2_path do
      atomic_write!(aod2_path, footer)
    end

    atomic_write!(wal_path, envelope)
    :ok
  end

  defp atomic_write!(path, bin) do
    dir = Path.dirname(path)
    File.mkdir_p!(dir)
    tmp = "#{path}.tmp.#{:erlang.unique_integer([:positive, :monotonic])}"

    try do
      {:ok, io} = :file.open(tmp, [:write, :raw, :binary])

      try do
        :ok = :file.write(io, bin)
        :ok = :file.sync(io)
      after
        _ = :file.close(io)
      end

      File.rename!(tmp, path)
      fsync_dir_best_effort(dir)
      :ok
    rescue
      e ->
        _ = File.rm(tmp)
        reraise e, __STACKTRACE__
    end
  end

  defp fsync_dir_best_effort(dir) do
    case :file.open(dir, [:read, :raw, :directory]) do
      {:ok, fd} ->
        try do
          case :file.sync(fd) do
            :ok ->
              :ok

            {:error, reason} when reason in [:einval, :erofs, :ebadf, :enotsup] ->
              :ok

            {:error, _reason} ->
              Logger.warning("sync_dir failed")
          end
        after
          _ = :file.close(fd)
        end

      {:error, _} ->
        :ok
    end

    :ok
  end

  defp recover_from_wal(nil, _aod2_path), do: :none

  defp recover_from_wal(wal_path, aod2_path) do
    case File.read(wal_path) do
      {:ok, <<@aod2_magic, _::binary-size(4_792), payload::binary>> = envelope} ->
        <<embedded_footer::binary-size(@aod2_footer_bytes), ^payload::binary>> = envelope

        with {:ok, wal_epoch} <- verify_aod2_footer(embedded_footer, payload),
             {:ok, term} <- safe_decode_wal(payload),
             :ok <- verify_aod2_epoch(wal_epoch, term.lease_epoch),
             :ok <- verify_aod2_mirror(payload, wal_epoch, aod2_path) do
          {:ok, term}
        end

      {:ok, raw_bin} ->
        with {:ok, aod2_epoch} <- verify_aod2_if_present(raw_bin, aod2_path),
             {:ok, term} <- safe_decode_wal(raw_bin),
             :ok <- verify_aod2_epoch(aod2_epoch, term.lease_epoch) do
          {:ok, term}
        end

      {:error, :enoent} ->
        if is_binary(aod2_path) and File.exists?(aod2_path) do
          {:error, {0xE503, :missing_wal_with_existing_aod2}}
        else
          :none
        end

      {:error, _reason} ->
        {:error, {0xE503, :corrupt_wal}}
    end
  end

  defp safe_decode_wal(bin) do
    case :erlang.binary_to_term(bin, [:safe]) do
      %__MODULE__{} = state -> {:ok, state}
      _ -> {:error, {0xE503, :corrupt_wal}}
    end
  rescue
    ArgumentError -> {:error, {0xE503, :corrupt_wal}}
  end

  defp verify_aod2_footer(
         <<@aod2_magic, epoch::unsigned-big-64, digest::binary-size(64),
           pad::binary-size(@aod2_pad_bytes)>>,
         payload
       ) do
    computed = :crypto.hash(:sha512, payload)

    cond do
      pad != @zero_pad ->
        {:error, {0xE503, :wal_aod2_nonzero_padding}}

      not :crypto.hash_equals(computed, digest) ->
        {:error, {0xE503, :wal_aod2_digest_mismatch}}

      true ->
        {:ok, epoch}
    end
  end

  defp verify_aod2_footer(_bad_footer, _payload),
    do: {:error, {0xE503, :wal_aod2_digest_mismatch}}

  defp verify_aod2_mirror(_payload, _wal_epoch, nil), do: :ok

  defp verify_aod2_mirror(payload, wal_epoch, aod2_path) do
    case File.read(aod2_path) do
      {:ok,
       <<@aod2_magic, mirror_epoch::unsigned-big-64, mirror_digest::binary-size(64),
         mirror_pad::binary-size(@aod2_pad_bytes)>>} ->
        cond do
          mirror_pad != @zero_pad ->
            {:error, {0xE503, :wal_aod2_nonzero_padding}}

          mirror_epoch == wal_epoch ->
            computed = :crypto.hash(:sha512, payload)

            if :crypto.hash_equals(computed, mirror_digest) do
              :ok
            else
              {:error, {0xE503, :wal_aod2_digest_mismatch}}
            end

          # Crash between committing the mirror AOD2 footer (wal_epoch + 1) and
          # renaming the WAL envelope (wal_epoch): recover the committed envelope
          # and let init/1 re-sync the mirror file.
          # LIMITATION (J06): The uncommitted wal_epoch + 1 payload is not stored
          # in the mirror footer yet (until phase 1 payload-in-mirror), so the
          # mirror digest cannot be recomputed here to verify it against the
          # pre-crash payload; we can only check shape, non-zero, and distinctness
          # from the wal_epoch payload digest.
          mirror_epoch == wal_epoch + 1 ->
            computed = :crypto.hash(:sha512, payload)

            if byte_size(mirror_digest) == 64 and mirror_digest != @zero_digest and
                 not :crypto.hash_equals(computed, mirror_digest) do
              :ok
            else
              {:error, {0xE503, :wal_aod2_digest_mismatch}}
            end

          true ->
            {:error, {0xE503, :wal_aod2_epoch_mismatch}}
        end

      {:ok, _bad_footer} ->
        {:error, {0xE503, :wal_aod2_digest_mismatch}}

      {:error, :enoent} ->
        {:error, {0xE503, :wal_aod2_missing}}

      {:error, _reason} ->
        {:error, {0xE503, :wal_aod2_digest_mismatch}}
    end
  end

  defp verify_aod2_if_present(_wal_bin, nil), do: {:ok, :unconfigured}

  defp verify_aod2_if_present(wal_bin, aod2_path) do
    case File.read(aod2_path) do
      {:ok, footer} -> verify_aod2_footer(footer, wal_bin)
      {:error, :enoent} -> {:error, {0xE503, :wal_aod2_missing}}
      {:error, _reason} -> {:error, {0xE503, :wal_aod2_digest_mismatch}}
    end
  end

  defp verify_aod2_epoch(:unconfigured, _lease_epoch), do: :ok
  defp verify_aod2_epoch(epoch, epoch), do: :ok

  defp verify_aod2_epoch(_aod2_epoch, _lease_epoch),
    do: {:error, {0xE503, :wal_aod2_epoch_mismatch}}

  defp eu_switching_opts(attrs) do
    []
    |> maybe_put_opt(attrs, :early_termination_penalty_minor)
    |> maybe_put_opt(attrs, :recital_89_proportionality_verified)
  end

  defp maybe_put_opt(opts, attrs, key) do
    if Map.has_key?(attrs, key) do
      Keyword.put(opts, key, Map.get(attrs, key))
    else
      opts
    end
  end
end
