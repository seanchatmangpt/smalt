defmodule Smalt.Cluster do
  @moduledoc """
  Native DNS-based cluster interconnect (stdlib-only; no libcluster).

  Config-gated, default OFF — a solo boot never starts the poller and the
  boot path is byte-identical with `enabled: false` (the default).

      config :smalt, :cluster,
        enabled: false,          # default false
        dns_name: nil,           # headless-service FQDN whose A records to poll
        port: 0,                 # informational: expected remote dist port
        poll_ms: 5000,           # DNS poll interval
        node_prefix: "smalt",    # remote node name = `:"\#{prefix}@{ip}"`
        max_retries: 3           # bounded reconnect budget per address

  Each poll resolves `dns_name` to A records (`:inet_res.resolve/3` first,
  falling back to `:inet.gethostbyname/2` for /etc/hosts-style names), then
  attempts `Node.connect/1` to `:"\#{prefix}@{ip}"` for every address that is
  not yet connected and has not exhausted its reconnect budget. An address
  that burns its budget is dropped from attempts until DNS stops listing it;
  the address set changing resets budgets — re-resolution is the retry, not
  a clock (no sleeps; the poll interval is runtime scheduling via
  Process.send_after, `# SLEEP-CLASS: SCHEDULING` semantics).

  Readiness is surfaced via `cluster_status/0` (module API only; HTTP
  endpoint wiring belongs to the adaptive-probe lane).
  """

  use GenServer

  @poll_msg :cluster_poll
  @poll_done_msg :cluster_poll_done
  @dns_timeout_ms 5_000

  ## Public API

  @doc "Starts the poller. Requires enabled: true and a dns_name; raises otherwise."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Cluster readiness snapshot:

      %{
        enabled: boolean(),
        verdict: :disabled | :joining | :degraded | :ready,
        self: node(),
        nodes: [node()],      # connected members
        joined: count,        # |nodes|
        dns_name: binary() | nil,
        port: integer(),
        exhausted: [address()],
        last_error: term() | nil
      }
  """
  @spec cluster_status() :: map()
  def cluster_status do
    GenServer.call(__MODULE__, :status)
  catch
    :exit, {:noproc, _} -> not_running()
    :exit, {:normal, _} -> not_running()
    :exit, {:shutdown, _} -> not_running()
  end

  defp not_running do
    %{
      enabled: false,
      verdict: :disabled,
      self: node(),
      nodes: [],
      joined: 0,
      dns_name: nil,
      port: 0,
      exhausted: [],
      last_error: :not_started
    }
  end

  @doc "Forces an immediate poll (test/witness hook)."
  @spec poll_now() :: :ok
  def poll_now do
    GenServer.cast(__MODULE__, @poll_msg)
  end

  ## Callbacks

  @impl true
  def init(opts) do
    cfg = resolve_cfg(opts)

    unless cfg.enabled do
      raise ArgumentError,
            "Smalt.Cluster started while disabled — start it only under " <>
              "config :smalt, :cluster, enabled: true (solo boots stay byte-identical: nothing starts by default)"
    end

    unless is_binary(cfg.dns_name) and cfg.dns_name != "" do
      raise ArgumentError, "Smalt.Cluster requires config :smalt, :cluster, dns_name: <fqdn>"
    end

    Process.send_after(self(), @poll_msg, 0)
    {:ok, %{cfg: cfg, attempts: %{}, last_error: nil, in_flight: false, poll_ref: nil, poll_token: nil}}
  end

  @impl true
  def handle_call(:status, _from, state) do
    {:reply, status_map(state), state}
  end

  @impl true
  def handle_call({:node_atom, name}, _from, state) do
    {:reply, do_node_atom(name), state}
  end

  @impl true
  def handle_cast(@poll_msg, state) do
    {:noreply, maybe_spawn_poll(state)}
  end

  @impl true
  def handle_info(@poll_msg, state) do
    {:noreply, maybe_spawn_poll(state)}
  end

  @impl true
  def handle_info({@poll_done_msg, token, attempts, last_error}, %{poll_token: token, poll_ref: mon_ref} = state) do
    # Worker result fenced by token: fold the fresh attempt budget back into state
    # and drop the monitor so a stale completion cannot clobber a newer poll.
    if is_reference(mon_ref), do: Process.demonitor(mon_ref, [:flush])
    {:noreply, %{state | attempts: attempts, last_error: last_error, in_flight: false, poll_ref: nil, poll_token: nil}}
  end

  @impl true
  def handle_info({:DOWN, mon_ref, :process, _pid, _reason}, %{poll_ref: mon_ref} = state) do
    # The active poll worker crashed: clear in_flight only when the monitor ref
    # matches the spawned worker so unrelated :DOWN messages cannot reset it.
    schedule_next(self(), state.cfg.poll_ms)
    {:noreply, %{state | in_flight: false, poll_ref: nil, poll_token: nil}}
  end

  @impl true
  def handle_info(_other, state), do: {:noreply, state}

  ## Internals

  defp resolve_cfg(opts) do
    base = Application.get_env(:smalt, :cluster, [])
    keys = [:enabled, :dns_name, :port, :poll_ms, :node_prefix, :max_retries]
    merged = Keyword.merge(base, opts)

    Map.new(keys, fn k ->
      {k, Keyword.get(merged, k, default_for(k))}
    end)
  end

  defp default_for(:enabled), do: false
  defp default_for(:dns_name), do: nil
  defp default_for(:port), do: 0
  defp default_for(:poll_ms), do: 5_000
  defp default_for(:node_prefix), do: "smalt"
  defp default_for(:max_retries), do: 3

  defp status_map(state) do
    members = Node.list(:connected)

    exhausted =
      for {addr, count} <- state.attempts,
          count >= state.cfg.max_retries,
          do: addr

    verdict =
      cond do
        not state.cfg.enabled -> :disabled
        exhausted != [] or not is_nil(state.last_error) -> :degraded
        members == [] -> :joining
        true -> :ready
      end

    %{
      enabled: state.cfg.enabled,
      verdict: verdict,
      self: node(),
      nodes: members,
      joined: length(members),
      dns_name: state.cfg.dns_name,
      port: state.cfg.port,
      exhausted: exhausted,
      last_error: state.last_error
    }
  end

  # Spawn the blocking poll (DNS resolve + Node.connect) off the server
  # process: Node.connect can block for net_ticktime on an unreachable
  # host, and the server must keep answering cluster_status/0 (the
  # readiness face) while a connect is in flight. Armstrong: the error
  # kernel (this server) never performs the blocking work itself.
  defp maybe_spawn_poll(%{in_flight: true} = state), do: state

  defp maybe_spawn_poll(state) do
    %{cfg: cfg, attempts: attempts, last_error: last_error} = state
    parent = self()
    token = make_ref()

    {:ok, pid} =
      Task.start(fn ->
        {attempts, last_error} = run_poll(cfg, attempts, last_error)
        schedule_next(parent, cfg.poll_ms)
        send(parent, {@poll_done_msg, token, attempts, last_error})
      end)

    mon_ref = Process.monitor(pid)
    %{state | in_flight: true, poll_ref: mon_ref, poll_token: token}
  end

  defp run_poll(cfg, attempts, prev_last_error) do
    {addrs, dns_error} = resolve(cfg.dns_name)

    {attempts, connect_last_error} =
      Enum.reduce(addrs, {attempts, nil}, fn addr, {att, err} ->
        target = target_node(cfg.node_prefix, addr)

        cond do
          is_nil(target) ->
            {att, err}

          target in Node.list(:connected) ->
            # healthy member: clear its budget
            {Map.delete(att, addr), err}

          Map.get(att, addr, 0) >= cfg.max_retries ->
            # budget exhausted for this address until DNS stops listing it
            {att, err}

          true ->
            case Node.connect(target) do
              true -> {Map.delete(att, addr), err}
              false -> {Map.put(att, addr, Map.get(att, addr, 0) + 1), {:connect_failed, target}}
              :ignored -> {Map.put(att, addr, Map.get(att, addr, 0) + 1), {:connect_ignored, target}}
            end
        end
      end)

    # drop budgets for addresses that left the DNS answer set (reset on reappear)
    addr_set = MapSet.new(addrs)

    attempts =
      attempts |> Enum.filter(fn {a, _} -> MapSet.member?(addr_set, a) end) |> Map.new()

    last_error =
      cond do
        not is_nil(dns_error) -> dns_error
        not is_nil(connect_last_error) -> connect_last_error
        attempts == %{} -> nil
        true -> prev_last_error
      end

    {attempts, last_error}
  end

  @max_minted 256
  @minted_table :smalt_cluster_minted_nodes
  @node_atom_lock_retries 50

  # nil when the bounded mint budget is exhausted (logged); poll skips that address.
  defp target_node(prefix, addr) do
    ip = :inet.ntoa(addr) |> List.to_string()

    case node_atom("#{prefix}@#{ip}") do
      {:ok, atom} ->
        atom

      {:error, reason} = e when reason in [:atom_budget_exhausted, :lock_contended] ->
        require Logger
        Logger.warning("cluster: refusing to mint node atom for #{prefix}@#{ip}: #{inspect(e)}")
        nil
    end
  end

  @doc false
  @spec node_atom(String.t()) :: {:ok, atom()} | {:error, :atom_budget_exhausted | :lock_contended}
  def node_atom(name) when is_binary(name) do
    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) and pid != self() ->
        try do
          GenServer.call(pid, {:node_atom, name})
        catch
          :exit, {:noproc, _} -> do_node_atom(name)
          :exit, {:normal, _} -> do_node_atom(name)
          :exit, {:shutdown, _} -> do_node_atom(name)
          :exit, {{:shutdown, _}, _} -> do_node_atom(name)
          :exit, {:timeout, _} -> do_node_atom(name)
          :exit, {:killed, _} -> do_node_atom(name)
        end

      _ ->
        do_node_atom(name)
    end
  end

  defp do_node_atom(name) do
    case ensure_minted_table() do
      :ok ->
        case :ets.lookup(@minted_table, name) do
          [{^name, atom}] ->
            {:ok, atom}

          [] ->
            case :global.trans(
                   {{__MODULE__, :node_atom}, self()},
                   fn -> mint_node_atom_locked(name) end,
                   [node()],
                   @node_atom_lock_retries
                 ) do
              :aborted -> {:error, :lock_contended}
              result -> result
            end
        end

      {:error, :lock_contended} = err ->
        err
    end
  end

  defp mint_node_atom_locked(name) do
    case ensure_minted_table() do
      :ok ->
        case :ets.lookup(@minted_table, name) do
          [{^name, atom}] ->
            {:ok, atom}

          [] ->
            if :ets.info(@minted_table, :size) >= @max_minted do
              {:error, :atom_budget_exhausted}
            else
              atom = String.to_atom(name)
              true = :ets.insert(@minted_table, {name, atom})
              {:ok, atom}
            end
        end

      {:error, :lock_contended} = err ->
        err
    end
  end

  defp ensure_minted_table do
    if :ets.info(@minted_table) != :undefined do
      :ok
    else
      case :global.trans(
             {{__MODULE__, :init_minted_table}, self()},
             fn ->
               if :ets.info(@minted_table) == :undefined do
                 :ets.new(@minted_table, [:set, :named_table, :public, read_concurrency: true])
                 install_minted_heir()
               end

               :ok
             end,
             [node()],
             @node_atom_lock_retries
           ) do
        :aborted ->
          if :ets.info(@minted_table) != :undefined, do: :ok, else: {:error, :lock_contended}

        :ok ->
          :ok
      end
    end
  end

  defp install_minted_heir do
    heir =
      spawn(fn ->
        receive do
          :__never__ -> :ok
        end
      end)

    try do
      :ets.setopts(@minted_table, {:heir, heir, nil})
    rescue
      e ->
        Process.exit(heir, :kill)
        reraise e, __STACKTRACE__
    end
  end

  defp resolve(name) do
    # :inet.gethostbyname consults the BEAM resolver (DNS via /etc/resolv.conf)
    # with hosts-table fallback — covers headless-service FQDNs and "localhost".
    case :inet.gethostbyname(String.to_charlist(name), :inet, @dns_timeout_ms) do
      {:ok, {:hostent, _name, _aliases, _af, _len, addrs}} -> {addrs, nil}
      {:error, reason} -> {[], {:dns_failure, name, reason}}
    end
  end

  defp schedule_next(parent, poll_ms) do
    Process.send_after(parent, @poll_msg, poll_ms)
  end
end
