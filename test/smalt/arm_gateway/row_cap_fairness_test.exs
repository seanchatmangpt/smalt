defmodule Smalt.ArmGateway.RowCapFairnessTest do
  # async: false — mutates :smalt app env and shared ETS/Store tables.
  use ExUnit.Case, async: false

  alias Smalt.ArmGateway.{DiagnosticSettings, ProviderState, TagsLocks}
  alias Smalt.Store

  setup do
    prev = Application.fetch_env(:smalt, :arm_rows_max)
    Application.put_env(:smalt, :arm_rows_max, 3)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :arm_rows_max, v)
        :error -> Application.delete_env(:smalt, :arm_rows_max)
      end
    end)

    n = System.unique_integer([:positive])
    {:ok, a: "fair-a-#{n}", b: "fair-b-#{n}"}
  end

  test "provider registration cap is per subscription", %{a: a, b: b} do
    on_exit(fn ->
      for s <- [a, b], ns <- ~w(n1 n2 n3 n4), do: ProviderState.clear_registration(s, ns)
    end)

    for ns <- ~w(n1 n2 n3), do: assert(:ok = ProviderState.set_registration(a, ns, "Registered"))
    assert {:error, :row_cap_exceeded} = ProviderState.set_registration(a, "n4", "Registered")
    assert :ok = ProviderState.set_registration(a, "n1", "Unregistering")
    assert :ok = ProviderState.set_registration(b, "n1", "Registered")
  end

  test "diagnostic settings cap is per subscription", %{a: a, b: b} do
    sa = "/subscriptions/#{a}/resourceGroups/rg"
    sb = "/subscriptions/#{b}"
    body = %{"workspaceId" => "w"}
    on_exit(fn -> for n <- ~w(d1 d2 d3 d4), do: (DiagnosticSettings.delete(sa, n); DiagnosticSettings.delete(sb, n)) end)

    for n <- ~w(d1 d2 d3), do: assert({:ok, _} = DiagnosticSettings.put(sa, n, body))
    assert {:error, :row_cap_exceeded} = DiagnosticSettings.put(sa, "d4", body)
    assert {:ok, _} = DiagnosticSettings.put(sb, "d1", body)
  end

  test "tags PATCH over cap persists nothing; other subscription still admits", %{a: a, b: b} do
    rid = fn sub, i -> "/subscriptions/#{sub}/resourceGroups/rg/providers/Microsoft.Test/things/t#{i}" end
    ids = for {s, i} <- [{a, 1}, {a, 2}, {a, 3}, {a, 4}, {b, 1}], do: rid.(s, i)

    for id <- ids do
      Store.put(:smalt_resources, String.downcase(id), %{"id" => id, "tags" => nil})
    end

    on_exit(fn ->
      for id <- ids do
        ProviderState.drop_lifecycle(id)
        Store.delete(:smalt_resources, String.downcase(id))
      end
    end)

    body = %{"properties" => %{"tags" => %{"k" => "v"}}}

    for i <- 1..3, do: assert({:ok, _} = TagsLocks.put_resource_tags(rid.(a, i), body, :merge))
    assert :row_cap_exceeded = TagsLocks.put_resource_tags(rid.(a, 4), body, :merge)
    assert {:ok, rec} = TagsLocks.resource_record(rid.(a, 4))
    assert TagsLocks.normalize_tags(Map.get(rec, "tags")) == nil
    assert {:ok, _} = TagsLocks.put_resource_tags(rid.(b, 1), body, :merge)
  end
end
