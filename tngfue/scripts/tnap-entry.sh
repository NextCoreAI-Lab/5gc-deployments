#!/bin/bash
# TNAP entrypoint: bridge the docker eth0 (free5GC privnet) with the hwsim AP
# radio so the TNGFUE lands on the same L2 LAN as the TNGF (official topology:
# "Set Wi-Fi interface IP to the same LAN as free5GC"). Then start hostapd.
set -x

# wait (indefinitely) for the hwsim phy to be moved in by setup-hwsim.sh on host
while ! ip link show wlan0 >/dev/null 2>&1; do sleep 1; done

ip link add br0 type bridge
ip link set eth0 master br0
ip addr flush dev eth0
ip addr add 10.100.200.25/24 dev br0
ip link set br0 up
ip route add default via 10.100.200.1 dev br0

exec hostapd /etc/hostapd/hostapd.conf