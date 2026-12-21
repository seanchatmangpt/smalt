defmodule Smalt.WebPubSub do
  @moduledoc """
  Web PubSub face (AZ-5): the cloud-side broker model over the landed
  domain-blind WS relay substrate. Real Azure Web PubSub decouples the
  client WebSocket from the service edge with a broker: clients
  authenticate with client-access JWTs carrying `webpubsub.role`
  permissions, join groups, and the service pushes (server-initiated
  REST send) raw payloads to every group member -- the gap the workspace
  transport law (smaltFetch-only, `fetch` cannot do WebSockets) left
  TYPED-PERMANENT in BK-58.

  Server-side face: group registry + server push + CloudEvents webhook
  emission. Client protocol: `Smalt.WebPubSub.Socket`. Tokens:
  `Smalt.WebPubSub.Token`. REST face: `Smalt.WebPubSub.Router`.

  Air-gap law: outbound CloudEvents POSTs are loopback-only (host check
  on the handler URL, fail-closed).

  `# KD-COVERS: KD-166`
  """

  use GenServer

  @name __MODULE__
  @event_buffer_cap 100

  # -- Client API ---------------------------------------------------------------

  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, :ok, name: @name)

  @doc "Adds `pid` to `group` under `hub`."
  @spec join(binary, binary, pid) :: :ok
  def join(hub, group, pid), do: GenServer.call(@name, {:join, hub, group, pid})

  @doc "Removes `pid` from `group` under `hub`."
  @spec leave(binary, binary, pid) :: :ok
  def leave(hub, group, pid), do: GenServer.call(@name, {:leave, hub, group, pid})

  @doc """
  Server push: delivers raw bytes to every member of `hub/group`.
  Returns `{:ok, delivered_count}`.
  """
  @spec publish(binary, binary, binary) :: {:ok, non_neg_integer}
  def publish(hub, group, data), do: GenServer.call(@name, {:publish, hub, group, data})

  @doc "Current members of `hub/group` (live processes only)."
  @spec members(binary, binary) :: [pid]
  def members(hub, group), do: GenServer.call(@name, {:members, hub, group})

  @doc """
  Witness buffer of CloudEvents emitted by this face (connect /
  disconnected). Capped ring, last #{@event_buffer_cap}.
  """
  @spec events() :: [map]
  def events, do: GenServer.call(@name, :events)

  # -- Server -------------------------------------------------------------------

  @impl true
  def init(:ok), do: {:ok, %{groups: %{}, events: :queue.new()}}

  @impl true
  def handle_call({:join, hub, group, pid}, _from, state) do
    groups =
      Map.update(state.groups, hub, %{group => [pid]}, fn gs ->
        Map.update(gs, group, [pid], fn ps -> if pid in ps, do: ps, else: [pid | ps] end)
      end)

    {:reply, :ok, %{state | groups: groups}}
  end

  @impl true
  def handle_call({:leave, hub, group, pid}, _from, state) do
    {:reply, :ok, drop_member(state, hub, group, pid)}
  end

  @impl true
  def handle_call({:publish, hub, group, data}, _from, state) do
    # EXPL-11 F3: the alive-filter pass has the list in hand -- prune dead
    # pids from state, never just filter at read time.
    {ps, groups} = prune_members(state.groups, hub, group)

    Enum.each(ps, fn pid -> send(pid, {:wps_push, data}) end)
    {:reply, {:ok, length(ps)}, %{state | groups: groups}}
  end

  @impl true
  def handle_call({:members, hub, group}, _from, state) do
    {ps, groups} = prune_members(state.groups, hub, group)
    {:reply, ps, %{state | groups: groups}}
  end

  @impl true
  def handle_call(:events, _from, state) do
    {:reply, :queue.to_list(state.events), state}
  end

  @impl true
  def handle_cast({:record_event, event}, state) do
    {:noreply, record_event(state, event)}
  end

  # EXPL-11 F2: the async delivery process reports the real POST outcome;
  # the witness event flips from pending to delivered/refused by id.
  # Both report shapes are accepted (4-tuple {id, delivered?, status} and
  # 3-tuple {id, {:delivered, code} | {:refused, reason} | {:no_handler, nil}}).
  @impl true
  def handle_cast({:delivery_result, event_id, {tag, code_or_reason}}, state)
      when tag in [:delivered, :refused, :no_handler] do
    {delivered?, status} =
      case tag do
        :delivered -> {true, "delivered:#{code_or_reason}"}
        :refused -> {false, "refused:#{inspect(code_or_reason)}"}
        :no_handler -> {false, "no_handler"}
      end

    handle_cast({:delivery_result, event_id, delivered?, status}, state)
  end

  @impl true
  def handle_cast({:delivery_result, event_id, delivered?, status}, state) when is_boolean(delivered?) do
    events =
      :queue.fold(
        fn ev, acc ->
          if Map.get(ev, "id") == event_id do
            :queue.in(%{ev | "delivered" => delivered?, "delivery_status" => status}, acc)
          else
            :queue.in(ev, acc)
          end
        end,
        :queue.new(),
        state.events
      )

    {:noreply, %{state | events: events}}
  end

  # -- Internals ----------------------------------------------------------------

  @doc false
  def record_event(state, event) do
    q =
      state.events
      |> then(&:queue.in(event, &1))
      |> drop_overflow()

    %{state | events: q}
  end

  defp drop_overflow(q) do
    if :queue.len(q) > @event_buffer_cap do
      drop_overflow(:queue.drop(q))
    else
      q
    end
  end

  # EXPL-11 F3: drop dead pids from `hub/group` and return {live, groups'}.
  # Empty groups/hubs are removed so churn cannot grow state unboundedly.
  defp prune_members(groups, hub, group) do
    ps =
      groups
      |> Map.get(hub, %{})
      |> Map.get(group, [])
      |> Enum.filter(&Process.alive?/1)

    gs =
      groups
      |> Map.get(hub, %{})
      |> Map.put(group, ps)
      |> Map.reject(fn {_g, ps} -> ps == [] end)

    groups2 =
      if gs == %{} do
        Map.delete(groups, hub)
      else
        Map.put(groups, hub, gs)
      end

    {ps, groups2}
  end

  defp drop_member(state, hub, group, pid) do
    gs =
      state.groups
      |> Map.get(hub, %{})
      |> Map.update(group, [], fn ps -> List.delete(ps, pid) end)
      |> Map.reject(fn {_g, ps} -> ps == [] end)

    groups =
      if gs == %{} do
        Map.delete(state.groups, hub)
      else
        Map.put(state.groups, hub, gs)
      end

    %{state | groups: groups}
  end
end

defmodule Smalt.WebPubSub.Token do
  @moduledoc """
  Client access token mint/verify for the Web PubSub face (AZ-5).

  Real Azure Web PubSub client access URLs carry a JWT whose claims encode
  the principal (`sub` = userId) and its permissions as role claims
  (`webpubsub.role`: `webpubsub.joinLeaveGroup.<group>`,
  `webpubsub.sendToGroup.<group>`, or the all-groups wildcards
  `webpubsub.joinLeaveGroup` / `webpubsub.sendToGroup`) — cite
  https://learn.microsoft.com/rest/api/webpubsub/ (GetClientAccessToken /
  generateToken) and
  https://learn.microsoft.com/azure/azure-web-pubsub/websocket-client-protocol
  (permission model). The emulator mints HS256 (dev access key from config,
  same class as the real service's connection-string access key).

  `# KD-COVERS: KD-166` — token mint/verify is in-module for the Web PubSub
  face; the subprotocol divergence the row registers is covered in
  `Smalt.WebPubSub.Socket`.
  """

  @audience_prefix "/webpubsub/hubs/"
  @role_claim "webpubsub.role"

  # EXPL-4 F1: claims whose PRESENCE is mandatory — verify/2 fails closed
  # when any is absent (joken skips validation for absent claims).
  @essential_claims ["aud", "nbf", "exp", "sub"]

  @doc """
  Mints an HS256 client access JWT for `hub` as `user_id` with `roles`.
  Real-shape claims: `aud` = hub client path, `sub` = userId,
  `webpubsub.role` = roles list. `exp` 1h (real service default).
  """
  @spec mint(String.t(), String.t(), [String.t()]) :: String.t()
  def mint(hub, user_id, roles) when is_binary(hub) and is_list(roles) do
    now = System.system_time(:second)

    claims = %{
      "aud" => @audience_prefix <> hub,
      "sub" => user_id,
      @role_claim => roles,
      "exp" => now + 3_600,
      "nbf" => now - 60
    }

    {:ok, token} = Joken.Signer.sign(claims, Joken.Signer.create("HS256", access_key()))
    token
  end

  @doc "Verifies a client access JWT; returns {:ok, user_id, roles} | :error."
  @spec verify(String.t(), String.t()) :: {:ok, String.t(), [String.t()]} | :error
  def verify(hub, token) when is_binary(hub) and is_binary(token) do
    signer = Joken.Signer.create("HS256", access_key())

    with {:ok, claims} <-
           Joken.verify_and_validate(
             build_config(hub),
             token,
             signer
           ),
           # joken 2.7 has no `essential` option on %Joken.Claim{} — absence
           # fail-closed is enforced here instead (EXPL-4 F1 semantics kept:
           # no-aud/no-exp/no-nbf/no-sub JWTs are refused, never defaulted).
           true <- Enum.all?(@essential_claims, &Map.has_key?(claims, &1)) do
      # EXPL-4 F1: `sub` is essential (build_config/1) — presence here is
      # guaranteed, never an empty-string fallback.
      {:ok, claims["sub"], normalize_roles(claims[@role_claim])}
    else
      _ -> :error
    end
  end

  # Joken token config: plain map of claim => %Joken.Claim{validate: fn}.
  # EXPL-4 F1 (fail-closed): aud/exp/nbf/sub are ALL essential — Joken skips
  # validation for claims ABSENT from the token, so a no-aud/no-exp JWT
  # verified for any hub and never expired (witnessed: expl4-wirefronts-errc).
  # Presence is enforced by the @essential_claims check after
  # verify_and_validate/3 (joken 2.7 has no essential option); `sub`
  # additionally refuses empty-string principals.
  defp build_config(hub) do
    aud = hub_audience(hub)

    %{
      "aud" => %Joken.Claim{validate: fn val, _claims, _ctx -> val == aud end},
      "nbf" => %Joken.Claim{
        validate: fn val, _c, _ctx -> is_integer(val) and val <= now_sec() end
      },
      "exp" => %Joken.Claim{
        validate: fn val, _c, _ctx -> is_integer(val) and val > now_sec() end
      },
      "sub" => %Joken.Claim{
        validate: fn val, _c, _ctx -> is_binary(val) and val != "" end
      }
    }
  end

  defp hub_audience(hub), do: @audience_prefix <> hub

  defp now_sec, do: System.system_time(:second)

  defp normalize_roles(roles) when is_list(roles), do: Enum.filter(roles, &is_binary/1)
  defp normalize_roles(_), do: []

  defp access_key do
    Smalt.Secrets.fetch!("SMALT_WPS_ACCESS_KEY", :web_pubsub_access_key)
  end
end

defmodule Smalt.WebPubSub.Events do
  @moduledoc """
  CloudEvents 1.0 webhook emission for the Web PubSub face (AZ-5).

  Real Azure Web PubSub pushes client lifecycle events (`connect`,
  `connected`, `disconnected`) to the configured upstream event handler
  as CloudEvents, in binary-mode (the `ce-*` HTTP headers carry the
  envelope; cite https://learn.microsoft.com/azure/azure-web-pubsub/
  cloud-events-reference:
    ce-type: azure.webpubsub.sys.connect / azure.webpubsub.sys.connected /
             azure.webpubsub.sys.disconnected
    ce-source: /hubs/<hub>/client/<connectionId>
    ce-specversion: 1.0, `"delivered"` / `"delivery_status"` witness keys
    (EXPL-11 F2)).
  The emulator emits the same binary-mode headers. The body is a JSON
  document of connection details (real service sends an empty body for
  connect/connected/disconnected -- divergence noted in the receipt).

  Air-gap law: the handler URL must be loopback (fail-closed host check).
  `# KD-COVERS: KD-166`

  EXPL-11 F2 law: the witness buffer never launders a dropped POST.
  Every recorded event carries `"delivered"` (boolean) and
  `"delivery_status"` (one of `"no_handler"` | `"pending"` | `"delivered"`
  | `"refused:<reason>"`). `connect/3` still returns `:ok` (async module
  contract) but the witness buffer tells the truth: only a real 2xx from
  the handler flips `delivered` to true.
  """

  @max_webhook_tasks 256
  @max_mailbox_len 8_192

  @spec connect(binary, binary, binary) :: :ok
  def connect(hub, conn_id, user_id), do: emit(hub, conn_id, user_id, "azure.webpubsub.sys.connect")

  @spec connected(binary, binary, binary) :: :ok
  def connected(hub, conn_id, user_id),
    do: emit(hub, conn_id, user_id, "azure.webpubsub.sys.connected")

  @spec disconnected(binary, binary, binary) :: :ok
  def disconnected(hub, conn_id, user_id),
    do: emit(hub, conn_id, user_id, "azure.webpubsub.sys.disconnected")

  @doc "User event from the client (`event` message, ce-type ...sys.custom)."
  @spec emit_custom(binary, binary, binary, binary, term) :: :ok
  def emit_custom(hub, conn_id, user_id, evt, data) do
    :ok = emit(hub, conn_id, user_id, "azure.webpubsub.sys.custom", %{"event" => evt, "data" => data})
  end

  defp emit(hub, conn_id, user_id, ce_type) do
    emit(hub, conn_id, user_id, ce_type, nil)
  end

  defp emit(hub, conn_id, user_id, ce_type, data) do
    event = %{
      "specversion" => "1.0",
      "id" => event_id(),
      "type" => non_nil_ce(ce_type),
      "source" => "/hubs/#{hub}/client/#{conn_id}",
      "time" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "hub" => hub,
      "connectionId" => conn_id,
      "userId" => user_id,
      "data" => data,
      # EXPL-11 F2: delivery typing. `false` until a real 2xx from the
      # handler proves delivery — never a bare :ok-only story.
      "delivered" => false,
      "delivery_status" => "pending"
    }

    # Witness buffer (in-process) -- always, HTTP-independent.
    bounded_cast({:record_event, event})

    case handler_url() do
      nil ->
        bounded_cast({:delivery_result, event["id"], false, "no_handler"})
        :ok

      url ->
        # Delivery stays async (module contract), but the result of the
        # real POST is checked and the witness buffer is told the truth.
        if webhook_tasks_overloaded?() do
          bounded_cast({:delivery_result, event["id"], false, "refused:overloaded"})

          :ok
        else
          case Task.Supervisor.start_child(
                 Smalt.WebPubSub.TaskSup,
                 fn -> deliver(url, event) end,
                 restart: :temporary
               ) do
            {:ok, _pid} ->
              :ok

            {:error, :max_children} ->
              bounded_cast({:delivery_result, event["id"], false, "refused:overloaded"})

              :ok

            {:error, reason} ->
              bounded_cast({:delivery_result, event["id"], false, "refused:#{inspect(reason)}"})

              :ok
          end
        end
    end
  end

  defp webhook_tasks_overloaded? do
    cap = Application.get_env(:smalt, :web_pubsub_max_webhook_tasks, @max_webhook_tasks)

    active =
      case Process.whereis(Smalt.WebPubSub.TaskSup) do
        pid when is_pid(pid) -> DynamicSupervisor.count_children(pid)[:active] || 0
        nil -> 0
      end

    active >= cap
  end

  @doc false
  def deliver(url, event) do
    safe_url = assert_loopback!(url)
    body = Jason.encode!(event)

    headers = [
      {~c"content-type", ~c"application/json"},
      {~c"ce-specversion", ~c"1.0"},
      {~c"ce-id", to_charlist(non_nil_ce(event["id"]))},
      {~c"ce-source", to_charlist(non_nil_ce(event["source"]))},
      {~c"ce-type", to_charlist(non_nil_ce(event["type"]))},
      {~c"ce-time", to_charlist(non_nil_ce(event["time"]))},
      {~c"ce-hub", to_charlist(non_nil_ce(event["hub"]))},
      {~c"ce-connectionId", to_charlist(non_nil_ce(event["connectionId"]))},
      {~c"ce-userId", to_charlist(non_nil_ce(event["userId"]))}
    ]

    {delivered?, status} =
      case :httpc.request(
             :post,
             {to_charlist(safe_url), headers, ~c"application/json", body},
             [
               {:timeout, 5_000},
               {:connect_timeout, 5_000},
               {:autoredirect, false}
             ],
             []
           ) do
        {:ok, {{_http_ver, code, _phrase}, _hdrs, _body}} when code in 200..299 ->
          {true, "delivered"}

        {:ok, {{_http_ver, code, _phrase}, _hdrs, _body}} ->
          {false, "refused:#{code}"}

        {:error, reason} ->
          {false, "refused:#{inspect(reason)}"}
      end

    bounded_cast({:delivery_result, event["id"], delivered?, status})
  end

  defp bounded_cast(msg) do
    case Process.whereis(Smalt.WebPubSub) do
      nil ->
        :ok

      pid ->
        case Process.info(pid, :message_queue_len) do
          {:message_queue_len, len} when len < @max_mailbox_len ->
            GenServer.cast(pid, msg)

          _ ->
            :ok
        end
    end
  end

  defp event_id do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
  end

  # ce-type and ce-userId headers must be binary strings; a nil userId is
  # emitted as an empty header value (real service omits it — documented
  # divergence), never a crash.
  defp non_nil_ce(nil), do: ""
  defp non_nil_ce(v) when is_binary(v), do: v
  defp non_nil_ce(v), do: to_string(v)

  defp handler_url do
    case Application.get_env(:smalt, :web_pubsub_event_handler_url, nil) do
      nil -> nil
      url -> assert_loopback!(url)
    end
  end

  # Air-gap law: fail-closed loopback URL check on the configured handler.
  defp assert_loopback!(url) when is_binary(url) do
    if String.contains?(url, ["\\", "\r", "\n", "\0"]) do
      raise ArgumentError, "webpubsub event handler URL contains forbidden characters"
    end

    case URI.new(url) do
      {:ok, %URI{scheme: scheme, userinfo: nil, host: host, port: port}}
      when is_binary(scheme) and is_binary(host) ->
        normalized_scheme = String.downcase(scheme)
        normalized_host = String.downcase(host)

        unless normalized_scheme in ["http", "https"] do
          raise ArgumentError,
                "webpubsub event handler scheme must be http or https, got: #{scheme}"
        end

        unless is_nil(port) or (is_integer(port) and port in 1..65_535) do
          raise ArgumentError, "webpubsub event handler port is invalid: #{inspect(port)}"
        end

        unless normalized_host in ["127.0.0.1", "localhost", "::1"] do
          raise ArgumentError, "webpubsub event handler must be loopback, got: #{host}"
        end

        url

      {:ok, %URI{userinfo: userinfo}} when not is_nil(userinfo) ->
        raise ArgumentError, "webpubsub event handler URL must not contain userinfo"

      _ ->
        raise ArgumentError, "webpubsub event handler URL is invalid or non-loopback"
    end
  end

  defp assert_loopback!(url) do
    raise ArgumentError, "webpubsub event handler URL must be a binary, got: #{inspect(url)}"
  end
end

defmodule Smalt.WebPubSub.Socket do
  @moduledoc """
  Client WebSocket for the Web PubSub face (AZ-5), subprotocol
  `json.webpubsub.azure.v1` (cite
  https://learn.microsoft.com/azure/azure-web-pubsub/websocket-client-protocol:
  client frames are JSON text frames
  {"type":"joinGroup"|"leaveGroup"|"sendToGroup"|"event"} with optional
  `ackId`; the service answers {"type":"ack","ackId":N,"success":bool,
  "error":{name,message}} for acked messages and
  {"type":"error","message":...} otherwise; group messages arrive as
  {"type":"message","from":"group","group":g,"dataType":"binary"} where
  binary dataType rides BINARY frames -- raw bytes, byte-exact on the
  emulator (base64-in-JSON variant noted in the receipt as a
  divergence-class note).

  `# KD-COVERS: KD-166` -- Bandit 1.6 has no Sec-WebSocket-Protocol
  negotiation, so the 101 does not echo the subprotocol; clients that
  require the echo break on the emulator (registered KD-166).

  `# KD-COVERS: KD-178` -- the socket monitors the broker
  (Smalt.WebPubSub) and closes on broker death, reproducing real Azure's
  client-disconnect-on-restart semantics (reconnect+rejoin cycle) instead
  of sockets silently riding the separately-supervised Bandit listener
  with a wiped group registry.
  """

  @behaviour WebSock


  defstruct [:hub, :user_id, :roles, :conn_id, groups: [], broker_ref: nil]

  # -- WebSock callbacks --------------------------------------------------------

  @impl true
  def init(%{hub: hub, user_id: user_id, roles: roles, conn_id: conn_id}) do
    :ok = Smalt.WebPubSub.Events.connected(hub, conn_id, user_id)

    # KD-178: link socket lifetime to broker death. The broker
    # (Smalt.WebPubSub) and the Bandit HTTP listener are separately
    # supervised one_for_one children, so a supervised broker crash
    # restarts the broker while connected client sockets keep riding the
    # live listener with a wiped group registry — publish honestly answers
    # {:ok, 0} over dead membership with no client-visible signal. Real
    # Azure drops the client WebSocket on a broker restart (forcing the
    # reconnect+rejoin cycle). Monitor the broker from the socket so the
    # socket closes when the broker dies: the client sees the disconnect
    # and rejoins on the restarted broker, exactly the real-service cycle.
    broker_ref =
      case Process.whereis(Smalt.WebPubSub) do
        nil -> nil
        broker_pid -> Process.monitor(broker_pid)
      end

    {:ok, %__MODULE__{hub: hub, user_id: user_id, roles: roles, conn_id: conn_id, broker_ref: broker_ref}}
  end

  @impl true
  def handle_in({data, opcode: :text}, state) when is_binary(data) do
    case Jason.decode(data) do
      {:ok, %{"type" => t} = msg} when t in ["joinGroup", "leaveGroup", "sendToGroup", "event"] ->
        dispatch(t, msg, state)

      _ ->
        error_frame(state, "malformed message: expected json.webpubsub.azure.v1 envelope")
    end
  end

  @impl true
  def handle_in({_data, opcode: :binary}, state) do
    error_frame(state, "binary client frames are not subprotocol messages")
  end

  @impl true
  def handle_info({:wps_push, data}, state) do
    {:push, {:binary, data}, state}
  end

  # KD-178: the monitored broker died — close the connection (real-Azure
  # disconnect semantics) so the client reconnects and rejoins against the
  # restarted broker instead of riding the listener with dead membership.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{broker_ref: ref} = state) do
    {:stop, {:shutdown, :broker_restarted}, state}
  end

  def handle_info(_other, state), do: {:ok, state}

  @impl true
  def terminate(_reason, %{hub: hub, conn_id: cid, user_id: uid, groups: groups}) do
    # EXPL-11 F3: a socket's groups must not outlive the socket — the
    # broker prunes dead pids anyway, but an explicit leave keeps the
    # registry truthful at the moment of death. KD-178: the broker may be
    # mid-restart when a broker-linked socket dies; a GenServer.call to a
    # dead name is an :noproc exit, so only leave when the broker is live.
    if Process.whereis(Smalt.WebPubSub) do
      Enum.each(groups, fn g -> Smalt.WebPubSub.leave(hub, g, self()) end)
    end

    :ok = Smalt.WebPubSub.Events.disconnected(hub, cid, uid)
    :ok
  end

  # -- Message dispatch ---------------------------------------------------------

  defp dispatch("joinGroup", %{"group" => g} = msg, state) do
    if permitted?(state.roles, "webpubsub.joinLeaveGroup", g) do
      :ok = Smalt.WebPubSub.join(state.hub, g, self())
      acked(msg, %{state | groups: if(g in state.groups, do: state.groups, else: [g | state.groups])}, ack_ok(msg["ackId"]))
    else
      acked(msg, state, ack_err(msg["ackId"], "Forbidden", "join #{g}"))
    end
  end

  defp dispatch("leaveGroup", %{"group" => g} = msg, state) do
    # EXPL-4 F6: permission-checked symmetric to joinGroup — the real
    # service's joinLeaveGroup role gates both faces; the previously
    # unregistered leave asymmetry is closed.
    if permitted?(state.roles, "webpubsub.joinLeaveGroup", g) do
      :ok = Smalt.WebPubSub.leave(state.hub, g, self())
      acked(msg, %{state | groups: List.delete(state.groups, g)}, ack_ok(msg["ackId"]))
    else
      acked(msg, state, ack_err(msg["ackId"], "Forbidden", "leave #{g}"))
    end
  end

  defp dispatch("event", %{"event" => evt} = msg, state) do
    :ok =
      Smalt.WebPubSub.Events.emit_custom(
        state.hub,
        state.conn_id,
        state.user_id,
        evt,
        msg["data"]
      )

    acked(msg, state, ack_ok(msg["ackId"]))
  end

  defp dispatch("sendToGroup", %{"group" => g, "data" => data} = msg, state) do
    if permitted?(state.roles, "webpubsub.sendToGroup", g) do
      payload = to_binary(data, msg["dataType"])
      {:ok, _n} = Smalt.WebPubSub.publish(state.hub, g, payload)
      acked(msg, state, ack_ok(msg["ackId"]))
    else
      acked(msg, state, ack_err(msg["ackId"], "Forbidden", "send to #{g}"))
    end
  end

  # EXPL-4 F6: catch-all — a known type with a missing key (sendToGroup
  # without "group"/"data", event without "event", ...) answers the
  # protocol error frame, never a FunctionClauseError kill.
  defp dispatch(t, msg, state) do
    acked(msg, state, ack_err(msg["ackId"], "InvalidMessage", "#{t}: missing required key"))
  end

  # -- Frame helpers ------------------------------------------------------------

  # Real service: an ackId'd message gets an ack frame; an unacked denied
  # message gets an error frame. success=false acks carry
  # error {name, message} (e.g. name "Forbidden").
  defp acked(_msg, state, nil), do: {:ok, state}
  defp acked(_msg, state, frame), do: {:push, {:text, frame}, state}

  defp ack_ok(nil), do: nil

  defp ack_ok(ack_id) do
    Jason.encode!(%{"type" => "ack", "ackId" => ack_id, "success" => true})
  end

  defp ack_err(nil, name, message), do: error_frame_now(name, message)

  defp ack_err(ack_id, name, message) do
    Jason.encode!(%{
      "type" => "ack",
      "ackId" => ack_id,
      "success" => false,
      "error" => %{"name" => name, "message" => message}
    })
  end

  defp error_frame(state, message) do
    {:push, {:text, Jason.encode!(%{"type" => "error", "message" => message})}, state}
  end

  defp error_frame_now(name, message) do
    Jason.encode!(%{"type" => "error", "message" => "#{name}: #{message}"})
  end

  # Real role grammar: `webpubsub.joinLeaveGroup` (all groups) or
  # `webpubsub.joinLeaveGroup.<group>` (single group).
  defp permitted?(roles, prefix, group) do
    Enum.any?(roles, fn r -> r == prefix or r == prefix <> "." <> group end)
  end

  defp to_binary(data, _dt) when is_binary(data), do: data
  defp to_binary(data, _dt), do: Jason.encode!(data)
end

defmodule Smalt.WebPubSub.Router do
  @moduledoc """
  REST + WS face for the Web PubSub emulator (AZ-5).

  Real-shape routes (cite https://learn.microsoft.com/rest/api/webpubsub/
  and the client protocol https://learn.microsoft.com/azure/azure-web-pubsub/
  websocket-client-protocol, subprotocol `json.webpubsub.azure.v1`):

    * `POST /webpubsub/hubs/:hub/generateToken?userId=&role=` -- mint a
      client access JWT (roles via repeatable `role` query param; default
      both all-groups wildcards).
    * `POST /webpubsub/hubs/:hub/negotiate` -- {"url", "accessToken"}
      (real negotiate response shape).
    * `GET  /webpubsub/hubs/:hub?access_token=<JWT>` -- the client WS
      upgrade (subprotocol `json.webpubsub.azure.v1`, KD-166).
    * `POST /webpubsub/hubs/:hub/groups/:group/:send` -- server push
      (real: 202 Accepted; body octet-stream => raw binary broadcast).

  KD-169 (v26.10.22): the server API faces are credential-gated — callers
  present the connection-string access key as `Authorization: Bearer <jwt>`
  (HS256 signed with the access key, `aud = https://<host>` — the form the
  real server SDKs send) or `Authorization: SharedAccessKey <key>` (raw-key
  dev form). Missing/wrong credential => typed 401 naming the face. The
  client WS upgrade face is unchanged (client JWT via `access_token=`).

  `# KD-COVERS: KD-166`
  `# KD-COVERS: KD-169`
  """

  use Plug.Router
  plug(:match)
  plug(:dispatch)

  get "/webpubsub/hubs/:hub" do
    case token_from_conn(conn) do
      {:ok, token} ->
        case Smalt.WebPubSub.Token.verify(hub, token) do
          {:ok, user_id, roles} ->
            conn_id = conn_id()
            # Real service order: the connect event reaches the upstream
            # handler BEFORE the client connection is accepted.
            :ok = Smalt.WebPubSub.Events.connect(hub, conn_id, user_id)

            # KD-166: echo the client's requested WebSocket subprotocol in
            # the 101 (real Azure Web PubSub echoes the requested protocol;
            # bandit 1.13.1 does no subprotocol handling). Only echo when the
            # client offered one; the first/primary requested protocol wins.
            conn = echo_subprotocol(conn)

            Plug.Conn.upgrade_adapter(conn, :websocket, {
              Smalt.WebPubSub.Socket,
              %{hub: hub, user_id: user_id, roles: roles, conn_id: conn_id},
              []
            })

          :error ->
            unauthorized(conn)
        end

      :error ->
        unauthorized(conn)
    end
  end

  post "/webpubsub/hubs/:hub/generateToken" do
    with :ok <- require_server_credential(conn, "generateToken") do
      conn = fetch_query_params(conn)
      user_id = conn.query_params["userId"] || default_user()
      roles = roles_from_conn(conn)
      token = Smalt.WebPubSub.Token.mint(hub, user_id, roles)
      json(conn, 200, %{"token" => token})
    end
  end

  post "/webpubsub/hubs/:hub/negotiate" do
    with :ok <- require_server_credential(conn, "negotiate") do
      conn = fetch_query_params(conn)
      user_id = conn.query_params["userId"] || default_user()
      roles = roles_from_conn(conn)
      token = mint(hub, user_id, roles)
      json(conn, 200, %{"url" => client_url(conn, hub, token), "accessToken" => token})
    end
  end

  post "/webpubsub/hubs/:hub/groups/:group/:action" do
    with :ok <- require_server_credential(conn, "groups:send") do
      case action do
        a when a in ["send", ":send"] ->
          case Smalt.HTTP.CappedBody.read(conn, 4 * 1024 * 1024) do
            {:ok, body, conn} ->
              {:ok, n} = Smalt.WebPubSub.publish(hub, group, body)

              conn
              |> put_resp_content_type("application/json")
              |> send_resp(202, Jason.encode!(%{"delivered" => n}))

            {:too_large, conn} ->
              json(conn, 413, %{"error" => "request body too large"})

            {:error, _reason, conn} ->
              json(conn, 400, %{"error" => "unreadable request body"})
          end

        _ ->
          send_resp(conn, 404, ~s({"error":"unknown action"}))
      end
    end
  end

  match _ do
    send_resp(conn, 404, ~s({"error":"not found: webpubsub face"}))
  end

  # -- Helpers ------------------------------------------------------------------

  # KD-169: server API faces require the connection-string access key. Two
  # accepted forms on the Authorization header:
  #
  #   * `Bearer <jwt>`  — HS256 signed with the access key, `aud` bound to
  #     `https://<host header>` and a live `exp` (the form real Azure server
  #     SDKs mint per request).
  #   * `SharedAccessKey <key>` — raw access key, constant-time compare.
  #
  # Anything else (absent, wrong key, wrong aud, expired) is a typed 401
  # naming the face. The client WS upgrade face above is UNCHANGED — client
  # connections ride the minted client JWTs (`access_token=`), not this gate.
  @server_faces ["generateToken", "negotiate", "groups:send"]

  defp require_server_credential(conn, face) when face in @server_faces do
    case server_credential_ok?(conn) do
      :ok ->
        :ok

      {:error, reason} ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(401, Jason.encode!(%{"error" => reason, "face" => face}))
        |> halt()
    end
  end

  defp server_credential_ok?(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      [value | _] -> check_authorization(value, conn)
      [] -> {:error, "missing server credential (Authorization header required)"}
    end
  end

  defp check_authorization("Bearer " <> jwt, conn) do
    signer = Joken.Signer.create("HS256", access_key())

    config = %{
      "aud" => %Joken.Claim{
        validate: fn val, _c, _ctx -> val == "https://" <> host_port(conn) end
      },
      "exp" => %Joken.Claim{
        validate: fn val, _c, _ctx -> is_integer(val) and val > System.system_time(:second) end
      }
    }

    case Joken.verify_and_validate(config, jwt, signer) do
      {:ok, _claims} -> :ok
      _ -> {:error, "invalid server credential (bad signature, audience, or expiry)"}
    end
  end

  defp check_authorization("SharedAccessKey " <> key, _conn) do
    if Plug.Crypto.secure_compare(key, access_key()) do
      :ok
    else
      {:error, "invalid server credential (access key mismatch)"}
    end
  end

  defp check_authorization(_other, _conn) do
    {:error, "unsupported Authorization scheme (Bearer <jwt> or SharedAccessKey <key>)"}
  end

  # Dev access key: same source Smalt.WebPubSub.Token signs client JWTs with
  # (the connection-string access-key analog). SMALT_WPS_ACCESS_KEY (dev-key
  # convention, cf. SMALT_SB_SHARED_KEY in scripts/dev_env.sh) overrides.
  defp access_key do
    Smalt.Secrets.fetch!("SMALT_WPS_ACCESS_KEY", :web_pubsub_access_key)
  end

  # KD-166: bandit 1.13.1 performs no Sec-WebSocket-Protocol negotiation, so
  # the 101 upgrade response omitted the subprotocol echo the real service
  # sends. Echo the client's first requested protocol when one was offered;
  # emit no header when the client requested none (RFC 6455 §4.1: the server
  # must not return a protocol the client did not request).
  defp echo_subprotocol(conn) do
    case Plug.Conn.get_req_header(conn, "sec-websocket-protocol") do
      [requested | _] ->
        first = requested |> String.split(",") |> List.first() |> String.trim()
        put_resp_header(conn, "sec-websocket-protocol", first)

      _ ->
        conn
    end
  end

  defp token_from_conn(conn) do
    conn = fetch_query_params(conn)
    case conn.query_params["access_token"] do
      nil -> :error
      t when is_binary(t) -> {:ok, t}
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(401, ~s({"error":"invalid or missing access_token"}))
  end

  defp roles_from_conn(conn) do
    case Plug.Conn.Query.decode(conn.query_string) do
      %{"role" => roles} when is_list(roles) -> roles
      %{"role" => role} when is_binary(role) -> [role]
      _ -> ["webpubsub.joinLeaveGroup", "webpubsub.sendToGroup"]
    end
  end

  defp mint(hub, user_id, roles), do: Smalt.WebPubSub.Token.mint(hub, user_id, roles)

  defp client_url(conn, hub, token) do
    "ws://#{host_port(conn)}/webpubsub/hubs/#{hub}?access_token=#{token}"
  end

  defp host_port(conn) do
    case Plug.Conn.get_req_header(conn, "host") do
      [h | _] -> h
      [] -> "127.0.0.1"
    end
  end

  defp conn_id do
    Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
  end

  defp default_user, do: "user-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)

  defp json(conn, status, map) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(map))
  end
end
