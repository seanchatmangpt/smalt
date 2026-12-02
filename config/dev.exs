import Config

# GL28-2: local dev opts in to the GraphLaw admission gate. Enabling here flips
# the gate on, not its trust boundary: engine_digest stays nil (pin unavailable
# = typed refusal) until a real sha256 pin is configured.
config :smalt, :graphlaw_ex_gate, enabled: true

# V2611-4259: AKIDLOCAL default AWS creds are dev/test opt-in only.
config :smalt, allow_default_aws_creds: true

# V2611-460/461: dev-only credentials (lib/ has no literal fallback).
config :smalt,
  hw_seed: "smalt-dev-seed",
  web_pubsub_access_key: "smalt-wps-dev-access-key",
  raid_root: System.get_env("SMALT_RAID_ROOT") || Path.expand("var/raid", File.cwd!())
