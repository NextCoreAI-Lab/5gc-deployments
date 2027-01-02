# Magma v1.9.0 Docker All-in-One Deployment and Terminal Testing Directory

This directory is the unified deployment entry point for **Magma v1.9.0 (Orchestrator + Docker AGW + NMS + 4G/5G simulated UE tests)**. It is organized by component and centrally manages **complete, self-contained Docker Compose files (each a single file, never layered with overrides)**, required scripts, configuration overrides, host-network / virtual-NIC scripts, and terminal test scripts. Non-essential or dangerous scripts from earlier stages have been audited and cleaned up.

- **Deployment directory (this directory)**: `/root/5gc/Auto5GC/5gc-deployments/magma/`
- **Magma source repository (kept: bind-mounted certs/configs/source dirs for running containers and seed source for new-host configs; compose files themselves no longer depend on it for compose definitions)**: `/root/5gc/magma` (`MAGMA_SRC`)
- **AGW runtime configuration and mount destination**: `/var/opt/magma/` (`docker/`, `configs/`, `certs/`, `tmp/`, `network/`)
- **Cleanup backups and audit manifest**: `/root/5gc/backups/magma_restructure_20270101_183149/`

> **Official deployment files / scripts first policy (applied and audited per this requirement)**:
> 1. **Keep verbatim official files byte-identical**: `agw/docker-compose.yaml` (sha256 identical to the official v1.9.0 git blob); `agw/.env` is the actual rendered value of official Ansible `agw_docker` role `env.j2` on this host (identical to the running copy).
> 2. **Official base + minimal necessary changes so it works standalone**: `orc8r/docker-compose.yml` and `nms/docker-compose.yml` are directly based on the verbatim official `docker-compose.yml` text (keeping official comments, structure, and `version` lines), with only the minimal changes required to run standalone in this directory without overrides (listed item by item in each file header; compare directly with `diff -u official/docker-compose.yml`). After modification, `docker compose config --format json` renders **0 differences** against the live running configuration. **No override files are used anywhere.**
> 3. **Where upstream scripts are dangerous or have no safe equivalent**: verbatim official script originals (sha256 identical to `git show HEAD:`, baseline commit `1dd4cda2f42baff97de79905a4576b40412c7c19`) are archived under each component's `official/` subdirectory for reference (with a `README.md` documenting origin, hashes, and why direct live execution is forbidden — note that these `official/README.md` index files themselves are self-written notes, while all other archived files are verbatim upstream). Production entry points use hardened wrapper scripts with safety guardrails.
> 4. **Non-conflicting official scripts placed verbatim in production locations**: official `nms/scripts/dev_setup.sh` is placed **verbatim, unmodified** at `nms/dev_setup.sh` (placed only, **never executed automatically**, to avoid resetting the live admin password to `password1234`).
> 5. **Source-tree build files also restored to official originals**: `/root/5gc/magma/nms/Dockerfile` and `nms/yarn.lock` had been temporarily modified during the first build (they were not shown by `git status` because `nms/` is outside sparse-checkout); they have been restored to **verbatim official HEAD originals**. Network/memory compatibility versions are archived in `nms/compat/` for reference (inactive by default). A full hash audit confirmed all other tracked files in the source tree match official HEAD (plus 6 symlinks materialized as regular files whose contents were verified to be 100% identical to the official link targets).

> Why is this directory not inside `/root/5gc/magma` or `/opt/magma`?
> `/root/5gc/magma` is the upstream source git repository and `/opt/magma` is a legacy install clone. Placing the deployment directory at `/root/5gc/Auto5GC/5gc-deployments/magma/`, alongside `open5gs/`, `oai/`, `free5gc/`, etc., avoids polluting the source git status and follows the `5gc-deployments` convention of organizing by core-network project.

---

## 1. Directory Structure (Named by Component)

```text
/root/5gc/Auto5GC/5gc-deployments/magma/
├── README.md                           # This document: architecture, deployment order, /etc/hosts, script audit, virtual NIC guide, FAQ
├── .gitignore                          # Ignores logs / pcap / temp backups / gate files / generated nr-gnb-patched
│
├── orc8r/                              # [Component 1] Orchestrator cloud (controller / nginx / db / metrics)
│   ├── docker-compose.yml              # [Official base + minimal edits, single file, no override] 15 services (official base + minimal edits + inline test/postgres_test + inline metrics)
│   ├── .env                            # COMPOSE_PROJECT_NAME=orc8r, COMPOSE_FILE=docker-compose.yml, MAGMA_SRC, ORC8R_DEPLOY_DIR
│   ├── deploy_orc8r.sh                 # Hardened entry: read-only status by default (11 long-running services); --up starts only missing/stopped services (official run.py archived in official/)
│   ├── official/                       # Verbatim official archive (reference only, forbidden to execute on live host): run.py, build.py, Makefile, official base/metrics compose, README.md (self-written index)
│   └── fluentd/                        # Self-contained offline fluentd build context and config copy
│       ├── Dockerfile                  # Offline gem install from fluent/fluentd:v1.14.6-debian-1.0 local .gem files (exact same plugin versions as official)
│       ├── Dockerfile.official         # Verbatim official fluentd Dockerfile (online gem install version, reference only)
│       ├── gems/                       # 20 pre-downloaded .gem files (compatible with Ruby 2.7.5 / RubyGems 3.1.6)
│       └── conf/                       # fluentd config copy (matches source-tree fluentd/conf; running container mount source unchanged)
│
├── agw/                                # [Component 2] Docker Access Gateway (compose project: agw, 22 running services)
│   ├── docker-compose.yaml             # [Verbatim official, no override] sha256 identical to v1.9.0 git blob (running copy in /var/opt/magma/docker/)
│   ├── .env                            # Official env.j2 rendered values: COMPOSE_PROJECT_NAME=agw, IMAGE_VERSION=1.9.0, etc. (identical to running copy)
│   ├── install_agw.sh                  # Hardened init script (steps aligned with official agw_docker role; default MAGMA_SRC=/root/5gc/magma v1.9.0)
│   ├── start_agw.sh                    # Safe start / health check (no official equivalent; docker start first, creates only missing containers, never recreates)
│   ├── apply_configs.sh                # Idempotent configs/ sync (no official equivalent, uses official CONFIGS_OVERRIDE_VOLUME mechanism)
│   ├── agw_upgrade.sh                  # Hardened upgrade script (official original archived at official/agw_upgrade.sh)
│   ├── official/                       # Verbatim official archive (reference only, forbidden to execute on live host): agw_install_docker.sh, magma_docker.yml, agw_upgrade.sh, env.j2, two role task files, README.md (self-written index)
│   └── configs/                        # 5 host parameter override YAMLs (mme / pipelined / spgw / enodebd / control_proxy, official config override mechanism)
│
├── nms/                                # [Component 3] NMS frontend and API (compose project: magmalte)
│   ├── docker-compose.yml              # [Official base + minimal edits, single file, no override] 6 minimal necessary changes to official nms/docker-compose.yml
│   ├── .env                            # COMPOSE_PROJECT_NAME=magmalte, COMPOSE_FILE=docker-compose.yml, API_HOST, NMS_SRC, MAGMA_SRC
│   ├── dev_setup.sh                    # [Verbatim official] From official nms/scripts/dev_setup.sh (first-time init only; DO NOT run on live NMS, resets password)
│   ├── deploy_nms.sh                   # Hardened entry: uses only this directory's complete compose; read-only by default; --up starts only missing/stopped services
│   ├── official/                       # Verbatim official archive (reference only): Makefile, official docker-compose.yml, README.md (self-written note with Dockerfile/yarn.lock restore and compat build instructions)
│   └── compat/                         # Non-official compatibility build copies for reference (inactive by default): Dockerfile (heap 4096), yarn.lock (npmmirror registry), README.md (self-written note)
│
├── network/                            # [Component 4] Host network, RAN control-plane bridge, and virtual NICs
│   ├── setup_ran_ctrl_net.sh           # Idempotently creates br-ran (172.21.0.1/24, fd00:21::1/64) and eNB/gNB control-plane veth pairs
│   ├── magma-ran-bridge.service        # systemd boot restore unit for br-ran (installed and active/enabled)
│   ├── setup_virtual_nics.sh           # [Single physical NIC option] Creates/restores virtual S11/TR-069 NIC and switches AGW config
│   └── magma-virtual-nics.service      # Optional boot link-restore unit (installed only with --install-boot-unit)
│
└── ../srslte/magma/ + ../ueransim/magma/  # [Component 5] 4G / 5G terminal chains (moved out of magma/ on 2027-01-03; see their README.md)
```

### Why are the running AGW copy and NMS source mounts still in `/var/opt/magma` and `/root/5gc/magma`?

Once a Docker container is started, its bind-mount source paths and compose `config_files` label are fixed at creation time (the label string is just creation-time metadata; Docker never recreates a running container because it differs from the current `-f` path). To **never recreate running AGW / Orchestrator / NMS containers** (protecting the `classifier.py` patch in `pipelined`'s writable layer and existing session state), this directory uses the following split:

- **AGW** (compose project `agw`, single-file `config_files=/var/opt/magma/docker/docker-compose.yaml`): `agw/docker-compose.yaml` is itself the complete official single file (24 service definitions, no override), byte-identical to `/var/opt/magma/docker/docker-compose.yaml`; `agw/.env` also matches the running copy. `start_agw.sh` runs compose under `/var/opt/magma/docker`, so the relative mount `./:/var/opt/magma/docker` in compose resolves correctly to `/var/opt/magma/docker`. When deploying, `install_agw.sh` only copies this directory's `docker-compose.yaml` and `.env` into `/var/opt/magma/docker/` (when missing or with `--sync-compose`), no longer taking compose from `MAGMA_SRC`. Running containers mount `/var/opt/magma/configs/`, `/var/opt/magma/certs/`, etc.; to change config, edit `agw/configs/*.yml` and run `apply_configs.sh`, which backs up first and restarts only the affected containers.
- **Orchestrator** (compose project `orc8r`, sole orchestration file `orc8r/docker-compose.yml` in this directory): this file is **directly based on the verbatim official `orc8r/cloud/docker/docker-compose.yml`** (official original kept at `orc8r/official/docker-compose.yml` for `diff -u` at any time) with only 5 classes of minimal necessary edits to work without overrides: (1) add prebuilt `1.9.0` `image` to `controller`/`nginx` which originally had neither `image` nor `build` (otherwise bare `config -q` on the official file fails with `service "nginx" has neither an image nor a build context specified`); (2) change `$PWD/...` relative paths to `${MAGMA_SRC:-/root/5gc/magma}/...` (avoids wrong expansion from other working directories and matches running container mount sources); (3) point `fluentd` build to the local offline `./fluentd` build context (`Dockerfile` installs plugins of identical versions offline; online official original saved as `fluentd/Dockerfile.official`); (4) inline `test`/`postgres_test` from the official override (`test` uses the prebuilt image instead of building from source); (5) inline the 6 services and `userGrafanaData` volume from official `docker-compose.metrics.yml`. After these changes, `config --format json` has **0 differences** from the pre-change running configuration; no override files are needed or loaded. `deploy_orc8r.sh` passes only this one `-f`, and `COMPOSE_FILE` in `orc8r/.env` is only `docker-compose.yml`.
- **NMS** (compose project `magmalte`, sole orchestration file `nms/docker-compose.yml` in this directory): this file is **directly based on the verbatim official `nms/docker-compose.yml`** (official original kept at `nms/official/docker-compose.yml`) with only 6 minimal necessary changes: (1) `build` points to the `${NMS_SRC}` official source build context and keeps `network: host`; (2) 8 relative `./...` bind paths changed to `${NMS_SRC:-/root/5gc/magma/nms}/...` (because the compose file was moved out of the source directory, otherwise it would mount non-existent empty directories under this directory); (3) port `"8081:8081"` changed to `"127.0.0.1:8081:8081"` (`enodebd` with host networking already occupies `192.168.60.100:8081`, so wildcard `0.0.0.0:8081` would hit `EADDRINUSE`); (4) inline `NODE_OPTIONS: "--max-old-space-size=3072"`; (5) secrets certificate paths changed to `${MAGMA_SRC}` absolute paths; (6) explicitly keep `networks.default: {}` (note: on Compose v5.8.1 `default` is a built-in network and `config -q` passes even without declaring it; keeping it explicit here is only for clarity, not a Compose requirement). After these changes, `config --format json` has **0 differences** from the live configuration, with no `!override` tags and no need for `docker-compose.local-override.yml`. Both `deploy_nms.sh` and the verbatim official `dev_setup.sh` executed in `nms/` use only this directory's `.env` and this single compose file (`COMPOSE_PROJECT_NAME=magmalte` directly matches the running `magmalte` service). The original `.env` and `docker-compose.local-override.yml` left in `/root/5gc/magma/nms` from first-time install are **left untouched** (they belong to the source directory's first-install state, and running containers' historical `config_files` label strings reference them; none of the scripts or compose files in this directory read them). **Never delete** `/root/5gc/magma/nms` or `/root/5gc/magma/.cache/test_certs`.

---

## 2. Active IP and Subnet Plan

| Purpose | Interface / Location | IPv4 / IPv6 | Notes |
|---|---|---|---|
| Egress / NAT / S5-S8 | `ens3` (physical NIC 1, never touched) | `192.168.100.12/17` | `pipelined.yml nat_iface`; UE public traffic is MASQUERADED via `ens3` (and exits via the host's existing policy routing) |
| S11 / S1 management / TR-069 | `ens8` (physical NIC 2, current mode) | `192.168.60.100/24`, `fd00:60::1/64` | `mme.yml s11_iface_name`, `pipelined.yml enodeb_iface`, `enodebd.yml tr069.interface` |
| Virtual S11 / management port (single-NIC mode) | `magma_s1` (veth or dummy) | `192.168.60.100/24` (same IP) | Replaces the role of `ens8`; after switching, `MME_INTERFACE_NAME_FOR_S11_MME` in `mme.conf` becomes `"magma_s1"` |
| RAN control plane (S1AP / N2 NGAP) | `br-ran` (standard Linux bridge, not OVS) | `172.21.0.1/24`, `fd00:21::1/64` | `sctpd` listens on `172.21.0.1` for SCTP `36412` (S1AP) and `38412` (NGAP); `mme.conf` binds `br-ran` |
| 4G eNB control plane | `ran0` inside eNB container (host peer `enb_ran_h` on `br-ran`) | `172.21.0.110/24` | `enb_zmq.conf s1c_bind_addr`; NMS eNodeB `ip_address` |
| 5G gNB control plane N2 | `n2_gnb` inside gNB container (host peer `gnb_n2_h` on `br-ran`) | `172.21.0.120/24` | `gnb.yaml ngapIp` |
| UE address pool (allocated by core) | `mobilityd` / `pipelined` | `10.60.0.0/24` | `mobilityd` hardcodes `.1`-`.11` as reserved (11 addresses); UEs get `.12`-`.254` (first UE gets `.12`) |
| UPF GTP-U bridge | OVS `gtp_br0` (`datapath_type=netdev`) | `10.60.0.1/24` | `pipelined` `downlink_ip_address` / `bridge_ip_address`; **local-address protection drops ping to it, so never use it as a ping target** |
| Local gateway ping test interface | OVS internal port `mtr0` (ofport `15577`) | `10.1.0.1/24` | **Use `10.1.0.1` for local gateway ping tests**, not `10.60.0.1` |
| 4G S1-U transport | eNB `s1u0` <-> host `s1u_ovs` (on `gtp_br0`, ofport `2000`) | eNB side `10.245.71.110/32` | GTP-U tunnel port `g_6e47f50a` (ofport 5), bootstrap flow `cookie=0x6e7731` |
| 5G N3 transport | gNB `n3_gnb` <-> host `n3_ovs` (on `gtp_br0`, ofport `2001`) | gNB side `10.245.71.2/24` | GTP-U tunnel port `g_247f50a` (ofport 4), bootstrap flow `cookie=0x6e7732` |
| OVS tunnel dummy port | `gtp0` (`type=vxlan options:remote_ip=flow options:key=flow`) | ofport `32768` | Kept as `vxlan` type to avoid stealing the UDP 2152 mapping of `tnl/ports` |
| 4G ZMQ simulated RF / management net | external docker network `srslte_mgmt` (`eth0`) | `172.22.1.0/24` (eNB `.2`, UE `.3`, moved from `192.168.62.0/24` on 2027-01-03) | ZMQ link must use `eth0`; UE default route must not be changed to `tun_srsue` |
| 5G simulated RF / management net | external docker network `magma-ueransim-net` (`eth0`) | `10.245.70.0/24` (gNB `.2`, UE `.3`) | `gnb.yaml linkIp` and `ue.yaml gnbSearchList` use `.2` |

Key design points:

1. **Why `br-ran` must have IPv6 `fd00:21::1/64`**: when generating `mme.conf`, `generate_oai_config.py` unconditionally calls `get_ipv6_from_if` on `s1ap_iface_name`; a missing IPv6 address causes an immediate error exit. Likewise `ens8` (or virtual port `magma_s1`) must keep its IPv6 link-local (`fe80::`) and original global IPv6 (`fd00:60::1/64`), otherwise `pipelined`'s `ipv6_solicitation.py` raises `KeyError: 10` and crash-loops.
2. **Why OVS uses the `netdev` datapath**: the host's stock Ubuntu 22.04 kernel lacks Magma's custom `gtpu` kernel vport, so OVS userspace `datapath_type=netdev` must handle GTP-U.
3. **Working around the OVS 2.17.12 GTP-U checksum bug**: upstream `netdev_gtpu_push_header` computes the UDP checksum before filling the GTP-U `length` field, causing wrong checksums on downlink packets to be dropped by Linux UDP. Instead of recompiling OVS, this setup fixes the checksum on ingress at the eNB `s1u0` and gNB `n3_gnb` using kernel `tc filter ... action csum udp`, combined with `ethtool -K ... tx off` to disable TX checksum offload. Also, GTP-U tunnel ports are created with `bfd:enable=false` (so OVS BFD does not send `TEID=0` GTP-U probes to srsENB) and **without** `options:csum` (stock OVS 2.17 logs `unknown gtpu argument 'csum'` for that option).
4. **Flow isolation**: `oai_mme` only cleans up flows with `cookie=0`. 4G S1-U helper flows use `cookie=0x6e7731` and 5G N3 helper flows use `cookie=0x6e7732`, so they neither interfere with each other nor get wiped by the MME.

### 2.1 Local Domain Names and `/etc/hosts` Configuration

**Bottom line for this machine: the required `/etc/hosts` entries are already configured — no additional `/etc/hosts` change is needed right now on this host.** When run as root (`sudo`), `orc8r/deploy_orc8r.sh` also maintains the required entries automatically.

#### (1) Current `/etc/hosts` entries and required domains

Besides the default `localhost` / IPv6 lines, host `/etc/hosts` currently contains:
```text
127.0.0.1 controller.magma.test bootstrapper-controller.magma.test fluentd.magma.test
127.0.0.1 controller.orc8r.magmacore.link bootstrapper-controller.orc8r.magmacore.link fluentd.orc8r.magmacore.link
```
- The 3 names on the first line (`controller.magma.test`, `bootstrapper-controller.magma.test`, `fluentd.magma.test`) are **required** and are **already configured** to `127.0.0.1`.
- The second line (`*.orc8r.magmacore.link`) is a **legacy** mapping; grep over this directory's `.yml` / `.yaml` / `.sh` / `.py` / `.env` files finds zero references to those names. It is harmless and left untouched.

| Domain | Resolved IP here | Who uses it | Needed in host `/etc/hosts`? |
|---|---|---|---|
| `controller.magma.test` | `127.0.0.1` | AGW `control_proxy` (`control_proxy.yml` `cloud_address`, `cloud_port: 7443`) -> host `0.0.0.0:7443` (docker-proxy) -> `orc8r_nginx_1:8443` (client-cert gRPC) | **Yes — already present.** Auto-ensured by `deploy_orc8r.sh` when run as root |
| `bootstrapper-controller.magma.test` | `127.0.0.1` | AGW `control_proxy` (`bootstrap_address`, `bootstrap_port: 7444`) -> host `0.0.0.0:7444` (docker-proxy) -> `orc8r_nginx_1:8444` (matches SNI `~^(?<srv>.+)-controller.magma.test$` with `$srv=bootstrapper` -> open gRPC port `9088`) | **Yes — already present.** Auto-ensured by `deploy_orc8r.sh` when run as root |
| `fluentd.magma.test` | `127.0.0.1` | AGW `control_proxy` log forwarding (`fluentd_address`, `fluentd_port: 24224`) -> `fluentd` container published port `0.0.0.0:24224` (TCP and UDP) | **Yes — already present.** Auto-ensured by `deploy_orc8r.sh` when run as root |
| `magma-test.localhost` | `127.0.0.1` (**resolved without any `/etc/hosts` line**, via glibc `getaddrinfo` and systemd-resolved `*.localhost` special handling; `resolvectl query` shows `Data from: synthetic`) | Host-side NMS scripts `5gc-deployments/srslte/magma/scripts/setup_nms.py` and `5gc-deployments/ueransim/magma/scripts/add_5g_subscriber.py` (`BASE = "https://magma-test.localhost"`), and local browser NMS access | **Optional on this host (not required)**. Works today without it. Adding `127.0.0.1 magma-test.localhost` explicitly is harmless on this machine if you do not want to rely on `*.localhost` special handling. |
| `api.magma.test`, `grafana.magma.test` | Currently resolve via FlClash DNS to fake IPs `28.0.0.56` and `28.0.0.57` | **Not used by this deployment.** NMS (`magmalte`) talks to Orchestrator via `API_HOST=nginx:9443` (see `nms/.env` and `docker-compose.yml`), not `api.magma.test`. | **Do NOT add or use them as substitutes for `magma-test.localhost`** |

Why `/etc/hosts` matters for the three `control_proxy` domains:

- `/etc/nsswitch.conf` has `hosts: files mdns4_minimal [NOTFOUND=return] dns`, so **`/etc/hosts` (`files`) takes precedence over DNS**. On this host all DNS traffic (even to `8.8.8.8`) is routed through FlClash (`ip route get 8.8.8.8` -> `dev FlClash table 2022`), and FlClash fake-ip answers like `28.0.0.x` exist (observed for `api.magma.test`). Pinning `controller.magma.test` etc. to `127.0.0.1` in `/etc/hosts` guarantees `control_proxy` never dials a fake/proxy IP.
- All AGW containers run with `network_mode: host` and `extra_hosts=[]` (verified on `control_proxy` and `magmad`). Therefore `127.0.0.1` inside `control_proxy` is the host loopback, where docker-proxy listens on `7443`, `7444`, and `24224` (all bound to `0.0.0.0` on the host).
- RAN signaling (`S1AP` port `36412` and `N2 NGAP` port `38412`) uses raw IP addresses on `br-ran` (`172.21.0.x`) over SCTP and **does not depend on `/etc/hosts` or DNS**.

#### (2) Automatic handling in `deploy_orc8r.sh` and manual verification

In `orc8r/deploy_orc8r.sh` (lines 39–51), `ensure_host_entry` greps `/etc/hosts` for each domain and appends `127.0.0.1 <domain>` only if the name is absent:
- It runs **whenever the script is invoked as root (`sudo`)**, including the **default read-only status mode** (it executes before the `DO_UP` check). Non-root runs silently skip it.
- It only checks **name presence, not the mapped IP**: if a domain already exists in `/etc/hosts` pointing to a wrong IP, `grep` finds it and the script will **not** fix the IP. Always verify the resolved IP, not just the line's existence.
- Idempotent manual check / repair commands on a fresh machine:
  ```bash
  # Append only if missing (safe to repeat)
  for d in controller.magma.test bootstrapper-controller.magma.test fluentd.magma.test; do
    grep -qE "[[:space:]]${d}([[:space:]]|$)" /etc/hosts || echo "127.0.0.1 $d" | sudo tee -a /etc/hosts >/dev/null
  done
  # Optional on this host (magma-test.localhost already resolves via glibc/systemd-resolved):
  grep -qE "[[:space:]]magma-test\.localhost([[:space:]]|$)" /etc/hosts || echo "127.0.0.1 magma-test.localhost" | sudo tee -a /etc/hosts >/dev/null

  # Verify resolution must return 127.0.0.1 for all three (if a wrong IP shows up, edit with sudoedit /etc/hosts)
  getent hosts controller.magma.test bootstrapper-controller.magma.test fluentd.magma.test
  getent hosts magma-test.localhost
  ```

#### (3) Host `/etc/hosts` vs container `/etc/hosts`

- Docker bind-mounts a per-container `/etc/hosts` file (`/var/lib/docker/containers/<id>/hosts`) generated from the **host's `/etc/hosts` at container start** (verified on `control_proxy`: its `HostsPath` file has a different inode from `/etc/hosts`, content is identical to the host file, and its mtime matches the container's last start time).
- Consequently, editing host `/etc/hosts` takes effect **immediately for host processes**, while already-running containers see updated entries **after their next `docker start`/`restart`** (or immediately via compose `extra_hosts` at creation time). On this host `docker exec control_proxy getent hosts controller.magma.test` already returns `127.0.0.1`. **Never run `down` or recreate AGW containers just to refresh `/etc/hosts`.**
- Unrelated container-local `/etc/hosts` uses (do not confuse them with the host domain mappings above):
  - Official `nms/dev_setup.sh` line 26 appends `host.docker.internal` to `/etc/hosts` **inside the `magmalte` container** via `docker compose exec`; it never touches the host's `/etc/hosts`.
  - `5gc-deployments/srslte/magma/config/srslte_init.sh` line 30 reads `awk 'END{print $1}' /etc/hosts` **inside the srsLTE test containers** to pick up their own container IP; it is unrelated to host domain resolution.

#### (4) Configuration by scenario: local host vs remote browser vs external AGW

| Scenario | Do you need to edit `/etc/hosts`? | How to access / what to write |
|---|---|---|
| **1. This server itself (all-in-one)** | **No extra edit needed.** Keep the 3 existing `127.0.0.1` `*.magma.test` lines; `magma-test.localhost` works without a line. | - NMS UI: `https://magma-test.localhost/user/login` (HTTP 200; redirects to `/nms` after login). Or by IP directly: `https://127.0.0.1/user/login` or `https://192.168.60.100/user/login` (`magmalte_nginx-proxy_1` listens on `0.0.0.0:443->443` with a single default `server` block and no `server_name` filter). Trust the self-signed cert.<br>- Unauthenticated requests to `/` or `/nms` return HTTP `403` with `{"errorCode":"USER_NOT_LOGGED_IN","description":"You must login to see this"}` — **normal**, not a fault. |
| **2. Browser on a remote PC accessing NMS** | **No `/etc/hosts` edit needed on the remote PC if you use the server IP.** | - Use `https://192.168.60.100/user/login` (`ens8`) or `https://192.168.100.12/user/login` (`ens3`), whichever network the PC can reach. Verified: `https://192.168.100.12/user/login` returns HTTP `200` even without an `/etc/hosts` entry.<br>- The cert is self-signed and issued for `magma-test.localhost`, so browsers show a certificate/hostname warning -> click Advanced -> Proceed.<br>- **Do NOT rely on `magma-test.localhost` from a remote PC**: Chrome / Edge / Firefox force `*.localhost` to `127.0.0.1` (the remote PC itself) per RFC 6761 even if `/etc/hosts` maps it elsewhere. Never put `127.0.0.1 magma-test.localhost` on a remote PC to reach this server. |
| **3. External / remote AGW connecting to this Orchestrator** (not how the local AGW here runs) | **Yes, on the EXTERNAL AGW's host `/etc/hosts`** (inherited into its `network_mode: host` containers when they start, or set via `extra_hosts`). | Map all three to **this Orchestrator server's reachable IP** (e.g. `192.168.60.100` or `192.168.100.12`), **never `127.0.0.1`**:<br>`<SERVER_IP> controller.magma.test bootstrapper-controller.magma.test fluentd.magma.test`<br>`control_proxy.yml` keeps the same domain names. TCP `7443` and `7444` and TCP/UDP `24224` on this server must be reachable (currently bound to `0.0.0.0`). For S1AP/N2 from off-host RAN, `s1ap_iface_name` / `mme.yml` would also need to bind an externally reachable interface (`br-ran` `172.21.0.1` is host-local). |

---

## 3. Deployment and Daily Operation Order

### Compose File Completeness Checklist (All Complete Standalone Single Files, Zero Overrides)

Every compose file involved in this deployment is stored inside its corresponding component directory here, and **each component has exactly one complete compose file**. No override files are needed or allowed to be stacked with `-f`:

| Complete compose file (in this directory) | Compose project | Service count | Official origin and minimal-change notes | Daily management entry point |
|---|---|---|---|---|
| `orc8r/docker-compose.yml` | `orc8r` | **15 services** (script manages 11 long-running ones by default) | Based on verbatim official `docker-compose.yml` (original in `orc8r/official/docker-compose.yml`): add prebuilt `1.9.0` `image` for `controller`/`nginx`, `$PWD` -> `${MAGMA_SRC}`, offline fluentd build context, inline official `test`/`postgres_test` and 6 metrics services; 0 diff vs live render | `orc8r/deploy_orc8r.sh` |
| `agw/docker-compose.yaml` | `agw` (running copy in `/var/opt/magma/docker/`) | **24 service definitions** (22 long-running core services + `liagentd` + `waitForHealthyPods`) | **Verbatim official v1.9.0** (sha256 `afe90fe445421a04...` matches git blob, not a single line changed), no override | `agw/start_agw.sh`, `agw/install_agw.sh` |
| `nms/docker-compose.yml` | `magmalte` | **3 services** + `secrets`/`networks`/`volumes` | Based on verbatim official `nms/docker-compose.yml` (original in `nms/official/docker-compose.yml`): only 6 minimal edits (`NMS_SRC` path/build context, `127.0.0.1:8081`, `NODE_OPTIONS`, secrets paths, `default: {}`), no `!override` | `nms/deploy_nms.sh` |
| `5gc-deployments/srslte/magma/docker-compose.yaml` | `magma` (only the 2 4G test containers; AGW belongs to project `agw`) | **2 services** (`srsenb_zmq`, `srsue_zmq`) | Standalone complete 4G srsLTE ZMQ eNB/UE compose (networks, gated entrypoint, config mounts) | `5gc-deployments/srslte/magma/scripts/start_and_test_4g.sh` |
| `5gc-deployments/ueransim/magma/docker-compose.yaml` | `magma-ueransim` (pinned by top-level `name:`) | **2 services** (`nr_gnb`, `nr_ue`) | Standalone complete 5G UERANSIM compose (external network, patched-binary image and config mounts; `nr_gnb` self-starts once `setup_n3_veth.sh` wires N2/N3) | brought up by `5gc-deployments/ueransim/magma/scripts/start.sh` (waits for NG Setup + UE attach per 5.1/5.2) |

- No `*override*` filenames exist under this production directory (`find -iname '*override*'` is empty; upstream override files are not placed in the deployment tree, only viewable in the upstream source repo or via `git show HEAD:...`). Every deployment script passes a single `-f` (or relies on the sole `COMPOSE_FILE=docker-compose.yml` in `.env`), never stacking a second compose file.
- The Orchestrator and NMS compose files keep the `version: "3.7"` / `version: '3.6'` lines from upstream text: Compose v5 prints an `the attribute version is obsolete` **WARN** line each run (harmless, `config -q` exits 0); that is the price of keeping the official lines untouched. Archived files under `official/` produce the same warning.
- Read-only inspection of native compose state (automatically loads each directory's `.env`, no extra `-f` needed):
  ```bash
  cd /root/5gc/Auto5GC/5gc-deployments/magma/orc8r && docker compose ps -a
  cd /root/5gc/Auto5GC/5gc-deployments/magma/nms   && docker compose ps -a
  cd /var/opt/magma/docker                 && docker compose ps -a   # AGW running-copy directory
  ```
- **Safety warning**: do not run a bare `docker compose up -d` without service names or any `down` on `orc8r/docker-compose.yml` or `agw/docker-compose.yaml`. Bare `up -d` on Orchestrator starts `prometheus-configurer` / `alertmanager-configurer` (which overwrite `metrics-configs`) and `user-grafana`, and may recreate running containers due to config-hash differences. Bare `up -d` on AGW hangs on `waitForHealthyPods`'s 22-healthcheck gate and starts non-essential `liagentd`, with recreate risk. For daily operations always use the management scripts in the table above.

### 3.1 From-Scratch Deployment Order on a New Machine (Ubuntu 22.04, docker / docker compose already installed)

```bash
DEP=/root/5gc/Auto5GC/5gc-deployments/magma

# 1. Prepare source repo and images (MAGMA_SRC points to source repo; docker load images first if offline)
export MAGMA_SRC=/root/5gc/magma

# 2. Orchestrator (uses complete single file orc8r/docker-compose.yml: prebuilt images + inline metrics + offline fluentd context, no override)
#    Note: running as root (sudo) also auto-ensures the 3 required *.magma.test -> 127.0.0.1 entries in /etc/hosts (see Section 2.1).
sudo bash $DEP/orc8r/deploy_orc8r.sh            # Check status first
sudo bash $DEP/orc8r/deploy_orc8r.sh --up       # Start only missing services, skip one-shot test etc.

# 3. NMS (optional but recommended; 4G setup_nms.py depends on the NMS API)
sudo bash $DEP/nms/deploy_nms.sh                # Check status
sudo bash $DEP/nms/deploy_nms.sh --up           # Start only missing magmalte / nginx-proxy / postgres

# 4. AGW init (modules, sysctl, OVS netdev bridges/ports, directories, default configs, 5 override configs, start 22 services)
#    If rootCA.pem is missing on a new machine connecting to local Orchestrator, add --install-dev-certs; add --pull if images must be pulled online
sudo bash $DEP/agw/install_agw.sh --install-dev-certs   # Default MAGMA_SRC is already /root/5gc/magma (v1.9.0, matching IMAGE_VERSION)

# 5. NIC role check: keep physical mode if a second physical NIC exists; enable virtual NIC mode if only one physical NIC exists
bash $DEP/network/setup_virtual_nics.sh                          # Read-only status
# If only one physical NIC (no ens8 or need to take over the second NIC role):
# sudo bash $DEP/network/setup_virtual_nics.sh --mode virtual --apply
# To simulate a "single-NIC machine" while ens8 is still plugged in, add --disable-physical-link

# 6. RAN control-plane bridge (install_agw.sh already installs the systemd unit; run once more idempotently to ensure eNB/gNB veth)
sudo bash $DEP/network/setup_ran_ctrl_net.sh
```

### 3.2 Daily Operations on an Already-Deployed Machine (This Host)

```bash
DEP=/root/5gc/Auto5GC/5gc-deployments/magma

# --- Status checks (all read-only, never modify any container) ---
bash $DEP/agw/start_agw.sh --check-only     # 22 AGW services health check (exit code 1 if any unhealthy)
bash $DEP/orc8r/deploy_orc8r.sh             # 11 Orchestrator long-running services status (non-zero if any not running)
bash $DEP/nms/deploy_nms.sh                 # NMS 3 services status
bash $DEP/network/setup_virtual_nics.sh     # NIC mode status

# --- Start missing/stopped services (never recreates running containers) ---
sudo bash $DEP/agw/start_agw.sh
sudo bash $DEP/orc8r/deploy_orc8r.sh --up
sudo bash $DEP/nms/deploy_nms.sh --up

# --- Apply AGW config changes ---
vi $DEP/agw/configs/pipelined.yml
sudo bash $DEP/agw/apply_configs.sh         # Restarts only containers for changed files, auto-reapplies classifier.py patch

# --- One-click 4G test (chains live outside magma/: ../srslte/magma) ---
sudo bash $DEP/../srslte/magma/scripts/start_and_test_4g.sh                # Recreate eNB/UE test containers and run full verification
sudo bash $DEP/../srslte/magma/scripts/start_and_test_4g.sh --no-recreate  # Do not recreate containers, only restart and run gated attach
sudo bash $DEP/../srslte/magma/scripts/start_and_test_4g.sh --no-recreate --skip-nms

# --- 5G test and cleanup (../ueransim/magma; bring-up waits for NG Setup + UE attach: its README.md 5.1/5.2) ---
sudo bash $DEP/../ueransim/magma/scripts/start.sh               # one command: compose up + wire N2/N3 + NG-Setup + UE-attach wait
sudo bash $DEP/../ueransim/magma/scripts/setup_n3_veth.sh       # re-wire N2/N3 only (e.g. after docker restart); nr-gnb self-starts
sudo bash $DEP/../ueransim/magma/scripts/stop_and_cleanup.sh    # Stops only 5G UERANSIM, never affects 4G or AGW
```

---

## 4. Script and File Necessity Audit (Core Conclusions)

Audit criteria: **"Is it actually called in the deploy/ops chain? Would a new host or post-reboot host fail to recover without it? Does running it risk breaking the live deployment?"** Items fall into three classes:

### 4.1 Class 1: Required, Placed in This Directory (or Templates Centralized Here)

| File | Required? | Reason to keep / who calls it |
|---|---|---|
| `agw/install_agw.sh` | **Keep (hardened install entry aligned with official role)** | Matches the deployment goals of official `agw_install_docker.sh` + `magma_docker.yml` (`magma_deploy` + `agw_docker` roles), minus destructive host steps (GRUB/interface renaming, `rm -rf /opt/magma`, exact focal package pins). Steps correspond one-by-one to the `agw_docker` role (mapping table in `agw/official/README.md`). Default `MAGMA_SRC=/root/5gc/magma` (v1.9.0, matching `IMAGE_VERSION=1.9.0`; falls back to `/opt/magma` with a warning only if missing, since `/opt/magma` is a legacy v1.8 checkout). Verbatim official scripts archived in `agw/official/`. |
| `agw/start_agw.sh` | **Required (daily / reboot recovery)** | Reboot recovery entry point. Prefers `docker start` on existing containers, runs `up -d --no-deps` only for missing ones, never recreates. Deliberately excludes `liagentd` (unconfigured, `restart=no`, non-essential) and `waitForHealthyPods` (Compose v5 health-gate container that can block `up -d` for 10+ minutes), listing the 22 core services explicitly. |
| `agw/apply_configs.sh` | **Required (config rollout)** | Idempotently syncs `agw/configs/` to `/var/opt/magma/configs/` (backing up before overwrite to `.backup_from_deploy_dir/`), restarts only containers for changed files, runs `generate_oai_config.py` first on `mme.yml`/`spgw.yml` changes, restarts `sctpd` first in safe order on S1AP interface changes, and automatically verifies and reapplies the `classifier.py` patch after restarting `pipelined`. |
| `agw/docker-compose.yaml` + `.env` + `configs/*.yml` (5 files) | **Required (official orchestration + official config override mechanism)** | `docker-compose.yaml` is **verbatim official** (sha256 matches v1.9.0 git blob, 24 service definitions, no override, identical to `/var/opt/magma/docker/` running copy) and `install_agw.sh` deploys only this directory's copy. `.env` holds the rendered official `agw_docker/env.j2` deployment values (never overwrite it with the source dev `.env`, or image tags become `latest`). The 5 `configs/*.yml` files are host parameter files applied via the **official `CONFIGS_OVERRIDE_VOLUME=/var/opt/magma/configs` override mechanism** (`10.60.0.0/24` UE pool, `ens8` interface, `br-ran` S1AP, etc.), not a custom config format. |
| `agw/agw_upgrade.sh` | **Keep (hardened replacement)** | Official original (verbatim at `agw/official/agw_upgrade.sh`) runs global `docker stop $(docker ps -a -q)` (stopping all host containers including Orchestrator/NMS), bare `up -d` recreating AGW, and `docker system prune -af`. The hardened version removes those dangerous actions, limits `--no-deps` to the 22 core services, and auto-reapplies the `classifier.py` patch; synced to `/var/opt/magma/docker/agw_upgrade.sh`. |
| `orc8r/docker-compose.yml` + `.env` | **Required (official base + minimal edits single file)** | Directly based on official `docker-compose.yml` with minimal changes (prebuilt images, `$PWD` -> `${MAGMA_SRC}`, offline fluentd build context) plus inlined official `test`/`postgres_test` and 6 metrics services, zero overrides; `config --format json` has **0 differences** vs live render. `.env` adds `COMPOSE_FILE=docker-compose.yml` (prevents automatic override loading) and `MAGMA_SRC` / `ORC8R_DEPLOY_DIR` on top of official `COMPOSE_PROJECT_NAME=orc8r`. Official files for comparison in `orc8r/official/`. |
| `orc8r/deploy_orc8r.sh` | **Keep (hardened entry; official counterpart archived in `orc8r/official/`)** | Official counterpart is `run.py` / `Makefile` (verbatim originals in `orc8r/official/`). Official `run.py` rewrites `.env` `COMPOSE_FILE` and runs bare `docker compose --compatibility up -d` (triggering source-build overrides or starting configurers that overwrite `metrics-configs` and may recreate running containers). This script keeps safe semantics: read-only by default, excludes one-shot `test` and `*-configurer` (optional 3 services require explicit `--all-optional`), `--up` uses `docker start` on stopped containers and `up -d --no-deps` only for missing ones, and ensures the 3 local `/etc/hosts` domain entries when run as root (see **Section 2.1**). |
| `orc8r/fluentd/` (Dockerfile + Dockerfile.official + 20 `.gem` + `conf/` copy) | **Required (offline-compatible build + verbatim official reference)** | `Dockerfile` is the offline-compatible version (exact same plugin versions as official: `elasticsearch 7.13.0`, `fluent-plugin-elasticsearch 5.2.1`, `fluent-plugin-multi-format-parser 1.0.0`, only with pre-resolved dependencies installed via `--local`), avoiding upstream online `gem install` hanging while resolving hundreds of Ruby>=3 dependencies over HTTP under Ruby 2.7.5 / RubyGems 3.1.6. Verbatim official original kept as `Dockerfile.official` (per your choice to keep the offline version and include the official original). `conf/` matches official `diff -r`; running `fluentd` still mounts `${MAGMA_SRC}/orc8r/cloud/docker/fluentd/conf`. |
| `nms/docker-compose.yml` + `.env` | **Required (official base + minimal edits single file)** | Directly based on official `nms/docker-compose.yml` with 6 minimal necessary edits (see Section 1 NMS notes; verbatim official base in `nms/official/docker-compose.yml` for `diff -u`), **no `!override`, no local-override file**, 0 deep-diff vs live render. `.env` pins `COMPOSE_PROJECT_NAME=magmalte`, `COMPOSE_FILE=docker-compose.yml` and `NMS_SRC`/`MAGMA_SRC`/`API_HOST` (official `.env.example` is a frontend dev sample rather than a compose project `.env`, so it is not copied directly). Source-tree `NMS_SRC` `Dockerfile` and `yarn.lock` have been restored to official originals. |
| `nms/deploy_nms.sh` | **Keep (hardened entry; upstream has no daily status-management script)** | Upstream only has `Makefile` (only a `build` target, verbatim at `nms/official/Makefile`), first-time init script `dev_setup.sh` (placed at `nms/dev_setup.sh`), and Quick Start manual `docker compose` commands — no daily recreate-safe status management script. This script operates only on this directory's single compose file, read-only by default; `--up` never recreates healthy containers; recreate requires explicit `--force-recreate` and applies only to the 3 services of project `magmalte`. |
| `nms/dev_setup.sh` | **Verbatim official script placed directly (first-time init only)** | Byte-for-byte from official `nms/scripts/dev_setup.sh` (sha256 `7d636cf57de7c6f9...` matches git HEAD, `chmod 0755`, unchanged). When run under this directory's `nms/`, `.env` `COMPOSE_PROJECT_NAME=magmalte` makes `docker compose exec magmalte` hit the running container directly, so the script needs no modification. **Warning: it sets `admin@magma.test` password to `password1234`; this host is already initialized — never run it just to test it** (placed only, not executed). |
| `*/official/` (one each in `agw/`, `orc8r/`, `nms/`) | **Official originals archive (reference only, scripts forbidden on live host)** | All archived upstream files written byte-for-byte from `git show HEAD:<path>` with sha256 verified, accompanied by each directory's `README.md` (origin path, HEAD commit, sha256 list, danger evidence, and mapping to hardened scripts — note `README.md` itself is a self-written index). No production script or systemd unit references them, and they are **never** synced over `/var/opt/magma/docker/`. Per "no overrides", official `docker-compose.override.yml` files themselves are not placed in the deployment tree. |
| `nms/compat/` (`Dockerfile`, `yarn.lock`, `README.md`) | **Reference only (non-official compatibility build, inactive by default)** | Copies of webpack heap 4096 and npmmirror registry variants used temporarily during the first NMS image build (`yarn.lock` verified to differ only in registry URL, `integrity` hashes unchanged). Source-tree counterparts are restored to official originals; used temporarily only if from-scratch image builds hit slow registries / OOM on this host, per `nms/official/README.md`, then restored. |
| `network/setup_ran_ctrl_net.sh` + `magma-ran-bridge.service` | **Required** | `br-ran` (`172.21.0.1/24`, `fd00:21::1/64`) and the `enb_ran_h` / `gnb_n2_h` veth pairs are prerequisites for `sctpd` listening on `172.21.0.1:36412/38412`. systemd restores the bridge with `--bridge-only` at boot; test scripts attach container veths idempotently afterward. |
| `network/setup_virtual_nics.sh` + `magma-virtual-nics.service` | **Required (when no second physical NIC exists)** | Answers and implements "can the environment start with only one physical NIC": yes. Provides `status`/`auto`/`virtual`/`physical` modes, veth/dummy implementations, IPv6 protection, safe `--restore` rollback, and an optional boot unit. |
| `tests/srslte/*` (all) | **Required (4G UE tests)** | `docker-compose.yaml`, `config/` (including simplified `srslte_init.sh` and gate-wait logic, native `all_level=warning` + `s1ap_level/nas_level=info` + `file_max_size=51200` log caps), and `scripts/start_and_test_4g.sh` form the one-click 4G test body; `scripts/setup_s1u_veth.sh` wires S1-U OVS / NAT / tc fix and sets explicit `bfd:enable=false` to prevent OVS BFD `TEID=0` packets triggering srsENB GTP-U warnings; `scripts/setup_nms.py` idempotently configures eNB/APN/subscriber on NMS via `https://magma-test.localhost` (see Section 2.1). |
| `tests/ueransim/scripts/add_5g_subscriber.py` | **Keep (5G subscriber provisioning tool)** | Run standalone when the local `subscriberdb` lacks an `ACTIVE` test subscriber (provisions via NMS API), then `docker restart subscriberdb` to trigger a startup full sync; can also be run via CLI to create dual-mode or other IMSI subscribers. |
| `tests/ueransim/*` (everything else) | **Required (5G UE tests)** | both `nr_gnb` and `nr_ue` consume SWR image `cn_5gc/docker_ueransim:v3.2.8-magma` (manifest digest `sha256:5b30ee3a...`) with the patched `nr-gnb` baked in (sha256 `ae88a50e...`; fixes Magma v1.9.0 `oai-asn1c` dropping IE121 and 16B extended header incompatibility with stock OVS 8B decapsulation; no bind mount); the local build toolchain (`Dockerfile`, `scripts/patch_nr_gnb.py`, `nr-gnb-patched`) was removed 2027-01-03 — pull the image instead (archive: `.kx/backups/ueransim-image-build-removal-20270103/`); `patch_pipelined_stock_ovs.py` (removes `qfi` field unsupported by stock OVS and fixes 5G uplink `in_port` match); `scripts/setup_n3_veth.sh` (N3 tunnel port explicit `bfd:enable=false`), `scripts/start.sh` (bring-up: network + compose up + N2/N3 wiring + NG-Setup wait), `scripts/stop_and_cleanup.sh`, `config/*.yaml`, `docker-compose.yaml` are all directly invoked in the test chain. |

### 4.2 Class 2: Non-Essential or Dangerous, Deleted (Backed Up Before Deletion)

| Deleted item | Audit conclusion | Reason and replacement |
|---|---|---|
| `/root/agw_install_docker.sh` (official v1.8 install script) | **Dangerous, deleted** | Would `rm -rf /opt/magma`, edit GRUB `net.ifnames=0 biosdevname=0` (renaming all NICs after reboot and breaking configs), rewrite netplan/ifupdown, `apt purge unattended-upgrades`, and install focal OVS packages depending on `libssl1.1` (jammy has `libssl3`, uninstallable). Replaced safely by `agw/install_agw.sh`. |
| Original `/var/opt/magma/docker/agw_upgrade.sh` | **Dangerous, replaced and backed up** | Ran unconditional `docker pull` (could hang daemon), global `docker stop`, deleted unrelated containers, and `docker system prune -af`. Replaced by hardened version; original backed up as `agw_upgrade.sh.before`. |
| `/root/5gc/magma/deploy/agw/setup_agw_host.sh` + `configs/*.yml` + `env` | **Obsolete and dangerous, deleted after backup** | Early one-shot host init script: hardcoded deprecated old UE pool `192.168.128.1/24` and old S1AP address; unconditionally overwrote `/var/opt/magma/docker/docker-compose.yaml` and `.env`. Useful OVS/sysctl init logic was absorbed into step 8 of `install_agw.sh`; script body deleted. |
| `/root/5gc/magma/deploy/orc8r/pull_images.sh` | **Non-essential and incomplete, deleted after backup** | Pulled only 3 images (`postgres:14`, `controller:1.9.0`, `nginx:1.9.0`), omitting `elasticsearch`, `kibana`, `maria`, fluentd base image, etc. — running it could never bring up full Orchestrator and misled users. Deleted. |
| `/root/5gc/magma/deploy/orc8r/docker-compose.full-override.yml` (old source-tree path) | **Merged into complete single file, deleted after backup** | Its prebuilt images and full `test`/`postgres_test` definitions are all inlined into this directory's sole `orc8r/docker-compose.yml`; no override file needed. The entire `/root/5gc/magma/deploy` directory was backed up and deleted; source repo no longer has `?? deploy/`. |
| `orc8r/docker-compose.full-override.yml` and `nms/docker-compose.local-override.yml` temporarily staged in this directory during round 1 | **Retired and moved out of production directory after backup per "no overrides" rule** | Effective config of both files is 100% inlined into this directory's complete `orc8r/docker-compose.yml` (15 services) and `nms/docker-compose.yml` (3 services); no override files remain in the production directory. Originals backed up under `retired_override_files/` (audit archive only — never stack them again with `-f`). Note: the original `.env` and `docker-compose.local-override.yml` under `/root/5gc/magma/nms/` created at first install belong to pre-existing source-directory files and were left unmodified for compatibility with running containers' historical labels and `dev_setup.sh`, but none of this directory's scripts or compose files read them. |
| `tests/srslte/logrotate.magma-srslte` | **Redundant template, deleted after backup** | Never installed to `/etc/logrotate.d/` and never called by any script; unnecessary once native srsLTE `all_level=warning` + `file_max_size=51200` (KB) caps log volume at the source (backed up in `/root/5gc/backups/magma_script_simplify_*`). |
| `/root/5gc/5gc-deployments/setup_ran_ctrl_net.sh` (old location) | **Deleted after migration** | Script moved to `network/setup_ran_ctrl_net.sh`; `/etc/systemd/system/magma-ran-bridge.service` updated to the new path and verified `active`/`enabled`. No scripts scattered at the repo root anymore. |
| Earlier idea of putting verbatim official files directly in production execution locations (rearranged under "official first + safety/single-file constraints") | **Reorganized into `official/` archive + official-base single files** | Read-only testing proved: bare official Orchestrator `docker-compose.yml` alone fails `config -q` because `nginx` has no `image`/`build`; bare official NMS `docker-compose.yml` passes `config -q` but relative `./api` etc. mount empty directories once moved out of the source tree and `0.0.0.0:8081` collides with `enodebd` on `192.168.60.100:8081`; running official `agw_install_docker.sh` / `agw_upgrade.sh` / `run.py` directly damages this host (evidence in each `official/README.md`). Therefore: minimal-edit single files on official bases + verbatim official originals in `official/` + hardened wrapper entry points. |
| `/root/5gc/5gc-deployments/srslte/magma/` (including ~4.0 GB old runtime logs) | **Deleted after migration** | All valid scripts/configs moved to `tests/srslte/` and renamed `docker-compose.yaml`; all 4 test container mounts switched to the new directory and verified. ~4 GB historical logs are runtime artifacts — not migrated or archived (`.gitignore`d). The 4 small `.bak.before_ipchange` files in the old directory were included in the small-files archive. |
| `/root/5gc/5gc-deployments/ueransim/magma/` | **Deleted after migration** | All valid scripts/configs moved to `tests/ueransim/` and container mounts pointed to the new directory, verified. Old `.bak.before_ipchange` small files included in the archive. |
| `/root/5gc/magma/.staging_magma` | **Temporary staging, deleted** | Intermediate incomplete copy used while assembling the production directory; deleted after assembly acceptance to prevent accidental use. |
| 192 debug/install leftover targets under `/tmp` (~1.8 GB) | **Non-essential, deleted** | Included `agw_gateway_c.tar` (1.26G image export), `oai_mme_bin` / `oai_mme_patched` (121MB temp binaries each, extractable anytime via `docker cp` from running container), `oai_libs.tar` / `oai_rootfs` (offline rootfs debug artifacts), `nr-gnb.dis` (35MB disassembly text, reproducible with `objdump` from retained `/tmp/nr-gnb-orig-magma-5g`), `nr-gnb-bin` / `uera_libs` / `agw_official_roles` / `agw_ref` / `agw_role_stray_var_root` / `__pycache__`, debug `.asm`/`.gdb`/`.cpp` snippets, `ngap_msg_*.bin`, one-off `run_decode*.py` / `trace_*.py` / `parse_of_err*.py`, packet captures and test logs. Before deletion, a script scanned `/proc/[0-9]*/fd` and confirmed **0 files were open by processes**. |

### 4.3 Class 3: Look Redundant or Temporary, but **Intentionally Kept — Do Not Delete**

| Kept item | Why it must be kept |
|---|---|
| Main body of `/root/5gc/magma` source repo (`MAGMA_SRC`) | **Compose files themselves no longer need to be read from the source tree** (Orchestrator/NMS compose are fully inlined in this directory, AGW compose is here and matches the running copy), but running containers still bind-mount real directories/files from the source tree: `.cache/test_certs` (controller/nginx/fluentd certs), `orc8r/cloud/docker/controller/supervisord.conf`, `orc8r/cloud/docker/fluentd/conf` (actual mount source of running fluentd), `orc8r/cloud/docker/metrics-configs` (prometheus/alertmanager configs), and the 7 NMS source subdirectories. Also `install_agw.sh` reads it when seeding `/etc/magma` default configs and templates on a new machine. |
| `/root/5gc/magma/nms/` (including original `.env` and untracked `docker-compose.local-override.yml` left from first install) | Running `magmalte` container directly bind-mounts its `api`/`app`/`config`/`generated`/`scripts`/`server`/`shared` subdirectories (this directory's complete compose also mounts the same dirs via `${NMS_SRC}`), and its historical `config_files` label also points here. The original `.env` and local-override inside it are kept untouched for compatibility with `dev_setup.sh` and historical labels, but `deploy_nms.sh` and this directory's `nms/docker-compose.yml` **never read them**. Deleting the source subdirectories or moving `nms/` breaks NMS mounts. |
| `/root/5gc/magma/.cache/test_certs` | This directory's complete `orc8r/docker-compose.yml` mounts certs via `${MAGMA_SRC:-/root/5gc/magma}/.cache/test_certs` absolute path (NMS `secrets` also point to `admin_operator.*` here), matching running container mount sources. Deleting it breaks controller/nginx/fluentd certs and NMS secrets. |
| `/var/opt/magma/{configs,certs,tmp,docker,fluent-bit,network}`, `/var/log/magma`, `/etc/magma`, `/etc/openvswitch`, `/etc/snowflake` | Actual bind-mount sources and runtime config locations for the 22 AGW containers. `/var/opt/magma/configs/*.bak*` are historical config backups; `/var/opt/magma/network/backup/*.orig` are original YAMLs saved by the virtual-NIC script before its first modification — `--restore` relies on them to restore original interface names. |
| `/opt/magma` | Legacy clone directory (`git describe` is `v1.8.0-12-g8c65755b74`, not the v1.9.0 baseline). `install_agw.sh` now prefers `/root/5gc/magma` (v1.9.0) by default and only falls back to `/opt/magma` with a version warning if `/root/5gc/magma` lacks config directories. Per red lines do not delete `/opt/magma`, and do not treat it as the source of v1.9.0 official files. |
| `/tmp/nr-gnb-orig-magma-5g` (9.0 MB) | Original binary cache `ORIG_CACHE` of `tests/ueransim/scripts/patch_nr_gnb.py` (sha256 strictly matching stock `nr-gnb`). Keeping it lets the script generate the patched binary offline without image cache. If deleted, the script also re-extracts it automatically via a temporary `docker create`/`cp`, so keeping it just saves that step. **Script removed 2027-01-03** (image pulled from SWR); this cache is now unused and can be deleted. |
| Other retained `/tmp` items (77 top-level items) | (1) Active runtime state: `sctpd_downstream.sock`, `sctpd_upstream.sock`, `flb-storage`, `envoy_controller.INFO` and `envoy_controller.volte.root.log.INFO.*`; (2) Screenshots referenced by docs: `nms_*.png` (~45 images referenced by `ORC8R_CONTAINER_DEPLOYMENT.md`), `test_healthz.png`; (3) Backups referenced by docs: `script_70-secondary-itf.yaml.bak` (early netplan adjustment backup, 195B), `magma_swagger.yml` (pre-existing file from 2025-04); (4) System/IDE/X11/SSH sockets and private dirs: `.X11-unix`, `mcp-*.sock`, `qodercn-*.sock`, `ssh-*`, `systemd-private-*`, `snap-private-tmp`, `pyright-*`, `vscode-typescript0`, etc. |
| `/tmp/classifier.py.orig` inside the running `pipelined` container | Lives in the **container writable layer** (not host `/tmp`); it is the original backup used by `patch_pipelined_stock_ovs.py` to roll back the patch. Never delete it. |

### 4.4 Cleanup Statistics, Backup Locations, and Restore Methods

- **Disk space freed**: round 1 deleted **197 top-level targets**, freeing **5,929,484,288 bytes (~5.52 GiB)**; then backed up and deleted source-tree `/root/5gc/magma/deploy` (728 KiB, untracked directory), so `git status` in the source repo no longer shows `?? deploy/`.
- **Zero collateral damage during cleanup**: no git-tracked files were deleted (non-Magma files under `srslte/` and `ueransim/` in the `5gc-deployments` repo were kept intact, `git status` showed no `D` records); all AGW, Orchestrator, and NMS containers stayed healthy; FlClash config/processes/policy routing were never modified.

Backup directory: `/root/5gc/backups/magma_restructure_20270101_183149/`

| Backup file | Contents | How to restore / inspect |
|---|---|---|
| `deleted_scripts_and_configs.tar.gz` (~12.9 MiB) | All non-`.log` files and symlinks **<= 2 MB** among round-1 deleted targets (scripts, configs, yaml, py, sh, `.bak.before_ipchange`, etc., including all small scripts inside directories) | List members: `tar -tzf <archive> \| less`<br>Extract one file to stdout: `tar -xzf <archive> -O root/5gc/5gc-deployments/srslte/magma/setup_s1u_veth.sh.bak.before_ipchange`<br>Full restore (careful, writes back to original absolute paths): `sudo tar -xzf <archive> -C /` |
| `source_repo_deploy_dir_backup.tar.gz` (~580 KiB, 34 items) | Complete `/root/5gc/magma/deploy/` (including `agw/`, `orc8r/`, 20 `.gem` files); member integrity verified item by item after packing | Full restore: `sudo tar -xzf /root/5gc/backups/magma_restructure_20270101_183149/source_repo_deploy_dir_backup.tar.gz -C /` |
| `agw_upgrade.sh.before` | Original `/var/opt/magma/docker/agw_upgrade.sh` before hardened replacement | Audit reference only; not recommended to restore to production (contains global stop/prune) |
| `magma-ran-bridge.service.before` | systemd unit version before pointing to the new path | For `diff` comparison |
| `retired_override_files/` (`orc8r__docker-compose.full-override.yml`, `nms__docker-compose.local-override.yml`) | As-is backups of the two override files moved out of the production directory per "complete single compose file, no override" rule (effective content 100% inlined into new complete compose files) | Audit comparison only — **never** copy back into the production directory or load with `-f` |
| `DELETED_FILES_MANIFEST.txt` | Full deletion list, reasons large binaries/logs were not packed and how to regenerate them, reasons for kept items, old-to-new path mapping, round-2 `deploy/` deletion appendix (Addendum 1) and override retirement merge appendix (Addendum 2) | Read directly |

> **Why large binaries and logs are not in the tar archives**: image export tars (regenerable with `docker save`), binaries extractable from containers (`docker cp oai_mme:/...` anytime), disassembly text reproducible by `objdump` on retained original binaries, and rotating runtime logs are all **regenerable or runtime artifacts**. Backing up all small scripts, configs, and patch source files completely preserves every piece of manual work.

---

## 5. Virtual NIC Option When No Second Physical NIC Exists (`setup_virtual_nics.sh`)

### 5.1 Conclusion: Yes — A Single Physical NIC Can Fully Start and Pass Both 4G and 5G

Official Magma documentation recommends two physical NICs on the gateway (one for the `nat_iface` egress, one for S11/management/eNodeB), but under Docker `host` network mode this is **not a hard requirement**:

1. **All AGW containers use `network_mode: host`**: any interface on the host (including `veth` or `dummy` virtual interfaces) is directly visible to `magmad`, `oai_mme`, `pipelined`, and `enodebd`.
2. **`enodeb_iface` / `s11_iface_name` do not strongly depend on physical hardware in code** (verified against v1.9.0 source and running containers):
   - `pipelined` only does optional IRQ affinity / `ethtool` tuning on `enodeb_iface` (wrapped in `try/except`, `dp_irq` off) and IPv6 neighbor discovery (as long as the interface has an IPv6 address); `downlink_ip_address=10.60.0.1` is explicitly configured so no IP is read from `enodeb_iface`; `ebpf.enabled=false`.
   - `oai_mme`'s S11 address comes from the IPv4 that `generate_oai_config.py` reads on that interface.
3. **Keep IPs unchanged, change only the interface name**: put the former second NIC's `192.168.60.100/24` (plus IPv6 `fd00:60::1/64` and link-local `fe80::` addresses) on virtual interface `magma_s1`. AGW's S11 IP and TR-069 listen IP (`192.168.60.100:8081`) stay completely unchanged; only the interface name in `mme.conf` changes from `ens8` to `magma_s1`.
4. **All other network planes are completely untouched**:
   - S1AP / N2 control plane uses `br-ran` (`172.21.0.1`); `sctpd` is not restarted and is unaffected;
   - S1-U / N3 user-plane GTP-U uses veth pairs on OVS `gtp_br0`, not traversing `ens8`;
   - NAT / public internet egress uses `ens3` (the first physical NIC), always kept on the physical NIC.

### 5.2 Command Cheat Sheet

```bash
VNIC=/root/5gc/Auto5GC/5gc-deployments/magma/network/setup_virtual_nics.sh

# 1) Read-only status view (default action; never changes the system without --apply)
bash $VNIC
bash $VNIC --mode status

# 2) Recommended: auto mode — use physical NIC if a real second physical NIC is detected, otherwise create virtual NIC
sudo bash $VNIC --mode auto --apply

# 3) Force virtual NIC (default veth type, interface name magma_s1, auto-detects original ens8 192.168.60.100/24)
sudo bash $VNIC --mode virtual --apply

# 4) Use dummy interface type (lighter than veth, no peer port, but only a single interface with no internal peer)
sudo bash $VNIC --mode virtual --type dummy --apply

# 5) Simulate a "true single-physical-NIC machine": create virtual NIC and also set second physical NIC ens8 link DOWN
#    (ens3 is the first physical NIC and is never touched; script checks ens8 is a physical PCI device and not NAT_IFACE before allowing down)
sudo bash $VNIC --mode virtual --disable-physical-link --apply

# 6) One-click restore to physical second NIC (auto-restores IPv4 + global IPv6 fd00:60::1/64 + link-local, deletes virtual port, reverts YAMLs, safely restarts related containers)
sudo bash $VNIC --restore
# Equivalent: sudo bash $VNIC --mode physical --apply

# 7) Boot auto-restore (install only when the host will be rebooted in virtual NIC mode)
sudo bash $VNIC --install-boot-unit
# When restoring physical mode, the script automatically disables this unit so the virtual port is not recreated at boot
```

Main parameters:

| Parameter | Default | Description |
|---|---|---|
| `--mode status\|auto\|virtual\|physical` | `status` | `status` is read-only; `auto` uses physical if a second physical NIC exists, virtual otherwise; `virtual` / `physical` force the corresponding mode (requires `--apply` to execute; `--restore` executes automatically) |
| `--type veth\|dummy` | `veth` | Virtual interface implementation. `veth` is recommended by default (pair `magma_s1` <-> `magma_s1p` with real TX/RX queues and link semantics) |
| `--iface <name>` | `magma_s1` | Virtual interface name (<= 13 chars). **Safety guard**: if the name already exists and is a real PCI physical NIC with `/sys/class/net/.../device`, the script aborts with an error rather than overwriting |
| `--physical-iface <name>` | `ens8` | Name of the second physical NIC being replaced |
| `--ip-cidr <CIDR>` | Auto-detect original physical NIC IPv4 | Reads `192.168.60.100/24` on `ens8` by default; if it detects that IP has landed on `NAT_IFACE` (`ens3`), aborts immediately to protect egress |
| `--disable-physical-link` | Off | Virtual mode only: `ip link set down` on the original physical second NIC to simulate it being unplugged; state recorded in `ORIG_PHYS_LINK_DOWN`, restored to `up` on `--restore` |
| `--apply` | Off | Without `--apply`, `--mode virtual/auto/physical` only prints the plan (dry-run), never changes config or restarts containers |

### 5.3 What the Script Does on Switch / Restore (Safety Mechanisms)

- **State and original config backup**:
  - Before modifying YAMLs for the first time, backs up `mme.yml`, `pipelined.yml`, and `enodebd.yml` from `/var/opt/magma/configs/` verbatim to `/var/opt/magma/network/backup/<name>.orig` (never overwrites existing `.orig`).
  - Every apply writes `/var/opt/magma/network/virtual_nics.state` (mode `600`), recording `MODE/NIC_TYPE/VIFACE/IP_CIDR/ORIG_PHYS/ORIG_PHYS_LINK_DOWN/NAT_IFACE/ORIG_IPV6_GLOBAL`.
- **IPv6 crash-prevention protection (key fix from real testing)**:
  - When a Linux physical port goes `down` then `up`, if `keep_addr_on_down=0`, IPv6 addresses are lost or DAD is incomplete.
  - `ensure_ipv6_on_iface()` ensures the interface is `up`, `disable_ipv6=0`, and if no `fe80:` exists computes an EUI-64 link-local from MAC and applies it immediately with `nodad`; `--restore` also restores `ORIG_IPV6_GLOBAL` (`fd00:60::1/64`) from state. This guarantees `pipelined`'s `ipv6_solicitation.py` call `netifaces.ifaddresses(iface)[AF_INET6]` never raises `KeyError: 10`.
- **Switch flow (entering virtual mode)**: create veth/dummy -> migrate IPv4 (`ip addr replace`) and IPv6 -> if `--disable-physical-link` given, down `ens8` -> back up and update `mme.yml` / `pipelined.yml` / `enodebd.yml` interface names to `magma_s1` -> write state -> run `generate_oai_config.py` inside `magmad` container to regenerate `mme.conf` and grep-verify interface name -> **use only `docker restart`** to restart `oai_mme`, `pipelined`, `enodebd` in order (never recreate) and wait for healthy (<= 120s).
- **Restore flow (`--restore` / `--mode physical --apply`)**:
  1. Remove IPv4 from virtual port, bring `ens8` `up`, write back IPv4 and `ORIG_IPV6_GLOBAL` and run `ensure_ipv6_on_iface`;
  2. Update the 3 YAMLs' interface names (preferring original `s11_iface_name` recorded in `backup/mme.yml.orig`, i.e. `ens8`);
  3. Delete `magma_s1` virtual interface, delete `virtual_nics.state`, disable boot unit;
  4. After confirming physical port IPv6 is healthy again, run `generate_oai_config.py` to validate `mme.conf`, then `docker restart oai_mme pipelined enodebd` one by one and wait for healthy (never recreate).
- **Boot auto-start (optional)**: `--install-boot-unit` installs `magma-virtual-nics.service` into `/etc/systemd/system/` and enables it. At boot it runs with `--ensure-links-only` **before `docker.service`**: **it only rebuilds virtual links and IPs from state, never edits YAMLs or restarts containers**, avoiding boot-time flapping.

### 5.4 Usage Notes and Measured Results

> **Important usage tip**: switching or restoring NIC mode runs `docker restart oai_mme` (an MME restart clears existing UE contexts), so **after a mode switch completes, re-run the 4G script and the 5G bring-up once** to bring both UEs back online:
> ```bash
> sudo bash /root/5gc/Auto5GC/5gc-deployments/srslte/magma/scripts/start_and_test_4g.sh --no-recreate --skip-nms
> docker restart magma_nr_gnb magma_nr_ue && sudo bash /root/5gc/Auto5GC/5gc-deployments/ueransim/magma/scripts/setup_n3_veth.sh   # compose wait-loops restart nr-gnb and re-run nr-ue (auto re-attach; guard per ueransim/magma/README.md 5.2)
> ```
> - In `dummy` mode switches that do not break an existing L2 link, 5G online sessions can recover ping automatically via `sessiond` epoch sync; however `oai_mme` restart still clears 4G MME context, so 4G needs its script re-run to recover.
> - After rebooting the host in virtual NIC mode: if `--install-boot-unit` was installed, links recover automatically, then run the two test commands above to restore UEs; if the boot unit was not installed, run `sudo bash $VNIC --ensure-links-only` or simply re-run `--mode virtual --apply`.

**Completed end-to-end test records (all verified on this host)**:

| Scenario | Network state | AGW status | 5G UE test | 4G UE test |
|---|---|---|---|---|
| Virtual veth mode (`--disable-physical-link`, `ens8` DOWN, only one physical NIC `ens3` active) | `magma_s1` holds `192.168.60.100/24` + IPv6, `ens8` DOWN | All 22 services healthy | UE `10.60.0.14`, ping `10.1.0.1` avg ~2.77 ms (5/5, 0% loss), ping `223.5.5.5` avg ~24.4 ms (5/5, 0% loss), N3 flow counters 12/12 packets | `mme_connected=true`, UE `10.60.0.15`, ping `10.1.0.1` avg ~35.3 ms (5/5, 0% loss), ping `223.5.5.5` avg ~57.8 ms (5/5, 0% loss), S1-U flow counters 14/15 packets |
| `dummy` switch | `magma_s1` is dummy type | All 22 services healthy | Online session recovers automatically, ping 0% loss | `oai_mme` restart cleared context; 0% loss after re-running 4G script |
| Round 2 closed loop | virtual (auto-saved `ORIG_IPV6_GLOBAL=fd00:60::1/64`) -> `--ensure-links-only` -> `--restore` | All healthy, no IPv6 `KeyError` crash | 0% loss after restore | 0% loss after restore |
| Restore physical `ens8` mode (tested before this cleanup) | `ens8` `192.168.60.100/24` + `fd00:60::1/64`, `magma_s1` removed, no state file | All 22 services healthy | UE `10.60.0.17`, ping `10.1.0.1` avg ~1.5 ms, ping `223.5.5.5` avg ~24.8 ms, both 0% loss | UE `10.60.0.16`, ping `10.1.0.1` avg ~27.3 ms, ping `223.5.5.5` avg ~54.6 ms, both 0% loss |

---

## 6. Reliability Hardening of Test Scripts (Why Written This Way)

Three subtle issues causing "false success / false failure / intermittent 5G failure" were identified and fixed during real testing, and are now baked into the scripts:

1. **Ping loss assertions must include a leading space and use a here-string**:
   - `grep "0% packet loss"` also matches `"100% packet loss"`! So scripts uniformly use `grep -q " 0% packet loss" <<<"$OUT"` (`100%` is preceded by `0`, not a space, so it cannot match).
   - Why not `echo "$OUT" | grep -q` or `docker logs ... | grep -q`: under `set -o pipefail`, `grep -q` exits immediately upon matching and closes the pipe; the upstream command then receives `SIGPIPE` and exits with code `141`, making the whole pipeline return non-zero (false negative). Reading output into a variable first (`OUT=$(docker logs ... || true)`) and feeding it to `grep` via here-string `<<<"$OUT"` completely avoids this.
2. **`docker logs --since` timestamps must include `Z` (UTC marker)**:
   - This host's timezone is UTC+8. A bare `date -u +"%Y-%m-%dT%H:%M:%S"` without a timezone suffix is interpreted by the Docker daemon as local time (UTC+8), fetching logs from **8 hours ago** and misjudging long-released historical sessions as "not released". Always use `date -u +"%Y-%m-%dT%H:%M:%SZ"`.
3. **5G re-registration session race (historical: the removed `start_and_test_5g.sh` self-healed it; now manual)**:
   - Root cause: after gNB/UE container restart, if an old session has not finished releasing in `sessiond` and a new UE immediately initiates concurrent Registration / PDU Session Establishment, it collides with old rule versions not yet deregistered inside `sessiond` (logs show `RuleID ... doesn't have a version registered`), causing OVS table 13 to contain only `internal_default_drop_flow_rule` (drop everything).
   - Manual equivalent (see `5gc-deployments/ueransim/magma/README.md` 5.2): before (re-)attaching, wait until `docker logs sessiond --since 30s | grep 'Received stats for' | tail -1` shows `0 active sessions and 0 stale sessions`, or ~8s after seeing `Release request for session from IMSI: IMSI001010123456781` (release completes asynchronously). On failure, stop `nr-ue` with `pkill -INT -x nr-ue` (graceful PDU release), wait for cleanup, then re-attach.

---

## 7. Final Verification and Test Records (After Component-Directory Restructuring)

All checks below were run on **physical `ens8` mode** after this directory (`/root/5gc/Auto5GC/5gc-deployments/magma/`) was in place and old directories and source-tree `deploy/` were cleaned up:

### 7.1 Static and systemd Checks

- All `*.sh` passed `bash -n` (0 failures); all 4 `*.py` files (`setup_nms.py`, `patch_nr_gnb.py`, `patch_pipelined_stock_ovs.py`, `add_5g_subscriber.py`) passed `ast.parse`.
- `magma-ran-bridge.service`: `active` / `enabled`, `ExecStart=/root/5gc/Auto5GC/5gc-deployments/magma/network/setup_ran_ctrl_net.sh --bridge-only`.
- `magma-virtual-nics.service`: not installed in current physical mode (expected); `ExecStart` paths in both `.service` templates exist.
- `patch_pipelined_stock_ovs.py` idempotency check outputs `classifier.py already in desired state (idempotent no-op).`.
- `docker compose config` render verification: `fluentd` build context points to this directory's `orc8r/fluentd`; `postgres_test` (`magma_test` three env vars, `command`, `restart: always`) and `test` (`entrypoint`/`command`/`working_dir`/`depends_on`) fully inlined.
- **Complete single-file (no override) checks (all passed)**:
  - `find -iname '*override*'` under production `/root/5gc/Auto5GC/5gc-deployments/magma` is empty; `COMPOSE_FILE` in `orc8r/.env` and `nms/.env` is the single `docker-compose.yml`.
  - **Orchestrator deep equivalence**: recursive JSON diff of this directory's `orc8r/docker-compose.yml` single-file render (`config --format json`) vs the former "base + full-override + metrics" three-file combination showed **0 differences** across all 15 services and top-level volumes (0 differences both with `.env` and when invoked purely from `/tmp` defaults without `.env`); compared with live mounted containers via `inspect`, bind mounts have **0 mismatches**.
  - **NMS deep equivalence**: recursive JSON diff of this directory's `nms/docker-compose.yml` single file vs former "base + local-override" combination (services/volumes/networks/secrets) showed **0 differences** (no `!override` tags, port directly `127.0.0.1:8081:8081`); live NMS bind mounts **0 mismatches**.
  - **AGW / 4G / 5G single files**: `agw/docker-compose.yaml` is byte-identical to `/var/opt/magma/docker/docker-compose.yaml` (sha256 matches official v1.9.0 git blob; running AGW container `config_files` label is this single file, project name `agw`); running 4G and 5G container `config_files` labels confirmed to point only to their respective single files `tests/srslte/docker-compose.yaml` and `tests/ueransim/docker-compose.yaml`.
- **Official-first checks (added in that round, all passed)**:
  - `orc8r/docker-compose.yml` and `nms/docker-compose.yml` were generated by scripts directly reading the official text and applying minimal edits; **before writing to disk**, they asserted the newly rendered `config --format json` was deeply equal to the pre-change deployment files (Orchestrator 15 services, NMS 3 services both **0 differences**) before writing. After writing, single `-f` `config -q` from `/tmp` returned `rc=0` for both, and running bare `docker compose ps` in their respective directories correctly listed 11 running Orchestrator services and 3 running NMS services.
  - The `official/` archives under `agw/`, `orc8r/`, `nms/`, plus `nms/dev_setup.sh` and `orc8r/fluentd/Dockerfile.official` — 16 official files total — were all written from `git show HEAD:<path>` and checked one by one for sha256 equality with HEAD blobs after writing; official `override` filenames in the deployment tree: 0. (Their accompanying `official/README.md` index notes were written by us and have since been translated to English; all other 16 official files remain byte-identical.)
  - Source-tree `/root/5gc/magma/nms/Dockerfile` and `nms/yarn.lock` restored to verbatim official HEAD (`git hash-object` matches `HEAD` blob hash); after restoration, NMS compose `build.context`/`dockerfile` unchanged and running `magmalte` container unaffected. Full `git hash-object` comparison of all **3,623** tracked files on disk in the source tree: apart from 6 symlinks materialized as regular files (contents verified **100% identical** to official link-target blobs), **0 deviations from official HEAD** in file contents.
  - All `.sh` (including new official `dev_setup.sh` and archived official `*.sh`) passed `bash -n`; all `.py` (including `official/run.py`, `official/build.py`) passed `ast.parse`. Official `nms/dev_setup.sh` was **placed only, never executed**.
  - **Zero container disturbance in live script tests**: running `deploy_orc8r.sh` (read-only) and `deploy_orc8r.sh --up`, plus `deploy_nms.sh` (read-only) and `deploy_nms.sh --up`, all exited with code `0`; comparing full container IDs and states by service before and after showed Orchestrator's 12 containers (including `Exited(0)` `test`) and NMS's 3 containers **100% unchanged — zero created, zero recreated, zero restarted**. `install_agw.sh` was updated to deploy only this directory's `agw/docker-compose.yaml` (verified with `bash -n` and `cmp`; not executed on the live host so as not to touch the running environment).

### 7.2 Service Health and Container Identity Checks (Compared Repeatedly Before/After Tests)

- **AGW**: `start_agw.sh --check-only` exit code `0`, **all 22 services `healthy`** (explicitly excluding `liagentd` and `waitForHealthyPods`).
- **Orchestrator**: `deploy_orc8r.sh` exit code `0`, **all 11 long-running services `running`** (`alertmanager`, `controller`, `elasticsearch`, `fluentd`, `kibana`, `maria`, `nginx`, `postgres`, `postgres_test`, `prometheus`, `prometheus-cache`).
- **NMS**: `deploy_nms.sh` exit code `0`: `magmalte running (healthy)`, `nginx-proxy running`, `postgres running`.
- **AGW container IDs unchanged throughout** (proving zero recreate; writable-layer patch intact):

| Container | Container ID (full) |
|---|---|
| `pipelined` | `d4b2ca7ba8f8e5f4347be348776ee0a110e3c96935439c80721d4eef61943c06` |
| `oai_mme` | `4d14e9c7ad2be87bd654e402960380abd7c2569a4d812e91bb4b3c18fb64f81e` |
| `sctpd` | `88856c24e1b2ffbb822191e7833b676aa8631d3ff73ebaba8d12a4861da6defe` |
| `magmad` | `473eae00ccefc909db88415c54ca1d3bc1029c9d918c157fb2151e294bd8f48b` |
| `enodebd` | `95504f7daec4664e4208ace91427db15b2950e42167f221504d61c4c9a05451e` |

### 7.3 UE Test Script Run Results (Both Passed on First Attempt, Exit Code 0)

| Test | Command run | Result |
|---|---|---|
| **5G SA** | `bash tests/ueransim/start_and_test_5g.sh` | `EXIT_CODE=0`, succeeded on `attempt 1/3`. NG Setup succeeded -> UE registered -> PDU Session got **`10.60.0.17`** (`uesimtun0`) -> `ping 10.1.0.1` **5/5, 0% packet loss** (RTT min/avg/max = `1.056/2.482/3.880 ms`), `ping 223.5.5.5` **5/5, 0% packet loss** (RTT min/avg/max = `22.674/24.682/26.463 ms`). N3 `cookie=0x6e7732` flow counters incrementing (12 uplink, 9 downlink packets). |
| **4G LTE** | `bash tests/srslte/start_and_test_4g.sh --no-recreate --skip-nms` | `EXIT_CODE=0`. Gated wiring -> S1 Setup -> UE attach got **`10.60.0.16`** (`tun_srsue`) -> `ping 10.1.0.1` **5/5, 0% packet loss** (RTT min/avg/max = `11.333/28.803/36.448 ms`), `ping 223.5.5.5` **5/5, 0% packet loss** (RTT min/avg/max = `45.353/54.569/60.868 ms`). S1-U `cookie=0x6e7731` flow counters incrementing (14 / 16 packets). |

- UE container mount check: `/mnt/srslte` of `srsenb_zmq` / `srsue_zmq` both point to `.../magma/tests/srslte/config`; `/UERANSIM/build/nr-gnb` of `magma_nr_gnb` is the patched binary baked into image `cn_5gc/docker_ueransim:v3.2.8-magma` (sha256 `ae88a50e...`, no bind mount; `magma_nr_ue` uses the stock `v3.2.8` image).

### 7.4 Network, FlClash, and Git Red-Line Checks

- Network in physical mode: `ens3` `192.168.100.12/17`, `ens8` `192.168.60.100/24` + `fd00:60::1/64` all `UP`; `magma_s1` absent; no `virtual_nics.state` under `/var/opt/magma/network/` (only `backup/*.orig` kept).
- `br-ran` (`172.21.0.1/24` + `fd00:21::1/64`), `gtp_br0` (`10.60.0.1/24`), `mtr0` (`10.1.0.1/24`) all normal.
- FlClash `ip rule` still has the original 8 baseline rules (`9000`, `9001`, `9002` x2, `9003` x3, `9010 nop`, table `2022`), never touched.
- Git status (snapshot at that check): `5gc-deployments` repo had only `M README.md` (deployment repo's own root README) and `?? magma/` (this deployment directory), with no tracked files deleted; Magma source repo `/root/5gc/magma` had only untracked `ORC8R_CONTAINER_DEPLOYMENT.md` (this deployment's detailed overview document) and `nms/docker-compose.local-override.yml` (left untouched from first install, not read by this directory's scripts), with no tracked source files deleted or content-modified (`nms/Dockerfile`, `nms/yarn.lock` restored to official HEAD).

### 7.5 Core-Network Stop -> Script Recovery -> 4G/5G Test and eNB Log Governance Verification (2027-01-02)

This section records real "stop the Magma core network, restart it with the scripts, and re-test" plus the script-simplicity audit. All pre-change files were backed up to `/root/5gc/backups/magma_script_simplify_20270102_130910/` (including snapshots of all 43 container IDs, FlClash `ip rule`, `classifier.py` sha256, a forensic copy of the unlinked old `enb.log`, and full 4G/5G test output logs).

#### A. Core-Network (22 AGW Services) Stop and Script Recovery

| Phase | Action (no `down`, no recreate, no container deletion at any point) | Measured result |
|---|---|---|
| Pre-stop baseline | 5G UE (old session `10.60.0.17`) ping `10.1.0.1` | 3/3, **0% packet loss**; all 43 container IDs and 5 baseline full IDs recorded |
| Stop core network | First verified compose `project` label was `agw` on every container, then explicitly `docker stop -t 15` on the 22 long-running AGW containers | Stopped in 23s, **22/22 `exited` (running=0)**; no SCTP listener on `36412`/`38412`, `/proc/net/sctp/assocs` associations dropped to zero; `start_agw.sh --check-only` returned `rc=1` (all unhealthy) |
| Isolation during outage | Checked Orchestrator / NMS / srsLTE / FlClash | Orchestrator 11 services still running, NMS 3 containers still Up, 4G 2 containers still running; FlClash 3 processes and `ip rule` completely untouched |
| Existing user plane during outage | Old 5G UE ping `10.1.0.1` and `223.5.5.5` | **Still 0% packet loss** (expected: host `ovs-vswitchd` runs independently of AGW containers and the 114 already-installed OpenFlow session flows in `gtp_br0` keep forwarding; control plane is down and new UEs cannot attach, so existing-session ping alone cannot tell whether the core network is up or stopped) |
| Script start recovery | `bash agw/start_agw.sh` (`docker start` for existing containers) | **All 22 services `healthy` after 35s**, `rc=0`; `start_agw.sh --check-only` `rc=0` (22 healthy) |
| Zero-recreate proof | Compared full container IDs across the host and `classifier.py` sha256 | **Changed container IDs across all 43 containers on host: `[]`** (including exact match on all 5 baseline IDs); `classifier.py` sha256 before and after both `f9dc9544fc5d9f8bf5bf05716ba60d50783e5d18bb53f8c857dfd27506da8ea4`; S1AP (`172.21.0.1:36412 <-> 172.21.0.110`) and N2 (`172.21.0.1:38412 <-> 172.21.0.120`) SCTP associations re-established |

#### B. Root-Cause Conclusions for "eNB Logs Keep Reporting Errors" and Before/After Governance Comparison

Conclusion: **Neither the core network nor the eNB itself (the S1AP link) was broken. Four independent issues combined to create the impression of "constant error spam", and only one of them ("the old UE becoming a zombie after implicit detach") actually affected that old UE's own traffic.**

1. **The only warning continuously flooding eNB logs** was 14,628 lines of `[GTPU] [W] Received GTPU S1-U message with TEID In=0x0` in the file log (`[E]` errors: **0 lines**): packet capture + OVSDB proved that **BFD** had historically been left enabled (`bfd:enable=true`) on OVS tunnel port `g_6e47f50a`. OVS encapsulated BFD probes inside **GTP-U with `TEID=0`** (inner `169.254.1.1 -> 169.254.1.0:3784`, once every 5s) to eNB `10.245.71.110:2152`; srsENB rejected `TEID=0` and replied with `GTPU Error Indication`.
2. **Why `enb.log` was invisible in the directory**: the `/mnt/srslte/enb.log` opened by `srsenb` had been unlinked (fd 3 pointed to `/ (deleted)`), so the process kept writing to the deleted inode until restarted, at which point a new visible file was created.
3. **What was "partially abnormal" in LTE was the old 4G UE session, not the base station / core network**: the eNB process had run continuously for 17h45m without restarting (the 4 startup banners in `docker logs` were historical stdout from 4 test restarts the previous day), and `Disconnecting` was normal idle RRC release with no traffic (~60s). However, the MME (`/var/log/MME.INFO`) fired `Expired- Implicit detach timer for ue_id 7` at `2027-01-01 13:08:01Z` (MME clock 14:08:01 — MME clock runs 1h ahead of UTC; non-standard log format, not standard glog) and deleted the UE context (`detach_success` in `docker logs`), while `srsue` was not restarted and still held its old GUTI and old IP `10.60.0.16`. Real testing with the old UE ping triggered a `Service Request` that the MME rejected with **`cause=9` (`EMM_CAUSE_UE_IDENTITY_CANT_BE_DERIVED_BY_NW`)** and logged `ERROR ... UE Context not found!`; the UE then entered a `Cell Reselection` log loop every ~22.5ms, which combined with `all_level=info` + `file_max_size=-1` grew `ue.log` to **1.42 GB**. Restarting the UE for a full fresh Attach fixes it.
4. **Minor startup stdout noise in `docker logs`**: `cp: cannot stat '/mnt/srslte/rb_ue_zmq.conf'`, `sib_ue_zmq.conf` and `avahi-daemon: unrecognized service` / `Removing stale PID file` came from upstream `srslte_init.sh` unconditionally running `cp` and calling avahi. The `enodebd` container warning `expected IP addresses are ('192.168.60.142', '10.0.2.1')` comes from upstream `enodebd_iptables_rules.py` comparing against hardcoded `EXPECTED_IP4` — non-fatal (iptables rules are still applied normally).

Governance measures and measured effects:

| Item | Before governance | After governance (measured) |
|---|---|---|
| OVS tunnel port BFD and port options | `g_6e47f50a` `bfd.enable=true`; port carried `options:csum=false` unsupported by stock OVS; leftover dead port `g_0000000000000000` (`ofport=-1`, `remote_ip="::"`) kept logging OVS `Invalid argument` WARN | Both scripts and live state set `bfd:enable=false` (`bfd_status: {}`); scripts dropped `options:csum=false` (UDP checksum fix was already done by step 7 `tc csum udp`); after deleting unreferenced `g_0000000000000000`, **new lines added to OVS `ovs-vswitchd.log` in 15s: 0** |
| `enb.log` | File deleted (`/ (deleted)`), 2.69 MB containing 14,628 TEID=0 `[W]` lines | Regenerated normally as a visible file, **54 lines / 4 KB, `[E]`=0, `TEID In=0x0`=0**, only clean S1AP signaling (`s1ap_level=info`) |
| `ue.log` | **1.42 GB**, RRC reselection measurements every 22.5ms | **59 lines / 4 KB, `[E]`=0**, `all_level=warning` + `nas_level=info` + `file_max_size=51200` (50 MB per-file cap), ending with `Network attach successful. APN: internet, IP: 10.60.0.18`; old 1.42 GB file confirmed to have 0 open handles and deleted to reclaim space |
| Startup stdout noise | `cp: cannot stat` (UE rb/sib), `avahi-daemon`, dbus stale PID | After simplifying `srslte_init.sh` (96 -> 74 lines, BSD header kept), all **0 occurrences**; only `Configuring component` / `Deploying component` remain |

#### C. Post-Recovery 4G / 5G Tests (4G and 5G Online Simultaneously)

| Test | Command | Exit code / duration | Measured result |
|---|---|---|---|
| 4G LTE (keep containers, restart processes) | `bash tests/srslte/start_and_test_4g.sh --no-recreate` | `rc=0` / 74s | NMS `mme_connected=true, enodeb_connected=true`; UE full Attach got **`10.60.0.18`** (`tun_srsue`); clean route table (removed erroneous `10.60.0.0/24 dev tun_srsue`, keeping only `10.1.0.1/32` and `223.5.5.5/32`); ping `10.1.0.1` 5/5 and follow-up 10/10 x2 all **0% loss** (an immediate 1-packet/20% blip right after OVS port reconfiguration recovered to 0% loss on both immediate 10-packet re-tests); ping `223.5.5.5` 5/5 **0% loss** |
| 5G SA (including new subscriber idempotency self-check) | `bash tests/ueransim/start_and_test_5g.sh` | `rc=0` / 89s (passed on `attempt 1/3`) | Subscriber self-check found `IMSI001010123456781` already `ACTIVE` locally (skipped API write and `subscriberdb` restart); NG Setup succeeded; UE got **`10.60.0.19`** (`uesimtun0`); ping `10.1.0.1` and `223.5.5.5` both **0% loss** |
| Dual-RAT concurrency and final checks | `sessiond` stats, `start_agw.sh --check-only`, FlClash checks | All passed | `sessiond` reports `2 active sessions and 0 stale sessions` (4G `.18` + 5G `.19` online simultaneously); 22 services healthy; all 43 container IDs on the host identical to pre-stop; FlClash `ip rule` `diff` against pre-stop snapshot is empty, 3 process PIDs unchanged |

---

## 8. FAQ and Safety Red Lines

### 8.1 Is It Normal to See These Messages in Logs / Output?

- `generate_oai_config.py` prints `ERROR:root:Error retrieving config ... key not found`: **normal noise**. The script probes optional config keys from a fixed list (such as unenabled eBPF / special parameters), logs an error on missing keys and falls back to defaults; script exit code remains 0 and generated `mme.conf` / `spgw.conf` are correct.
- `setup_nms.py` getting HTTP `400` or `500` on the first POST of an already-existing resource, then `204` on PUT: **normal idempotent behavior**. The script tries create first, then falls back to update (PUT 204) if it already exists. Subsequent GET of an UNMANAGED eNodeB returning `"config": null` and `enodeb_configured: false` is also expected official serialization for externally managed mode (check `mme_connected` / `enodeb_connected` for real state).
- NMS eNodeB page `Transmit Enabled` showing red `Disabled` while the gateway `Ran` page shows ON: the UI card reads `managed_config.transmit_enabled`, which does not exist on a `UNMANAGED` eNodeB — a frontend display difference, not a fault. `Connection Status = Unknown` / `Gateway ID = Unsupported` on a subscriber `Overview` detail page are hardcoded placeholder strings in frontend `SubscriberDetail.tsx`; for real session state check **Subscribers -> Sessions** or API `/subscribers/{imsi}` `state.subscriber_state`.
- Periodic `pipelined` `send_periodic_session_update error[StatusCode.DEADLINE_EXCEEDED] Deadline Exceeded` (about once every 10s, blocking 5s on timeout): **caused by an unfinished 5G UPF->SMF config-reconciliation RPC in official v1.9.0 — does not affect traffic**. `pipelined`'s `ng_manager/session_state_manager.py:157` calls `SetUPFSessionsConfig` (`DEFAULT_GRPC_TIMEOUT=5`), but official `sessiond`'s `SetInterfaceForUserPlaneAsyncService` never registers a CallData handler for this method (the constructor symbol count for `SetUPFSessionsConfigCallData` in the running binary is 0; startup logs only show `SetUpfNodeStateCallData` and `SendPagingRequest` registered), so requests are never dispatched server-side and the client always waits the full 5s timeout. This RPC only reconciles session configuration; datapath forwarding, `EnforcementStatsController` traffic stats, and PDU sessions all work (proven by 4G/5G ping with 0% loss). Per official-first policy, official container code is not modified to suppress it.
- `enb.log` / `ue.log` are now small by default (~4 KB and a few dozen lines): this is deliberate native log governance (`all_level = warning` + `s1ap_level/nas_level = info` + `file_max_size = 51200` KB rotation cap), and srsLTE uses asynchronous logging (flushes in 4 KB blocks or on exit), so **never judge attach from log file size** — check:
  - `ip addr show tun_srsue` inside the UE container for a `10.60.0.x` address;
  - `mme_connected` / `ues_connected` in NMS API `/enodebs/1202000091183FP0045/state`;
  - whether `subscriber_state` is `SESSION_ACTIVE`.
- First ping packet slow or dropped after ~70s idle: srsENB default `user-inactivity` (~70s without traffic) sends `UE CONTEXT RELEASE REQUEST` moving the UE to ECM-IDLE (still `EMM-REGISTERED`, keeping session IP). The first data packet triggers Paging + `SERVICE_REQUEST` to re-establish the connection, so scripts send **3 warm-up pings** before formal assertions. Seeing pool IPs climb (e.g. `.12`, `.14`, `.16`, `.17`) is normal because new addresses are allocated before old leases expire.
- Optional NMS module errors `/channels/stable` 404 and `/dp/lte-net/cbsds` 502: respectively the unenabled OTA channel module and Domain Proxy (CBRS-specific, not deployed), unrelated to LTE/5G core traffic.
- Domain names / NMS access confusion (`controller.magma.test`, `magma-test.localhost`, `api.magma.test`, 403 on `/`): see **Section 2.1** for the full matrix. In short: the 3 `controller/bootstrapper/fluentd` names must point to `127.0.0.1` in host `/etc/hosts` (already set); `magma-test.localhost` already resolves to `127.0.0.1` on this host; `api.magma.test` resolving to `28.0.0.x` (FlClash fake IP) does not affect this deployment; HTTP `403` with `USER_NOT_LOGGED_IN` on `/` or `/nms` just means you are not logged in — open `/user/login` first. From a remote PC use `https://<server-IP>/user/login` rather than `*.localhost`.

### 8.2 Mandatory Safety Red Lines (Protecting the Live Deployment)

1. **Never run `docker compose down` on project `agw`, `magma`, or `orc8r`**: labels confirm AGW containers belong to project `agw` (`config_files=/var/opt/magma/docker/docker-compose.yaml`) and 4G `srsenb_zmq`/`srsue_zmq` belong to project `magma` (`config_files=.../5gc-deployments/srslte/magma/docker-compose.yaml`). `down` on `agw` deletes all AGW containers (losing `pipelined`'s writable-layer patch and breaking core service), `down` on `magma` deletes the 4G UE containers, and `down` on `orc8r` stops the entire cloud stack. Scripts in this directory only run `up -d --no-deps` for the two test service names `srsenb_zmq srsue_zmq` (default mode adds `--force-recreate` which recreates only those two test containers; `--no-recreate` mode uses `restart`), never touching `agw` project containers; `down` is only allowed inside `5gc-deployments/ueransim/magma/scripts/stop_and_cleanup.sh` on the standalone project `-p magma-ueransim`.
2. **Never recreate AGW containers (`up -d --force-recreate` / rebuilding with changed mounts)**: the `pipelined` container writable layer holds the `classifier.py` patch (although `apply_configs.sh` and the 5G script auto-detect and reapply it, always prefer `docker restart`). All scripts forbid `--remove-orphans`, `docker system prune`, global `docker stop`, editing `/etc/docker/daemon.json`, or restarting dockerd.
3. **Never touch FlClash**: do not modify FlClash processes, config, or `ip rule` (priorities `9000`–`9010` / table `2022`, 8 rules total). Scripts here only add `MASQUERADE` (out `ens3` and `FlClash`) and `FORWARD` allow rules for the UE subnet `10.60.0.0/24`.
4. **Be extremely careful restarting `sctpd`**: `sctpd` binds SCTP `36412` / `38412`. Daily tests and virtual NIC switches (which only change S11 interface name `magma_s1` / `ens8`, while S1AP stays on `br-ran`) **do not need `sctpd` restarts**. Only when `s1ap_iface_name` in `mme.yml` changes does `apply_configs.sh` handle it in the safe order (stop `oai_mme` -> restart `sctpd` -> start `oai_mme`).
5. **Never casually `down` Orchestrator / NMS**: use `deploy_orc8r.sh` (read-only / `--up`) for Orchestrator daily ops; do not use `docker compose ... down` to stop the cloud stack. NMS may only be recreated with explicit `deploy_nms.sh --force-recreate` after confirming mount sources are `$NMS_SRC`, and only within the `magmalte` project.
6. **Never run dangerous verbatim upstream scripts directly on the live host**: archived upstream scripts under `agw/official/` and `orc8r/official/` (`agw_install_docker.sh`, official `agw_upgrade.sh`, `run.py`, `build.py` / `Makefile` `run`/`dev` targets, etc.) are **for comparison only** — never run them directly on this host and never copy them over the running copy in `/var/opt/magma/docker/`. Official `nms/dev_setup.sh` is only for first-time initialization of a brand-new NMS (running it on live NMS resets `admin@magma.test` password to `password1234`; do not execute outside first-time initialization).
