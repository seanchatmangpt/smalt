defmodule Smalt.H09.State do
  @moduledoc "Single Agent holding H09 stateful planes: journals, AR/AP, filings."
  @doc "Supervised child spec (child of `Smalt.Plane.DataSupervisor`)."
  def child_spec(_opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [[]]}, restart: :permanent}
  end

  def start_link(_opts \\ []), do: Agent.start_link(fn -> fresh() end, name: __MODULE__)

  @doc "Plain whereis; restarts under the supervisor if stopped, raises if the plane is absent."
  def ensure_started do
    case Process.whereis(__MODULE__) do
      nil -> Smalt.Plane.DataSupervisor.ensure_child(__MODULE__)
      _ -> :ok
    end
  end

  def fresh, do: %{journal: %{}, arap: %{}, filings: %{}, version: 0}

  def reset do
    ensure_started()
    Agent.update(__MODULE__, fn _ -> fresh() end)
  end

  def get(fun) do
    ensure_started()
    Agent.get(__MODULE__, fun)
  end

  def update(fun) do
    ensure_started()
    Agent.get_and_update(__MODULE__, fun)
  end
end
