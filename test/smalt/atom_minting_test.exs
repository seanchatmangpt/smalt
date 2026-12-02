defmodule Smalt.AtomMintingTest do
  use ExUnit.Case, async: false

  alias Smalt.Cluster
  alias Smalt.TaxSanctions.Http

  defp atoms, do: :erlang.system_info(:atom_count)

  test "key_atom/1 mints nothing for 1000 hostile keys" do
    keys = for i <- 1..1000, do: "hostile_key_#{i}_#{System.unique_integer([:positive])}"
    before = atoms()
    results = Enum.map(keys, &Http.key_atom/1)
    delta = atoms() - before

    assert Enum.all?(results, &(&1 == :unknown_field))
    assert Http.key_atom("name") == :name
    assert Http.key_atom("tin") == :tin
    # slack for unrelated BEAM activity; 1000 minted keys would blow far past this
    assert delta < 50
  end

  test "Cluster.node_atom/1 is bounded: 1000 hostile names refuse past the cap" do
    names = for i <- 1..1000, do: "smalt@hostile-#{System.unique_integer([:positive])}-#{i}"
    before = atoms()
    results = Enum.map(names, &Cluster.node_atom/1)
    delta = atoms() - before

    refused = Enum.count(results, &(&1 == {:error, :atom_budget_exhausted}))
    assert refused >= 1000 - 256
    # at most the cap (256) minted, plus slack
    assert delta < 256 + 50

    # a second hostile batch mints nothing once the budget is spent
    more = for i <- 1..1000, do: "smalt@again-#{System.unique_integer([:positive])}-#{i}"
    before2 = atoms()
    assert Enum.all?(more, &(Cluster.node_atom(&1) == {:error, :atom_budget_exhausted}))
    assert atoms() - before2 < 50
  end
end
