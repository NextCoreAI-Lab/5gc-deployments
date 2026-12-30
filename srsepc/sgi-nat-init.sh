#!/bin/sh
# Pre-start hook for the srsEPC container — mounted read-only, runs BEFORE srsepc.
#
# Job: NAT the SPGW's UE pool so attached UEs can reach the internet.
#
# Why it runs here instead of on the host: the SPGW hands UE packets to a tun inside
# THIS container's netns (srs_spgw_sgi). That netns already has ip_forward=1,
# FORWARD ACCEPT and a default route via eth0, so the only missing piece is one
# MASQUERADE rule. Once the source becomes the container IP, docker's own pre-existing
# MASQUERADE for the core subnet (172.23.0.0/24) carries the packet out and the reply is
# un-NATed twice on the way back. The host firewall and routing table are therefore never
# touched, and the rule vanishes with the container — `docker compose down` cleans up.
#
# docker_srslte ships no iptables/nft, so install it once when absent (needs network).
# Failure is non-fatal on purpose: attach and SGi-gateway ping still work without egress.
set -eu

POOL="${UE_POOL:-10.60.0.0/24}"    # epc.conf [spgw] sgi_if_addr pool
UPLINK="${SGI_UPLINK:-eth0}"       # container interface toward the docker bridge

if ! command -v iptables >/dev/null 2>&1; then
    echo "[sgi-nat] iptables absent in image - installing (one-off, needs network)"
    apt-get update -qq >/dev/null 2>&1 || true
    apt-get install -y -qq --no-install-recommends iptables >/dev/null 2>&1 || true
fi

if command -v iptables >/dev/null 2>&1; then
    echo 1 > /proc/sys/net/ipv4/ip_forward
    iptables -t nat -C POSTROUTING -s "$POOL" -o "$UPLINK" -j MASQUERADE 2>/dev/null \
      || iptables -t nat -A POSTROUTING -s "$POOL" -o "$UPLINK" -j MASQUERADE
    echo "[sgi-nat] MASQUERADE $POOL -> $UPLINK installed in this netns"
else
    echo "[sgi-nat] WARNING: no iptables available; UE internet egress disabled" >&2
fi

exec "$@"