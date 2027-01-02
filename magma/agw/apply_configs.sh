#!/usr/bin/env bash
# Idempotently apply AGW service override configs from ./configs/ to /var/opt/magma/configs/.
#
# Safety rules:
#   - Backs up changed target files before overwriting.
#   - Restarts ONLY containers whose override file actually changed (or all when --restart-all),
#     and ONLY via `docker restart` (never `docker compose up`, never recreate).
#   - Re-runs generate_oai_config.py before restarting oai_mme when mme.yml/spgw.yml changes.
#   - If s1ap_iface_name changed in mme.yml, restarts sctpd BEFORE oai_mme in safe order.
#   - Verifies stock-OVS classifier patch presence after pipelined restart and re-applies it if missing.
#
# Usage:
#   sudo bash apply_configs.sh              # apply changed files and restart affected services
#   sudo bash apply_configs.sh --restart-all # apply files and restart all config-bound services
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$SCRIPT_DIR/configs"
DEST_DIR="${AGW_CONFIG_DIR:-/var/opt/magma/configs}"
DOCKER_DIR="${DOCKER_DIR:-/var/opt/magma/docker}"
TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_DEST="$DEST_DIR/.backup_from_deploy_dir/$TS"

RESTART_ALL=0
if [ "${1:-}" = "--restart-all" ]; then
    RESTART_ALL=1
fi

log() { echo "[apply_configs] $*"; }
die() { echo "[apply_configs] ERROR: $*" >&2; exit 1; }

[ -d "$SRC_DIR" ] || die "Missing $SRC_DIR"
mkdir -p "$DEST_DIR" "$BACKUP_DEST"

FILES=(mme.yml pipelined.yml spgw.yml enodebd.yml control_proxy.yml)
CHANGED=()
S1AP_CHANGED=0

for f in "${FILES[@]}"; do
    src="$SRC_DIR/$f"
    dst="$DEST_DIR/$f"
    [ -f "$src" ] || { log "Skipping missing $src"; continue; }
    if [ -f "$dst" ] && cmp -s "$src" "$dst"; then
        log "Unchanged: $f"
        continue
    fi
    if [ -f "$dst" ]; then
        cp -a "$dst" "$BACKUP_DEST/$f"
        if [ "$f" = "mme.yml" ]; then
            old_s1ap=$(python3 -c 'import re,sys; m=re.search(r"(?m)^s1ap_iface_name:\s*[\"\x27]?([^\"\x27#\s]+)", open(sys.argv[1]).read()); print(m.group(1) if m else "")' "$dst")
            new_s1ap=$(python3 -c 'import re,sys; m=re.search(r"(?m)^s1ap_iface_name:\s*[\"\x27]?([^\"\x27#\s]+)", open(sys.argv[1]).read()); print(m.group(1) if m else "")' "$src")
            if [ "$old_s1ap" != "$new_s1ap" ]; then
                S1AP_CHANGED=1
            fi
        fi
    fi
    cp "$src" "$dst"
    chmod 644 "$dst"
    CHANGED+=("$f")
    log "Applied: $f -> $dst"
done

restart_and_wait() {
    local c="$1"
    docker inspect "$c" >/dev/null 2>&1 || { log "Container $c not found, skip restart."; return 0; }
    log "Restarting $c (docker restart only)..."
    docker restart "$c" >/dev/null
}

wait_healthy() {
    local c="$1" i h
    docker inspect "$c" >/dev/null 2>&1 || return 0
    for i in $(seq 1 120); do
        h=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null || echo unknown)
        if [ "$h" = "healthy" ] || [ "$h" = "running" ]; then
            log "$c is $h."
            return 0
        fi
        sleep 1
    done
    docker logs --tail 50 "$c" >&2 || true
    die "$c did not become healthy within 120s"
}

if [ "${#CHANGED[@]}" -eq 0 ] && [ "$RESTART_ALL" -eq 0 ]; then
    log "No config changes; no containers restarted."
    exit 0
fi

NEED_OAI_REGEN=0
NEED_MME_RESTART=0
NEED_PIP_RESTART=0
NEED_ENODEB_RESTART=0
NEED_PROXY_RESTART=0

for f in "${CHANGED[@]}"; do
    case "$f" in
        mme.yml) NEED_OAI_REGEN=1; NEED_MME_RESTART=1 ;;
        spgw.yml) NEED_OAI_REGEN=1; NEED_MME_RESTART=1 ;;
        pipelined.yml) NEED_PIP_RESTART=1 ;;
        enodebd.yml) NEED_ENODEB_RESTART=1 ;;
        control_proxy.yml) NEED_PROXY_RESTART=1 ;;
    esac
done

if [ "$RESTART_ALL" -eq 1 ]; then
    NEED_OAI_REGEN=1; NEED_MME_RESTART=1; NEED_PIP_RESTART=1; NEED_ENODEB_RESTART=1; NEED_PROXY_RESTART=1
fi

if [ "$NEED_OAI_REGEN" -eq 1 ]; then
    log "Regenerating mme.conf and spgw.conf via magmad..."
    docker exec magmad python3 /usr/local/bin/generate_oai_config.py >/dev/null
fi

if [ "$S1AP_CHANGED" -eq 1 ]; then
    log "s1ap_iface_name changed: restarting sctpd before oai_mme..."
    restart_and_wait sctpd
    wait_healthy sctpd
fi

if [ "$NEED_PROXY_RESTART" -eq 1 ]; then restart_and_wait control_proxy; fi
if [ "$NEED_PIP_RESTART" -eq 1 ]; then restart_and_wait pipelined; fi
if [ "$NEED_ENODEB_RESTART" -eq 1 ]; then restart_and_wait enodebd; fi
if [ "$NEED_MME_RESTART" -eq 1 ]; then restart_and_wait oai_mme; fi

for c in control_proxy pipelined enodebd oai_mme; do
    if [ "$c" = "control_proxy" ] && [ "$NEED_PROXY_RESTART" -ne 1 ]; then continue; fi
    if [ "$c" = "pipelined" ] && [ "$NEED_PIP_RESTART" -ne 1 ]; then continue; fi
    if [ "$c" = "enodebd" ] && [ "$NEED_ENODEB_RESTART" -ne 1 ]; then continue; fi
    if [ "$c" = "oai_mme" ] && [ "$NEED_MME_RESTART" -ne 1 ]; then continue; fi
    wait_healthy "$c"
done

# Safety net: ensure pipelined classifier.py stock-OVS compatibility patch is still present
PATCH_SCRIPT="$SCRIPT_DIR/../tests/ueransim/scripts/patch_pipelined_stock_ovs.py"
if [ -f "$PATCH_SCRIPT" ]; then
    if ! docker exec pipelined grep -q "stock OVS lacks Magma qfi OXM field" /usr/local/lib/python3.8/dist-packages/magma/pipelined/app/classifier.py 2>/dev/null; then
        log "pipelined classifier.py stock-OVS patch missing; applying idempotent patch script..."
        python3 "$PATCH_SCRIPT"
        restart_and_wait pipelined
        wait_healthy pipelined
    fi
fi

log "Done."
