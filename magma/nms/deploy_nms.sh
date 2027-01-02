#!/usr/bin/env bash
# NMS (Network Management System, project 'magmalte') deployment helper.
#
# Key design point:
#   Uses ONLY the single complete docker-compose.yml in this directory (no override files;
#   local overrides are already merged into it). Source bind mounts point to absolute NMS_SRC
#   (/root/5gc/magma/nms/{api,...}) and certs to MAGMA_SRC/.cache/test_certs, matching live containers.
#   The compose files under NMS_SRC itself are left untouched.
#
#   - Default mode: report status; if magmalte is already healthy, do nothing.
#   - --up: start missing/stopped services only (never recreates healthy running NMS).
#   - --force-recreate: ONLY recreates the NMS services (magmalte, nginx-proxy, postgres) in project
#     'magmalte' (never project 'magma' or 'agw'), after explicit user request.
#
# Usage:
#   bash deploy_nms.sh                     # status check (read-only)
#   sudo bash deploy_nms.sh --up           # start NMS if not running (no recreate of healthy NMS)
#   sudo bash deploy_nms.sh --force-recreate # force recreate NMS containers from NMS_SRC build
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NMS_SRC="${NMS_SRC:-/root/5gc/magma/nms}"
ACTION="status"
if [ "${1:-}" = "--up" ]; then
    ACTION="up"
elif [ "${1:-}" = "--force-recreate" ]; then
    ACTION="force-recreate"
fi

log() { echo "[deploy_nms] $*"; }
die() { echo "[deploy_nms] ERROR: $*" >&2; exit 1; }

COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"
ENV_FILE="$SCRIPT_DIR/.env"
[ -f "$COMPOSE_FILE" ] || die "Missing complete compose file $COMPOSE_FILE"
[ -f "$ENV_FILE" ] || die "Missing $ENV_FILE"

# Single complete compose file from THIS directory (never reads NMS_SRC compose/override files).
COMPOSE=(docker compose --project-directory "$SCRIPT_DIR" --env-file "$ENV_FILE" -f "$COMPOSE_FILE")

SERVICES=(magmalte nginx-proxy postgres)

print_status() {
    for s in "${SERVICES[@]}"; do
        cid=$("${COMPOSE[@]}" ps -q "$s" 2>/dev/null || true)
        if [ -z "$cid" ]; then
            printf "  %-16s %s\n" "$s" "NOT CREATED"
        else
            printf "  %-16s %s\n" "$s" "$(docker inspect -f '{{.State.Status}}{{if .State.Health}} ({{.State.Health.Status}}){{end}}' "$cid")"
        fi
    done
}

echo "=== NMS status (compose: $COMPOSE_FILE, NMS_SRC=$NMS_SRC) ==="
print_status

# Check whether magmalte is already healthy
M_ID=$("${COMPOSE[@]}" ps -q magmalte 2>/dev/null || true)
M_HEALTH="missing"
if [ -n "$M_ID" ]; then
    M_HEALTH=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$M_ID")
fi

if [ "$ACTION" = "status" ]; then
    if [ "$M_HEALTH" = "healthy" ]; then
        log "NMS is already healthy; no action taken."
        exit 0
    fi
    log "NMS magmalte health: $M_HEALTH. Run with --up to start."
    exit 1
fi

if [ "$ACTION" = "up" ] && [ "$M_HEALTH" = "healthy" ]; then
    # Ensure postgres and nginx-proxy are running too (start stopped existing ones without recreate)
    for s in postgres nginx-proxy; do
        cid=$("${COMPOSE[@]}" ps -q "$s" 2>/dev/null || true)
        if [ -n "$cid" ]; then
            st=$(docker inspect -f '{{.State.Status}}' "$cid")
            if [ "$st" != "running" ]; then
                docker start "$cid" >/dev/null
            fi
        fi
    done
    log "NMS magmalte already healthy; nothing recreated."
    exit 0
fi

# Verify bind-mount source safety for existing magmalte container before touching it
if [ -n "$M_ID" ] && [ "$ACTION" = "up" ]; then
    MOUNT_SRCS=$(docker inspect -f '{{range .Mounts}}{{.Source}} {{end}}' "$M_ID" 2>/dev/null || true)
    log "Existing magmalte mounts: $MOUNT_SRCS"
    case "$MOUNT_SRCS" in
        *"$NMS_SRC/api"*) ;;
        *) die "Existing magmalte container bind-mounts differ from $NMS_SRC (mounts: $MOUNT_SRCS). Refusing to recreate implicitly; run --force-recreate only if intentional." ;;
    esac
fi

if [ "$ACTION" = "force-recreate" ]; then
    log "Force recreating ONLY NMS project 'magmalte' services (magmalte, nginx-proxy, postgres)..."
    "${COMPOSE[@]}" up -d --no-deps --force-recreate "${SERVICES[@]}"
else
    # Start only non-running services; create missing ones without touching running ones
    MISSING=()
    for s in "${SERVICES[@]}"; do
        cid=$("${COMPOSE[@]}" ps -q "$s" 2>/dev/null || true)
        if [ -z "$cid" ]; then
            MISSING+=("$s")
        else
            st=$(docker inspect -f '{{.State.Status}}' "$cid")
            [ "$st" = "running" ] || docker start "$cid" >/dev/null
        fi
    done
    if [ "${#MISSING[@]}" -gt 0 ]; then
        log "Creating missing NMS services: ${MISSING[*]}"
        "${COMPOSE[@]}" up -d --no-deps "${MISSING[@]}"
    fi
fi

log "Waiting for magmalte container to become healthy (can take 1-3 min on cold start)..."
for i in $(seq 1 180); do
    M_ID=$("${COMPOSE[@]}" ps -q magmalte 2>/dev/null || true)
    if [ -n "$M_ID" ]; then
        M_HEALTH=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$M_ID")
        if [ "$M_HEALTH" = "healthy" ]; then
            log "NMS is healthy. Access: https://magma-test.localhost/nms"
            exit 0
        fi
    fi
    sleep 2
done

die "magmalte did not become healthy in time"
