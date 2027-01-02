#!/usr/bin/env bash
# RAN control-plane L2 network (172.21.0.0/24) for Magma AMF/MME, srsLTE eNB and UERANSIM gNB.
#
# Topology:
#   - Host Linux bridge br-ran (standard bridge, NOT OVS):
#       IPv4 172.21.0.1/24  (AMF/MME S1AP :36412 and N2 NGAP :38412 bind here via mme.yml s1ap_iface_name)
#       IPv6 fd00:21::1/64 (generate_oai_config.py unconditionally reads an IPv6 addr on s1ap_iface_name)
#   - 4G eNB (srsenb_zmq): host veth enb_ran_h in br-ran <-> netns ran0 (172.21.0.110/24) for S1AP (s1c_bind_addr)
#   - 5G gNB (magma_nr_gnb): host veth gnb_n2_h in br-ran <-> netns n2_gnb (172.21.0.120/24) for N2 NGAP (ngapIp)
#
# Kept separate on purpose:
#   - ZMQ radio / gNB-UE radio sim links stay on their original eth0 networks (192.168.62.x / 10.245.70.x).
#   - S1-U (10.245.71.110 on s1u0) and N3 (10.245.71.2 on n3_gnb) user-plane GTP-U stay on OVS gtp_br0 veths.
#
# Safe to re-run: existing correctly-configured veths are left untouched (no link flap).
# Usage: bash setup_ran_ctrl_net.sh [--bridge-only]
set -euo pipefail

BR_RAN="${BR_RAN:-br-ran}"
AMF_MME_IP_CIDR="${AMF_MME_IP_CIDR:-172.21.0.1/24}"
AMF_MME_IP6_CIDR="${AMF_MME_IP6_CIDR:-fd00:21::1/64}"
ENB_CONTAINER="${ENB_CONTAINER:-srsenb_zmq}"
ENB_HOST_VETH="${ENB_HOST_VETH:-enb_ran_h}"
ENB_IFACE="${ENB_IFACE:-ran0}"
ENB_RAN_IP_CIDR="${ENB_RAN_IP_CIDR:-172.21.0.110/24}"
GNB_CONTAINER="${GNB_CONTAINER:-magma_nr_gnb}"
GNB_HOST_VETH="${GNB_HOST_VETH:-gnb_n2_h}"
GNB_IFACE="${GNB_IFACE:-n2_gnb}"
GNB_N2_IP_CIDR="${GNB_N2_IP_CIDR:-172.21.0.120/24}"

# 1. Host Linux bridge br-ran
if ! ip link show dev "$BR_RAN" >/dev/null 2>&1; then
    ip link add "$BR_RAN" type bridge
fi
ip link set "$BR_RAN" up
ip addr replace "$AMF_MME_IP_CIDR" dev "$BR_RAN"
if [ -n "$AMF_MME_IP6_CIDR" ]; then
    ip addr replace "$AMF_MME_IP6_CIDR" dev "$BR_RAN"
fi
sysctl -w "net.ipv4.conf.$BR_RAN.rp_filter=2" >/dev/null || true
sysctl -w "net.ipv6.conf.$BR_RAN.accept_ra=0" >/dev/null || true

# oai_mme creates an oai-oam interface holding the SAME 172.21.0.1/24; its linkdown kernel route
# shadows br-ran's, blackholing L3 traffic to/from the eNB/gNB veths (ARP still works, IP doesn't).
if ip -o addr show dev oai-oam to "$AMF_MME_IP_CIDR" 2>/dev/null | grep -q inet; then
    ip addr del "$AMF_MME_IP_CIDR" dev oai-oam
    echo "Removed duplicate $AMF_MME_IP_CIDR from oai-oam (conflicted with $BR_RAN)."
fi

if [ "${1:-}" = "--bridge-only" ]; then
    echo "br-ran ready ($AMF_MME_IP_CIDR, $AMF_MME_IP6_CIDR); skipped container veths (--bridge-only)."
    exit 0
fi

ensure_veth_for_container() {
    local C="$1" H_VETH="$2" IFACE="$3" CIDR="$4"
    local PID
    PID=$(docker inspect -f '{{.State.Pid}}' "$C" 2>/dev/null || true)
    if [ -z "$PID" ] || [ "$PID" = "0" ]; then
        echo "Container $C is not running; left $BR_RAN ready, skipped $IFACE."
        return 0
    fi

    local IP_ONLY="${CIDR%/*}"
    local NS_IP=""
    NS_IP=$(nsenter -t "$PID" -n ip -4 -o addr show dev "$IFACE" 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' || true)
    local H_MASTER=""
    H_MASTER=$(ip -o link show dev "$H_VETH" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="master") print $(i+1)}' || true)
    if [ "$NS_IP" = "$IP_ONLY" ] && [ "$H_MASTER" = "$BR_RAN" ]; then
        ip link set "$H_VETH" up
        nsenter -t "$PID" -n ip link set "$IFACE" up
        return 0
    fi

    # Clean stale ends and recreate pair
    ip link del "$H_VETH" 2>/dev/null || true
    nsenter -t "$PID" -n ip link del "$IFACE" 2>/dev/null || true
    ip link add "$H_VETH" type veth peer name "${H_VETH}p"

    ip link set "${H_VETH}p" netns "$PID"
    nsenter -t "$PID" -n sh -c "
        set -e
        ip link set '${H_VETH}p' name '$IFACE'
        ip link set lo up
        ip addr replace '$CIDR' dev '$IFACE'
        ip link set '$IFACE' up
    "
    nsenter -t "$PID" -n ethtool -K "$IFACE" tx off >/dev/null 2>&1 || true

    ip link set "$H_VETH" up
    ip link set "$H_VETH" master "$BR_RAN"
    ethtool -K "$H_VETH" tx off >/dev/null 2>&1 || true
    sysctl -w "net.ipv4.conf.$H_VETH.rp_filter=2" >/dev/null || true
    echo "Wired $C $IFACE ($CIDR) <-> $H_VETH on bridge $BR_RAN."
}

ensure_veth_for_container "$ENB_CONTAINER" "$ENB_HOST_VETH" "$ENB_IFACE" "$ENB_RAN_IP_CIDR"
ensure_veth_for_container "$GNB_CONTAINER" "$GNB_HOST_VETH" "$GNB_IFACE" "$GNB_N2_IP_CIDR"
