defmodule Smalt.ArmGateway.RowCapsTest do
  # async: false — mutates :smalt app env and shared ETS tables.
  use ExUnit.Case, async: false

  alias Smalt.ArmGateway.{CostManagement, DiagnosticSettings, ProviderState}

  defp put_env(:arm_cost_events_max, value) do
    prev = Application.fetch_env(:smalt, :arm_cost_events_max)
    Application.put_env(:smalt, :arm_cost_events_max, value)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :arm_cost_events_max, v)
        :error -> Application.delete_env(:smalt, :arm_cost_events_max)
      end
    end)
  end

  defp put_env(:arm_rows_max, value) do
    prev = Application.fetch_env(:smalt, :arm_rows_max)
    Application.put_env(:smalt, :arm_rows_max, value)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :arm_rows_max, v)
        :error -> Application.delete_env(:smalt, :arm_rows_max)
      end
    end)
  end

  defp ev(i), do: %{date: ~D[2026-01-01], service_name: "S#{i}", cost: 1.0, quantity: 1}

  test "cost events: cap-1 / cap admitted, cap+1 refused, other subs unaffected" do
    sub = "cap-sub-#{System.unique_integer([:positive])}"
    other = "cap-other-#{System.unique_integer([:positive])}"
    on_exit(fn -> CostManagement.reset(sub) && CostManagement.reset(other) end)
    put_env(:arm_cost_events_max, 5)

    assert 4 = CostManagement.seed_events(sub, Enum.map(1..4, &ev/1))
    assert 1 = CostManagement.seed_events(sub, [ev(5)])
    assert {:error, :row_cap_exceeded} = CostManagement.seed_events(sub, [ev(6)])
    assert %{"value" => rows} = CostManagement.usage_details(sub, %{})
    assert length(rows) == 5
    assert 1 = CostManagement.seed_events(other, [ev(1)])
  end

  test "cost events: an oversize batch is refused whole" do
    sub = "cap-batch-#{System.unique_integer([:positive])}"
    on_exit(fn -> CostManagement.reset(sub) end)
    put_env(:arm_cost_events_max, 3)

    assert {:error, :row_cap_exceeded} = CostManagement.seed_events(sub, Enum.map(1..4, &ev/1))
    assert %{"value" => []} = CostManagement.usage_details(sub, %{})
  end

  test "diagnostic settings: cap-1 / cap admitted, cap+1 refused, replace still admitted" do
    scope = "/subscriptions/cap-#{System.unique_integer([:positive])}"
    body = %{"workspaceId" => "w"}
    _ = table(:smalt_diag_settings)
    # Cap is per subscription; this subscription is fresh, so 2 admits 2 rows.
    put_env(:arm_rows_max, 2)

    on_exit(fn -> for n <- ~w(a b c), do: DiagnosticSettings.delete(scope, n) end)

    assert {:ok, _} = DiagnosticSettings.put(scope, "a", body)
    assert {:ok, _} = DiagnosticSettings.put(scope, "b", body)
    assert {:error, :row_cap_exceeded} = DiagnosticSettings.put(scope, "c", body)
    assert {:ok, _} = DiagnosticSettings.put(scope, "a", %{"storageAccountId" => "s"})
    assert {:error, :not_found} = DiagnosticSettings.get(scope, "c")
  end

  test "provider state: cap-1 / cap admitted, cap+1 refused, existing key still writable" do
    sub = "cap-ps-#{System.unique_integer([:positive])}"
    # Touch a read path so the lazily-created table exists before sizing it.
    _ = ProviderState.registration_state(sub, "probe", "d")
    put_env(:arm_rows_max, 2)

    on_exit(fn -> for ns <- ~w(a b c), do: ProviderState.clear_registration(sub, ns) end)

    assert :ok = ProviderState.set_registration(sub, "a", "Registered")
    assert :ok = ProviderState.set_registration(sub, "b", "Registered")
    assert {:error, :row_cap_exceeded} = ProviderState.set_registration(sub, "c", "Registered")
    assert :ok = ProviderState.set_registration(sub, "a", "Unregistering")
    assert "Unregistering" = ProviderState.registration_state(sub, "a", "x")
    assert "dflt" = ProviderState.registration_state(sub, "c", "dflt")
  end

  defp table(name) do
    # Ensure the lazily-created table exists before reading its size.
    _ = DiagnosticSettings.list("/ensure")
    name
  end
end
