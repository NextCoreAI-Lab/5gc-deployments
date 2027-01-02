#!/usr/bin/env bash
# Safe Magma Docker AGW starter / health checker (v1.9.0).
#
# Design guarantees:
#   - Uses the actual deployment compose file /var/opt/magma/docker/docker-compose.yaml.
#   - Never runs `docker compose down`, never recreates already-running AGW containers
#     (preserves writable-layer patches such as pipelined classifier.py on stock OVS).
#   - Starts stopped-but-existing containers with `docker start`.
#   - Creates ONLY missing services via `up -d --no-deps` with an explicit 22-service list,
#     excluding `liagentd` (unconfigured, restart=no) and `waitForHealthyPods` (Compose v5
#     dependency gate that can stall `up -d` for many minutes).
#
# Usage:
#   sudo bash start_agw.sh              # start stopped/missing AGW services, then wait healthy
#   sudo bash start_agw.sh --check-only # read-only health status report (exit 1 if any not healthy)
set -euo pipefail

DOCKER_DIR="${DOCKER_DIR:-/var/opt/magma/docker}"
COMPOSE_FILE="$DOCKER_DIR/docker-compose.yaml"
ENV_FILE="$DOCKER_DIR/.env"
CHECK_ONLY=0
if [ "${1:-}" = "--check-only" ]; then
    CHECK_ONLY=1
fi

AGW_SERVICES=(
    magmad redis directoryd subscriberdb enodebd state policydb health monitord redirectd
    smsd control_proxy eventd ctraced oai_mme pipelined sessiond sctpd mobilityd connectiond
    envoy_controller td-agent-bit
)

log() { echo "[start_agw] $*"; }
die() { echo "[start_agw] ERROR: $*" >&2; exit 1; }

[ -f "$COMPOSE_FILE" ] || die "Missing $COMPOSE_FILE"

TO_START_EXISTING=()
TO_CREATE=()
declare -A STATUS_MAP=()

for svc in "${AGW_SERVICES[@]}"; do
    st=$(docker inspect -f '{{.State.Status}}' "$svc" 2>/dev/null | tr -d '[:space:]' || true)
    [ -n "$st" ] || st="missing"   # docker 28 emits a stray newline on stdout even on failure
    STATUS_MAP["$svc"]="$st"
    if [ "$st" != "running" ]; then
        if [ "$st" = "missing" ]; then
            TO_CREATE+=("$svc")
        else
            TO_START_EXISTING+=("$svc")
        fi
    fi
done

if [ "$CHECK_ONLY" -eq 1 ]; then
    NOT_HEALTHY=0
    for svc in "${AGW_SERVICES[@]}"; do
        h=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$svc" 2>/dev/null | tr -d '[:space:]' || true)
        [ -n "$h" ] || h="missing"
        printf "  %-20s %s\n" "$svc" "$h"
        [ "$h" = "healthy" ] || NOT_HEALTHY=1
    done
    exit "$NOT_HEALTHY"
fi

if [ "${#TO_START_EXISTING[@]}" -gt 0 ]; then
    log "Starting existing stopped containers with 'docker start' (no recreate): ${TO_START_EXISTING[*]}"
    docker start "${TO_START_EXISTING[@]}" >/dev/null
fi

if [ "${#TO_CREATE[@]}" -gt 0 ]; then
    log "Creating missing AGW services (--no-deps, excluding waitForHealthyPods/liagentd): ${TO_CREATE[*]}"
    (cd "$DOCKER_DIR" && docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up -d --no-deps "${TO_CREATE[@]}")
fi

log "Waiting for AGW containers to become healthy..."
PENDING=("${AGW_SERVICES[@]}")
for _ in $(seq 1 180); do
    NEXT=()
    for svc in "${PENDING[@]}"; do
        h=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$svc" 2>/dev/null | tr -d '[:space:]' || true)
        [ -n "$h" ] || h="missing"
        if [ "$h" != "healthy" ]; then
            NEXT+=("$svc")
        fi
    done
    PENDING=("${NEXT[@]}")
    if [ "${#PENDING[@]}" -eq 0 ]; then
        log "All ${#AGW_SERVICES[@]} core AGW services are healthy."
        exit 0
    fi
    sleep 2
done

die "Services not healthy after timeout: ${PENDING[*]}"
