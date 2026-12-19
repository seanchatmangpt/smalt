defmodule Smalt.Boot.Reactor.ResolvePlanes do
  @moduledoc """
  Boot step: maps the `:planes` config value to the plane supervisor modules.

  `:all` yields the four plane supervisors in boot order
  (Data -> Control -> Integration -> Identity); a list maps each known plane
  name, with `:aoq` mounting on the Data supervisor (single lawful start site)
  and unknown names contributing nothing (name validation is `Smalt.Planes`'
  job, not boot's). Any other value is a typed error.
  The empty selection refuses typed too (zero-plane boot is a headless emulator, not a success).

  Pure: nothing is started, so there is nothing to undo.

  ## Examples

      iex> Smalt.Boot.Reactor.ResolvePlanes.resolve([:data, :aoq, :nope])
      {:ok, [Smalt.Plane.DataSupervisor]}

      iex> Smalt.Boot.Reactor.ResolvePlanes.resolve(:bogus)
      {:error, {:invalid_planes, :bogus}}

      iex> Smalt.Boot.Reactor.ResolvePlanes.resolve([])
      {:error, {:invalid_planes, []}}
  """
  use Reactor.Step

  @all [
    Smalt.Plane.DataSupervisor,
    Smalt.Plane.ControlSupervisor,
    Smalt.Plane.IntegrationSupervisor,
    Smalt.Plane.IdentitySupervisor
  ]

  @impl true
  def run(%{planes: planes}, _context, _options), do: resolve(planes)

  @doc "Resolves a `:planes` config value to supervisor modules."
  @spec resolve(term()) :: {:ok, [module()]} | {:error, {:invalid_planes, term()}}
  def resolve(:all), do: {:ok, @all}

  def resolve([]), do: {:error, {:invalid_planes, []}}

  def resolve(planes) when is_list(planes) do
    resolved =
      planes
      |> Enum.flat_map(fn
        :data -> [Smalt.Plane.DataSupervisor]
        :control -> [Smalt.Plane.ControlSupervisor]
        :integration -> [Smalt.Plane.IntegrationSupervisor]
        :identity -> [Smalt.Plane.IdentitySupervisor]
        :aoq -> [Smalt.Plane.DataSupervisor]
        _ -> []
      end)
      |> Enum.uniq()

    if resolved == [] do
      {:error, {:invalid_planes, planes}}
    else
      {:ok, resolved}
    end
  end

  def resolve(other), do: {:error, {:invalid_planes, other}}

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok
end

defmodule Smalt.Boot.Reactor.BuildChildren do
  @moduledoc """
  Boot step: builds the two fixed-order halves of the top-level child list
  around the MCP tail slot: `{head, rest}` where the final list is
  `head ++ mcp_tail ++ rest` (the same order the pre-Reactor
  `Smalt.Application.start/2` used).

  Pure (child specs only, nothing started), so nothing to undo.
  """
  use Reactor.Step

  @impl true
  def run(%{planes: planes}, _context, _options) do
    plane_specs = Enum.map(planes, &Supervisor.child_spec(&1, shutdown: 10_000))

    head =
      plane_specs ++
        [
          Smalt.Erp.Ledger,
          Smalt.H06.AwsMl.State,
          Smalt.Planes.Router.twilio_store_child_spec(),
          Smalt.Apim,
          Smalt.Telemetry.RollingCounters,
          Smalt.Monitor.Metrics
        ] ++
        Smalt.Application.gcp_children() ++ Smalt.Application.aws_children()

    rest =
      Smalt.Application.virtual_hw_child() ++
        Smalt.Application.journal_sink_child() ++
        Smalt.Application.cluster_child() ++
        Smalt.Application.posh_child() ++
        Smalt.Application.quic_listener_child() ++
        Smalt.Application.tcp443_aoq1_child()

    {:ok, {head, rest}}
  end

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok
end

defmodule Smalt.Boot.Reactor.StartDeferred do
  @moduledoc """
  Boot step: decides the MCP slot. Default mode (`deferred?: false`) places
  the MCP Bandit listener directly in the child list; deferred mode places the
  `DeferredListeners` supervisor plus the `ListenerDeferral` trigger instead,
  which later runs `Smalt.Plane.DeferredReactor` on a 0 ms scheduler tick.

  Pure: it only selects child specs, so compensation and undo are no-ops.
  """
  use Reactor.Step

  @impl true
  def run(%{deferred?: true}, _context, _options) do
    {:ok,
     [
       Supervisor.child_spec({Smalt.Application.DeferredListeners, nil}, shutdown: 10_000),
       Supervisor.child_spec({Smalt.Application.ListenerDeferral, nil}, shutdown: 5_000)
     ]}
  end

  def run(%{deferred?: false}, _context, _options),
    do: {:ok, [Smalt.Application.mcp_bandit_child()]}

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok
end

defmodule Smalt.Boot.Reactor.Assemble do
  @moduledoc "Boot step: joins `head ++ mcp_tail ++ rest` into the final child list."
  use Reactor.Step

  @impl true
  def run(%{built: {head, rest}, tail: tail}, _context, _options),
    do: {:ok, head ++ tail ++ rest}

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok
end

defmodule Smalt.Boot.Reactor do
  @moduledoc """
  Reactor DAG that computes the `Smalt.Supervisor` child list
  (GAP-040: boot is Reactor-first).

      resolve_planes -> build_children -+
                                         +-> assemble (return)
      start_deferred -------------------+

  Behavior-preserving: `children/1` returns exactly the list the hand-rolled
  `Smalt.Application.start/2` built. Supervisors stay supervisors — this DAG
  only decides which child specs exist and in what order; the OTP supervisor
  still starts and restarts them. All steps are pure, so their `compensate/4`
  is a no-op `:ok`; the steps that actually start processes (and need real
  undo) live in `Smalt.Plane.DeferredReactor`.

  Plain Reactor only — no Ash, no Ash signals.
  """
  use Reactor

  input(:planes)
  input(:deferred?)

  step :resolve_planes, Smalt.Boot.Reactor.ResolvePlanes do
    argument(:planes, input(:planes))
  end

  step :build_children, Smalt.Boot.Reactor.BuildChildren do
    argument(:planes, result(:resolve_planes))
  end

  step :start_deferred, Smalt.Boot.Reactor.StartDeferred do
    argument(:deferred?, input(:deferred?))
  end

  step :assemble, Smalt.Boot.Reactor.Assemble do
    argument(:built, result(:build_children))
    argument(:tail, result(:start_deferred))
  end

  return(:assemble)

  @doc """
  Runs the DAG synchronously and returns the top-level child list. Raises on
  a Reactor error (a boot-config defect must refuse loudly, as before).
  """
  @spec children(%{optional(:planes) => term(), optional(:deferred?) => boolean()}) :: [
          Supervisor.child_spec() | module() | {module(), term()}
        ]
  def children(inputs \\ %{}) do
    inputs =
      Map.merge(
        %{
          planes: Application.get_env(:smalt, :planes, :all),
          deferred?: Smalt.Application.deferred_listeners?()
        },
        inputs
      )

    case Reactor.run(__MODULE__, inputs, %{}, async?: false) do
      {:ok, children} when is_list(children) -> children
      {:error, error} when is_exception(error) -> raise error
      {:error, error} -> raise "Smalt.Boot.Reactor failed: #{inspect(error)}"
      other -> raise "Smalt.Boot.Reactor halted unexpectedly: #{inspect(other)}"
    end
  end
end
