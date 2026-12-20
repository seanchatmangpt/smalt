defmodule Smalt.AutonomicLoop do
  @moduledoc """
  Canonical v26.12.19 closed 5-stage autonomic cybernetic loop adapter
  (`OCEL 2.0` observe -> `0.20.3` edge / `AOSL` blackboard -> receipt).

  Pure Elixir with zero external dependencies and zero raising conversions.

  ## Stages (`u8`)

    1. `Sense(OCEL2)` (`1`)
    2. `Plan(HTN-FOND/POWL2)` (`2`)
    3. `Admit(Kappa/Lease)` (`3`)
    4. `Actuate(A2A/MCP)` (`4`)
    5. `Receipt(Feedback)` (`5`)

  ## KappaVerdict (`u8`)

    * `Admit` (`1`)
    * `Refuse` (`2`)
    * `Partial` (`3`)

  ## Refusal codes (existing `RefusalCode` variants only)

    * `0xE501` — `E501BadEnvelope`
    * `0xE546` — `E546StaleOrDestroyedEpoch`
    * `0xE547` — `E547BrokenCausalLink`
    * `0xE812` — `E812IfrRefusal`
    * `0xEB0A` — `EB0AEdgeTransportViolation`
    * `0xEB10` — `EB10BlackboardAlignment`

  ## Standing ceiling

    * `standing`: `:PARTIAL_ALIVE`
    * `ga_eligible`: `false`
    * `release_face_mode`: `"PAPER_FIRST_PRIVATE_IMPL"`
    * `foss_steward_exemption_claimed`: `false`
  """

  @stage_sense 1
  @stage_plan 2
  @stage_admit 3
  @stage_actuate 4
  @stage_receipt 5

  @kappa_admit 1
  @kappa_refuse 2
  @kappa_partial 3

  @e501_bad_envelope 0xE501
  @e546_stale_or_destroyed_epoch 0xE546
  @e547_broken_causal_link 0xE547
  @e812_ifr_refusal 0xE812
  @eb0a_edge_transport_violation 0xEB0A
  @eb10_blackboard_alignment 0xEB10

  @u64_max 0xFFFF_FFFF_FFFF_FFFF
  @tls_profile "0.20.3"
  @release_face_mode "PAPER_FIRST_PRIVATE_IMPL"

  @stages %{
    @stage_sense => :sense,
    @stage_plan => :plan,
    @stage_admit => :admit,
    @stage_actuate => :actuate,
    @stage_receipt => :receipt
  }

  @kappa_verdicts %{
    @kappa_admit => :admit,
    @kappa_refuse => :refuse,
    @kappa_partial => :partial
  }

  @refusal_codes %{
    @e501_bad_envelope => :E501BadEnvelope,
    @e546_stale_or_destroyed_epoch => :E546StaleOrDestroyedEpoch,
    @e547_broken_causal_link => :E547BrokenCausalLink,
    @e812_ifr_refusal => :E812IfrRefusal,
    @eb0a_edge_transport_violation => :EB0AEdgeTransportViolation,
    @eb10_blackboard_alignment => :EB10BlackboardAlignment
  }

  @typedoc "Stage index in `1..5`."
  @type stage :: 1..5

  @typedoc "Kappa admission verdict in `1..3`."
  @type kappa_verdict :: 1..3

  @typedoc "Canonical 16-bit refusal code from existing `RefusalCode` variants."
  @type refusal_code :: 0xE501 | 0xE546 | 0xE547 | 0xE812 | 0xEB0A | 0xEB10

  @typedoc "Typed refusal tuple."
  @type refusal :: {:error, refusal_code()}

  @typedoc "Loop receipt emitted at stage 5 (`Receipt(Feedback)`)."
  @type receipt :: %{
          stage: 5,
          epoch: pos_integer(),
          next_epoch: pos_integer() | nil,
          ocel_event_id: String.t(),
          ocel_event_type: String.t(),
          tls_profile: String.t(),
          standing: :PARTIAL_ALIVE,
          ga_eligible: false,
          release_face_mode: String.t(),
          foss_steward_exemption_claimed: false
        }

  @doc "Stage map (`1..5` -> symbolic stage name)."
  @spec stages() :: %{stage() => atom()}
  def stages, do: @stages

  @doc "Kappa verdict map (`1..3` -> symbolic verdict)."
  @spec kappa_verdicts() :: %{kappa_verdict() => atom()}
  def kappa_verdicts, do: @kappa_verdicts

  @doc "Existing `RefusalCode` map (`0xExxx` integer -> variant atom)."
  @spec refusal_codes() :: %{refusal_code() => atom()}
  def refusal_codes, do: @refusal_codes

  @doc "Resolves a refusal integer code to its existing `RefusalCode` variant atom."
  @spec refusal_name(term()) :: {:ok, atom()} | {:error, 0xE501}
  def refusal_name(code) when is_integer(code) do
    case Map.fetch(@refusal_codes, code) do
      {:ok, name} -> {:ok, name}
      :error -> {:error, @e501_bad_envelope}
    end
  end

  def refusal_name(_other), do: {:error, @e501_bad_envelope}

  @doc "Standing ceiling for this adapter (`:PARTIAL_ALIVE`)."
  @spec standing() :: :PARTIAL_ALIVE
  def standing, do: :PARTIAL_ALIVE

  @doc "GA eligibility status (`false`)."
  @spec ga_eligible?() :: false
  def ga_eligible?, do: false

  @doc "Release face mode (`\"PAPER_FIRST_PRIVATE_IMPL\"`)."
  @spec release_face_mode() :: String.t()
  def release_face_mode, do: @release_face_mode

  @doc "FOSS steward exemption claim flag (`false`)."
  @spec foss_steward_exemption_claimed?() :: false
  def foss_steward_exemption_claimed?, do: false

  @doc "Outer TLS edge profile identifier (`\"0.20.3\"`)."
  @spec tls_profile() :: String.t()
  def tls_profile, do: @tls_profile

  @doc "Contract posture descriptor for the closed 5-stage autonomic loop."
  @spec contract_posture() :: map()
  def contract_posture do
    %{
      stages: @stages,
      kappa_verdicts: @kappa_verdicts,
      refusal_codes: @refusal_codes,
      tls_profile: @tls_profile,
      standing: :PARTIAL_ALIVE,
      ga_eligible: false,
      release_face_mode: @release_face_mode,
      foss_steward_exemption_claimed: false
    }
  end

  @doc """
  Exact fail-closed 5-stage transition law:

    1. `from_stage not in 1..5` or `to_stage not in 1..5` -> `{:error, 0xE547}`
    2. `kappa not in 1..3` -> `{:error, 0xE501}`
    3. `from_epoch == 0` or `to_epoch == 0` (or outside `1..u64_max`) -> `{:error, 0xE546}`
    4. `from_stage == 5` and `to_stage == 1` -> requires `to_epoch == from_epoch + 1`
       without `u64` overflow, else `{:error, 0xE546}`
    5. `to_stage == from_stage + 1` -> requires `to_epoch == from_epoch` (else `{:error, 0xE546}`),
       and when `from_stage == 3` and `to_stage == 4` and `kappa != 1`, returns `{:error, 0xE812}`
    6. Any other transition -> `{:error, 0xE547}`
  """
  @spec validate_transition(term(), term(), term(), term(), term()) :: :ok | refusal()
  def validate_transition(from_stage, to_stage, from_epoch, to_epoch, kappa) do
    cond do
      not valid_stage?(from_stage) or not valid_stage?(to_stage) ->
        {:error, @e547_broken_causal_link}

      not valid_kappa?(kappa) ->
        {:error, @e501_bad_envelope}

      not valid_nonzero_u64?(from_epoch) or not valid_nonzero_u64?(to_epoch) ->
        {:error, @e546_stale_or_destroyed_epoch}

      from_stage == @stage_receipt and to_stage == @stage_sense ->
        if from_epoch < @u64_max and to_epoch == from_epoch + 1 do
          :ok
        else
          {:error, @e546_stale_or_destroyed_epoch}
        end

      to_stage == from_stage + 1 ->
        cond do
          to_epoch != from_epoch ->
            {:error, @e546_stale_or_destroyed_epoch}

          from_stage == @stage_admit and to_stage == @stage_actuate and kappa != @kappa_admit ->
            {:error, @e812_ifr_refusal}

          true ->
            :ok
        end

      true ->
        {:error, @e547_broken_causal_link}
    end
  end

  @doc "Alias for `validate_transition/5` matching the specification symbol name."
  @spec validate_loop_transition(term(), term(), term(), term(), term()) :: :ok | refusal()
  def validate_loop_transition(from_stage, to_stage, from_epoch, to_epoch, kappa) do
    validate_transition(from_stage, to_stage, from_epoch, to_epoch, kappa)
  end

  @doc """
  Validates an incoming `OCEL 2.0` observation event map before entering stage 1 (`Sense`).

  Requires non-empty binary `"id"` and `"type"` keys, and when `"relationships"` is
  present, requires a list of maps with binary `"objectId"`. Returns `:ok` or
  `{:error, 0xE501}`.
  """
  @spec validate_ocel_observation(term()) :: :ok | {:error, 0xE501}
  def validate_ocel_observation(%{"id" => id, "type" => type} = event) do
    if non_blank_binary?(id) and non_blank_binary?(type) do
      case Map.fetch(event, "relationships") do
        :error ->
          :ok

        {:ok, rels} when is_list(rels) ->
          if Enum.all?(rels, &valid_ocel_relationship?/1) do
            :ok
          else
            {:error, @e501_bad_envelope}
          end

        {:ok, _other} ->
          {:error, @e501_bad_envelope}
      end
    else
      {:error, @e501_bad_envelope}
    end
  end

  def validate_ocel_observation(_other), do: {:error, @e501_bad_envelope}

  @doc """
  Enforces the `0.20.3` outer TLS termination gate (`0xEB0A`) followed by 64-byte
  `AOSL` Arrow Blackboard alignment validation (`0xEB10`).

  Outer TLS violation (`outer_tls_terminated != true`) takes precedence over a
  malformed `AOSL` header.
  """
  @spec admit_edge(term(), term()) :: :ok | {:error, 0xEB0A | 0xEB10}
  def admit_edge(true, aosl_header) do
    if valid_aosl_header?(aosl_header) do
      :ok
    else
      {:error, @eb10_blackboard_alignment}
    end
  end

  def admit_edge(_outer_tls_terminated, _aosl_header),
    do: {:error, @eb0a_edge_transport_violation}

  @doc """
  Executes one closed `OCEL 2.0` observe -> `0.20.3` edge -> receipt cycle across
  stages `1 -> 2 -> 3 -> 4 -> 5` at a single epoch.

  Required keys in `input` map:
    * `:epoch` — positive `u64` integer
    * `:ocel_event` — `OCEL 2.0` event map
    * `:kappa` — `KappaVerdict` (`1..3`)
    * `:outer_tls_terminated` — boolean (`true` required for `0.20.3` edge)
    * `:aosl_header` — 64-byte `AOSL` wire binary or header map
  """
  @spec run_cycle(term()) :: {:ok, receipt()} | refusal()
  def run_cycle(%{
        epoch: epoch,
        ocel_event: ocel_event,
        kappa: kappa,
        outer_tls_terminated: outer_tls_terminated,
        aosl_header: aosl_header
      }) do
    with :ok <- validate_ocel_observation(ocel_event),
         :ok <- validate_transition(@stage_sense, @stage_plan, epoch, epoch, kappa),
         :ok <- validate_transition(@stage_plan, @stage_admit, epoch, epoch, kappa),
         :ok <- admit_edge(outer_tls_terminated, aosl_header),
         :ok <- validate_transition(@stage_admit, @stage_actuate, epoch, epoch, kappa),
         :ok <- validate_transition(@stage_actuate, @stage_receipt, epoch, epoch, kappa) do
      next_epoch = if epoch < @u64_max, do: epoch + 1, else: nil

      {:ok,
       %{
         stage: @stage_receipt,
         epoch: epoch,
         next_epoch: next_epoch,
         ocel_event_id: Map.get(ocel_event, "id"),
         ocel_event_type: Map.get(ocel_event, "type"),
         tls_profile: @tls_profile,
         standing: :PARTIAL_ALIVE,
         ga_eligible: false,
         release_face_mode: @release_face_mode,
         foss_steward_exemption_claimed: false
       }}
    end
  end

  def run_cycle(_other), do: {:error, @e501_bad_envelope}

  @doc """
  Validates the feedback boundary (`5 -> 1`) from a stage-5 receipt into `next_epoch`.
  """
  @spec close_cycle(term(), term()) :: {:ok, pos_integer()} | refusal()
  def close_cycle(%{stage: from_stage, epoch: from_epoch} = receipt, next_epoch) do
    if valid_receipt_ceiling?(receipt) do
      with :ok <-
             validate_transition(from_stage, @stage_sense, from_epoch, next_epoch, @kappa_admit) do
        {:ok, next_epoch}
      end
    else
      {:error, @e501_bad_envelope}
    end
  end

  def close_cycle(_other, _next_epoch), do: {:error, @e501_bad_envelope}

  defp valid_stage?(stage), do: is_integer(stage) and stage >= @stage_sense and stage <= @stage_receipt

  defp valid_kappa?(kappa), do: is_integer(kappa) and kappa >= @kappa_admit and kappa <= @kappa_partial

  defp valid_nonzero_u64?(epoch), do: is_integer(epoch) and epoch >= 1 and epoch <= @u64_max

  defp non_blank_binary?(value) when is_binary(value) do
    String.valid?(value) and String.trim(value) != ""
  end

  defp non_blank_binary?(_other), do: false

  defp valid_ocel_relationship?(%{"objectId" => oid}), do: non_blank_binary?(oid)

  defp valid_ocel_relationship?(_other), do: false

  defp valid_receipt_ceiling?(receipt) do
    Map.get(receipt, :standing, :PARTIAL_ALIVE) == :PARTIAL_ALIVE and
      Map.get(receipt, :ga_eligible, false) == false and
      Map.get(receipt, :release_face_mode, @release_face_mode) == @release_face_mode and
      Map.get(receipt, :foss_steward_exemption_claimed, false) == false and
      Map.get(receipt, :tls_profile, @tls_profile) == @tls_profile
  end

  defp valid_aosl_header?(
         <<"AOSL", 1::little-unsigned-32, offset_bytes::little-unsigned-64,
           payload_len::little-unsigned-64, 64::little-unsigned-64, 0::256>>
       ) do
    rem(offset_bytes, 64) == 0 and payload_len > 0 and offset_bytes + payload_len <= @u64_max
  end

  defp valid_aosl_header?(%{
         magic: "AOSL",
         flags: 1,
         offset_bytes: offset_bytes,
         payload_len: payload_len,
         alignment_bytes: 64,
         reserved: <<0::256>>
       })
       when is_integer(offset_bytes) and offset_bytes >= 0 and offset_bytes <= @u64_max and
              rem(offset_bytes, 64) == 0 and
              is_integer(payload_len) and payload_len > 0 and payload_len <= @u64_max and
              offset_bytes + payload_len <= @u64_max do
    true
  end

  defp valid_aosl_header?(_other), do: false
end
