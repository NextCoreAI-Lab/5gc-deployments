#!/usr/bin/env bash
# Orchestrator (Orc8r) local Docker deployment / status helper (Magma v1.9.0).
#
# Safety rules:
#   - Default mode is STATUS-ONLY when Orc8r containers are already running: it never recreates
#     running cloud containers and never runs `docker compose down` or `--remove-orphans`.
#   - Uses ONLY the single complete docker-compose.yml in this directory (no override files,
#     no dependency on source-tree docker-compose.yml / metrics.yml / override.yml).
#     All bind mounts inside it are absolute (${MAGMA_SRC}-based), independent of $PWD.
#   - Uses prebuilt controller/nginx:1.9.0 images (no source build); fluentd builds offline from ./fluentd.
#
# Usage:
#   bash deploy_orc8r.sh            # report status of Orc8r compose services (read-only)
#   sudo bash deploy_orc8r.sh --up  # start missing Orc8r services (--no-deps, skips one-shot 'test')
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export ORC8R_DEPLOY_DIR="${ORC8R_DEPLOY_DIR:-$SCRIPT_DIR}"
export MAGMA_SRC="${MAGMA_SRC:-/root/5gc/magma}"
COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"
ENV_FILE="$SCRIPT_DIR/.env"

DO_UP=0
ALL_OPTIONAL=0
for arg in "$@"; do
    case "$arg" in
        --up) DO_UP=1 ;;
        --all-optional) ALL_OPTIONAL=1 ;;
        *) echo "Unknown argument: $arg (use --up or --all-optional)" >&2; exit 1 ;;
    esac
done

[ -f "$COMPOSE_FILE" ] || { echo "Missing $COMPOSE_FILE" >&2; exit 1; }
[ -f "$ENV_FILE" ] || { echo "Missing $ENV_FILE" >&2; exit 1; }

# Single complete compose file; COMPOSE_FILE in .env is also docker-compose.yml (no overrides).
COMPOSE=(docker compose --project-directory "$SCRIPT_DIR" --env-file "$ENV_FILE" -f "$COMPOSE_FILE")

# Ensure local dev domain names resolve to 127.0.0.1 (AGW control_proxy & browsers use these)
ensure_host_entry() {
    local domain="$1"
    if ! grep -qE "[[:space:]]${domain}([[:space:]]|$)" /etc/hosts 2>/dev/null; then
        echo "127.0.0.1 $domain" >> /etc/hosts
        echo "Added '$domain' -> 127.0.0.1 in /etc/hosts"
    fi
}
if [ "$(id -u)" -eq 0 ]; then
    ensure_host_entry controller.magma.test
    ensure_host_entry bootstrapper-controller.magma.test
    ensure_host_entry fluentd.magma.test
fi

cd "$SCRIPT_DIR"

# Default scope: the explicit 11 long-running services used by this deployment.
# Never included by default:
#   - test (one-shot compose runner, normally Exited(0); intentionally never started here)
#   - user-grafana, prometheus-configurer, alertmanager-configurer (not enabled in this deployment;
#     running *-configurer would overwrite prometheus/alertmanager configs in metrics-configs!)
SERVICES=(alertmanager controller elasticsearch fluentd kibana maria nginx postgres postgres_test prometheus prometheus-cache)
if [ "$ALL_OPTIONAL" -eq 1 ]; then
    SERVICES+=(user-grafana prometheus-configurer alertmanager-configurer)
fi

echo "=== Orchestrator services status (project: orc8r, compose: $COMPOSE_FILE) ==="
NOT_RUNNING=0
for s in "${SERVICES[@]}"; do
    cid=$("${COMPOSE[@]}" ps -q "$s" 2>/dev/null || true)
    if [ -z "$cid" ]; then
        printf "  %-20s %s\n" "$s" "NOT CREATED"
        NOT_RUNNING=1
        continue
    fi
    st=$(docker inspect -f '{{.State.Status}}{{if .State.Health}} ({{.State.Health.Status}}){{end}}' "$cid" 2>/dev/null || echo unknown)
    printf "  %-20s %s\n" "$s" "$st"
    case "$st" in
        running*) ;;
        *) NOT_RUNNING=1 ;;
    esac
done

if [ "$DO_UP" -eq 0 ]; then
    if [ "$NOT_RUNNING" -ne 0 ]; then
        echo "Some services are not running. Run 'sudo bash $0 --up' to start missing ones."
    fi
    exit 0
fi

# --up: create/start ONLY non-running services via --no-deps so running ones are NOT recreated.
START_LIST=()
for s in "${SERVICES[@]}"; do
    cid=$("${COMPOSE[@]}" ps -q "$s" 2>/dev/null || true)
    if [ -z "$cid" ]; then
        START_LIST+=("$s")
    else
        st=$(docker inspect -f '{{.State.Status}}' "$cid" 2>/dev/null || echo unknown)
        if [ "$st" != "running" ]; then
            echo "Starting existing stopped container for $s with docker start..."
            docker start "$cid" >/dev/null
        fi
    fi
done

if [ "${#START_LIST[@]}" -gt 0 ]; then
    echo "Creating missing services with --no-deps: ${START_LIST[*]}"
    "${COMPOSE[@]}" up -d --no-deps "${START_LIST[@]}"
fi

echo "Orchestrator services are running. NMS/AGW control channels: controller.magma.test:7443 (proxied via nginx 443)."
