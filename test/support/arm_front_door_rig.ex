# W27 (O23 repair registry item 2): test-only ARM front door rig.
#
# The WO-32 cordon (lib/smalt/plane/control_supervisor.ex) removed the BEAM
# ARM Bandit front door and its TLS twin from the app tree; posh (Go
# membrane) owns the 9443 wire in production. Eight suite courts still drive
# real HTTP/gen_tcp at the config-ephemeral arm_port and have been dying on
# econnrefused since the cordon (O23 probe at HEAD: 16 failed + 16 invalid).
# This rig restores the wire face for TESTS ONLY: one Bandit serving the
# exact pre-cordon plug pipeline (Smalt.ArmGateway.Router), on
# Smalt.Config.arm_port(), booted once by test/test_helper.exs before ExUnit
# starts. It is deliberately NOT part of any supervision tree: the cordon
# ruling stands — the BEAM app tree still binds no arm face (fenced by
# test/internal/wo32_control_boot_court_test.exs ownership leg).
#
# Chicago-clean: real Bandit HTTP server, real socket accepts, no mocks.
# No sleeps: Bandit binds the listen socket synchronously inside its
# supervision init, so once ensure_started/0 returns {:ok, _} the port is
# already accepting; courts assert with single bounded connects, never
# wait-and-hope.
defmodule SmaltTest.ArmFrontDoorRig do
  use GenServer

  # Test posture is loopback-only (config/test.exs never sets bind_ip); every
  # arm_port consumer court connects to 127.0.0.1 explicitly. The pre-cordon
  # front door defaulted to loopback too — same seat, smaller surface.
  @bind_ip {127, 0, 0, 1}

  @doc """
  Idempotent, race-safe named-singleton start (Process.whereis guard, same
  pattern as test/internal/powl2_primitives_test.exs). Unlinked start: the
  rig must outlive any single test/helper process, like the powl2 manager's
  ETS tables. A concurrent double-start is absorbed by the
  already_started branch, so test_helper / setup_all / a court can never
  fight over the registration.
  """
  @spec ensure_started() :: {:ok, pid()} | {:error, term()}
  def ensure_started do
    case Process.whereis(__MODULE__) do
      nil ->
        case GenServer.start(__MODULE__, :ok, name: __MODULE__) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, reason} -> {:error, reason}
        end

      pid ->
        {:ok, pid}
    end
  end

  @doc """
  The port the rig ACTUALLY bound (captured at start time). The honest
  observable for the ownership court: immune to any later arm_port env
  flip, unlike a re-read of the application env.
  """
  @spec bound_port() :: pos_integer()
  def bound_port, do: GenServer.call(__MODULE__, :bound_port)

  @impl true
  def init(:ok) do
    port = Smalt.Config.arm_port()

    # ONE Bandit on the config-driven test port, serving the exact
    # pre-cordon front-door pipeline (control_supervisor.ex pre-cordon:
    # {Bandit, plug: Smalt.ArmGateway.Router, scheme: :http,
    #  port: arm_port(), ip: loopback}). Linked to THIS process: rig death
    # takes the listener down — the rig, never the app tree, owns the face.
    bandit_opts = [
      plug: Smalt.ArmGateway.Router,
      scheme: :http,
      port: port,
      ip: @bind_ip
    ]

    case Bandit.start_link(bandit_opts) do
      {:ok, bandit_pid} ->
        {:ok, %{port: port, bandit: bandit_pid}}

      {:error, reason} ->
        # Fail-closed: an unbindable arm port is a suite-wide premise defect,
        # not something individual courts should each time out on.
        {:stop, {:arm_front_door_bind_failed, port, reason}}
    end
  end

  @impl true
  def handle_call(:bound_port, _from, %{port: port} = state) do
    {:reply, port, state}
  end
end
