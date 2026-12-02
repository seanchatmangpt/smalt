defmodule Smalt.Egress.StorageCatchAllAuditTest do
  use ExUnit.Case, async: true
  import Plug.Test

  alias Smalt.Egress.StorageCatchAll

  @router_source Path.expand("../../../lib/smalt/egress_router.ex", __DIR__)

  # Independent (regex, not AST) extraction of every literal first path
  # segment declared by a route macro in egress_router.ex.
  defp router_first_segments do
    ~r/^\s*(?:get|post|put|delete|head|options|patch|match|forward)\s*\(?\s*"\/([^"\/:*]+)/m
    |> Regex.scan(File.read!(@router_source), capture: :all_but_first)
    |> List.flatten()
    |> Enum.uniq()
  end

  test "router declares a non-trivial set of first segments" do
    segs = router_first_segments()
    assert length(segs) >= 10
    assert "dbs" in segs and "keys" in segs and "app" in segs
  end

  test "every first segment of egress_router.ex routes is reserved from the queue catch-all" do
    reserved = StorageCatchAll.queue_reserved_first_segments()
    missing = router_first_segments() -- reserved
    assert missing == [], "unreserved router prefixes: #{inspect(missing)}"
  end

  test "reserved prefixes are not captured by the queue plane (any message shape)" do
    for first <- ["app", "keys", "dbs", "kv", "secrets", "topics"],
        {method, path} <- [
          {"POST", "/#{first}/x/messages"},
          {"GET", "/#{first}/x/messages"},
          {"DELETE", "/#{first}/x/messages"},
          {"PUT", "/#{first}/x/messages/1"},
          {"DELETE", "/#{first}/x/messages/1"},
          {"PUT", "/#{first}/x"},
          {"DELETE", "/#{first}/x"}
        ] do
      conn = StorageCatchAll.queue_storage_plane(conn(method, path))
      refute conn.halted, "#{method} #{path} was claimed by the queue plane"
      refute conn.state in [:sent, :set], "#{method} #{path} was answered by the queue plane"
    end
  end
end
