# GAP-041 — KD_STANDINGS.md drift fence. Re-derives the status-class census
# from the REAL register (docs/jira/v26.10.14/KNOWN_DIVERGENCES.md) and
# asserts the committed census equals it, class by class, and that every OPEN
# row the register carries is listed in the standings file. Chicago: real files,
# no doubles.
#
# Red Witness: the same census function run over a planted register body
# (one row's status flipped) yields different counts, proving the comparison can
# fail.
#
# Context: solo.

defmodule Smalt.KdStandingsTest do
  use ExUnit.Case, async: true

  @root Path.expand("..", __DIR__)
  @jira Path.join(@root, "docs/jira/v26.10.14")
  @known ~w(CLOSED-SIMULATED CLOSED-WITH-RECEIPT CLOSED-WITH-EVIDENCE CLOSED-OBSOLETE
            CLOSED OPEN PINION ENVIRONMENT-PINION UNSUPPORTED-BY-COST)

  defp rows(register_text) do
    register_text
    |> String.split("\n")
    |> Enum.filter(&String.starts_with?(&1, "| KD-"))
  end

  defp id(row), do: row |> String.split("|") |> Enum.at(1) |> String.trim()

  defp status_class(row) do
    last =
      row
      |> String.trim_trailing()
      |> String.trim_trailing("|")
      |> String.split("|")
      |> List.last()
      |> String.trim()

    case Regex.run(~r/^[A-Z][A-Z-]*/, last) do
      [token] -> if token in @known, do: token, else: "OTHER"
      nil -> "OTHER"
    end
  end

  defp census(register_text) do
    register_text |> rows() |> Enum.frequencies_by(&status_class/1)
  end

  defp documented(standings_text) do
    for [_, class, n] <- Regex.scan(~r/^\| ([A-Z][A-Z-]*) \| (\d+) \|$/m, standings_text),
        class != "class",
        into: %{},
        do: {class, String.to_integer(n)}
  end

  setup_all do
    {:ok,
     register: File.read!(Path.join(@jira, "KNOWN_DIVERGENCES.md")),
     standings: File.read!(Path.join(@jira, "KD_STANDINGS.md"))}
  end

  test "documented counts equal the register census, class by class", ctx do
    actual = census(ctx.register)
    stated = documented(ctx.standings)

    assert map_size(actual) > 0
    assert stated == actual
  end

  test "stated total equals the number of KD rows", ctx do
    [_, total] = Regex.run(~r/^Total KD rows: (\d+)$/m, ctx.standings)

    assert String.to_integer(total) == length(rows(ctx.register))
  end

  test "every OPEN-class register row id is listed in the standings file", ctx do
    open_ids = for r <- rows(ctx.register), status_class(r) == "OPEN", do: id(r)

    assert open_ids != []
    for kd <- open_ids, do: assert(ctx.standings =~ "| #{kd} |", "OPEN #{kd} not listed")
  end

  test "Red Witness: a flipped status changes the census", ctx do
    planted =
      String.replace(ctx.register, "| CLOSED-OBSOLETE", "| OPEN", global: false)

    refute census(planted) == census(ctx.register)
    refute census(planted) == documented(ctx.standings)
  end
end
