# GAP-041 — README link check: every backticked path-shaped *.md citation in
# README.md must exist on disk. Chicago: reads the real README and the real
# filesystem. Placeholder (`<window>`) and glob/brace shapes are skipped, and
# bare file names (no `/`) are skipped because the README names per-milestone
# generated artifacts that way (RECEIPTS.md, FINAL.md, ...).
#
# Red Witness: the SAME checker run over a planted README body that cites a
# non-existent path must report it missing (a checker that cannot fail is the
# defect this guards against).
#
# Context: solo.

defmodule Smalt.ReadmeLinkCheckTest do
  use ExUnit.Case, async: true

  @root Path.expand("..", __DIR__)

  defp cited_paths(text) do
    ~r/`([^`\s]+\.md)`/
    |> Regex.scan(text, capture: :all_but_first)
    |> List.flatten()
    |> Enum.filter(&String.contains?(&1, "/"))
    |> Enum.reject(&String.contains?(&1, ["<", "*", "{", "}"]))
    |> Enum.uniq()
  end

  defp missing(text, root), do: Enum.reject(cited_paths(text), &File.exists?(Path.join(root, &1)))

  test "every path-shaped backticked *.md in README.md exists" do
    readme = File.read!(Path.join(@root, "README.md"))
    cited = cited_paths(readme)

    assert cited != [], "checker saw no citations: its regex is vacuous"
    assert missing(readme, @root) == []
  end

  test "the former dangling receipts/INDEX.md cite is repointed under docs/jira/v26.10.14" do
    readme = File.read!(Path.join(@root, "README.md"))

    assert "docs/jira/v26.10.14/receipts/INDEX.md" in cited_paths(readme)
    refute "receipts/INDEX.md" in cited_paths(readme)
  end

  test "Red Witness: a planted bad cite is reported missing" do
    planted = "see `docs/does-not-exist-readme-witness.md` and `README.md`"

    assert missing(planted, @root) == ["docs/does-not-exist-readme-witness.md"]
  end
end
