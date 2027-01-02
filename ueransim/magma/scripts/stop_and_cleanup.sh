#!/usr/bin/env bash
# Stop UERANSIM 5G test and clean ONLY its N3 veth/flows/network.
# Never touches 4G S1-U (cookie 0x6e7731, s1u_ovs) or AGW/Orc8r containers.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if docker compose version >/dev/null 2>&1; then
    COMPOSE=(docker compose -p magma-ueransim -f "$SCRIPT_DIR/../docker-compose.yaml")
else
    COMPOSE=(docker-compose -p magma-ueransim -f "$SCRIPT_DIR/../docker-compose.yaml")
fi

"${COMPOSE[@]}" down || true
ovs-ofctl -O OpenFlow13 del-flows gtp_br0 "cookie=0x6e7732/-1" || true
ovs-vsctl --if-exists del-port gtp_br0 n3_ovs || true
ip link del n3_ovs 2>/dev/null || true
ovs-appctl ovs/route/del 10.245.71.2/32 >/dev/null 2>&1 || true
ovs-appctl tnl/arp/del gtp_br0 10.245.71.2 >/dev/null 2>&1 || true
ovs-appctl tnl/neigh/del gtp_br0 10.245.71.2 >/dev/null 2>&1 || true

if [ "${REMOVE_NETWORK:-0}" = "1" ]; then
    docker network rm magma-ueransim-net 2>/dev/null || true
fi
echo "5G UERANSIM cleanup complete (4G S1-U and AGW services left running)."
