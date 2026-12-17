defmodule Smalt.MixProject do
  use Mix.Project

  @version "26.11.14"

  def project do
    [
      app: :smalt,
      version: @version,
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      # FONDRUNNER: parallel Erlang module family compiled in-repo (lib/smalt/pipeline)
      # STORE-4: operator-mandated 16-partition Erlang store family (src/)
      erlc_paths: ["lib/smalt/pipeline", "src"],
      # DETB-3 deterministic env contract: releases are built with
      # SOURCE_DATE_EPOCH=<epoch> and ERL_COMPILER_OPTIONS=deterministic
      # (see scripts/repro-diff.sh); erlc_options mirrors the latter.
      erlc_options: [:deterministic] ++ if(Mix.env() == :test, do: [d: :TEST], else: []),
      description: description(),
      package: package(),
      source_url: "https://github.com/seanchatmangpt/smalt",
      homepage_url: "https://github.com/seanchatmangpt/smalt",
      aliases: aliases(),
      releases: releases(),
      deps: deps()
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp releases do
    [
      smalt: [
        version: @version,
        applications: [smalt: :permanent],
        include_executables_for: [:unix],
        strip_beams: [compress: true],
        # DETB-3: mix writes a random releases/COOKIE per build unless one is given; the
        # reproducibility gate pins it, production builds leave it unset.
        cookie: System.get_env("SMALT_RELEASE_COOKIE")
      ]
    ]
  end

  defp aliases do
    [
      # Engine law (2026-10-17): ggen_igniter's query engine is FIXED to
      # graphlaw (--engine flag removed upstream); smalt passes no --engine.
      # W2a (2026-10-17): the `smalt.gen` alias moved to
      # lib/mix/tasks/smalt.gen.ex (Mix.Tasks.Smalt.Gen). The alias chain
      # invoking `ggen_igniter.sync` N times only executed the FIRST
      # stanza (Mix.Task.run/2 skips a task already run in the same VM) —
      # the later stanzas silently skipped and left stale artifacts.
      # Mix.Task.rerun/2 in the task forces every stanza.
      "test.cross_seat": ["test --only cross_seat test/auth_enforce_test.exs"],
      "test.amqp_wire": ["test --include amqp_wire"],
      "test.compliance": ["test --include amqp_wire test/compliance_test.exs"]
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto, :inets, :ssl, :public_key, :xmerl, :wasmex],
      mod: {Smalt.Application, []}
    ]
  end

  # R164: dotted `test.*` aliases do not get Mix's automatic :test env
  # default (that only applies to the bare `test` task), so pin the env
  # explicitly via preferred_envs.
  def cli do
    [
      preferred_envs: [
        "test.cross_seat": :test,
        "test.amqp_wire": :test,
        "test.compliance": :test
      ]
    ]
  end

  defp description do
    "Pure-Elixir BEAM-native local substrate emulating an ARM-style control " <>
      "plane and hyperscaler data-plane wire protocols for offline testing."
  end

  defp package do
    [
      # License: P28-SIL v2.1.0 is the sole governor — see LICENSE-P28-SIL.md
      # and LICENSE.md. It is not an SPDX expression; the instrument is
      # identified by URN (urn:smalt:license:p28-sil:v2.1.0-sovereign, §9),
      # so no SPDX `licenses:` entry is declared and hex publishing is
      # blocked — intended under the sovereign license. The retired
      # Apache-2.0 text is preserved at LICENSE-APACHE-2.0.md.
      links: %{"GitHub" => "https://github.com/seanchatmangpt/smalt"},
      # B6: key material must never ship. The gate is the physical tree, not
      # these patterns: hex applies exclude_patterns per-`files:`-entry,
      # `**` does not traverse dot-directories, and the dev keys have no
      # .pem extension — so these three patterns never match anything
      # (verified: they were dead in v26.10.13/14 builds). The keys were
      # removed from lib/ (receipt chain relocated to test/fixtures/); the
      # acceptance gate is the inner contents.tar.gz grep == 0 in
      # docs/archive/PUBLISH_CHECK.md, not glob semantics.
      files:
        ~w(lib priv .formatter.exs mix.exs README.md LICENSE.md LICENSE-P28-SIL.md CHANGELOG.md NOTICE.md),
      exclude_patterns: ["**/.ggen/**", "**/keys/**", "**/*key*.pem"]
    ]
  end

  # Resolution order: env override (always honored, unchanged behavior),
  # sibling checkout, vendored copy, else optional so consumers resolve.
  defp ash_graphlaw_dep do
    env_path = System.get_env("ASH_GRAPHLAW_PATH")

    cond do
      env_path -> {:ash_graphlaw, path: env_path}
      File.dir?("../ash_graphlaw") -> {:ash_graphlaw, path: "../ash_graphlaw"}
      File.dir?("vendor/ash_graphlaw") -> {:ash_graphlaw, path: "vendor/ash_graphlaw"}
      true -> {:ash_graphlaw, path: "../ash_graphlaw", optional: true}
    end
  end

  defp deps do
    [
      # K-IN lane (v26.11.6+): SigV4 re-sign-and-compare verification for the
      # Kinesis REST face (Smalt.Egress.KinesisRoutes). Already resolved in
      # mix.lock (0.4.3, via explorer) — this pin is additive identity only.
      {:aws_signature, "~> 0.4"},
      # GL28-2: the deterministic turnstile — admission gate before any
      # control-plane state mutation (path dep on the sibling checkout).
      # dev/test-gated: zero live code references to GraphlawEx.* modules
      # exist in lib/ (the admission gate was inlined into
      # Smalt.GraphlawEx.AdmissionGate; only doc strings mention the dep).
      # Required for `mix hex.build` — path deps outside dev/test are fatal
      # to packaging (publish-dry gate 1, r03; same pattern as ggen_igniter).
      # SWAP_TO_HEX_ON_RELEASE
      {:graphlaw_ex, path: "../graphlaw/graphlaw_ex", only: [:dev, :test]},
      {:bandit, "~> 1.6"},
      # GAP-040: Reactor-first boot (Smalt.Boot.Reactor / Smalt.Boot.Preflight /
      # Smalt.Plane.DeferredReactor). Same constraint as ash_a2a/mix.exs. Plain
      # Reactor only; no notification subsystem is pulled in (the static boot court under test/ checks this).
      {:reactor, "~> 1.0"},
      # v26.10.29 T-02 lane: azure_cache.ex drives Azure Redis Enterprise via
      # Cachex (in-process cache engine standing in for the redis wire face).
      # Version per the T-06 receipt (WINDOW_HANDOFF.md:37,97).
      {:cachex, path: "third_party/cachex"},
      {:phoenix_live_view, path: "third_party/phoenix_live_view", override: true},
      # T-07 APIM gateway outbound (r16): promoted per the conditional gate in
      # apim_gateway.ex — Code.ensure_loaded?(Finch) flips the fast path on.
      {:finch, "~> 0.24"},
      {:plug, "~> 1.16"},
      {:jason, "~> 1.4"},
      {:joken, "~> 2.6"},
      {:ash, "~> 3.33", optional: true},
      # WO-10 (v26.11.6, lane 9): promoted to an unconditional path dep —
      # `only:` and `optional:` dropped so the admission path compiles in every
      # env. The sibling checkout is relocatable via ASH_GRAPHLAW_PATH. Hex
      # packaging of a prod-scoped path dep is fatal to hex.build — the
      # publish-dry rider in justfile.d/08-publish-dry.just pins exactly this
      # line's shape (no only: on ash_graphlaw) and WO-10's close condition is
      # the hex publication of ash_graphlaw itself (vendoring fallback).
      # Consumer resolvability: a consumer pinning smalt as a git dep has no
      # sibling ../ash_graphlaw, so the unconditional path dep cannot resolve.
      # ash_graphlaw_dep/0 resolves ASH_GRAPHLAW_PATH, then ../ash_graphlaw,
      # then vendor/ash_graphlaw; if none exist the dep is optional: true and
      # the consumer must provide ash_graphlaw itself.
      # SWAP_TO_HEX_ON_RELEASE
      ash_graphlaw_dep(),
      # Semantic projection (lane: semantic projection). Path deps per house
      # pattern; `only:` widened from the spec's :dev to [:dev, :test] so the
      # gate (`mix test test/semantic_projection_test.exs`, MIX_ENV=test) can
      # compile them. Disclosed in docs/SEMANTIC_PROJECTION.md.
      # SWAP_TO_HEX_ON_RELEASE
      {:ash_r2rml, path: "../ash_r2rml", only: [:dev, :test], optional: true},
      {:ash_ex4pm, "~> 26.10.1", only: [:dev, :test], optional: true},
      # Process-intelligence + attestation engine (operator ruling,
      # v26.10.16): permanent RUNTIME dep — it is the OCEL event
      # sink / POWL discovery+conformance backend, not a manufacturing-time
      # tool. Elixir compat: ex4pm "~> 1.17" satisfies smalt's
      # "~> 1.20".
      # B1 CLOSED (2026-10-17, operator ruling "hex.pm only"): the path dep
      # is retired — smalt resolves ex4pm from hex.pm like every other dep.
      # ex4pm 26.10.8 hex dry-build verified (PUBLISH_RECORD.md, lane G1):
      # `mix hex.build -o /tmp/ex4pm-26.10.8.tar` exit 0, checksum
      # 038d538135c9bfe5a9ac266ed5a87780dbe56ce91eb1a7cb188e1833726b9564,
      # 468 files, zero plts/_build/deps leakage. REQUIRES ex4pm 26.10.8
      # published to hex (operator: cd ~/ex4pm && mix hex.publish) before
      # `mix deps.get` can resolve this pin.
      # override dropped 2026-10-17: with the hex pin resolved there is no
      # conflicting path dep in prod scope (ash_ex4pm is dev/test-only), and
      # `mix hex.build` refuses overridden deps.
      # "~> 26.10.1" (not .8): hex ash_ex4pm 26.10.4 (latest) pins
      # {:ex4pm, "== 26.10.1"}, so .8 is unsatisfiable tree-wide until
      # ash_ex4pm relaxes its pin (sibling-repo release, operator-gated).
      # 26.10.8 is a version-alignment release with Public contract UNCHANGED
      # (its CHANGELOG), so .1 is functionally equivalent; the resolver picks
      # .8 automatically the moment the constraint allows.
      {:ex4pm, "~> 26.10.1"},
      {:ggen_igniter, path: "../ggen_igniter", only: :dev, optional: true},
      # smalt.gen.ash: extraction rides ggen_igniter (dev); AST synthesis rides
      # Igniter directly. Unconditional because lib/mix/tasks/*.ex compiles in
      # every env (release.sh does MIX_ENV=prod mix release).
      {:igniter, "~> 0.8"},
      # ERRC Raise lane 6: property-based testing with shrinking (test-only
      # usage; declared env-prod because `ash` requires stream_data
      # non-optionally — Mix surface-convergence constraint, never packaged:
      # files: whitelist above excludes deps/).
      {:stream_data, "~> 1.2"},
      # Static security analysis (ERRC lane 8 Raise). Non-blocking first pass;
      # recipe `just sobelow` records, does not gate.
      {:sobelow, "~> 0.13", only: :dev, runtime: false},
      # B-11 recon soak (docs/jira/v26.10.14/receipts/errc7-recon.md): BEAM-level
      # leak evidence (processes/binaries/atoms/ETS) that RSS alone cannot give.
      {:recon, "~> 2.5", only: :test},
      # WASM engine (lane 601, v26.10.16): range ">= 0.15.1 and < 0.19.0" is shared with
      # ash_graphlaw so graphlaw and affidavit share one wasmex identity.
      # Fail-closed host: {:error, :engine_unavailable} when artifact absent.
      {:wasmex, ">= 0.15.1 and < 0.19.0", override: true}
    ]
  end
end
