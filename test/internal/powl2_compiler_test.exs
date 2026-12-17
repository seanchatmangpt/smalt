# POWL-4: Algorithm 3 compiler (lib/smalt/powl2.ex + lib/smalt/powl2/compiler.ex).
#
# Provenance (lib/ read fresh, clean-room):
#   - Smalt.Powl2.Compiler.compile/2 is pure: it takes a Smalt.Powl2.Net
#     (safe WF-net: atom node ids, {src, dst} arc tuples) and returns
#     {:ok, ast} or a typed refusal.
#   - Relations come from the real reachable marking set (BFS with a
#     :max_markings cap) — the real collaborator is the net itself; no
#     mocks, no stubs, no sleeps (Chicago discipline).
#
# Runs via: MIX_BUILD_ROOT=_build-powl4 mix test test/internal/powl2_compiler_test.exs
#
# W22 (POWL-4 transition weights, 2026-12-17): weight threading through
# the compiler — strip-weight structural invariance over real nets
# (Chicago: final-state deep equality, no mocks), boundary validation
# refusals, and the SMALT_W22_SHIM=1 env-keyed shim mutant proving the
# :invalid_weight leg has teeth (loud counted :skip when absent).

defmodule Powl2CompilerTest do
  use ExUnit.Case, async: true

  alias Smalt.Powl2
  alias Smalt.Powl2.{ChoiceGraph, Compiler, PartialOrder, Transition}

  # -- net builders (all shapes match Smalt.Powl2.Net) ----------------------------

  defp single do
    Powl2.net([:p0, :p1], [:only], [{:p0, :only}, {:only, :p1}])
  end

  defp diamond do
    # p0 -> s -> (p1,p2) ; p1 -> t1 -> p3 ; p2 -> t2 -> p4 ; (p3,p4) -> j -> p5(sink)
    Powl2.net(
      [:p0, :p1, :p2, :p3, :p4, :p5],
      [:s, :t1, :t2, :j],
      [
        {:p0, :s},
        {:s, :p1},
        {:s, :p2},
        {:p1, :t1},
        {:p2, :t2},
        {:t1, :p3},
        {:t2, :p4},
        {:p3, :j},
        {:p4, :j},
        {:j, :p5}
      ]
    )
  end

  defp choice_loop do
    # pin -> in -> p0 ; p0 -> a -> p1 ; p1 -> b -> p2(sink) ; p1 -> c -> p0
    # (a,c): both orders possible with flow paths both ways = loop pair.
    Powl2.net(
      [:pin, :p0, :p1, :p2],
      [:in, :a, :b, :c],
      [
        {:pin, :in},
        {:in, :p0},
        {:p0, :a},
        {:a, :p1},
        {:p1, :b},
        {:p1, :c},
        {:c, :p0},
        {:b, :p2}
      ]
    )
  end

  defp pt_handle do
    # PT-handle-style cross-cut: s -> {p1, p2}; x,z CHOICE on p1 (both
    # produce into the SHARED post-place p3); y CONCURRENT with both
    # (independent p2 branch); j joins {p3, p5}.
    # y || x, y || z, x # z — concurrency and choice cut across each
    # other: neither a PartialOrder nor a ChoiceGraph can express it.
    # (BK-POWLH2: the previous drawing routed x->p3, z->p4 with a
    # three-input join {p3,p4,p5} — unsound: only one of p3/p4 is ever
    # marked, j could never fire, the sink was unreachable, and the
    # soundness gate now refuses such nets before the fallthrough.)
    Powl2.net(
      [:p0, :p1, :p2, :p3, :p5, :p6],
      [:s, :x, :z, :y, :j],
      [
        {:p0, :s},
        {:s, :p1},
        {:s, :p2},
        {:p1, :x},
        {:p1, :z},
        {:x, :p3},
        {:z, :p3},
        {:p2, :y},
        {:y, :p5},
        {:p3, :j},
        {:p5, :j},
        {:j, :p6}
      ]
    )
  end

  # -- tests ----------------------------------------------------------------------

  test "single-transition net compiles to a leaf Transition" do
    net = Powl2.net([:p0, :p1], [:only], [{:p0, :only}, {:only, :p1}])
    assert {:ok, %Transition{label: :only}} = Compiler.compile(net)
  end

  test "concurrent diamond compiles to a PartialOrder" do
    assert {:ok, %PartialOrder{} = po} = Compiler.compile(diamond())

    # blocks: {s} -> {t1,t2} (co cluster) -> {j}; strict edges through the chain.
    assert length(po.children) == 3

    inner = Enum.find(po.children, &match?(%PartialOrder{}, &1))
    assert %PartialOrder{order: []} = inner
    assert for(c <- inner.children, do: c.label) |> Enum.sort() == [:t1, :t2]

    # index-agnostic: every order edge must point from earlier to later
    # block in the strict chain s -> {t1,t2} -> j, and all three edges exist.
    by_idx = children_by_labels(po.children)

    expected = [
      {{[:s], [:t1, :t2]}, [:s, :t1, :t2]},
      {{[:s], [:j]}, [:s, :j]},
      {{[:t1, :t2], [:j]}, [:t1, :t2, :j]}
    ]

    assert Enum.count(po.order) == 3

    Enum.each(po.order, fn {i, j} ->
      assert {_, labels_i} = Enum.find(by_idx, fn {idx, _} -> idx == i end)
      assert {_, labels_j} = Enum.find(by_idx, fn {idx, _} -> idx == j end)
      assert Enum.any?(expected, fn {{a, b}, _} -> a == labels_i and b == labels_j end)
    end)
  end

  test "choice+loop net compiles to a ChoiceGraph with the loop face" do
    assert {:ok, %ChoiceGraph{} = top} = Compiler.compile(choice_loop())

    # SM blocks: {in} + {a,b,c}; the loop body block is a nested flat
    # ChoiceGraph over [a, b, c] with the a<->c loop face.
    in_idx = Enum.find_index(top.children, &match?(%Transition{label: :in}, &1))

    body_idx = Enum.find_index(top.children, &match?(%ChoiceGraph{}, &1))

    assert in_idx != nil and body_idx != nil
    assert {in_idx, body_idx} in MapSet.to_list(top.edges)

    body = Enum.at(top.children, body_idx)
    assert %ChoiceGraph{} = body
    assert for(c <- body.children, do: c.label) == [:a, :b, :c]

    # can-follow edges: a->b, a<->c (loop face), c->b
    assert MapSet.equal?(body.edges, MapSet.new([{0, 1}, {0, 2}, {2, 0}, {2, 1}]))
  end

  test "PT/TP-handle net is a typed non_separable_fallthrough" do
    assert {:error, :non_separable_fallthrough} = Compiler.compile(pt_handle())
  end

  test "malformed net (two sources) is a typed not_a_wf_net" do
    net = Powl2.net([:p0, :p1, :p2], [:only], [{:p0, :only}, {:only, :p2}, {:p1, :only}])
    assert {:error, :not_a_wf_net} = Compiler.compile(net)
  end

  test "empty transition set is a typed empty_net" do
    net = Powl2.net([:p0], [], [])
    assert {:error, :empty_net} = Compiler.compile(net)
  end

  test "structural_progress? refuses whole-fragment blocks" do
    refute Compiler.structural_progress?([:a, :b], [[:a, :b]])
    assert Compiler.structural_progress?([:a, :b], [[:a], [:b]])
  end

  test "relations classify diamond pairs (lt/co/conflict)" do
    net = diamond()
    rels = Compiler.relations(net, [:s, :t1, :t2, :j], [])

    assert rels[{:t1, :t2}] == :co
    assert rels[{:s, :t1}] == :lt
    assert rels[{:t1, :j}] == :lt
    assert rels[{:j, :s}] == :gt
  end

  test "loop_pair? detects the a<->c loop face in the choice+loop net" do
    net = choice_loop()
    rels = Compiler.relations(net, [:a, :b, :c], [])

    assert Compiler.loop_pair?(net, :a, :c, rels)
    refute Compiler.loop_pair?(net, :b, :c, rels)
  end

  # -- W22 (POWL-4 transition weights) ---------------------------------------------
  #
  # Hard law: weights ride the leaves; they never alter the compiled
  # structure. Real nets, final-state asserts (Chicago): no mocks, no
  # stubs, no sleeps.

  test "W22 weights ride every leaf without altering the compiled structure" do
    weighted = %{s: 3, t1: 17, t2: 0.5, j: 100}

    assert {:ok, with_weights} = Compiler.compile(diamond(), weights: weighted)
    assert {:ok, stripped} = Compiler.compile(diamond())

    # Strip-weight invariance: deep final-state equality over the whole
    # AST once weights are stripped — order/edge structure untouched.
    assert strip_weights(stripped) == strip_weights(with_weights)

    # The weights landed on the right leaves and nothing else moved.
    assert Map.new(leaf_weights(with_weights)) == weighted
    assert Enum.all?(leaf_weights(stripped), fn {_id, w} -> w == 1 end)

    # Same law over the choice+loop shape (nested ChoiceGraph child).
    assert {:ok, cg_weighted} =
             Compiler.compile(choice_loop(), weights: %{a: 2, b: 5, c: 7, in: 11})

    assert {:ok, cg_stripped} = Compiler.compile(choice_loop())
    assert strip_weights(cg_stripped) == strip_weights(cg_weighted)
    assert Map.new(leaf_weights(cg_weighted)) == %{a: 2, b: 5, c: 7, in: 11}
  end

  test "W22 weights reach the singleton clauses and the residual-cluster children" do
    # go/3 singleton clause (whole-net single transition).
    assert {:ok, %Transition{label: :only, weight: 9}} =
             Compiler.compile(single(), weights: %{only: 9})

    # compile_block/3 singleton (:in) + residual choice-graph children
    # build (a/b/c inside the nested flat ChoiceGraph).
    assert {:ok, %ChoiceGraph{} = top} =
             Compiler.compile(choice_loop(), weights: %{a: 2, b: 5, c: 7, in: 11})

    assert Map.get(Map.new(leaf_weights(top)), :in) == 11

    body = Enum.find(top.children, &match?(%ChoiceGraph{}, &1))
    assert Map.new(leaf_weights(body)) == %{a: 2, b: 5, c: 7}
  end

  test "W22 boundary validation refuses weights that are not positive finite numbers" do
    net = single()

    # zero and negative carry no process meaning: typed refusal.
    assert {:error, :invalid_weight} = Compiler.compile(net, weights: %{only: 0})
    assert {:error, :invalid_weight} = Compiler.compile(net, weights: %{only: -2})

    # non-number shapes are refused, never silently defaulted.
    assert {:error, :invalid_weight} = Compiler.compile(net, weights: %{only: :heavy})
    assert {:error, :invalid_weight} = Compiler.compile(net, weights: %{only: "3"})

    # a key outside the net's transitions is a typo: refused, not ignored.
    assert {:error, :invalid_weight} = Compiler.compile(net, weights: %{nope: 1})

    # a non-map :weights opt is a malformed boundary input: refused.
    assert {:error, :invalid_weight} = Compiler.compile(net, weights: [only: 1])

    # the valid faces still compile (default 1; explicit pass-through).
    assert {:ok, %Transition{weight: 1}} = Compiler.compile(net)
    assert {:ok, %Transition{weight: 4}} = Compiler.compile(net, weights: %{only: 4})
  end

  test "non-block N-poset (N2) preserves strict :lt edges in single-block PartialOrder" do
    weights = %{s: 1, a: 2, b: 3, c: 5, d: 7, j: 11}
    assert {:ok, %PartialOrder{} = top} = Compiler.compile(n_poset(), weights: weights)

    inner = Enum.find(top.children, &match?(%PartialOrder{}, &1))
    assert %PartialOrder{} = inner
    assert Enum.map(inner.children, & &1.label) == [:a, :b, :c, :d]
    assert Enum.sort(inner.order) == [{0, 2}, {0, 3}, {1, 3}]
    assert Map.new(leaf_weights(top)) == weights
  end

  defp n_poset do
    # Non-block N-poset (N2): a < c, a < d, b < d; a||b, b||c, c||d.
    # partition_mg merges {a, b, c, d} into one connected concurrency block;
    # build_partial_order must preserve {a->c, a->d, b->d} rather than [].
    Powl2.net(
      [:p0, :pa, :pb, :pac, :pad, :pbd, :pcj, :pdj, :p_sink],
      [:s, :a, :b, :c, :d, :j],
      [
        {:p0, :s},
        {:s, :pa},
        {:s, :pb},
        {:pa, :a},
        {:a, :pac},
        {:a, :pad},
        {:pb, :b},
        {:b, :pbd},
        {:pac, :c},
        {:c, :pcj},
        {:pad, :d},
        {:pbd, :d},
        {:d, :pdj},
        {:pcj, :j},
        {:pdj, :j},
        {:j, :p_sink}
      ]
    )
  end

  # W22 shim mutant: gated by SMALT_W22_SHIM=1, read at test-VM boot (the
  # .exs compiles fresh in the test VM, so the tag value sees the
  # invoking env). Absent env var => a loud, counted :skip, never a
  # silent pass. The mutant flips one weight of an otherwise-valid
  # compile to 0 and asserts the compile flips with it: the validation
  # leg has teeth.
  @tag skip: System.get_env("SMALT_W22_SHIM") != "1"
  test "W22 shim mutant: flipping one weight to 0 flips the compile to :invalid_weight" do
    net = single()

    # WITHOUT the mutant value: the same net + map compiles fine.
    assert {:ok, %Transition{weight: 3}} = Compiler.compile(net, weights: %{only: 3})

    # WITH the mutant: the flip propagates to the typed refusal.
    assert {:error, :invalid_weight} = Compiler.compile(net, weights: %{only: 0})
  end

  defp children_by_labels(children) do
    Enum.with_index(children, fn child, idx ->
      labels =
        case child do
          %Transition{label: l} -> [l]
          %{children: ch} -> Enum.map(ch, & &1.label) |> Enum.sort()
        end

      {idx, labels}
    end)
  end

  # -- W22 helpers: AST weight strip + leaf census ---------------------------------

  defp strip_weights(%Transition{} = t), do: %{t | weight: 1}

  defp strip_weights(%PartialOrder{children: children, order: order}) do
    %PartialOrder{children: Enum.map(children, &strip_weights/1), order: order}
  end

  defp strip_weights(%ChoiceGraph{children: children, edges: edges}) do
    %ChoiceGraph{children: Enum.map(children, &strip_weights/1), edges: edges}
  end

  defp leaf_weights(%Transition{label: label, weight: weight}), do: [{label, weight}]

  defp leaf_weights(%PartialOrder{children: children}) do
    Enum.flat_map(children, &leaf_weights/1)
  end

  defp leaf_weights(%ChoiceGraph{children: children}) do
    Enum.flat_map(children, &leaf_weights/1)
  end
end
