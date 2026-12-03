defmodule Smalt.Posh.Ingress.AdmissionAtomSafetyTest do
  use ExUnit.Case, async: false

  alias Smalt.Posh.Ingress.Admission

  @n 50_000

  defp policy do
    Admission.compile(%{
      "arm/read" => %{
        required: [:path],
        types: %{path: :string},
        shape: %{
          closed: true,
          allowed: MapSet.new(["path"]),
          banned: MapSet.new(["emits"]),
          class_checks: %{"kind" => MapSet.new(["Known"])}
        }
      }
    })
  end

  test "known keys keep admitting" do
    assert {:admitted, _} = Admission.validate(policy(), "arm/read", %{"path" => "/x"})
    assert {:admitted, _} = Admission.validate(policy(), "arm/read", %{path: "/x"})
  end

  test "banned and unknown keys are refused" do
    assert {:refused, {:shape_violation, %{violations: v}}} =
             Admission.validate(policy(), "arm/read", %{"path" => "/x", "emits" => 1, "zz" => 2})

    issues = Enum.map(v, & &1.issue)
    assert "banned_key" in issues
    assert "unknown_key" in issues
  end

  test "50k distinct random payload keys do not grow the atom table and are refused" do
    pol = policy()
    before = :erlang.system_info(:atom_count)

    refused =
      Enum.count(1..@n, fn _ ->
        key = "k_" <> Base.encode16(:crypto.strong_rand_bytes(12))

        case Admission.validate(pol, "arm/read", %{"path" => "/x", key => 1, "kind" => key}) do
          {:refused, {:shape_violation, %{violations: v}}} ->
            Enum.any?(v, &(&1.issue == "unknown_key")) and
              Enum.any?(v, &(&1.issue == "class_violation"))

          _ ->
            false
        end
      end)

    growth = :erlang.system_info(:atom_count) - before
    assert refused == @n
    assert growth < 100, "atom_count grew by #{growth}"
  end
end
