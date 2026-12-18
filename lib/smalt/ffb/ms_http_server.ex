defmodule Smalt.FFB.MsHttpServer do
  @moduledoc """
  Zero-dependency OTP `Supervisor` + `:gen_tcp` HTTP/1.1 server exposing
  `Smalt.FFB.MsWireCompat` endpoints over localhost so unmodified Microsoft JS
  and Python SDK clients receive exact byte-for-byte wire responses with `0 B`
  external cloud egress.

  Supervision tree (`:rest_for_one`):
  1. `:raid` (`Smalt.Raid.SovereignRaid`, omitted only if an external `:raid` is supplied)
  2. `:task_sup` (`Task.Supervisor`, bounded by `:max_connections`)
  3. `:acceptor` (`Smalt.FFB.MsHttpServer.Acceptor`, owns the `:gen_tcp.listen` socket)
  """

  use Supervisor

  require Logger

  alias Smalt.FFB.MsWireCompat
  alias Smalt.Raid.SovereignRaid

  @max_body_bytes 1_048_576
  @max_headers 100
  @reserved_roots ~w(api v1.0 v1 workflows v3 datamap blob oauth2)
  @envelope_magic "SMTB"
  @azure_storage_version "2023-11-03"

  @dataverse_seed [
    %{"accountid" => "00000000-0000-0000-0000-000000000001", "name" => "Contoso"},
    %{"accountid" => "00000000-0000-0000-0000-000000000002", "name" => "Fabrikam"},
    %{"accountid" => "00000000-0000-0000-0000-000000000003", "name" => "Northwind"},
    %{"accountid" => "00000000-0000-0000-0000-000000000004", "name" => "AdventureWorks"},
    %{"accountid" => "00000000-0000-0000-0000-000000000005", "name" => "Tailspin"}
  ]

  @graph_seed [
    %{"id" => "u-1", "displayName" => "Ada Lovelace", "userPrincipalName" => "ada@local.test"},
    %{"id" => "u-2", "displayName" => "Grace Hopper", "userPrincipalName" => "grace@local.test"},
    %{"id" => "u-3", "displayName" => "Alan Turing", "userPrincipalName" => "alan@local.test"},
    %{
      "id" => "u-4",
      "displayName" => "Margaret Hamilton",
      "userPrincipalName" => "margaret@local.test"
    },
    %{
      "id" => "u-5",
      "displayName" => "Edsger Dijkstra",
      "userPrincipalName" => "edsger@local.test"
    }
  ]

  defmodule Acceptor do
    @moduledoc false
    use GenServer

    def start_link(opts) do
      GenServer.start_link(__MODULE__, opts)
    end

    def port(pid) do
      GenServer.call(pid, :port)
    end

    @impl true
    def init(opts) do
      port = Keyword.get(opts, :port, 0)
      ip = Keyword.get(opts, :ip, {127, 0, 0, 1})

      case :gen_tcp.listen(port, [
             :binary,
             packet: :http_bin,
             active: false,
             reuseaddr: true,
             nodelay: true,
             ip: ip
           ]) do
        {:ok, listen} ->
          {:ok, actual_port} = :inet.port(listen)

          state = %{
            listen: listen,
            port: actual_port,
            sup: Keyword.fetch!(opts, :sup),
            external_raid: Keyword.get(opts, :raid),
            accept_pid: nil
          }

          {:ok, state, {:continue, :start_accept}}

        {:error, reason} ->
          {:stop, reason}
      end
    end

    @impl true
    def handle_continue(:start_accept, state) do
      children = Supervisor.which_children(state.sup)

      raid =
        case state.external_raid do
          r when is_pid(r) or (is_atom(r) and not is_nil(r)) ->
            r

          _ ->
            {_, pid, _, _} = List.keyfind!(children, :raid, 0)
            pid
        end

      {_, task_sup, _, _} = List.keyfind!(children, :task_sup, 0)

      Process.flag(:trap_exit, true)
      server_state = %{raid: raid}
      accept_pid = spawn_link(fn -> accept_loop(state.listen, task_sup, server_state) end)
      {:noreply, %{state | accept_pid: accept_pid}}
    end

    @impl true
    def handle_call(:port, _from, state) do
      {:reply, state.port, state}
    end

    @impl true
    def handle_info({:EXIT, pid, _reason}, %{accept_pid: pid} = state) do
      {:stop, :acceptor_loop_exited, state}
    end

    def handle_info(_msg, state), do: {:noreply, state}

    @impl true
    def terminate(_reason, %{listen: listen, accept_pid: accept_pid}) do
      :gen_tcp.close(listen)
      if is_pid(accept_pid) and Process.alive?(accept_pid), do: Process.exit(accept_pid, :kill)
      :ok
    end

    defp accept_loop(listen, task_sup, server_state) do
      case :gen_tcp.accept(listen, 5_000) do
        {:ok, sock} ->
          hand_off(task_sup, sock, server_state)
          accept_loop(listen, task_sup, server_state)

        {:error, :timeout} ->
          accept_loop(listen, task_sup, server_state)

        {:error, _} ->
          :ok
      end
    end

    defp hand_off(task_sup, sock, server_state) do
      child = fn ->
        receive do
          :socket_ready -> Smalt.FFB.MsHttpServer.__handle_conn__(sock, server_state)
        after
          5_000 ->
            :gen_tcp.close(sock)
            :ok
        end
      end

      case Task.Supervisor.start_child(task_sup, child) do
        {:ok, pid} ->
          case :gen_tcp.controlling_process(sock, pid) do
            :ok ->
              send(pid, :socket_ready)

            _error ->
              Process.exit(pid, :kill)
              :gen_tcp.close(sock)
          end

        {:error, _max_children_or_other} ->
          :gen_tcp.close(sock)
      end
    end
  end

  # --- Public Supervision API ---

  @doc "Returns a keyed supervisor child specification for `MsHttpServer`."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts \\ []) do
    id =
      cond do
        opts[:name] != nil -> opts[:name]
        is_integer(opts[:port]) and opts[:port] > 0 -> {__MODULE__, opts[:port]}
        true -> __MODULE__
      end

    %{
      id: id,
      start: {__MODULE__, :start_link_supervised, [opts]},
      type: :supervisor,
      restart: :permanent,
      shutdown: :infinity
    }
  end

  @doc "Starts `MsHttpServer` under supervision, returning `{:ok, sup_pid}`."
  @spec start_link_supervised(keyword()) :: {:ok, pid()} | {:error, term()}
  def start_link_supervised(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  @doc "Starts a supervised localhost HTTP/1.1 server. Returns `{:ok, pid, port}`."
  @spec start_link(keyword()) :: {:ok, pid(), :inet.port_number()} | {:error, term()}
  def start_link(opts \\ []) do
    case start_link_supervised(opts) do
      {:ok, sup_pid} -> {:ok, sup_pid, port(sup_pid)}
      {:error, _} = err -> err
    end
  end

  @doc "Returns the bound TCP port of a running `MsHttpServer` supervisor."
  @spec port(Supervisor.supervisor()) :: :inet.port_number()
  def port(sup) when is_pid(sup) or is_atom(sup) do
    children = Supervisor.which_children(sup)
    {_, acceptor_pid, _, _} = List.keyfind!(children, :acceptor, 0)
    Acceptor.port(acceptor_pid)
  end

  @doc "Stops a running `MsHttpServer` supervisor cleanly and closes its listening socket."
  @spec stop(pid()) :: :ok
  def stop(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      Process.unlink(pid)

      try do
        Supervisor.stop(pid, :shutdown, 5_000)
      catch
        :exit, reason when reason in [:noproc, :normal, :shutdown] ->
          :ok

        :exit, {:noproc, _} ->
          :ok

        :exit, reason ->
          Logger.warning(
            "Smalt.FFB.MsHttpServer.stop/1 unexpected exit for #{inspect(pid)}: reason_class=#{inspect(safe_reason_class(reason))}"
          )

          :ok
      end
    end

    :ok
  end

  @impl true
  def init(opts) do
    max_children = Keyword.get(opts, :max_connections, 256)
    external_raid = opts[:raid]

    raid_children =
      if is_pid(external_raid) or (is_atom(external_raid) and not is_nil(external_raid)) do
        []
      else
        raid_opts =
          cond do
            is_binary(opts[:raid_root]) and opts[:raid_root] != "" ->
              [root: opts[:raid_root]]

            Keyword.has_key?(opts, :raid_root) ->
              [root: opts[:raid_root]]

            true ->
              []
          end

        [%{id: :raid, start: {SovereignRaid, :start_link, [raid_opts]}, shutdown: 5_000}]
      end

    acceptor_opts = [
      sup: self(),
      port: Keyword.get(opts, :port, 0),
      ip: Keyword.get(opts, :ip, {127, 0, 0, 1}),
      raid: external_raid
    ]

    children =
      raid_children ++
        [
          Supervisor.child_spec({Task.Supervisor, max_children: max_children}, id: :task_sup),
          %{id: :acceptor, start: {Acceptor, :start_link, [acceptor_opts]}, shutdown: 5_000}
        ]

    Supervisor.init(children, strategy: :rest_for_one, max_restarts: 5, max_seconds: 5)
  end

  @doc false
  def seed_graph_users(_raid), do: :ok

  # --- Connection & HTTP/1.1 Framing ---

  @doc false
  def __handle_conn__(sock, state) do
    conn_loop(sock, state, true)
  after
    :gen_tcp.close(sock)
  end

  defp conn_loop(sock, state, first_req?) do
    :ok = :inet.setopts(sock, packet: :http_bin)

    case :gen_tcp.recv(sock, 0, 5_000) do
      {:ok, {:http_request, method, uri, ver}} ->
        path = extract_request_path(uri)

        with {:ok, headers} <- read_headers(sock, %{}),
             :ok <- :inet.setopts(sock, packet: :raw),
             {:ok, body} <- read_body(sock, headers) do
          method_str = to_string(method)
          keep_alive? = keep_alive_requested?(ver, headers)
          resp = dispatch(method_str, path, headers, body, state)
          :gen_tcp.send(sock, encode_http_response(method_str, resp, keep_alive?))

          if keep_alive? do
            conn_loop(sock, state, false)
          else
            :ok
          end
        else
          {:error, :body_too_large} ->
            send_refusal(sock, 413)

          {:error, :too_many_headers} ->
            send_refusal(sock, 431)

          {:error, :bad_request} ->
            send_refusal(sock, 400)

          _ ->
            :ok
        end

      {:error, :closed} ->
        :ok

      {:error, :timeout} when not first_req? ->
        :ok

      {:error, {:http_error, _}} ->
        send_refusal(sock, 400)

      _ ->
        :ok
    end
  end

  defp extract_request_path({:abs_path, path}), do: path
  defp extract_request_path({:absoluteURI, _scheme, _host, _port, path}), do: path
  defp extract_request_path(other) when is_binary(other), do: other
  defp extract_request_path(_), do: "/"

  defp keep_alive_requested?(ver, headers) do
    tokens =
      headers
      |> Map.get("connection", "")
      |> String.downcase()
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)

    case ver do
      {1, 1} -> "close" not in tokens
      {1, 0} -> "keep-alive" in tokens
      _ -> false
    end
  end

  defp send_refusal(sock, status) do
    :gen_tcp.send(
      sock,
      encode_http_response("GET", %{status: status, headers: [], body: ""}, false)
    )
  end

  defp read_headers(sock, acc), do: read_headers(sock, acc, 0)

  defp read_headers(sock, acc, count) do
    case :gen_tcp.recv(sock, 0, 5_000) do
      {:ok, :http_eoh} ->
        {:ok, acc}

      {:ok, {:http_header, _, _name, _, _value}} when count >= @max_headers ->
        {:error, :too_many_headers}

      {:ok, {:http_header, _, name, _, value}} ->
        key = String.downcase(to_string(name))
        val = to_string(value)

        next_acc =
          if key == "content-length" and Map.has_key?(acc, "content-length") do
            # Multiple Content-Length headers -> flag for 400 unless identical
            if Map.get(acc, "content-length") == val do
              acc
            else
              Map.put(acc, "content-length", :conflicting)
            end
          else
            Map.put(acc, key, val)
          end

        read_headers(sock, next_acc, count + 1)

      {:ok, {:http_error, _}} ->
        {:error, :bad_request}

      err ->
        err
    end
  end

  defp read_body(sock, headers) do
    te = Map.get(headers, "transfer-encoding", "") |> String.downcase()
    chunked? = String.contains?(te, "chunked")
    cl = Map.get(headers, "content-length")

    expect_continue? =
      Map.get(headers, "expect", "") |> String.downcase() |> String.trim() == "100-continue"

    cond do
      cl == :conflicting ->
        {:error, :bad_request}

      chunked? and cl != nil ->
        {:error, :bad_request}

      chunked? ->
        if expect_continue?, do: :gen_tcp.send(sock, "HTTP/1.1 100 Continue\r\n\r\n")
        read_chunked_body(sock, [], 0)

      cl != nil ->
        case Integer.parse(String.trim(cl)) do
          {n, ""} when n > @max_body_bytes ->
            {:error, :body_too_large}

          {n, ""} when n > 0 ->
            if expect_continue?, do: :gen_tcp.send(sock, "HTTP/1.1 100 Continue\r\n\r\n")
            read_exact_bytes(sock, n)

          {0, ""} ->
            if expect_continue?, do: :gen_tcp.send(sock, "HTTP/1.1 100 Continue\r\n\r\n")
            {:ok, ""}

          _ ->
            {:error, :bad_request}
        end

      true ->
        if expect_continue?, do: :gen_tcp.send(sock, "HTTP/1.1 100 Continue\r\n\r\n")
        {:ok, ""}
    end
  end

  defp read_exact_bytes(sock, n) do
    case :gen_tcp.recv(sock, n, 5_000) do
      {:ok, data} when byte_size(data) == n -> {:ok, data}
      {:ok, _} -> {:error, :bad_request}
      err -> err
    end
  end

  defp read_chunked_body(sock, acc, total) do
    :ok = :inet.setopts(sock, packet: :line)

    case :gen_tcp.recv(sock, 0, 5_000) do
      {:ok, line} ->
        size_hex =
          line
          |> String.trim_trailing("\n")
          |> String.trim_trailing("\r")
          |> String.split(";", parts: 2)
          |> hd()
          |> String.trim()

        case parse_chunk_size(size_hex) do
          {:ok, 0} ->
            :ok = :inet.setopts(sock, packet: :raw)

            with :ok <- drain_chunk_trailers(sock, 0) do
              {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
            end

          {:ok, size} when total + size > @max_body_bytes ->
            {:error, :body_too_large}

          {:ok, size} ->
            :ok = :inet.setopts(sock, packet: :raw)

            with {:ok, chunk} <- read_exact_bytes(sock, size),
                 {:ok, "\r\n"} <- read_exact_bytes(sock, 2) do
              read_chunked_body(sock, [chunk | acc], total + size)
            else
              _ -> {:error, :bad_request}
            end

          :error ->
            {:error, :bad_request}
        end

      err ->
        err
    end
  end

  defp parse_chunk_size(""), do: :error

  defp parse_chunk_size(hex) do
    case Integer.parse(hex, 16) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp drain_chunk_trailers(_sock, count) when count >= @max_headers,
    do: {:error, :too_many_headers}

  defp drain_chunk_trailers(sock, count) do
    :ok = :inet.setopts(sock, packet: :line)

    case :gen_tcp.recv(sock, 0, 5_000) do
      {:ok, "\r\n"} ->
        :ok = :inet.setopts(sock, packet: :raw)
        :ok

      {:ok, "\n"} ->
        :ok = :inet.setopts(sock, packet: :raw)
        :ok

      {:ok, _line} ->
        drain_chunk_trailers(sock, count + 1)

      err ->
        err
    end
  end

  # --- Routing ---

  defp dispatch(method, path, headers, body, state) do
    {raw_path, query_str} =
      case String.split(path, "?", parts: 2) do
        [p, q] -> {p, q}
        [p] -> {p, ""}
      end

    segs =
      raw_path
      |> String.split("/", trim: true)
      |> Enum.map(&URI.decode/1)

    query = URI.decode_query(query_str)

    case {method, segs} do
      # 0. Local OAuth2 Token endpoint (zero-egress static/offline token)
      {"POST", ["oauth2", "v2.0", "token"]} ->
        dispatch_oauth_token()

      {"POST", [_tenant, "oauth2", "v2.0", "token"]} ->
        dispatch_oauth_token()

      # 1. Dynamics 365 / Dataverse OData v4
      {"GET", ["api", "data", "v9.2", entity_set]} ->
        dispatch_dataverse_list(entity_set, query, headers)

      {"POST", ["api", "data", "v9.2", entity_set]} ->
        base = local_base_url(headers, "https://org.crm.dynamics.com")

        MsWireCompat.dataverse_create(entity_set, "00000000-0000-0000-0000-000000000001",
          base_url: base
        )

      # 2. Power BI Embedded + DAX executeQueries
      {"POST", ["v1.0", "myorg", "groups", _g, "datasets", _d, "executeQueries"]} ->
        MsWireCompat.powerbi_execute_queries([%{"[Revenue]" => 125_000, "[Region]" => "EMEA"}])

      {"POST", ["v1.0", "myorg", "GenerateToken"]} ->
        MsWireCompat.powerbi_generate_token()

      # 3. Microsoft Fabric REST
      {"GET", ["v1", "workspaces", workspace_id, "items"]} ->
        MsWireCompat.fabric_list_items(workspace_id, [
          %{"id" => "item-1", "type" => "Lakehouse", "displayName" => "SovereignLH"}
        ])

      # 4. Microsoft Graph (OAuth/CRUD/$select/$filter/pagination)
      {"GET", ["v1.0", "me"]} ->
        dispatch_graph_me(query, state)

      {"GET", ["v1.0", "users"]} ->
        dispatch_graph_users_list(query, headers, state)

      {"POST", ["v1.0", "users"]} ->
        dispatch_graph_user_create(body, state)

      {"GET", ["v1.0", "users", id]} ->
        dispatch_graph_user_get(id, query, state)

      {"PATCH", ["v1.0", "users", id]} ->
        dispatch_graph_user_patch(id, body, state)

      {"DELETE", ["v1.0", "users", id]} ->
        dispatch_graph_user_delete(id, state)

      {"GET", ["v1.0", resource]} ->
        dispatch_graph_list(resource, query, headers)

      # 5. Azure Blob / OneLake DFS (legacy /blob/:container prefix)
      {"GET", ["blob", container]} ->
        dispatch_blob_container_get(container, query, state, true, headers)

      {"HEAD", ["blob", container]} ->
        dispatch_container_properties(container, query, state)

      {"PUT", ["blob", container]} ->
        dispatch_container_put(container, query, headers, state, nil)

      {"DELETE", ["blob", container]} ->
        dispatch_container_delete(container, query, state)

      {"GET", ["blob", container | blob_segs]} when blob_segs != [] ->
        dispatch_blob_get(container, Enum.join(blob_segs, "/"), query, headers, state, true)

      {"HEAD", ["blob", container | blob_segs]} when blob_segs != [] ->
        dispatch_blob_head(container, Enum.join(blob_segs, "/"), state, true)

      {"PUT", ["blob", container | blob_segs]} when blob_segs != [] ->
        dispatch_blob_put(container, Enum.join(blob_segs, "/"), query, headers, body, state)

      {"DELETE", ["blob", container | blob_segs]} when blob_segs != [] ->
        dispatch_blob_delete(container, Enum.join(blob_segs, "/"), headers, state, true)

      # 6. Power Automate (RPA) / Logic Apps
      {"POST", ["workflows", wf, "triggers", "manual", "run"]} ->
        MsWireCompat.logic_apps_trigger_accepted("run-001", "/workflows/#{wf}/runs/run-001")

      {"GET", ["workflows", _wf, "runs", run_id]} ->
        MsWireCompat.logic_apps_run_history(run_id, %{"result" => "ok"})

      # 7. Copilot Studio / Bot Framework Direct Line 3.0
      {"POST", ["v3", "directline", "conversations"]} ->
        MsWireCompat.directline_start_conversation("conv-001")

      {"POST", ["v3", "directline", "conversations", conv_id, "activities"]} ->
        MsWireCompat.directline_post_activity(conv_id, "act-001")

      # 8. Microsoft Purview Atlas v2
      {"GET", ["datamap", "api", "atlas", "v2", "entity", "guid", guid]} ->
        MsWireCompat.purview_atlas_entity(
          guid,
          "azure_datalake_gen2_path",
          %{"name" => "ledger.parquet"}
        )

      # 9. Azure Blob Storage service-level endpoints (GET /?comp=list, GET /?restype=service&comp=properties)
      {"GET", []} ->
        dispatch_service_get(nil, query, headers, state)

      # 10. Official Azure Blob Storage root-style & path-style routes
      {"GET", [seg1]} when seg1 not in @reserved_roots ->
        if Map.has_key?(query, "restype") and query["restype"] != "service" do
          dispatch_blob_container_get(seg1, query, state, false, headers)
        else
          dispatch_service_get(seg1, query, headers, state)
        end

      {"HEAD", [container]} when container not in @reserved_roots ->
        dispatch_container_properties(container, query, state)

      {"PUT", [container]} when container not in @reserved_roots ->
        dispatch_container_put(container, query, headers, state, nil)

      {"DELETE", [container]} when container not in @reserved_roots ->
        dispatch_container_delete(container, query, state)

      {"PUT", [seg1, seg2]} when seg1 not in @reserved_roots ->
        if query["restype"] == "container" do
          dispatch_container_put("#{seg1}/#{seg2}", query, headers, state, seg1)
        else
          dispatch_blob_put(seg1, seg2, query, headers, body, state)
        end

      {"DELETE", [seg1, seg2]} when seg1 not in @reserved_roots ->
        if query["restype"] == "container" do
          dispatch_container_delete("#{seg1}/#{seg2}", query, state)
        else
          dispatch_blob_delete(seg1, seg2, headers, state, false)
        end

      {"GET", [seg1, seg2]} when seg1 not in @reserved_roots ->
        if query["restype"] == "container" do
          dispatch_blob_container_get("#{seg1}/#{seg2}", query, state, false, headers)
        else
          dispatch_blob_get(seg1, seg2, query, headers, state, false)
        end

      {"HEAD", [seg1, seg2]} when seg1 not in @reserved_roots ->
        if query["restype"] == "container" do
          dispatch_container_properties("#{seg1}/#{seg2}", query, state)
        else
          dispatch_blob_head(seg1, seg2, state, false)
        end

      {"PUT", [seg1, seg2 | rest]} when seg1 not in @reserved_roots and rest != [] ->
        {container, blob_name} = resolve_blob_target(state.raid, seg1, seg2, rest)
        dispatch_blob_put(container, blob_name, query, headers, body, state)

      {"GET", [seg1, seg2 | rest]} when seg1 not in @reserved_roots and rest != [] ->
        {container, blob_name} = resolve_blob_target(state.raid, seg1, seg2, rest)
        dispatch_blob_get(container, blob_name, query, headers, state, false)

      {"HEAD", [seg1, seg2 | rest]} when seg1 not in @reserved_roots and rest != [] ->
        {container, blob_name} = resolve_blob_target(state.raid, seg1, seg2, rest)
        dispatch_blob_head(container, blob_name, state, false)

      {"DELETE", [seg1, seg2 | rest]} when seg1 not in @reserved_roots and rest != [] ->
        {container, blob_name} = resolve_blob_target(state.raid, seg1, seg2, rest)
        dispatch_blob_delete(container, blob_name, headers, state, false)

      _ ->
        not_found_json()
    end
  end

  defp resolve_blob_target(raid, seg1, seg2, rest) do
    path_style_container = "#{seg1}/#{seg2}"

    path_style? =
      match?({:ok, _}, SovereignRaid.get(raid, account_key(seg1))) or
        match?({:ok, _}, SovereignRaid.get(raid, container_key(path_style_container))) or
        (seg1 in ["devstoreaccount1", "smaltacct"] and
           match?({:error, :not_found}, SovereignRaid.get(raid, container_key(seg1))))

    if path_style? do
      {path_style_container, Enum.join(rest, "/")}
    else
      {seg1, Enum.join([seg2 | rest], "/")}
    end
  end

  # ---------------------------------------------------------------------------
  # Local OAuth, Dataverse & Microsoft Graph
  # ---------------------------------------------------------------------------

  defp dispatch_oauth_token do
    body =
      JSON.encode!(%{
        "token_type" => "Bearer",
        "expires_in" => 3600,
        "ext_expires_in" => 3600,
        "access_token" => "smalt-local-graph-token"
      })

    %{
      status: 200,
      headers: [{"Content-Type", "application/json; charset=utf-8"}],
      body: body
    }
  end

  defp dispatch_dataverse_list(entity_set, query, headers) do
    base = local_base_url(headers, "https://org.crm.dynamics.com")
    endpoint = "#{base}/api/data/v9.2/#{entity_set}"

    paginate_collection(
      query,
      @dataverse_seed,
      endpoint,
      &MsWireCompat.dataverse_list(entity_set, &1, Keyword.put(&2, :base_url, base))
    )
  end

  defp dispatch_graph_list(resource, query, headers) do
    base = local_base_url(headers, "https://graph.microsoft.com")
    endpoint = "#{base}/v1.0/#{resource}"

    paginate_collection(
      query,
      @graph_seed,
      endpoint,
      &MsWireCompat.graph_list(resource, &1, Keyword.put(&2, :base_url, base))
    )
  end

  defp dispatch_graph_me(query, %{raid: raid}) do
    case load_graph_user(raid, "u-1") do
      {:ok, user} ->
        user |> apply_select(Map.get(query, "$select")) |> graph_single_entity()

      :not_found ->
        graph_error(404, "Request_ResourceNotFound", "Resource 'u-1' does not exist.")
    end
  end

  defp dispatch_graph_users_list(query, headers, %{raid: raid}) do
    base = local_base_url(headers, "https://graph.microsoft.com")
    endpoint = "#{base}/v1.0/users"

    stored_map =
      raid
      |> SovereignRaid.list("graph:users:")
      |> Enum.reduce(%{}, fn key, acc ->
        case SovereignRaid.get(raid, key) do
          {:ok, json} ->
            u = JSON.decode!(json)
            Map.put(acc, u["id"], u)

          _ ->
            acc
        end
      end)

    deleted_set =
      raid
      |> SovereignRaid.list("graph:deleted:")
      |> Enum.map(&String.replace_prefix(&1, "graph:deleted:", ""))
      |> MapSet.new()

    seed_map =
      @graph_seed
      |> Enum.reject(&MapSet.member?(deleted_set, &1["id"]))
      |> Map.new(&{&1["id"], &1})

    users =
      seed_map
      |> Map.merge(stored_map)
      |> Map.values()
      |> Enum.sort_by(& &1["id"])
      |> apply_graph_filter(Map.get(query, "$filter"))
      |> Enum.map(&apply_select(&1, Map.get(query, "$select")))

    paginate_collection(
      query,
      users,
      endpoint,
      &MsWireCompat.graph_list("users", &1, Keyword.put(&2, :base_url, base)),
      full_when_unpaged: true
    )
  end

  defp dispatch_graph_user_get(id, query, %{raid: raid}) do
    case load_graph_user(raid, id) do
      {:ok, user} ->
        user |> apply_select(Map.get(query, "$select")) |> graph_single_entity()

      :not_found ->
        graph_error(404, "Request_ResourceNotFound", "Resource '#{id}' does not exist.")
    end
  end

  defp dispatch_graph_user_create(body, %{raid: raid}) do
    case JSON.decode(body) do
      {:ok, attrs} when is_map(attrs) ->
        id =
          Map.get(attrs, "id") ||
            "u-#{System.unique_integer([:positive, :monotonic])}"

        user = Map.put(attrs, "id", id)
        encoded = JSON.encode!(user)

        case load_graph_user(raid, id) do
          {:ok, _} ->
            graph_error(409, "Request_ResourceConflict", "User '#{id}' already exists.")

          :not_found ->
            case SovereignRaid.put_if(raid, graph_user_key(id), encoded, fn
                   :not_found -> {:ok, [], [graph_deleted_key(id)]}
                   {:ok, _} -> {:error, :already_exists}
                 end) do
              {:ok, _} ->
                %{
                  status: 201,
                  headers: [
                    {"Content-Type", "application/json; odata.metadata=minimal; charset=utf-8"},
                    {"request-id", MsWireCompat.deterministic_uuid({"graph_create", id})}
                  ],
                  body: encoded
                }

              {:error, :already_exists} ->
                graph_error(409, "Request_ResourceConflict", "User '#{id}' already exists.")

              {:error, _} ->
                internal_error_json()
            end
        end

      _ ->
        graph_error(400, "BadRequest", "Invalid JSON payload for user create.")
    end
  end

  defp dispatch_graph_user_patch(id, body, %{raid: raid}) do
    case JSON.decode(body) do
      {:ok, patch} when is_map(patch) ->
        key = graph_user_key(id)

        case load_graph_user(raid, id) do
          {:ok, existing} ->
            merged =
              existing
              |> Map.merge(Map.delete(patch, "id"))
              |> JSON.encode!()

            case SovereignRaid.put(raid, key, merged) do
              {:ok, _} ->
                %{
                  status: 204,
                  headers: [{"request-id", MsWireCompat.deterministic_uuid({"graph_patch", id})}],
                  body: ""
                }

              {:error, _} ->
                internal_error_json()
            end

          :not_found ->
            graph_error(404, "Request_ResourceNotFound", "Resource '#{id}' does not exist.")
        end

      _ ->
        graph_error(400, "BadRequest", "Invalid JSON payload for user update.")
    end
  end

  defp dispatch_graph_user_delete(id, %{raid: raid}) do
    case load_graph_user(raid, id) do
      {:ok, _} ->
        _ = SovereignRaid.delete(raid, graph_user_key(id))

        if Enum.any?(@graph_seed, &(&1["id"] == id)) do
          _ = SovereignRaid.put(raid, graph_deleted_key(id), "1")
        end

        %{
          status: 204,
          headers: [{"request-id", MsWireCompat.deterministic_uuid({"graph_delete", id})}],
          body: ""
        }

      :not_found ->
        graph_error(404, "Request_ResourceNotFound", "Resource '#{id}' does not exist.")
    end
  end

  defp load_graph_user(raid, id) do
    case SovereignRaid.get(raid, graph_user_key(id)) do
      {:ok, json} ->
        {:ok, JSON.decode!(json)}

      {:error, :not_found} ->
        if match?({:ok, _}, SovereignRaid.get(raid, graph_deleted_key(id))) do
          :not_found
        else
          case Enum.find(@graph_seed, &(&1["id"] == id)) do
            nil -> :not_found
            user -> {:ok, user}
          end
        end

      _ ->
        :not_found
    end
  end

  defp graph_single_entity(user) do
    %{
      status: 200,
      headers: [
        {"Content-Type", "application/json; odata.metadata=minimal; charset=utf-8"},
        {"request-id", MsWireCompat.deterministic_uuid({"graph_entity", user["id"]})}
      ],
      body: JSON.encode!(user)
    }
  end

  defp graph_error(status, code, message) do
    %{
      status: status,
      headers: [{"Content-Type", "application/json; charset=utf-8"}],
      body: JSON.encode!(%{"error" => %{"code" => code, "message" => message}})
    }
  end

  defp apply_select(map, nil), do: map
  defp apply_select(map, ""), do: map

  defp apply_select(map, select_str) when is_binary(select_str) do
    fields =
      select_str
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)

    Map.take(map, fields)
  end

  defp apply_graph_filter(users, nil), do: users
  defp apply_graph_filter(users, ""), do: users

  defp apply_graph_filter(users, filter_str) when is_binary(filter_str) do
    trimmed = String.trim(filter_str)

    cond do
      match = Regex.run(~r/^([A-Za-z0-9_]+)\s+eq\s+'([^']*)'$/, trimmed) ->
        [_, field, val] = match
        Enum.filter(users, &(to_string(Map.get(&1, field, "")) == val))

      match = Regex.run(~r/^startswith\(\s*([A-Za-z0-9_]+)\s*,\s*'([^']*)'\s*\)$/i, trimmed) ->
        [_, field, prefix] = match
        Enum.filter(users, &String.starts_with?(to_string(Map.get(&1, field, "")), prefix))

      true ->
        users
    end
  end

  defp paginate_collection(query, items, endpoint, builder, opts \\ []) do
    top_res =
      case Map.fetch(query, "$top") do
        :error -> {:ok, nil}
        {:ok, top_str} -> parse_non_neg_int(top_str)
      end

    skip_res =
      case Map.get(query, "$skiptoken") do
        nil -> {:ok, nil}
        "" -> {:ok, nil}
        tok -> parse_non_neg_int(tok)
      end

    case {top_res, skip_res} do
      {:error, _} ->
        graph_error(400, "BadRequest", "Invalid $top query parameter")

      {_, :error} ->
        graph_error(400, "BadRequest", "Invalid $skiptoken query parameter")

      {{:ok, nil}, {:ok, nil}} ->
        if Keyword.get(opts, :full_when_unpaged, false) do
          builder.(items, [])
        else
          builder.(Enum.take(items, 1), [])
        end

      {{:ok, nil}, {:ok, offset}} ->
        page = Enum.slice(items, offset, 1)
        next_offset = offset + length(page)

        link_opts =
          if length(page) > 0 and next_offset < length(items) do
            [next_link: "#{endpoint}?$skiptoken=#{next_offset}"]
          else
            []
          end

        builder.(page, link_opts)

      {{:ok, top}, {:ok, maybe_offset}} ->
        offset = maybe_offset || 0
        page = Enum.slice(items, offset, top)
        next_offset = offset + length(page)

        link_opts =
          if top > 0 and length(page) > 0 and next_offset < length(items) do
            [next_link: "#{endpoint}?$top=#{top}&$skiptoken=#{next_offset}"]
          else
            []
          end

        builder.(page, link_opts)
    end
  end

  defp local_base_url(headers, fallback) do
    case Map.get(headers, "host") do
      host when is_binary(host) and host != "" -> "http://#{host}"
      _ -> fallback
    end
  end

  defp parse_non_neg_int(val) when is_binary(val) do
    case Integer.parse(val) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> :error
    end
  end

  # ---------------------------------------------------------------------------
  # Azure Blob Service & Container Operations (SovereignRaid-backed)
  # ---------------------------------------------------------------------------

  defp dispatch_service_get(
         account,
         %{"restype" => "service", "comp" => "properties"},
         _headers,
         _state
       ) do
    req_id = MsWireCompat.deterministic_uuid({"service_properties", account || "root"})

    body =
      ~s(<?xml version="1.0" encoding="utf-8"?>) <>
        "<StorageServiceProperties>" <>
        "<Logging><Version>1.0</Version><Read>false</Read><Write>false</Write><Delete>false</Delete>" <>
        "<RetentionPolicy><Enabled>false</Enabled></RetentionPolicy></Logging>" <>
        "<HourMetrics><Version>1.0</Version><Enabled>false</Enabled>" <>
        "<RetentionPolicy><Enabled>false</Enabled></RetentionPolicy></HourMetrics>" <>
        "<MinuteMetrics><Version>1.0</Version><Enabled>false</Enabled>" <>
        "<RetentionPolicy><Enabled>false</Enabled></RetentionPolicy></MinuteMetrics>" <>
        "<Cors />" <>
        "</StorageServiceProperties>"

    %{
      status: 200,
      headers: [
        {"x-ms-version", @azure_storage_version},
        {"x-ms-request-id", req_id},
        {"Content-Type", "application/xml"}
      ],
      body: body
    }
  end

  defp dispatch_service_get(account, %{"comp" => "list"} = query, headers, %{raid: raid}) do
    case parse_max_results(Map.get(query, "maxresults")) do
      :error ->
        invalid_query_param()

      {:ok, max_results} ->
        prefix = Map.get(query, "prefix")
        marker = Map.get(query, "marker")
        account_prefix = if is_binary(account), do: "container:#{account}/", else: "container:"

        containers =
          raid
          |> SovereignRaid.list(account_prefix)
          |> Enum.flat_map(fn key ->
            name = String.replace_prefix(key, account_prefix, "")

            if is_nil(account) and String.contains?(name, "/") do
              []
            else
              meta =
                case SovereignRaid.get(raid, key) do
                  {:ok, json} -> decode_json_map(json)
                  _ -> %{}
                end

              [
                %{
                  name: name,
                  last_modified: meta["created_at"] || MsWireCompat.rfc1123_now(),
                  etag: meta["etag"] || MsWireCompat.deterministic_etag(name)
                }
              ]
            end
          end)
          |> filter_prefix(prefix)
          |> Enum.sort_by(& &1.name)
          |> filter_marker(marker)

        {page, next_marker} = paginate_blobs(containers, max_results)
        endpoint = local_base_url(headers, "https://account.blob.core.windows.net") <> "/"

        req_id =
          MsWireCompat.deterministic_uuid({"list_containers", account || "root", length(page)})

        containers_xml =
          Enum.map_join(page, "", fn c ->
            "<Container>" <>
              "<Name>#{xml_escape(c.name)}</Name>" <>
              "<Properties>" <>
              "<Last-Modified>#{xml_escape(c.last_modified)}</Last-Modified>" <>
              "<Etag>#{xml_escape(c.etag)}</Etag>" <>
              "<LeaseStatus>unlocked</LeaseStatus>" <>
              "<LeaseState>available</LeaseState>" <>
              "</Properties>" <>
              "</Container>"
          end)

        prefix_xml = if is_binary(prefix), do: "<Prefix>#{xml_escape(prefix)}</Prefix>", else: ""
        marker_xml = if is_binary(marker), do: "<Marker>#{xml_escape(marker)}</Marker>", else: ""

        max_xml =
          if is_integer(max_results), do: "<MaxResults>#{max_results}</MaxResults>", else: ""

        next_xml =
          if next_marker != "",
            do: "<NextMarker>#{xml_escape(next_marker)}</NextMarker>",
            else: "<NextMarker />"

        body =
          ~s(<?xml version="1.0" encoding="utf-8"?>) <>
            ~s(<EnumerationResults ServiceEndpoint="#{xml_escape(endpoint)}">) <>
            prefix_xml <>
            marker_xml <>
            max_xml <>
            "<Containers>#{containers_xml}</Containers>" <>
            next_xml <>
            "</EnumerationResults>"

        %{
          status: 200,
          headers: [
            {"x-ms-version", @azure_storage_version},
            {"x-ms-request-id", req_id},
            {"Content-Type", "application/xml"}
          ],
          body: body
        }
    end
  end

  defp dispatch_service_get(_account, _query, _headers, _state), do: not_found_json()

  defp dispatch_container_put(
         container,
         %{"restype" => "container"} = query,
         headers,
         %{raid: raid},
         account
       )
       when not is_map_key(query, "comp") do
    key = container_key(container)
    now = MsWireCompat.rfc1123_now()
    etag = MsWireCompat.deterministic_etag(container)
    meta_headers = extract_ms_metadata(headers)

    meta =
      JSON.encode!(%{
        "created_at" => now,
        "etag" => etag,
        "metadata" => meta_headers
      })

    extra_puts = if is_binary(account), do: [{account_key(account), "1"}], else: []

    case SovereignRaid.put_if(raid, key, meta, fn
           :not_found -> {:ok, extra_puts, []}
           {:ok, _} -> {:error, :already_exists}
         end) do
      {:ok, _} ->
        MsWireCompat.container_create(display_container_name(container),
          last_modified: now,
          etag: etag
        )

      {:error, :already_exists} ->
        MsWireCompat.blob_error(
          409,
          "ContainerAlreadyExists",
          "The specified container already exists."
        )

      {:error, _} ->
        blob_internal_error()
    end
  end

  defp dispatch_container_put(
         container,
         %{"restype" => "container", "comp" => "metadata"},
         headers,
         %{raid: raid},
         _account
       ) do
    key = container_key(container)
    meta_headers = extract_ms_metadata(headers)
    now = MsWireCompat.rfc1123_now()

    case SovereignRaid.get(raid, key) do
      {:ok, existing_json} ->
        existing = decode_json_map(existing_json)
        etag = existing["etag"] || MsWireCompat.deterministic_etag(container)
        updated = existing |> Map.put("metadata", meta_headers) |> Map.put("etag", etag)

        case SovereignRaid.put_if(raid, key, JSON.encode!(updated), fn
               {:ok, _} -> :ok
               :not_found -> {:error, :not_found}
             end) do
          {:ok, _} ->
            req_id = MsWireCompat.deterministic_uuid({"container_set_meta", container})

            %{
              status: 200,
              headers: [
                {"x-ms-version", @azure_storage_version},
                {"x-ms-request-id", req_id},
                {"ETag", etag},
                {"Last-Modified", existing["created_at"] || now}
              ],
              body: ""
            }

          {:error, :not_found} ->
            MsWireCompat.blob_error(
              404,
              "ContainerNotFound",
              "The specified container does not exist."
            )

          {:error, _} ->
            blob_internal_error()
        end

      {:error, :not_found} ->
        MsWireCompat.blob_error(
          404,
          "ContainerNotFound",
          "The specified container does not exist."
        )

      {:error, _} ->
        blob_internal_error()
    end
  end

  defp dispatch_container_put(
         _container,
         %{"restype" => "container"},
         _headers,
         _state,
         _account
       ),
       do: invalid_query_param()

  defp dispatch_container_put(_container, _query, _headers, _state, _account),
    do: not_found_json()

  defp dispatch_container_delete(container, %{"restype" => "container"} = query, %{raid: raid})
       when not is_map_key(query, "comp") do
    key = container_key(container)
    blobs = SovereignRaid.list(raid, blob_prefix(container))
    blocks = SovereignRaid.list(raid, block_container_prefix(container))

    case SovereignRaid.get(raid, key) do
      {:error, :not_found} when blobs == [] ->
        MsWireCompat.blob_error(
          404,
          "ContainerNotFound",
          "The specified container does not exist."
        )

      _ ->
        _ = SovereignRaid.delete_many(raid, [key | blobs ++ blocks])
        MsWireCompat.container_delete(display_container_name(container))
    end
  end

  defp dispatch_container_delete(_container, %{"restype" => "container"}, _state),
    do: invalid_query_param()

  defp dispatch_container_delete(_container, _query, _state), do: not_found_json()

  defp dispatch_container_properties(container, %{"restype" => "container"} = query, %{raid: raid})
       when not is_map_key(query, "comp") do
    case SovereignRaid.get(raid, container_key(container)) do
      {:ok, json} ->
        meta = decode_json_map(json)
        req_id = MsWireCompat.deterministic_uuid({"container_props", container})
        etag = meta["etag"] || MsWireCompat.deterministic_etag(container)
        last_mod = meta["created_at"] || MsWireCompat.rfc1123_now()
        user_meta = encode_ms_metadata_headers(meta["metadata"] || %{})

        %{
          status: 200,
          headers:
            [
              {"x-ms-version", @azure_storage_version},
              {"x-ms-request-id", req_id},
              {"ETag", etag},
              {"Last-Modified", last_mod},
              {"x-ms-lease-status", "unlocked"},
              {"x-ms-lease-state", "available"},
              {"x-ms-has-immutability-policy", "false"},
              {"x-ms-has-legal-hold", "false"}
            ] ++ user_meta,
          body: ""
        }

      {:error, :not_found} ->
        MsWireCompat.blob_error(
          404,
          "ContainerNotFound",
          "The specified container does not exist."
        )

      {:error, _} ->
        blob_internal_error()
    end
  end

  defp dispatch_container_properties(_container, %{"restype" => "container"}, _state),
    do: invalid_query_param()

  defp dispatch_container_properties(_container, _query, _state), do: not_found_json()

  defp dispatch_blob_container_get(
         container,
         %{"restype" => "container"} = query,
         %{raid: raid},
         legacy?,
         headers
       ) do
    case Map.get(query, "comp") do
      nil ->
        dispatch_container_properties(container, query, %{raid: raid})

      "metadata" ->
        case SovereignRaid.get(raid, container_key(container)) do
          {:ok, json} ->
            meta = decode_json_map(json)
            req_id = MsWireCompat.deterministic_uuid({"container_get_meta", container})

            %{
              status: 200,
              headers:
                [
                  {"x-ms-version", @azure_storage_version},
                  {"x-ms-request-id", req_id},
                  {"ETag", meta["etag"] || MsWireCompat.deterministic_etag(container)},
                  {"Last-Modified", meta["created_at"] || MsWireCompat.rfc1123_now()}
                ] ++ encode_ms_metadata_headers(meta["metadata"] || %{}),
              body: ""
            }

          {:error, :not_found} ->
            MsWireCompat.blob_error(
              404,
              "ContainerNotFound",
              "The specified container does not exist."
            )

          {:error, _} ->
            blob_internal_error()
        end

      "list" ->
        dispatch_blob_list(container, query, raid, legacy?, headers)

      _ ->
        invalid_query_param()
    end
  end

  defp dispatch_blob_container_get(_container, _query, _state, _legacy?, _headers),
    do: not_found_json()

  defp dispatch_blob_list(container, query, raid, legacy?, headers) do
    container_exists? =
      legacy? or match?({:ok, _}, SovereignRaid.get(raid, container_key(container)))

    if not container_exists? do
      MsWireCompat.blob_error(404, "ContainerNotFound", "The specified container does not exist.")
    else
      case parse_max_results(Map.get(query, "maxresults")) do
        :error ->
          invalid_query_param()

        {:ok, max_results} ->
          prefix = Map.get(query, "prefix")
          marker = Map.get(query, "marker")

          entries = load_container_blobs(raid, container, legacy?)

          filtered =
            entries
            |> filter_prefix(prefix)
            |> Enum.sort_by(& &1.name)
            |> filter_marker(marker)

          {page, next_marker} = paginate_blobs(filtered, max_results)

          service_endpoint =
            local_base_url(headers, "https://account.blob.core.windows.net") <> "/"

          opts =
            [service_endpoint: service_endpoint]
            |> maybe_put_opt(:prefix, prefix)
            |> maybe_put_opt(:marker, marker)
            |> maybe_put_int_opt(:max_results, max_results)
            |> maybe_put_opt(:next_marker, next_marker)

          MsWireCompat.blob_list(display_container_name(container), page, opts)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Blob Put / Get / Head / Delete / Metadata / Block Staging
  # ---------------------------------------------------------------------------

  defp dispatch_blob_put(container, blob_name, %{"comp" => "block"} = query, headers, body, %{
         raid: raid
       }) do
    block_id = Map.get(query, "blockid", "")

    with :ok <- validate_block_id(block_id),
         :ok <- check_content_md5(headers, body) do
      bkey = staged_block_key(container, blob_name, block_id)

      case SovereignRaid.put(raid, bkey, body) do
        {:ok, _} ->
          req_id =
            MsWireCompat.deterministic_uuid({"stage_block", container, blob_name, block_id})

          %{
            status: 201,
            headers: [
              {"x-ms-version", @azure_storage_version},
              {"x-ms-request-id", req_id},
              {"x-ms-request-server-encrypted", "true"},
              {"Content-MD5", MsWireCompat.content_md5_base64(body)}
            ],
            body: ""
          }

        {:error, _} ->
          blob_internal_error()
      end
    end
  end

  defp dispatch_blob_put(container, blob_name, %{"comp" => "blocklist"}, headers, body, %{
         raid: raid
       }) do
    with {:ok, refs} <- parse_block_list_xml(body),
         :ok <- check_content_md5(headers, body) do
      bkey = blob_key(container, blob_name)

      committed_map =
        case fetch_blob_with_meta(raid, container, blob_name, false) do
          {:ok, _content, meta} -> Map.new(meta["blocks"] || [], &{&1["id"], &1["bytes_b64"]})
          :not_found -> %{}
        end

      staged_prefix = staged_block_prefix(container, blob_name)
      staged_keys = SovereignRaid.list(raid, staged_prefix)

      resolved =
        Enum.reduce_while(refs, {:ok, [], []}, fn {kind, id}, {:ok, parts, block_records} ->
          skey = staged_block_key(container, blob_name, id)

          bytes =
            case kind do
              :uncommitted ->
                case SovereignRaid.get(raid, skey) do
                  {:ok, b} -> {:ok, b}
                  _ -> :error
                end

              :committed ->
                case Map.fetch(committed_map, id) do
                  {:ok, b64} -> Base.decode64(b64)
                  :error -> :error
                end

              :latest ->
                case SovereignRaid.get(raid, skey) do
                  {:ok, b} ->
                    {:ok, b}

                  _ ->
                    case Map.fetch(committed_map, id) do
                      {:ok, b64} -> Base.decode64(b64)
                      :error -> :error
                    end
                end
            end

          case bytes do
            {:ok, bin} ->
              rec = %{"id" => id, "size" => byte_size(bin), "bytes_b64" => Base.encode64(bin)}
              {:cont, {:ok, [bin | parts], [rec | block_records]}}

            :error ->
              {:halt, {:error, :invalid_block_list}}
          end
        end)

      case resolved do
        {:error, :invalid_block_list} ->
          MsWireCompat.blob_error(400, "InvalidBlockList", "The specified block list is invalid.")

        {:ok, parts_rev, records_rev} ->
          full_body = parts_rev |> Enum.reverse() |> IO.iodata_to_binary()
          blocks_meta = Enum.reverse(records_rev)

          content_type =
            Map.get(headers, "x-ms-blob-content-type") ||
              Map.get(headers, "content-type") ||
              "application/octet-stream"

          etag = MsWireCompat.deterministic_etag(full_body)
          content_md5 = MsWireCompat.content_md5_base64(full_body)
          last_modified = MsWireCompat.rfc1123_now()

          meta = %{
            "content_type" => content_type,
            "etag" => etag,
            "content_md5" => content_md5,
            "last_modified" => last_modified,
            "size" => byte_size(full_body),
            "metadata" => extract_ms_metadata(headers),
            "blocks" => blocks_meta
          }

          envelope = encode_blob_envelope(meta, full_body)

          case SovereignRaid.put_if(raid, bkey, envelope, fn existing ->
                 with :ok <- evaluate_put_conditions(existing, headers) do
                   {:ok, [], staged_keys}
                 end
               end) do
            {:ok, _} ->
              MsWireCompat.blob_put(full_body, etag: etag, last_modified: last_modified)

            {:error, :already_exists} ->
              MsWireCompat.blob_error(
                409,
                "BlobAlreadyExists",
                "The specified blob already exists."
              )

            {:error, :condition_not_met} ->
              MsWireCompat.blob_error(
                412,
                "ConditionNotMet",
                "The condition specified using HTTP conditional header(s) is not met."
              )

            {:error, _} ->
              blob_internal_error()
          end
      end
    end
  end

  defp dispatch_blob_put(container, blob_name, %{"comp" => "metadata"}, headers, _body, %{
         raid: raid
       }) do
    bkey = blob_key(container, blob_name)
    user_meta = extract_ms_metadata(headers)
    now = MsWireCompat.rfc1123_now()

    case SovereignRaid.get(raid, bkey) do
      {:ok, raw} ->
        {content, meta} = decode_blob_envelope(raw)
        new_meta = meta |> Map.put("metadata", user_meta) |> Map.put("last_modified", now)
        envelope = encode_blob_envelope(new_meta, content)
        etag = new_meta["etag"] || MsWireCompat.deterministic_etag(content)

        case SovereignRaid.put_if(raid, bkey, envelope, fn existing ->
               evaluate_put_conditions(existing, headers)
             end) do
          {:ok, _} ->
            req_id = MsWireCompat.deterministic_uuid({"blob_set_meta", container, blob_name})

            %{
              status: 200,
              headers: [
                {"x-ms-version", @azure_storage_version},
                {"x-ms-request-id", req_id},
                {"ETag", etag},
                {"Last-Modified", now}
              ],
              body: ""
            }

          {:error, :condition_not_met} ->
            MsWireCompat.blob_error(
              412,
              "ConditionNotMet",
              "The condition specified using HTTP conditional header(s) is not met."
            )

          {:error, _} ->
            blob_internal_error()
        end

      {:error, :not_found} ->
        MsWireCompat.blob_error(404, "BlobNotFound", "The specified blob does not exist.")

      {:error, _} ->
        blob_internal_error()
    end
  end

  defp dispatch_blob_put(_container, _blob_name, %{"comp" => _}, _headers, _body, _state),
    do: invalid_query_param()

  defp dispatch_blob_put(container, blob_name, _query, headers, body, %{raid: raid}) do
    bkey = blob_key(container, blob_name)

    with :ok <- check_content_md5(headers, body) do
      content_type =
        Map.get(headers, "x-ms-blob-content-type") ||
          Map.get(headers, "content-type") ||
          "application/octet-stream"

      etag = MsWireCompat.deterministic_etag(body)
      content_md5 = MsWireCompat.content_md5_base64(body)
      last_modified = MsWireCompat.rfc1123_now()

      meta = %{
        "content_type" => content_type,
        "etag" => etag,
        "content_md5" => content_md5,
        "last_modified" => last_modified,
        "size" => byte_size(body),
        "metadata" => extract_ms_metadata(headers)
      }

      envelope = encode_blob_envelope(meta, body)

      extra_deletes =
        if blob_name == "sovereign-payload",
          do: [legacy_deleted_key(container, blob_name)],
          else: []

      case SovereignRaid.put_if(raid, bkey, envelope, fn existing ->
             with :ok <- evaluate_put_conditions(existing, headers) do
               {:ok, [], extra_deletes}
             end
           end) do
        {:ok, _} ->
          MsWireCompat.blob_put(body, etag: etag, last_modified: last_modified)

        {:error, :already_exists} ->
          MsWireCompat.blob_error(409, "BlobAlreadyExists", "The specified blob already exists.")

        {:error, :condition_not_met} ->
          MsWireCompat.blob_error(
            412,
            "ConditionNotMet",
            "The condition specified using HTTP conditional header(s) is not met."
          )

        {:error, _} ->
          blob_internal_error()
      end
    end
  end

  defp dispatch_blob_get(
         container,
         blob_name,
         %{"comp" => "blocklist"} = query,
         _headers,
         %{raid: raid},
         legacy?
       ) do
    blocklisttype = Map.get(query, "blocklisttype", "committed") |> String.downcase()

    if blocklisttype not in ["committed", "uncommitted", "all"] do
      invalid_query_param()
    else
      blob_res = fetch_blob_with_meta(raid, container, blob_name, legacy?)
      staged_keys = SovereignRaid.list(raid, staged_block_prefix(container, blob_name))

      if blob_res == :not_found and staged_keys == [] do
        MsWireCompat.blob_error(404, "BlobNotFound", "The specified blob does not exist.")
      else
        {committed, content_len} =
          case blob_res do
            {:ok, content, meta} -> {meta["blocks"] || [], byte_size(content)}
            :not_found -> {[], 0}
          end

        uncommitted =
          staged_keys
          |> Enum.flat_map(fn skey ->
            id = String.replace_prefix(skey, staged_block_prefix(container, blob_name), "")

            case SovereignRaid.get(raid, skey) do
              {:ok, b} -> [%{"id" => id, "size" => byte_size(b)}]
              _ -> []
            end
          end)

        committed_out = if blocklisttype in ["committed", "all"], do: committed, else: []
        uncommitted_out = if blocklisttype in ["uncommitted", "all"], do: uncommitted, else: []

        xml =
          ~s(<?xml version="1.0" encoding="utf-8"?>) <>
            "<BlockList>" <>
            render_block_section("CommittedBlocks", committed_out) <>
            render_block_section("UncommittedBlocks", uncommitted_out) <>
            "</BlockList>"

        req_id = MsWireCompat.deterministic_uuid({"get_blocklist", container, blob_name})

        %{
          status: 200,
          headers: [
            {"x-ms-version", @azure_storage_version},
            {"x-ms-request-id", req_id},
            {"x-ms-blob-content-length", Integer.to_string(content_len)},
            {"Content-Type", "application/xml"}
          ],
          body: xml
        }
      end
    end
  end

  defp dispatch_blob_get(_container, _blob_name, %{"comp" => _}, _headers, _state, _legacy?),
    do: invalid_query_param()

  defp dispatch_blob_get(container, blob_name, _query, headers, %{raid: raid}, legacy?) do
    case fetch_blob_with_meta(raid, container, blob_name, legacy?) do
      {:ok, content, meta} ->
        range_header = Map.get(headers, "x-ms-range") || Map.get(headers, "range")

        resp =
          if is_binary(range_header) and range_header != "" do
            serve_blob_range(content, meta, range_header, headers)
          else
            MsWireCompat.blob_get(
              content,
              content_type: meta["content_type"] || "application/octet-stream",
              etag: meta["etag"] || MsWireCompat.deterministic_etag(content)
            )
          end

        append_user_metadata(resp, meta["metadata"])

      :not_found ->
        MsWireCompat.blob_error(404, "BlobNotFound", "The specified blob does not exist.")
    end
  end

  defp dispatch_blob_head(container, blob_name, %{raid: raid}, legacy?) do
    case fetch_blob_with_meta(raid, container, blob_name, legacy?) do
      {:ok, content, meta} ->
        resp =
          MsWireCompat.blob_head(
            content,
            content_type: meta["content_type"] || "application/octet-stream",
            etag: meta["etag"] || MsWireCompat.deterministic_etag(content),
            last_modified: meta["last_modified"] || MsWireCompat.rfc1123_now()
          )

        append_user_metadata(resp, meta["metadata"])

      :not_found ->
        MsWireCompat.blob_error(404, "BlobNotFound", "The specified blob does not exist.")
    end
  end

  defp dispatch_blob_delete(container, blob_name, headers, %{raid: raid}, legacy?) do
    bkey = blob_key(container, blob_name)
    staged_keys = SovereignRaid.list(raid, staged_block_prefix(container, blob_name))

    extra_puts =
      if legacy? and blob_name == "sovereign-payload",
        do: [{legacy_deleted_key(container, blob_name), "1"}],
        else: []

    case SovereignRaid.delete_if(raid, bkey, fn existing ->
           case existing do
             :not_found ->
               if Map.has_key?(headers, "if-match") or Map.has_key?(headers, "if-none-match") do
                 {:error, :not_found}
               else
                 {:ok, extra_puts, staged_keys}
               end

             {:ok, _} ->
               with :ok <- evaluate_delete_conditions(existing, headers) do
                 {:ok, extra_puts, staged_keys}
               end
           end
         end) do
      :ok ->
        MsWireCompat.blob_delete(key: bkey)

      {:error, :not_found} ->
        MsWireCompat.blob_error(404, "BlobNotFound", "The specified blob does not exist.")

      {:error, :condition_not_met} ->
        MsWireCompat.blob_error(
          412,
          "ConditionNotMet",
          "The condition specified using HTTP conditional header(s) is not met."
        )

      {:error, _} ->
        blob_internal_error()
    end
  end

  # ---------------------------------------------------------------------------
  # Single-Stripe "SMTB" Envelope & Conditional Helpers
  # ---------------------------------------------------------------------------

  defp encode_blob_envelope(meta_map, body) when is_map(meta_map) and is_binary(body) do
    meta_json = JSON.encode!(meta_map)

    <<@envelope_magic, 1, byte_size(meta_json)::unsigned-32-little, meta_json::binary,
      body::binary>>
  end

  defp decode_blob_envelope(
         <<@envelope_magic, 1, meta_len::unsigned-32-little, meta_json::binary-size(meta_len),
           body::binary>>
       ) do
    {body, decode_json_map(meta_json)}
  end

  defp decode_blob_envelope(raw) when is_binary(raw), do: {raw, %{}}

  defp decode_json_map(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, map} when is_map(map) -> map
      _ -> %{}
    end
  end

  defp evaluate_put_conditions(existing, headers) do
    with :ok <- eval_if_match(existing, Map.get(headers, "if-match")) do
      eval_if_none_match(existing, Map.get(headers, "if-none-match"), :put)
    end
  end

  defp evaluate_delete_conditions(existing, headers) do
    with :ok <- eval_if_match(existing, Map.get(headers, "if-match")) do
      eval_if_none_match(existing, Map.get(headers, "if-none-match"), :delete)
    end
  end

  defp eval_if_match(_existing, nil), do: :ok
  defp eval_if_match(:not_found, _val), do: {:error, :condition_not_met}
  defp eval_if_match({:ok, _raw}, "*"), do: :ok

  defp eval_if_match({:ok, raw}, expected_etag) do
    {content, meta} = decode_blob_envelope(raw)
    actual_etag = meta["etag"] || MsWireCompat.deterministic_etag(content)
    if etag_matches?(actual_etag, expected_etag), do: :ok, else: {:error, :condition_not_met}
  end

  defp eval_if_none_match(_existing, nil, _op), do: :ok
  defp eval_if_none_match(:not_found, _val, _op), do: :ok
  defp eval_if_none_match({:ok, _raw}, "*", :put), do: {:error, :already_exists}
  defp eval_if_none_match({:ok, _raw}, "*", :delete), do: {:error, :condition_not_met}

  defp eval_if_none_match({:ok, raw}, forbidden_etag, _op) do
    {content, meta} = decode_blob_envelope(raw)
    actual_etag = meta["etag"] || MsWireCompat.deterministic_etag(content)
    if etag_matches?(actual_etag, forbidden_etag), do: {:error, :condition_not_met}, else: :ok
  end

  defp etag_matches?(actual, expected) do
    norm_actual = actual |> String.trim() |> String.trim("\"")
    norm_expected = expected |> String.trim() |> String.trim("\"")
    actual == expected or norm_actual == norm_expected
  end

  defp serve_blob_range(content, meta, range_header, headers) do
    total = byte_size(content)

    case parse_range(range_header, total) do
      {:ok, first, last} ->
        slice = binary_part(content, first, last - first + 1)
        include_range_md5 = Map.get(headers, "x-ms-range-get-content-md5") == "true"

        MsWireCompat.blob_get_range(
          slice,
          first: first,
          last: last,
          total: total,
          full_md5: meta["content_md5"] || MsWireCompat.content_md5_base64(content),
          include_range_md5: include_range_md5,
          content_type: meta["content_type"] || "application/octet-stream",
          etag: meta["etag"] || MsWireCompat.deterministic_etag(content),
          last_modified: meta["last_modified"] || MsWireCompat.rfc1123_now()
        )

      :invalid_range ->
        MsWireCompat.blob_error(
          416,
          "InvalidRange",
          "The range specified is invalid for the current size of the resource.",
          [{"Content-Range", "bytes */#{total}"}]
        )
    end
  end

  defp parse_range(_header, 0), do: :invalid_range

  defp parse_range("bytes=" <> spec, total) when total > 0 do
    case String.split(String.trim(spec), "-", parts: 2) do
      ["", suffix_s] ->
        case Integer.parse(suffix_s) do
          {n, ""} when n > 0 ->
            first = max(0, total - n)
            {:ok, first, total - 1}

          _ ->
            :invalid_range
        end

      [start_s, ""] ->
        case Integer.parse(start_s) do
          {s, ""} when s >= 0 and s < total -> {:ok, s, total - 1}
          _ -> :invalid_range
        end

      [start_s, end_s] ->
        with {s, ""} <- Integer.parse(start_s),
             {e, ""} <- Integer.parse(end_s),
             true <- s >= 0 and s < total and e >= s do
          {:ok, s, min(e, total - 1)}
        else
          _ -> :invalid_range
        end

      _ ->
        :invalid_range
    end
  end

  defp parse_range(_header, _total), do: :invalid_range

  defp check_content_md5(headers, body) do
    case Map.get(headers, "content-md5") do
      nil ->
        :ok

      "" ->
        :ok

      expected ->
        if expected == MsWireCompat.content_md5_base64(body) do
          :ok
        else
          MsWireCompat.blob_error(
            400,
            "Md5Mismatch",
            "The MD5 value specified in the request did not match with the MD5 value calculated by the server."
          )
        end
    end
  end

  defp fetch_blob_with_meta(raid, container, blob_name, legacy?) do
    bkey = blob_key(container, blob_name)

    case SovereignRaid.get(raid, bkey) do
      {:ok, raw} ->
        {content, meta} = decode_blob_envelope(raw)
        {:ok, content, meta}

      {:error, :not_found} when legacy? ->
        case SovereignRaid.get(raid, legacy_deleted_key(container, "sovereign-payload")) do
          {:ok, _} ->
            :not_found

          {:error, :not_found} ->
            {:ok, "sovereign-payload", %{"content_type" => "application/octet-stream"}}
        end

      {:error, :not_found} ->
        :not_found
    end
  end

  defp load_container_blobs(raid, container, legacy?) do
    pfx = blob_prefix(container)

    stored =
      raid
      |> SovereignRaid.list(pfx)
      |> Enum.map(fn bkey ->
        name = String.replace_prefix(bkey, pfx, "")

        {content, meta} =
          case SovereignRaid.get(raid, bkey) do
            {:ok, raw} -> decode_blob_envelope(raw)
            _ -> {"", %{}}
          end

        %{
          name: name,
          size: meta["size"] || byte_size(content),
          content_type: meta["content_type"] || "application/octet-stream",
          etag: meta["etag"],
          content_md5: meta["content_md5"],
          last_modified: meta["last_modified"]
        }
      end)

    if legacy? do
      has_default? = Enum.any?(stored, &(&1.name == "sovereign-payload"))

      deleted? =
        match?(
          {:ok, _},
          SovereignRaid.get(raid, legacy_deleted_key(container, "sovereign-payload"))
        )

      if has_default? or deleted? do
        stored
      else
        [
          %{name: "sovereign-payload", size: 17, content_type: "application/octet-stream"}
          | stored
        ]
      end
    else
      stored
    end
  end

  defp validate_block_id(id) when is_binary(id) and byte_size(id) > 0 do
    case Base.decode64(id) do
      {:ok, decoded} when byte_size(decoded) > 0 and byte_size(decoded) <= 64 -> :ok
      _ -> invalid_query_param()
    end
  end

  defp validate_block_id(_), do: invalid_query_param()

  defp parse_block_list_xml(body) when is_binary(body) do
    refs =
      Regex.scan(
        ~r/<(Latest|Committed|Uncommitted)>([^<]*)<\/(?:Latest|Committed|Uncommitted)>/,
        body
      )
      |> Enum.map(fn [_all, tag, id] ->
        kind =
          case tag do
            "Latest" -> :latest
            "Committed" -> :committed
            "Uncommitted" -> :uncommitted
          end

        {kind, xml_unescape(id)}
      end)

    if refs == [] do
      {:error, :invalid_xml}
      |> then(fn _ ->
        MsWireCompat.blob_error(
          400,
          "InvalidXmlDocument",
          "The block list body contains no block references."
        )
      end)
    else
      {:ok, refs}
    end
  end

  defp render_block_section(tag, []), do: "<#{tag} />"

  defp render_block_section(tag, blocks) do
    items =
      Enum.map_join(blocks, "", fn b ->
        "<Block><Name>#{xml_escape(b["id"])}</Name><Size>#{b["size"]}</Size></Block>"
      end)

    "<#{tag}>#{items}</#{tag}>"
  end

  defp extract_ms_metadata(headers) do
    for {k, v} <- headers,
        String.starts_with?(k, "x-ms-meta-"),
        into: %{} do
      {String.replace_prefix(k, "x-ms-meta-", ""), v}
    end
  end

  defp encode_ms_metadata_headers(meta) when is_map(meta) do
    Enum.map(meta, fn {k, v} -> {"x-ms-meta-#{k}", to_string(v)} end)
  end

  defp append_user_metadata(resp, nil), do: resp
  defp append_user_metadata(resp, meta) when map_size(meta) == 0, do: resp

  defp append_user_metadata(resp, meta) when is_map(meta) do
    %{resp | headers: resp.headers ++ encode_ms_metadata_headers(meta)}
  end

  defp filter_prefix(entries, nil), do: entries
  defp filter_prefix(entries, ""), do: entries

  defp filter_prefix(entries, prefix),
    do: Enum.filter(entries, &String.starts_with?(&1.name, prefix))

  defp filter_marker(entries, nil), do: entries
  defp filter_marker(entries, ""), do: entries
  defp filter_marker(entries, marker), do: Enum.filter(entries, &(&1.name > marker))

  defp paginate_blobs(entries, nil), do: {entries, ""}

  defp paginate_blobs(entries, max_results) when is_integer(max_results) do
    {page, rest} = Enum.split(entries, max_results)

    next_marker =
      if rest != [] and page != [] do
        List.last(page).name
      else
        ""
      end

    {page, next_marker}
  end

  defp parse_max_results(nil), do: {:ok, nil}
  defp parse_max_results(""), do: {:ok, nil}

  defp parse_max_results(val) when is_binary(val) do
    case Integer.parse(val) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp display_container_name(container) do
    case String.split(container, "/", parts: 2) do
      [_acct, name] -> name
      [name] -> name
    end
  end

  defp account_key(account), do: "account:" <> account
  defp container_key(container), do: "container:" <> container
  defp blob_prefix(container), do: "blob:" <> container <> "/"
  defp blob_key(container, blob_name), do: "blob:" <> container <> "/" <> blob_name

  defp staged_block_prefix(container, blob_name),
    do: "block:" <> container <> "/" <> blob_name <> "\0"

  defp staged_block_key(container, blob_name, block_id),
    do: staged_block_prefix(container, blob_name) <> block_id

  defp block_container_prefix(container), do: "block:" <> container <> "/"

  defp legacy_deleted_key(container, blob_name),
    do: "blob_deleted:" <> container <> "/" <> blob_name

  defp graph_user_key(id), do: "graph:users:" <> id
  defp graph_deleted_key(id), do: "graph:deleted:" <> id

  defp invalid_query_param do
    MsWireCompat.blob_error(
      400,
      "InvalidQueryParameterValue",
      "Value for one of the query parameters specified in the request URI is invalid."
    )
  end

  defp blob_internal_error do
    MsWireCompat.blob_error(500, "InternalError", "The server encountered an internal error.")
  end

  defp internal_error_json do
    %{
      status: 500,
      headers: [{"content-type", "application/json"}],
      body: ~s({"error":"internal_error"})
    }
  end

  defp not_found_json do
    %{
      status: 404,
      headers: [{"content-type", "application/json"}],
      body: ~s({"error":"not_found"})
    }
  end

  defp maybe_put_opt(opts, _key, nil), do: opts
  defp maybe_put_opt(opts, _key, ""), do: opts
  defp maybe_put_opt(opts, key, val), do: Keyword.put(opts, key, val)

  defp maybe_put_int_opt(opts, _key, nil), do: opts
  defp maybe_put_int_opt(opts, key, n) when is_integer(n) and n > 0, do: Keyword.put(opts, key, n)
  defp maybe_put_int_opt(opts, _key, _), do: opts

  defp xml_escape(str) when is_binary(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  defp xml_unescape(str) when is_binary(str) do
    str
    |> String.replace("&apos;", "'")
    |> String.replace("&quot;", "\"")
    |> String.replace("&gt;", ">")
    |> String.replace("&lt;", "<")
    |> String.replace("&amp;", "&")
  end

  defp encode_http_response("HEAD", %{status: status, headers: headers, body: body}, keep_alive?) do
    reason = status_reason(status)
    conn_hdr = {"Connection", if(keep_alive?, do: "keep-alive", else: "close")}

    has_content_length? =
      Enum.any?(headers, fn {k, _} -> String.downcase(k) == "content-length" end)

    extra =
      if has_content_length? do
        [conn_hdr]
      else
        [{"Content-Length", Integer.to_string(byte_size(body))}, conn_hdr]
      end

    header_lines =
      headers
      |> Enum.reject(fn {k, _} -> String.downcase(k) == "connection" end)
      |> Kernel.++(extra)
      |> Enum.map_join("\r\n", fn {k, v} -> "#{k}: #{v}" end)

    "HTTP/1.1 #{status} #{reason}\r\n#{header_lines}\r\n\r\n"
  end

  defp encode_http_response(_method, %{status: 204, headers: headers}, keep_alive?) do
    reason = status_reason(204)
    conn_hdr = {"Connection", if(keep_alive?, do: "keep-alive", else: "close")}

    header_lines =
      headers
      |> Enum.reject(fn {k, _} -> String.downcase(k) in ["content-length", "connection"] end)
      |> Kernel.++([conn_hdr])
      |> Enum.map_join("\r\n", fn {k, v} -> "#{k}: #{v}" end)

    "HTTP/1.1 204 #{reason}\r\n#{header_lines}\r\n\r\n"
  end

  defp encode_http_response(_method, %{status: status, headers: headers, body: body}, keep_alive?) do
    reason = status_reason(status)
    content_len = byte_size(body)
    conn_hdr = {"Connection", if(keep_alive?, do: "keep-alive", else: "close")}

    header_lines =
      headers
      |> Enum.reject(fn {k, _} -> String.downcase(k) in ["content-length", "connection"] end)
      |> Kernel.++([{"Content-Length", Integer.to_string(content_len)}, conn_hdr])
      |> Enum.map_join("\r\n", fn {k, v} -> "#{k}: #{v}" end)

    "HTTP/1.1 #{status} #{reason}\r\n#{header_lines}\r\n\r\n" <> body
  end

  defp status_reason(200), do: "OK"
  defp status_reason(201), do: "Created"
  defp status_reason(202), do: "Accepted"
  defp status_reason(204), do: "No Content"
  defp status_reason(206), do: "Partial Content"
  defp status_reason(304), do: "Not Modified"
  defp status_reason(400), do: "Bad Request"
  defp status_reason(404), do: "Not Found"
  defp status_reason(405), do: "Method Not Allowed"
  defp status_reason(409), do: "Conflict"
  defp status_reason(412), do: "Precondition Failed"
  defp status_reason(413), do: "Payload Too Large"
  defp status_reason(416), do: "Range Not Satisfiable"
  defp status_reason(431), do: "Request Header Fields Too Large"
  defp status_reason(500), do: "Internal Server Error"
  defp status_reason(_), do: "OK"

  defp safe_reason_class(%{__struct__: mod}), do: mod
  defp safe_reason_class({tag, _}) when is_atom(tag), do: tag
  defp safe_reason_class(tag) when is_atom(tag), do: tag
  defp safe_reason_class(_), do: :unknown
end
