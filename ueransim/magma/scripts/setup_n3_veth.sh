#!/usr/bin/env bash
# Host-side N3 user plane setup for UERANSIM gNB with Magma Docker AGW (Integrated 5G SA).
# Works alongside 4G S1-U (setup_s1u_veth.sh) without touching its flows or interfaces.
#
# Why this is needed on stock Ubuntu + Docker AGW:
#   - Host kernel has no Magma 'gtpu' kernel vport (pipelined runs OVS dpif-netdev).
#   - UERANSIM gNB uses a dedicated N3 veth (n3_gnb <-> n3_ovs on gtp_br0) for GTP-U only,
#     keeping N2 SCTP (ngapIp on n2_gnb 172.21.0.120) and radio simulation (linkIp on eth0) separate.
#   - Uses cookie=0x6e7732 (4G S1-U uses 0x6e7731) so re-running either script is isolated.
#   - Applies ethtool tx off + tc-csum udp workaround for OVS 2.17.12 push-header checksum order bug.
#
# Safe to re-run. Does NOT restart oai_mme, sctpd, or sessiond.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAN_CTRL_SCRIPT="${RAN_CTRL_SCRIPT:-$SCRIPT_DIR/../../../magma/network/setup_ran_ctrl_net.sh}"

BRIDGE="${BRIDGE:-gtp_br0}"
GNB_CONTAINER="${GNB_CONTAINER:-magma_nr_gnb}"
GNB_GTP_IP="${GNB_GTP_IP:-10.245.71.2}"
UPF_N3_IP="${UPF_N3_IP:-10.60.0.1}"     # Must match downlink_ip_address in pipelined.yml (advertised to SMF)
VETH_HOST_IP="${VETH_HOST_IP:-10.245.71.1/24}"  # Used only as OVS router source address on n3_ovs (noprefixroute)
UE_CIDR="${UE_CIDR:-10.60.0.0/24}"
NAT_IFACES="${NAT_IFACES:-ens3 FlClash}"   # Do NOT modify FlClash ip rules or config
VETH_HOST="${VETH_HOST:-n3_ovs}"
VETH_TMP="${VETH_TMP:-n3_tmp}"
VETH_NAME_IN_GNB="${VETH_NAME_IN_GNB:-n3_gnb}"
OFPORT_REQ="${OFPORT_REQ:-2001}"
COOKIE="${COOKIE:-0x6e7732}"

# 0. Ensure RAN control-plane L2 (br-ran + n2_gnb 172.21.0.120/24) is wired for N2 NGAP
if [ -f "$RAN_CTRL_SCRIPT" ]; then
    bash "$RAN_CTRL_SCRIPT"
fi

# 1. Ensure gtp_br0 is userspace datapath and has UPF N3 local IP
ovs-vsctl set bridge "$BRIDGE" datapath_type=netdev
ip link set "$BRIDGE" up
ip addr replace "${UPF_N3_IP}/24" dev "$BRIDGE" 2>/dev/null || true

GNB_PID=$(docker inspect -f '{{.State.Pid}}' "$GNB_CONTAINER" 2>/dev/null || true)
if [ -z "$GNB_PID" ] || [ "$GNB_PID" = "0" ]; then
    echo "Container $GNB_CONTAINER is not running (Pid=$GNB_PID). Start containers first." >&2
    exit 1
fi

# 2. Clean previous N3 veth instance (host side del removes pair; also clean inside netns)
ovs-vsctl --if-exists del-port "$BRIDGE" "$VETH_HOST"
ip link del "$VETH_HOST" 2>/dev/null || true
nsenter -t "$GNB_PID" -n ip link del "$VETH_NAME_IN_GNB" 2>/dev/null || true
ip link del "$VETH_TMP" 2>/dev/null || true
ip link add "$VETH_HOST" type veth peer name "$VETH_TMP"

ovs-vsctl --may-exist add-port "$BRIDGE" "$VETH_HOST" -- set Interface "$VETH_HOST" ofport_request="$OFPORT_REQ"
ip link set "$VETH_HOST" up

ip link set "$VETH_TMP" netns "$GNB_PID"
BR_MAC=$(cat /sys/class/net/"$BRIDGE"/address)

nsenter -t "$GNB_PID" -n sh -c "
    set -e
    ip link set '$VETH_TMP' name '$VETH_NAME_IN_GNB' 2>/dev/null || true
    ip link set lo up
    ip link set '$VETH_NAME_IN_GNB' up
    ip addr replace '${GNB_GTP_IP}/24' dev '$VETH_NAME_IN_GNB'
    # UPF N3 GTP-U endpoint is reached directly over N3 veth (L2 dst = gtp_br0 MAC).
    ip route replace '${UPF_N3_IP}/32' dev '$VETH_NAME_IN_GNB' src '$GNB_GTP_IP'
    ip neigh replace '$UPF_N3_IP' lladdr '$BR_MAC' dev '$VETH_NAME_IN_GNB' nud permanent
    echo 2 > /proc/sys/net/ipv4/conf/$VETH_NAME_IN_GNB/rp_filter || true
"
GNB_GTP_MAC=$(nsenter -t "$GNB_PID" -n ip -o link show dev "$VETH_NAME_IN_GNB" | awk '{for(i=1;i<=NF;i++) if($i=="link/ether") print $(i+1)}')

# 3. Disable TX checksum offload (CHECKSUM_PARTIAL packets get dropped by OVS TUNNEL_POP UDP check)
ethtool -K "$VETH_HOST" tx off
nsenter -t "$GNB_PID" -n ethtool -K "$VETH_NAME_IN_GNB" tx off
sysctl -w "net.ipv4.conf.$VETH_HOST.rp_filter=2" >/dev/null || true

# 4. OVS router + tunnel neighbor entries for native_tunnel_output (downlink GTP-U encapsulation)
#    noprefixroute avoids installing a conflicting 10.245.71.0/24 route in Linux main table.
ip addr replace "$VETH_HOST_IP" dev "$VETH_HOST" noprefixroute
ovs-appctl ovs/route/del "${GNB_GTP_IP}/32" >/dev/null 2>&1 || true
ovs-appctl ovs/route/add "${GNB_GTP_IP}/32" "$VETH_HOST"
# Pre-create per-gNB gtpu tunnel port matching pipelined Classifier's naming scheme.
# With ovs_multi_tunnel: true in pipelined.yml, Classifier._add_gtp_port looks up
# port name g_<hex(socket.htonl(ip))> (identical to little-endian uint32 hex below)
# in OVSDB and uses its ofport for both uplink match and downlink reg8/tunnel flows.
GTP_PORT_NAME="g_$(python3 -c 'import socket,struct; print(format(struct.unpack("<I", socket.inet_aton("'"$GNB_GTP_IP"'"))[0], "x"))')"
if ovs-vsctl --if-exists get Interface "$GTP_PORT_NAME" name >/dev/null 2>&1; then
    CUR_BR=$(ovs-vsctl port-to-br "$GTP_PORT_NAME" 2>/dev/null || true)
    if [ "$CUR_BR" != "$BRIDGE" ]; then
        ovs-vsctl --if-exists del-port "$GTP_PORT_NAME"
    else
        ovs-vsctl set Interface "$GTP_PORT_NAME" type=gtpu options:key=flow options:remote_ip="$GNB_GTP_IP" bfd:enable=false
    fi
fi
if ! ovs-vsctl --if-exists get Interface "$GTP_PORT_NAME" name >/dev/null 2>&1; then
    ovs-vsctl add-port "$BRIDGE" "$GTP_PORT_NAME" -- \
        set Interface "$GTP_PORT_NAME" type=gtpu options:key=flow options:remote_ip="$GNB_GTP_IP" bfd:enable=false
fi

# Install permanent OVS tunnel neighbor entry (retry until visible in tnl/neigh cache).
for _ in $(seq 1 10); do
    ovs-appctl tnl/neigh/set "$BRIDGE" "$GNB_GTP_IP" "$GNB_GTP_MAC" >/dev/null 2>&1 || true
    ovs-appctl tnl/arp/set "$BRIDGE" "$GNB_GTP_IP" "$GNB_GTP_MAC" >/dev/null 2>&1 || true
    if ovs-appctl tnl/neigh/show 2>/dev/null | grep -q "^${GNB_GTP_IP} "; then
        break
    fi
    sleep 0.5
done

# 5. OpenFlow13 flows (cookie=0x6e7732 is distinct from 4G 0x6e7731; oai_mme only deletes cookie==0):
#  a) Uplink N3 GTP-U from gNB -> output:LOCAL -> OVS native GTP-U tunnel termination (tnl_pop).
#  b) Downlink encapsulated GTP-U looping back on n3_ovs -> output:IN_PORT.
ACTUAL_OFP=$(ovs-vsctl get Interface "$VETH_HOST" ofport)
if [ -z "$ACTUAL_OFP" ] || [ "$ACTUAL_OFP" -lt 0 ]; then
    echo "Invalid ofport for $VETH_HOST: $ACTUAL_OFP" >&2
    exit 1
fi
ovs-ofctl -O OpenFlow13 del-flows "$BRIDGE" "cookie=$COOKIE/-1"
ovs-ofctl -O OpenFlow13 add-flow "$BRIDGE" \
    "table=0,cookie=$COOKIE,priority=30000,in_port=$ACTUAL_OFP,udp,nw_dst=$UPF_N3_IP,tp_dst=2152 actions=output:LOCAL"
ovs-ofctl -O OpenFlow13 add-flow "$BRIDGE" \
    "table=0,cookie=$COOKIE,priority=30000,in_port=$ACTUAL_OFP,udp,nw_dst=$GNB_GTP_IP,tp_dst=2152 actions=output:IN_PORT"

# 6. Work around upstream OVS 2.17.12 netdev_gtpu_push_header ordering bug:
#    netdev_tnl_calc_udp_csum() runs before gtpuh->len is written, so recalculate UDP checksum
#    on n3_gnb ingress with tc-csum before UERANSIM kernel UDP stack validates it.
modprobe act_csum 2>/dev/null || true
nsenter -t "$GNB_PID" -n tc qdisc replace dev "$VETH_NAME_IN_GNB" handle ffff: ingress
nsenter -t "$GNB_PID" -n tc filter replace dev "$VETH_NAME_IN_GNB" prio 1 protocol ip parent ffff: \
    u32 match ip protocol 17 0xff match ip dport 2152 0xffff action csum udp

# 7. AGW-side forwarding and NAT for UE subnet (same rules as 4G S1-U, idempotent; FlClash untouched)
for IFACE in $NAT_IFACES; do
    if ip link show dev "$IFACE" >/dev/null 2>&1; then
        iptables -t nat -C POSTROUTING -s "$UE_CIDR" -o "$IFACE" -j MASQUERADE 2>/dev/null || \
            iptables -t nat -I POSTROUTING 1 -s "$UE_CIDR" -o "$IFACE" -j MASQUERADE
    fi
done
iptables -C FORWARD -i "$BRIDGE" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i "$BRIDGE" -j ACCEPT
iptables -C FORWARD -o "$BRIDGE" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -o "$BRIDGE" -j ACCEPT
iptables -C FORWARD -i mtr0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i mtr0 -j ACCEPT

echo "N3 setup ready: $VETH_HOST (ofport=$ACTUAL_OFP, cookie=$COOKIE) <-> $VETH_NAME_IN_GNB ($GNB_GTP_IP, MAC $GNB_GTP_MAC), UPF N3 IP $UPF_N3_IP, bridge MAC $BR_MAC"
