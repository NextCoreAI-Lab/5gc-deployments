#!/usr/bin/env bash
# Bring up the UERANSIM 5G test: start containers, wire N2/N3, wait for NG Setup + UE attach.
# The gNB container self-starts once its veths appear, and nr_ue auto-attaches once the gNB is
# up (both compose wait-loops, see docker-compose.yaml); ping verification stays manual - see README.md 5.2.
# Teardown: scripts/stop_and_cleanup.sh
# One-time prereqs (README.md 5.1 step 0): pipelined stock-OVS compat patch,
# and the v3.2.8-magma image (both nr_gnb and nr_ue; pulled from SWR; manifest digest sha256:5b30ee3a...).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if docker compose version >/dev/null 2>&1; then
    COMPOSE=(docker compose -p magma-ueransim -f "$SCRIPT_DIR/../docker-compose.yaml")
else
    COMPOSE=(docker-compose -p magma-ueransim -f "$SCRIPT_DIR/../docker-compose.yaml")
fi

# 1. Ensure external network and start containers (gNB waits for the veths; nr_ue auto-attaches once the gNB is up)
docker network create --driver bridge --subnet 10.245.70.0/24 --gateway 10.245.70.1 magma-ueransim-net 2>/dev/null || true
"${COMPOSE[@]}" up -d

# 2. Wire N2 (br-ran / n2_gnb 172.21.0.120) and N3 (n3_gnb <-> OVS gtp_br0); gNB then self-starts
# sudo's env_reset drops NAT_IFACES on this nested call — forward the egress-NIC knob explicitly (default as in setup_n3_veth.sh)
sudo env "NAT_IFACES=${NAT_IFACES:-ens3 FlClash}" bash "$SCRIPT_DIR/setup_n3_veth.sh"

# 3. Wait for NG Setup (the compose restart loop retries nr-gnb until the wiring is in place)
NG_OK=0
echo -n "Waiting for NG Setup on magma_nr_gnb (max 60s)"
for _ in $(seq 1 60); do
    if docker logs magma_nr_gnb 2>&1 | grep -q "NG Setup procedure is successful"; then
        echo ": OK"
        NG_OK=1
        break
    fi
    echo -n "."
    sleep 1
done
if [ "$NG_OK" -ne 1 ]; then
    echo ": TIMEOUT - check: docker logs -f magma_nr_gnb" >&2
    exit 1
fi

# 4. Wait for UE attach (nr_ue auto-attaches; PDU session is up once uesimtun0 gets a 10.60.0.x address)
echo -n "Waiting for UE attach on magma_nr_ue (max 60s)"
UE_PID=$(docker inspect -f '{{.State.Pid}}' magma_nr_ue)
for _ in $(seq 1 60); do
    if nsenter -t "$UE_PID" -n ip -4 -o addr show dev uesimtun0 2>/dev/null | grep -q "inet "; then
        break
    fi
    echo -n "."
    sleep 1
done
UE_IP=$(nsenter -t "$UE_PID" -n ip -4 -o addr show dev uesimtun0 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' || true)
if [ -z "$UE_IP" ]; then
    echo ": TIMEOUT - check: docker logs -f magma_nr_ue" >&2
    exit 1
fi
echo ": OK - uesimtun0 = $UE_IP (PDU session up)"
echo "Ping verification stays manual (README.md 5.2); fresh attach later: docker restart magma_nr_ue"
