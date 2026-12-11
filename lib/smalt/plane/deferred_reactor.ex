defmodule Smalt.Plane.DeferredReactor.StartListener do
  @moduledoc """
  Reactor step: starts one deferred listener under its owning supervisor.

  The target is `{supervisor, start_fun}` where `start_fun/0` is the owner's
  `start_deferred_listener/0`. Result mapping:

    * `{:ok, :none}`  - the owner has nothing deferred: a no-op (undo no-op too)
    * `{:ok, pid}` / `{:ok, pid, _}` - started; remembered as `{supervisor, pid}`
    * `{:error, reason}` - step error (compensate, then earlier steps undo)

  `undo/4` stops and deletes the started child from its supervisor, so a later
  step's failure leaves no half-started deferred listeners behind.
  """
  use Reactor.Step

  @impl true
  def run(%{target: {supervisor, start_fun}}, _context, _options)
      when is_function(start_fun, 0) do
    case start_fun.() do
      {:ok, :none} -> {:ok, :none}
      {:ok, pid} when is_pid(pid) -> {:ok, {supervisor, pid}}
      {:ok, pid, _info} when is_pid(pid) -> {:ok, {supervisor, pid}}
      {:error, reason} -> {:error, reason}
      other -> {:error, {:unexpected_start_result, other}}
    end
  end

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok

  @impl true
  def undo(:none, _arguments, _context, _options), do: :ok

  def undo({supervisor, pid}, _arguments, _context, _options) do
    case child_id(supervisor, pid) do
      nil ->
        :ok

      id ->
        _ = Supervisor.terminate_child(supervisor, id)
        _ = Supervisor.delete_child(supervisor, id)
        :ok
    end
  end

  defp child_id(supervisor, pid) do
    supervisor
    |> Supervisor.which_children()
    |> Enum.find_value(fn
      {id, ^pid, _type, _modules} -> id
      _ -> nil
    end)
  end
end

defmodule Smalt.Plane.DeferredReactor do
  @moduledoc """
  Reactor DAG replacing the hand-rolled `ListenerDeferral` chain
  (GAP-040). Under `:deferred_listeners` the front-door planes are already
  serving; on a single 0 ms tick `Smalt.Application.ListenerDeferral` calls
  `start_all/1`, which starts every deferred listener under its owning
  supervisor in the original order:

      start_control -> start_integration -> start_mcp

  Each step depends on the previous step's result, so the order is a DAG
  edge. If any step errors, the already-started listeners are undone in
  reverse order (`Smalt.Plane.DeferredReactor.StartListener.undo/4`).
  `ControlSupervisor.start_deferred_listener/0` returning `{:ok, :none}` is a
  no-op step. Supervisors stay supervisors: this module starts children
  *through* them and never replaces them.

  Plain Reactor only — no Ash, no Ash signals.
  """
  use Reactor

  input(:control)
  input(:integration)
  input(:mcp)

  step :start_control, Smalt.Plane.DeferredReactor.StartListener do
    argument(:target, input(:control))
  end

  step :start_integration, Smalt.Plane.DeferredReactor.StartListener do
    argument(:target, input(:integration))
    argument(:prior, result(:start_control))
  end

  step :start_mcp, Smalt.Plane.DeferredReactor.StartListener do
    argument(:target, input(:mcp))
    argument(:prior, result(:start_integration))
  end

  return(:start_mcp)

  @typedoc "`{supervisor, start_deferred_listener_fun}`"
  @type target :: {Supervisor.supervisor(), (-> term())}

  @doc "The production targets, in the original start order."
  @spec default_targets() :: %{control: target(), integration: target(), mcp: target()}
  def default_targets do
    %{
      control:
        {Smalt.Plane.ControlSupervisor, &Smalt.Plane.ControlSupervisor.start_deferred_listener/0},
      integration:
        {Smalt.Plane.IntegrationSupervisor,
         &Smalt.Plane.IntegrationSupervisor.start_deferred_listener/0},
      mcp:
        {Smalt.Application.DeferredListeners,
         &Smalt.Application.DeferredListeners.start_deferred_listener/0}
    }
  end

  @doc """
  Starts every deferred listener, synchronously. Returns `{:ok, result}` or
  `{:error, reason}` (with earlier listeners already undone).
  """
  @spec start_all(%{control: target(), integration: target(), mcp: target()}) ::
          {:ok, term()} | {:error, term()}
  def start_all(targets \\ default_targets()) do
    inputs = Map.take(targets, [:control, :integration, :mcp])

    case Reactor.run(__MODULE__, inputs, %{}, async?: false) do
      {:ok, _} = ok -> ok
      {:error, _} = error -> error
      other -> {:error, {:unexpected_reactor_result, other}}
    end
  end
end
