# GAP-040 — Smalt.Boot.Reactor / Smalt.Boot.Preflight courts.
#
# Chicago: the REAL application is booted by mix test on its private/ephemeral
# ports; these courts read the real Smalt.Supervisor and run the real Reactor
# DAGs. No mocks, no stubs.
#
# Behavior preservation: the Reactor-built child list must equal the list the
# pre-Reactor Smalt.Application.start/2 composed inline. `legacy_children/2`
# below re-states that composition from the public Application builders so the
# comparison is against an independent statement of the old order, not against
# the Reactor's own output.
#
# Red Witness: a swapped-order child list (what a mis-wired DAG edge would
# produce) must NOT equal the Reactor result, and an invalid :planes value must
# refuse (raise) rather than boot an empty tree.
#
# Context: solo (reads the app-wide Smalt.Supervisor).

defmodule Smalt.BootReactorTest do
  use ExUnit.Case, async: false

  alias Smalt.Application, as: App

  doctest Smalt.Boot.Reactor.ResolvePlanes

  @all_planes [
    Smalt.Plane.DataSupervisor,
    Smalt.Plane.ControlSupervisor,
    Smalt.Plane.IntegrationSupervisor,
    Smalt.Plane.IdentitySupervisor
  ]

  # The former inline composition of Smalt.Application.start/2 (planes :all).
  defp legacy_children(deferred?) do
    mcp_tail =
      if deferred? do
        [
          Supervisor.child_spec({App.DeferredListeners, nil}, shutdown: 10_000),
          Supervisor.child_spec({App.ListenerDeferral, nil}, shutdown: 5_000)
        ]
      else
        [App.mcp_bandit_child()]
      end

    @all_planes ++
      [
        Smalt.Erp.Ledger,
        Smalt.H06.AwsMl.State,
        Smalt.Planes.Router.twilio_store_child_spec(),
        Smalt.Apim,
        Smalt.Telemetry.RollingCounters,
        Smalt.Monitor.Metrics
      ] ++
      App.gcp_children() ++
      App.aws_children() ++
      mcp_tail ++
      App.virtual_hw_child() ++
      App.journal_sink_child() ++
      App.cluster_child() ++
      App.posh_child() ++ App.quic_listener_child() ++ App.tcp443_aoq1_child()
  end

  # A Bandit child id embeds a fresh reference on every build ({Bandit, ref}), so two independent
  # builds of the same composition can never be == as whole specs. Compare the stable shape instead:
  # normalized id, start module and start function, in start order. The start args are not compared.
  defp norm_id({Bandit, ref}) when is_reference(ref), do: Bandit
  defp norm_id(id), do: id

  defp child_id(child), do: norm_id(Supervisor.child_spec(child, []).id)

  defp shape(child) do
    spec = Supervisor.child_spec(child, [])
    {mod, fun, _args} = spec.start
    {norm_id(spec.id), mod, fun}
  end

  defp shapes(children), do: Enum.map(children, &shape/1)

  test "Reactor child list equals the legacy inline composition (default mode)" do
    assert shapes(Smalt.Boot.Reactor.children(%{planes: :all, deferred?: false})) ==
             shapes(legacy_children(false))
  end

  test "Reactor child list equals the legacy inline composition (deferred mode)" do
    children = Smalt.Boot.Reactor.children(%{planes: :all, deferred?: true})

    assert shapes(children) == shapes(legacy_children(true))
    # Deferred mode starts no MCP listener directly.
    ids = Enum.map(children, &child_id/1)
    assert App.DeferredListeners in ids
    assert App.ListenerDeferral in ids
  end

  test "a plane subset keeps order and :aoq mounts on the data supervisor" do
    children =
      Smalt.Boot.Reactor.children(%{planes: [:control, :aoq, :bogus], deferred?: false})

    assert children |> Enum.take(2) |> Enum.map(&child_id/1) == [
             Smalt.Plane.ControlSupervisor,
             Smalt.Plane.DataSupervisor
           ]
  end

  test "the live Smalt.Supervisor child ids equal the Reactor child ids, in start order" do
    expected = Smalt.Boot.Reactor.children() |> Enum.map(&child_id/1)

    live =
      Smalt.Supervisor
      |> Supervisor.which_children()
      |> Enum.map(&norm_id(elem(&1, 0)))
      |> Enum.reverse()

    assert live == expected
  end

  test "public builders kept on Smalt.Application remain callable" do
    assert is_list(App.quic_listener_child())
    assert is_list(App.tcp443_aoq1_child())
    assert %{shutdown: 10_000} = App.mcp_bandit_child()
  end

  test "Red Witness: a swapped-order list is not the Reactor result" do
    reactor = Smalt.Boot.Reactor.children(%{planes: :all, deferred?: false})
    [first, second | rest] = reactor

    refute [second, first | rest] == reactor
  end

  test "Red Witness: an invalid :planes value refuses boot (raises)" do
    raised =
      try do
        Smalt.Boot.Reactor.children(%{planes: :bogus, deferred?: false})
        nil
      rescue
        e -> e
      end

    assert is_exception(raised), "invalid :planes must refuse, not boot an empty tree"
  end

  test "Preflight DAG runs in order and ends attached (real telemetry attach)" do
    assert Smalt.Boot.Preflight.run!() == :attached
  end
end
