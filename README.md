# 5GC Deployments

Curated assets for open-source 4G/5G cores (Open5GS, OAI CN5G, free5GC, SD-Core, srsEPC) and
RAN/UE simulators (UERANSIM, gnbsim, srsRAN, TNGFUE).

- Procedures: `skills/core-deploy` (deploy) and `skills/ue-test` (test). This file is only a
  directory index; per-scenario details live in the directories and in
  `skills/core-deploy/reference.md`.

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

Standalone 4G EPC only (image `docker_srslte:v23.11`), network `srs_epc_net` (172.23.0.0/24),
SGi NAT built in. PLMN 001/01; subscribers in `user_db.csv`. The eNB/UE chain lives in
`srslte/` and starts separately.

## SD-Core (`sdcore/6.2.0/`)

Official Helm chart `oci://ghcr.io/omec-project/sd-core` 6.2.0 on Kubernetes (namespace
`sdcore-5g`) with external MongoDB; requires the cluster from `orchestrator/`. Details in its
`README.md`.

## Kubernetes (`orchestrator/`)

- `install-k8s.sh` — single-node cluster bootstrap: containerd CRI, K8s v1.38 (`pkgs.k8s.io`),
  Flannel, Multus thick, Helm. Installs no core NFs; stop Docker core stacks first.

## RAN / UE Simulators

- `ueransim/` — gNB/UE per target core: `open5gs/` and `free5gc/` use the docker_open5gs-style
  SWR image (env-rendered templates), `oai/` the official `rohankharade/ueransim` image,
  `sdcore/` the K8s test manifest. The image families are not interchangeable.
- `gnbsim/` — gNB simulator for OAI (`rohankharade/gnbsim`), FQDN-based AMF discovery.
- `srslte/` — srsRAN 4G eNB/UE over ZMQ (no RF hardware); shared `config/` rendered from
  `env/` profiles, one chain at a time. 4G chain verified; ENDC/5G chain partial (NR attach
  blocked at PBCH-MIB).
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
