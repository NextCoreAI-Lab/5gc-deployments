#!/usr/bin/env bash
# Host-side S1-U user plane setup for srsLTE eNB (ZMQ) with Magma Docker AGW.
# Works around stock Ubuntu kernel lacking Magma's gtpu vport and OVS 2.17.12 native GTP-U checksum bug.
# Requires: srsenb_zmq container running (with s1c/S1AP up), oai_mme and pipelined running.
# Safe to re-run; optionally applies UE test routes once tun_srsue exists in srsue_zmq.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAN_CTRL_SCRIPT="${RAN_CTRL_SCRIPT:-$SCRIPT_DIR/../../../magma/network/setup_ran_ctrl_net.sh}"

BRIDGE="${BRIDGE:-gtp_br0}"
UPLINK_BR="${UPLINK_BR:-uplink_br0}"
ENB_CONTAINER="${ENB_CONTAINER:-srsenb_zmq}"
UE_CONTAINER="${UE_CONTAINER:-srsue_zmq}"
ENB_S1U_IP="${ENB_S1U_IP:-10.245.71.110}"
GW_S1U_IP="${GW_S1U_IP:-10.60.0.1}"
BRIDGE_CIDR="${BRIDGE_CIDR:-10.60.0.1/24}"
OVS_ROUTE_SRC_IP="${OVS_ROUTE_SRC_IP:-10.245.71.200}"   # local IP on s1u_ovs used only as ovs-router source address
UE_CIDR="${UE_CIDR:-10.60.0.0/24}"
NAT_IFACES="${NAT_IFACES:-ens3 FlClash}"                 # egress interfaces for AGW-side MASQUERADE (FlClash policy rules untouched)
VETH_HOST="${VETH_HOST:-s1u_ovs}"
VETH_TMP="${VETH_TMP:-s1u_enb}"
VETH_NAME_IN_ENB="${VETH_NAME_IN_ENB:-s1u0}"
OFPORT_REQ="${OFPORT_REQ:-2000}"
COOKIE="${COOKIE:-0x6e7731}"

# 1. Userspace datapath on S1-U / uplink bridges (stock kernel has no Magma gtpu kernel vport)
ovs-vsctl set bridge "$BRIDGE" datapath_type=netdev
ovs-vsctl set bridge "$UPLINK_BR" datapath_type=netdev
ip link set "$BRIDGE" up
ip addr replace "$BRIDGE_CIDR" dev "$BRIDGE"
ip link set "$UPLINK_BR" up || true
if ip link show mtr0 >/dev/null 2>&1; then
    ip link set mtr0 up || true
    ip addr replace 10.1.0.1/24 dev mtr0 || true
fi

# Ensure gtpu tunnel port for eNB S1-U IP exists with valid type=gtpu (used by pipelined ovs_multi_tunnel).
# Port name g_<hex of little-endian uint32 of IP>, e.g. 10.245.71.110 -> g_6e47f50a
ENB_PORT_NAME="g_$(python3 -c 'import socket,struct; print(format(struct.unpack("<I", socket.inet_aton("'"$ENB_S1U_IP"'"))[0], "x"))')"
OLD_OFPORT=$(ovs-vsctl --columns=ofport find Interface "name=$ENB_PORT_NAME" 2>/dev/null | awk '{print $3}' | head -1 || true)
if [ -n "$OLD_OFPORT" ] && [ "$OLD_OFPORT" -lt 0 ] 2>/dev/null; then
    ovs-vsctl --if-exists del-port "$BRIDGE" "$ENB_PORT_NAME"
fi
if ovs-vsctl --if-exists get Interface "$ENB_PORT_NAME" name >/dev/null 2>&1; then
    CUR_BR=$(ovs-vsctl port-to-br "$ENB_PORT_NAME" 2>/dev/null || true)
    if [ "$CUR_BR" != "$BRIDGE" ]; then
        ovs-vsctl --if-exists del-port "$ENB_PORT_NAME"
    else
        ovs-vsctl set Interface "$ENB_PORT_NAME" type=gtpu options:key=flow options:remote_ip="$ENB_S1U_IP" bfd:enable=false
    fi
fi
if ! ovs-vsctl --if-exists get Interface "$ENB_PORT_NAME" name >/dev/null 2>&1; then
    ovs-vsctl add-port "$BRIDGE" "$ENB_PORT_NAME" -- \
        set Interface "$ENB_PORT_NAME" type=gtpu options:key=flow options:remote_ip="$ENB_S1U_IP" bfd:enable=false
fi

# 2. Remove host-netns IP aliases that would short-circuit traffic via loopback
ip addr del "$ENB_S1U_IP/32" dev lo 2>/dev/null || true
ip addr del 192.168.60.120/32 dev lo 2>/dev/null || true

# 3. Create S1-U veth pair: host side on gtp_br0, peer inside eNB netns
ENB_PID=$(docker inspect -f '{{.State.Pid}}' "$ENB_CONTAINER")
if [ -z "$ENB_PID" ] || [ "$ENB_PID" = "0" ]; then
    echo "Container $ENB_CONTAINER is not running (Pid=$ENB_PID)" >&2
    exit 1
fi

ovs-vsctl --if-exists del-port "$BRIDGE" "$VETH_HOST"
ip link del "$VETH_HOST" 2>/dev/null || true
nsenter -t "$ENB_PID" -n ip link del "$VETH_NAME_IN_ENB" 2>/dev/null || true
ip link del "$VETH_TMP" 2>/dev/null || true
ip link add "$VETH_HOST" type veth peer name "$VETH_TMP"

ovs-vsctl --may-exist add-port "$BRIDGE" "$VETH_HOST" -- set Interface "$VETH_HOST" ofport_request="$OFPORT_REQ"
ip link set "$VETH_HOST" up

if ip link show "$VETH_TMP" >/dev/null 2>&1; then
    ip link set "$VETH_TMP" netns "$ENB_PID"
fi

BR_MAC=$(cat /sys/class/net/"$BRIDGE"/address)

nsenter -t "$ENB_PID" -n sh -c "
    set -e
    ip link set '$VETH_TMP' name '$VETH_NAME_IN_ENB' 2>/dev/null || true
    ip link set lo up
    ip link set '$VETH_NAME_IN_ENB' up
    ip addr replace '$ENB_S1U_IP/32' dev '$VETH_NAME_IN_ENB'
    ip route replace '$GW_S1U_IP/32' dev '$VETH_NAME_IN_ENB' src '$ENB_S1U_IP'
    ip neigh replace '$GW_S1U_IP' lladdr '$BR_MAC' dev '$VETH_NAME_IN_ENB' nud permanent
"
ENB_S1U_MAC=$(nsenter -t "$ENB_PID" -n ip -o link show dev "$VETH_NAME_IN_ENB" | awk '{for(i=1;i<=NF;i++) if($i=="link/ether") print $(i+1)}')

# 4. Disable TX checksum offload on veth pair.
# With offload on, packets carry CHECKSUM_PARTIAL and OVS dpif-netdev TUNNEL_POP software UDP check drops them
# (datapath_drop_tunnel_pop_error increases).
ethtool -K "$VETH_HOST" tx off
nsenter -t "$ENB_PID" -n ethtool -K "$VETH_NAME_IN_ENB" tx off

# 5. OVS router + neighbor entries for native_tunnel_output (downlink GTP-U encapsulation).
# native_tunnel_output looks up ovs-router (not Linux main table), and needs a matching-subnet IPv4 address on out_dev
# for ovs/route/add to succeed. 'noprefixroute' avoids adding a conflicting /24 to Linux main table.
ip addr replace "$OVS_ROUTE_SRC_IP/24" dev "$VETH_HOST" noprefixroute
ovs-appctl ovs/route/del "$ENB_S1U_IP/32" >/dev/null 2>&1 || true
ovs-appctl ovs/route/add "$ENB_S1U_IP/32" "$VETH_HOST"
ovs-appctl tnl/arp/set "$BRIDGE" "$ENB_S1U_IP" "$ENB_S1U_MAC" >/dev/null 2>&1 || true
ovs-appctl tnl/neigh/set "$BRIDGE" "$ENB_S1U_IP" "$ENB_S1U_MAC" >/dev/null 2>&1 || true

# 6. OpenFlow13 flows (cookie=0x6e7731 is preserved by oai_mme, which only deletes cookie==0 flows):
#  a) Uplink GTP-U arriving from eNB (s1u_ovs) -> output:LOCAL -> terminate_native_tunnel / TUNNEL_POP.
#  b) Downlink native_tunnel_output CLONE re-enters table 0 via patch_port_output with in_port=s1u_ovs;
#     actions=output:IN_PORT (OFPP_IN_PORT) bypasses xlate_output_action's skipping of output to input port.
ACTUAL_OFP=$(ovs-vsctl get Interface "$VETH_HOST" ofport)
if [ -z "$ACTUAL_OFP" ] || [ "$ACTUAL_OFP" -lt 0 ]; then
    echo "Invalid ofport for $VETH_HOST: $ACTUAL_OFP" >&2
    exit 1
fi
ovs-ofctl -O OpenFlow13 del-flows "$BRIDGE" "cookie=$COOKIE/-1"
ovs-ofctl -O OpenFlow13 add-flow "$BRIDGE" \
    "table=0,cookie=$COOKIE,priority=30000,in_port=$ACTUAL_OFP,udp,nw_dst=$GW_S1U_IP,tp_dst=2152 actions=output:LOCAL"
ovs-ofctl -O OpenFlow13 add-flow "$BRIDGE" \
    "table=0,cookie=$COOKIE,priority=30000,in_port=$ACTUAL_OFP,udp,nw_dst=$ENB_S1U_IP,tp_dst=2152 actions=output:IN_PORT"

# 7. Work around upstream OVS 2.17.12 netdev_gtpu_push_header ordering bug:
#    netdev_tnl_calc_udp_csum() is called BEFORE gtpuh->len is written (gtpuh->len is 0 during checksum),
#    making downlink UDP checksum short by payload_len. Recalculate UDP checksum on s1u0 ingress with tc-csum.
modprobe act_csum 2>/dev/null || true
nsenter -t "$ENB_PID" -n tc qdisc replace dev "$VETH_NAME_IN_ENB" handle ffff: ingress
nsenter -t "$ENB_PID" -n tc filter replace dev "$VETH_NAME_IN_ENB" prio 1 protocol ip parent ffff: \
    u32 match ip protocol 17 0xff match ip dport 2152 0xffff action csum udp

# 8. AGW-side forwarding and NAT for UE subnet.
# Docker's nftables FORWARD chain defaults to DROP for non-Docker interfaces; Magma's iptables-legacy rules
# are in a separate table. Add nft iptables rules for UE subnet only. Do NOT touch FlClash ip rules or config.
for IFACE in $NAT_IFACES; do
    if ip link show dev "$IFACE" >/dev/null 2>&1; then
        iptables -t nat -C POSTROUTING -s "$UE_CIDR" -o "$IFACE" -j MASQUERADE 2>/dev/null || \
            iptables -t nat -I POSTROUTING 1 -s "$UE_CIDR" -o "$IFACE" -j MASQUERADE
    fi
done
iptables -C FORWARD -i "$BRIDGE" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i "$BRIDGE" -j ACCEPT
iptables -C FORWARD -o "$BRIDGE" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -o "$BRIDGE" -j ACCEPT
iptables -C FORWARD -i mtr0 -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i mtr0 -j ACCEPT

# 9. Optional UE test routes (only if UE has already attached and created tun_srsue).
#    Keeps default via eth0 intact so ZMQ radio link between containers is not broken.
if UE_PID=$(docker inspect -f '{{.State.Pid}}' "$UE_CONTAINER" 2>/dev/null) && [ -n "$UE_PID" ] && [ "$UE_PID" != "0" ]; then
    if nsenter -t "$UE_PID" -n ip link show tun_srsue >/dev/null 2>&1; then
        UE_IP=$(nsenter -t "$UE_PID" -n ip -4 -o addr show dev tun_srsue | awk '{print $4}' | cut -d/ -f1 | head -1)
        nsenter -t "$UE_PID" -n ip route del "$UE_CIDR" dev tun_srsue 2>/dev/null || true
        for DST in 10.1.0.1/32 223.5.5.5/32; do
            nsenter -t "$UE_PID" -n ip route replace "$DST" dev tun_srsue src "$UE_IP"
        done
        echo "Applied UE test routes via tun_srsue ($UE_IP) in $UE_CONTAINER"
    fi
fi

# Ensure RAN control-plane bridge br-ran and eNB ran0 (172.21.0.110) exist (no-op if already wired)
if [ -f "$RAN_CTRL_SCRIPT" ]; then
    bash "$RAN_CTRL_SCRIPT"
fi

echo "S1-U setup ready: $VETH_HOST (ofport=$ACTUAL_OFP) <-> $VETH_NAME_IN_ENB ($ENB_S1U_IP, MAC $ENB_S1U_MAC), bridge MAC $BR_MAC"
