# v26.10.19 clean-room reset: the legacy suite (303 files) was deleted in this
# commit; the residual internal tier is re-authored fresh under test/internal/
# (see docs/jira/v26.10.19/WORK_ORDERS.md WO-10). Zero legacy test text was
# copied forward — history lives in git only.

# W27 (O23 repair registry item 2): the WO-32 cordon removed the BEAM ARM
# front door, leaving eight arm_port consumer courts dying on econnrefused.
# Boot the test-only rig ONCE, before ExUnit starts, so every arm_port
# consumer court finds the port already accepting. Idempotent named-singleton
# start; the rig owns the listener, the app tree still binds no arm face
# (WO-32 law, fenced by the wo32_control_boot_court ownership leg).
{:ok, _} = SmaltTest.ArmFrontDoorRig.ensure_started()

ExUnit.start()

# BK-PATW (v26.10.22): the distributed-runner-only courts are excluded by
# default when this runner is NOT distributed, so a batched
# `mix test test/integration` loud-skips them instead of invalidating them
# (peer.start_link needs a distributed node). With a distributed runner they
# run in-batch. To force-run on a non-distributed node: --include <tag>.
if node() == :nonode@nohost do
  ExUnit.configure(exclude: [:peer_two_node_court, :swarm_court, :substrate])
end
