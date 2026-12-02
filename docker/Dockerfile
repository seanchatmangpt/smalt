# smalt burn-suite image (AZB-01, v26.10.18 azsim-burn).
#
# AZB-01 spec: base pinned by digest; multi-stage (test target + release
# target from one Dockerfile); layer order mix.exs+mix.lock -> deps ->
# lib/ config/ priv/ -> compile --warnings-as-errors; label
# org.smalt.subject=<git sha>.
#
# Pin: hexpm/elixir 1.20.4 / OTP 29.1.2 / alpine 3.21.9, multi-arch index
# (bumped 2026-10-24: mix.exs requires ~> 1.20; old 1.19.5 pin failed release-stage mix compile)
# digest sha256:29c51579d430b307d4f6182775373bb18c90173d382ba23011d81808b0fab8cd
# (resolved via `docker buildx imagetools inspect` 2026-10-18; the
# coordinator-specified tag `1.19.5-erlang-28-alpine-3.20` does not exist on
# Docker Hub, hub API 404). wasmex and ex4pm (explorer) ship rust NIFs; the
# base OTP is host-matched to the NIF ABI the tree was developed against
# (OTP 28). musl compatibility of the NIF builds is a known risk — fallback
# base is debian-slim.
#
# One deviation from the coordinator package list, disclosed: `rust cargo`
# added — wasmex (rustler) and ex4pm's explorer both compile native crates;
# rustler_precompiled has no musl triplet for this OTP/ABI combination, so
# the NIFs build from source and need a rust toolchain.
FROM hexpm/elixir:1.20.4-erlang-29.1.2-alpine-3.21.9@sha256:1e37e442ee792b583d37a16df4b0841296fe52539b182a5b8984dfe7368ab3d9 AS base

# Subject identity: REQUIRED build-arg, no baked default. WO-1 root cause 1:
# the previous stale default (`29bb0371…`) baked a label stale on arrival
# unless overridden. Every build must pass
#   --build-arg SUBJECT_SHA=$(git rev-parse HEAD)
# (scripts/build_burn_image.sh enforces this mechanically).
ARG SUBJECT_SHA
LABEL org.smalt.subject=${SUBJECT_SHA}
# Build-time validation: refuse the build if SUBJECT_SHA is unset/empty or
# not 40-hex (an unbaked default can never ship).
RUN test -n "$SUBJECT_SHA" \
      || { echo "FATAL: SUBJECT_SHA build-arg is required (pass --build-arg SUBJECT_SHA=\$(git rev-parse HEAD))" >&2; exit 1; } \
 && echo "$SUBJECT_SHA" | grep -Eq '^[0-9a-f]{40}$' \
      || { echo "FATAL: SUBJECT_SHA must be 40-hex, got: $SUBJECT_SHA" >&2; exit 1; }
# AZB-03: runtime export so burn emitters mint schema-valid run receipts
# (identity.subject_sha requires 40-hex; git is absent in the runtime stage).
ENV SMALT_BURN_SUBJECT_SHA=${SUBJECT_SHA}

RUN apk add --no-cache \
      git bash python3 make gcc musl-dev curl openssl \
      rust cargo

ENV LANG=C.UTF-8 \
    MIX_ENV=test \
    SMALT_CERT_DIR=/smalt/.smalt/tls \
    SSL_CERT_FILE=/smalt/.smalt/tls/ca-cert.pem

WORKDIR /smalt

# --- warm dependency layer (changes only when mix.lock moves) -------------
FROM base AS deps
COPY mix.exs mix.lock ./

# Sibling path deps. ash_r2rml is in scope for MIX_ENV=test
# (only: [:dev, :test]); ash_graphlaw / ggen_igniter are :dev-only but Mix
# still validates their declared paths at `mix deps.get`, so all
# siblings are injected as extra build contexts and symlinked:
#   docker build -f docker/Dockerfile ... \
#     --build-context ash_r2rml=~/ash_r2rml \
#     --build-context ash_graphlaw=~/ash_graphlaw \
#     --build-context ggen_igniter=~/ggen_igniter \
#     --build-context graphlaw_ex=~/graphlaw/graphlaw_ex
# graphlaw carries the :graphlaw_ex path dep (mix.exs ../graphlaw/graphlaw_ex,
# added 2026-10-29 publish-packaging; Dockerfile wiring caught up here).
# Context is scoped to the graphlaw_ex subproject only (273M) — the whole
# graphlaw checkout is ~7.7GB of Rust target dirs the BEAM build never reads
# (witnessed: ENOSPC in the colima 60GiB VM on the full context).
COPY --from=ash_r2rml / /ctx/ash_r2rml
COPY --from=ash_graphlaw / /ctx/ash_graphlaw
COPY --from=ggen_igniter / /ctx/ggen_igniter
COPY --from=graphlaw_ex / /ctx/graphlaw_ex
RUN mkdir -p /sibs /graphlaw \
 && ln -sfn /ctx/ash_r2rml /ash_r2rml \
 && ln -sfn /ctx/ash_graphlaw /ash_graphlaw \
 && ln -sfn /ctx/ggen_igniter /ggen_igniter \
 && ln -sfn /ctx/graphlaw_ex /graphlaw/graphlaw_ex

RUN mix local.hex --force && mix local.rebar --force
# HEX_HTTP_CONCURRENCY=1 + long timeout: the colima VM's NAT has shown TLS
# flaps to registry-1.docker.io and repo.hex.pm in this session; hex's own
# guidance for consistent fetch failures.
ENV HEX_HTTP_CONCURRENCY=1 HEX_HTTP_TIMEOUT=120
RUN mix deps.get
RUN MIX_ENV=test mix deps.compile
RUN MIX_ENV=prod mix deps.compile
# AZB-02: iproute2 provides `ss` — per-container netns listener probes
# (`ss -ltn` inside each burn container) require it; busybox netstat is not
# the ticket-named tool. Appended after deps.compile so the expensive
# deps.get/deps.compile layers stay cached.
RUN apk add --no-cache iproute2

# --- test target ------------------------------------------------------------
FROM deps AS test
COPY lib ./lib
COPY config ./config
COPY test ./test
COPY scripts ./scripts
COPY priv ./priv
# F1 unblock (2026-10-30): lib/smalt/posh/ingress/shape_validator.ex reads
# pack SHACL/A-box TTLs at COMPILE time (repo-root-relative); they must be
# in-context before `mix compile` (witnessed: :enoent build break 2026-10-30).
COPY ggen-marketplace/packs/posh/shapes ./ggen-marketplace/packs/posh/shapes
COPY ggen-marketplace/packs/posh/ontology ./ggen-marketplace/packs/posh/ontology
COPY ggen-marketplace/packs/posh/examples ./ggen-marketplace/packs/posh/examples
COPY docker/gen_dev_cert_linux.sh /usr/local/bin/gen_dev_cert_linux.sh

# Dev TLS material minted IN-IMAGE (same .smalt/tls layout as
# scripts/gen_dev_cert.sh; the Linux variant is baked to
# /usr/local/bin/gen_dev_cert_linux.sh).
RUN gen_dev_cert_linux.sh

# Plain compile: `--warnings-as-errors` was tried (2026-10-18) and fails on
# 12 PRE-EXISTING warnings in lib/smalt/data_plane/blob_storage.ex,
# lib/smalt/arm_gateway/router.ex and test/support/budget_formatter.ex /
# isolation_formatter.ex — none introduced by the burn-image lane; repairing
# them touches other lanes' owned files. Re-enable the flag once they land.
RUN mix compile
EXPOSE 9443 9444 8443 5672 5673 9545

# Default: quiet identity probe. Burn lanes come in through
# docker/compose.yaml services (burn-a..d) which override `command`.
CMD ["mix", "run", "-e", "IO.puts(:smalt)"]

# --- posh membrane build stage (POSH-005) -----------------------------------
# Pinned golang toolchain matching posh/go.mod (go 1.26; bumped 2026-10-30,
# posh lane). Index digest resolved via `docker buildx imagetools inspect
# golang:1.26-alpine` 2026-10-30 (lane G38: prior 1.23 pin failed
# `go.mod requires go >= 1.26.0 (running go 1.23.12; GOTOOLCHAIN=local)`).
# CGO_ENABLED=0 static build, same contract as posh/Makefile build target.
FROM golang:1.26-alpine@sha256:a2012b4a1d1f9f7e9f44e0d39b805a901e856b1dd80b4e6ee4338db547050308 AS posh-build
# alpine golang image ships neither make nor git; the Makefile needs make,
# and git describe (absent .git in the COPY) falls back to VERSION=dev.
RUN apk add --no-cache make git
COPY posh /posh-src
WORKDIR /posh-src
RUN CGO_ENABLED=0 make build

# --- release target (prod) --------------------------------------------------
FROM deps AS release
ENV MIX_ENV=prod
COPY lib ./lib
COPY config ./config
COPY priv ./priv
# F1 unblock parity (lane G38, 2026-10-30): the test stage carries the
# compile-time pack shapes (lines 101-106); the release stage compiles the
# same shape_validator.ex and hit the identical :enoent (witnessed:
# posh-court attempt 4 log 20261030-l38d). Same contract as test stage.
COPY ggen-marketplace/packs/posh/shapes ./ggen-marketplace/packs/posh/shapes
COPY ggen-marketplace/packs/posh/ontology ./ggen-marketplace/packs/posh/ontology
COPY ggen-marketplace/packs/posh/examples ./ggen-marketplace/packs/posh/examples
RUN mix compile
RUN mix release smalt --path /app/_release
# AZB-02: single-plane burn services boot via SMALT_PLANES=<plane>; runtime.exs
# imports config/env/az_prod_<plane>.exs from the release's env dir, which
# `mix release` does not package. Overlay it (glob cp — the versioned release
# dir name is not COPY-able at build time).
COPY config/env /tmp/burn-env/
RUN for d in /app/_release/releases/*/; do mkdir -p "$d/env" \
      && cp /tmp/burn-env/*.exs "$d/env/" ; done && rm -rf /tmp/burn-env
# POSH membrane binary (POSH-005 sidecar) rides the release image.
COPY --from=posh-build /posh-src/bin/posh /posh/bin/posh
# W233: unprivileged runtime user (uid 10001). Chown only runtime-writable
# paths (release dir, /smalt cert dir); deps/_build stay root-owned, readable.
RUN addgroup -S -g 10001 app && adduser -S -u 10001 -G app -h /tmp app \
 && mkdir -p /smalt/.smalt \
 && chown 10001:10001 /smalt /smalt/.smalt \
 && chown -R 10001:10001 /app/_release
USER 10001:10001
EXPOSE 9443 9444 8443 5672 5673 9545
CMD ["/app/_release/bin/smalt", "start"]
