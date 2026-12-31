#!/usr/bin/env bash
# Creates dedicated L2 parent interfaces for N3 (access-net) and N6 (core-net) macvlan networks.
# Separate lower devices isolate ARP broadcast domains so access and core never answer each other's ARPs
# (Linux default arp_ignore=0 would otherwise reply on both macvlan ports sharing ens3).
# Intended for a single-node cluster where UPF, gNB and DN pods all run on the same node.
# Re-run after a host reboot if dummy links are not persisted via systemd/networkd.
set -euo pipefail

for dev in n3-dummy n6-dummy; do
  ip link show "$dev" >/dev/null 2>&1 || ip link add "$dev" type dummy
  ip link set "$dev" up
done
