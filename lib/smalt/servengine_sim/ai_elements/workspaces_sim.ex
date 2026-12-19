defmodule Smalt.ServengineSim.AiElements.ChatbotSim do
  @moduledoc """
  Simulator for the ServEngine `/ai/chatbot` AI Elements workspace backed by
  GCP Vertex AI (`global` location, `gemini-4-neon` and
  `gemini-4-neon`).

  Mirrors the frontend state machine in
  `servengine-frontend/src/components/features/AiElements/chatbot/useVertexChat.ts`,
  `ChatbotWorkspace.tsx`, and `src/api/ai-elements/vertexClient.ts`:

    * Multi-turn Vertex chat via `POST /api/ai/chat` with full conversation
      history projection (`role`, `content`), optional `system`, `temperature`,
      `maxOutputTokens`, and `context`.
    * Live status probing via `GET /api/ai/status` (`configured`, `project`,
      `location: "global"`, `model`, `availableModels`).
    * Runtime model switching between `"gemini-4-neon"` and
      `"gemini-4-neon"` while preserving conversation history.
    * Last-turn regeneration (`regenerate_last/1`) that trims back to the most
      recent `"user"` message and re-dispatches with the currently active model.
    * Chat clearing (`clear_chat/1`) that resets messages and errors while
      retaining the selected model and Vertex configuration.
  """

  @route "/ai/chatbot"
  @chat_endpoint "/api/ai/chat"
  @status_endpoint "/api/ai/status"
  @default_location "global"
  @default_project "servengine-prod"
  @default_model "gemini-4-neon"
  @supported_models ["gemini-4-neon"]

  @type model_id :: String.t()
  @type role :: String.t()

  @type usage :: %{
          promptTokens: non_neg_integer(),
          completionTokens: non_neg_integer(),
          totalTokens: non_neg_integer()
        }

  @type chat_message :: %{
          required(:id) => String.t(),
          required(:role) => role(),
          required(:content) => String.t(),
          required(:timestamp) => String.t(),
          optional(:model) => model_id() | nil,
          optional(:usage) => usage() | nil
        }

  @type recorded_request :: %{
          endpoint: String.t(),
          method: String.t(),
          body: map() | nil
        }

  @type transport_fn :: (recorded_request() -> {:ok, map()} | {:error, term()})

  @type t :: %__MODULE__{
          route: String.t(),
          model: model_id(),
          location: String.t(),
          project: String.t(),
          configured: boolean(),
          system_prompt: String.t() | nil,
          temperature: float() | nil,
          max_output_tokens: pos_integer() | nil,
          context: map() | nil,
          messages: [chat_message()],
          is_loading: boolean(),
          error: String.t() | nil,
          seq: non_neg_integer(),
          requests: [recorded_request()],
          transport: transport_fn() | nil
        }

  defstruct route: @route,
            model: @default_model,
            location: @default_location,
            project: @default_project,
            configured: true,
            system_prompt: nil,
            temperature: nil,
            max_output_tokens: nil,
            context: nil,
            messages: [],
            is_loading: false,
            error: nil,
            seq: 0,
            requests: [],
            transport: nil

  @doc "Canonical frontend route for the AI Elements chatbot workspace."
  @spec route() :: String.t()
  def route, do: @route

  @doc "Canonical backend endpoint for Vertex AI chat turns."
  @spec chat_endpoint() :: String.t()
  def chat_endpoint, do: @chat_endpoint

  @doc "Canonical backend endpoint for Vertex AI status checks."
  @spec status_endpoint() :: String.t()
  def status_endpoint, do: @status_endpoint

  @doc "Default GCP Vertex AI location (`\"global\"`)."
  @spec default_location() :: String.t()
  def default_location, do: @default_location

  @doc "Default Vertex AI model (`\"gemini-4-neon\"`)."
  @spec default_model() :: model_id()
  def default_model, do: @default_model

  @doc "Supported Vertex AI models in the `/ai/chatbot` model selector."
  @spec supported_models() :: [model_id()]
  def supported_models, do: @supported_models

  @doc "Returns `true` if `model` is a supported `/ai/chatbot` Vertex model."
  @spec supported_model?(term()) :: boolean()
  def supported_model?(model) when is_binary(model), do: model in @supported_models
  def supported_model?(_), do: false

  @doc """
  Creates a new `/ai/chatbot` simulation session.

  Options:
    * `:initial_model` - initial Vertex model (defaults to `"gemini-4-neon"`;
      unsupported values fall back to `"gemini-4-neon"`, matching `ChatbotWorkspace`).
    * `:initial_messages` - initial list of chat messages (defaults to `[]`).
    * `:system_prompt` - optional system instruction forwarded as `system`.
    * `:temperature` - optional sampling temperature.
    * `:max_output_tokens` - optional `maxOutputTokens` cap.
    * `:context` - optional context map forwarded to `/api/ai/chat`.
    * `:project` - GCP project ID (defaults to `"servengine-prod"`).
    * `:location` - GCP Vertex AI location (defaults to `"global"`).
    * `:configured` - whether Vertex credentials are configured (defaults to `true`).
    * `:transport` - optional 1-arity function `(request -> {:ok, response} | {:error, reason})`.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) when is_list(opts) do
    raw_model = Keyword.get(opts, :initial_model, @default_model)
    model = if supported_model?(raw_model), do: raw_model, else: @default_model
    initial_messages = Keyword.get(opts, :initial_messages, [])

    %__MODULE__{
      route: @route,
      model: model,
      location: Keyword.get(opts, :location, @default_location),
      project: Keyword.get(opts, :project, @default_project),
      configured: Keyword.get(opts, :configured, true),
      system_prompt: Keyword.get(opts, :system_prompt),
      temperature: Keyword.get(opts, :temperature),
      max_output_tokens: Keyword.get(opts, :max_output_tokens),
      context: Keyword.get(opts, :context),
      messages: initial_messages,
      seq: length(initial_messages),
      transport: Keyword.get(opts, :transport)
    }
  end

  @doc """
  Simulates `GET /api/ai/status` to verify Vertex AI readiness.
  """
  @spec fetch_status(t()) :: {:ok, map(), t()} | {:error, String.t(), t()}
  def fetch_status(%__MODULE__{} = state) do
    request = %{endpoint: @status_endpoint, method: "GET", body: nil}
    state = record_request(state, request)

    case dispatch_transport(state, request) do
      {:ok, payload} ->
        {:ok, payload, state}

      {:error, reason} ->
        {:error, format_error(reason), state}
    end
  end

  @doc """
  Switches the active Vertex AI model while preserving conversation history.
  """
  @spec set_model(t(), model_id()) :: {:ok, t()} | {:error, {:unsupported_model, term()}}
  def set_model(%__MODULE__{} = state, model) do
    if supported_model?(model) do
      {:ok, %{state | model: model}}
    else
      {:error, {:unsupported_model, model}}
    end
  end

  @doc """
  Mirrors `ChatbotWorkspace.handleSubmit(prompt, selectedModel)`: switches
  models when `selected_model` differs from the active model, then sends the
  user prompt.
  """
  @spec submit_with_model(t(), String.t(), model_id()) ::
          {:ok, chat_message(), t()}
          | {:noop, t()}
          | {:error, term(), t()}
  def submit_with_model(%__MODULE__{} = state, content, selected_model) do
    case set_model(state, selected_model) do
      {:ok, updated} -> send_message(updated, content)
      {:error, reason} -> {:error, reason, state}
    end
  end

  @doc """
  Sends a user message and executes a Vertex AI chat turn via `POST /api/ai/chat`.

  Blank or whitespace-only messages are ignored and return `{:noop, state}`.
  On transport failure, the user message remains in `state.messages` and
  `state.error` is populated (matching `useVertexChat.ts`).
  """
  @spec send_message(t(), String.t()) ::
          {:ok, chat_message(), t()} | {:noop, t()} | {:error, String.t(), t()}
  def send_message(%__MODULE__{} = state, content) when is_binary(content) do
    trimmed = String.trim(content)

    if trimmed == "" do
      {:noop, state}
    else
      next_seq = state.seq + 1

      user_message = %{
        id: "user-#{next_seq}",
        role: "user",
        content: trimmed,
        timestamp: synthetic_timestamp(next_seq)
      }

      next_state = %{
        state
        | messages: state.messages ++ [user_message],
          seq: next_seq
      }

      execute_chat(next_state)
    end
  end

  @doc """
  Regenerates the last assistant response by trimming history back to the most
  recent `"user"` message and re-issuing `POST /api/ai/chat` with the currently
  selected model.

  Returns `{:noop, state}` when no `"user"` message exists in the conversation.
  """
  @spec regenerate_last(t()) ::
          {:ok, chat_message(), t()} | {:noop, t()} | {:error, String.t(), t()}
  def regenerate_last(%__MODULE__{messages: messages} = state) do
    case last_user_index(messages) do
      nil ->
        {:noop, state}

      idx ->
        trimmed_history = Enum.slice(messages, 0..idx)
        execute_chat(%{state | messages: trimmed_history})
    end
  end

  @doc """
  Clears all chat messages and error state while preserving the active model
  and Vertex AI configuration.
  """
  @spec clear_chat(t()) :: t()
  def clear_chat(%__MODULE__{} = state) do
    %{state | messages: [], error: nil, is_loading: false}
  end

  @doc "Clears the current error banner without altering messages."
  @spec clear_error(t()) :: t()
  def clear_error(%__MODULE__{} = state) do
    %{state | error: nil}
  end

  @doc """
  Projects internal chat messages into the `VertexChatMessage[]` wire shape
  (`%{role: ..., content: ...}`).
  """
  @spec to_vertex_messages([chat_message()]) :: [%{role: role(), content: String.t()}]
  def to_vertex_messages(messages) when is_list(messages) do
    Enum.map(messages, fn msg ->
      %{role: msg.role, content: msg.content}
    end)
  end

  @doc """
  Validates structural invariants of a simulated `/ai/chatbot` session.
  """
  @spec validate_session(t()) :: :ok | {:error, [String.t()]}
  def validate_session(%__MODULE__{} = state) do
    errors =
      []
      |> check(state.route == @route, "route must be #{@route}")
      |> check(state.location == @default_location, "location must be #{@default_location}")
      |> check(supported_model?(state.model), "unsupported active model: #{inspect(state.model)}")
      |> check(
        Enum.all?(state.messages, &valid_message?/1),
        "all messages must have valid id, role, and non-empty content"
      )
      |> check(
        Enum.all?(state.requests, &valid_request?/1),
        "all recorded requests must match the Vertex AI endpoint contract"
      )

    case errors do
      [] -> :ok
      list -> {:error, Enum.reverse(list)}
    end
  end

  # -- Private helpers --------------------------------------------------------

  defp execute_chat(%__MODULE__{} = state) do
    body = build_chat_request_body(state)
    request = %{endpoint: @chat_endpoint, method: "POST", body: body}
    state = %{record_request(state, request) | is_loading: true, error: nil}

    case dispatch_transport(state, request) do
      {:ok, response} ->
        next_seq = state.seq + 1
        response_model = Map.get(response, :model) || Map.get(response, "model") || state.model
        response_text = Map.get(response, :text) || Map.get(response, "text") || ""
        response_usage = Map.get(response, :usage) || Map.get(response, "usage")

        assistant_message = %{
          id: "assistant-#{next_seq}",
          role: "assistant",
          content: response_text,
          timestamp: synthetic_timestamp(next_seq),
          model: response_model,
          usage: response_usage
        }

        updated = %{
          state
          | messages: state.messages ++ [assistant_message],
            seq: next_seq,
            is_loading: false,
            error: nil
        }

        {:ok, assistant_message, updated}

      {:error, reason} ->
        err_msg = format_error(reason)
        updated = %{state | is_loading: false, error: err_msg}
        {:error, err_msg, updated}
    end
  end

  defp build_chat_request_body(%__MODULE__{} = state) do
    base = %{
      messages: to_vertex_messages(state.messages),
      model: state.model
    }

    base
    |> maybe_put(:system, state.system_prompt)
    |> maybe_put(:temperature, state.temperature)
    |> maybe_put(:maxOutputTokens, state.max_output_tokens)
    |> maybe_put(:context, state.context)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp dispatch_transport(%__MODULE__{transport: transport}, request)
       when is_function(transport, 1) do
    transport.(request)
  end

  defp dispatch_transport(%__MODULE__{} = state, %{endpoint: @status_endpoint, method: "GET"}) do
    {:ok,
     %{
       configured: state.configured,
       project: state.project,
       location: state.location,
       model: state.model,
       availableModels: @supported_models
     }}
  end

  defp dispatch_transport(%__MODULE__{configured: false}, %{endpoint: @chat_endpoint}) do
    {:error, "Vertex AI credentials or project are not configured on the backend"}
  end

  defp dispatch_transport(%__MODULE__{} = state, %{endpoint: @chat_endpoint, body: body}) do
    turns = length(body.messages)
    last_prompt = body.messages |> List.last() |> Map.get(:content, "")
    prompt_tokens = Enum.reduce(body.messages, 0, fn m, acc -> acc + byte_size(m.content) end)
    reply = "[#{body.model}@#{state.location} turn=#{turns}] #{last_prompt}"
    completion_tokens = byte_size(reply)

    {:ok,
     %{
       text: reply,
       model: body.model,
       project: state.project,
       location: state.location,
       usage: %{
         promptTokens: prompt_tokens,
         completionTokens: completion_tokens,
         totalTokens: prompt_tokens + completion_tokens
       }
     }}
  end

  defp record_request(%__MODULE__{requests: requests} = state, request) do
    %{state | requests: requests ++ [request]}
  end

  defp last_user_index(messages) do
    messages
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.find_value(fn
      {%{role: "user"}, idx} -> idx
      _ -> nil
    end)
  end

  defp synthetic_timestamp(seq) do
    "2026-11-19T00:00:#{seq |> rem(60) |> Integer.to_string() |> String.pad_leading(2, "0")}Z"
  end

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(%{message: msg}) when is_binary(msg), do: msg
  defp format_error(reason), do: inspect(reason)

  defp valid_message?(%{id: id, role: role, content: content})
       when is_binary(id) and role in ["user", "assistant", "system"] and
              is_binary(content) and byte_size(content) > 0,
       do: true

  defp valid_message?(_), do: false

  defp valid_request?(%{endpoint: @status_endpoint, method: "GET", body: nil}), do: true

  defp valid_request?(%{
         endpoint: @chat_endpoint,
         method: "POST",
         body: %{messages: [_ | _], model: model}
       }),
       do: supported_model?(model)

  defp valid_request?(_), do: false

  defp check(errors, true, _msg), do: errors
  defp check(errors, false, msg), do: [msg | errors]
end

defmodule Smalt.ServengineSim.AiElements.WorkflowSim do
  @moduledoc """
  Simulator for the `/ai/workflow` 5-node ServEngine DAG
  (`Intake -> Triage -> Dispatch -> Proposal -> QA`) with sequential Vertex AI
  step chaining.

  Aligned with the reference AI Elements (`WorkflowWorkspace.tsx` and
  `vertexClient.ts`) and Vertex AI (`location: "global"`,
  `gemini-4-neon`).

  Capabilities:
    * Defines the canonical 5-node ServEngine workflow DAG and edge topology.
    * Validates DAG invariants (unique node IDs, valid edge endpoints,
      acyclicity via Kahn's topological sort, supported Vertex AI models, and
      `global` Vertex AI location).
    * Builds `VertexWorkflowStepRequest`-compatible payloads with `{{input}}`
      prompt interpolation and accumulated `previous_outputs` chaining.
    * Executes steps sequentially through an injectable Vertex step executor
      (or a deterministic built-in simulator) and fails closed on step errors
      without executing downstream nodes.
  """

  @workflow_route "/ai/workflow"
  @vertex_step_endpoint "/api/ai/vertex/workflow/step"
  @default_location "global"
  @default_project "servengine-prod"
  @default_workflow_id "servengine-wo-dag"
  @supported_models ["gemini-4-neon"]

  @type node_status :: :idle | :running | :completed | :error | :skipped
  @type node_kind :: :intake | :analyze | :dispatch | :transform | :summarize | :custom

  @type workflow_node :: %{
          required(:id) => String.t(),
          required(:label) => String.t(),
          required(:kind) => node_kind(),
          required(:model) => String.t(),
          required(:prompt) => String.t(),
          required(:system_prompt) => String.t(),
          optional(:status) => node_status(),
          optional(:output) => String.t() | nil,
          optional(:error) => term() | nil,
          optional(:duration_ms) => non_neg_integer() | nil,
          optional(:temperature) => float()
        }

  @type dag :: %{
          required(:nodes) => [workflow_node()],
          required(:edges) => [{String.t(), String.t()}]
        }

  @type step_request :: %{
          workflow_id: String.t(),
          step_id: String.t(),
          step_name: String.t(),
          step_type: String.t(),
          instruction: String.t(),
          input: String.t(),
          previous_outputs: %{String.t() => String.t()},
          system: String.t(),
          model: String.t(),
          location: String.t(),
          project: String.t(),
          endpoint: String.t(),
          temperature: float()
        }

  @type step_response :: %{
          text: String.t(),
          output: String.t(),
          step_id: String.t(),
          status: String.t(),
          model: String.t(),
          project: String.t(),
          location: String.t(),
          latency_ms: non_neg_integer()
        }

  @type step_executor :: (step_request() -> {:ok, step_response() | map()} | {:error, term()})

  @doc "Returns the canonical AI Elements route path (`/ai/workflow`)."
  @spec workflow_route() :: String.t()
  def workflow_route, do: @workflow_route

  @doc "Returns the Vertex AI workflow step endpoint path."
  @spec vertex_step_endpoint() :: String.t()
  def vertex_step_endpoint, do: @vertex_step_endpoint

  @doc "Returns the supported Vertex AI model IDs."
  @spec supported_models() :: [String.t()]
  def supported_models, do: @supported_models

  @doc "Returns the required Vertex AI location (`\"global\"`)."
  @spec default_location() :: String.t()
  def default_location, do: @default_location

  @doc """
  Returns the canonical 5-node ServEngine DAG:
  `intake -> triage -> dispatch -> proposal -> qa`.
  """
  @spec default_dag() :: dag()
  def default_dag do
    %{
      nodes: [
        %{
          id: "intake",
          label: "Intake",
          kind: :intake,
          model: "gemini-4-neon",
          prompt:
            "Normalize incoming work order request into trade, urgency, location, and scope:\n\n{{input}}",
          system_prompt:
            "You are a ServEngine facilities intake specialist. Return concise structured bullets.",
          status: :idle,
          output: nil,
          error: nil,
          duration_ms: nil,
          temperature: 0.1
        },
        %{
          id: "triage",
          label: "Triage",
          kind: :analyze,
          model: "gemini-4-neon",
          prompt:
            "Evaluate SLA priority, required certifications, NTE threshold, and safety precautions:\n\n{{input}}",
          system_prompt:
            "You are a ServEngine SLA and safety triage analyst. Be precise and actionable.",
          status: :idle,
          output: nil,
          error: nil,
          duration_ms: nil,
          temperature: 0.1
        },
        %{
          id: "dispatch",
          label: "Dispatch",
          kind: :dispatch,
          model: "gemini-4-neon",
          prompt:
            "Select technician dispatch brief, ETA window, and on-site diagnostic checklist:\n\n{{input}}",
          system_prompt:
            "You are a senior ServEngine dispatch coordinator. Produce a ready-to-send dispatch brief.",
          status: :idle,
          output: nil,
          error: nil,
          duration_ms: nil,
          temperature: 0.2
        },
        %{
          id: "proposal",
          label: "Proposal",
          kind: :transform,
          model: "gemini-4-neon",
          prompt:
            "Draft itemized repair proposal, labor/materials estimate, and NTE compliance summary:\n\n{{input}}",
          system_prompt:
            "You are a ServEngine commercial estimating specialist. Output a structured proposal.",
          status: :idle,
          output: nil,
          error: nil,
          duration_ms: nil,
          temperature: 0.2
        },
        %{
          id: "qa",
          label: "QA",
          kind: :summarize,
          model: "gemini-4-neon",
          prompt:
            "Verify completion evidence, SLA adherence, and invoice readiness for closeout:\n\n{{input}}",
          system_prompt:
            "You are a ServEngine QA auditor. Return PASS/FAIL verdict with itemized checks.",
          status: :idle,
          output: nil,
          error: nil,
          duration_ms: nil,
          temperature: 0.0
        }
      ],
      edges: [
        {"intake", "triage"},
        {"triage", "dispatch"},
        {"dispatch", "proposal"},
        {"proposal", "qa"}
      ]
    }
  end

  @doc """
  Validates the DAG structure, model allowlist, and acyclicity.

  Returns `{:ok, ordered_node_ids}` in topological execution order, or
  `{:error, reason}`.
  """
  @spec validate_dag(dag()) :: {:ok, [String.t()]} | {:error, term()}
  def validate_dag(%{nodes: nodes, edges: edges}) when is_list(nodes) and is_list(edges) do
    with :ok <- ensure_non_empty(nodes),
         :ok <- ensure_unique_ids(nodes),
         :ok <- ensure_supported_models(nodes),
         node_ids = MapSet.new(nodes, & &1.id),
         :ok <- ensure_valid_edges(edges, node_ids) do
      topological_sort(nodes, edges)
    end
  end

  def validate_dag(_), do: {:error, :invalid_dag_shape}

  @doc """
  Validates Vertex AI configuration. Enforces `location == "global"`.
  """
  @spec validate_vertex_config(keyword()) :: :ok | {:error, term()}
  def validate_vertex_config(opts \\ []) do
    location = Keyword.get(opts, :location, @default_location)

    if location == @default_location do
      :ok
    else
      {:error, {:invalid_vertex_location, location, expected: @default_location}}
    end
  end

  @doc """
  Substitutes `{{input}}` in a node prompt template with the upstream text.
  If `{{input}}` is not present, appends the input text when non-empty.
  """
  @spec render_prompt(String.t(), String.t()) :: String.t()
  def render_prompt(template, input) when is_binary(template) and is_binary(input) do
    cond do
      String.contains?(template, "{{input}}") ->
        String.replace(template, "{{input}}", input)

      String.trim(input) == "" ->
        template

      true ->
        template <> "\n\n" <> input
    end
  end

  @doc """
  Builds a `VertexWorkflowStepRequest`-aligned payload for a single DAG node.
  """
  @spec build_step_request(workflow_node(), String.t(), %{String.t() => String.t()}, keyword()) ::
          step_request()
  def build_step_request(node, step_input, previous_outputs, opts \\ []) do
    %{
      workflow_id: Keyword.get(opts, :workflow_id, @default_workflow_id),
      step_id: node.id,
      step_name: node.label,
      step_type: Atom.to_string(node.kind),
      instruction: render_prompt(node.prompt, step_input),
      input: step_input,
      previous_outputs: previous_outputs,
      system: node.system_prompt,
      model: node.model,
      location: Keyword.get(opts, :location, @default_location),
      project: Keyword.get(opts, :project, @default_project),
      endpoint: @vertex_step_endpoint,
      temperature: Map.get(node, :temperature, 0.1)
    }
  end

  @doc """
  Executes the ServEngine workflow DAG sequentially, chaining each node's output
  into the next node's `{{input}}` and accumulating `previous_outputs`.

  Options:
    * `:dag` - DAG map (defaults to `default_dag/0`)
    * `:workflow_id` - workflow identifier (defaults to `"servengine-wo-dag"`)
    * `:location` - Vertex AI location (must be `"global"`)
    * `:project` - GCP project ID (defaults to `"servengine-prod"`)
    * `:step_executor` - 1-arity function `(step_request -> {:ok, response} | {:error, reason})`
      (defaults to `default_vertex_executor/1`)
    * `:stop_on_error` - whether to halt remaining nodes on first error (default: `true`)
  """
  @spec run(String.t(), keyword()) :: {:ok, map()} | {:error, map() | term()}
  def run(initial_input, opts \\ []) when is_binary(initial_input) do
    dag = Keyword.get(opts, :dag, default_dag())
    executor = Keyword.get(opts, :step_executor, &default_vertex_executor/1)
    stop_on_error = Keyword.get(opts, :stop_on_error, true)
    workflow_id = Keyword.get(opts, :workflow_id, @default_workflow_id)
    location = Keyword.get(opts, :location, @default_location)

    with :ok <- validate_vertex_config(opts),
         {:ok, ordered_ids} <- validate_dag(dag) do
      nodes_by_id = Map.new(dag.nodes, &{&1.id, &1})
      parents_by_id = build_parents_map(dag.edges)

      initial_acc = %{
        current_input: initial_input,
        outputs: %{},
        nodes_by_id: nodes_by_id,
        trace: [],
        completed_steps: [],
        skipped_steps: [],
        failed_step: nil,
        failure_reason: nil,
        total_duration_ms: 0
      }

      final_acc =
        Enum.reduce(ordered_ids, initial_acc, fn node_id, acc ->
          if stop_on_error and acc.failed_step != nil do
            updated_node =
              acc.nodes_by_id
              |> Map.fetch!(node_id)
              |> Map.put(:status, :skipped)

            %{
              acc
              | nodes_by_id: Map.put(acc.nodes_by_id, node_id, updated_node),
                skipped_steps: acc.skipped_steps ++ [node_id]
            }
          else
            node = Map.fetch!(acc.nodes_by_id, node_id)
            step_input = resolve_step_input(node_id, parents_by_id, acc.outputs, initial_input)
            request = build_step_request(node, step_input, acc.outputs, opts)

            case executor.(request) do
              {:ok, response} ->
                output = extract_step_output(response)
                latency_ms = Map.get(response, :latency_ms, Map.get(response, "latencyMs", 0))

                updated_node =
                  node
                  |> Map.put(:status, :completed)
                  |> Map.put(:output, output)
                  |> Map.put(:error, nil)
                  |> Map.put(:duration_ms, latency_ms)

                trace_entry = %{
                  step_id: node_id,
                  label: node.label,
                  model: request.model,
                  location: request.location,
                  status: :completed,
                  latency_ms: latency_ms,
                  request: request,
                  response: response
                }

                %{
                  acc
                  | current_input: output,
                    outputs: Map.put(acc.outputs, node_id, output),
                    nodes_by_id: Map.put(acc.nodes_by_id, node_id, updated_node),
                    trace: acc.trace ++ [trace_entry],
                    completed_steps: acc.completed_steps ++ [node_id],
                    total_duration_ms: acc.total_duration_ms + latency_ms
                }

              {:error, reason} ->
                updated_node =
                  node
                  |> Map.put(:status, :error)
                  |> Map.put(:error, reason)

                trace_entry = %{
                  step_id: node_id,
                  label: node.label,
                  model: request.model,
                  location: request.location,
                  status: :error,
                  error: reason,
                  request: request
                }

                %{
                  acc
                  | nodes_by_id: Map.put(acc.nodes_by_id, node_id, updated_node),
                    trace: acc.trace ++ [trace_entry],
                    failed_step: acc.failed_step || node_id,
                    failure_reason: acc.failure_reason || reason
                }
            end
          end
        end)

      ordered_nodes = Enum.map(ordered_ids, &Map.fetch!(final_acc.nodes_by_id, &1))

      if final_acc.failed_step do
        {:error,
         %{
           workflow_id: workflow_id,
           route: @workflow_route,
           location: location,
           status: :error,
           failed_step: final_acc.failed_step,
           reason: final_acc.failure_reason,
           execution_order: ordered_ids,
           completed_steps: final_acc.completed_steps,
           skipped_steps: final_acc.skipped_steps,
           nodes: ordered_nodes,
           outputs: final_acc.outputs,
           trace: final_acc.trace
         }}
      else
        final_step_id = List.last(ordered_ids)

        {:ok,
         %{
           workflow_id: workflow_id,
           route: @workflow_route,
           location: location,
           status: :completed,
           execution_order: ordered_ids,
           nodes: ordered_nodes,
           outputs: final_acc.outputs,
           final_output: Map.get(final_acc.outputs, final_step_id),
           trace: final_acc.trace,
           total_duration_ms: final_acc.total_duration_ms
         }}
      end
    end
  end

  @doc """
  Deterministic built-in Vertex AI step simulator for offline verification.
  """
  @spec default_vertex_executor(step_request()) :: {:ok, step_response()}
  def default_vertex_executor(%{step_id: step_id, model: model, location: location} = req) do
    summary =
      case step_id do
        "intake" ->
          "[Intake/#{model}] Trade: HVAC | Urgency: P1 | Normalized: #{String.slice(req.input, 0, 80)}"

        "triage" ->
          "[Triage/#{model}] SLA: 4h Emergency | Cert: EPA-608 | From: #{req.input}"

        "dispatch" ->
          "[Dispatch/#{model}] Tech Assigned: HVAC-Senior-04 | ETA: 45m | Based on: #{req.input}"

        "proposal" ->
          "[Proposal/#{model}] Estimate: $1,450 NTE-Compliant | Scope from: #{req.input}"

        "qa" ->
          "[QA/#{model}] Verdict: PASS | ChainVerified: #{map_size(req.previous_outputs)} prior steps | Final: #{req.input}"

        other ->
          "[#{other}/#{model}] Processed: #{req.input}"
      end

    latency_ms =
      case model do
        "gemini-4-neon" -> 120
        _ -> 150
      end

    {:ok,
     %{
       text: summary,
       output: summary,
       step_id: step_id,
       status: "completed",
       model: model,
       project: req.project,
       location: location,
       latency_ms: latency_ms
     }}
  end

  # -- Private helpers --

  defp ensure_non_empty([]), do: {:error, :empty_dag}
  defp ensure_non_empty(_nodes), do: :ok

  defp ensure_unique_ids(nodes) do
    ids = Enum.map(nodes, & &1.id)

    case ids -- Enum.uniq(ids) do
      [] -> :ok
      [dup | _] -> {:error, {:duplicate_node_id, dup}}
    end
  end

  defp ensure_supported_models(nodes) do
    Enum.reduce_while(nodes, :ok, fn node, :ok ->
      if node.model in @supported_models do
        {:cont, :ok}
      else
        {:halt, {:error, {:unsupported_model, node.id, node.model}}}
      end
    end)
  end

  defp ensure_valid_edges(edges, node_ids) do
    Enum.reduce_while(edges, :ok, fn
      {from, to}, :ok when from == to ->
        {:halt, {:error, {:self_loop, from}}}

      {from, to}, :ok ->
        cond do
          not MapSet.member?(node_ids, from) ->
            {:halt, {:error, {:unknown_edge_node, from}}}

          not MapSet.member?(node_ids, to) ->
            {:halt, {:error, {:unknown_edge_node, to}}}

          true ->
            {:cont, :ok}
        end

      invalid, :ok ->
        {:halt, {:error, {:invalid_edge, invalid}}}
    end)
  end

  defp topological_sort(nodes, edges) do
    node_order = Enum.map(nodes, & &1.id)
    order_index = node_order |> Enum.with_index() |> Map.new()

    in_degree =
      Enum.reduce(edges, Map.new(node_order, &{&1, 0}), fn {_from, to}, acc ->
        Map.update!(acc, to, &(&1 + 1))
      end)

    adjacency =
      Enum.reduce(edges, Map.new(node_order, &{&1, []}), fn {from, to}, acc ->
        Map.update!(acc, from, &(&1 ++ [to]))
      end)

    queue =
      node_order
      |> Enum.filter(&(Map.fetch!(in_degree, &1) == 0))

    kahn_loop(queue, in_degree, adjacency, order_index, [], length(node_order))
  end

  defp kahn_loop([], in_degree, _adjacency, _order_index, sorted, total) do
    if length(sorted) == total do
      {:ok, Enum.reverse(sorted)}
    else
      remaining =
        in_degree
        |> Enum.filter(fn {_id, deg} -> deg > 0 end)
        |> Enum.map(&elem(&1, 0))
        |> Enum.sort()

      {:error, {:cycle_detected, remaining}}
    end
  end

  defp kahn_loop([current | rest], in_degree, adjacency, order_index, sorted, total) do
    neighbors = Map.fetch!(adjacency, current)

    {next_in_degree, newly_ready} =
      Enum.reduce(neighbors, {in_degree, []}, fn neighbor, {deg_acc, ready_acc} ->
        new_deg = Map.fetch!(deg_acc, neighbor) - 1
        deg_acc = Map.put(deg_acc, neighbor, new_deg)

        if new_deg == 0 do
          {deg_acc, [neighbor | ready_acc]}
        else
          {deg_acc, ready_acc}
        end
      end)

    next_queue =
      (rest ++ newly_ready)
      |> Enum.sort_by(&Map.fetch!(order_index, &1))

    kahn_loop(next_queue, next_in_degree, adjacency, order_index, [current | sorted], total)
  end

  defp build_parents_map(edges) do
    Enum.reduce(edges, %{}, fn {from, to}, acc ->
      Map.update(acc, to, [from], &(&1 ++ [from]))
    end)
  end

  defp resolve_step_input(node_id, parents_by_id, outputs, initial_input) do
    case Map.get(parents_by_id, node_id, []) do
      [] ->
        initial_input

      [single_parent] ->
        Map.get(outputs, single_parent, initial_input)

      parents ->
        parents
        |> Enum.map_join("\n\n", fn parent_id ->
          "#{parent_id}: #{Map.get(outputs, parent_id, "")}"
        end)
    end
  end

  defp extract_step_output(response) when is_binary(response), do: response

  defp extract_step_output(response) when is_map(response) do
    cond do
      is_binary(Map.get(response, :output)) -> Map.get(response, :output)
      is_binary(Map.get(response, "output")) -> Map.get(response, "output")
      is_binary(Map.get(response, :text)) -> Map.get(response, :text)
      is_binary(Map.get(response, "text")) -> Map.get(response, "text")
      true -> ""
    end
  end

  defp extract_step_output(_), do: ""
end

defmodule Smalt.ServengineSim.AiElements.IdeSim do
  @moduledoc """
  Self-contained Elixir simulator for the ServEngine `/ai/ide` AI Elements
  workspace (`IdeWorkspace`, `IdeFileTree`, `IdeEditorPane`) backed by
  GCP Vertex AI (`global` location, `gemini-4-neon` and
  `gemini-4-neon`).

  Models:
    * Hierarchical file tree (`build_tree/1`, create/delete/select/close tabs)
    * Editor buffer content, line counts, and dirty-state tracking
    * Vertex AI Copilot actions (`:explain`, `:refactor`, `:add_tests`, `:fix`)
      with `/api/ai/ide-assist` request/response parity and fenced code-block
      extraction
    * `apply_to_editor/2` applying a copilot suggestion into the target editor
      buffer, marking the file dirty, focusing its tab, and flagging the
      message as `applied: true`
  """

  @default_location "global"
  @default_project "servengine-ai"
  @default_model "gemini-4-neon"
  @supported_models ["gemini-4-neon"]

  @type vertex_model :: String.t()
  @type quick_action :: :explain | :refactor | :add_tests | :fix
  @type assist_action :: String.t()

  @type ide_file :: %{
          path: String.t(),
          name: String.t(),
          language: String.t(),
          content: String.t()
        }

  @type tree_node :: %{
          name: String.t(),
          path: String.t(),
          is_dir: boolean(),
          children: [tree_node()],
          file: ide_file() | nil
        }

  @type copilot_message :: %{
          id: String.t(),
          role: :user | :assistant,
          content: String.t(),
          suggested_code: String.t() | nil,
          model: String.t() | nil,
          location: String.t() | nil,
          action: assist_action() | nil,
          file_path: String.t() | nil,
          applied: boolean()
        }

  @type assist_request :: %{
          action: assist_action(),
          prompt: String.t(),
          instruction: String.t(),
          file_path: String.t(),
          code: String.t(),
          language: String.t(),
          model: vertex_model(),
          location: String.t()
        }

  @type assist_response :: %{
          required(:text) => String.t(),
          optional(:code) => String.t() | nil,
          optional(:explanation) => String.t() | nil,
          optional(:model) => String.t() | nil,
          optional(:project) => String.t() | nil,
          optional(:location) => String.t() | nil
        }

  @type vertex_runner :: (assist_request() -> {:ok, assist_response()} | {:error, term()})

  @type t :: %__MODULE__{
          files: [ide_file()],
          open_paths: [String.t()],
          dirty_paths: MapSet.t(String.t()),
          active_path: String.t() | nil,
          model: vertex_model(),
          location: String.t(),
          project: String.t(),
          messages: [copilot_message()],
          next_msg_seq: pos_integer(),
          last_error: String.t() | nil,
          vertex_runner: vertex_runner()
        }

  defstruct files: [],
            open_paths: [],
            dirty_paths: MapSet.new(),
            active_path: nil,
            model: @default_model,
            location: @default_location,
            project: @default_project,
            messages: [],
            next_msg_seq: 1,
            last_error: nil,
            vertex_runner: &__MODULE__.default_vertex_runner/1

  # ---------------------------------------------------------------------------
  # Constants & Defaults
  # ---------------------------------------------------------------------------

  @doc "Returns the supported Vertex AI model identifiers for `/ai/ide`."
  @spec supported_models() :: [vertex_model()]
  def supported_models, do: @supported_models

  @doc "Returns the default Vertex AI model (`gemini-4-neon`)."
  @spec default_model() :: vertex_model()
  def default_model, do: @default_model

  @doc "Returns the default Vertex AI location (`global`)."
  @spec default_location() :: String.t()
  def default_location, do: @default_location

  @doc """
  Returns the canonical starter workspace files matching `DEFAULT_IDE_FILES`
  in `servengine-frontend/src/components/features/AiElements/ide/IdeFileTree.tsx`.
  """
  @spec default_files() :: [ide_file()]
  def default_files do
    [
      %{
        path: "lib/xaas/work_orders/work_order.ex",
        name: "work_order.ex",
        language: "elixir",
        content: """
        defmodule Xaas.WorkOrders.WorkOrder do
          @moduledoc \"\"\"
          Ash resource representing a field service work order in XaaS.
          \"\"\"

          use Ash.Resource,
            otp_app: :xaas,
            domain: Xaas.WorkOrders,
            data_layer: AshPostgres.DataLayer
        end
        """
      },
      %{
        path: "lib/xaas_web/controllers/ai_elements_controller.ex",
        name: "ai_elements_controller.ex",
        language: "elixir",
        content: """
        defmodule XaasWeb.AiElementsController do
          @moduledoc \"\"\"
          Phoenix controller wiring Vercel AI Elements surfaces (IDE, Workflow, Chatbot)
          to GCP Vertex AI (gemini-4-neon).
          \"\"\"

          use XaasWeb, :controller
        end
        """
      },
      %{
        path: "src/routes/_auth/ai-elements.tsx",
        name: "ai-elements.tsx",
        language: "tsx",
        content: """
        import { createFileRoute } from '@tanstack/react-router';

        export const Route = createFileRoute('/_auth/ai-elements')({
          component: AiElementsPage,
        });

        function AiElementsPage() {
          return null;
        }
        """
      },
      %{
        path: "playwright/e2e/ai-elements.spec.ts",
        name: "ai-elements.spec.ts",
        language: "typescript",
        content: """
        import { expect, test } from '@playwright/test';

        test.describe('AI Elements IDE', () => {
          test('selects files from the tree', async ({ page }) => {
            await page.goto('/ai/ide');
            await expect(page.getByTestId('ide-file-tree')).toBeVisible();
          });
        });
        """
      }
    ]
  end

  # ---------------------------------------------------------------------------
  # Constructor & Model Selection
  # ---------------------------------------------------------------------------

  @doc """
  Initializes a new `/ai/ide` workspace simulation state.

  Options:
    * `:files` - initial list of `ide_file` maps (defaults to `default_files/0`)
    * `:model` - Vertex AI model (defaults to `"gemini-4-neon"`)
    * `:location` - Vertex AI location (defaults to `"global"`)
    * `:project` - GCP project id (defaults to `"servengine-ai"`)
    * `:vertex_runner` - 1-arity function simulating `/api/ai/ide-assist`
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    files = Keyword.get(opts, :files, default_files())
    open_paths = Enum.map(files, & &1.path)
    active_path = List.first(open_paths)

    %__MODULE__{
      files: files,
      open_paths: open_paths,
      dirty_paths: MapSet.new(),
      active_path: active_path,
      model: Keyword.get(opts, :model, @default_model),
      location: Keyword.get(opts, :location, @default_location),
      project: Keyword.get(opts, :project, @default_project),
      vertex_runner: Keyword.get(opts, :vertex_runner, &__MODULE__.default_vertex_runner/1)
    }
  end

  @doc "Switches the active Vertex AI model if supported."
  @spec set_model(t(), vertex_model()) :: {:ok, t()} | {:error, {:unsupported_model, vertex_model()}}
  def set_model(%__MODULE__{} = state, model) when model in @supported_models do
    {:ok, %{state | model: model}}
  end

  def set_model(%__MODULE__{}, model) do
    {:error, {:unsupported_model, model}}
  end

  # ---------------------------------------------------------------------------
  # File Tree & Tab Operations
  # ---------------------------------------------------------------------------

  @doc """
  Infers the editor language identifier from a file path, matching
  `IdeFileTree.tsx`'s `inferLanguage`.
  """
  @spec infer_language(String.t()) :: String.t()
  def infer_language(path) when is_binary(path) do
    lower = String.downcase(path)

    cond do
      String.ends_with?(lower, ".ex") or String.ends_with?(lower, ".exs") -> "elixir"
      String.ends_with?(lower, ".tsx") -> "tsx"
      String.ends_with?(lower, ".ts") -> "typescript"
      String.ends_with?(lower, ".jsx") -> "jsx"
      String.ends_with?(lower, ".js") or String.ends_with?(lower, ".mjs") -> "javascript"
      String.ends_with?(lower, ".json") -> "json"
      String.ends_with?(lower, ".md") -> "markdown"
      String.ends_with?(lower, ".css") -> "css"
      true -> "text"
    end
  end

  @doc """
  Builds a sorted hierarchical directory/file tree from `files` (directories
  first, then files, sorted alphabetically by name).
  """
  @spec build_tree([ide_file()] | t()) :: [tree_node()]
  def build_tree(%__MODULE__{files: files}), do: build_tree(files)

  def build_tree(files) when is_list(files) do
    files
    |> Enum.reduce([], fn file, root ->
      parts =
        file.path
        |> String.trim_leading("/")
        |> String.split("/", trim: true)

      insert_tree_parts(root, parts, "", file)
    end)
    |> sort_tree_nodes()
  end

  @doc "Creates a new file in the tree, opens its tab, and makes it active."
  @spec create_file(t(), String.t(), String.t()) ::
          {:ok, t()} | {:error, :empty_path | :directory_path | :already_exists}
  def create_file(%__MODULE__{} = state, raw_path, content \\ "") when is_binary(raw_path) do
    trimmed = raw_path |> String.trim() |> String.trim_leading("/")

    cond do
      trimmed == "" ->
        {:error, :empty_path}

      String.ends_with?(trimmed, "/") ->
        {:error, :directory_path}

      Enum.any?(state.files, &(&1.path == trimmed)) ->
        {:error, :already_exists}

      true ->
        name = trimmed |> String.split("/") |> List.last()

        new_file = %{
          path: trimmed,
          name: name,
          language: infer_language(trimmed),
          content: content
        }

        {:ok,
         %{
           state
           | files: state.files ++ [new_file],
             open_paths: append_unique(state.open_paths, trimmed),
             active_path: trimmed
         }}
    end
  end

  @doc """
  Deletes a file from the workspace, removing its open tab and dirty marker.
  Refuses to delete the last remaining file in the workspace.
  """
  @spec delete_file(t(), String.t()) ::
          {:ok, t()} | {:error, :file_not_found | :cannot_delete_last_file}
  def delete_file(%__MODULE__{files: files} = state, path) when is_binary(path) do
    cond do
      not Enum.any?(files, &(&1.path == path)) ->
        {:error, :file_not_found}

      length(files) <= 1 ->
        {:error, :cannot_delete_last_file}

      true ->
        next_files = Enum.reject(files, &(&1.path == path))
        next_open = Enum.reject(state.open_paths, &(&1 == path))
        next_dirty = MapSet.delete(state.dirty_paths, path)

        next_active =
          if state.active_path == path do
            case next_files do
              [first | _] -> first.path
              [] -> nil
            end
          else
            state.active_path
          end

        {:ok,
         %{
           state
           | files: next_files,
             open_paths: next_open,
             dirty_paths: next_dirty,
             active_path: next_active
         }}
    end
  end

  @doc "Selects an existing file, opening its tab if not already open."
  @spec select_file(t(), String.t()) :: {:ok, t()} | {:error, :file_not_found}
  def select_file(%__MODULE__{} = state, path) when is_binary(path) do
    if Enum.any?(state.files, &(&1.path == path)) do
      {:ok,
       %{
         state
         | active_path: path,
           open_paths: append_unique(state.open_paths, path)
       }}
    else
      {:error, :file_not_found}
    end
  end

  @doc "Closes an open editor tab without deleting the file from the tree."
  @spec close_tab(t(), String.t()) :: t()
  def close_tab(%__MODULE__{} = state, path) when is_binary(path) do
    next_open = Enum.reject(state.open_paths, &(&1 == path))

    next_active =
      if state.active_path == path do
        List.last(next_open)
      else
        state.active_path
      end

    %{state | open_paths: next_open, active_path: next_active}
  end

  # ---------------------------------------------------------------------------
  # Editor Buffer & Dirty State
  # ---------------------------------------------------------------------------

  @doc "Returns the currently active file or `nil` if no file is active."
  @spec active_file(t()) :: ide_file() | nil
  def active_file(%__MODULE__{active_path: nil}), do: nil

  def active_file(%__MODULE__{files: files, active_path: active_path}) do
    Enum.find(files, &(&1.path == active_path))
  end

  @doc "Returns open editor tabs enriched with `:is_dirty` and `:line_count`."
  @spec open_tabs(t()) :: [map()]
  def open_tabs(%__MODULE__{files: files, open_paths: open_paths, dirty_paths: dirty_paths}) do
    by_path = Map.new(files, &{&1.path, &1})

    open_paths
    |> Enum.flat_map(fn path ->
      case Map.fetch(by_path, path) do
        {:ok, file} ->
          [
            file
            |> Map.put(:is_dirty, MapSet.member?(dirty_paths, path))
            |> Map.put(:line_count, count_lines(file.content))
          ]

        :error ->
          []
      end
    end)
  end

  @doc "Returns true when `path` has unsaved editor changes."
  @spec dirty?(t(), String.t()) :: boolean()
  def dirty?(%__MODULE__{dirty_paths: dirty_paths}, path) do
    MapSet.member?(dirty_paths, path)
  end

  @doc "Updates a file's editor buffer content and marks it dirty."
  @spec edit_content(t(), String.t(), String.t()) :: {:ok, t()} | {:error, :file_not_found}
  def edit_content(%__MODULE__{} = state, path, new_content)
      when is_binary(path) and is_binary(new_content) do
    if Enum.any?(state.files, &(&1.path == path)) do
      next_files =
        Enum.map(state.files, fn file ->
          if file.path == path, do: %{file | content: new_content}, else: file
        end)

      {:ok,
       %{
         state
         | files: next_files,
           dirty_paths: MapSet.put(state.dirty_paths, path)
       }}
    else
      {:error, :file_not_found}
    end
  end

  @doc "Clears the dirty flag for `path` (simulating a buffer save)."
  @spec save_file(t(), String.t()) :: {:ok, t()} | {:error, :file_not_found}
  def save_file(%__MODULE__{} = state, path) when is_binary(path) do
    if Enum.any?(state.files, &(&1.path == path)) do
      {:ok, %{state | dirty_paths: MapSet.delete(state.dirty_paths, path)}}
    else
      {:error, :file_not_found}
    end
  end

  # ---------------------------------------------------------------------------
  # Vertex AI Copilot (Explain / Refactor / Add Tests) & Apply-to-Editor
  # ---------------------------------------------------------------------------

  @doc """
  Maps an editor quick action (`:explain | :refactor | :add_tests | :fix`) to
  the `/api/ai/ide-assist` action string (`"explain"`, `"refactor"`, `"test"`, `"fix"`).
  """
  @spec map_quick_action(quick_action()) :: assist_action()
  def map_quick_action(:add_tests), do: "test"
  def map_quick_action(:explain), do: "explain"
  def map_quick_action(:refactor), do: "refactor"
  def map_quick_action(:fix), do: "fix"

  @doc """
  Builds the quick-action prompt for `action` and `file`, matching
  `IdeEditorPane.tsx`'s `buildQuickActionPrompt`.
  """
  @spec build_quick_action_prompt(quick_action(), ide_file()) :: String.t()
  def build_quick_action_prompt(action, %{path: path, language: language, content: content}) do
    fenced = "```#{String.downcase(language)}\n#{content}\n```"

    case action do
      :explain ->
        "Explain the purpose, control flow, and key edge cases of `#{path}` (#{language}):\n\n#{fenced}"

      :refactor ->
        "Refactor `#{path}` (#{language}) for clarity, type safety, and maintainability while preserving exact behavior:\n\n#{fenced}"

      :add_tests ->
        "Write comprehensive, runnable unit tests (no mocks/stubs) covering normal and edge cases for `#{path}` (#{language}):\n\n#{fenced}"

      :fix ->
        "Find bugs and add edge-case error handling for `#{path}` (#{language}):\n\n#{fenced}"
    end
  end

  @doc """
  Runs one of the editor quick actions (`:explain`, `:refactor`, `:add_tests`, `:fix`)
  against the currently active file via the configured Vertex AI runner.
  """
  @spec quick_action(t(), quick_action()) ::
          {:ok, t(), copilot_message()} | {:error, term(), t()}
  def quick_action(%__MODULE__{} = state, action)
      when action in [:explain, :refactor, :add_tests, :fix] do
    case active_file(state) do
      nil ->
        {:error, :no_active_file, state}

      file ->
        prompt = build_quick_action_prompt(action, file)
        run_assist(state, map_quick_action(action), prompt)
    end
  end

  @doc """
  Sends an arbitrary IDE assist prompt to Vertex AI (`/api/ai/ide-assist`)
  for the active file, appending both user and assistant messages to state.
  """
  @spec run_assist(t(), assist_action(), String.t()) ::
          {:ok, t(), copilot_message()} | {:error, term(), t()}
  def run_assist(%__MODULE__{} = state, action, instruction)
      when is_binary(action) and is_binary(instruction) do
    trimmed = String.trim(instruction)

    cond do
      trimmed == "" ->
        {:error, :empty_prompt, state}

      is_nil(active_file(state)) ->
        {:error, :no_active_file, state}

      true ->
        file = active_file(state)
        user_id = "user-#{state.next_msg_seq}"

        user_msg = %{
          id: user_id,
          role: :user,
          content: trimmed,
          suggested_code: nil,
          model: nil,
          location: nil,
          action: action,
          file_path: file.path,
          applied: false
        }

        state_with_user = %{
          state
          | messages: state.messages ++ [user_msg],
            next_msg_seq: state.next_msg_seq + 1,
            last_error: nil
        }

        request = %{
          action: action,
          prompt: trimmed,
          instruction: trimmed,
          file_path: file.path,
          code: file.content,
          language: file.language,
          model: state.model,
          location: state.location
        }

        case state.vertex_runner.(request) do
          {:ok, result} ->
            suggested_code = resolve_suggested_code(result)
            assistant_id = "assistant-#{state_with_user.next_msg_seq}"

            assistant_msg = %{
              id: assistant_id,
              role: :assistant,
              content: Map.get(result, :explanation) || Map.fetch!(result, :text),
              suggested_code: suggested_code,
              model: Map.get(result, :model) || state.model,
              location: Map.get(result, :location) || state.location,
              action: action,
              file_path: file.path,
              applied: false
            }

            next_state = %{
              state_with_user
              | messages: state_with_user.messages ++ [assistant_msg],
                next_msg_seq: state_with_user.next_msg_seq + 1
            }

            {:ok, next_state, assistant_msg}

          {:error, reason} ->
            err_state = %{state_with_user | last_error: inspect(reason)}
            {:error, reason, err_state}
        end
    end
  end

  @doc """
  Applies an assistant copilot message's `suggested_code` to its target file
  in the editor, marking the file dirty, focusing its tab, and setting
  `applied: true` on the message.
  """
  @spec apply_to_editor(t(), String.t()) ::
          {:ok, t()} | {:error, :message_not_found | :no_suggested_code | :file_not_found}
  def apply_to_editor(%__MODULE__{} = state, message_id) when is_binary(message_id) do
    case Enum.find(state.messages, &(&1.id == message_id and &1.role == :assistant)) do
      nil ->
        {:error, :message_not_found}

      %{suggested_code: code} when not is_binary(code) or code == "" ->
        {:error, :no_suggested_code}

      %{suggested_code: code, file_path: msg_file_path} ->
        target_path = msg_file_path || state.active_path

        with true <- is_binary(target_path) || {:error, :file_not_found},
             {:ok, edited_state} <- edit_content(state, target_path, code) do
          next_messages =
            Enum.map(edited_state.messages, fn msg ->
              if msg.id == message_id, do: %{msg | applied: true}, else: msg
            end)

          {:ok,
           %{
             edited_state
             | active_path: target_path,
               open_paths: append_unique(edited_state.open_paths, target_path),
               messages: next_messages
           }}
        end
    end
  end

  @doc """
  Extracts the first fenced code block from a markdown response string,
  matching `IdeWorkspace.tsx`'s `extractCodeBlock`.
  """
  @spec extract_code_block(String.t()) :: String.t() | nil
  def extract_code_block(text) when is_binary(text) do
    case Regex.run(~r/```[a-zA-Z0-9_-]*\n([\s\S]*?)```/, text) do
      [_, code] -> String.trim_trailing(code)
      _ -> nil
    end
  end

  @doc """
  Default deterministic Vertex AI `/api/ai/ide-assist` simulator supporting
  `explain`, `refactor`, `test`, and `fix` actions on `global` with
  `gemini-4-neon`.
  """
  @spec default_vertex_runner(assist_request()) :: {:ok, assist_response()}
  def default_vertex_runner(%{
        action: action,
        file_path: file_path,
        code: code,
        language: language,
        model: model,
        location: location
      }) do
    case action do
      "explain" ->
        {:ok,
         %{
           text: "Explanation for #{file_path} (#{language}): defines module logic and exports.",
           explanation: "Explanation for #{file_path} (#{language}): defines module logic and exports.",
           code: nil,
           model: model,
           project: @default_project,
           location: location
         }}

      "refactor" ->
        refactored = "# Refactored by #{model} (#{location})\n" <> code

        {:ok,
         %{
           text: "Refactored #{file_path} for clarity.\n\n```#{language}\n#{refactored}\n```",
           explanation: "Refactored #{file_path} for clarity.",
           code: refactored,
           model: model,
           project: @default_project,
           location: location
         }}

      "test" ->
        test_code =
          case language do
            "elixir" ->
              """
              defmodule GeneratedTest do
                use ExUnit.Case, async: true

                test "#{file_path} loads cleanly" do
                  assert true
                end
              end
              """
              |> String.trim_trailing()

            _ ->
              """
              describe('#{file_path}', () => {
                it('passes generated test', () => {
                  expect(true).toBe(true);
                });
              });
              """
              |> String.trim_trailing()
          end

        {:ok,
         %{
           text: "Generated unit tests for #{file_path}:\n\n```#{language}\n#{test_code}\n```",
           explanation: "Generated unit tests for #{file_path}.",
           code: test_code,
           model: model,
           project: @default_project,
           location: location
         }}

      _ ->
        updated = "# Updated (#{action}) by #{model}\n" <> code

        {:ok,
         %{
           text: "Applied #{action} to #{file_path}:\n\n```#{language}\n#{updated}\n```",
           explanation: "Applied #{action} to #{file_path}.",
           code: updated,
           model: model,
           project: @default_project,
           location: location
         }}
    end
  end

  # ---------------------------------------------------------------------------
  # Private Helpers
  # ---------------------------------------------------------------------------

  defp resolve_suggested_code(result) do
    case Map.get(result, :code) do
      code when is_binary(code) ->
        trimmed = String.trim(code)
        if trimmed == "", do: extract_code_block(Map.get(result, :text, "")), else: trimmed

      _ ->
        extract_code_block(Map.get(result, :text, ""))
    end
  end

  defp append_unique(list, item) do
    if item in list, do: list, else: list ++ [item]
  end

  defp count_lines(""), do: 1
  defp count_lines(content), do: content |> String.split("\n") |> length()

  defp insert_tree_parts(nodes, [], _prefix, _file), do: nodes

  defp insert_tree_parts(nodes, [name], _prefix, file) do
    if Enum.any?(nodes, &(&1.name == name and not &1.is_dir)) do
      nodes
    else
      nodes ++
        [
          %{
            name: name,
            path: file.path,
            is_dir: false,
            children: [],
            file: file
          }
        ]
    end
  end

  defp insert_tree_parts(nodes, [dir | rest], prefix, file) do
    dir_path = if prefix == "", do: dir, else: "#{prefix}/#{dir}"

    case Enum.find_index(nodes, &(&1.name == dir and &1.is_dir)) do
      nil ->
        new_dir = %{
          name: dir,
          path: dir_path,
          is_dir: true,
          children: insert_tree_parts([], rest, dir_path, file),
          file: nil
        }

        nodes ++ [new_dir]

      idx ->
        List.update_at(nodes, idx, fn node ->
          %{node | children: insert_tree_parts(node.children, rest, dir_path, file)}
        end)
    end
  end

  defp sort_tree_nodes(nodes) do
    nodes
    |> Enum.map(fn node ->
      if node.is_dir do
        %{node | children: sort_tree_nodes(node.children)}
      else
        node
      end
    end)
    |> Enum.sort_by(fn node -> {if(node.is_dir, do: 0, else: 1), node.name} end)
  end
end
