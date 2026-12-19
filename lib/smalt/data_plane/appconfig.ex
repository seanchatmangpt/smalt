defmodule Smalt.DataPlane.AppConfigEvents do
  @moduledoc """
  App Configuration key-value change event-notification face (PRD-APPCONF
  push sub-claim, v26.10.21).

  Real Azure App Configuration has no WebSocket/push channel for SDK
  `ConfigurationClient` — the real mechanism is Event Grid: a topic with an
  event subscription whose WebHook destination receives a typed Event Grid
  envelope on every key-value create/modify. This module implements that
  webhook contract inside the air-gap law:

    * **Subscription registry** — `subscribe/3` registers an endpoint that is
      either (a) an in-process `pid` receiver, or (b) a webhook endpoint URL
      that must be loopback (127.0.0.1 / localhost / [::1]); a non-loopback
      URL is a typed refusal, fail-closed (SSRF / air-gap law). Duplicated
      name re-registration replaces the endpoint.
    * **Event emission** — `emit/3` builds the typed Event Grid envelope
      (eventType `Microsoft.AppConfiguration.KeyValueModified` /
      `...KeyValueDeleted`, subject `AppConfiguration.KeyValue:<key>:<label>`,
      data carrying key/label/etag) and delivers to every subscriber.
    * **Delivery** — pid subscribers receive
      `{:appconfig_kv_event, name, event}` in their inbox and the event is
      recorded for pull (`events/0`). URL (loopback webhook) subscribers are
      recorded with their endpoint but HTTP POST delivery is typed
      **UNSUPPORTED-by-airgap**: the substrate has zero outbound dial
      (zero outbound-dial sites in `lib/` — no HTTP client, no outbound
      :gen_tcp.connect anywhere), so the honest cell is a recorded
      `{:error, {:unsupported, :http_delivery_airgap}}` outcome per event,
      never a silent drop and never a faked pass.

  The envelope shape matches what a real Event Grid → webhook receiver sees
  (id / topic / subject / eventType / eventTime / data / dataVersion), so a
  receiver that parses real Event Grid POST bodies parses this.
  """

  use GenServer

  @name __MODULE__
  @loopback_hosts MapSet.new(["127.0.0.1", "localhost", "::1", "[::1]"])
  @max_events 1000
  @modified "Microsoft.AppConfiguration.KeyValueModified"
  @deleted "Microsoft.AppConfiguration.KeyValueDeleted"

  # -- Client API ---------------------------------------------------------------

  @doc "Starts the registry (lazy-start, EventGridWebhook pattern)."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, :ok, name: @name)

  @doc "Ensures the registry runs; returns the server pid."
  @spec server() :: pid()
  def server do
    case Process.whereis(@name) do
      nil ->
        # Start unlinked so an ephemeral request caller's abnormal exit never
        # kills the singleton registry and wipes all subscriptions/events.
        case GenServer.start(__MODULE__, :ok, name: @name) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end

      pid ->
        pid
    end
  end

  @doc """
  Registers subscription `name`. `endpoint` is `pid()` (in-process receiver)
  or a binary webhook URL (must be loopback — non-loopback is a typed refusal,
  fail-closed). Returns `:ok` or `{:error, {:refused, :non_loopback_endpoint}}`.
  """
  @spec subscribe(term(), pid() | String.t()) ::
          :ok | {:error, {:refused, :non_loopback_endpoint}}
  def subscribe(name, endpoint, pid \\ nil)

  def subscribe(name, endpoint, _pid) when is_binary(endpoint) do
    case loopback?(endpoint) do
      true ->
        GenServer.call(server(), {:subscribe, name, {:url, endpoint}})
        :ok

      false ->
        {:error, {:refused, :non_loopback_endpoint}}
    end
  end

  def subscribe(name, pid, _) when is_pid(pid), do: subscribe_pid(name, pid)

  @doc "Registers `name` with an explicit in-process receiver pid."
  @spec subscribe_pid(term(), pid()) :: :ok
  def subscribe_pid(name, pid), do: GenServer.call(server(), {:subscribe, name, {:pid, pid}})

  @doc "Unregisters `name`."
  @spec unsubscribe(term()) :: :ok
  def unsubscribe(name), do: GenServer.call(server(), {:unsubscribe, name})

  @doc "Returns the subscription table: %{name => {:pid, pid} | {:url, url}}."
  @spec subscriptions() :: map()
  def subscriptions, do: GenServer.call(server(), :subscriptions)

  @doc "Returns recorded events (newest last), capped ring."
  @spec events() :: [map()]
  def events, do: GenServer.call(server(), :events)

  @doc "Clears registry + event log (test seam)."
  @spec reset() :: :ok
  def reset, do: GenServer.call(server(), :reset)

  @doc """
  Emits a typed Event Grid envelope for a key-value write (create or modify).
  `record` needs `"key"`, `"label"`, `"etag"`. Delivers to pid subscribers
  (send) and records one outcome per subscriber (url subscribers get the
  typed `{:error, {:unsupported, :http_delivery_airgap}}` outcome).
  """
  @spec emit(String.t(), String.t(), String.t(), :modified | :deleted) :: [map()]
  def emit(key, label, etag, change \\ :modified) when change in [:modified, :deleted] do
    event = envelope(key, label, etag, change)
    GenServer.call(server(), {:emit, event})
  end

  # -- Server -------------------------------------------------------------------

  @impl true
  def init(:ok), do: {:ok, %{subs: %{}, monitors: %{}, sub_refs: %{}, events: :queue.new(), count: 0}}

  @impl true
  def handle_call({:subscribe, name, {:pid, pid} = ep}, _from, state) when is_pid(pid) do
    state = demonitor_sub(state, name)
    ref = Process.monitor(pid)

    state = %{
      state
      | subs: Map.put(state.subs, name, ep),
        monitors: Map.put(state.monitors, ref, name),
        sub_refs: Map.put(state.sub_refs, name, ref)
    }

    {:reply, :ok, state}
  end

  def handle_call({:subscribe, name, ep}, _from, state) do
    state = demonitor_sub(state, name)
    {:reply, :ok, put_in(state.subs[name], ep)}
  end

  def handle_call({:unsubscribe, name}, _from, state) do
    state = demonitor_sub(state, name)
    {:reply, :ok, %{state | subs: Map.delete(state.subs, name)}}
  end

  def handle_call(:subscriptions, _from, state), do: {:reply, state.subs, state}

  def handle_call(:events, _from, state),
    do: {:reply, state.events |> :queue.to_list() |> Enum.reverse(), state}

  def handle_call(:reset, _from, state) do
    Enum.each(state.monitors, fn {ref, _name} -> Process.demonitor(ref, [:flush]) end)
    {:reply, :ok, %{subs: %{}, monitors: %{}, sub_refs: %{}, events: :queue.new(), count: 0}}
  end

  def handle_call({:emit, event}, _from, state) do
    {deliveries, state} =
      Enum.map_reduce(state.subs, state, fn {name, ep}, st ->
        case ep do
          {:pid, pid} ->
            send(pid, {:appconfig_kv_event, name, event})
            {{:ok, name, :pid, event["id"]}, st}

          {:url, _url} ->
            # Typed-down honest cell: the substrate has zero outbound dial
            # (air-gap law); the loopback HTTP POST variant is
            # UNSUPPORTED-by-airgap. Recorded, never silently dropped.
            {outcome(st, event), st}
        end
      end)

    state = record(state, event)
    {:reply, deliveries, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {nil, _} ->
        {:noreply, state}

      {name, monitors} ->
        {:noreply,
         %{
           state
           | subs: Map.delete(state.subs, name),
             monitors: monitors,
             sub_refs: Map.delete(state.sub_refs, name)
         }}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp demonitor_sub(state, name) do
    case Map.pop(state.sub_refs, name) do
      {nil, _} ->
        state

      {ref, sub_refs} ->
        Process.demonitor(ref, [:flush])
        %{state | monitors: Map.delete(state.monitors, ref), sub_refs: sub_refs}
    end
  end

  defp outcome(_st, _event), do: {:error, {:unsupported, :http_delivery_airgap}}

  defp record(%{events: q, count: c} = state, event) do
    q = :queue.in(event, q)
    {q, c} = if c >= @max_events, do: {elem(:queue.out(q), 1), c}, else: {q, c + 1}
    %{state | events: q, count: c}
  end

  defp envelope(key, label, etag, change) do
    %{
      "id" => "accfg-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)),
      "topic" => "/subscriptions/smalt/resourceGroups/smalt/providers/Microsoft.AppConfiguration/configurationStores/smalt",
      "subject" => "AppConfiguration.KeyValue:" <> key <> ":" <> label,
      "eventType" => if(change == :modified, do: @modified, else: @deleted),
      "eventTime" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "data" => %{
        "key" => key,
        "label" => label,
        "etag" => etag,
        "syncToken" => nil
      },
      "dataVersion" => "1.0"
    }
  end

  defp loopback?(url) when is_binary(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) ->
        MapSet.member?(@loopback_hosts, String.downcase(host))

      _ ->
        false
    end
  end

end

defmodule Smalt.DataPlane.AppConfigFeatures do
  @moduledoc """
  Azure App Configuration feature-flag convention (v26.10.20, wave-6 lane w6ax).

  Azure parity surface (Azure.AppConfiguration feature flags + the
  Microsoft.FeatureManagement evaluation semantics):

    - Flags are kv rows under the reserved key prefix
      `.appconfig.featureflag/{name`, with content type
      `application/vnd.microsoft.appconfig.ff+json` and a JSON value:
        {"enabled": true|false,
         "conditions": {"client_filters": [{"name": "TimeWindowFilter", ...}]}}

    - `put_flag/4`   — write/replace a flag row (JSON-validated, typed 400 face).
    - `get_flag/2`   — read one flag (JSON-validated on read too).
    - `list_flags/1` — all flags for a label, key-sorted.
    - `delete_flag/2` — remove a flag row.
    - `evaluate/3`   — FeatureManagement semantics:
        missing flag  → :undefined
        disabled flag → false
        enabled, no client_filters → true
        enabled, with filters → AND-composition of all filter verdicts
        unknown filter name → false (conservative)
        known-class filter eval error (ArgumentError/ErlangError) → false with
        `[:smalt, :appconfig, :filter_error]` telemetry; unknown raises propagate

  Storage: flags ARE kv rows in the appconfig kv plane (`:smalt_appconfig`,
  keyed {key, label}); no new ETS table needed (the flag surface is a
  projection of the kv store). Writes ride the lawful path
  (`AppConfigRevisions.write/4` — Store.put then revision record) so flag
  writes appear in the revisions history.

  Typed errors: `{:error, {code, message}}` (HTTP-mappable, 400 face) or
  `{:error, :not_found}` (404 face).
  """

  alias Smalt.AppConfigRevisions

  @flag_prefix ".appconfig.featureflag/"
  @content_type "application/vnd.microsoft.appconfig.ff+json;charset=utf-8"

  # ------------------------------------------------------------------
  # CRUD
  # ------------------------------------------------------------------

  @doc "Write/replace a feature flag row. body is a binary JSON or a map."
  @spec put_flag(String.t(), String.t() | map(), String.t(), map()) ::
          {:ok, map()} | {:error, {String.t(), String.t()}}
  def put_flag(name, body, label \\ "", tags \\ %{}) do
    with :ok <- valid_name?(name),
         {:ok, flag} <- parse_body(body) do
      row = %{
        "key" => @flag_prefix <> name,
        "label" => label,
        "value" => Jason.encode!(flag),
        "contentType" => @content_type,
        "tags" => tags,
        "etag" => quote_etag(name, label, flag),
        "new_etag" => true,
        "locked" => false,
        "last_modified" => System.system_time(:second)
      }

      AppConfigRevisions.write(@flag_prefix <> name, label, read_existing(name, label), row)
    end
  end

  @doc "Read one flag: {:ok, flag_map} | {:error, :not_found} | {:error, {code, msg}}."
  @spec get_flag(String.t(), String.t()) ::
          {:ok, map()} | {:error, :not_found | {String.t(), String.t()}}
  def get_flag(name, label \\ "") do
    case read_existing(name, label) do
      {:ok, row} -> decode_value(row)
      :error -> {:error, :not_found}
    end
  end

  @doc "List flags for a label (key-sorted). Each element is {:ok, flag} | {:error, ...} per row."
  @spec list_flags(String.t()) :: [map()]
  def list_flags(label \\ "") do
    if store_ready?() do
      :ets.tab2list(:smalt_appconfig)
      |> Enum.filter(fn {{k, l}, _rec} -> l == label and String.starts_with?(k, @flag_prefix) end)
      |> Enum.map(fn {{k, _l}, rec} ->
        name = String.replace_prefix(k, @flag_prefix, "")
        {:ok, flag} = decode_value(rec)
        %{"name" => name, "label" => label} |> Map.merge(flag)
      end)
      |> Enum.sort_by(& &1["name"])
    else
      []
    end
  end
  @doc """
  Evaluate a feature flag per Microsoft.FeatureManagement semantics.
  ctx: %{"user_id" => binary|nil, "groups" => [binary]}. Returns
  true | false | :undefined (missing or unreadable flag).
  """
  @spec evaluate(String.t(), map(), String.t()) :: boolean() | :undefined
  def evaluate(name, ctx \\ %{}, label \\ "") do
    case get_flag(name, label) do
      {:ok, flag} -> eval_enabled(flag, name, ctx)
      _missing_or_malformed -> :undefined
    end
  end

  @doc "Delete a flag row. {:ok, name} | {:error, :not_found}."
  @spec delete_flag(String.t(), String.t()) :: {:ok, String.t()} | {:error, :not_found}
  def delete_flag(name, label \\ "") do
    case read_existing(name, label) do
      {:ok, _row} ->
        true = :ets.delete(:smalt_appconfig, {@flag_prefix <> name, label})
        {:ok, name}

      _ ->
        {:error, :not_found}
    end
  end

  # ------------------------------------------------------------------
  # Evaluation
  # ------------------------------------------------------------------

  defp eval_enabled(flag, name, ctx) do
    if flag["enabled"] === true do
      flag_filters(flag)
      |> Enum.reduce_while(true, fn f, _acc ->
        case eval_filter(f, name, ctx) do
          true -> {:cont, true}
          false -> {:halt, false}
        end
      end)
    else
      false
    end
  end

  defp flag_filters(flag) do
    flag
    |> Map.get("conditions", %{})
    |> Map.get("client_filters", [])
    |> List.wrap()
  end

  # AND-composition; unknown filter name or evaluation error → false.
  defp eval_filter(%{"name" => fname} = f, flag_name, ctx) do
    try do
      case fname do
        "TimeWindowFilter" -> eval_time_window(f["parameters"] || %{})
        "TargetingFilter" -> eval_targeting(flag_name, f["parameters"] || %{}, ctx)
        _unknown -> false
      end
    rescue
      # ARMSTRONG fix 2: narrowed rescue. Only known eval-data exception
      # classes (badmap on malformed filter parameters, raw :erlang errors)
      # fold to the conservative `false` verdict — with telemetry, so a
      # filter error is never silent. Unknown raises propagate (let-it-crash):
      # an evaluation bug must not be absorbed into a business verdict.
      e in [ArgumentError, ErlangError] ->
        :telemetry.execute([:smalt, :appconfig, :filter_error], %{count: 1}, %{
          flag: flag_name,
          filter: fname,
          error: Exception.format(:error, e)
        })

        false
    end
  end

  defp eval_filter(_, _, _), do: false

  defp eval_time_window(params) do
    now = DateTime.utc_now()
    from = parse_rfc3339(params["From"] || params["from"])
    to = parse_rfc3339(params["To"] || params["to"])

    cond do
      from != nil and to != nil ->
        DateTime.compare(now, from) != :lt and DateTime.compare(now, to) != :gt

      from != nil ->
        DateTime.compare(now, from) != :lt

      to != nil ->
        DateTime.compare(now, to) != :gt

      :else ->
        false
    end
  end

  defp parse_rfc3339(s) when is_binary(s) do
    case DateTime.from_iso8601(s) do
      {:ok, dt, _off} -> dt
      _ -> nil
    end
  end

  defp parse_rfc3339(_), do: nil

  defp eval_targeting(flag_name, params, ctx) do
    audience = params["Audience"] || params["audience"] || %{}
    user_id = ctx["user_id"]

    cond do
      not is_binary(user_id) ->
        false

      user_id in List.wrap(audience["Users"]) ->
        true

      :else ->
        pct =
          audience["Groups"]
          |> List.wrap()
          |> Enum.find_value(fn
            %{"Name" => gname, "RolloutPercentage" => p} ->
              if user_group_member?(ctx, gname), do: p, else: nil

            %{name: gname, rollout_percentage: p} ->
              if user_group_member?(ctx, gname), do: p, else: nil

            _ ->
              nil
          end) || audience["DefaultRolloutPercentage"] || 0

        rollout_hit?(flag_name, user_id, pct)
    end
  end

  defp user_group_member?(ctx, gname) do
    gname != nil and to_string(gname) in Enum.map(List.wrap(ctx["groups"] || []), &to_string/1)
  end

  @doc """
  Deterministic rollout: MD5(name <> 0xFF <> user_id) first 4 bytes as uint32
  mod 100. MD5 is chosen (not crypto strength — stability): it is deterministic
  across runs/nodes and does not mint atoms; any stable digest would do and the
  hash function is an implementation detail behind rollout_hit?/3.
  """
  def rollout_hit?(flag_name, user_id, pct) when pct in 0..100 do
    bucket =
      :crypto.hash(:md5, to_string(flag_name) <> <<0xFF>> <> to_string(user_id))
      |> :binary.part(0, 4)
      |> :binary.decode_unsigned()

    rem(bucket, 100) < pct
  end

  def rollout_hit?(_, _, pct) when is_integer(pct), do: pct <= 0
  def rollout_hit?(_, _, _), do: false

  # ------------------------------------------------------------------
  # Internals
  # ------------------------------------------------------------------

  defp valid_name?(name) when is_binary(name) and byte_size(name) > 0, do: :ok
  defp valid_name?(_), do: {:error, {"InvalidFeatureFlagName", "feature flag name must be a non-empty string"}}

  defp parse_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, m} -> parse_body(m)
      _ -> {:error, {"InvalidFeatureFlag", "value must be valid feature-flag JSON"}}
    end
  end

  defp parse_body(%{} = m) do
    with {:ok, _} <- require_enabled(m) do
      filters =
        case get_in(m, ["conditions", "client_filters"]) do
          nil -> []
          fl when is_list(fl) -> Enum.map(fl, &normalize_filter/1)
          _ -> {:error, {"InvalidFeatureFlag", "conditions.client_filters must be a list"}}
        end

      case filters do
        {:error, _} = err -> err
        fl -> {:ok, %{"enabled" => m["enabled"], "conditions" => %{"client_filters" => fl}}}
      end
    end
  end

  defp parse_body(_), do: {:error, {"InvalidFeatureFlag", "value must be a JSON object"}}

  defp require_enabled(%{"enabled" => e}) when is_boolean(e), do: {:ok, e}
  defp require_enabled(_), do: {:error, {"InvalidFeatureFlag", "\"enabled\" must be a boolean"}}

  defp normalize_filter(%{"name" => n} = f) when is_binary(n) do
    %{"name" => n, "parameters" => (is_map(f["parameters"]) && f["parameters"]) || %{}}
  end

  defp normalize_filter(%{name: n} = f) when is_binary(n) do
    %{"name" => n, "parameters" => (is_map(f.parameters) && f.parameters) || %{}}
  end

  defp normalize_filter(_), do: {:error, {"InvalidFeatureFlag", "each client_filter needs a string name"}}

  defp decode_value(row) do
    case Jason.decode(row["value"]) do
      {:ok, m} when is_map(m) -> {:ok, m}
      _ -> {:error, {"InvalidFeatureFlag", "stored value is not valid feature-flag JSON"}}
    end
  end

  defp read_existing(name, label) do
    if store_ready?() do
      Smalt.Store.get(:smalt_appconfig, {@flag_prefix <> name, label})
    else
      :error
    end
  end

  defp store_ready?, do: :ets.info(:smalt_appconfig) != :undefined

  defp quote_etag(name, label, flag) do
    "\""
      <> Base.encode64(:crypto.hash(:md5, :erlang.term_to_binary({name, label, flag})))
      <> "\""
  end
end

defmodule Smalt.DataPlane.AppConfigKeySelect do
  @moduledoc """
  Unified App Config key-selector matching law (KD-A12 close, v26.11.6).

  ONE law, both faces (the live `/kv` list filter AND the snapshot key
  selector — previously `/kv` used an exact-or-glob grammar while snapshot
  selection was prefix-only, a shared-law inconsistency mirrored across
  smalt and arcus):

    - a `nil` or empty pattern matches everything;
    - a pattern containing `*` is a GLOB: `*` is the wildcard, every other
      byte literal — leading (`*access`), trailing (`tenant/*`) and mid
      (`a*c`) stars all match, including multiple stars;
    - a starless pattern is a PREFIX match (`tenant/` selects every key
      under the `tenant/` segment).

  Label filters are NOT this law: the `/kv` label query filter delegates
  here (same grammar on the label dimension, smalt `/kv` law), while
  snapshot label selectors stay EXACT (Azure parity posture).
  """

  @doc """
  Match `value` against `pattern` under the unified key-selector law.
  Non-binary values (a missing key/label on a record) never match a
  present pattern; `nil`/`""` patterns match everything.
  """
  @spec match(term(), term()) :: boolean()
  def match(_value, nil), do: true
  def match(_value, ""), do: true

  def match(value, pattern) when is_binary(value) and is_binary(pattern) do
    case String.split(pattern, "*") do
      # starless: prefix law
      [starless] ->
        String.starts_with?(value, starless)

      # glob law: exact/trailing/leading/mid '*' split
      parts ->
        [first | mid] = parts
        last = List.last(mid)

        if String.starts_with?(value, first) do
          rest = String.replace_prefix(value, first, "")

          case glob_mid(rest, Enum.drop(mid, -1)) do
            :nomatch -> false
            rest2 -> String.ends_with?(rest2, last)
          end
        else
          false
        end
    end
  end

  def match(_non_binary, _pattern), do: false

  # Consume the middle segments left-to-right at their FIRST occurrence
  # (the arcus matchGlob law — greedy-prefix, not backtracking).
  defp glob_mid(rest, []), do: rest

  defp glob_mid(rest, [part | mid]) do
    case String.split(rest, part, parts: 2) do
      [_l, r] -> glob_mid(r, mid)
      [_only] -> :nomatch
    end
  end
end

defmodule Smalt.DataPlane.AppConfigKvRefs do
  @moduledoc """
  Azure App Configuration -> Key Vault secret-reference resolution (lane S4,
  v26.10.29, census row R11): the container-app technique where a config value
  or an App Configuration key-value is not the secret material itself but a
  `@Microsoft.KeyVault(...)` reference, resolved by the platform into the
  container env contract at start.

  Two reference surfaces, one resolver:

    - Env-contract references (ACA/App Service env injection):
      `@Microsoft.KeyVault(SecretUri=...)` and
      `@Microsoft.KeyVault(VaultName=...;SecretName=...;SecretVersion=...)`,
      the documented real grammar, carried as plain env values.

    - App Configuration keyvaultref rows (r7 landed the verbatim passthrough):
      contentType `application/vnd.microsoft.appconfig.keyvaultref+json`,
      value `{"uri": "https://{vault}.vault.azure.net/secrets/{name}/{version?}"}`.
      The row is stored unresolved; this module is the platform-side
      resolution the real AzureAppConfiguration provider performs when a
      consumer asks for the effective value.

  Resolution law (emulator posture, disclosed):

    - single-vault substrate: the vault host in a reference is parsed and
      carried, but resolution matches by secret NAME plus optional version,
      never by host - the substrate's KD-15 vault face is one vault;
    - secrets are read from the real `:smalt_vault_secrets` Store rows the
      wire `PUT /secrets/:name` face (and the real `@azure/keyvault-secrets`
      SecretClient) writes - no shadow copy, no mock;
    - a version-addressed reference resolves the RETAINED version row
      `{name, version}` (KD-184/185 retained-version parity); the newest
      version wins for bare references (last-write `created_seq` order, never
      lexically-greatest-UUID);
    - typed refusals (never silent): unknown secret -> `SecretNotFound` (404
      face), disabled secret -> `SecretDisabled` (403 face), unknown version ->
      `VersionNotFound` (404 face), malformed reference ->
      `InvalidKeyVaultReference` (400 face). Resolution is a pure read - it
      never writes the vault or the kv plane.

  The wire is the existing r7 `/kv` face (references stored verbatim, never
  resolved server-side) plus the existing `/secrets` face; this module adds
  the missing R11 technique - resolution INTO the env contract - without a
  single router edit (route files are not lane S4 ownership).
  """

  alias Smalt.Store

  @kv_ref_content_type "application/vnd.microsoft.appconfig.keyvaultref+json"
  @sentinel "@Microsoft.KeyVault("

  @doc "The App Configuration keyvaultref content type (r7 verbatim storage)."
  def kv_ref_content_type, do: @kv_ref_content_type

  @typedoc "A parsed reference: which secret, which (optional) version."
  @type ref :: %{
          required(:vault_host) => String.t(),
          required(:vault_name) => String.t() | nil,
          required(:secret_name) => String.t(),
          required(:secret_version) => String.t() | nil,
          required(:raw) => String.t()
        }

  @typedoc "Resolution outcome per env name."
  @type resolution ::
          {:ok, String.t()} | {:error, %{status: pos_integer(), code: String.t(), message: String.t()}}

  # ---------------------------------------------------------------------------
  # Parsing
  # ---------------------------------------------------------------------------

  @doc """
  Parse a candidate value.

      {:ok, {:literal, value}}                  - no @Microsoft.KeyVault( sentinel
      {:ok, {:ref, %{...}}}                     - a well-formed reference
      {:error, {:ref_parse, code, message}}     - sentinel present, grammar broken

  Both documented real forms parse:

      @Microsoft.KeyVault(SecretUri=.../secrets/db-conn)
      @Microsoft.KeyVault(SecretUri=.../secrets/db-conn/<version>)
      @Microsoft.KeyVault(VaultName=myvault;SecretName=db-conn)
      @Microsoft.KeyVault(VaultName=myvault;SecretName=db-conn;SecretVersion=v)
  """
  @spec parse(String.t() | nil) ::
          {:ok, {:literal, String.t() | nil}}
          | {:ok, {:ref, ref()}}
          | {:error, {:ref_parse, String.t(), String.t()}}
  def parse(value) when is_binary(value) do
    case String.trim(value) do
      trimmed = @sentinel <> rest -> parse_ref(trimmed, rest)
      _literal -> {:ok, {:literal, value}}
    end
  end

  def parse(nil), do: {:ok, {:literal, nil}}

  defp parse_ref(raw, rest) do
    with {:ok, inner} <- close_paren(rest),
         {:ok, params} <- split_params(inner) do
      cond do
        Map.has_key?(params, "SecretUri") ->
          uri = params["SecretUri"]

          case parse_secret_uri(uri, raw) do
            {:ok, parsed} ->
              if parsed.secret_name in [nil, ""] do
                {:error, {:ref_parse, "InvalidKeyVaultReference", "reference carries no secret name"}}
              else
                {:ok, {:ref, parsed}}
              end

            err ->
              err
          end

        Map.has_key?(params, "VaultName") and Map.has_key?(params, "SecretName") ->
          vault = params["VaultName"]

          {:ok,
           {:ref,
            %{
              vault_host: default_host(vault),
              vault_name: vault,
              secret_name: params["SecretName"],
              secret_version: params["SecretVersion"],
              raw: raw
            }}}

        true ->
          {:error,
           {:ref_parse, "InvalidKeyVaultReference",
            "expected SecretUri=... or VaultName=...;SecretName=... inside @Microsoft.KeyVault(...)"}}
      end
    end
  end

  defp default_host(nil), do: nil
  defp default_host(""), do: nil
  defp default_host(vault), do: vault <> ".vault.azure.net"

  defp close_paren(rest) do
    if String.ends_with?(rest, ")") do
      {:ok, String.slice(rest, 0, byte_size(rest) - 1)}
    else
      {:error,
       {:ref_parse, "InvalidKeyVaultReference",
        "reference is not closed with ')': " <> String.slice(rest, 0, 40)}}
    end
  end

  # `;`-separated Key=Value pairs, whitespace-tolerant. Unknown members are
  # kept (forward parity with the real grammar's extensibility).
  defp split_params(inner) do
    pairs =
      inner
      |> String.split(";")
      |> Enum.reduce_while({:ok, %{}}, fn pair, {:ok, acc} ->
        case String.split(pair, "=", parts: 2) do
          [k, v] -> {:cont, {:ok, Map.put(acc, String.trim(k), String.trim(v))}}
          _ -> {:halt, {:error, {:ref_parse, "InvalidKeyVaultReference", "malformed Key=Value segment"}}}
        end
      end)

    case pairs do
      {:ok, _} = ok -> ok
      err -> err
    end
  end

  # SecretUri grammar: https://{host}/secrets/{name}[/{version}]. The host
  # segment is required to look like a vault host (non-empty, one label or
  # more); the emulator resolves by name only, so host is carried not matched.
  defp parse_secret_uri(uri, raw) when is_binary(uri) do
    case URI.new(uri) do
      {:ok, %URI{host: host, path: path}} when is_binary(host) and host != "" ->
        segments =
          path
          |> String.split("/", trim: true)

        case segments do
          ["secrets", name] ->
            {:ok,
             %{
               vault_host: host,
               vault_name: vault_name_from_host(host),
               secret_name: name,
               secret_version: nil,
               raw: raw
             }}

          ["secrets", name, version] ->
            {:ok,
             %{
               vault_host: host,
               vault_name: vault_name_from_host(host),
               secret_name: name,
               secret_version: version,
               raw: raw
             }}

          _ ->
            {:error,
             {:ref_parse, "InvalidKeyVaultReference",
              "SecretUri path must be /secrets/{name}[/{version}] (got: " <> uri <> ")"}}
        end

      _ ->
        {:error,
         {:ref_parse, "InvalidKeyVaultReference", "SecretUri is not an absolute https URI"}}
    end
  end

  defp parse_secret_uri(_, _),
    do: {:error, {:ref_parse, "InvalidKeyVaultReference", "SecretUri must be a string"}}

  defp vault_name_from_host(host) do
    case String.split(host, ".", parts: 2) do
      [name | _] -> name
      _ -> nil
    end
  end

  # ---------------------------------------------------------------------------
  # Env-contract resolution (the R11 close)
  # ---------------------------------------------------------------------------

  @doc """
  Resolve an env contract: `spec` maps env name -> value (binary), where any
  value may be a `@Microsoft.KeyVault(...)` reference. Returns
  `{:ok, %{env => resolved_binary}}` or
  `{:error, {env_name, %{status: , code: , message: }}}` for the FIRST
  failing reference (deterministic: keys sorted). Literal values pass
  through byte-identically.
  """
  @spec resolve_env(%{String.t() => String.t()}) ::
          {:ok, %{String.t() => String.t()}}
          | {:error, {String.t(), %{status: pos_integer(), code: String.t(), message: String.t()}}}
  def resolve_env(spec) when is_map(spec) do
    spec
    |> Map.new(fn
      {name, %{"value" => v}} -> {name, v}
      {name, v} -> {name, v}
    end)
    |> Enum.sort(fn {a, _}, {b, _} -> a <= b end)
    |> Enum.reduce_while({:ok, %{}}, fn {name, value}, {:ok, acc} ->
      case parse(value) do
        {:ok, {:literal, v}} ->
          {:cont, {:ok, Map.put(acc, name, v)}}

        {:ok, {:ref, parsed}} ->
          case resolve_ref(parsed) do
            {:ok, secret_value} -> {:cont, {:ok, Map.put(acc, name, secret_value)}}
            {:error, failure} -> {:halt, {:error, {name, failure}}}
          end

        {:error, {:ref_parse, code, message}} ->
          {:halt, {:error, {name, %{status: 400, code: code, message: message}}}}
      end
    end)
  end

  @doc """
  Resolve an App Configuration keyvaultref record (the r7 verbatim row):
  `record` is a kv record map (wire or Store shape) whose contentType is the
  keyvaultref content type and whose value is `{"uri": ...}`. Returns the
  same shapes as `resolve_env/1` (wrapped in a kv-shaped tuple:
  `{:ok, {:secret, value}}` / `{:error, failure}`).
  """
  @spec resolve_kv(map()) ::
          {:ok, {:secret, String.t()}}
          | {:error, %{status: pos_integer(), code: String.t(), message: String.t()}}
  def resolve_kv(%{"value" => value} = record) when is_binary(value) do
    ct = record["contentType"] || record["content_type"]

    if ct == @kv_ref_content_type do
      case Jason.decode(value) do
        {:ok, %{"uri" => uri}} when is_binary(uri) ->
          case parse_secret_uri(uri, uri) do
            {:ok, parsed} -> resolve_ref(parsed) |> wrap_kv()
            {:error, {:ref_parse, code, message}} -> {:error, %{status: 400, code: code, message: message}}
          end

        {:ok, _} ->
          {:error, %{status: 400, code: "InvalidKeyVaultReference", message: "keyvaultref value must be {\"uri\": ...}"}}

        {:error, _} ->
          {:error, %{status: 400, code: "InvalidKeyVaultReference", message: "keyvaultref value is not valid JSON"}}
      end
    else
      {:error, %{status: 400, code: "InvalidKeyVaultReference", message: "contentType is not the keyvaultref content type"}}
    end
  end

  defp wrap_kv({:ok, value}), do: {:ok, {:secret, value}}
  defp wrap_kv({:error, f}), do: {:error, f}

  # ---------------------------------------------------------------------------
  # Secret fetch (real vault rows, no mock)
  # ---------------------------------------------------------------------------

  @doc """
  Fetch the effective secret value for a parsed reference from the real
  `:smalt_vault_secrets` Store rows. Bare reference -> newest version
  (last-write `created_seq` order). Version reference -> the retained
  `{name, version}` row.
  """
  @spec resolve_ref(ref()) :: resolution()
  def resolve_ref(%{secret_name: name, secret_version: nil}) when is_binary(name) do
    case Store.get(:smalt_vault_secrets, name) do
      {:ok, record} ->
        with :ok <- enabled?(record) do
          {:ok, record["value"]}
        end

      :error ->
        {:error, %{status: 404, code: "SecretNotFound", message: "secret #{name} not found in the vault"}}

      {:error, :not_found} ->
        {:error, %{status: 404, code: "SecretNotFound", message: "secret #{name} not found in the vault"}}
    end
  end

  def resolve_ref(%{secret_name: name, secret_version: version}) when is_binary(name) and is_binary(version) do
    case Store.get(:smalt_vault_secrets, {name, version}) do
      {:ok, record} ->
        with :ok <- enabled?(record) do
          {:ok, record["value"]}
        end

      :error ->
        case Store.get(:smalt_vault_secrets, name) do
          {:ok, _} ->
            {:error, %{status: 404, code: "VersionNotFound", message: "version #{version} of secret #{name} not found"}}

          :error ->
            {:error, %{status: 404, code: "SecretNotFound", message: "secret #{name} not found in the vault"}}

          {:error, :not_found} ->
            {:error, %{status: 404, code: "SecretNotFound", message: "secret #{name} not found in the vault"}}
        end
    end
  end

  defp enabled?(%{"attributes" => %{"enabled" => false}}),
    do: {:error, %{status: 403, code: "SecretDisabled", message: "secret is disabled"}}

  defp enabled?(_), do: :ok

  # ---------------------------------------------------------------------------
  # Readiness
  # ---------------------------------------------------------------------------

  @doc "True when the vault + kv stores are up (wire readiness gate)."
  def ready? do
    :ets.info(:smalt_vault_secrets) != :undefined
  end
end

defmodule Smalt.AppConfigRevisions do
  @moduledoc """
  Wave-6 lane w6ao - App Configuration revision history (Azure /revisions face).

  Every kv write on the appconfig plane records an immutable revision row
  (key, label, value, contentType, tags, etag, last_modified). Revisions are
  keyed by etag - never rewritten, only appended. `restore/2` takes a revision
  etag and re-materializes it as the current kv row with a FRESH etag (the
  revision row itself is immutable - history grows, never rewrites).

  ## Write-path seam (documented per lane contract)

  The egress kv_write lives inside the w6R router split (egress/AppConfig.ex,
  in-flight - no edits permitted under the wave-6 router hold). The seam is
  MODULE-LEVEL: `record/1` is the single hook the egress write path calls
  (AppConfigRevisions.record(record) right after the kv Store.put), and the
  one-line call-site + mount drafts are staged in tmp/w6ao_router_patch.txt
  for post-split application. Until applied, revisions are recorded for any
  write that goes through this module's `write/4`, which performs the
  Store.put + revision recording in the one lawful order.

  ## Table law

  :smalt_appconfig_revisions is module-owned ETS (:ordered_set keyed {etag,
  key, label}), created with the shadow-table heir law (3-tuple heir to
  Process.whereis(:init)); `ensure_table/0` is lazy + idempotent. Not a
  generated StoreTables entry - that file is mix smalt.gen replay-fenced,
  never hand-edited.
  """

  @table :smalt_appconfig_revisions

  @doc "Ensure the revisions table exists (idempotent, heir'd to init)."
  @spec ensure_table() :: :ok
  def ensure_table do
    if :ets.info(@table) == :undefined do
      heir =
        case Process.whereis(:init) do
          init when is_pid(init) -> [{:heir, init, []}]
          _ -> []
        end

      try do
        :ets.new(
          @table,
          heir ++
            [
              :ordered_set,
              :public,
              :named_table,
              read_concurrency: true,
              write_concurrency: true
            ]
        )
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  defp store_ready?, do: :ets.info(:smalt_appconfig) != :undefined

  @doc """
  Record a revision row from a kv record (the egress write-path hook).
  Idempotent per etag; a nil-etag record is refused (typed).
  Returns :ok | {:error, :invalid_record}.
  """
  @spec record(map()) :: :ok | {:error, :invalid_record}
  def record(%{"key" => key, "label" => label, "etag" => etag} = kv)
      when is_binary(key) and is_binary(label) and is_binary(etag) do
    ensure_table()

    row = {etag, key, label}

    rev = revision_row(kv) |> Map.put("seq", :erlang.unique_integer([:monotonic, :positive]))

    case :ets.insert_new(@table, {row, rev}) do
      true -> :ok
      false -> :ok
    end
  end

  def record(_), do: {:error, :invalid_record}

  @doc """
  The lawful write path: Store.put the kv record, then record its revision.
  Returns {:ok, record}. (Mirrors what the staged egress call-site does.)
  """
  @spec write(String.t(), String.t(), :error | {:ok, map()}, map()) :: {:ok, map()}
  def write(key, label, _existing, record) do
    Smalt.Store.put(:smalt_appconfig, {key, label}, record)
    record(record)
    {:ok, record}
  end

  @doc """
  List revisions. Filters (Azure /revisions parity):
    key:      glob (exact, or `*` prefix/suffix match; nil = all)
    label:    glob (same grammar; nil = all)
    end_time: POSIX seconds; revisions with last_modified <= end_time only
  Revisions render most-recent-first by {last_modified, etag}.
  """
  @spec list(keyword() | map()) :: [map()]
  def list(filters \\ %{}) do
    filters = Map.new(filters)
    ensure_table()

    :ets.tab2list(@table)
    |> Enum.map(fn {_row, rev} -> rev end)
    |> Enum.filter(fn rev ->
      glob_match?(rev["key"], filters[:key] || filters["key"]) and
        glob_match?(rev["label"], filters[:label] || filters["label"]) and
        end_time_match?(rev["last_modified"], filters[:end_time] || filters["end_time"])
    end)
    |> Enum.sort_by(& &1["seq"], :desc)
  end

  @doc """
  Restore a revision by etag: re-materialize it as the current kv row with a
  FRESH etag (content restored, etag re-stamped), record the restored state as
  a new revision. Returns {:ok, restored_record} | {:error, :not_found} (404
  face: unknown revision etag) | {:error, :store_not_ready}.
  """
  @spec restore(String.t(), keyword()) :: {:ok, map()} | {:error, :not_found | :store_not_ready}
  def restore(revision_etag, opts \\ []) do
    ensure_table()

    found =
      :ets.tab2list(@table)
      |> Enum.find(fn {_row, rev} -> rev["etag"] == revision_etag end)

    case found do
      nil ->
        {:error, :not_found}

      {_row, rev} ->
        if store_ready?() do
          key = rev["key"]
          label = rev["label"]

          fresh_etag = quote_etag(key, label, rev["value"], rev["contentType"])

          restored = %{
            "key" => key,
            "label" => label,
            "value" => rev["value"],
            "contentType" => rev["contentType"],
            "tags" => rev["tags"] || %{},
            "locked" => false,
            "etag" => fresh_etag,
            "last_modified" => System.system_time(:second)
          }

          label_key = {key, label}
          Smalt.Store.put(:smalt_appconfig, label_key, restored)
          record(restored)

          if opts[:wire], do: {:ok, revision_wire(restored)}, else: {:ok, restored}
        else
          {:error, :store_not_ready}
        end
    end
  end

  @doc "Count of revision rows (witness/diagnostic)."
  @spec count() :: non_neg_integer()
  def count do
    ensure_table()
    :ets.info(@table, :size)
  end

  # --- internals -----------------------------------------------------------

  defp revision_row(kv) do
    %{
      "key" => kv["key"],
      "label" => kv["label"],
      "value" => kv["value"],
      "contentType" => kv["contentType"],
      "tags" => kv["tags"] || %{},
      "etag" => kv["etag"],
      "last_modified" => kv["last_modified"] || System.system_time(:second)
    }
  end

  defp quote_etag(key, label, value, ct) do
    hash =
      :crypto.hash(:sha256, :erlang.term_to_binary({key, label, value, ct, System.system_time()}))
      |> Base.encode16()

    "\"" <> hash <> "\""
  end

  # Same glob grammar as the w6l kv faces: exact, or `*` prefix/suffix combo.
  defp glob_match?(_v, nil), do: true
  defp glob_match?(_v, "*"), do: true

  defp glob_match?(value, pattern) when is_binary(value) and is_binary(pattern) do
    case String.split(pattern, "*", parts: 2) do
      [exact] -> value == exact
      [prefix, ""] -> String.starts_with?(value, prefix)
      [prefix, suffix] -> String.starts_with?(value, prefix) and String.ends_with?(value, suffix)
    end
  end

  defp glob_match?(_non_binary, _pattern), do: false

  defp end_time_match?(_ts, nil), do: true

  defp end_time_match?(ts, end_time) when is_integer(ts) and is_integer(end_time),
    do: ts <= end_time

  defp end_time_match?(_ts, _bad), do: false

  @doc "Azure /revisions wire shape (items entry)."
  @spec revision_wire(map()) :: map()
  def revision_wire(rev) do
    %{
      "key" => rev["key"],
      "label" => rev["label"],
      "value" => rev["value"],
      "contentType" => rev["contentType"],
      "tags" => rev["tags"],
      "etag" => rev["etag"],
      "last_modified" => rev["last_modified"]
    }
  end
end

defmodule Smalt.DataPlane.AppConfigSnapshots do
  @moduledoc """
  Azure App Configuration snapshots (point-in-time frozen KV selections).

  Azure parity surface (Azure.AppConfiguration snapshots API):

    - `create/3` — PUT /snapshots/{name}: select KV records by key filter
      (the UNIFIED selector law, `Smalt.DataPlane.AppConfigKeySelect`:
      starless = prefix, '*' = wildcard glob — the same grammar as the
      `/kv` list filter, KD-A12 close) and label filter (exact match),
      freeze a deep copy of the selection, and walk
      `provisioning -> ready` synchronously (the emulator has no async
      provisioning arm; itemCount is final at `ready`).
    - `get/1` — GET /snapshots/{name}: snapshot settings + `itemCount`.
    - `kv_view/1` — GET /snapshots/{name}/kv: read-only view of the FROZEN
      records. Snapshot semantics = point-in-time freeze: later mutations of
      the live `:smalt_appconfig` table never leak into an existing snapshot.
    - `archive/1` — POST /snapshots/{name}/archive: `ready -> archived`.
    - `purge/1` — delete an ARCHIVED snapshot. Purging a non-archived
      snapshot is a typed refusal, never a silent delete.

  Typed errors are `{:error, {code, message}}` tuples; the HTTP mapping
  (400/404/409) lives in the egress route fragment (egress-owned).

  Storage: module-owned ETS table `:smalt_appconfig_snapshots` (created
  lazily by `ensure_table/0`; NOT part of the generated Store registry —
  the registry is `mix smalt.gen`-generated and snapshot lifetime is
  bounded by the appconfig plane that owns `:smalt_appconfig`, so a
  registry edit is not required). Records are deep-copied into the
  snapshot at creation; the frozen copies are never written back.
  """

  @table :smalt_appconfig_snapshots

  alias Smalt.DataPlane.AppConfigKeySelect
  alias Smalt.Store

  @typedoc "Typed refusal: {HTTP-mappable code, message}"
  @type typed_error :: {:error, {String.t(), String.t()}}

  @doc "Create (or lazily return) the module-owned snapshot table."
  @spec ensure_table() :: :ok
  def ensure_table do
    if :ets.info(@table) == :undefined do
      # KD-117 heir class (mirrors KeyVaultActions.ensure_deleted_table/0,
      # fix disclosed by the W3A egress lane): the first creator is a Bandit
      # request task — without an heir the table DIES with that request
      # process and every later request sees a fresh empty table (witnessed:
      # PUT /snapshots 201 then GET /snapshots/:name 404 on the same beam).
      # Heir to :init (permanent, node-local) makes the table outlive its
      # creator; the ArgumentError rescue keeps the create race fail-safe.
      heir =
        case Process.whereis(:init) do
          init when is_pid(init) -> [{:heir, init, []}]
          _ -> []
        end

      try do
        :ets.new(
          @table,
          heir ++
            [
              :set,
              :public,
              :named_table,
              {:read_concurrency, true},
              {:write_concurrency, true}
            ]
        )
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  @doc """
  Freeze a snapshot of the KV selection named `name`.

  `filters` (JSON-shaped map):
    - `"filters"` — list of `{"key": <prefix>, "label": <exact label>}`
      selector maps (a bare `"key"`/`"label"` map is also accepted).
    - `"composition"` — `"key"` (default) or `"label"`: whether selection
      keys compose across selectors (OR within key, AND with label) — the
      Azure composition field. Any other value is a typed
      `InvalidComposition` refusal.

  Selection semantics are the unified selector law (KD-A12, shared with
  the live `/kv` list route via `Smalt.DataPlane.AppConfigKeySelect`):
  key filter is prefix-or-glob (starless = prefix, '*' = wildcard), label
  filter is exact. An empty selection is legal (Azure
  allows itemCount 0) but `nil`/malformed filters are a typed refusal.
  The selected records are deep-copied at creation — this IS the freeze.
  Status walks `provisioning -> ready` before returning.
  """
  @spec create(String.t(), map(), [map()]) ::
          {:ok, map()} | typed_error()
  def create(name, filters, kv_records)
      when is_binary(name) and is_map(filters) and is_list(kv_records) do
    ensure_table()

    case Store.get(@table, name) do
      {:ok, _} ->
        {:error, {"SnapshotExists", "snapshot #{name} already exists"}}

      :error ->
        with {:ok, selectors} <- parse_selectors(filters),
             {:ok, composition} <- parse_composition(filters) do
          selected = select(kv_records, selectors, composition)

          record =
            %{
              "name" => name,
              "filters" => %{"filters" => selectors, "composition" => composition},
              "status" => "provisioning",
              "item_count" => length(selected),
              "items" => deep_copy(selected),
              "created" => System.system_time(:second)
            }
            # provisioning -> ready walks synchronously; itemCount final at ready
            |> Map.put("status", "ready")
            |> then(&Map.put(&1, "etag", snapshot_etag(&1)))

          :ets.insert(@table, {name, record})
          {:ok, record}
        end
    end
  end

  @doc "GET /snapshots/{name}: settings + itemCount, or a typed NotFound."
  @spec get(String.t()) :: {:ok, map()} | typed_error()
  def get(name) when is_binary(name) do
    ensure_table()

    case Store.get(@table, name) do
      {:ok, record} -> {:ok, public_record(record)}
      :error -> {:error, {"SnapshotNotFound", "snapshot #{name} does not exist"}}
    end
  end

  @doc """
  GET /snapshots/{name}/kv: the frozen KV view (read-only). Returns the
  deep-copied records as stored at creation; live-table mutations since
  then are invisible here by construction. Refuses unknown names and —
  because an archived snapshot's KV view is no longer servable per Azure
  parity posture pinned below — archived snapshots with `SnapshotArchived`.
  """
  @spec kv_view(String.t()) :: {:ok, [map()]} | typed_error()
  def kv_view(name) when is_binary(name) do
    ensure_table()

    case Store.get(@table, name) do
      :error ->
        {:error, {"SnapshotNotFound", "snapshot #{name} does not exist"}}

      {:ok, %{"status" => "archived"}} ->
        {:error,
         {"SnapshotArchived", "snapshot #{name} is archived; its kv view is no longer servable"}}

      {:ok, %{"items" => items}} ->
        {:ok, Enum.map(items, &public_kv/1)}
    end
  end

  @doc """
  POST /snapshots/{name}/archive: `ready -> archived`. Transition arm is
  typed: unknown name -> `SnapshotNotFound`; `provisioning` -> `Conflict`;
  already-archived -> `SnapshotAlreadyArchived`. The frozen items are kept
  (archive is a status flip, not a purge) but the kv view refuses.
  """
  @spec archive(String.t()) :: {:ok, map()} | typed_error()
  def archive(name) when is_binary(name) do
    ensure_table()
    transition(name, "ready", "archived", "SnapshotAlreadyArchived", "archive")
  end

  @doc """
  Delete an ARCHIVED snapshot. Unknown -> `SnapshotNotFound`; a snapshot in
  any other status -> `SnapshotNotArchived` (purge is the terminal arm;
  only `archived` is purgeable). Deletion is real (row removed).
  """
  @spec purge(String.t()) :: :ok | typed_error()
  def purge(name) when is_binary(name) do
    ensure_table()

    case Store.get(@table, name) do
      :error ->
        {:error, {"SnapshotNotFound", "snapshot #{name} does not exist"}}

      {:ok, %{"status" => "archived"}} ->
        :ets.delete(@table, name)
        :ok

      {:ok, %{"status" => other}} ->
        {:error,
         {"SnapshotNotArchived",
          "snapshot #{name} is #{other}; only archived snapshots can be purged"}}
    end
  end

  @doc "List all snapshots (settings, no frozen bodies), deterministic order."
  @spec list() :: [map()]
  def list do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.sort_by(fn {k, _} -> k end)
    |> Enum.map(fn {_, rec} -> public_record(rec) end)
  end

  # -- internals ------------------------------------------------------------

  defp transition(name, from, to, already_code, verb) do
    case Store.get(@table, name) do
      :error ->
        {:error, {"SnapshotNotFound", "snapshot #{name} does not exist"}}

      {:ok, %{"status" => ^from}} ->
        {:ok, record} = Store.get(@table, name)
        record = %{record | "status" => to, "etag" => snapshot_etag(record)}
        :ets.insert(@table, {name, record})
        {:ok, public_record(record)}

      {:ok, %{"status" => "provisioning"}} ->
        {:error,
         {"Conflict", "snapshot #{name} is provisioning; #{verb} requires status ready"}}

      {:ok, %{"status" => ^to}} ->
        {:error, {already_code, "snapshot #{name} is already #{to}"}}
    end
  end

  defp parse_selectors(%{"filters" => filters}) when is_list(filters) do
    selectors =
      Enum.map(filters, fn f ->
        %{"key" => Map.get(f, "key"), "label" => Map.get(f, "label")}
      end)

    if Enum.all?(selectors, fn s -> is_binary(s["key"]) or is_binary(s["label"]) end) do
      {:ok, selectors}
    else
      {:error,
       {"InvalidFilter", "each snapshot filter needs a string \"key\" and-or \"label\""}}
    end
  end

  defp parse_selectors(_) do
    {:error, {"InvalidFilter", "snapshot body requires a list \"filters\""}}
  end

  defp parse_composition(%{"composition" => c}) when c in ["key", "label"], do: {:ok, c}
  defp parse_composition(%{"composition" => other}) do
    {:error, {"InvalidComposition", "composition must be \"key\" or \"label\", got #{inspect(other)}"}}
  end
  defp parse_composition(_), do: {:ok, "key"}

  # Key composition: OR within selectors' key selectors (prefix-or-glob); label: AND-exact per
  # matched selector ("key" composition). "label" composition mirrors it
  # across labels. A record matches when some selector matches it on the
  # composition dimension and every selector match agrees on the other.
  defp select(records, selectors, "key") do
    Enum.filter(records, fn record ->
      Enum.any?(selectors, fn s ->
        key_match?(record, s["key"]) and label_match?(record, s["label"])
      end)
    end)
  end

  defp select(records, selectors, "label") do
    Enum.filter(records, fn record ->
      Enum.any?(selectors, fn s ->
        label_match?(record, s["label"]) and key_match?(record, s["key"])
      end)
    end)
  end

  # KD-A12 unified key-selector law: the snapshot key selector delegates to
  # the SAME helper as the /kv list filter — starless = prefix, '*' =
  # wildcard glob, nil/"" = match-all. Label selectors below stay EXACT.
  defp key_match?(_record, nil), do: true
  defp key_match?(record, pattern), do: AppConfigKeySelect.match(record["key"], pattern)

  defp label_match?(_record, nil), do: true
  defp label_match?(record, label), do: record["label"] == label

  # Structural deep copy: records are immutable maps, but the freeze is
  # explicit — copy each record map (and its string values) so no alias to
  # a live-table term survives the snapshot boundary.
  defp deep_copy(records) do
    Enum.map(records, fn record ->
      record
      |> :erlang.term_to_binary()
      |> :erlang.binary_to_term([:safe])
    end)
  end

  defp snapshot_etag(record) do
    hash =
      :crypto.hash(
        :sha256,
        :erlang.term_to_binary({record["name"], record["status"], record["item_count"]})
      )
      |> Base.encode16()

    "\"" <> hash <> "\""
  end

  # Wire shape: settings + itemCount; the frozen bodies never render here.
  defp public_record(record), do: Map.drop(record, ["items"])

  defp public_kv(record), do: record
end

defmodule Smalt.DataPlane.AppConfigTenant do
  @moduledoc """
  Per-tenant App Configuration technique (lane S4, v26.10.29, census rows
  R11+R14): the consumer's tenant-config zod contract
  (a consumer tenant-config schema: slug,
  displayName, hostnames {canonical, redirects}, loginMethods ["entra-saml"],
  access `assigned-users|allowed-groups`) projected onto the smalt App
  Configuration plane as per-tenant key-values + feature flags.

  Projection (label = tenant slug):

    tenant/displayName          text/plain
    tenant/hostnames/canonical  text/plain
    tenant/hostnames/redirects  application/json
    tenant/loginMethods         application/json
    tenant/access               text/plain
    tenant/SAML_IDP_CERT        keyvaultref+json (only when cert-uri supplied)

  Feature flags (label = slug, Microsoft.FeatureManagement semantics — the
  "checkmark" is the flag's enabled bit; filters AND-compose):

    loginMethods.entra-saml     enabled <=> entra-saml in loginMethods
    access.allowed-groups       enabled <=> access == allowed-groups

  Resolution law (flag-first, typed fallback):

    login_methods/1: flag enabled -> on; disabled -> off; :undefined (no
    flag row) -> kv row; absent -> default. access_mode/1: flag
    access.allowed-groups enabled -> allowed-groups; disabled ->
    assigned-users; :undefined -> kv row; absent -> default (the consumer
    zod default: an unknown tenant is assigned-users).

  All writes ride the lawful kv write path (AppConfigRevisions.write —
  Store.put + revision record) so tenant rows surface in the revisions
  history; flags ride AppConfigFeatures.put_flag (also revision-recorded).
  No router edit: the /kv, /snapshots and /secrets wire faces are existing
  capital (r7 + r9c), exercised live by the real @azure clients (receipt
  r17 courts).
  """

  alias Smalt.AppConfigRevisions
  alias Smalt.DataPlane.AppConfigFeatures
  alias Smalt.DataPlane.AppConfigKvRefs
  alias Smalt.Store

  @login_methods ["entra-saml"]
  @access_modes ["assigned-users", "allowed-groups"]
  @flag_login "loginMethods.entra-saml"
  @flag_access "access.allowed-groups"
  @cert_key "tenant/SAML_IDP_CERT"
  @kv_ref_ct AppConfigKvRefs.kv_ref_content_type()

  @doc """
  Provision (or re-provision) a tenant onto the appconfig plane. `tenant` is
  the consumer zod shape: %{"slug" => _, "displayName" => _, "hostnames" =>
  %{"canonical" => _, "redirects" => [_]}, "loginMethods" => [_],
  "access" => _, "saml_idp_cert_uri" => _ (optional)}.

  Returns {:ok, summary} with the written rows/flags or
  {:error, {code, message}} (typed 400 face).
  """
  @spec put_config(map()) :: {:ok, map()} | {:error, {String.t(), String.t()}}
  def put_config(tenant) when is_map(tenant) do
    with {:ok, slug} <- slug_of(tenant),
         {:ok, f} <- fields_of(tenant) do
      tags = %{"tenant" => slug}
      label = slug

      kv_rows =
        [
          {"tenant/displayName", f.display, "text/plain", tags},
          {"tenant/hostnames/canonical", f.canonical, "text/plain", tags},
          {"tenant/hostnames/redirects", Jason.encode!(f.redirects), "application/json", tags},
          {"tenant/loginMethods", Jason.encode!(f.methods), "application/json", tags},
          {"tenant/access", f.access, "text/plain", tags}
        ] ++
          case f.cert_uri do
            nil -> []
            uri -> [{@cert_key, Jason.encode!(%{"uri" => uri}), @kv_ref_ct, tags}]
          end

      flag_login = %{
        "enabled" => f.methods != [],
        "conditions" => %{"client_filters" => []}
      }

      flag_access = %{
        "enabled" => f.access == "allowed-groups",
        "conditions" => %{"client_filters" => []}
      }

      with :ok <- write_all(kv_rows, label),
           :ok <- put_flag(@flag_login, flag_login, label, tags),
           :ok <- put_flag(@flag_access, flag_access, label, tags) do
        {:ok, %{slug: slug, kv_rows: length(kv_rows), flags: 2}}
      end
    end
  end

  defp write_all(rows, label) do
    Enum.reduce_while(rows, :ok, fn {key, value, ct, row_tags}, :ok ->
      record = %{
        "key" => key,
        "label" => label,
        "value" => value,
        "contentType" => ct,
        "tags" => row_tags,
        "etag" => content_etag(key, label, value, ct),
        "new_etag" => true,
        "locked" => false,
        "last_modified" => System.system_time(:second)
      }

      existing = Store.get(:smalt_appconfig, {key, label})

      case AppConfigRevisions.write(key, label, existing, record) do
        {:ok, _} -> {:cont, :ok}
        _ -> {:halt, {:error, {"AppConfigWriteFailed", "write failed for " <> key}}}
      end
    end)
  end

  defp put_flag(name, flag, label, tags) do
    case AppConfigFeatures.put_flag(name, flag, label, tags) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  @doc """
  Read the tenant projection back: folds the tenant rows (label = slug) into
  the consumer zod shape. Unknown slug -> {:error, :not_found}.
  """
  @spec get_config(String.t()) :: {:ok, map()} | {:error, :not_found}
  def get_config(slug) when is_binary(slug) do
    with {:ok, display} <- read_row("tenant/displayName", slug),
         {:ok, canonical} <- read_row("tenant/hostnames/canonical", slug),
         {:ok, redirects} <- read_json_row("tenant/hostnames/redirects", slug),
         {:ok, methods} <- read_json_row("tenant/loginMethods", slug),
         {:ok, access} <- read_row("tenant/access", slug) do
      {:ok,
       %{
         "slug" => slug,
         "displayName" => display,
         "hostnames" => %{"canonical" => canonical, "redirects" => redirects},
         "loginMethods" => methods,
         "access" => access,
         "saml_idp_cert_uri" => cert_uri(slug)
       }}
    end
  end

  @doc """
  Effective login methods for a tenant (flag-first law). Defaults to
  ["entra-saml"] when nothing is provisioned (consumer zod: LOGIN_METHODS).
  """
  @spec login_methods(String.t()) :: [String.t()]
  def login_methods(slug) do
    case flag_on?(@flag_login, slug) do
      true ->
        @login_methods

      false ->
        []

      :undefined ->
        case read_json_row("tenant/loginMethods", slug) do
          {:ok, methods} when is_list(methods) ->
            Enum.filter(methods, &(&1 in @login_methods))

          _ ->
            @login_methods
        end
    end
  end

  @doc """
  Effective access mode for a tenant (flag-first law). Defaults to
  "assigned-users" (consumer zod default: unknown tenant is assigned-users).
  """
  @spec access_mode(String.t()) :: String.t()
  def access_mode(slug) do
    case flag_on?(@flag_access, slug) do
      true -> "allowed-groups"
      false -> "assigned-users"
      :undefined ->
        case read_row("tenant/access", slug) do
          {:ok, access} when access in @access_modes -> access
          _ -> "assigned-users"
        end
    end
  end

  # --- internals -----------------------------------------------------------

  defp slug_of(%{"slug" => slug}) when is_binary(slug) and byte_size(slug) > 0, do: {:ok, slug}
  defp slug_of(_), do: {:error, {"InvalidTenant", "tenant requires a non-empty string slug"}}

  defp fields_of(%{"slug" => slug} = tenant) do
    display = tenant["displayName"] || slug
    hostnames = tenant["hostnames"] || %{}
    canonical = hostnames["canonical"] || (slug <> ".example.test")
    redirects = hostnames["redirects"] || []
    methods = tenant["loginMethods"] || @login_methods
    access = tenant["access"] || "assigned-users"
    cert_uri = tenant["saml_idp_cert_uri"]

    with :ok <- check_methods(methods),
         :ok <- check_access(access),
         :ok <- check_redirects(canonical, redirects) do
      {:ok,
       %{
         display: display,
         canonical: canonical,
         redirects: redirects,
         methods: methods,
         access: access,
         cert_uri: cert_uri
       }}
    end
  end

  defp fields_of(_), do: {:error, {"InvalidTenant", "tenant requires a slug"}}

  defp check_methods(methods) when is_list(methods) do
    if methods != [] and Enum.all?(methods, &(&1 in @login_methods)) do
      :ok
    else
      {:error,
       {"InvalidTenant", "loginMethods must be a non-empty subset of " <> Enum.join(@login_methods, ", ")}}
    end
  end

  defp check_methods(_),
    do: {:error, {"InvalidTenant", "loginMethods must be a list"}}

  defp check_access(access) when access in @access_modes, do: :ok

  defp check_access(_),
    do: {:error, {"InvalidTenant", "access must be assigned-users or allowed-groups"}}

  defp check_redirects(canonical, redirects) when is_list(redirects) do
    if canonical in redirects do
      {:error,
       {"InvalidTenant", "canonical hostname must not also be listed as a redirect"}}
    else
      :ok
    end
  end

  defp check_redirects(_, _),
    do: {:error, {"InvalidTenant", "redirects must be a list"}}

  defp read_row(key, slug) do
    case Store.get(:smalt_appconfig, {key, slug}) do
      {:ok, rec} -> {:ok, rec["value"]}
      :error -> {:error, :not_found}
      {:error, :not_found} -> {:error, :not_found}
    end
  end

  defp read_json_row(key, slug) do
    case read_row(key, slug) do
      {:ok, value} ->
        case Jason.decode(value) do
          {:ok, decoded} -> {:ok, decoded}
          _ -> {:error, :not_found}
        end

      err ->
        err
    end
  end

  defp cert_uri(slug) do
    case read_row(@cert_key, slug) do
      {:ok, value} ->
        case Jason.decode(value) do
          {:ok, %{"uri" => uri}} -> uri
          _ -> nil
        end

      :error ->
        nil

      {:error, :not_found} ->
        nil
    end
  end

  defp flag_on?(name, slug) do
    case AppConfigFeatures.get_flag(name, slug) do
      {:ok, %{"enabled" => enabled}} -> enabled == true
      _ -> :undefined
    end
  end

  defp content_etag(key, label, value, ct) do
    hash =
      :crypto.hash(:sha256, :erlang.term_to_binary({key, label, value, ct}))
      |> Base.encode16()

    "\"" <> hash <> "\""
  end
end
