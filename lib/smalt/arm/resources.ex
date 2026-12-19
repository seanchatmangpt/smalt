defmodule Smalt.Arm.ResourceHealth do
  @moduledoc """
  Azure Resource Health parity face (wave-6 lane w6bm, v26.10.20).
  Computed honestly from the real :smalt_resources store:
  existing row -> Available (synthetic-Available: the emulator has no
  outage signal - never a fabricated outage); unknown resource ->
  {:error, :not_found} (real parity 404).
  Transitions are NEVER synthesized: record_transition/4 is public so
  witnesses/tests driving a real state change can record one; history
  lives in :smalt_arm_health ETS (:heir 3-tuple, init owner - shadow
  table law).
  Wire helpers status_wire/1 and history_wire/1 are public for the
  post-split router mount; router patch staged at
  tmp/w6bm_router_patch.md (ROUTER HOLD respected).
  Emulator boundary: health is synthetic-Available by construction.
  """
  @table :smalt_arm_health
  @states ~w(Available Degraded Unavailable)
  def table, do: @table

  def availability_statuses(sub, rg, provider_type, res_name) do
    pt = strip_rh_suffix(provider_type)

    case find_resource(sub, rg, pt, res_name) do
      {:ok, id, _row} -> {:ok, [current(id)]}
      :error -> {:error, :not_found}
    end
  end

  def history(sub, rg, provider_type, res_name) do
    case find_resource(sub, rg, strip_rh_suffix(provider_type), res_name) do
      {:ok, id, _row} -> lookup_history(id)
      :error -> []
    end
  end

  def record_transition(sub, rg, provider_type, res_name, state, reason \\ "OperatorInitiated") do
    pt = strip_rh_suffix(provider_type)

    with {:ok, id, _row} <- find_resource(sub, rg, pt, res_name),
         :ok <- valid_state?(state) do
      ensure_table()
      rec = %{
        "availabilityState" => state,
        "summary" => reason,
        "reasonType" => reason,
        "occurredTime" => now_iso(),
        "resourceId" => id
      }

      key = {id, :erlang.unique_integer([:positive])}
      :ets.insert(@table, {key, rec})
      {:ok, rec}
    else
      :error -> {:error, :not_found}
      err -> err
    end
  end

  def status_wire(rec) do
    %{
      "availabilityState" => rec["availabilityState"],
      "summary" => rec["summary"],
      "reasonType" => rec["reasonType"],
      "occurredTime" => rec["occurredTime"],
      "id" => "#{rec["resourceId"]}/providers/Microsoft.ResourceHealth/availabilityStatuses/current"
    }
  end

  def history_wire(recs), do: Enum.map(recs, &status_wire/1)

  # --- internals ------------------------------------------------------------

  defp strip_rh_suffix(pt) do
    case :binary.split(pt, "/providers/Microsoft.ResourceHealth") do
      [head | _] -> head
      _ -> pt
    end
  end

  defp find_resource(sub, rg, provider_type, res_name) do
    prefix =
      String.downcase(
        "/subscriptions/#{sub}/resourceGroups/#{rg}/providers/#{provider_type}/"
      )

    name_l = String.downcase(res_name)

    case Smalt.Store.list_prefix(:smalt_resources, prefix) do
      [] ->
        :error

      rows ->
        match =
          Enum.find(rows, fn row ->
            is_map(row) and is_binary(row["name"]) and
              String.downcase(row["name"]) == name_l
          end)

        case match do
          nil -> :error
          row -> {:ok, prefix <> row["name"], row}
        end
    end
  end

  defp current(id) do
    case lookup_history(id) do
      [] -> synthetic_available(id)
      [latest | _] -> latest
    end
  end

  defp lookup_history(id) do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.map(fn {_k, rec} -> rec end)
    |> Enum.filter(fn rec -> is_map(rec) and rec["resourceId"] == id end)
    |> Enum.sort_by(fn rec -> rec["occurredTime"] end)
    |> Enum.reverse()
  end

  defp synthetic_available(id) do
    %{
      "availabilityState" => "Available",
      "summary" => "Emulated resource is healthy (synthetic-Available).",
      "reasonType" => "EmulatorSynthetic",
      "occurredTime" => epoch_iso(),
      "resourceId" => id
    }
  end

  defp valid_state?(state) when state in @states, do: :ok

  defp valid_state?(_),
    do: {:error, {:invalid_state, "state must be Available | Degraded | Unavailable"}}

  defp ensure_table do
    if :ets.info(@table) == :undefined do
      try do
        :ets.new(@table, [
          :set,
          :public,
          :named_table,
          {:heir, Process.whereis(:init), []},
          read_concurrency: true,
          write_concurrency: true
        ])
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  defp now_iso do
    DateTime.utc_now() |> DateTime.to_iso8601()
  end

  defp epoch_iso, do: "1970-01-01T00:00:00Z"
end

defmodule Smalt.Arm.ResourceProviders do
  @moduledoc """
  ARM resource-provider faces (wave-6 lane w6ac, v26.10.20).

  Every namespace smalt's ARM actually serves (seeded from
  `Smalt.Registry.admitted_resource_types/0` — no invented namespaces)
  renders as a provider with `registrationState` and its resource types
  with their latest admitted api-version (KD-78 lattice,
  `Smalt.Registry.latest_version/1`).

  Registration faces:

  - `register/1` / `unregister/1` return the record in the transitional
    state (`"Registering"`/`"Unregistering"`); the terminal state
    (`"Registered"`/`"Unregistered"`) surfaces on the NEXT read
    (`provider/1`, `providers_wire/0`) — immediate-transition emulation of
    real ARM's async RP registration. No timers, no Process.sleep.
  - Unknown namespace → `{:error, :invalid_namespace}` (wire face 400
    `InvalidResourceNamespace`; router patch staged in
    `tmp/w6ac_router_patch.md` — ROUTER HOLD respected).
  """

  @table :smalt_arm_providers

  @type state :: :registered | :unregistered | :registering | :unregistering
  @type provider_record :: %{namespace: String.t(), state: state(), resource_types: [String.t()]}

  @spec providers() :: [provider_record()]
  def providers do
    ensure_seeded()
    Enum.map(:ets.tab2list(@table), fn {_ns, rec} -> rec end)
  end

  @spec provider(String.t()) :: {:ok, provider_record()} | {:error, :not_found}
  def provider(ns) when is_binary(ns) do
    ensure_seeded()

    case :ets.lookup(@table, ns) do
      [{^ns, rec}] ->
        rec = advance(rec)
        :ets.insert(@table, {ns, rec})
        {:ok, rec}

      [] ->
        {:error, :not_found}
    end
  end

  def register(ns) when is_binary(ns) do
    ensure_seeded()
    transition_to(ns, :registering)
  end

  def unregister(ns) when is_binary(ns) do
    ensure_seeded()
    transition_to(ns, :unregistering)
  end

  defp transition_to(ns, transitional) do
    case :ets.lookup(@table, ns) do
      [{^ns, rec}] ->
        :ets.insert(@table, {ns, %{rec | state: transitional}})
        {:ok, %{rec | state: transitional}}

      [] ->
        {:error, :invalid_namespace}
    end
  end

  defp advance(%{state: s} = rec) when s == :registering do
    %{rec | state: :registered}
  end

  defp advance(%{state: s} = rec) when s == :unregistering do
    %{rec | state: :unregistered}
  end

  defp advance(rec), do: rec

  # -- Wire-format helpers (public; post-split router patch is ~3 lines) -------

  @doc """
  Wire record for a provider: %{namespace, registrationState, resourceTypes:
  [%{resourceType, apiVersions}]} — resourceType path is everything after the
  namespace segment.
  """
  @spec provider_wire(provider_record()) :: map()
  def provider_wire(rec) do
    rts =
      rec.resource_types
      |> Enum.map(fn type ->
        path = type |> String.split("/", parts: 2) |> Enum.at(1)
        %{"resourceType" => path, "apiVersions" => [Smalt.Registry.latest_version(type)]}
      end)
      |> Enum.sort_by(& &1["resourceType"])

    %{
      "namespace" => rec.namespace,
      "registrationState" => state_wire(rec.state),
      "resourceTypes" => rts
    }
  end

  @doc """
  GET /subscriptions/{sub}/providers body — %{"value" => [wire...]}, skipping
  unregistered providers (real-ARM default filter). Applies the
  read-triggered transition like any other read.
  """
  @spec providers_wire() :: %{optional(String.t()) => [map()]}
  def providers_wire do
    %{
      "value" =>
        providers()
        |> Enum.map(fn rec ->
          rec = advance(rec)
          :ets.insert(@table, {rec.namespace, rec})
          rec
        end)
        |> Enum.filter(fn rec -> rec.state in [:registered, :registering] end)
        |> Enum.map(&provider_wire/1)
        |> Enum.sort_by(& &1["namespace"])
    }
  end

  @doc "Typed error body for {:error, :invalid_namespace}: 400 InvalidResourceNamespace."
  @spec invalid_namespace_error(String.t()) :: map()
  def invalid_namespace_error(ns) do
    %{
      "error" => %{
        "code" => "InvalidResourceNamespace",
        "message" => "Resource provider namespace '#{ns}' is not served by this resource manager."
      }
    }
  end

  defp state_wire(:registered), do: "Registered"
  defp state_wire(:unregistered), do: "Unregistered"
  defp state_wire(:registering), do: "Registering"
  defp state_wire(:unregistering), do: "Unregistering"

  defp ensure_seeded do
    case :ets.info(@table) do
      :undefined ->
        created? =
          try do
            :ets.new(@table, [
              :named_table,
              :set,
              :public,
              {:heir, Process.whereis(:init), []},
              read_concurrency: true
            ])

            true
          rescue
            ArgumentError -> false
          end

        if created? do
          Enum.each(Smalt.Registry.admitted_resource_types(), fn type ->
            ns = type |> String.split("/", parts: 2) |> hd()
            upsert_type(ns, type)
          end)
        end

        :ok

      _ ->
        :ok
    end
  end

  defp upsert_type(ns, type) do
    case :ets.lookup(@table, ns) do
      [{^ns, rec}] ->
        :ets.insert(@table, {ns, %{rec | resource_types: Enum.uniq([type | rec.resource_types])}})

      [] ->
        rec = %{namespace: ns, state: :registered, resource_types: [type]}
        :ets.insert(@table, {ns, rec})
    end
  end
end
