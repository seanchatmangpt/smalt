defmodule ExposureLens.DossierServer do
  @moduledoc """
  Serialized single-writer FSM (`wip_ceiling = 1`, `0xE54B`) owning dossier state,
  monotonic `lease_epoch`, preservation hold freeze (`0xEA12`), and WAL/AOD2
  crash-recovery persistence.

  Every refusal leaves `lease_epoch` unchanged (`+0`).
  """

  use GenServer

  alias ExposureLens.{
    DisclosureSealer,
    ExitSafetyGate,
    ExposureGate,
    RoleFence,
    WireCodec
  }

  @type phase :: :OPEN | :REVIEWED | :DISCLOSURE_SEALED | :CLOSED_ATTESTED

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
  def attempt_delete(server), do: GenServer.call(server, :attempt_delete)
  def attempt_waiver(server, principal), do: GenServer.call(server, {:waiver, principal})
  def request_teardown(server), do: GenServer.call(server, :request_teardown)
  def request_cutover(server), do: GenServer.call(server, :request_cutover)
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

  def handle_call({:hold, ref}, _from, state) do
    next =
      state
      |> advance({:preservation_hold, ref})
      |> Map.put(:preservation_hold_active, true)

    persist_wal(next)
    {:reply, {:ok, next.lease_epoch}, next}
  end

  def handle_call(:attempt_delete, _from, state) do
    case ExitSafetyGate.check_destructive_op(state) do
      :ok ->
        next = advance(state, :delete_authorized)
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call({:waiver, principal}, _from, state) do
    case RoleFence.check_waiver(state.original_signatory, principal) do
      :ok ->
        next = advance(state, {:waiver_granted, principal})
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call(:request_teardown, _from, state) do
    case ExitSafetyGate.check_teardown(state) do
      :ok ->
        next = advance(state, :teardown_cleared)
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call(:request_cutover, _from, state) do
    case ExitSafetyGate.check_cutover(state) do
      :ok ->
        next = advance(state, :cutover_cleared)
        persist_wal(next)
        {:reply, {:ok, next.lease_epoch}, next}

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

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
             Map.get(attrs, :eu_switching_fee_minor)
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

  def handle_call({:seal, channels}, _from, %__MODULE__{phase: :REVIEWED} = state)
      when is_list(channels) do
    with :ok <-
           RoleFence.validate_three_roles(
             state.original_signatory,
             state.reviewing_executive,
             state.assurance_principal
           ),
         :ok <-
           Enum.reduce_while(channels, :ok, fn c, :ok ->
             case DisclosureSealer.verify_no_vault_leak(c) do
               :ok -> {:cont, :ok}
               err -> {:halt, err}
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

  def handle_call({:seal, _}, _from, %__MODULE__{phase: :REVIEWED} = state),
    do: {:reply, {:error, {0xEA07, :invalid_channel_list}}, state}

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
  defp advance(%__MODULE__{lease_epoch: e, history: h} = state, event) do
    %{state | lease_epoch: e + 1, history: [{e + 1, event} | h]}
  end

  defp persist_wal(%__MODULE__{wal_path: nil}), do: :ok

  defp persist_wal(%__MODULE__{wal_path: wal_path, aod2_path: aod2_path, lease_epoch: epoch} = s) do
    bin = :erlang.term_to_binary(%{s | wal_path: nil, aod2_path: nil})
    atomic_write!(wal_path, bin)

    if aod2_path do
      footer = WireCodec.encode_aod2_footer(bin, epoch)
      atomic_write!(aod2_path, footer)
    end

    :ok
  end

  defp atomic_write!(path, bin) do
    File.mkdir_p!(Path.dirname(path))
    tmp = "#{path}.tmp.#{:erlang.unique_integer([:positive, :monotonic])}"

    try do
      File.write!(tmp, bin)
      File.rename!(tmp, path)
    rescue
      e ->
        _ = File.rm(tmp)
        reraise e, __STACKTRACE__
    end
  end

  defp recover_from_wal(nil, _aod2_path), do: :none

  defp recover_from_wal(wal_path, aod2_path) do
    case File.read(wal_path) do
      {:ok, bin} ->
        with {:ok, aod2_epoch} <- verify_aod2_if_present(bin, aod2_path),
             {:ok, term} <- safe_decode_wal(bin),
             :ok <- verify_aod2_epoch(aod2_epoch, term.lease_epoch) do
          {:ok, term}
        end

      {:error, :enoent} ->
        :none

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

  defp verify_aod2_if_present(_wal_bin, nil), do: {:ok, :unconfigured}

  defp verify_aod2_if_present(wal_bin, aod2_path) do
    case File.read(aod2_path) do
      {:ok,
       <<"AOD2\0\0\0\0", epoch::unsigned-big-64, digest::binary-size(64),
         pad::binary-size(4_720)>>} ->
        computed = :crypto.hash(:sha512, wal_bin)

        cond do
          pad != :binary.copy(<<0>>, 4_720) ->
            {:error, {0xE503, :wal_aod2_nonzero_padding}}

          not :crypto.hash_equals(computed, digest) ->
            {:error, {0xE503, :wal_aod2_digest_mismatch}}

          true ->
            {:ok, epoch}
        end

      {:ok, _bad_footer} ->
        {:error, {0xE503, :wal_aod2_digest_mismatch}}

      {:error, :enoent} ->
        {:error, {0xE503, :wal_aod2_missing}}

      {:error, _reason} ->
        {:error, {0xE503, :wal_aod2_digest_mismatch}}
    end
  end

  defp verify_aod2_epoch(:unconfigured, _lease_epoch), do: :ok
  defp verify_aod2_epoch(epoch, epoch), do: :ok

  defp verify_aod2_epoch(_aod2_epoch, _lease_epoch),
    do: {:error, {0xE503, :wal_aod2_epoch_mismatch}}
end
