# srsLTE (ZMQ) terminal test against Magma Docker AGW (4G LTE)

Verified against Magma v1.9.0 Docker AGW (22 services) + orc8r/NMS on the same host.
This directory: `/root/5gc/Auto5GC/5gc-deployments/srslte/magma/` (canonical home of the 4G terminal-test chain since `magma/tests/` was removed on 2027-01-03; for the full Magma deployment components see `/root/5gc/Auto5GC/5gc-deployments/magma/README.md`).
Full pass evidence (2027-01-02): S1 Setup (`mme_connected=true` via NMS state API),
UE attach with IP `10.60.0.12` in the configured `10.60.0.0/24` block, and
`0% packet loss` to `10.1.0.1` (mtr0) and `223.5.5.5` (public, via AGW NAT).

## Contents

| file | purpose |
| --- | --- |
| `scripts/start_and_test_4g.sh` | one-shot pipeline: network/br-ran -> gated containers -> S1-U veth/OVS wiring -> NMS provisioning -> S1 wait -> UE attach -> ping assertions |
| `docker-compose.yaml` | `srsenb_zmq` + `srsue_zmq` (image `swr.cn-north-4.myhuaweicloud.com/cn_5gc/docker_srslte:v23.11`, pulled from Huawei Cloud SWR), gated on `config/.s1u_ready` / `config/.ue_ready` |
| `config/` | ZMQ-variant enb/ue configs + `srslte_init.sh` entrypoint |
| `scripts/setup_s1u_veth.sh` | host-side S1-U userspace-OVS wiring (`gtp_br0`, cookie `0x6e7731`, veth `s1u_ovs` <-> eNB netns `s1u0`), plus NAT/FORWARD rules for `10.60.0.0/24` |
| `scripts/setup_nms.py` | idempotent NMS provisioning: APN `internet`, UNMANAGED eNodeB `1202000091183FP0045` (cell 411, TAC 1, ip `172.21.0.110`), RAN pci 260, DNS, subscriber `IMSI001010123456780` (MILENAGE, K/OPc) |

## Usage

```bash
sudo bash scripts/start_and_test_4g.sh         # first run (creates/reuses containers)
sudo bash scripts/start_and_test_4g.sh --no-recreate  # re-run: docker restart instead of recreate
```

Tear down only the two terminal containers (never `docker compose down` on the AGW's
own compose project):

```bash
docker rm -f srsenb_zmq srsue_zmq
rm -f config/.s1u_ready config/.ue_ready
```

## Prerequisites

- Magma stack up and healthy: orc8r + NMS (`https://magma-test.localhost`), AGW 22 services,
  gateway `agw-docker-1` registered and checked in, network `lte-net` with the LTE gateway
  recording created (see `../../magma/README.md` deployment docs).
- OVS bridges `gtp_br0`, `uplink_br0`, `mtr0` (`10.1.0.1/24`) present (pipelined NAT mode).
- Linux bridge `br-ran` (`172.21.0.1/24`) for S1AP; created/wired by
  `../../magma/network/setup_ran_ctrl_net.sh` (invoked automatically).
- Host packages: `ethtool` (checksum offload handling), `python3-requests` for `scripts/setup_nms.py`.

## Environment-specific notes (lessons from bring-up)

- `oai_mme` creates an `oai-oam` interface holding the SAME `172.21.0.1/24`; its linkdown
  kernel route blackholes traffic to/from the eNB veths (ARP works, IP doesn't).
  `setup_ran_ctrl_net.sh` now removes the duplicate address automatically.
- `sctpd` binds its S1AP listener (`172.21.0.1:36412`) only when the S1AP application
  (`oai_mme`) sends the `Init` RPC. If the `sctpd` container ever restarts, restart
  `oai_mme` as well or the eNB sees `Connection refused`.
- srsRAN gives up S1 (re)connection after a single timeout ("Failed to initiate S1
  connection") and rejects UE RRC access with `ConnectionReject` while S1 is down;
  restarting the two containers re-enters the gate loops cleanly (`--no-recreate`).
- The NMS enodeb state endpoint lags the AGW by a magmad checkin; the script falls back
  to `eventd`'s `s1_setup_success` event + live SCTP association as confirmation.
- The gateway `cellular` config (epc `ip_block` `10.60.0.0/24`, NAT) must reach the
  composed mconfig, which requires the NETWORK-level cellular config
  (`PUT /magma/v1/lte/lte-net/cellular`) to exist; otherwise mobilityd falls back to the
  default `192.168.128.0/24` pool and the pings/NAT ranges mismatch.
- EPC user-plane services (mobilityd/sessiond/pipelined) read mconfig at startup:
  restart them after changing IP-block related config in NMS.
