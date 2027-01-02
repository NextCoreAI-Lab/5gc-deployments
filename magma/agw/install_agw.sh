#!/usr/bin/env bash
# Safe Docker AGW installer / initializer for Magma v1.9.0 on Ubuntu 22.04.
#
# Safe replacement for upstream lte/gateway/deploy/agw_install_docker.sh
# (verbatim official archived in ./official/agw_install_docker.sh; do not run it on this host).
# NEVER does any of the destructive things upstream v1.8 script does:
#   - NO `rm -rf /opt/magma/` or git clone over existing directories
#   - NO GRUB changes (`net.ifnames=0 biosdevname=0`), NO netplan rewriting, NO network renames
#   - NO `apt purge unattended-upgrades`, NO kernel package holds
#   - NO docker daemon restart, NO /etc/docker/daemon.json changes
#   - NO `docker compose down`, NO global `docker stop`, NO prune
#   - Does NOT touch FlClash processes/config/policy routing rules
#
# What it does (idempotent):
#   1. Verifies root, docker CLI + `docker compose` plugin, and OVS tools (optionally installs OVS via apt).
#   2. Creates required host directories and ensures bind-mount targets exist
#      (/var/opt/magma/{configs,certs,tmp,docker,fluent-bit}, /etc/magma/templates, /etc/snowflake, /etc/openvswitch).
#   3. On a FRESH host (no /etc/magma/magmad.yml), seeds default configs and templates from $MAGMA_SRC
#      (default /root/5gc/magma v1.9.0 matching IMAGE_VERSION, fallback /opt/magma), sets magmad.yml init_system: docker.
#      On an already-configured host, NEVER overwrites /etc/magma defaults.
#   4. Copies this directory's complete docker-compose.yaml (no overrides) and .env into
#      /var/opt/magma/docker/ ONLY if missing (or with --sync-compose).
#   5. Installs hardened agw_upgrade.sh to /var/opt/magma/docker/agw_upgrade.sh.
#   6. Checks required local images are loaded (use --pull to pull missing ones explicitly).
#   7. Checks rootCA.pem exists (or pass --install-dev-certs on a dev host paired with local Orc8r).
#   8. Ensures kernel modules (openvswitch/gtp/udp_tunnel/sctp), ip_forward/max_map_count sysctl,
#      and stock-OVS netdev bridges/ports (gtp_br0, uplink_br0, gtp0, mtr0 10.1.0.1, patch/dhcp0, etc.).
#   9. Applies ./configs/ overrides via apply_configs.sh and starts AGW via start_agw.sh.
#  10. Installs magma-ran-bridge.service for RAN control-plane bridge br-ran persistence.
#
# Usage:
#   sudo bash install_agw.sh [--pull] [--sync-compose] [--install-dev-certs]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAGMA_ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MAGMA_SRC="${MAGMA_SRC:-/root/5gc/magma}"
DOCKER_DIR="/var/opt/magma/docker"
CONFIGS_DIR="/var/opt/magma/configs"

PULL=0
SYNC_COMPOSE=0
INSTALL_DEV_CERTS=0

while [ $# -gt 0 ]; do
    case "$1" in
        --pull) PULL=1; shift ;;
        --sync-compose) SYNC_COMPOSE=1; shift ;;
        --install-dev-certs) INSTALL_DEV_CERTS=1; shift ;;
        -h|--help) sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

log() { echo "[install_agw] $*"; }
die() { echo "[install_agw] ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Must run as root"

# 1. Prerequisites
command -v docker >/dev/null 2>&1 || die "docker CLI not found. Install Docker CE first (do not use docker.io/docker-compose v1)."
docker compose version >/dev/null 2>&1 || die "'docker compose' plugin not found. Install docker-compose-plugin."

if ! command -v ovs-vsctl >/dev/null 2>&1; then
    log "OVS tools missing; installing openvswitch-switch..."
    apt-get update -y && DEBIAN_FRONTEND=noninteractive apt-get install -y openvswitch-switch openvswitch-common
fi

if [ ! -d "$MAGMA_SRC/lte/gateway/configs" ]; then
    if [ -d "/opt/magma/lte/gateway/configs" ]; then
        MAGMA_SRC="/opt/magma"
        log "WARNING: fallback MAGMA_SRC=/opt/magma may not match IMAGE_VERSION (check git describe); prefer v1.9.0 source tree."
    else
        die "Magma source configs not found under $MAGMA_SRC (set MAGMA_SRC=/path/to/magma)."
    fi
fi
log "Using MAGMA_SRC=$MAGMA_SRC"

# 2. Directories (bind-mount targets required by docker-compose.yaml)
mkdir -p /var/opt/magma/{configs,certs,tmp,docker,fluent-bit} \
         /etc/magma/templates /etc/snowflake /etc/openvswitch /var/log/magma
chmod 0755 /var/opt/magma /var/opt/magma/configs /var/opt/magma/tmp

# 3. Default /etc/magma configs & templates (fresh host only)
if [ ! -f /etc/magma/magmad.yml ]; then
    log "Fresh host detected: seeding /etc/magma from $MAGMA_SRC..."
    cp -r "$MAGMA_SRC/lte/gateway/configs/." /etc/magma/
    if [ -d "$MAGMA_SRC/orc8r/gateway/configs/templates" ]; then
        cp -r "$MAGMA_SRC/orc8r/gateway/configs/templates/." /etc/magma/templates/
    else
        die "Missing templates dir in MAGMA_SRC/orc8r/gateway/configs/templates"
    fi
    sed -i 's/init_system: systemd/init_system: docker/' /etc/magma/magmad.yml
    if [ -f /etc/magma/pipelined.yml_prod ]; then
        cp -f /etc/magma/pipelined.yml_prod /etc/magma/pipelined.yml
    fi
else
    log "/etc/magma already initialized; leaving existing default configs untouched."
fi

# 4. docker-compose.yaml and .env
[ -f "$SCRIPT_DIR/docker-compose.yaml" ] || die "Missing complete compose template $SCRIPT_DIR/docker-compose.yaml"
if [ ! -f "$DOCKER_DIR/docker-compose.yaml" ] || [ "$SYNC_COMPOSE" -eq 1 ]; then
    # Always deploy THIS directory's complete standalone compose file (never fetch compose from MAGMA_SRC or overrides).
    cp "$SCRIPT_DIR/docker-compose.yaml" "$DOCKER_DIR/docker-compose.yaml"
    log "Copied $SCRIPT_DIR/docker-compose.yaml -> $DOCKER_DIR/docker-compose.yaml"
else
    log "Existing $DOCKER_DIR/docker-compose.yaml kept (pass --sync-compose to replace from $SCRIPT_DIR/docker-compose.yaml)."
fi

if [ ! -f "$DOCKER_DIR/.env" ] || [ "$SYNC_COMPOSE" -eq 1 ]; then
    cp "$SCRIPT_DIR/.env" "$DOCKER_DIR/.env"
    chmod 0400 "$DOCKER_DIR/.env"
    log "Copied .env -> $DOCKER_DIR/.env"
else
    log "Existing $DOCKER_DIR/.env kept."
fi

# 5. Hardened agw_upgrade.sh
cp "$SCRIPT_DIR/agw_upgrade.sh" "$DOCKER_DIR/agw_upgrade.sh"
chmod 0755 "$DOCKER_DIR/agw_upgrade.sh"
log "Installed hardened agw_upgrade.sh."

# 6. Check local images
# shellcheck disable=SC1091
source "$DOCKER_DIR/.env"
MISSING_IMGS=()
for img in \
    "${DOCKER_REGISTRY}agw_gateway_c${OPTIONAL_ARCH_POSTFIX:-}:${IMAGE_VERSION}" \
    "${DOCKER_REGISTRY}agw_gateway_python${OPTIONAL_ARCH_POSTFIX:-}:${IMAGE_VERSION}" \
    "${DOCKER_REGISTRY}gateway_go${OPTIONAL_ARCH_POSTFIX:-}:${IMAGE_VERSION}"; do
    if ! docker image inspect "$img" >/dev/null 2>&1; then
        MISSING_IMGS+=("$img")
    fi
done
if [ "${#MISSING_IMGS[@]}" -gt 0 ]; then
    if [ "$PULL" -eq 1 ]; then
        log "Pulling missing images: ${MISSING_IMGS[*]}"
        docker pull "${MISSING_IMGS[@]}" 2>/dev/null || for i in "${MISSING_IMGS[@]}"; do docker pull "$i"; done
    else
        die "Missing local images: ${MISSING_IMGS[*]}. Load them with 'docker load' first, or re-run with --pull."
    fi
else
    log "All 3 required AGW base images present locally."
fi

# 7. Certificates
if [ ! -f /var/opt/magma/certs/rootCA.pem ]; then
    if [ "$INSTALL_DEV_CERTS" -eq 1 ]; then
        CERT_SRC="${MAGMA_SRC}/.cache/test_certs"
        [ -f "$CERT_SRC/rootCA.pem" ] || die "Dev test_certs not found at $CERT_SRC"
        cp "$CERT_SRC/rootCA.pem" "$CERT_SRC/controller.key" "$CERT_SRC/controller.crt" /var/opt/magma/certs/ 2>/dev/null || \
            cp "$CERT_SRC/rootCA.pem" /var/opt/magma/certs/
        log "Installed dev rootCA.pem (note: controller.key/crt must match your Orchestrator rootCA)."
    else
        die "Missing /var/opt/magma/certs/rootCA.pem. Copy rootCA.pem (and controller.key/controller.crt for control_proxy) from your Orchestrator into /var/opt/magma/certs/, or pass --install-dev-certs for local dev Orc8r."
    fi
else
    log "rootCA.pem present."
fi

# 8. Host kernel modules, sysctl and OVS bridges/ports (idempotent, stock-OVS safe)
log "Ensuring kernel modules (openvswitch, gtp, udp_tunnel, sctp) and sysctl settings..."
for mod in openvswitch gtp udp_tunnel sctp; do
    modprobe "$mod" 2>/dev/null || true
done
cat > /etc/modules-load.d/magma-agw.conf <<'EOF'
openvswitch
gtp
udp_tunnel
sctp
EOF
cat > /etc/sysctl.d/99-magma-local.conf <<'EOF'
net.ipv4.ip_forward=1
vm.max_map_count=262144
EOF
sysctl -w net.ipv4.ip_forward=1 >/dev/null || true
sysctl -w vm.max_map_count=262144 >/dev/null || true
systemctl enable --now openvswitch-switch >/dev/null 2>&1 || true

log "Ensuring OVS bridges (netdev datapath) and required internal/tunnel ports exist..."
ovs-vsctl --may-exist add-br gtp_br0
ovs-vsctl --may-exist add-br uplink_br0
# Stock Ubuntu OVS 2.17 uses userspace datapath (netdev) for GTP-U; never add physical NICs to these bridges.
ovs-vsctl set bridge gtp_br0 datapath_type=netdev
ovs-vsctl set bridge uplink_br0 datapath_type=netdev

# gtp0: flow-keyed vxlan on ofport 32768 satisfies pipelined port lookups on stock OVS without binding UDP 2152 tnl/ports.
if ! ovs-vsctl list-ports gtp_br0 | grep -qx gtp0; then
    ovs-vsctl add-port gtp_br0 gtp0 \
        -- set interface gtp0 type=vxlan options:remote_ip=flow options:key=flow ofport_request=32768
fi
ip link set gtp0 up 2>/dev/null || true

ensure_ovs_internal_port() {
    local br="$1" port="$2" ofport="$3"
    if ! ovs-vsctl list-ports "$br" | grep -qx "$port"; then
        ovs-vsctl add-port "$br" "$port" -- set interface "$port" type=internal ofport_request="$ofport"
    fi
    ip link set "$port" up 2>/dev/null || true
}
ensure_ovs_internal_port gtp_br0 mtr0 15577
ensure_ovs_internal_port gtp_br0 ipfix0 15578
ensure_ovs_internal_port gtp_br0 li_port 15579
ensure_ovs_internal_port uplink_br0 dhcp0 3

# Default UE gateway address on gtp_br0 (pipelined downlink_ip_address / bridge_ip_address)
UE_GW_CIDR="${UE_GW_CIDR:-10.60.0.1/24}"
ip addr replace "$UE_GW_CIDR" dev gtp_br0
if ! ip -4 -o addr show dev mtr0 2>/dev/null | awk '{print $4}' | grep -q '^10\.1\.0\.1/24$'; then
    ip addr replace 10.1.0.1/24 dev mtr0
fi
ip link set mtr0 up 2>/dev/null || true

# proxy_port veth pair for header enrichment proxy
if ! ip link show proxy_port >/dev/null 2>&1; then
    ip link add proxy_port type veth peer name proxy_port_ns 2>/dev/null || true
fi
ovs-vsctl --may-exist add-port gtp_br0 proxy_port 2>/dev/null || true
ip link set proxy_port up 2>/dev/null || true
ip link set proxy_port_ns up 2>/dev/null || true

# patch-up <-> patch-agw between gtp_br0 and uplink_br0
if ! ovs-vsctl list-ports gtp_br0 | grep -qx patch-up; then
    ovs-vsctl --may-exist add-port gtp_br0 patch-up \
        -- set interface patch-up type=patch options:peer=patch-agw ofport_request=2
fi
if ! ovs-vsctl list-ports uplink_br0 | grep -qx patch-agw; then
    ovs-vsctl --may-exist add-port uplink_br0 patch-agw \
        -- set interface patch-agw type=patch options:peer=patch-up ofport_request=2
fi

# MSS clamp rules from magma_ifaces_gtp (best effort)
iptables -t mangle -C FORWARD -i gtp_br0 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1400 2>/dev/null || \
    iptables -t mangle -A FORWARD -i gtp_br0 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1400 || true
iptables -t mangle -C FORWARD -o gtp_br0 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1400 2>/dev/null || \
    iptables -t mangle -A FORWARD -o gtp_br0 -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1400 || true

# 9. Apply overrides and start
log "Applying AGW override configs..."
bash "$SCRIPT_DIR/apply_configs.sh"

log "Starting AGW..."
bash "$SCRIPT_DIR/start_agw.sh"

# 10. RAN bridge systemd unit
UNIT_SRC="$MAGMA_ROOT_DIR/network/magma-ran-bridge.service"
if [ -f "$UNIT_SRC" ]; then
    cp "$UNIT_SRC" /etc/systemd/system/magma-ran-bridge.service
    chmod 644 /etc/systemd/system/magma-ran-bridge.service
    systemctl daemon-reload
    systemctl enable magma-ran-bridge.service
    systemctl start magma-ran-bridge.service
    log "Installed and started magma-ran-bridge.service (br-ran 172.21.0.1/24)."
fi

log "Magma AGW installation/startup complete."
