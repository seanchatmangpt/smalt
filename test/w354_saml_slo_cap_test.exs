defmodule Smalt.W354SamlSloCapTest do
  use ExUnit.Case, async: false

  alias Smalt.Identity.SamlSlo

  setup do
    SamlSlo.reset_for_test()
    prev = Application.get_env(:smalt, :saml_slo_max_sessions)
    Application.put_env(:smalt, :saml_slo_max_sessions, 5)

    on_exit(fn ->
      if prev,
        do: Application.put_env(:smalt, :saml_slo_max_sessions, prev),
        else: Application.delete_env(:smalt, :saml_slo_max_sessions)

      SamlSlo.reset_for_test()
    end)
  end

  test "session table is capped; oldest rows are evicted first" do
    # Create the table, then seed rows with distinct, strictly ordered timestamps
    # so eviction order is deterministic (no same-second ties).
    :ok = SamlSlo.record_session("user", "seed")
    :ets.delete_all_objects(:smalt_saml_sessions)

    for i <- 1..5, do: :ets.insert(:smalt_saml_sessions, {{"user", "old#{i}"}, i})

    assert SamlSlo.max_sessions() == 5
    assert :ets.info(:smalt_saml_sessions, :size) == 5

    # Two more real inserts (timestamps = now, far above the seeds) force two evictions.
    :ok = SamlSlo.record_session("user", "new1")
    :ok = SamlSlo.record_session("user", "new2")

    assert :ets.info(:smalt_saml_sessions, :size) == 5

    assert Enum.sort(SamlSlo.session_indexes("user")) ==
             Enum.sort(["old3", "old4", "old5", "new1", "new2"])
  end
end
