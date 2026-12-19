defmodule Smalt.ServengineSim.AiElements.ContractProbeSim do
  @moduledoc """
  Live FE<->BE contract parity probe for ServEngine AI Elements (Chatbot,
  Workflow, IDE) backed by GCP Vertex AI (`global` / `gemini-4-neon` /
  `gemini-4-neon`).

  Parses and cross-checks three authoritative source files from the srve checkout
  (root: env `SMALT_SIM_SRVE_ROOT` > `config :smalt, :sim_srve_root` > `../srve`
  relative to the repo; per-file env `SMALT_SIM_VERTEX_CLIENT_PATH`,
  `SMALT_SIM_CONTROLLER_PATH`, `SMALT_SIM_ROUTER_PATH` or app env
  `:sim_vertex_client_path`, `:sim_controller_path`, `:sim_router_path` win over the root):

    1. `servengine-frontend/src/api/ai-elements/vertexClient.ts`
    2. `xaas/lib/xaas_web/controllers/ai_elements_controller.ex`
    3. `xaas/lib/xaas_web/router.ex`

  Verifies 100% parity across:
    * HTTP method + path routing (`GET /api/ai/status`, `POST /api/ai/chat`,
      `POST /api/ai/workflow-step`, `POST /api/ai/ide-assist`)
    * Router pipeline ordering (`:cors` -> `:require_internal_api_token` -> `:api`),
      `OPTIONS /*path` preflight coverage, and mounting before any `forward("/api", ...)`
    * Vertex AI allowed model IDs (`gemini-4-neon`)
    * Response envelope unwrapping (`%{data: ...}`) and error envelope (`%{error: ..., code: ...}`)
    * Required FE response fields vs BE controller `data: %{...}` payload keys
    * Required/core FE request fields vs BE controller accepted `params[...]` keys
  """

  # Repo root (this file lives at lib/smalt/servengine_sim/ai_elements/); the srve
  # checkout is expected as a sibling directory unless overridden.
  @repo_root Path.expand("../../../..", __DIR__)

  @vertex_client_rel "servengine-frontend/src/api/ai-elements/vertexClient.ts"
  @controller_rel "xaas/lib/xaas_web/controllers/ai_elements_controller.ex"
  @router_rel "xaas/lib/xaas_web/router.ex"

  @expected_models ["gemini-4-neon"]

  @type route_spec :: %{method: String.t(), path: String.t()}

  @type parity_report :: %{
          status: :ok | :mismatch,
          fe_routes: [route_spec()],
          be_routes: [route_spec()],
          fe_models: [String.t()],
          be_models: [String.t()],
          be_default_model: String.t() | nil,
          router_checks: map(),
          envelope_checks: map(),
          payload_checks: map(),
          mismatches: [String.t()]
        }

  @doc """
  Returns the resolved srve file paths probed by this simulator
  (per-file env > per-file app env > srve root + relative path).
  """
  @spec default_paths() :: %{
          vertex_client: String.t(),
          controller: String.t(),
          router: String.t()
        }
  def default_paths do
    root = srve_root()

    %{
      vertex_client:
        resolve_path("SMALT_SIM_VERTEX_CLIENT_PATH", :sim_vertex_client_path, root, @vertex_client_rel),
      controller:
        resolve_path("SMALT_SIM_CONTROLLER_PATH", :sim_controller_path, root, @controller_rel),
      router: resolve_path("SMALT_SIM_ROUTER_PATH", :sim_router_path, root, @router_rel)
    }
  end

  @doc """
  Resolves the srve checkout root: env `SMALT_SIM_SRVE_ROOT` > app env
  `:smalt, :sim_srve_root` > `../srve` relative to the smalt repo root.
  """
  @spec srve_root() :: String.t()
  def srve_root do
    nonempty(System.get_env("SMALT_SIM_SRVE_ROOT")) ||
      nonempty(Application.get_env(:smalt, :sim_srve_root)) ||
      Path.expand("../srve", @repo_root)
  end

  @doc """
  Reads the srve files (or custom `:vertex_client`, `:controller`, `:router`
  paths via `opts`) and verifies 100% FE<->BE parity. A missing source file
  returns `{:error, {:contract_source_missing, path}}`.
  """
  @spec probe_files(keyword()) ::
          {:ok, parity_report()}
          | {:error, parity_report() | {:contract_source_missing, String.t()} | {:contract_source_unreadable, String.t(), term()}}
  def probe_files(opts \\ []) do
    paths = default_paths()
    vc_path = Keyword.get(opts, :vertex_client, paths.vertex_client)
    ctrl_path = Keyword.get(opts, :controller, paths.controller)
    router_path = Keyword.get(opts, :router, paths.router)

    with {:ok, vc_src} <- read_source(vc_path),
         {:ok, ctrl_src} <- read_source(ctrl_path),
         {:ok, router_src} <- read_source(router_path) do
      verify_parity(vc_src, ctrl_src, router_src)
    end
  end

  defp read_source(path) do
    case File.read(path) do
      {:ok, src} -> {:ok, src}
      {:error, :enoent} -> {:error, {:contract_source_missing, path}}
      {:error, reason} -> {:error, {:contract_source_unreadable, path, reason}}
    end
  end

  defp resolve_path(env_name, app_key, root, rel) do
    nonempty(System.get_env(env_name)) ||
      nonempty(Application.get_env(:smalt, app_key)) ||
      Path.join(root, rel)
  end

  defp nonempty(v) when is_binary(v) and v != "", do: v
  defp nonempty(_), do: nil

  @doc """
  Verifies 100% FE<->BE route, model, envelope, and payload parity from raw
  source strings for `vertexClient.ts`, `ai_elements_controller.ex`, and `router.ex`.
  """
  @spec verify_parity(String.t(), String.t(), String.t()) ::
          {:ok, parity_report()} | {:error, parity_report()}
  def verify_parity(vertex_client_src, controller_src, router_src)
      when is_binary(vertex_client_src) and is_binary(controller_src) and is_binary(router_src) do
    fe_routes = extract_fe_routes(vertex_client_src)
    be_routes = extract_be_ai_routes(router_src)
    fe_models = extract_fe_models(vertex_client_src)
    be_models = extract_be_allowed_models(controller_src)
    be_default_model = extract_be_default_model(controller_src)

    router_checks = check_router_guards(router_src)
    envelope_checks = check_envelopes(vertex_client_src, controller_src)
    payload_checks = check_payload_parity(vertex_client_src, controller_src)

    mismatches =
      []
      |> check_route_parity(fe_routes, be_routes)
      |> check_model_parity(fe_models, be_models, be_default_model)
      |> collect_map_failures("router", router_checks)
      |> collect_map_failures("envelope", envelope_checks)
      |> collect_payload_failures(payload_checks)

    report = %{
      status: if(mismatches == [], do: :ok, else: :mismatch),
      fe_routes: fe_routes,
      be_routes: be_routes,
      fe_models: fe_models,
      be_models: be_models,
      be_default_model: be_default_model,
      router_checks: router_checks,
      envelope_checks: envelope_checks,
      payload_checks: payload_checks,
      mismatches: Enum.reverse(mismatches)
    }

    if report.status == :ok, do: {:ok, report}, else: {:error, report}
  end

  @doc """
  Extracts `{method, path}` route specs invoked by `requestVertex` in `vertexClient.ts`.
  """
  @spec extract_fe_routes(String.t()) :: [route_spec()]
  def extract_fe_routes(vertex_client_src) when is_binary(vertex_client_src) do
    regex = ~r/requestVertex<[^>]+>\(\s*"([^"]+)"\s*,\s*\{\s*method:\s*"(GET|POST|PUT|PATCH|DELETE)"/s

    Regex.scan(regex, vertex_client_src)
    |> Enum.map(fn [_, path, method] -> %{method: method, path: path} end)
    |> Enum.uniq()
  end

  @doc """
  Extracts `/api/ai/*` routes from `scope "/api", XaasWeb do` in `router.ex`.
  """
  @spec extract_be_ai_routes(String.t()) :: [route_spec()]
  def extract_be_ai_routes(router_src) when is_binary(router_src) do
    case extract_api_ai_scope_block(router_src) do
      nil ->
        []

      block ->
        ~r/\b(get|post|put|patch|delete)\(\s*"(\/ai\/[^"]+)"\s*,/
        |> Regex.scan(block)
        |> Enum.map(fn [_, method, sub_path] ->
          %{method: String.upcase(method), path: "/api" <> sub_path}
        end)
        |> Enum.uniq()
    end
  end

  @doc """
  Extracts literal Vertex model IDs from `export type VertexModelId` in `vertexClient.ts`.
  """
  @spec extract_fe_models(String.t()) :: [String.t()]
  def extract_fe_models(vertex_client_src) when is_binary(vertex_client_src) do
    case Regex.run(~r/export type VertexModelId\s*=\s*([^;]+);/s, vertex_client_src) do
      [_, body] ->
        ~r/"(gemini-[^"]+)"/
        |> Regex.scan(body)
        |> Enum.map(fn [_, model] -> model end)
        |> Enum.uniq()

      _ ->
        []
    end
  end

  @doc """
  Extracts `@allowed_models` from `ai_elements_controller.ex`.
  """
  @spec extract_be_allowed_models(String.t()) :: [String.t()]
  def extract_be_allowed_models(controller_src) when is_binary(controller_src) do
    case Regex.run(~r/@allowed_models\s*\[([^\]]+)\]/s, controller_src) do
      [_, body] ->
        ~r/"([^"]+)"/
        |> Regex.scan(body)
        |> Enum.map(fn [_, model] -> model end)
        |> Enum.uniq()

      _ ->
        []
    end
  end

  @doc """
  Extracts `@default_model` from `ai_elements_controller.ex`.
  """
  @spec extract_be_default_model(String.t()) :: String.t() | nil
  def extract_be_default_model(controller_src) when is_binary(controller_src) do
    case Regex.run(~r/@default_model\s+"([^"]+)"/, controller_src) do
      [_, model] -> model
      _ -> nil
    end
  end

  @doc """
  Extracts required and optional field names from a TypeScript `export interface Name { ... }`.
  """
  @spec extract_ts_interface_fields(String.t(), String.t()) :: %{
          required: [String.t()],
          optional: [String.t()]
        }
  def extract_ts_interface_fields(ts_src, interface_name)
      when is_binary(ts_src) and is_binary(interface_name) do
    pattern = ~r/export interface #{Regex.escape(interface_name)}\s*\{(.*?)\n\}/s

    case Regex.run(pattern, ts_src) do
      [_, body] ->
        lines = String.split(body, "\n")

        Enum.reduce(lines, %{required: [], optional: []}, fn line, acc ->
          case Regex.run(~r/^\s{2}([a-zA-Z_][a-zA-Z0-9_]*)(\?)?\s*:/, line) do
            [_, field, "?"] ->
              %{acc | optional: acc.optional ++ [field]}

            [_, field] ->
              %{acc | required: acc.required ++ [field]}

            _ ->
              acc
          end
        end)

      _ ->
        %{required: [], optional: []}
    end
  end

  @doc """
  Extracts the `data: %{...}` response keys for a given action (`"chat"`,
  `"workflow_step"`, or `"ide_assist"`) in `ai_elements_controller.ex`.
  """
  @spec extract_controller_response_keys(String.t(), String.t()) :: [String.t()]
  def extract_controller_response_keys(controller_src, action_name)
      when is_binary(controller_src) and is_binary(action_name) do
    action_block = extract_def_block(controller_src, action_name)

    case action_block && Regex.run(~r/data:\s*%\{([^}]+)\}/s, action_block) do
      [_, body] ->
        ~r/([a-z_][a-z0-9_]*)\s*:/
        |> Regex.scan(body)
        |> Enum.map(fn [_, key] -> key end)
        |> Enum.uniq()

      _ ->
        []
    end
  end

  @doc """
  Extracts all `params["..."]` keys referenced in `ai_elements_controller.ex`.
  """
  @spec extract_controller_param_keys(String.t()) :: [String.t()]
  def extract_controller_param_keys(controller_src) when is_binary(controller_src) do
    ~r/params\["([^"]+)"\]/
    |> Regex.scan(controller_src)
    |> Enum.map(fn [_, key] -> key end)
    |> Enum.uniq()
  end

  # -- Internal Checks --

  defp check_route_parity(mismatches, fe_routes, be_routes) do
    missing =
      Enum.reject(fe_routes, fn fe_route ->
        Enum.any?(be_routes, fn be_route ->
          be_route.method == fe_route.method and be_route.path == fe_route.path
        end)
      end)

    mismatches =
      if fe_routes == [] do
        ["no FE routes extracted from vertexClient.ts" | mismatches]
      else
        mismatches
      end

    Enum.reduce(missing, mismatches, fn route, acc ->
      ["FE route #{route.method} #{route.path} missing from router.ex" | acc]
    end)
  end

  defp check_model_parity(mismatches, fe_models, be_models, be_default_model) do
    mismatches =
      if MapSet.new(fe_models) != MapSet.new(be_models) do
        [
          "model mismatch: FE=#{inspect(fe_models)} vs BE=#{inspect(be_models)}"
          | mismatches
        ]
      else
        mismatches
      end

    mismatches =
      if not Enum.all?(@expected_models, &(&1 in be_models)) do
        [
          "missing expected Vertex AI models #{inspect(@expected_models)} in BE=#{inspect(be_models)}"
          | mismatches
        ]
      else
        mismatches
      end

    if be_default_model in be_models do
      mismatches
    else
      [
        "BE @default_model #{inspect(be_default_model)} is not in @allowed_models #{inspect(be_models)}"
        | mismatches
      ]
    end
  end

  defp check_router_guards(router_src) do
    block = extract_api_ai_scope_block(router_src) || ""

    pipeline_order_ok? =
      Regex.match?(
        ~r/pipe_through\(\[:cors,\s*:require_internal_api_token,\s*:api\]\)/,
        block
      )

    options_preflight_ok? =
      Regex.match?(~r/options\("\/\*path",\s*LegacyBridgeController,\s*:options_preflight\)/, block)

    mounted_before_forward? =
      case {:binary.match(router_src, ~s(post("/ai/chat")),
            :binary.match(router_src, ~s(forward("/api",))} do
        {{ai_pos, _}, {fwd_pos, _}} -> ai_pos < fwd_pos
        {{_, _}, :nomatch} -> true
        _ -> false
      end

    %{
      pipeline_order_ok?: pipeline_order_ok?,
      options_preflight_ok?: options_preflight_ok?,
      mounted_before_forward?: mounted_before_forward?
    }
  end

  defp check_envelopes(vertex_client_src, controller_src) do
    %{
      fe_unwraps_data_envelope?: String.contains?(vertex_client_src, ~s("data" in payload)),
      fe_sends_bearer_auth?: String.contains?(vertex_client_src, "Bearer "),
      fe_sends_json_headers?:
        String.contains?(vertex_client_src, ~s(Accept: "application/json")) and
          String.contains?(vertex_client_src, ~s(headers["Content-Type"] = "application/json")),
      fe_parses_error_field?: String.contains?(vertex_client_src, ~s("error" in parsed)),
      be_wraps_data_envelope?: String.contains?(controller_src, "data: %{"),
      be_returns_typed_error_envelope?:
        String.contains?(controller_src, "error:") and String.contains?(controller_src, "code:")
    }
  end

  defp check_payload_parity(vertex_client_src, controller_src) do
    be_params = extract_controller_param_keys(controller_src)

    endpoints = [
      {:chat, "VertexChatResponse", "chat", ["messages", "prompt", "model"]},
      {:workflow_step, "VertexWorkflowStepResponse", "workflow_step",
       ["instruction", "prompt", "input", "model"]},
      {:ide_assist, "VertexIdeAssistResponse", "ide_assist",
       ["action", "code", "instruction", "prompt", "language", "model"]}
    ]

    Map.new(endpoints, fn {key, ts_resp_iface, be_action, expected_be_params} ->
      fe_resp_fields = extract_ts_interface_fields(vertex_client_src, ts_resp_iface)
      be_resp_keys = extract_controller_response_keys(controller_src, be_action)

      missing_resp_keys =
        Enum.reject(fe_resp_fields.required, fn field -> field in be_resp_keys end)

      missing_req_params =
        Enum.reject(expected_be_params, fn param -> param in be_params end)

      {key,
       %{
         fe_required_response_fields: fe_resp_fields.required,
         be_response_keys: be_resp_keys,
         missing_response_keys: missing_resp_keys,
         missing_request_params: missing_req_params,
         ok?: missing_resp_keys == [] and missing_req_params == []
       }}
    end)
  end

  defp collect_map_failures(mismatches, prefix, checks_map) do
    Enum.reduce(checks_map, mismatches, fn {k, ok?}, acc ->
      if ok?, do: acc, else: ["#{prefix} check failed: #{k}" | acc]
    end)
  end

  defp collect_payload_failures(mismatches, payload_checks) do
    Enum.reduce(payload_checks, mismatches, fn {endpoint, result}, acc ->
      acc =
        if result.missing_response_keys == [] do
          acc
        else
          [
            "#{endpoint} response missing required FE keys: #{inspect(result.missing_response_keys)}"
            | acc
          ]
        end

      if result.missing_request_params == [] do
        acc
      else
        [
          "#{endpoint} controller missing expected request params: #{inspect(result.missing_request_params)}"
          | acc
        ]
      end
    end)
  end

  defp extract_api_ai_scope_block(router_src) do
    # Locate the `scope "/api", XaasWeb do ... end` block that contains `/ai/chat`.
    ~r/scope\s+"\/api",\s*XaasWeb\s+do(.*?)\n  end/s
    |> Regex.scan(router_src)
    |> Enum.map(fn [full, _inner] -> full end)
    |> Enum.find(&String.contains?(&1, ~s("/ai/chat")))
  end

  defp extract_def_block(src, action_name) do
    pattern = ~r/def #{Regex.escape(action_name)}\(conn,\s*params\)\s+do(.*?)\n  end/s

    case Regex.run(pattern, src) do
      [full, _] -> full
      _ -> nil
    end
  end
end

defmodule Smalt.ServengineSim.AiElements.ErrorSanitizationSim do
  @moduledoc """
  ServEngine AI Elements (Chatbot, Workflow, IDE) + Vertex AI error sanitization
  and safe non-string parameter handling simulator.

  Mirrors the contract of `XaasWeb.AiElementsController` in the reference backend:

    * **Clean JSON error responses**: Every Vertex AI or request validation
      failure is mapped to a stable HTTP status and JSON object (`error`, `code`,
      and optional `allowed_models` / `upstream_status`) with **zero raw Elixir
      `inspect/1` leakage** (no `%Struct{}`, `%{...}`, `{:atom, ...}`,
      `#PID<...>`, `#Reference<...>`, or `=>` map arrows).
    * **Safe non-string param handling**: Arbitrary JSON types (integers,
      floats, booleans, lists, maps, `nil`) in any parameter slot (`model`,
      `prompt`, `message`, `messages`, `instruction`, `input`, `context`,
      `code`, `language`, `file_path`, `filename`, `action`, `step`,
      `step_name`, `node`, `workflow`, `workflow_name`, `system`,
      `system_instruction`) never crash with `FunctionClauseError` or
      `Protocol.UndefinedError`.
    * **Vertex AI alignment**: Enforces `global` location and the allowed model
      allowlist (`gemini-4-neon`).
  """

  @behaviour Plug

  import Plug.Conn

  @allowed_models [
    "gemini-4-neon"
  ]

  @default_model "gemini-4-neon"
  @default_location "global"
  @default_project "servengine-sim"

  @default_chat_system "You are ServEngine AI Assistant. Provide clear, accurate, concise responses."
  @default_workflow_system "You are ServEngine Workflow AI. Execute the requested workflow step accurately and return structured, actionable output."
  @default_ide_system "You are ServEngine IDE Assistant. Provide precise, production-ready code assistance without placeholders or stubs."

  @inspect_leakage_patterns [
    {:elixir_struct, ~r/%[A-Z][A-Za-z0-9_.]*\{/},
    {:elixir_map, ~r/%\{/},
    {:elixir_tuple, ~r/\{:[a-z_][a-zA-Z0-9_]*,/},
    {:elixir_opaque_term, ~r/#(?:PID|Reference|Port|Function)<[^>]+>/},
    {:elixir_map_arrow, ~r/=>/}
  ]

  @type endpoint :: :chat | :workflow_step | :ide_assist

  @doc "Returns the allowed Vertex AI model identifiers."
  @spec allowed_models() :: [String.t()]
  def allowed_models, do: @allowed_models

  @doc "Returns the default Vertex AI model identifier."
  @spec default_model() :: String.t()
  def default_model, do: @default_model

  @doc "Returns the default Vertex AI location (`global`)."
  @spec default_location() :: String.t()
  def default_location, do: @default_location

  # ---------------------------------------------------------------------------
  # Plug interface
  # ---------------------------------------------------------------------------

  @impl true
  def init(opts) when is_list(opts), do: opts

  @impl true
  def call(%Plug.Conn{halted: true} = conn, _opts), do: conn

  def call(%Plug.Conn{} = conn, opts) do
    opts = if is_list(opts), do: opts, else: []

    case route_endpoint(conn.method, conn.request_path) do
      {:ok, endpoint} ->
        params = extract_params(conn)
        handle_endpoint(conn, endpoint, params, opts)

      :not_found ->
        send_json(conn, 404, %{"error" => "not found", "code" => "not_found"})
    end
  end

  defp route_endpoint("POST", "/api/ai/elements/chat"), do: {:ok, :chat}
  defp route_endpoint("POST", "/api/ai/elements/workflow-step"), do: {:ok, :workflow_step}
  defp route_endpoint("POST", "/api/ai/elements/ide-assist"), do: {:ok, :ide_assist}
  defp route_endpoint(_, _), do: :not_found

  defp extract_params(%Plug.Conn{body_params: %Plug.Conn.Unfetched{}} = conn) do
    case conn.params do
      %Plug.Conn.Unfetched{} -> %{}
      params when is_map(params) -> params
      _ -> %{}
    end
  end

  defp extract_params(%Plug.Conn{body_params: body_params}) when is_map(body_params) do
    body_params
  end

  defp extract_params(_conn), do: %{}

  defp handle_endpoint(conn, endpoint, params, opts) do
    backend = Keyword.get(opts, :backend, &default_backend/2)
    project = Keyword.get(opts, :project, @default_project)
    location = Keyword.get(opts, :location, @default_location)

    case validate_params(endpoint, params) do
      {:ok, validated} ->
        backend_opts = [
          model: validated.model,
          system_instruction: validated.system_instruction,
          location: location,
          project: project
        ]

        case backend.(validated.prompt, backend_opts) do
          {:ok, text} when is_binary(text) ->
            send_json(conn, 200, build_success_payload(endpoint, text, validated, project, location))

          {:error, reason} ->
            {status, body} = sanitize_error(reason)
            send_json(conn, status, body)

          unexpected ->
            {status, body} = sanitize_error(unexpected)
            send_json(conn, status, body)
        end

      {:error, reason} ->
        {status, body} = sanitize_error(reason)
        send_json(conn, status, body)
    end
  end

  defp default_backend(prompt, opts) do
    model = Keyword.get(opts, :model, @default_model)
    {:ok, "[#{model}] #{prompt}"}
  end

  defp build_success_payload(:chat, text, validated, project, location) do
    %{
      "data" => %{
        "text" => text,
        "role" => "assistant",
        "model" => validated.model,
        "project" => project,
        "location" => location
      }
    }
  end

  defp build_success_payload(:workflow_step, text, validated, project, location) do
    %{
      "data" => %{
        "text" => text,
        "step" => validated.meta.step,
        "status" => "completed",
        "model" => validated.model,
        "project" => project,
        "location" => location
      }
    }
  end

  defp build_success_payload(:ide_assist, text, validated, project, location) do
    %{
      "data" => %{
        "text" => text,
        "language" => validated.meta.language,
        "file_path" => validated.meta.file_path,
        "action" => validated.meta.action,
        "model" => validated.model,
        "project" => project,
        "location" => location
      }
    }
  end

  defp send_json(conn, status, payload) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(payload))
    |> halt()
  end

  # ---------------------------------------------------------------------------
  # Error sanitization (zero raw Elixir inspect leakage)
  # ---------------------------------------------------------------------------

  @doc """
  Maps an internal controller or Vertex AI error reason to `{http_status, json_map}`.

  Guarantees that no raw Elixir `inspect/1` representation of structs, maps,
  tuples, PIDs, references, or transport errors is ever returned in the JSON
  payload.
  """
  @spec sanitize_error(term()) :: {pos_integer(), map()}
  def sanitize_error(:invalid_model) do
    {400,
     %{
       "error" => "unsupported model",
       "code" => "invalid_model",
       "allowed_models" => @allowed_models
     }}
  end

  def sanitize_error({:missing_prompt, :chat}) do
    {400, %{"error" => "messages or prompt is required", "code" => "invalid_request"}}
  end

  def sanitize_error({:missing_prompt, :workflow_step}) do
    {400, %{"error" => "prompt or input is required", "code" => "invalid_request"}}
  end

  def sanitize_error({:missing_prompt, :ide_assist}) do
    {400, %{"error" => "instruction or prompt is required", "code" => "invalid_request"}}
  end

  def sanitize_error(:missing_prompt) do
    {400, %{"error" => "messages or prompt is required", "code" => "invalid_request"}}
  end

  def sanitize_error(:vertex_ai_not_configured) do
    {503, %{"error" => "Vertex AI is not configured", "code" => "vertex_ai_not_configured"}}
  end

  def sanitize_error(:no_gcp_access_token) do
    {503, %{"error" => "Unable to acquire GCP access token", "code" => "no_gcp_access_token"}}
  end

  def sanitize_error({:vertex_ai_http_error, status, resp}) when is_integer(status) do
    message =
      extract_upstream_error_message(resp) || "Vertex AI upstream error (HTTP #{status})"

    http_status = if status == 429, do: 429, else: 502

    {http_status,
     %{
       "error" => message,
       "code" => "vertex_ai_http_error",
       "upstream_status" => status
     }}
  end

  def sanitize_error({:vertex_ai_request_failed, _reason}) do
    {503, %{"error" => "Vertex AI request failed", "code" => "vertex_ai_request_failed"}}
  end

  def sanitize_error(_unexpected) do
    {503, %{"error" => "Vertex AI service unavailable", "code" => "vertex_ai_unavailable"}}
  end

  @doc """
  Extracts a clean upstream error message from a Vertex AI error JSON map.
  Returns `nil` for non-map, empty, or non-string error payloads.
  """
  @spec extract_upstream_error_message(term()) :: String.t() | nil
  def extract_upstream_error_message(%{"error" => %{"message" => msg}})
      when is_binary(msg) do
    non_empty_string(msg)
  end

  def extract_upstream_error_message(_), do: nil

  @doc """
  Scans a binary (e.g. encoded JSON response body) for raw Elixir `inspect/1`
  leakage such as structs (`%Mod{`), maps (`%{`), tagged tuples (`{:atom,`),
  opaque terms (`#PID<...>`), or map arrows (`=>`).
  """
  @spec detect_inspect_leakage(String.t()) :: :ok | {:error, {:inspect_leakage, [atom()]}}
  def detect_inspect_leakage(body) when is_binary(body) do
    matches =
      @inspect_leakage_patterns
      |> Enum.filter(fn {_tag, regex} -> Regex.match?(regex, body) end)
      |> Enum.map(fn {tag, _regex} -> tag end)

    case matches do
      [] -> :ok
      leaked -> {:error, {:inspect_leakage, leaked}}
    end
  end

  @doc """
  Verifies that a raw JSON response body is a valid JSON error object with
  non-empty string `"error"` and `"code"` fields and zero raw Elixir `inspect`
  leakage.
  """
  @spec verify_clean_json_error(String.t()) :: :ok | {:error, term()}
  def verify_clean_json_error(raw_json) when is_binary(raw_json) do
    with {:ok, decoded} <- Jason.decode(raw_json),
         true <- is_map(decoded) or {:error, :not_a_json_object},
         true <-
           (is_binary(decoded["error"]) and String.trim(decoded["error"]) != "") or
             {:error, :missing_error_field},
         true <-
           (is_binary(decoded["code"]) and String.trim(decoded["code"]) != "") or
             {:error, :missing_code_field},
         :ok <- detect_inspect_leakage(raw_json) do
      :ok
    end
  end

  # ---------------------------------------------------------------------------
  # Safe non-string parameter handling
  # ---------------------------------------------------------------------------

  @doc """
  Validates and normalizes request parameters for `:chat`, `:workflow_step`, or
  `:ide_assist`. Safely handles non-string values in every parameter slot.
  """
  @spec validate_params(endpoint(), term()) :: {:ok, map()} | {:error, term()}
  def validate_params(endpoint, params)
      when endpoint in [:chat, :workflow_step, :ide_assist] do
    safe_params = if is_map(params), do: params, else: %{}

    with {:ok, model} <- resolve_model(Map.get(safe_params, "model")),
         {:ok, prompt, system_instruction, meta} <- build_endpoint_prompt(endpoint, safe_params) do
      {:ok,
       %{
         model: model,
         prompt: prompt,
         system_instruction: system_instruction,
         meta: meta
       }}
    end
  end

  @doc """
  Resolves the requested Vertex AI model. `nil`, `""`, and whitespace-only
  strings default to `gemini-4-neon`. Non-string values (integers,
  maps, lists, booleans) and unknown model names return `{:error, :invalid_model}`.
  """
  @spec resolve_model(term()) :: {:ok, String.t()} | {:error, :invalid_model}
  def resolve_model(nil), do: {:ok, @default_model}
  def resolve_model(""), do: {:ok, @default_model}

  def resolve_model(model) when is_binary(model) do
    trimmed = String.trim(model)

    cond do
      trimmed == "" -> {:ok, @default_model}
      trimmed in @allowed_models -> {:ok, trimmed}
      true -> {:error, :invalid_model}
    end
  end

  def resolve_model(_), do: {:error, :invalid_model}

  @doc """
  Returns the trimmed binary if `val` is a non-empty string, or `nil` for
  whitespace-only strings and any non-string value.
  """
  @spec non_empty_string(term()) :: String.t() | nil
  def non_empty_string(val) when is_binary(val) do
    case String.trim(val) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  def non_empty_string(_), do: nil

  @doc """
  Formats workflow `input` / `context` values safely: strings are trimmed,
  maps/lists are JSON-encoded, and other non-string values return `nil`.
  """
  @spec format_input(term()) :: String.t() | nil
  def format_input(nil), do: nil
  def format_input(val) when is_binary(val), do: non_empty_string(val)

  def format_input(val) when is_map(val) or is_list(val) do
    case Jason.encode(val) do
      {:ok, encoded} -> non_empty_string(encoded)
      {:error, _} -> nil
    end
  end

  def format_input(_), do: nil

  @doc """
  Extracts text from a chat message map (`content`, `parts`, or `text`).
  Safely returns `""` for non-string values or non-map entries.
  """
  @spec extract_message_text(term()) :: String.t()
  def extract_message_text(%{"content" => content}) when is_binary(content) do
    String.trim(content)
  end

  def extract_message_text(%{"parts" => parts}) when is_list(parts) do
    parts
    |> Enum.map(fn
      %{"text" => text} when is_binary(text) -> text
      _ -> ""
    end)
    |> Enum.join("")
    |> String.trim()
  end

  def extract_message_text(%{"text" => text}) when is_binary(text) do
    String.trim(text)
  end

  def extract_message_text(_), do: ""

  defp build_endpoint_prompt(:chat, params) do
    explicit_system =
      non_empty_string(params["system"]) || non_empty_string(params["system_instruction"])

    case params["messages"] do
      messages when is_list(messages) and messages != [] ->
        {system_msgs, conv_msgs} =
          Enum.split_with(messages, fn msg ->
            is_map(msg) and Map.get(msg, "role") == "system"
          end)

        inferred_system =
          system_msgs
          |> Enum.map(&extract_message_text/1)
          |> Enum.reject(&(&1 == ""))
          |> Enum.join("\n")
          |> non_empty_string()

        formatted =
          conv_msgs
          |> Enum.filter(&is_map/1)
          |> Enum.map(fn msg ->
            role = safe_role(Map.get(msg, "role"))
            text = extract_message_text(msg)
            if text == "", do: nil, else: "#{String.capitalize(role)}: #{text}"
          end)
          |> Enum.reject(&is_nil/1)
          |> Enum.join("\n\n")

        fallback_prompt =
          non_empty_string(params["prompt"]) || non_empty_string(params["message"])

        final_prompt =
          case {non_empty_string(formatted), fallback_prompt} do
            {nil, nil} -> nil
            {text, nil} -> text
            {nil, extra} -> extra
            {text, extra} -> "#{text}\n\nUser: #{extra}"
          end

        case final_prompt do
          nil ->
            {:error, {:missing_prompt, :chat}}

          prompt ->
            {:ok, prompt, explicit_system || inferred_system || @default_chat_system, %{}}
        end

      _ ->
        case non_empty_string(params["prompt"]) || non_empty_string(params["message"]) do
          nil ->
            {:error, {:missing_prompt, :chat}}

          prompt ->
            {:ok, prompt, explicit_system || @default_chat_system, %{}}
        end
    end
  end

  defp build_endpoint_prompt(:workflow_step, params) do
    instruction =
      non_empty_string(params["prompt"]) || non_empty_string(params["instruction"])

    input = format_input(params["input"] || params["context"])

    step_name =
      non_empty_string(params["step"]) ||
        non_empty_string(params["step_name"]) ||
        non_empty_string(params["node"]) ||
        "workflow_step"

    workflow_name =
      non_empty_string(params["workflow"]) || non_empty_string(params["workflow_name"])

    system_instruction =
      non_empty_string(params["system"]) ||
        non_empty_string(params["system_instruction"]) ||
        @default_workflow_system

    if is_nil(instruction) and is_nil(input) do
      {:error, {:missing_prompt, :workflow_step}}
    else
      sections =
        [
          if(workflow_name, do: "Workflow: #{workflow_name}"),
          "Step: #{step_name}",
          if(instruction, do: "Instruction:\n#{instruction}"),
          if(input, do: "Input:\n#{input}")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join("\n\n")

      {:ok, sections, system_instruction, %{step: step_name}}
    end
  end

  defp build_endpoint_prompt(:ide_assist, params) do
    instruction =
      non_empty_string(params["instruction"]) || non_empty_string(params["prompt"])

    code = non_empty_string(params["code"])
    language = non_empty_string(params["language"]) || "text"

    file_path =
      non_empty_string(params["file_path"]) || non_empty_string(params["filename"])

    action = non_empty_string(params["action"]) || "assist"

    system_instruction =
      non_empty_string(params["system"]) ||
        non_empty_string(params["system_instruction"]) ||
        @default_ide_system

    if is_nil(instruction) do
      {:error, {:missing_prompt, :ide_assist}}
    else
      sections =
        [
          "Action: #{action}",
          "Language: #{language}",
          if(file_path, do: "File: #{file_path}"),
          "Instruction:\n#{instruction}",
          if(code, do: "Code:\n```#{language}\n#{code}\n```")
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join("\n\n")

      {:ok, sections, system_instruction,
       %{language: language, file_path: file_path, action: action}}
    end
  end

  defp safe_role(role) when is_binary(role) do
    case String.trim(role) do
      "" -> "user"
      trimmed -> trimmed
    end
  end

  defp safe_role(_), do: "user"
end
