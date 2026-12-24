#!/bin/bash
#
# Configure iptables in UPF
#
iptables -t nat -A POSTROUTING -o eth0  -j MASQUERADE
iptables -I FORWARD 1 -j ACCEPT

# VoNR: do NOT NAT on-net IMS traffic (UE <-> P-CSCF/rtpengine on the docker
# network) — MASQUERADE would rewrite the UE source IP and break SIP/Via
# handling and UE<->P-CSCF IPsec ESP. Only internet-DNN traffic gets NATed.
iptables -t nat -I POSTROUTING 1 -o eth0 -d 10.100.200.0/24 -j ACCEPT

