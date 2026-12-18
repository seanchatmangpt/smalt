defmodule Smalt.ArmGateway.FrontDoor do
  @moduledoc """
  Opt-in loopback HTTP front-door listener for `Smalt.ArmGateway.Router`
  (ARM, IMDS `/metadata/identity/oauth2/token`, Graph `/v1.0/*`, Event Grid,
  and RBAC `roleAssignments`) on `Smalt.Config.arm_port()` (default 9443).

  Deliberately NOT mounted under `Smalt.Plane.ControlSupervisor` so the WO-32
  cordon invariants hold; local dev harnesses (e.g. `smalt-posh.sh`) start it
  explicitly after `Application.ensure_all_started(:smalt)`.
  """

  @spec start_link(keyword()) :: {:ok, pid()} | {:error, term()}
  def start_link(opts \\ []) when is_list(opts) do
    # Warm up the VM's STS signing key synchronously before accepting traffic so
    # concurrent cold-start IMDS / OAuth2 requests never race key generation.
    _ = Smalt.Auth.StsKey.signer()

    port = Keyword.get(opts, :port, Smalt.Config.arm_port())
    ip = Keyword.get(opts, :ip, {127, 0, 0, 1})

    Bandit.start_link(
      plug: Smalt.ArmGateway.Router,
      scheme: :http,
      port: port,
      ip: ip
    )
  end
end
