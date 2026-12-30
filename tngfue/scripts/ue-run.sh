#!/bin/bash
# TNGFUE run script (inside the tngfue container) — mirrors the official run.sh:
# static WLAN IP on the free5GC LAN, then wpa_supplicant with EAP-VENDOR-TEST.
# sec.conf must sit in the CWD (/tngfue/wpa_supplicant) — the binary fopen()s it
# relative to CWD and rewrites SQN there after each authentication.
set -x
IFACE=wlan0

for i in $(seq 1 60); do
    ip link show $IFACE >/dev/null 2>&1 && break
    sleep 1
done
ip link show $IFACE || { echo "wlan0 missing — run setup-hwsim.sh on the host"; exit 1; }

ip addr add 10.100.200.203/24 brd 10.100.200.255 dev $IFACE
ip link set $IFACE up
ip route add default via 10.100.200.1 dev $IFACE

cd /tngfue/wpa_supplicant
exec ./wpa_supplicant -c ../wpa_supplicant.conf -i $IFACE -dd