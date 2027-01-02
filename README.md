# 5GC Deployments

Curated assets for open-source 4G/5G cores (Open5GS, OAI CN5G, free5GC, SD-Core, srsEPC, Magma) and
RAN/UE simulators (UERANSIM, gnbsim, srsRAN, TNGFUE). This file is a directory index;
per-scenario details live in the directories themselves.

## Open5GS (`open5gs/`)

Named `<scenario>-<version>[-<variant>]`; all stacks share the external network
`docker_open5gs_default` (172.22.0.0/24).

- `vonr-2.7.7` — stable SA VoNR reference (embedded IMS/Kamailio).
- `vonr-2.8.1-beta` / `vonr-2.8.1-gamma` — dev-branch VoNR; `beta` ships the docker_open5gs
  Kamailio build, `gamma` the official Kamailio v6.1.3.
- `vonr-opensips-2.8.1` — dev-branch VoNR with OpenSIPS IMS.
- `master/553bcc6` — pinned master build.
- `volte-2.8.0` — 4G VoLTE with Osmocom CS core; `volte-2.8.0-kamailio-6.1.6` — same with
  Kamailio v6.1.6 IMS.
- `volte-2.8.0-asan` — ASAN build for memory-fault/CVE testing only (slow; no performance
  tests).
- `vowifi-2.8.1` — 4G VoWiFi (ePDG + SWu client).
- `grafana/` — dashboards and datasources.

## OAI CN5G (`oai/`)

Official `oaisoftwarealliance/*` images on `demo-oai-public-net` (172.20.0.0/16).

- `2.2.0` / `2.2.1` — basic NRF-based topology, plain SBI.
- `2.2.1-tls` — SBI TLS; only AMF/SMF are natively TLS, so an HAProxy `oai-sbi-proxy` fronts
  NRF/AUSF/UDM. Run `./generate_certs.sh` before `up`.
- `develop` — rolling `develop` tag with `pull_policy: always`; core only, UE chain in
  `ueransim/oai/`.
- `database/` — MySQL subscriber seed; `healthscripts/` — health checks; `issues/` — issue
  reproductions.
- AMF publishes host port `38412/sctp`; remap via compose override if another core holds it.

## free5GC (`free5gc/`)

Official `free5gc/*` images; most versions share the top-level `config/` + `cert/`. All
versions share bridge `br-free5gc`, subnet 10.100.200.0/24 and container names. The `dbdata`
volume starts empty: provision subscribers (WebConsole `:5000` or coresimrunner `provision`)
before UE tests.

- `4.3.0` — baseline; `4.3.0-vonr` — adds IMS (Kamailio v6.1.3 + pyHSS).
- `4.3.0-vowifi` — N3IWF + Kamailio v6.1.6; needs the host `gtp5g` module.
- `4.2.3` — v4.2.3 release; `4.2.3-n3iwf` — N3IWF (Internet-only); `4.2.3-tngf` — TNGF
  access (pairs with `tngfue/`).
- `4.2.3-ulcl` — ULCL uplink-classifier traffic steering.
- `4.2.2` — legacy release; `latest` — `:latest` images; `issues/` — upstream issue
  reproductions.

## srsEPC (`srsepc/`)

Standalone 4G EPC only (image `swr.cn-north-4.myhuaweicloud.com/cn_5gc/docker_srslte:v23.11` from Huawei Cloud SWR), network `srs_epc_net` (172.23.0.0/24),
SGi NAT built in. PLMN 001/01; subscribers in `user_db.csv`. The eNB/UE chain lives in
`srslte/srsepc/` and starts separately.

## SD-Core (`sdcore/6.2.0/`)

Official Helm chart `oci://ghcr.io/omec-project/sd-core` 6.2.0 on Kubernetes (namespace
`sdcore-5g`) with external MongoDB; requires the cluster from `orchestrator/`. Details in its
`README.md`.

## Magma (`magma/`)

Magma v1.9.0 all-in-one: Orchestrator (`orc8r/`), Docker AGW (`agw/`, official compose verbatim, host
networking), NMS (`nms/`) and host-network scripts (`network/`). Managed only
through its hardened scripts — never bare `docker compose up/down` on its projects. Details: `magma/README.md`.

Portable to another host without editing any script or compose file:

- **Terminal chains** (`ueransim/magma/`, `srslte/magma/`; `magma/tests/` removed 2027-01-03)
  self-locate, create their networks/veths/OVS ports/flows/NAT idempotently at run time and pull SWR images
  (`docker_ueransim:v3.2.8-magma`, `docker_srslte:v23.11`). Only host knob: egress NIC list `NAT_IFACES`
  (default `ens3 FlClash`) — `sudo env NAT_IFACES="eth0" bash 5gc-deployments/ueransim/magma/scripts/start.sh`
  (same prefix for `srslte/magma/scripts/start_and_test_4g.sh`).
- **Core**: machine facts live only in `agw/configs/*.yml` — `ens3` (`pipelined.yml` `nat_iface`,
  `spgw.yml` `sgw_s5s8_up_iface_name`) and `ens8` (`pipelined.yml` `enodeb_iface`, `mme.yml` `s11_iface_name`,
  `enodebd.yml` `interface`, `public_ip: 192.168.60.100`). Same NIC layout → zero edits. One physical NIC →
  `network/setup_virtual_nics.sh --mode virtual --apply` creates `magma_s1` with `192.168.60.100/24` and
  rewrites those values itself. Other NIC names → change only those yml values, then `agw/apply_configs.sh`.
  `MAGMA_SRC`/`NMS_SRC` are environment overrides; `deploy_orc8r.sh` (sudo) maintains the `/etc/hosts` entries.
- **New-host prerequisites**: Magma v1.9.0 source checkout (default `/root/5gc/magma`) incl. `.cache/test_certs`;
  upstream images pulled (`install_agw.sh --pull`) or `docker load`ed — AGW/Orchestrator from
  `linuxfoundation.jfrog.io`, NMS and Orchestrator `fluentd` built locally on first deploy; `sctpd` owns
  `36412`/`38412` SCTP on `br-ran` (`172.21.0.1/24`), so no other core alongside; `192.168.60.100/24` +
  `fd00:60::1/64` free for the S11 NIC; `10.60.0.0/24`, `10.1.0.0/24`, `172.21.0.0/24`, `172.22.1.0/24`,
  `10.245.70.0/24`, `10.245.71.0/24` unused.

## Kubernetes (`orchestrator/`)

- `install-k8s.sh` — single-node cluster bootstrap: containerd CRI, K8s v1.38 (`pkgs.k8s.io`),
  Flannel, Multus thick, Helm. Installs no core NFs; stop Docker core stacks first.

## RAN / UE Simulators

- `ueransim/` — gNB/UE per target core: `open5gs/` and `free5gc/` use the docker_open5gs-style
  SWR image (env-rendered templates), `oai/` the official `rohankharade/ueransim` image,
  `sdcore/` the K8s test manifest, `magma/` the SWR `v3.2.8-magma` image (Magma-patched `nr-gnb`) in a
  self-starting compose (N2/N3 wait-loops, UE auto-attach, one-command `scripts/start.sh`).
  The image families are not interchangeable.
- `gnbsim/` — gNB simulator for OAI (`rohankharade/gnbsim`), FQDN-based AMF discovery.
- `srslte/` — srsRAN 4G eNB/UE over ZMQ (no RF hardware), one self-contained dir per target core:
  `open5gs/` (4G + ENDC chains, values inlined), `srsepc/` (srsEPC chain, inline defaults +
  optional `env/srsepc.env`), `magma/` (SWR `docker_srslte:v23.11`, eNB provisioned in NMS,
  `scripts/start_and_test_4g.sh` wires S1-U and asserts attach + ping), each with its own `config/`;
  one chain at a time. 4G chain verified; ENDC/5G chain partial (NR attach blocked at PBCH-MIB).
- `tngfue/` — TNGF UE chain for `free5gc/4.2.3-tngf`; image built from official free5gc/tngfue
  source, hwsim radio.

## Notes

- Core first, simulator second: simulator compose files attach to the core's external network.
- One stack per family at a time: shared subnets, bridges and container names, plus
  host-published NGAP/S1-MME ports `38412`/`36412` (SCTP).
- IPs are fixed in the compose files — keep `AMF_IP`/`MME_IP` and simulator IPs aligned with
  the core.
- Subscriber data must match: PLMN, K/OPc, S-NSSAI and DNN/APN in the simulator must exist in
  the core DB; the OAI SMF serves only the DNNs in its own config.
- Images: Open5GS and srsRAN custom builds come from SWR
  `swr.cn-north-4.myhuaweicloud.com/cn_5gc`; OAI and free5GC use official public images —
  upgrade by changing the tag.
