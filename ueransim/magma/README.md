# Magma Integrated 5G SA + UERANSIM Deployment and UE Attach Test Guide

This guide records how, in this environment, to enable **5G SA (Integrated 5G SA)** following the official Magma documentation
<https://docs.magmacore.org/lte/integrated_5g_sa> **without interrupting existing 4G (srsLTE eNodeB/UE)**, how to add 5G subscribers,
and how to use **UERANSIM v3.2.8** to deploy a gNB/UE and complete the full end-to-end test of **NG Setup -> 5G AKA registration -> PDU Session establishment -> user-plane ping**.

> Measured conclusions (all real components and real protocol stacks, no simulated signaling scripts):
> - **Current subnet plan (migration completed and verified)**: the UE address pool allocated by the core network is **`10.60.0.0/24`** (UPF `gtp_br0` bridge address **`10.60.0.1/24`**);
>   control-plane interfaces for AMF/MME, 4G eNB, and 5G gNB are all in **`172.21.0.0/24`** (`br-ran` `172.21.0.1`, eNB `ran0` `172.21.0.110`, gNB `n2_gnb` `172.21.0.120`).
> - 5G gNB: `magma_nr_gnb` (UERANSIM `nr-gnb` v3.2.8); N2 NGAP connects from `n2_gnb` (`172.21.0.120`) to `oai_mme` (AMF) `172.21.0.1:38412` (SCTP listened on by `sctpd`), NG Setup succeeds.
> - 5G UE: `magma_nr_ue` (UERANSIM `nr-ue` v3.2.8), IMSI `001010123456781`, passes 5G AKA (MILENAGE) authentication,
>   PDU Session established, `uesimtun0` gets IP **`10.60.0.14`** (DNN/APN `internet`; pool `.1`-`.11` reserved, allocatable `.12`-`.254`). In later re-tests IPs increment with lease history (e.g. `10.60.0.19` on 2027-01-02).
> - 5G user plane: `ping 10.1.0.1` (AGW `mtr0`) **5/5, 0% packet loss** (avg 4.03ms); `ping 223.5.5.5` (public IP via AGW NAT) **5/5, 0% packet loss** (avg 24.60ms).
> - 4G coexistence: external eNodeB `1202000091183FP0045` (container `srsenb_zmq`, S1AP `ran0` `172.21.0.110`, S1-U `s1u0` `10.245.71.110`) stays `MME Connected`;
>   4G UE `001010123456780` (container `srsue_zmq`, IP `10.60.0.12` at that test) after warm-up: `ping 10.1.0.1` **20/20 0% packet loss**, `ping 223.5.5.5` **10/10 0% packet loss** (latest simultaneous 4G+5G online state on 2027-01-02 used `10.60.0.18` and `10.60.0.19` — see Section 7.5 of `../../magma/README.md`).
> - NMS (verified by both real browser DOM snapshot and Chromium rendering): gateway `EPC` card `IP Block = 10.60.0.0/24`, `5G Features: Enabled`;
>   subscriber list shows both 4G and 5G subscribers `ACTIVE`; `Subscribers -> Sessions` shows session IPs simultaneously;
>   eNodeB IP `172.21.0.110` `MME Connected`; 5G subscriber `Data Usage` KPI chart renders normally with no red errors.

---

## 1. Architecture and Interface Topology

Integrated 5G SA in Magma v1.9.0 integrates the AMF inside the existing MME (`oai_mme`) process and reuses existing modules such as `subscriberdb`, `mobilityd`,
`sessiond`, and `pipelined` (UPF policy and OpenFlow programming):

- **N2 (NGAP / SCTP, port 38412) and 4G S1AP (SCTP, port 36412)**: both SCTP sockets are opened by the **`sctpd`** process
  (`ss -lnp | grep -E '36412|38412'` on the host shows `users:(("sctpd",...))`). On startup/reconnect `oai_mme` passes `MME_IPV4_ADDRESS_FOR_S1_MME`
  from `mme.conf` (currently `172.21.0.1/24`) to `sctpd` to bind via gRPC `SctpdDownlink/Init`; `oai_mme`'s built-in AMF reuses this address as its N2 listen address
  (the AMF section of `mme.conf.template` has no separate N2 bind IP field). All AGW containers use `network_mode: host`.
- **RAN control-plane bridge `br-ran`**: standard Linux bridge on the host (not OVS, pure L2 forwarding for SCTP, `br_netfilter` not loaded), IPv4 `172.21.0.1/24`, IPv6 `fd00:21::1/64`.
  IPv6 must be kept: `generate_oai_config.py` unconditionally calls `get_ipv6_from_if(s1ap_iface_name)` and fails with `KeyError` if the interface has no IPv6;
  with IPv6 configured it still renders `MME_S1_IPV6_ENABLED = "False";` (because `mme.yml` has `s1ap_ipv6_enabled: false`).
- **N1 (NAS over NGAP)**: carried inside the N2 SCTP connection.
- **N3 / S1-U (GTP-U, UDP port 2152)**: tunnel flows on OVS bridge `gtp_br0` (`datapath_type=netdev`) are managed by `pipelined`/`Classifier` (5G) and `oai_mme` (4G).
  In this environment the UPF `gtp_br0` bridge IP, `pipelined.yml` `downlink_ip_address`, and `bridge_ip_address` are all **`10.60.0.1`** (`10.60.0.1/24`),
  and `spgw.conf` has `SGW_IPV4_ADDRESS_FOR_S1U_S12_S4_UP = "10.60.0.1/24"`.
  eNB `s1u0` (`10.245.71.110/32`) and gNB `n3_gnb` (`10.245.71.2/24`) attach to OVS `gtp_br0` as GTP-U transport endpoints,
  communicating L2 directly with `10.60.0.1` via `/32` routes + permanent neighbors pointing to the `gtp_br0` MAC.
- **Note on ping targets**: `10.60.0.1` is the `gtp_br0` bridge IP and `pipelined` local-address protection (`nw_dst=<bridge_ip_address> actions=drop`) drops user-plane ICMP to it.
  **Do not use it for ping tests**; use **`10.1.0.1`** on `mtr0` to test local UPF/AGW gateway reachability.

```text
  5G control plane (172.21.0.0/24, RAN control Linux bridge br-ran, not OVS)
  magma_nr_gnb: n2_gnb 172.21.0.120/24 (ngapIp) --- veth --- gnb_n2_h (on br-ran 172.21.0.1/24)
                                                                     | SCTP 38412 (N2 NGAP)
  srsenb_zmq:   ran0   172.21.0.110/24 (s1c_bind_addr) - veth - enb_ran_h (on br-ran)  |  sctpd listens on 172.21.0.1:38412 and :36412
                                                                     | SCTP 36412 (4G S1AP)
                                                              oai_mme (MME + built-in AMF, network_mode=host)

  5G user plane and RF simulation
  magma_nr_ue (nr-ue)                         magma_nr_gnb (v3.2.8-magma image)
  uesimtun0: 10.60.0.14 (10.60.0.0/24)        eth0 (linkIp): 10.245.70.2      <- RF sim link only (UDP 4997)
  IMSI 001010123456781                        n3_gnb (gtpIp): 10.245.71.2    [N3 GTP-U UDP:2152]
        | RRC/PDCP sim (eth0 UDP 4997)              |   ^                  ^
        +----------------<---------------------------+   |                  |
                         (magma-ueransim-net, 10.245.70.0/24)                |
                                                            v                  v
                                        n3_ovs (host-side veth, OVS ofport=2001, cookie=0x6e7732 bootstrap flows)
                                                                   |
                                        OVS gtp_br0 (netdev, 10.60.0.1/24)  <--- 4G S1-U also passes here (s1u_ovs ofport=2000 <-> eNB s1u0 10.245.71.110)
                                        |  Table 0 5G tunnel flows (pipelined) / 4G flows (oai_mme) -> tables 1..20 (pipelined)
                                        |  Uplink: g_247f50a (tnl_pop) -> decap into host stack / mtr0 (10.1.0.1, ping target)
                                        |  Downlink: host return into LOCAL -> table 20 output:reg8 (=4 -> g_247f50a; 4G is reg8=5 -> g_6e47f50a)
                                        v
                                  g_247f50a (type=gtpu, key=flow, remote_ip=10.245.71.2, ofport=4)
                                        |  GTP-U encapsulation (tun_dst=10.245.71.2, tun_id=o_teid)
                                        +----------------> Egresses n3_ovs back to gNB n3_gnb

  Public / Internet return path: host iptables/nft NAT MASQUERADE (10.60.0.0/24 out ens3 / FlClash; only NAT/FORWARD rules added, never touch FlClash ip rule / processes / config)
  4G ZMQ RF: eNB eth0 172.22.1.2 (tcp://172.22.1.2:2000) <-> UE eth0 172.22.1.3 (tcp://172.22.1.3:2001), via srslte_mgmt (172.22.1.0/24, moved from 192.168.62.0/24 on 2027-01-03)
```

Address plan:

| Purpose | Address / Interface | Notes |
|---|---|---|
| UE address pool / DNN | **`10.60.0.0/24`**, DNN `internet` | Cloud `cellular/epc.ip_block` pushed to mconfig `mobilityd.ipBlock` and `pipelined.ueIpBlock`; shared by 4G and 5G. `mobilityd` hardcodes the first 11 addresses as reserved (`.1`-`.11` `RESERVED`), allocatable `.12`-`.254` (243 addresses); in the initial test 4G UE got `10.60.0.12` and 5G UE got `10.60.0.14` |
| UPF `gtp_br0` bridge address / N3 & S1-U address | **`10.60.0.1/24`** | `pipelined.yml` `downlink_ip_address: "10.60.0.1"`, `bridge_ip_address: "10.60.0.1"`; GTP-U endpoint address advertised to UEs/base stations. User-plane ICMP to `.1` is dropped by local-address protection — use `10.1.0.1` for ping |
| Local gateway ping test address | `10.1.0.1/24` (host `mtr0`) | UE `ping 10.1.0.1` tests local UPF/AGW ICMP reply |
| RAN control bridge / AMF & MME address | **`172.21.0.1/24`** (`br-ran`, plus IPv6 `fd00:21::1/64`) | `mme.yml` `s1ap_iface_name: "br-ran"`; `sctpd` listens for SCTP on `172.21.0.1:36412` (S1AP) and `172.21.0.1:38412` (N2 NGAP) |
| 4G eNB S1AP address `s1c_bind_addr` | **`172.21.0.110/24`** (`ran0` inside `srsenb_zmq`) | Host peer veth `enb_ran_h` on `br-ran`; compose env `MME_IP=172.21.0.1`; NMS `unmanaged_config.ip_address = "172.21.0.110"` |
| 4G eNB S1-U GTP-U address | `10.245.71.110/32` (`s1u0` inside `srsenb_zmq`) | `gtp_bind_addr` / `gtp_advertise_addr`; peer `s1u_ovs` on OVS `gtp_br0` (`ofport=2000`), tunnel port `g_6e47f50a` (`ofport=5`), OVS route src `10.245.71.200/24 noprefixroute` |
| 5G gNB N2 address `ngapIp` | **`172.21.0.120/24`** (`n2_gnb` inside `magma_nr_gnb`) | NGAP to AMF `172.21.0.1:38412`; host peer veth `gnb_n2_h` on `br-ran` (configured by `setup_ran_ctrl_net.sh`) |
| 5G gNB RF simulation address `linkIp` | `10.245.70.2` (`eth0` inside `magma_nr_gnb`) | Docker external network `magma-ueransim-net` (`10.245.70.0/24`, gateway `10.245.70.1`), carries only gNB<->UE RF simulation (UDP 4997), no longer runs N2 |
| gNB N3 GTP-U address `gtpIp` | `10.245.71.2/24` (`n3_gnb` inside `magma_nr_gnb`) | Host-side N3 veth `n3_ovs` on OVS `gtp_br0` (`ofport=2001`); UDP:2152 to `10.60.0.1` triggers OVS native GTP-U `tnl_pop` |
| per-gNB GTP-U tunnel port | `g_247f50a` (`ofport=4`) | `type=gtpu, options:key=flow, options:remote_ip=10.245.71.2, bfd:enable=false` (UDP checksum fixed separately by `tc csum udp`; do NOT pass `options:csum` — stock OVS 2.17.12 does not support it and logs `unknown gtpu argument 'csum'`) |
| 4G ZMQ RF / management | eNB `eth0` `172.22.1.2` / UE `eth0` `172.22.1.3` | `srslte_mgmt` (`172.22.1.0/24`, moved from `192.168.62.0/24` on 2027-01-03) |
| Host `ens8` reserved address | `192.168.60.100/24` | Still used for S11 (`mme.yml` `s11_iface_name: "ens8"`), Diameter, and `enodebd` `public_ip` / `8081`; no longer carries S1AP/N2 |

---

## 2. Deployment File Inventory

This directory: `/root/5gc/Auto5GC/5gc-deployments/ueransim/magma/` (canonical home of the 5G terminal-test chain since `magma/tests/` was removed on 2027-01-03; for the full Magma deployment components see `/root/5gc/Auto5GC/5gc-deployments/magma/README.md`).

| File | Role |
|---|---|
| `docker-compose.yaml` | UERANSIM `nr_gnb` / `nr_ue` container definitions, isolated compose project **`magma-ueransim`**, external network `magma-ueransim-net`, fixed IPs `10.245.70.2` / `10.245.70.3`. Both services use image `...docker_ueransim:v3.2.8-magma` (Magma compat patches baked into `nr-gnb`; `nr-ue` inside it is stock, sha256-verified identical; pulled from SWR). `nr_gnb` waits for the wired `n2_gnb`/`n3_gnb` veths and then runs `nr-gnb` under a restart-on-exit loop; `nr_ue` runs its own nr-ue retry loop and auto-attaches once the gNB is up (fresh attach: `docker restart magma_nr_ue`; see 5.1/5.2). |
| `config/gnb.yaml` | gNB config: PLMN `001/01`, `tac: 1`, `nci: 0x10`, `ngapIp: 172.21.0.120` (N2 via `n2_gnb` veth), `linkIp: 10.245.70.2` (RF sim link on `eth0` only), `gtpIp: 10.245.71.2` (N3 via `n3_gnb` veth), AMF `address: 172.21.0.1` / `port: 38412`, slice `sst: 1, sd: 0xffffff`. |
| `config/ue.yaml` | UE config: `supi: imsi-001010123456781`, Ki `001122...eeff`, OPc `63bfa5...737d`, `opType: 'OPC'`, `amf: '8000'`, `protectionScheme: 0` (SUCI null scheme), `sessions` DNN `internet` + slice `sst:1, sd:0xffffff`. |
| `scripts/start.sh` | One-command 5G bring-up: creates `magma-ueransim-net`, `compose up -d`, runs `scripts/setup_n3_veth.sh`, waits up to 60s for `NG Setup procedure is successful`, then waits up to 60s more for UE attach (`uesimtun0` gets a `10.60.0.x` address); ping verification stays manual (5.2). |
| `scripts/setup_n3_veth.sh` | Idempotently wires N2 control plane and N3 user plane. Step 0 calls `/root/5gc/Auto5GC/5gc-deployments/magma/network/setup_ran_ctrl_net.sh` first to ensure `br-ran` and gNB `n2_gnb` (`172.21.0.120/24`) are in place; defaults `GNB_GTP_IP=10.245.71.2`, `UPF_N3_IP=10.60.0.1`, `VETH_HOST_IP=10.245.71.1/24` (OVS route src only, `noprefixroute`), `UE_CIDR=10.60.0.0/24`. Then configures `n3_gnb` (`10.245.71.2/24` + route to `10.60.0.1/32` and permanent neighbor), OVS `gtp_br0` port `n3_ovs` (`ofport=2001`), pre-creates `g_247f50a` (`bfd:enable=false`), `cookie=0x6e7732` table-0 bootstrap flows (`nw_dst=10.60.0.1` -> `LOCAL`, `nw_dst=10.245.71.2` -> `IN_PORT`), `tc csum udp` workaround, and NAT/FORWARD rules. Does not touch 4G `s1u_ovs` (`cookie=0x6e7731`) or FlClash policy routing. |
| `scripts/patch_pipelined_stock_ovs.py` | Patches `classifier.py` inside the running `pipelined` container (removes proprietary `qfi` OXM, fixes 5G uplink match `in_port`). Supports `--revert` to restore and `--restart` to restart. |
| `scripts/add_5g_subscriber.py` | Idempotently creates/updates 5G subscribers through NMS-proxied official REST API (auto-logs in to NMS to fetch CSRF, bypasses host SOCKS proxy env vars via `trust_env=False`). |
| `scripts/stop_and_cleanup.sh` | Stops only the `magma-ueransim` compose project, deletes `cookie=0x6e7732` flows, `n3_ovs`, and corresponding N3 neighbor/routes. Never touches 4G containers, 4G S1-U flows, `sctpd`, or FlClash. |
| `/root/5gc/Auto5GC/5gc-deployments/magma/network/setup_ran_ctrl_net.sh` | Idempotently maintains RAN control plane: host Linux bridge `br-ran` (`172.21.0.1/24` + `fd00:21::1/64`), eNB `ran0` (`172.21.0.110/24`, peer `enb_ran_h`), gNB `n2_gnb` (`172.21.0.120/24`, peer `gnb_n2_h`). Skips a container's veth if the container is not running; if interface IP and `master` are already correct, only brings it `up` without deleting/recreating (no flapping). Supports `--bridge-only` to maintain only `br-ran`. Called automatically by `setup_s1u_veth.sh` (at the end) and `setup_n3_veth.sh` (at the start). |
| `/etc/systemd/system/magma-ran-bridge.service` | Enabled oneshot systemd service (`After=network-online.target docker.service`) that runs `setup_ran_ctrl_net.sh --bridge-only` at boot to restore the `br-ran` bridge and IPs. |

---

## 3. Enabling 5G SA (Per Official integrated_5g_sa, Coexisting with 4G)

### 3.1 Prerequisites

1. Existing 4G attaches and passes traffic normally (this environment: `lte-net`, PLMN `001/01`, TAC `1`, APN `internet`, pool `10.60.0.0/24`).
2. 5G SA and 4G LTE share the same PLMN `001/01`, same TAC `1`, same APN/DNN `internet`, and same address pool `10.60.0.0/24`.
   **Note**: Magma v1.9 Integrated 5G SA is a combined "EPC + 5GC" architecture — 4G and 5G share the same `oai_mme` and `sessiond`; it is not a separate standalone core network.

### 3.2 Enable Network-Level `enable5g_features` (Official Master Switch)

The switch given in official docs is the Swagger API:

```text
PUT /magma/v1/lte/{network_id}/cellular/epc
```

Current effective full config in this environment (`network_id = lte-net`) (confirm with `GET`):

```json
{
  "enable5g_features": true,
  "gx_gy_relay_enabled": false,
  "hss_relay_enabled": false,
  "lte_auth_amf": "gAA=",
  "lte_auth_op": "EREREREREREREREREREREQ==",
  "mcc": "001",
  "mnc": "01",
  "tac": 1
}
```

Notes:
- `lte_auth_amf: "gAA="` is base64 for `0x8000` (AMF value shared by 5G/4G); it must match `amf: '8000'` in `ue.yaml`.
- `lte_auth_op` is the OP (not used directly by the UE here because the UE uses `opType: 'OPC'` with OPc).
- **On NMS**: go to `lte-net` -> `EPC` config card -> `Edit` (or `Edit JSON`) -> check / write `enable5g_features: true` and save; or send the `PUT` above via the REST API (see 5.3 / 4.3 for login).
- After saving, `magmad` automatically regenerates `gateway.mconfig` (`/var/opt/magma/configs/gateway.mconfig`), where the following 4 mconfig sections all contain `"enable5gFeatures": true`:

```json
"mme":         { "@type": "type.googleapis.com/magma.mconfig.MME",        "enable5gFeatures": true, "amfName": "MAGMAAMF1", "amfDefaultSliceServiceType": 1, "amfDefaultSliceDifferentiator": "ffffff", ... },
"pipelined":   { "@type": "type.googleapis.com/magma.mconfig.PipelineD",  "enable5gFeatures": true, ... },
"sessiond":    { "@type": "type.googleapis.com/magma.mconfig.SessionD",   "enable5gFeatures": true, ... },
"subscriberdb":{ "@type": "type.googleapis.com/magma.mconfig.SubscriberDB","enable5gFeatures": true, ... }
```

> Official docs also mention headless mode by setting `enable5g_features: true` in `mme.yml` / `pipelined.yml` / `sessiond.yml` / `subscriberdb.yml`.
> When the gateway is managed by Orchestrator (mconfig push), **the mconfig generated from cloud `enable5g_features` takes effect** — do not only edit local YAMLs while leaving the cloud switch off.

### 3.3 Configure Gateway NGC / AMF Parameters

Official endpoint (gateway level):

```text
PUT /magma/v1/lte/{network_id}/gateways/{gateway_id}/cellular/ngc
```

Actual config for gateway `agw-docker-1` in this environment (verified via `GET`):

```json
{
  "amf_default_sd": "ffffff",
  "amf_default_sst": 1,
  "amf_name": "MAGMAAMF1",
  "amf_pointer": "0",
  "amf_region_id": "1",
  "amf_set_id": "1"
}
```

> Version-difference note: snippets on the official web page write `amf_default_slice_service_type` / `amf_default_slice_descriptor`,
> whereas the current Magma v1.9.0 swagger and `GET` response field names are **`amf_default_sst`** and **`amf_default_sd`** (string `"ffffff"`).
> When using the API, always follow the field names returned by `GET /lte/lte-net/gateways/agw-docker-1/cellular/ngc`.
> Defaults exist when these parameters are unset (same as above), but setting them explicitly avoids ambiguity.

### 3.4 Making `oai_mme` Load 5G Config and Listen on 38412 (Docker AGW Notes)

The `oai_mme` container startup command on Docker AGW is:

```text
sh -c /usr/local/bin/oai_mme -c /var/opt/magma/tmp/mme.conf -s /var/opt/magma/tmp/spgw.conf
```

`/var/opt/magma/tmp` is a host bind mount (`/var/opt/magma/tmp` -> container `/var/opt/magma/tmp`), so the generated `mme.conf` persists on the host.
Key 5G settings in `mme.conf` (generated from mconfig + `mme.yml` templates):

```text
# MME global section
ENABLE5G_FEATURES = "True";
# GUMMEI / TAC
MCC="001"; MNC="01"; TAC="1";
ORDERED_SUPPORTED_INTEGRITY_ALGORITHM_LIST = [ "EIA2" , "EIA1" , "EIA0" ];
ORDERED_SUPPORTED_CIPHERING_ALGORITHM_LIST = [ "EEA0" , "EEA1" , "EEA2" ];
# AMF section
AMF : {
    AMF_NAME = "MAGMAAMF1";
    DEFAULT_DNN = "";
    PLMN_SUPPORT_LIST = (
       { MCC="001" ; MNC="01"; AMF_DEFAULT_SLICE_SERVICE_TYPE="1" ; AMF_DEFAULT_SLICE_DIFFERENTIATOR="ffffff"; }
    );
    GUAMFI_LIST = (
     { MCC="001" ; MNC="01"; AMF_REGION_ID="1" ; AMF_SET_ID="1"; AMF_POINTER="0"}
    );
};
```

If `mme.conf` does not yet contain `ENABLE5G_FEATURES = "True"` (e.g. mconfig changed but not regenerated), run the generator script in the **`magmad` container** and restart `oai_mme`:

```bash
# Generator script lives in magmad container and writes to shared dir /var/opt/magma/tmp/{mme.conf,spgw.conf}
docker exec magmad python3 /usr/local/bin/generate_oai_config.py
# "key not found: ..." lines in its output are normal logs probing optional mme.yml keys; rendering is unaffected (verified byte-identical output)

# Restart only oai_mme (both 5G N2/AMF and 4G MME live in this process; do NOT restart sctpd just to enable 5G, or you will kick off the 4G eNodeB)
docker restart oai_mme

# Verify both 36412 (4G S1AP) and 38412 (5G N2) are listening (AGW containers use host networking, both views are equivalent)
ss -lnp | grep -E '36412|38412'
docker exec oai_mme cat /proc/net/sctp/eps
```

> **When `sctpd` actually needs a restart (important)**: both SCTP sockets 36412 and 38412 belong to the `sctpd` process, and their bind address comes from `MME_IPV4_ADDRESS_FOR_S1_MME` passed by `oai_mme` via gRPC `Init`.
> - **Merely enabling 5G, recovering UEs, or re-applying config**: only `docker restart oai_mme` is needed; `sctpd` does not need a restart.
> - **If `s1ap_iface_name` in `mme.yml` was changed (in this environment migrated from `ens8` to `br-ran`)**: `sctpd` must be restarted to bind the new IP. But never run `docker restart sctpd` directly while `oai_mme` is running — upon detecting disconnect `oai_mme` immediately re-sends `Init` with its **in-memory old config**, pulling `sctpd` back to the old IP. Safe sequence (only `stop`/`start`/`restart` throughout, never recreate containers):
>   ```bash
>   docker stop oai_mme
>   docker restart sctpd
>   docker exec magmad python3 /usr/local/bin/generate_oai_config.py
>   docker restart mobilityd sessiond pipelined
>   # After mobilityd / sessiond / pipelined are all healthy:
>   docker start oai_mme
>   ss -lnp | grep -E '36412|38412'   # Should show only [::ffff:172.21.0.1]:36412 and :38412
>   ```

`mme.yml` in this environment (`/var/opt/magma/configs/mme.yml`) keeps the S11 interface and local config overrides (S1AP/N2 migrated to `br-ran`):

```yaml
---
s11_iface_name: "ens8"
remote_sgw_ip: "127.0.0.1"
s1ap_iface_name: "br-ran"
s1ap_ipv6_enabled: false
cert_dir: "/var/opt/magma/tmp/oai"
```

Key lines in generated `/var/opt/magma/tmp/mme.conf`: `MME_INTERFACE_NAME_FOR_S1_MME = "br-ran";`, `MME_IPV4_ADDRESS_FOR_S1_MME = "172.21.0.1/24";`, `MME_S1_IPV6_ENABLED = "False";`.
`ens8` (`192.168.60.100/24`) is reserved for S11, Diameter, and `enodebd`.

### 3.5 User-Plane Adaptations for This Host (Stock Ubuntu OVS 2.17)

Official docs assume AGW uses Magma's custom kernel and Magma's custom OVS (with a `gtpu` kernel port and proprietary `qfi` OXM field).
This host runs stock Ubuntu OVS `2.17.12` (`datapath_type=netdev`) + stock kernel. Testing hit and solved the following 4 compatibility problems, all automated in scripts:

1. **`classifier.py` pushing `qfi` field rejected (`OFPBMC_BAD_FIELD` / `OFPBAC_BAD_SET_LEN`)**
   - Symptom: all 5G table-0 tunnel flows are rejected by OVS while 4G flows work.
   - Fix: `scripts/patch_pipelined_stock_ovs.py` disables the 3 `qfi` branches in `classifier.py` (uplink match, delete match, downlink `set_field qfi`).

2. **5G uplink flow `in_port` mismatch**
   - Root cause: `sessiond` pushes uplink and downlink PDRs separately. For the uplink PDR (PDR 1), `far_action.gnb_ip_addr` is an empty string, so `Classifier.add_tunnel_flows` falls back to `self.config.gtp_port = 32768` as `in_port`; but after N3 packets are decapsulated by `tnl_pop` into table 0, their OpenFlow `in_port` is the `ofport` of the per-gNB `g_247f50a` port (`4` in this example). As a result, uplink flows with `tun_id=..., in_port=32768` never match (`n_packets=0`).
   - Fix: the same patch script changes the `else` branch of 5G uplink add/delete to `MagmaMatch(tunnel_id=i_teid)` (removing the `in_port` constraint). `i_teid` is the local TEID on the UPF side, unique per session, and does not affect S8 or 4G flows (4G flows are pushed by `oai_mme` with a separate TEID space, e.g. 4G `tun_id=0x2` vs 5G `0x8000000x`).
   - Also `pipelined.yml` sets `ovs_multi_tunnel: true` so downlink uses the per-gNB `g_247f50a` port for encapsulation.

3. **OVS `gtpu` does not strip GTP-U `E=1` extension headers, shifting inner IP alignment**
   - Root cause: UERANSIM `GtpTask::handleUplinkData` by default prepends a `PduSessionContainerExtHeader` (QFI) to every uplink G-PDU, giving GTP flags `0x34` (`E=1`) — 8 bytes of optional fields + extension header after the fixed 8-byte header.
     OVS v2.17.12 `lib/netdev-native-tnl.c` `netdev_gtpu_pop_header` **only handles the `S` bit (4-byte sequence number), completely ignores `E`-bit extension headers**, and strips only 8 bytes, treating `00 00 00 85` as the inner IP header (`ipv4(dst=0.0.0.0/248.0.0.0) -> actions:drop`), dropping the packet.
   - Fix: the second patch baked into the `v3.2.8-magma` image (generator `patch_nr_gnb.py`, archived 2027-01-03) jumps from before extension-header allocation in `handleUplinkData` (VA `0x1e38da`) to a code-cave stub (`0x365dd0`); the stub executes `lea r14, [rsp+0x20]` then jumps to `0x1e3968`, skipping pushing the extension header into the vector. `EncodeGtpMessage` sees an empty vector and emits a standard `flags=0x30` 8-byte-header G-PDU with correct GTP-U length — **zero memory leak, zero extra heap allocation**. Since `qfi` match was already removed from uplink, the QFI extension header is unnecessary anyway.

4. **NGAP `id=121` (`UserLocationInformation`) decode failure (root cause of occasional control-plane PDU Session T3580 timeouts)**
   - Root cause: UERANSIM includes optional IE `id=121` in `PDUSessionResourceSetupResponse` (proc 29) and `PDUSessionResourceModifyIndication` (proc 27), but Magma v1.9.0's two IE tables do not have `121`, and Magma's custom `oai-asn1c` returns decode failure on unknown IEs, dropping the entire response and delaying UPF PDR/FAR installation.
   - Fix: the first patch baked into the `v3.2.8-magma` image (cave stub `0x365d50`) skips adding IE 121 **only** for `present==2 && proc==29` and `present==1 && proc==27`. `UserLocationInformation` in `InitialUEMessage` (proc 15) and `UplinkNASTransport` (proc 46) is fully preserved, so AMF location information is unaffected.

Also the required runtime parameters in `pipelined.yml`:

```yaml
nat_iface: "ens3"
enodeb_iface: "ens8"
downlink_ip_address: "10.60.0.1"      # GTP-U address advertised by UPF to base stations/sessions (shared by N3 and S1-U), must match gtp_br0 IP
bridge_ip_address: "10.60.0.1"         # Must match gtp_br0 bridge IP; pipelined local-address protection drops user ICMP destined to it
qos:
  enable: false                        # Stock kernel lacks Magma custom gtpu_sys_2152; disable TC QoS so ActivateFlows succeeds
  # ... remaining qos subkeys keep defaults ...
ovs_multi_tunnel: true                 # Use per-gNB type=gtpu tunnel ports to encapsulate downlink
```

> Note: `oai_mme` is also an OpenFlow controller of `gtp_br0` (`127.0.0.1:6654`) and directly pushes 4G table-0 flows (`priority=10, goto_table:1`),
> while `pipelined` (`127.0.0.1:6633`) pushes 5G table-0 flows (`priority=65503, resubmit(,1)`) and subsequent service-table flows.
> Do not directly modify non-`cookie=0x6e7732` service flows in table 0 with `ovs-ofctl` (controllers set `controller_id=5`, which returns `OFPBRC_EPERM`).
> `pipelined.yml` has `clean_restart: false` by default, so `docker restart pipelined` does not clear the 4G flows in table 0.

---

## 4. How to Add a 5G Subscriber (Complete Record)

### 4.1 Parameters and UE-Side Mapping

The 5G subscriber created and verified for AKA and PDU Session in this environment:

| Item | Value | Corresponding `config/ue.yaml` field | Notes |
|---|---|---|---|
| Subscriber ID (`id`) | `IMSI001010123456781` | `supi: 'imsi-001010123456781'` | Regex must be `^IMSI\d{10,15}$`; UE `supi` is `imsi-` + pure-digit IMSI (lowercase `imsi-`) |
| IMSI | `001010123456781` | (inside `supi`) | Distinct from 4G UE `001010123456780` |
| Auth algorithm | `MILENAGE` | Built-in MILENAGE | Magma `lte_subscription.auth_algo` enum has only `MILENAGE` |
| Ki (`auth_key`) | hex `00112233445566778899aabbccddeeff`<br>base64 `ABEiM0RVZneImaq7zN3u/w==` | `key: '00112233445566778899aabbccddeeff'` | **In the API `auth_key` is base64-encoded 16-byte binary**; in `ue.yaml` it is hex |
| OPc (`auth_opc`) | hex `63bfa50ee6523365ff14c1f45f88737d`<br>base64 `Y7+lDuZSM2X/FMH0X4hzfQ==` | `op: '63bfa50ee6523365ff14c1f45f88737d'`<br>`opType: 'OPC'` | **Provide OPc, not OP!** Because `ue.yaml` has `opType: 'OPC'`; if UE uses `opType: 'OP'` the two sides' semantics must match (Magma side always stores OPc) |
| AMF | `0x8000` (network EPC `lte_auth_amf: "gAA="`) | `amf: '8000'` | AMF is a network-level parameter (see 3.2 `lte_auth_amf`), not a per-subscriber field |
| State (`state`) | `ACTIVE` | — | Enum `ACTIVE` / `INACTIVE` |
| Data plan (`sub_profile`) | `default` | — | References network `sub_profile` (`default` already exists) |
| APN / DNN | `internet` (`active_apns: ["internet"]`) | `sessions[].apn: 'internet'` | 5G DNN reuses Magma's APN config (`internet` already exists here, QCI 9, pool `10.60.0.0/24`). `active_apns` must include this name or PDU Session is rejected |
| Slice SST / SD | `sst=1`, `sd=ffffff` (gNB/UE yaml writes `sst: 1`, `sd: 0xffffff`) | `slices` / `sessions[].slice` / `configured-nssai` | AMF default slice in NGC config is `amf_default_sst: 1`, `amf_default_sd: "ffffff"`; UE `configured-nssai` and requested slice must match (otherwise NG Setup or PDU Session reports NSSAI mismatch) |
| Forbidden network types (`forbidden_network_types`) | `["EPC"]` | — | Enum values are **`"EPC"` (4G EPC)** and **`"5GC"` (5G core)**; semantics are "list of forbidden core network types":<br>- `["EPC"]` = forbid 4G, allow only 5G (used by this 5G test UE)<br>- `[]` or omitted = allow both 4G and 5G (dual-mode UE)<br>- `["5GC"]` = forbid 5G, allow only 4G |
| SUCI protection scheme | No public key needed on network side (null scheme) | `protectionScheme: 0`, `routingIndicator: '0000'`, `homeNetworkPublicKey` all zeros | Magma v1.9 `lte_subscription` has no SUCI public-key field and supports `protectionScheme: 0` (null scheme, directly plaintext SUPI `imsi-...`). Non-zero `protectionScheme` (Profile A/B) requires an HN public key — do not use it here |

### 4.2 Method 1: Add via NMS Web UI (Official UI Method)

1. Log in to NMS in a browser (on the local host use `https://magma-test.localhost/user/login` — after login it redirects to `/nms`; trust the self-signed certificate. Note: `http://magma-test.localhost:8082/nms` was a temporary IDE port-forward entry only usable while that forward is active; port `8082` is not opened by the deployment and is not listening by default). Account `admin@magma.test`, password `password1234`.
   - For `/etc/hosts` requirements (`magma-test.localhost` resolves to `127.0.0.1` on this host without an `/etc/hosts` line; for remote PCs use `https://<server-IP>/user/login` instead of `*.localhost`), see **Section 2.1 of `../../magma/README.md`**.
   - Visiting `/` or `/nms` without logging in returns HTTP `403` `{"errorCode":"USER_NOT_LOGGED_IN",...}` — that is normal auth behavior; start at `/user/login`.
2. Select network **`lte-net`** in the top-right corner.
3. On the left go to **Subscribers** (two-person icon) -> defaults to the **`Config`** tab.
4. Click **`Manage Subscribers`** at top right -> choose **`Add Subscriber`** (or use `Edit JSON` directly, or edit JSON after adding — least error-prone).
   - For `IMSI` enter pure digits `001010123456781` (ID becomes `IMSI001010123456781` after saving); for `Name` enter `ueransim-ue-5g-1`.
   - Set `LTE Network Access` (Service) to **`ACTIVE`**.
   - For `Auth Key` enter Ki (if using the form, follow the form prompt for hex; if using `Edit JSON`, `auth_key`/`auth_opc` must be **base64**, same as API).
   - For `Auth OPC` enter **OPc** `63bfa50ee6523365ff14c1f45f88737d` (JSON base64 `Y7+lDuZSM2X/FMH0X4hzfQ==`).
   - Under `Traffic Policy` -> `Active APNs`, add **`internet`**.
   - Keep `Data plan` as **`default`**.
   - Under `Forbidden Network Types`, select **`EPC`** (recommended for a 5G-only UE).
5. Save (`Save`). Then you will see `IMSI001010123456781` in the `Subscribers` list; click into its `Config` tab to confirm:
   - `LTE Network Access: ACTIVE`
   - `Forbidden Network Types: EPC`
   - `Active APNs: internet`
   - `Auth OPC: Y7+lDuZSM2X/FMH0X4hzfQ==`
6. If the UE was already online before adding or before changing `auth_key`/`auth_opc`/`active_apns`, restart `nr-ue` afterward so it runs 5G AKA fresh (an existing security context may keep using old keys).

### 4.3 Method 2: Add via Official REST API (Recommended, Automatable)

Official Magma v1.9.0 Swagger (`orc8r/cloud/go/services/obsidian/swagger/v1/swagger.yml`) defines:

| Operation | Path (under `/magma/v1`) | Request body | Success code |
|---|---|---|---|
| Create subscriber (batch supported) | `POST /lte/{network_id}/subscribers` | **JSON array** `[ mutable_subscriber, ... ]` | `201` |
| Update single subscriber | `PUT /lte/{network_id}/subscribers/{subscriber_id}` | Single `mutable_subscriber` object | `204` |
| Get single subscriber | `GET /lte/{network_id}/subscribers/{subscriber_id}` | — | `200` |
| Activate / deactivate | `POST /lte/{network_id}/subscribers/{subscriber_id}/activate` or `/deactivate` | — | `200` |
| Delete subscriber | `DELETE /lte/{network_id}/subscribers/{subscriber_id}` | — | `204` |

Example create `mutable_subscriber` request body JSON (note `auth_key`/`auth_opc` are base64):

```json
[
  {
    "id": "IMSI001010123456781",
    "name": "ueransim-ue-5g-1",
    "active_apns": ["internet"],
    "forbidden_network_types": ["EPC"],
    "lte": {
      "auth_algo": "MILENAGE",
      "auth_key": "ABEiM0RVZneImaq7zN3u/w==",
      "auth_opc": "Y7+lDuZSM2X/FMH0X4hzfQ==",
      "state": "ACTIVE",
      "sub_profile": "default"
    }
  }
]
```

HTTP paths from this host to controller (verified):

- **Via NMS (`magmalte`) session proxy**: `https://magma-test.localhost/nms/apicontroller/magma/v1/lte/...` (call with session cookie + `x-csrf-token` after logging into NMS from a browser or Python). This is the most convenient way for local automation and is what `add_5g_subscriber.py` uses. It does not need client certificates and does not use `api.magma.test`.
- **Direct to Orchestrator nginx REST port 9443**: `https://127.0.0.1:9443/magma/v1/lte/...` — requires mutual TLS client certificate (verified returning HTTP `200` and `["lte-net"]`):
  ```bash
  CERTS=/root/5gc/magma/.cache/test_certs
  curl --noproxy '*' -sk \
    --cert "$CERTS/admin_operator.pem" \
    --key  "$CERTS/admin_operator.key.pem" \
    https://127.0.0.1:9443/magma/v1/lte
  # -> ["lte-net"]  (HTTP 200)
  ```
  (`/var/opt/magma/certs/` on this host contains `controller.*` / `gateway.*` gateway certs, not the `admin_operator` client certs; the admin certs are in `${MAGMA_SRC}/.cache/test_certs`.)

**Ready-to-use script (tested successfully, returns HTTP 204 and passes GET verification)**:

```bash
cd /root/5gc/Auto5GC/5gc-deployments/ueransim/magma

# 1. Upsert IMSI001010123456781 with default params (PUT if exists, POST array if not)
python3 scripts/add_5g_subscriber.py

# 2. Print payload only without sending
python3 scripts/add_5g_subscriber.py --dry-run

# 3. Add a 4G/5G dual-mode subscriber (no core-type restriction, forbidden_network_types=[])
python3 scripts/add_5g_subscriber.py --imsi 001010123456782 \
    --key 00112233445566778899aabbccddeeff \
    --opc 63bfa50ee6523365ff14c1f45f88737d \
    --dnn internet --forbidden none --name ue-dual-1

# 4. Specify a different NMS base URL / account
python3 scripts/add_5g_subscriber.py --base https://magma-test.localhost \
    --email admin@magma.test --password password1234
```

> Key implementation details of the script:
> - `requests.Session()` sets `s.trust_env = False`: this host has `ALL_PROXY` (SOCKS) in environment variables; if `trust_env` is left enabled, Python `requests` either fails with `Missing dependencies for SOCKS support` or sends local requests to the proxy.
> - Flow: `GET /user/login` -> extract login CSRF from `var CONFIG = {...}` in HTML -> `POST /user/login` (form fields `email`/`password`/`_csrf`) -> `GET /nms` to extract the business `csrfToken` into header `x-csrf-token` -> call `/nms/apicontroller/magma/v1/...`.

### 4.4 Subscriber Sync to AGW and Verification (Important)

- Orchestrator is the source of truth for subscribers. AGW's `subscriberdb` pulls subscribers from the cloud via streaming sync;
  `subscriberdb.syncInterval` in mconfig is currently **`352` seconds (~5 min 52 s)**.
- **Therefore, a subscriber newly added via UI/API may not be visible in local AGW `subscriberdb` until the next sync cycle**; starting the UE immediately would fail authentication because `subscriberdb` cannot find the IMSI.
  - For a new subscriber, confirm it is synced locally on the AGW before starting `nr-ue`: check `subscriber_cli.py get IMSI...` for `state: ACTIVE` (verification commands below); if missing, run `python3 scripts/add_5g_subscriber.py --imsi ...` followed by `docker restart subscriberdb` (triggering startup full pull), then wait up to 90s for `subscriberdb` to become `healthy` and locally `ACTIVE`. If already `ACTIVE`, skip both the API write and the `subscriberdb` restart (2027-01-02 run).
  - Manual shortcut: restarting the `subscriberdb` container (`docker restart subscriberdb`) triggers a startup full pull (never restart `sctpd` for this). Afterward confirm it is `healthy` before starting the UE.

Verification commands (all tested on this host):

```bash
# 1. Check whether AGW local subscriberdb has synced (argument must be full subscriber id with IMSI prefix)
docker exec subscriberdb python3 /usr/local/bin/subscriber_cli.py get IMSI001010123456781

# Expected key fields:
#   sid { id: "001010123456781" }
#   lte { state: ACTIVE, auth_key: ...16 bytes..., auth_opc: ...16 bytes... }
#   non_3gpp { apn_config { service_selection: "internet" ... } }
#   sub_profile: "default"
#   sub_network { forbidden_network_types: NT_EPC }     <-- ["EPC"] maps to NT_EPC

# 2. List all subscriber IDs in AGW local subscriberdb
docker exec subscriberdb python3 /usr/local/bin/subscriber_cli.py list

# 3. Query live session state via NMS API (real session IP is in state.subscriber_state, do not use cached mapping state.mobility)
python3 - <<'PY'
import sys
sys.path.insert(0, "/root/5gc/Auto5GC/5gc-deployments/ueransim/magma/scripts")
from add_5g_subscriber import nms_login
s = nms_login("https://magma-test.localhost", "admin@magma.test", "password1234")
r = s.get("https://magma-test.localhost/nms/apicontroller/magma/v1/lte/lte-net/subscribers/IMSI001010123456781", timeout=30)
print(r.status_code)
import json; print(json.dumps(r.json().get("state", {}).get("subscriber_state"), indent=2))
PY
# Note: subscriber_state.internet[0].ipv4 is the real current session IP (e.g. 10.60.0.14 or 10.60.0.19);
# state.mobility is mobilityd's cached IP mapping and may briefly retain stale values after session re-establishment (e.g. .13 once lingered);
# NMS Sessions page agrees with subscriber_state.
```

---

## 5. UERANSIM Deployment and UE Attach Testing

### 5.1 Start and Test: One-Time Prep and Bring-Up

Prerequisites:
- AGW containers are `healthy`, `sctpd` listens for N2 SCTP on `172.21.0.1:38412` (`ss -lnp | grep 38412`), and `enable5gFeatures: true` is in effect.
- 5G subscriber `IMSI001010123456781` exists in NMS/Orchestrator (see 4.2/4.3) and is synced locally (see 4.4).
- `pipelined.yml` contains `downlink_ip_address: "10.60.0.1"`, `bridge_ip_address: "10.60.0.1"`, `qos.enable: false`, `ovs_multi_tunnel: true`.
- `gtp_br0` has IP `10.60.0.1/24` and NAT allows `10.60.0.0/24` (re-running `setup_s1u_veth.sh` or `setup_n3_veth.sh` idempotently ensures both).

```bash
cd /root/5gc/Auto5GC/5gc-deployments/ueransim/magma

# 0. One-time pipelined stock-OVS compat (idempotent; re-run after any pipelined force-recreate)
python3 scripts/patch_pipelined_stock_ovs.py --restart
# gNB binary patches are baked into the v3.2.8-magma image - pull it (local build toolchain removed 2027-01-03):
#   docker pull swr.cn-north-4.myhuaweicloud.com/cn_5gc/docker_ueransim:v3.2.8-magma   # digest sha256:5b30ee3a...

# 1. Bring up containers, wire N2/N3, wait for NG Setup + UE attach (one command; equivalent manual steps below)
sudo bash scripts/start.sh
# What start.sh does (each step can also be run by hand):
#   docker network create --driver bridge --subnet 10.245.70.0/24 --gateway 10.245.70.1 magma-ueransim-net 2>/dev/null || true
#   docker compose -p magma-ueransim -f docker-compose.yaml up -d   # nr_gnb waits for the veths; nr_ue auto-attaches once the gNB is up
#   sudo bash scripts/setup_n3_veth.sh                             # nr-gnb self-starts once the veths appear
#   then waits up to 60s for "NG Setup procedure is successful" and up to 60s more for UE attach (uesimtun0 gets a 10.60.0.x address)
```

### 5.2 UE Attach (automatic) and Data-Plane Verification

UE attach is automatic: the `nr_ue` container runs `nr-ue` in a retry loop (docker-compose.yaml) and attaches as soon as the gNB is
up (`start.sh` step 4 confirms `uesimtun0` gets a `10.60.0.x` address). Before forcing a fresh attach (`docker restart magma_nr_ue`),
confirm `sessiond` has released the previous session (re-Registration race — history in
`/root/5gc/Auto5GC/5gc-deployments/magma/README.md` Section 6): `docker logs sessiond --since 30s | grep 'Received stats for' | tail -1`
should show `0 active sessions and 0 stale sessions`.

```bash
# 3. Manual attach fallback (normally automatic via the nr_ue retry loop; -r = no-routing-config: avoids default-route hijack via uesimtun0 after PDU setup)
docker exec -d magma_nr_ue sh -c '/UERANSIM/build/nr-ue -r -l -c /mnt/ueransim/ue.yaml > /tmp/nr-ue.log 2>&1'
docker exec magma_nr_ue tail -f /tmp/nr-ue.log      # Ctrl-C after seeing uesimtun0, 10.60.0.x is up

# 4. Manual ping test (inside UE container netns, from uesimtun0)
UE_PID=$(docker inspect -f '{{.State.Pid}}' magma_nr_ue)
UE_IP=$(nsenter -t "$UE_PID" -n ip -4 -o addr show dev uesimtun0 | awk '{split($4,a,"/"); print a[1]}')
nsenter -t "$UE_PID" -n ip route replace 10.1.0.1/32 dev uesimtun0 src "$UE_IP"
nsenter -t "$UE_PID" -n ip route replace 223.5.5.5/32 dev uesimtun0 src "$UE_IP"
nsenter -t "$UE_PID" -n ping -I uesimtun0 -c 3 -W 2 10.1.0.1   # Warm-up
nsenter -t "$UE_PID" -n ping -I uesimtun0 -c 5 10.1.0.1
nsenter -t "$UE_PID" -n ping -I uesimtun0 -c 5 223.5.5.5

# 5. Also verify 4G is unaffected
SUE_PID=$(docker inspect -f '{{.State.Pid}}' srsue_zmq)
nsenter -t "$SUE_PID" -n ping -I tun_srsue -c 5 10.1.0.1
```

### 5.3 Stop and Cleanup

```bash
sudo bash /root/5gc/Auto5GC/5gc-deployments/ueransim/magma/scripts/stop_and_cleanup.sh
# To also remove the external docker network:
sudo REMOVE_NETWORK=1 bash /root/5gc/Auto5GC/5gc-deployments/ueransim/magma/scripts/stop_and_cleanup.sh
```

`scripts/stop_and_cleanup.sh` runs `compose down` **only** on `-p magma-ueransim` (deleting only `magma_nr_gnb`/`magma_nr_ue`),
removes `cookie=0x6e7732` N3 bootstrap flows, `n3_ovs` port, and its neighbors/routes from `gtp_br0`. It **never** runs `down` on the 4G test project `magma` or the AGW project `agw`,
so 4G `srsue_zmq`/`srsenb_zmq` and AGW services are all unaffected.

---

## 6. Measured Records and NMS Verification

### 6.1 Data-Plane Test Results

Measured results from the 2027-01-02 runs of the one-click script (exit code `0`; since removed — bring-up is now the manual flow in 5.1/5.2) and post-warm-up re-tests (new subnets `10.60.0.0/24` + `172.21.0.0/24`):

- NG Setup: gNB `n2_gnb` (`172.21.0.120`) <-> AMF `172.21.0.1:38412` (SCTP, `sctpd` listening), output `NG Setup procedure is successful`.
- Initial Registration: 5G AKA passed (received `Authentication Request`, `Security Mode Command`, `Registration accept`), `MM-REGISTERED/NORMAL-SERVICE`.
- PDU Session Establishment: `PDU Session establishment is successful PSI[1]`, `uesimtun0` got **`10.60.0.14/24`**.
  (Pool `.1`-`.11` are reserved by `mobilityd`, allocatable range is `10.60.0.12`-`10.60.0.254`; the exact suffix varies with allocation history — later runs got `.19` — and the script asserts prefix `10.60.0.`.)
- 5G ping `10.1.0.1`: **5/5, 0% packet loss** (RTT min/avg/max `2.67/4.03/5.31 ms`).
- 5G ping `223.5.5.5`: **5/5, 0% packet loss** (RTT min/avg/max `22.64/24.60/29.60 ms`, ttl=63).
- 4G coexistence test: eNodeB `1202000091183FP0045` `MME Connected` (S1AP `ran0` `172.21.0.110`, S1-U `s1u0` `10.245.71.110`);
  4G UE `001010123456780` (`tun_srsue` IP **`10.60.0.12`** at that run) after warm-up ping `10.1.0.1` **20/20, 0% packet loss** (avg `29.73 ms`),
  ping `223.5.5.5` **10/10, 0% packet loss** (avg `56.17 ms`).
  - Note: 4G UE enters ECM-IDLE after ~70s without traffic (`user-inactivity` release); the first packet after idle triggers Paging + Service Request and may drop 1 packet; after warm-up it is stably 0% loss.
    Likewise `ues_connected` is only reported in ECM-CONNECTED (NMS `Subscribers` column showing `0` when idle is normal).
- OVS table-0 5G tunnel flow examples (`ovs-ofctl -O OpenFlow13 dump-flows gtp_br0`, `tun_id` changes per session):
  - Uplink: `priority=65503,tun_id=0x80000000 ... actions=...resubmit(,1)`
  - Downlink: `priority=65503,ip,in_port=LOCAL,nw_dst=10.60.0.14 actions=set_field:0x1->tun_id,set_field:10.245.71.2->tun_dst,set_field:0x4->reg8,...,resubmit(,1)`
  - Bootstrap flows (`cookie=0x6e7732`): `nw_dst=10.60.0.1,tp_dst=2152` -> `LOCAL` and `nw_dst=10.245.71.2,tp_dst=2152` -> `IN_PORT`.
- Core container state: all 22 AGW containers `Up (healthy)`; `sctpd` was restarted once in safe order per 3.4 only when S1AP interface migrated from `ens8` to `br-ran`,
  and now listens only on `[::ffff:172.21.0.1]:36412` and `:38412`; `classifier.py` patch idempotency check in place (AGW containers only ever used `docker restart/stop/start`, never recreate, writable-layer patch intact); FlClash `ip rule` (9000–9010 / table 2022) and processes/config completely untouched.

### 6.2 NMS Browser Verification (Screenshots in `/tmp/`)

The following conclusions were verified by both live DOM snapshots from the Qoder embedded browser (via a temporary IDE port-forward entry `http://magma-test.localhost:8082/nms` that was active during that check — port `8082` is not listening by default; normally use `https://magma-test.localhost/user/login`) and real server-side Chromium rendered screenshots;
all old screenshot files were re-captured and overwritten under the new subnets:

- Subscriber list: 4G `IMSI001010123456780` (`srsue-zmq-1`) and 5G `IMSI001010123456781` (`ueransim-ue-5g-1`) both `ACTIVE`, `Current Usage` counting normally (`/tmp/nms_5g_subscribers_list.png`).
- **Subscribers -> Sessions page**: both sessions simultaneously show `Service ACTIVE`, `Active Sessions 1`, `Active APNs internet`,
  with `Session IP Address` **`10.60.0.12`** (4G) and **`10.60.0.14`** (5G) respectively (`/tmp/nms_ipchange_sessions.png`).
  Matches API `state.subscriber_state.internet[0].ipv4` exactly (`state.mobility` is a cached mapping that may lag, do not treat as authoritative).
- 5G subscriber Config detail: `Forbidden Network Types = EPC`, `Active APNs = internet`, `LTE Network Access = ACTIVE`, `Data plan = default`, `Auth OPC = Y7+lDuZSM2X/FMH0X4hzfQ==`, no error toast (`/tmp/nms_5g_subscriber_detail.png`).
- 5G subscriber Overview KPI: `Data Usage` line chart renders normally, Prometheus `query_range` requests succeed, no `Error getting subscriber KPIs` / red toast (`/tmp/nms_5g_subscriber_overview_kpi.png`).
  - Note: `Gateway ID: Unknown`, `eNodeB SN: Unsupported`, `Connection Status: Unknown` in the Overview status card are hardcoded placeholder strings in v1.9.0 frontend `SubscriberDetail.tsx`, not faults. For real session state check the `Subscribers -> Sessions` tab or API `state.subscriber_state`.
- Gateway `agw-docker-1`: list and Overview Health both `Good` (green dot), continuous check-in (`/tmp/nms_5g_gateways_list.png`, `/tmp/nms_5g_gateway_overview_health.png`);
  Config page has both `EPC` (**IP Block `10.60.0.0/24`**, `IP Allocation = NAT`) and `NGC AMF` (`MAGMAAMF1`, Pointer `0`, Region ID `1`, Set ID `1`, SST `1`, SD `ffffff`) (`/tmp/nms_5g_gateway_status.png`).
- 4G eNodeB `1202000091183FP0045`: `MME = Connected`, IP **`172.21.0.110`**, `Gateway ID = agw-docker-1`, `Subscribers` is `1` when in ECM-CONNECTED (`/tmp/nms_4g_enodeb_still_connected.png`, `/tmp/nms_ipchange_enodeb_overview.png`).
  - Note: `Transmit Enabled` on the UNMANAGED eNodeB detail Status card reads `managed_config.transmit_enabled` (absent on UNMANAGED) and therefore shows red `Disabled`, while the gateway `Ran` page actually shows `Transmit Enabled` on — a known frontend field difference.
- Page assertions: all 9 page steps above had zero red error toasts and zero JS `pageerror`; the only non-200 requests were optional module upgrade channel `/channels/stable` 404 and Domain Proxy `/dp/lte-net/cbsds` 502 (that optional service is not deployed in this minimal environment; known harmless items).

---

## 7. FAQ and Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `nr-gnb` cannot connect to `38412` (SCTP Connection Failure) | 1) On host run `ss -lnp \| grep -E '36412\|38412'` (or check `/proc/net/sctp/eps`) to confirm `172.21.0.1:38412` exists and its process is `sctpd`. If absent, check whether `enable5g_features` is active and `mme.conf` contains `ENABLE5G_FEATURES = "True"`; if `sctpd` is still bound to an old IP (e.g. `192.168.60.100`), then after changing `s1ap_iface_name` you did not restart `sctpd` in the 3.4 safe order.<br>2) Check that the gNB container netns has `n2_gnb` with IP `172.21.0.120/24` and host `br-ran` has `172.21.0.1/24` (`ip addr show br-ran`). If missing, run `bash /root/5gc/Auto5GC/5gc-deployments/magma/network/setup_ran_ctrl_net.sh` or `setup_n3_veth.sh`. |
| NG Setup rejected (reject / failure) | Check `/var/log/mme.log` (`docker exec oai_mme cat /var/log/mme.log` on host): common causes are PLMN mismatch (gNB/UE `001/01` must match EPC `mcc/mnc`), NSSAI mismatch (SST/SD must match NGC `amf_default_sst`/`amf_default_sd`), or TAC mismatch (must be `1`). |
| 5G auth failure / `Authentication failure` | 1) AGW `subscriberdb` has not synced the new subscriber yet (wait for the sync interval, or `docker restart subscriberdb` after provisioning — see 4.4); 2) Ki or OPc mismatch (note `auth_opc` is OPc, not OP); 3) UE `amf: '8000'` differs from network `lte_auth_amf`; 4) `forbidden_network_types` inverted (for dual-mode do not set `["EPC"]`). |
| `PDU Session Establishment Request` occasionally succeeds only after a 16.37s T3580 retransmission, or fails outright | Confirm `nr_gnb` runs the `v3.2.8-magma` image (`docker inspect -f '{{.Config.Image}}' magma_nr_gnb`; embedded `nr-gnb` sha256 `ae88a50e...` carries the IE 121 patch). Check `oai_mme` logs for `Failed to decode PDU`. If `nr-gnb` is restarted and re-run manually, first confirm the old session is released (`docker logs sessiond --since 30s | grep 'Received stats for' | tail -1` shows `0 active sessions`), then re-attach per 5.2. |
| OVS log shows `qfi` / `OFPBMC_BAD_FIELD` / `OFPBAC_BAD_SET_LEN` | `classifier.py` patch is not in effect. Run `python3 scripts/patch_pipelined_stock_ovs.py --restart` and retry. If `pipelined` was recreated via `compose up --force-recreate`, writable-layer modifications are lost and **the patch script must be run again** (`python3 scripts/patch_pipelined_stock_ovs.py --restart`). |
| UE got IP but ping has 100% loss | Check in order:<br>1) `ovs-ofctl -O OpenFlow13 dump-flows gtp_br0` for `tun_id=<i_teid>` (5G uplink `priority=65503`) and `nw_dst=<UE_IP>` downlink flows;<br>2) `tcpdump -i n3_ovs -nn udp port 2152` to see if GTP-U arrives (confirm `nr-gnb` runs the patched binary, flags should be `0x30`);<br>3) `ovs-appctl tnl/neigh/show` has `10.245.71.2` (`setup_n3_veth.sh` already retries);<br>4) Do not ping `10.60.0.1` (`gtp_br0` IP / `bridge_ip_address`) — `pipelined` local-address protection drops table-1 user ICMP to `nw_dst=10.60.0.1`; ping `10.1.0.1` (`mtr0`) or a public IP instead;<br>5) `ovs-appctl dpctl/dump-flows` to check datapath megaflow decapsulation is correct (inner `ipv4(src=10.60.0.x,...)` rather than `dst=0.0.0.0/248.0.0.0`);<br>6) Check NAT has MASQUERADE for `-s 10.60.0.0/24` (out `ens3` and `FlClash`) and FORWARD allow rules (re-run `setup_s1u_veth.sh` / `setup_n3_veth.sh` to restore). |
| `add_5g_subscriber.py` fails with `Missing dependencies for SOCKS support` | The script already sets `s.trust_env = False`. If writing your own ad-hoc script, also set `trust_env = False` or `unset http_proxy https_proxy all_proxy`. |
| After `restart`/recreate of `srsenb_zmq`, `srsue_zmq`, or `magma_nr_gnb`, S1/NG Setup fails, interfaces disappear, or ping fails | `docker restart` / container recreate rebuilds netns, so manually moved `ran0`/`s1u0`/`n2_gnb`/`n3_gnb` disappear.<br>- 5G: `docker restart magma_nr_gnb magma_nr_ue` then `bash scripts/setup_n3_veth.sh` (the compose wait-loops restart `nr-gnb` once the veths are back and re-run `nr-ue` — auto re-attach, guard per 5.2).<br>- 4G: recommended to run the one-click script `bash /root/5gc/Auto5GC/5gc-deployments/srslte/magma/scripts/start_and_test_4g.sh --no-recreate` (automates gated recovery, NMS idempotent config, and ping verification). Manual gated recovery (preventing `srsenb` from starting before `ran0` exists):<br>`rm -f /root/5gc/Auto5GC/5gc-deployments/srslte/magma/config/.s1u_ready /root/5gc/Auto5GC/5gc-deployments/srslte/magma/config/.ue_ready`<br>`docker restart srsenb_zmq srsue_zmq`<br>`bash /root/5gc/Auto5GC/5gc-deployments/srslte/magma/scripts/setup_s1u_veth.sh`<br>`touch /root/5gc/Auto5GC/5gc-deployments/srslte/magma/config/.s1u_ready` (wait ~10–15s for `mme_connected=true`)<br>`touch /root/5gc/Auto5GC/5gc-deployments/srslte/magma/config/.ue_ready` (after UE attaches, run `setup_s1u_veth.sh` once more to install `tun_srsue` test routes).<br>`br-ran` itself is restored at boot by `magma-ran-bridge.service`. |
| `generate_oai_config.py` raises IPv6 `KeyError` | `br-ran` is missing an IPv6 address. Run `ip -6 addr replace fd00:21::1/64 dev br-ran` (or simply run `setup_ran_ctrl_net.sh`) and regenerate. |
| 4G first packet lost after idle / `ues_connected` becomes 0 / `enb.log` or `ue.log` tiny or 0 bytes | After ~70s idle the eNB sends `UE CONTEXT RELEASE REQUEST` (`user-inactivity`) and UE enters ECM-IDLE; the first packet triggers Paging + Service Request. In ECM-IDLE `ues_connected` is not reported (NMS `Subscribers` column shows `0`) — send 3 warm-up pings before testing. Also, since log governance `enb.log`/`ue.log` intentionally use `all_level=warning` (`s1ap_level/nas_level=info`) + `file_max_size=51200`, normal files are only a few KB / tens of lines, and srsLTE's async logger flushes in 4 KB blocks (or on exit), so file size is never an attach indicator. Judge attach from `ip addr show tun_srsue` and NMS API. If an idle UE was implicitly detached by MME after ~2h and then loops on Service Request `cause=9`, restart the UE (`start_and_test_4g.sh --no-recreate`). See Section 7.5/8.1 of `../../magma/README.md`. |
| NMS API `PUT /enodebs/{serial}` returns 400 | Request body must not contain read-only `attached_gateway_id` and must include full `config` (`cell_id`, `device_class`, `transmit_enabled`) plus `enodeb_config` (`unmanaged_config.ip_address` should currently be `"172.21.0.110"` for UNMANAGED). Success returns `204`; subsequent `GET` returning `config: null` is normal serialization for UNMANAGED type. |
| After changing UE pool, old pool `RESERVED` remains / decoding error in Redis | `mobilityd`'s `ip_allocator_pool.py` hardcodes the first 11 addresses as reserved (`.1`–`.11` `RESERVED`, allocatable `.12`–`.254`), and `remove_ip_blocks(force=True)` does not clear `RESERVED`. In Redis (`127.0.0.1:6380` in `mobilityd` container), `mobilityd:assigned_ip_blocks` is a set of protobuf binary bytes so clients must use `decode_responses=False`. On pool change clean the old pool's leftover fields in both `assigned_ip_blocks` and the `RESERVED` hash and run `docker restart mobilityd`. Also clean old subnet iptables MASQUERADE, extra old IPs on `gtp_br0` (`ip addr replace` does not remove extra old IPs), and old OVS routes/tunnel ports. |
| Domain name / `/etc/hosts` issues (`controller.magma.test` resolves to `28.0.0.x`, `magma-test.localhost` fails on another PC, NMS 403 on `/`) | On this host keep `controller.magma.test bootstrapper-controller.magma.test fluentd.magma.test` mapped to `127.0.0.1` in `/etc/hosts` (already set; `deploy_orc8r.sh` auto-ensures them when run with `sudo`). `magma-test.localhost` resolves to `127.0.0.1` here via glibc/systemd-resolved even without an `/etc/hosts` line, but remote browsers force `*.localhost` to their own loopback — remote PCs should open `https://<server-IP>/user/login` by IP. `api.magma.test` (`28.0.0.x` fake IP) is not used by this deployment. Full details: **Section 2.1 of `../../magma/README.md`**. |

---

## 8. Rollback and Recovery

- **Revert `classifier.py` (remove stock OVS adaptation)**:
  ```bash
  python3 scripts/patch_pipelined_stock_ovs.py --revert --restart
  ```
  (After reverting on stock OVS, 5G tunnel flows will again be rejected due to `qfi`; if using Magma's official custom OVS kernel module you can use `--revert` to restore native behavior.)
- **Revert `pipelined.yml`**: edit `/var/opt/magma/configs/pipelined.yml` to remove `ovs_multi_tunnel: true` (or refer to backup `pipelined.yml.bak.before5g`), then `docker restart pipelined`.
- **Disable 5G feature**: set network EPC `enable5g_features` back to `false` (API `PUT /lte/lte-net/cellular/epc`), regenerate OAI config and restart `oai_mme`. 4G is unaffected.
- **Delete test subscriber**: `DELETE /lte/lte-net/subscribers/IMSI001010123456781` (or delete in NMS Subscribers list); it becomes invalid after AGW sync.
- **Network recovery after container restart / host reboot**:
  - `br-ran` is restored at boot by the enabled `magma-ran-bridge.service` (manual restore: `systemctl start magma-ran-bridge.service` or `bash /root/5gc/Auto5GC/5gc-deployments/magma/network/setup_ran_ctrl_net.sh --bridge-only`).
  - RAN control-plane veths (`ran0`/`n2_gnb`) disappear on container restart and are automatically re-wired by `setup_s1u_veth.sh` (4G gate sequence in Section 7) and `setup_n3_veth.sh` (5G N2+N3) respectively; you can also run `setup_ran_ctrl_net.sh` alone to restore control-plane veths.
  - Runtime OVS `ovs/route`, `tnl/neigh` cache, and `tc csum` rules are likewise lost on OVS/interface rebuild — re-running `setup_s1u_veth.sh` and `setup_n3_veth.sh` restores them idempotently (never run `docker compose down` on `magma` or `agw` projects, and never recreate AGW containers, to keep the `classifier.py` patch intact).
- **Historical subnet-migration backups (`.bak.before_ipchange`)**:
  - `/var/opt/magma/configs/mme.yml.bak.before_ipchange` and `pipelined.yml.bak.before_ipchange` are still kept in their original host directory.
  - `*.bak.before_ipchange` files from the original test directories were removed along with the old `srslte/magma` and `ueransim/magma` directories during the 2027-01-01 directory restructure cleanup; script/config backups were archived in `/root/5gc/backups/magma_restructure_20270101_183149/deleted_scripts_and_configs.tar.gz` (search with `tar -tzf`; manifest in `DELETED_FILES_MANIFEST.txt` alongside it).
  - Effective AGW config overrides are in `magma/agw/configs/`, and test configs in `srslte/magma/config/` and `ueransim/magma/config/`.
  To roll back subnets you must also set cloud `cellular/epc.ip_block` back to the original pool and clean `10.60.0.0/24` `RESERVED` leftovers in `mobilityd` Redis, old NAT, and OVS routes; if S1AP interface changes are involved follow the `sctpd` safe restart order documented in `/root/5gc/Auto5GC/5gc-deployments/magma/README.md`.
