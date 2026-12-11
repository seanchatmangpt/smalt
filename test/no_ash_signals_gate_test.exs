# GAP-040 — static gate: Reactor-first boot carries NO Ash signals. Neither
# lib/ nor mix.exs may name Ash.Signal / ash_signals (the invariant is plain
# Reactor; Ash is an optional dep of smalt and signals are not part of it).
#
# Chicago: scans the real source tree. Red Witness: the SAME scanner over a
# planted scratch tree containing Ash.Signal / ash_signals must report both.
#
# Context: solo.

defmodule Smalt.NoAshSignalsGateTest do
  use ExUnit.Case, async: true

  @root Path.expand("..", __DIR__)
  @pattern ~r/Ash\.Signal|AshSignal|ash_signals/

  defp scan(root) do
    files =
      Path.wildcard(Path.join(root, "lib/**/*.{ex,exs}")) ++
        Path.wildcard(Path.join(root, "src/**/*.erl")) ++ [Path.join(root, "mix.exs")]

    for file <- files, File.regular?(file), reduce: [] do
      acc ->
        hits =
          file
          |> File.read!()
          |> String.split("\n")
          |> Enum.with_index(1)
          |> Enum.filter(fn {line, _} -> Regex.match?(@pattern, line) end)
          |> Enum.map(fn {_, n} -> "#{Path.relative_to(file, root)}:#{n}" end)

        acc ++ hits
    end
  end

  test "lib/ and mix.exs contain no Ash signal reference" do
    files = Path.wildcard(Path.join(@root, "lib/**/*.ex"))
    assert length(files) > 100, "scanner saw too few files: vacuous gate"
    assert scan(@root) == []
  end

  test "the Reactor boot modules exist and use plain Reactor" do
    for rel <- ~w(lib/smalt/boot/reactor.ex lib/smalt/boot/preflight.ex
                  lib/smalt/plane/deferred_reactor.ex) do
      src = File.read!(Path.join(@root, rel))
      assert src =~ ~r/^\s*use Reactor\s*$/m, "#{rel} does not `use Reactor`"
      refute src =~ "use Ash.Reactor"
    end
  end

  test "mix.exs declares the reactor dependency" do
    assert File.read!(Path.join(@root, "mix.exs")) =~ ~s({:reactor, "~> 1.0"})
  end

  test "Red Witness: planted Ash.Signal / ash_signals are detected" do
    dir = Path.join(System.tmp_dir!(), "no-signal-witness-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "lib"))
    lib = Path.join(dir, "lib/planted.ex")
    mix = Path.join(dir, "mix.exs")
    File.write!(lib, "defmodule P do\n  def f, do: Ash.Signal.emit(:x)\nend\n")
    File.write!(mix, "defp deps, do: [{:ash_signals, \"~> 1.0\"}]\n")

    on_exit(fn ->
      File.rm(lib)
      File.rm(mix)
      File.rmdir(Path.join(dir, "lib"))
      File.rmdir(dir)
    end)

    assert scan(dir) == ["lib/planted.ex:2", "mix.exs:1"]
  end
end
