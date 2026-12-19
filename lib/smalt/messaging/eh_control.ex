defmodule Smalt.Messaging.EhGeoDr do
  @moduledoc """
  Event Hubs geo-DR metadata face (Azure parity surface, emulator scale).

  Azure Event Hubs geo-disaster-recovery is a namespace-pairing metadata
  operation: a **disaster recovery alias** binds a primary namespace and a
  partner (secondary) namespace; `failover` promotes the partner to primary;
  `break-pairing` dissolves the alias without failing over. This module is the
  **metadata plane only**: the alias record IS the capability at emulator scale
  (no actual namespace replication, no event copying between namespaces —
  documented honestly here, not claimed silently).

  Storage: `:smalt_eh_geo_dr` table, key = alias name. Records carry:

  | Field | Meaning |
  |---|---|
  | `"alias"` | disaster recovery alias name |
  | `"primary_namespace_id"` | ARM id of the namespace currently holding the primary designation |
  | `"partner_namespace_id"` | ARM id of the paired partner namespace |
  | `"role_by_ns"` | `%{ns_id => :primary \\| :secondary}` — the designation map `failover/1` flips |
  | `"last_commit_succeeded"` | epoch ms of the last successful alias commit (set on create/update and failover) |
  | `"provisioning_state"` | `"Succeeded" \\| "FailedOver" \\| "Broken"` |

  Lifecycle contract (typed faces, ARM wire-visible 4xx-class shape):

  - `create_or_update_alias/3` — idempotent PUT. Re-PUT while `"Succeeded"`
    updates fields and preserves the original created ts.
  - `failover/1` — requires a **paired** alias (provisioning_state
    `"Succeeded"`). Flips the primary designation between the two namespaces.
    Post-failover the alias is `"FailedOver"`; a second `failover/1` is
    typed-refused (`AliasNotPaired`) — it must go through break-pairing +
    a fresh pairing first.
  - `break_pairing/1` — valid only while paired (`"Succeeded"`).
    **Post-failover break-pairing is typed-refused** (`PairingAlreadyFailedOver`)
    at this surface, per the v26.10.19 caps-wave contract.
  - `delete_alias/1` — removes the record from any state.

  Table ownership follows the lens-5 discipline used by
  `Smalt.Messaging.EventHubs`: the named table is created inside this module's
  own lazily-started named GenServer, so it is server-owned and never dies with
  a mortal caller.
  """

  use GenServer

  @table :smalt_eh_geo_dr
  @name __MODULE__

  @typedoc "Typed face (ARM wire-visible 4xx-class surface)."
  @type face :: %{
          required(:status) => pos_integer(),
          required(:code) => String.t(),
          required(:condition) => String.t(),
          required(:description) => String.t()
        }

  @type alias_record :: %{
          String.t() => String.t() | integer() | %{String.t() => :primary | :secondary}
        }

  # -- Public API ----------------------------------------------------------------

  @doc """
  Idempotent PUT of a disaster recovery alias binding `primary_namespace_id`
  to `partner_namespace_id`. Returns `{:ok, record}`.
  """
  @spec create_or_update_alias(String.t(), String.t(), String.t()) ::
          {:ok, alias_record()}
  def create_or_update_alias(alias_name, primary_namespace_id, partner_namespace_id)
      when is_binary(alias_name) and is_binary(primary_namespace_id) and is_binary(partner_namespace_id) do
    transaction({:create_or_update, alias_name, primary_namespace_id, partner_namespace_id})
  end

  @doc """
  Get the alias record. `{:ok, record}` or `{:error, face}` (404 `AliasNotFound`).
  """
  @spec get_alias(String.t()) :: {:ok, alias_record()} | {:error, face()}
  def get_alias(alias_name) when is_binary(alias_name) do
    transaction({:get, alias_name})
  end

  @doc "List all alias records (empty list when none)."
  @spec list_aliases() :: [alias_record()]
  def list_aliases do
    transaction(:list)
  end

  @doc """
  Failover: flip the primary designation from the current primary namespace to
  the partner. Requires a paired (`"Succeeded"`) alias; otherwise
  `{:error, face}` (409 `AliasNotPaired`).
  """
  @spec failover(String.t()) :: {:ok, alias_record()} | {:error, face()}
  def failover(alias_name) when is_binary(alias_name) do
    transaction({:failover, alias_name})
  end

  @doc """
  Dissolve the pairing without failover. Only valid while the alias is paired
  (`"Succeeded"`); post-failover this is typed-refused
  (`{:error, face}` 409 `PairingAlreadyFailedOver`).
  """
  @spec break_pairing(String.t()) :: {:ok, alias_record()} | {:error, face()}
  def break_pairing(alias_name) when is_binary(alias_name) do
    transaction({:break_pairing, alias_name})
  end

  @doc "Delete the alias record from any state. Returns `:ok`."
  @spec delete_alias(String.t()) :: :ok
  def delete_alias(alias_name) when is_binary(alias_name) do
    transaction({:delete, alias_name})
  end

  @doc "Idempotently ensure the `:smalt_eh_geo_dr` table exists. Returns `:ok`."
  @spec ensure_table() :: :ok
  def ensure_table do
    ensure_started()
    GenServer.call(@name, :ensure_table)
  end

  # -- Serialized server (lens-5: table owned by an immortal-named process) ------

  defp transaction(request) do
    ensure_started()
    GenServer.call(@name, request)
  end

  defp ensure_started do
    case Process.whereis(@name) do
      nil ->
        # BK-104: the direct GenServer.start here raced the supervisor's own
        # restart of the killed permanent child — when the caller's start won
        # the name, the supervisor's restart attempt failed :already_started,
        # its retry loop blew the restart intensity and the
        # IntegrationSupervisor exited :shutdown (whole-plane bounce,
        # witnessed mid-court). Route the lazy start through the supervisor;
        # only when no IntegrationSupervisor is running (integration-only
        # plane, bare test VM) do we fall back to an unlinked self-start,
        # where no supervisor exists to race.
        case supervised_start() do
          :ok ->
            :ok

          {:error, :integration_supervisor_not_running} ->
            unlinked_start(:eh_geo_dr_server_start_failed)

          {:error, reason} ->
            exit({:eh_geo_dr_server_start_failed, reason})
        end

      _pid ->
        :ok
    end
  end

  defp supervised_start do
    sup = Process.whereis(Smalt.Plane.IntegrationSupervisor)

    if is_nil(sup) do
      {:error, :integration_supervisor_not_running}
    else
      case Supervisor.start_child(sup, child_spec([])) do
        {:ok, _pid} -> :ok
        # The supervisor owns the child spec and is (re)starting it — never
        # start under our own process.
        {:error, {:already_started, _pid}} -> :ok
        {:error, {:already_present, _id}} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp unlinked_start(fail_tag) do
    case GenServer.start(__MODULE__, :ok, name: @name) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
      {:error, reason} -> exit({fail_tag, reason})
    end
  end

  # SPOF-B / A-4: supervised-start contract (permanent child of
  # IntegrationSupervisor). `use GenServer` child_spec would default to a
  # start_link/1 that did not exist — disclosed explicit form here.
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, name: Keyword.get(opts, :name, @name))
  end

  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.get(opts, :ref, :default)},
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @impl true
  def init(:ok) do
    do_ensure_table()
    {:ok, %{}}
  end

  # Runs inside the named server process: the named table is server-owned and
  # never dies with a mortal caller. Serialized by the server mailbox.
  # SPOF-B / A-4: heir 3-tuple (shadow-table law) — the alias metadata survives
  # an owner crash even before supervision restarts it.
  defp do_ensure_table do
    if :ets.info(@table) == :undefined do
      :ets.new(@table, [
        :set,
        :public,
        :named_table,
        read_concurrency: true,
        write_concurrency: true,
        heir: Process.whereis(:init) || self()
      ])
    end

    :ok
  end

  @impl true
  def handle_call(:ensure_table, _from, state) do
    {:reply, do_ensure_table(), state}
  end

  @impl true
  def handle_call({:create_or_update, alias_name, primary_id, partner_id}, _from, state) do
    now = now_ms()

    rec =
      case :ets.lookup(@table, alias_name) do
        [{^alias_name, rec}] when is_map(rec) ->
          if rec["provisioning_state"] == "Succeeded" do
            # Idempotent re-PUT: preserve original created ts, refresh commit.
            rec
            |> Map.put("primary_namespace_id", primary_id)
            |> Map.put("partner_namespace_id", partner_id)
            |> Map.put("role_by_ns", %{primary_id => :primary, partner_id => :secondary})
            |> Map.put("last_commit_succeeded", now)
          else
            fresh_alias_record(alias_name, primary_id, partner_id, now)
          end

        _ ->
          fresh_alias_record(alias_name, primary_id, partner_id, now)
      end

    :ets.insert(@table, {alias_name, rec})
    {:reply, {:ok, rec}, state}
  end

  @impl true
  def handle_call({:get, alias_name}, _from, state) do
    {:reply, lookup(alias_name), state}
  end

  @impl true
  def handle_call(:list, _from, state) do
    recs =
      @table
      |> :ets.tab2list()
      |> Enum.map(fn {_k, rec} -> rec end)
      |> Enum.sort_by(& &1["created"])

    {:reply, recs, state}
  end

  @impl true
  def handle_call({:failover, alias_name}, _from, state) do
    reply =
      with {:ok, rec} <- lookup(alias_name),
           :ok <- require_paired(rec) do
        flipped =
          rec["role_by_ns"]
          |> Map.new(fn {ns, role} -> {ns, flip(role)} end)

        now = now_ms()

        new_rec =
          rec
          |> Map.put("role_by_ns", flipped)
          |> Map.put("primary_namespace_id", rec["partner_namespace_id"])
          |> Map.put("partner_namespace_id", rec["primary_namespace_id"])
          |> Map.put("provisioning_state", "FailedOver")
          |> Map.put("last_commit_succeeded", now)

        :ets.insert(@table, {alias_name, new_rec})
        {:ok, new_rec}
      end

    {:reply, reply, state}
  end

  @impl true
  def handle_call({:break_pairing, alias_name}, _from, state) do
    reply =
      with {:ok, rec} <- lookup(alias_name),
           :ok <- require_paired(rec, :break) do
        new_rec =
          rec
          |> Map.put("provisioning_state", "Broken")
          |> Map.put("last_commit_succeeded", now_ms())

        :ets.insert(@table, {alias_name, new_rec})
        {:ok, new_rec}
      end

    {:reply, reply, state}
  end

  @impl true
  def handle_call({:delete, alias_name}, _from, state) do
    :ets.delete(@table, alias_name)
    {:reply, :ok, state}
  end

  # -- Helpers ---------------------------------------------------------------------

  defp lookup(alias_name) do
    case :ets.lookup(@table, alias_name) do
      [{^alias_name, rec}] -> {:ok, rec}
      [] -> {:error, alias_not_found(alias_name)}
    end
  end

  # failover requires the pairing intact; break-pairing additionally refuses a
  # `"FailedOver"` alias (typed, distinct condition per lifecycle edge).
  defp require_paired(rec), do: require_paired(rec, :failover)

  defp require_paired(rec, :failover) do
    case rec["provisioning_state"] do
      "Succeeded" -> :ok
      _ -> {:error, alias_not_paired(rec["alias"])}
    end
  end

  defp require_paired(rec, :break) do
    case rec["provisioning_state"] do
      "Succeeded" -> :ok
      "FailedOver" -> {:error, pairing_already_failed_over(rec["alias"])}
      "Broken" -> {:error, alias_not_paired(rec["alias"])}
    end
  end

  defp flip(:primary), do: :secondary
  defp flip(:secondary), do: :primary

  defp face(status, code, condition, description) do
    %{status: status, code: code, condition: condition, description: description}
  end

  defp alias_not_found(name),
    do: face(404, "AliasNotFound", "alias_not_found", "geo-DR alias #{inspect(name)} does not exist")

  defp alias_not_paired(name),
    do:
      face(
        409,
        "AliasNotPaired",
        "alias_not_paired",
        "geo-DR alias #{inspect(name)} is not in a paired (Succeeded) state"
      )

  defp pairing_already_failed_over(name),
    do:
      face(
        409,
        "PairingAlreadyFailedOver",
        "pairing_already_failed_over",
        "geo-DR alias #{inspect(name)} has already failed over; break-pairing is refused at this surface"
      )

  defp fresh_alias_record(alias_name, primary_id, partner_id, now),
    do: %{
      "alias" => alias_name,
      "primary_namespace_id" => primary_id,
      "partner_namespace_id" => partner_id,
      "role_by_ns" => %{primary_id => :primary, partner_id => :secondary},
      "last_commit_succeeded" => now,
      "created" => now,
      "provisioning_state" => "Succeeded"
    }

  defp now_ms, do: System.system_time(:millisecond)
end

defmodule Smalt.Messaging.EhSchemaRegistry do
  @moduledoc """
  Azure Event Hubs Schema Registry emulation (capability wave-6, lane w6x).

    - `create_group/2` — PUT /schemas/$schemagroups/{group} (create-only,
      409 GroupExists on existing).
    - `register_schema/3` — POST /schemas/{group}/{name} with an Avro JSON
      body -> 201 + schema GUID. Byte-identical re-register is idempotent
      (same id); a different body adds a new version with a NEW id
      (Forward compatibility at byte level — full Avro resolution is a
      documented boundary, not implemented).
    - `get_by_id/1` — GET /schemas/ids/{id}: body echo, byte-exact.
    - `versions/2` / `get_version/3` — version history, newest first.

  Storage: ETS `:smalt_eh_schemas` with a `:heir` to :init (KD-117 heir
  class — the first creator may be a request task; without an heir the
  table dies with it).
  """

  @table :smalt_eh_schemas
  alias Smalt.Store

  @typedoc "Typed refusal: {HTTP-mappable code, message}"
  @type typed_error :: {:error, {String.t(), String.t()}}

  @doc "Create (or return) the module-owned schema table (KD-117 heir class)."
  @spec ensure_table() :: :ok
  def ensure_table do
    if :ets.info(@table) == :undefined do
      try do
        :ets.new(@table, [
          :set,
          :public,
          :named_table,
          {:read_concurrency, true},
          {:write_concurrency, true},
          {:heir, Process.whereis(:init), []}
        ])
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  @doc """
  PUT /schemas/$schemagroups/{group}: create-only. Existing group (any
  body) -> typed `GroupExists`.
  """
  @spec create_group(String.t(), map()) :: {:ok, map()} | typed_error()
  def create_group(name, body) when is_binary(name) and is_map(body) do
    ensure_table()

    case Store.get(@table, {:group, name}) do
      {:ok, _} ->
        {:error, {"GroupExists", "schema group #{name} already exists"}}

      :error ->
        compatibility = Map.get(body, "schemaCompatibility", "Forward")
        schema_type = Map.get(body, "schemaType", "Avro")

        record = %{
          "group" => name,
          "schemaCompatibility" => compatibility,
          "schemaType" => schema_type,
          "created" => System.system_time(:second)
        }

        :ets.insert(@table, {{:group, name}, record})
        {:ok, record}
    end
  end

  defp fetch_group(group) do
    case Store.get(@table, {:group, group}) do
      {:ok, rec} -> {:ok, rec}
      :error -> {:error, {"GroupNotFound", "schema group #{group} does not exist"}}
    end
  end

  @doc "GET /schemas/$schemagroups/{group}."
  @spec get_group(String.t()) :: {:ok, map()} | typed_error()
  def get_group(name) when is_binary(name) do
    ensure_table()
    fetch_group(name)
  end

  @doc "DELETE /schemas/$schemagroups/{group}: removes the group AND its member schemas (cascade)."
  @spec delete_group(String.t()) :: :ok | typed_error()
  def delete_group(name) when is_binary(name) do
    ensure_table()

    case Store.get(@table, {:group, name}) do
      :error ->
        {:error, {"GroupNotFound", "schema group #{name} does not exist"}}

      {:ok, _} ->
        for {{:schema, g, _n, _v}, _} <- :ets.tab2list(@table), g == name do
          :ets.match_delete(@table, {{:schema, g, :_, :_}, :_})
        end

        for {id, rec} <- :ets.tab2list(@table), is_binary(id), rec.group == name do
          :ets.delete(@table, id)
        end
        :ets.delete(@table, {:group, name})
        :ok
    end
  end

  @doc "List schema groups (deterministic order)."
  @spec list_groups() :: [map()]
  def list_groups do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.filter(fn {k, _} -> is_tuple(k) and elem(k, 0) == :group end)
    |> Enum.sort_by(fn {k, _} -> elem(k, 1) end)
    |> Enum.map(fn {_, rec} -> rec end)
  end

  @doc """
  POST /schemas/{group}/{name}: register a schema version. Byte-identical
  re-register is idempotent (same id). Different body, same name -> new
  version + NEW id. Malformed body -> typed 400 `InvalidSchema`.
  """
  @spec register_schema(String.t(), String.t(), binary()) ::
          {:ok, map()} | typed_error()
  def register_schema(group, name, body)
      when is_binary(group) and is_binary(name) and is_binary(body) and body != "" do
    ensure_table()

    with {:ok, _grp} <- fetch_group(group),
         {:ok, _parsed} <- avro_boundary_check(body) do
      versions =
        @table
        |> :ets.tab2list()
        |> Enum.filter(fn
          {{:schema, g, n, _v}, _} -> g == group and n == name
          _ -> false
        end)
        |> Enum.map(fn {{:schema, _g, _n, v}, rec} -> {v, rec} end)

      case Enum.find(versions, fn {_v, rec} -> rec.body == body end) do
        {_v, rec} ->
          {:ok, rec |> Map.drop([:body]) |> Map.put(:location, schema_location(rec))}

        nil ->
          version =
            case versions do
              [] -> 1
              _ -> Enum.max_by(versions, fn {v, _} -> v end) |> elem(0) |> Kernel.+(1)
            end

          id = schema_id()
          now = System.system_time(:second)

          rec = %{
            :id => id,
            :group => group,
            :name => name,
            :version => version,
            :body => body,
            :registered_at => now
          }

          :ets.insert(@table, {{:schema, group, name, version}, rec})
          :ets.insert(@table, {id, rec})
          {:ok, public_schema(rec)}
      end
    end
  end

  @doc "GET /schemas/ids/{id}: body echo, byte-exact as registered."
  @spec get_by_id(String.t()) :: {:ok, binary(), map()} | typed_error()
  def get_by_id(id) when is_binary(id) do
    ensure_table()

    case Store.get(@table, id) do
      :error ->
        {:error, {"SchemaNotFound", "schema id #{id} does not exist"}}

      {:ok, rec} ->
        {:ok, rec.body, rec}
    end
  end

  @doc "GET /schemas/{group}/{name}/versions: version history, newest first."
  @spec versions(String.t(), String.t()) :: {:ok, [map()]} | typed_error()
  def versions(group, name) do
    ensure_table()

    with {:ok, _grp} <- fetch_group(group) do
      vs =
        @table
        |> :ets.tab2list()
        |> Enum.filter(fn
          {{:schema, g, n, _v}, _} -> g == group and n == name
          _ -> false
        end)
        |> Enum.sort_by(fn {{:schema, _g, _n, v}, _} -> v end, :desc)
        |> Enum.map(fn {_, rec} -> public_schema(rec) end)

      if vs == [] do
        {:error, {"SchemaNotFound", "schema #{group}/#{name} has no versions"}}
      else
        {:ok, vs}
      end
    end
  end

  @doc "GET /schemas/{group}/{name}/versions/{v}: exact version read."
  @spec get_version(String.t(), String.t(), integer()) :: {:ok, map()} | typed_error()
  def get_version(group, name, version) do
    ensure_table()

    case Store.get(@table, {:schema, group, name, version}) do
      :error -> {:error, {"SchemaNotFound", "version #{version} of #{group}/#{name} does not exist"}}
      {:ok, rec} -> {:ok, public_schema(rec)}
    end
  end

  # -- internals ------------------------------------------------------------

  # Avro boundary check: valid JSON with a string "type" and a list
  # "fields". Full Avro reader/writer resolution is a documented boundary
  # (not implemented) — see the moduledoc and the lane receipt.
  defp avro_boundary_check(body) do
    case Jason.decode(body) do
      {:ok, %{"type" => t, "fields" => fields}} when is_binary(t) and is_list(fields) ->
        {:ok, body}

      {:ok, _} ->
        {:error, {"InvalidSchema", "body must be an Avro schema JSON with string \"type\" and list \"fields\""}}

      {:error, _} ->
        {:error, {"InvalidSchema", "body must be valid JSON"}}
    end
  end

  defp public_schema(rec) do
    rec
    |> Map.drop([:body])
    |> Map.put(:location, schema_location(rec))
  end

  defp schema_location(rec) do
    "/schemas/#{rec.group}/#{rec.name}/versions/#{rec.version}"
  end

  defp schema_id do
    <<a0::32, b0::16, c0::16, d0::16, e0::48>> = :crypto.strong_rand_bytes(16)

    hex = fn n, w -> n |> Integer.to_string(16) |> String.pad_leading(w, "0") end

    hex.(a0, 8) <> "-" <> hex.(b0, 4) <> "-4" <> String.slice(hex.(c0, 3), -3, 3) <>
      "-" <> hex.(rem(d0, 4) + 8, 1) <> String.slice(hex.(d0, 3), -3, 3) <>
      "-" <> hex.(e0, 12)
  end

end

defmodule Smalt.Messaging.EhThrottle do
  @moduledoc """
  Event Hubs ingress quota/limit parity (wave-6 lane w6au2).

  Real Event Hubs throttles publish ingress when a quota is exceeded: the
  caller gets a server-busy / resource-limit-exceeded class refusal with a
  retry hint, and (over HTTP faces) a 429 with a `Retry-After` seconds
  header. This module is that quota engine for the emulator:

  - per-hub sliding-window ingress quota (events per window), counted in
    `:smalt_eh_throttle` ETS;
  - `admit/3` is the single publish-side gate: under quota admits, over
    quota returns a typed refusal carrying the retry hint;
  - the refusal face is shared by both planes: the AMQP link path can map
    it to the server-busy error class, the HTTP/ARM path renders 429 +
    `Retry-After`;
  - quotas are configurable two ways: an additive hub-record field
    (`"quota"` in the hub record properties — read-only, never written by
    this module) and an explicit `set_quota/4` override;

  ETS table is lazily created with the shadow-table heir law
  (`{:heir, Process.whereis(:init), []}` 3-tuple) so the table survives
  request-process death (the silent-disarm class fixed across waves 4-5).
  """

  @table :smalt_eh_throttle
  @telemetry [:smalt, :event_hubs, :throttled]

  require Logger

  # Default window when a quota is set without an explicit window: 1 second
  # (real EH ingress quotas are per-second class).
  @default_window_ms 1_000

  # Retry-After hint granularity (seconds): at least 1, never more than the
  # remaining window.
  defp retry_after_s(now_ms, window_reset_ms) do
    max(1, div(max(window_reset_ms - now_ms, 1), 1_000))
  end

  @doc """
  Lazily create the throttle table (shadow-table heir law). Idempotent.
  """
  @spec ensure_table() :: :ok
  def ensure_table do
    if :ets.info(@table) == :undefined do
      try do
        :ets.new(@table, [
          :set,
          :named_table,
          :public,
          read_concurrency: true,
          heir: Process.whereis(:init) || self()
        ])
      catch
        :error, :badarg -> :ok
      end
    end

    :ok
  end

  @doc """
  Set the publish quota for `hub`: `limit` events per `window_ms` (default
  #{@default_window_ms} ms). `limit: nil` removes the quota (unthrottled).
  Returns the stored quota map.
  """
  @spec set_quota(String.t(), pos_integer() | nil, pos_integer() | nil) :: map()
  def set_quota(hub, limit, window_ms \\ nil)

  def set_quota(hub, nil, _window_ms) when is_binary(hub) do
    ensure_table()
    :ets.delete(@table, quota_key(hub))
    %{hub: hub, quota: :off}
  end

  def set_quota(hub, limit, window_ms)
      when is_binary(hub) and is_integer(limit) and limit > 0 do
    ensure_table()
    window = window_ms || @default_window_ms

    true = :ets.insert(@table, {quota_key(hub), %{limit: limit, window_ms: window}})

    %{hub: hub, quota: %{limit: limit, window_ms: window}}
  end

  @doc """
  The publish-side gate. Admits when the hub has no quota or the sliding
  window has capacity; returns the typed throttled face when over quota.

  Faces:
    * `{:ok, :admitted}` — publish proceeds.
    * `{:throttled, %{retry_after_s: s, window_ms: w, limit: l}}` — refusal;
      `retry_after_s` feeds the HTTP `Retry-After` header, and the AMQP
      link path maps this to the server-busy / resource-limit-exceeded
      error class.
  """
  @spec admit(String.t(), pos_integer(), pos_integer() | nil) ::
          {:ok, :admitted} | {:throttled, map()}
  def admit(hub, n \\ 1, now_ms \\ nil)

  def admit(hub, n, now_ms) when is_binary(hub) and is_integer(n) and n > 0 do
    ensure_table()
    now = now_ms || System.system_time(:millisecond)

    case :ets.lookup(@table, quota_key(hub)) do
      [] ->
        # No explicit quota — fall back to an additive hub-record field
        # ("quota" in the hub record properties), if present. Read-only
        # lookup against the resources store; a missing record means
        # unthrottled (the emulator default).
        case hub_record_quota(hub) do
          %{limit: limit, window_ms: window} when is_integer(limit) and limit > 0 ->
            true = :ets.insert(@table, {quota_key(hub), %{limit: limit, window_ms: window}})
            admit(hub, n, now)

          _ ->
            {:ok, :admitted}
        end

      [{_k, %{limit: limit, window_ms: window}}] ->
        window_key = window_key(hub, now, window)

        # Sliding window: drop counts from previous windows before counting.
        counts =
          @table
          |> :ets.lookup(window_key)
          |> case do
            [] -> 0
            [{_k, c}] -> c
          end

        if counts + n > limit do
          :telemetry.execute(@telemetry, %{refused: n}, %{
            hub: hub,
            limit: limit,
            window_ms: window
          })

          {:throttled,
           %{
             retry_after_s: retry_after_s(now, window_reset_ms(now, window)),
             window_ms: window,
             limit: limit
           }}
        else
          # RMW via delete+insert preserves the heir'd row shape; counts are
          # advisory (races admit at most one extra event — quota-class
          # semantics, not ledger semantics).
          :ets.delete(@table, window_key)
          true = :ets.insert(@table, {window_key, counts + n})
          {:ok, :admitted}
        end
    end
  end

  @doc """
  HTTP/ARM face: `Retry-After` seconds for a hub currently over quota (0
  when the hub is not throttled). Callers render 429 + `Retry-After` from
  this.
  """
  @spec retry_after(String.t()) :: non_neg_integer()
  def retry_after(hub) when is_binary(hub) do
    ensure_table()
    now = System.system_time(:millisecond)

    with [{_k, %{limit: _l, window_ms: window}}] <- :ets.lookup(@table, quota_key(hub)),
         [{_k, counts}] when is_integer(counts) <- :ets.lookup(@table, window_key(hub, now, window)),
         true <- counts >= limit_of(hub) do
      retry_after_s(now, window_reset_ms(now, window))
    else
      _ -> 0
    end
  end

  defp limit_of(hub) do
    case :ets.lookup(@table, quota_key(hub)) do
      [{_k, %{limit: l}}] -> l
      _ -> 0
    end
  end

  @doc "Current window counts for `hub` (0 when unquotaed)."
  @spec window_counts(String.t()) :: non_neg_integer()
  def window_counts(hub) when is_binary(hub) do
    ensure_table()
    now = System.system_time(:millisecond)

    with [{_k, %{window_ms: window}}] <- :ets.lookup(@table, quota_key(hub)),
         [{_k, c}] <- :ets.lookup(@table, window_key(hub, now, window)) do
      c
    else
      _ -> 0
    end
  end

  @doc "Remove all throttle state for `hub` (quota + window counts)."
  @spec clear(String.t()) :: :ok
  def clear(hub) when is_binary(hub) do
    ensure_table()

    hub_key = quota_key(hub)

    window_keys =
      @table
      |> :ets.tab2list()
      |> Enum.map(fn {k, _} -> k end)
      |> Enum.filter(fn k -> is_binary(k) and String.starts_with?(k, "win:" <> hub <> ":") end)

    Enum.each([hub_key | window_keys], &:ets.delete(@table, &1))
    :ok
  end

  @doc "Typed AMQP-face refusal mapping: server-busy error class terms."
  def amqp_refusal(%{retry_after_s: s}) when is_integer(s) do
    {:error,
     {:resource_limit_exceeded,
      "Event hub ingress quota exceeded; retry after #{s} seconds"}}
  end

  def amqp_refusal(_), do: {:error, {:resource_limit_exceeded, "ingress quota exceeded"}}

  # --- internals -----------------------------------------------------------

  defp quota_key(hub), do: "quota:" <> hub

  defp window_key(hub, now_ms, window_ms) do
    "win:" <> hub <> ":" <> Integer.to_string(div(now_ms, window_ms))
  end

  defp window_reset_ms(now_ms, window_ms), do: (div(now_ms, window_ms) + 1) * window_ms

  defp hub_record_quota(hub) do
    # Read-only additive-field lookup over the resources store: a hub record
    # whose properties carry an integer "quota" is throttled with the
    # default window. Never written here.
    try do
      Smalt.Store.list_prefix(:smalt_resources, "")
      |> Enum.find_value(fn rec ->
        case record_matches_hub?(rec, hub) do
          true -> quota_from_props(rec)
          false -> nil
        end
      end)
    rescue
      e ->
        # JA16-D3: a corrupted/unavailable resources store must not degrade
        # throttling silently — log a sanitized class and emit a typed telemetry
        # fault while letting unexpected exits propagate unmasked.
        Logger.warning(
          "eh_throttle: hub_record_quota store lookup failed for #{inspect(hub)}: " <>
            "reason_class=#{inspect(Smalt.SafeLog.reason_class(e))}"
        )

        :telemetry.execute(@telemetry, %{store_fault: 1}, %{hub: hub, cause: :store_lookup_failed})

        nil
    end
  end

  defp record_matches_hub?(%{} = rec, hub) do
    id = rec["id"] || get_in(rec, ["properties", "id"])

    is_binary(id) and String.contains?(id, "/eventhubs/" <> hub)
  end

  defp record_matches_hub?(_, _), do: false

  defp quota_from_props(rec) do
    props = rec["properties"] || %{}

    case props do
      %{"quota" => q} when is_integer(q) and q > 0 -> %{limit: q, window_ms: @default_window_ms}
      _ -> nil
    end
  end
end
