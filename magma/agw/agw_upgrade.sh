#!/usr/bin/env bash
# Hardened replacement for /var/opt/magma/docker/agw_upgrade.sh (Magma v1.9.0 Docker AGW).
# Verbatim upstream original is archived at ./official/agw_upgrade.sh (reference only, never run on this host).
# - Never pulls from remote registry (avoids daemon direct-pull stalls on preloaded images).
# - Never stops unrelated containers (e.g. Orc8r, NMS, other test cores).
# - Never prunes images or containers.
# - Uses --no-deps with explicit 22-service list (skips liagentd and waitForHealthyPods).
# Note: When docker-compose.yaml or .env itself changed, `up -d --no-deps` may recreate affected
# containers. If pipelined is recreated, re-run tests/ueransim/scripts/patch_pipelined_stock_ovs.py.
set -uo pipefail

DOCKER_DIR="${DOCKER_DIR:-/var/opt/magma/docker}"
cd "$DOCKER_DIR" || exit 1

if pidof -o %PPID -x "$(basename "$0")" >/dev/null 2>&1; then
    echo "Upgrade process already running"
    exit 0
fi

if [ -f "$DOCKER_DIR/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    . "$DOCKER_DIR/.env"
    set +a
fi

CONFIG=$(docker compose --compatibility -f "$DOCKER_DIR/docker-compose.yaml" config 2>/dev/null || true)
if [ -z "$CONFIG" ]; then
    echo "docker-compose.yaml is not valid"
    exit 1
fi

echo "Using preloaded local images (skip docker compose pull)"

AGW_SERVICES=(
    magmad redis directoryd subscriberdb enodebd state policydb health monitord redirectd
    smsd control_proxy eventd ctraced oai_mme pipelined sessiond sctpd mobilityd connectiond
    envoy_controller td-agent-bit
)

timeout 300 docker compose --compatibility -f "$DOCKER_DIR/docker-compose.yaml" up -d --no-deps "${AGW_SERVICES[@]}" || true

# Restore stock-OVS compatibility patch if pipelined was recreated
PATCH_SCRIPT="${MAGMA_DEPLOY_DIR:-/root/5gc/Auto5GC/5gc-deployments/magma}/tests/ueransim/scripts/patch_pipelined_stock_ovs.py"
if [ -f "$PATCH_SCRIPT" ]; then
    if ! docker exec pipelined grep -q "stock OVS lacks Magma qfi OXM field" /usr/local/lib/python3.8/dist-packages/magma/pipelined/app/classifier.py 2>/dev/null; then
        echo "Re-applying pipelined stock-OVS patch after container recreation..."
        python3 "$PATCH_SCRIPT" && docker restart pipelined >/dev/null || true
    fi
fi
