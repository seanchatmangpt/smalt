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
# W38: the rig now restores the exact pre-cordon front door PAIR — the HTTP
# arm face PLUS the TLS twin on Smalt.Application.TlsTwinDispatch at
# Smalt.Config.arm_tls_port(), byte-exact per the pre-cordon spec
# (git show 43e68a45^:lib/smalt/plane/control_supervisor.ex — tls_twin_child
# was {Bandit, Smalt.TLS.bandit_opts(Smalt.Application.TlsTwinDispatch,
# arm_tls_port()) ++ [ip: bind_ip()]}, shutdown: 10_000). Four integration
# suites curl https://127.0.0.1:<arm_tls_port> and have been dying on curl
# exit 7 (connection refused) since the twin went dark with the cordon —
# W27 restored the HTTP face only; this closes the PAIR.
#
# W27 rig law unchanged: test-only, NOT in any supervision tree. The cordon
# substance is fenced by test/internal/wo32_control_boot_court_test.exs
# child-id asserts; the TLS listener changes nothing there — it is rig-owned
# (start_link'd, linked to this GenServer), never an app-tree child.
#
# Chicago-clean: real Bandit HTTP + TLS servers, real socket accepts, no
# mocks. No sleeps: Bandit binds each listen socket synchronously inside its
# supervision init, so once ensure_started/0 returns {:ok, _} both ports are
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

    # HTTP face: one Bandit on the config-driven test port, serving the exact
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
        # TLS twin (W38): byte-exact pre-cordon tls_twin_child —
        # {Bandit, Smalt.TLS.bandit_opts(Smalt.Application.TlsTwinDispatch,
        # arm_tls_port()) ++ [ip: bind_ip()]}, shutdown: 10_000 — so the
        # four integration suites curling https://127.0.0.1:<arm_tls_port>
        # reconnect. Rig-owned: linked here, never an app-tree child.
        tls_port = Smalt.Config.arm_tls_port()

        tls_opts =
          Smalt.TLS.bandit_opts(Smalt.Application.TlsTwinDispatch, tls_port) ++ [ip: @bind_ip]

        case Bandit.start_link(tls_opts) do
          {:ok, tls_pid} ->
            {:ok, %{port: port, bandit: bandit_pid, tls_port: tls_port, tls: tls_pid}}

          {:error, reason} ->
            # Fail-closed mirrors the HTTP branch: a rig death takes BOTH
            # listeners (both Bandits are start_link'd, linked to the rig).
            {:stop, {:arm_tls_twin_bind_failed, tls_port, reason}}
        end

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
