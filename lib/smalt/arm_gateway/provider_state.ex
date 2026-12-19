# ARM provider completeness lane (AZURE-FIDELITY lane 1): persistent state
# for the ARM gateway surfaces that real ARM keeps stateful and this emulator
# previously answered statelessly:
#
#   * provider registration lifecycle (register/unregister per subscription)
#   * resource lifecycle timestamps backing the documented
#     `$expand=createdTime,changedTime` list semantics
#
# Shadow-ETS pattern (owner-managed, never swept) mirroring the router's
# `:smalt_arm_rate` table: named, public, heir to :init so the table outlives
# its creator request task, lazy-create with an ArgumentError rescue to keep
# the create race fail-safe.
defmodule Smalt.ArmGateway.ProviderState do
  @moduledoc """
  Stateful backing for ARM provider registration lifecycle and resource
  lifecycle timestamps (createdTime/changedTime for `$expand` list queries).
  Keys are exact: `{sub_id, ns}` tuples for registration state; downcased
  resource ids for lifecycle timestamps.
  """

  @table :smalt_arm_provider_state

  @spec table :: atom()
  def table, do: @table

  defp ensure_table do
    if :ets.info(@table) == :undefined do
      try do
        :ets.new(@table, [
          :named_table,
          :set,
          :public,
          {:read_concurrency, true},
          {:heir, Process.whereis(:init), []}
        ])
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  # -- Provider registration lifecycle -------------------------------------------

  @doc """
  Stored registration state for {sub_id, ns}, or `default` when the
  subscription never registered/unregistered the namespace (real ARM's
  default posture stays whatever the ProviderMatrix advertises).
  """
  @spec registration_state(String.t(), String.t(), String.t()) :: String.t()
  def registration_state(sub_id, ns, default) do
    ensure_table()

    case :ets.lookup(@table, {:reg, String.downcase(sub_id), String.downcase(ns)}) do
      [{_k, state}] when is_binary(state) -> state
      _ -> default
    end
  end

  @doc "Persist the registration transition (register -> Registered, unregister -> Unregistering)."
  @spec set_registration(String.t(), String.t(), String.t()) :: :ok | {:error, :row_cap_exceeded}
  def set_registration(sub_id, ns, state) when is_binary(state) do
    ensure_table()
    key = {:reg, String.downcase(sub_id), String.downcase(ns)}

    if admit?(key) do
      :ets.insert(@table, {key, state})
      :ok
    else
      {:error, :row_cap_exceeded}
    end
  end

  # Row cap (`config :smalt, :arm_rows_max`, default 100_000) PER SUBSCRIPTION:
  # existing keys are always writable; a new key is refused when its
  # subscription already holds >= cap rows (registration + lifecycle).
  # SOFT CAP: check-then-insert is not atomic, so concurrent writers may
  # overshoot by the in-flight writer count; deliberately no locking.
  defp admit?(key) do
    cap = Application.get_env(:smalt, :arm_rows_max, 100_000)
    :ets.member(@table, key) or sub_count(key_sub(key)) < cap
  end

  defp key_sub({_tag, sub, _rest}), do: sub

  defp sub_count(sub) do
    :ets.select_count(@table, [
      {{{:reg, sub, :_}, :_}, [], [true]},
      {{{:lifecycle, sub, :_}, :_}, [], [true]}
    ])
  end

  # Subscription segment of an ARM resource id, downcased ("" when absent).
  defp sub_of_id(resource_id) do
    case String.split(String.downcase(resource_id), "/", trim: true) do
      ["subscriptions", sub | _] -> sub
      _ -> ""
    end
  end

  defp lifecycle_key(resource_id) do
    low = String.downcase(resource_id)
    {:lifecycle, sub_of_id(low), low}
  end

  @doc "Clear a registration row (test seam)."
  @spec clear_registration(String.t(), String.t()) :: :ok
  def clear_registration(sub_id, ns) do
    ensure_table()
    :ets.delete(@table, {:reg, String.downcase(sub_id), String.downcase(ns)})
    :ok
  end

  # -- Resource lifecycle timestamps ($expand=createdTime,changedTime) -----------

  @doc """
  Record a write: createdTime is set on FIRST write only; changedTime on
  every write. `resource_id` is stored under its downcased form.
  """
  @spec touch_lifecycle(String.t()) :: :ok | {:error, :row_cap_exceeded}
  def touch_lifecycle(resource_id) when is_binary(resource_id) do
    ensure_table()

    key = lifecycle_key(resource_id)
    now = now_iso8601()

    if admit?(key) do
      created =
        case :ets.lookup(@table, key) do
          [{_k, %{"createdTime" => t}}] when is_binary(t) -> t
          _ -> now
        end

      :ets.insert(@table, {key, %{"createdTime" => created, "changedTime" => now}})
      :ok
    else
      {:error, :row_cap_exceeded}
    end
  end

  @doc "Lifecycle timestamps for a resource id, or an empty map when never written."
  @spec lifecycle(String.t()) :: %{}
  def lifecycle(resource_id) when is_binary(resource_id) do
    ensure_table()

    case :ets.lookup(@table, lifecycle_key(resource_id)) do
      [{_k, times}] when is_map(times) -> times
      _ -> %{}
    end
  end

  @doc "Drop a lifecycle row (DELETE cascade + test seam)."
  @spec drop_lifecycle(String.t()) :: :ok
  def drop_lifecycle(resource_id) when is_binary(resource_id) do
    ensure_table()
    :ets.delete(@table, lifecycle_key(resource_id))
    :ok
  end

  defp now_iso8601 do
    DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end
end

# ARM provider/resource-type matrix projected from the substrate Registry.
# Registry-derived projection over `Smalt.Registry` (the ggen-projected
# ontology artifact) — no hand-typed truth for admitted types: namespaces
# and apiVersions are derived by grouping Registry rows on the namespace
# segment at RUNTIME (only `@extra_types` is compile-time). The only
# compile-time projection is `@extra_types`. Registry reads
# (`registry_namespaces/0`, `registry_rows/1`) are runtime calls into
# Smalt.Registry — the module is deterministic, not build-time-frozen.
# Pattern: Smalt.Projection.Canonical (deterministic, Registry-derived).
defmodule Smalt.ArmGateway.ProviderMatrix do
  @moduledoc """
  azurerm-compatible provider/resourceType matrix for the ARM gateway.

  Admitted rows are projected from `Smalt.Registry` (runtime Registry reads,
  deterministic per registry state — only `@extra_types` is compile-time):
  `provider/1` and `provider_listing/1` group the Registry's admitted
  resource types by namespace segment (`Microsoft.Network/virtualNetworks`
  -> namespace `Microsoft.Network`, leaf type `virtualNetworks`) and bind
  each leaf to `[Registry.latest_version(type)]`.

  Handwritten supplement: `@extra_types` carries non-admitted inventory
  types that azurerm probes on an empty subscription (e.g.
  `Microsoft.Resources/subscriptions`) — they are NOT Registry truth and
  NOT admitted surface, only terraform-provider discovery noise.
  """

  alias Smalt.Registry

  @registration_state "Registered"

  # Canonical ARM-location-names form (plan §3.2). smalt stores `location`
  # verbatim from the PUT body, so the advertised list must already be in the
  # casing azurerm round-trips (ARM names, not "East US"-style display names)
  # for advertised == stored with zero drift.
  @default_locations Enum.sort(["eastus", "westus2", "local"])

  @extra_types %{
    "Microsoft.Resources" => [
      %{"resourceType" => "subscriptions", "apiVersions" => ["2022-12-01"]},
      %{"resourceType" => "tenants", "apiVersions" => ["2022-12-01"]},
      %{"resourceType" => "locations", "apiVersions" => ["2022-12-01"]}
    ],
    "Microsoft.ManagedIdentity" => [
      %{"resourceType" => "userAssignedIdentities", "apiVersions" => ["2023-01-31"]}
    ]
  }

  @typedoc "Azure provider namespace, e.g. `\"Microsoft.Network\"`."
  @type namespace :: String.t()

  @doc "Namespaces with admitted Registry rows (derived, not hand-typed)."
  @spec registry_namespaces() :: [namespace(), ...]
  def registry_namespaces do
    Registry.admitted_resource_types()
    |> Enum.map(&namespace_of/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Provider object for `ns`, or nil when the namespace is unknown (neither
  admitted Registry rows nor an `@extra_types` supplement row).
  """
  @spec provider(namespace() | String.t()) :: map() | nil
  def provider(ns) do
    case resource_types(ns) do
      [] ->
        nil

      rts ->
        %{
          "namespace" => ns,
          "resourceTypes" => rts,
          "registrationState" => @registration_state
        }
    end
  end

  @doc """
  Full azurerm-style provider listing: `{"value" => [provider, ...]}`,
  namespaces sorted deterministically. Accepts an options map (reserved).
  """
  @spec provider_listing(map()) :: map()
  def provider_listing(_opts \\ %{}) do
    %{"value" => Enum.map(all_namespaces(), &provider/1)}
  end

  @doc "Default Azure locations advertised in the matrix."
  def default_locations, do: @default_locations

  # ---------------------------------------------------------------------------
  # Compile-time projection
  # ---------------------------------------------------------------------------

  defp resource_types(ns) do
    (registry_rows(ns) ++ Map.get(@extra_types, ns, []))
    |> Enum.sort_by(& &1["resourceType"])
  end

  defp registry_rows(ns) do
    Registry.admitted_resource_types()
    |> Enum.filter(&(namespace_of(&1) == ns))
    |> Enum.sort()
    |> Enum.map(fn type ->
      %{"resourceType" => leaf_type(type), "apiVersions" => [Registry.latest_version(type)]}
    end)
  end

  defp namespace_of(type) do
    type |> String.split("/") |> hd()
  end

  defp leaf_type(type) do
    type |> String.split("/") |> tl() |> Enum.join("/")
  end

  # ---------------------------------------------------------------------------
  # Handwritten supplement (NOT Registry truth — azurerm probe noise only);
  # attribute bodies live above their first use (compile-time expansion).
  # ---------------------------------------------------------------------------

  defp all_namespaces do
    (registry_namespaces() ++ Map.keys(@extra_types)) |> Enum.uniq() |> Enum.sort()
  end
end
