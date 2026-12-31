# SD-Core 6.2.0 on Kubernetes (Official Helm Chart + UERANSIM)

Deploys the official SD-Core umbrella Helm chart (`oci://ghcr.io/omec-project/sd-core`, version `6.2.0`,
documented in <https://github.com/omec-project/sdcore-helm-charts/blob/main/sdcore-helm-charts/README.md>)
with only custom values/manifests overrides stored in this directory. No upstream chart files are modified.

Verified end-to-end on a single-node Kubernetes `v1.38.0` cluster (containerd `1.7.27`, Flannel `v0.29.0`,
Multus thick `v4.2.2`, Helm `v4.3.3`) with UERANSIM `v3.2.8`:
NG Setup, UE authentication/registration, PDU session establishment, and N3/N6 GTP-U user-plane ping
(including full `1400` byte IP packets with DF) all pass with 0% packet loss.

## Files

| File | Purpose |
| --- | --- |
| `values.yaml` | Helm values overrides for the official `sd-core` `6.2.0` chart (external MongoDB, no CPU requests, UE pool `10.60.0.1/24`, BESS UPF `af_packet` over macvlan on `n3-dummy`/`n6-dummy`). |
| `mongodb-external.yaml` | Single-node MongoDB `6.0` replica set (`rs0`) on `emptyDir` (no StorageClass / PVC / operator needed) + init `Job`. |
| `host-n3-n6-dummy.sh` | Creates host dummy interfaces `n3-dummy` and `n6-dummy` used as separate L2 parents for N3 (`access-net`) and N6 (`core-net`) macvlan networks. |
| `../../ueransim/sdcore/ueransim.yaml` (in `5gc-deployments/ueransim/sdcore/`, test-side) | UERANSIM gNB + UE Pod (`ueransim`) and standalone N6 Data Network test Pod (`dn`) with macvlan secondary interfaces, pinned MACs, and DN NAT. Owned by `ue-test` T10, not part of core-only deploy; must match `values.yaml` gateways/pool. |

## Architecture and Network Plan

- **Control plane / SBI / N2 (eth0, Flannel `10.244.0.0/16`)**:
  - gNB connects to AMF over `Service amf:38412` (SCTP, ClusterIP `10.108.x.x`) using its pod `eth0` IP.
  - NFs discover each other via NRF (`https://nrf:29510`) with chart-generated TLS certs (no cert-manager).
  - SMF uses `upf-adapter` (`enableUPFAdapter: true`) for PFCP; `upf-adapter` relays PFCP to `Service upf:8805`.
- **N3 access network (`access-net` NAD, macvlan `bridge` on host dummy `n3-dummy`, `172.22.0.0/24`)**:
  - UPF `access` interface: `172.22.0.3/24`, MAC `02:00:00:00:fc:03`.
  - gNB `net1` interface (`gtpIp`): `172.22.0.11/24`, MAC `02:00:00:00:fc:0b`.
  - UPF `access.gateway` = `172.22.0.11` (gNB N3 IP, answers ARP/ICMP on the segment).
- **N6 core network (`core-net` NAD, macvlan `bridge` on host dummy `n6-dummy`, `172.22.1.0/24`)**:
  - UPF `core` interface: `172.22.1.3/24`, MAC `02:00:00:00:fa:03`.
  - DN Pod `net1` interface: `172.22.1.1/24`, MAC `02:00:00:00:fa:01` (IP also set as UPF `core.gateway`).
  - DN Pod has route `10.60.0.0/24 via 172.22.1.3 dev net1` back to the UE pool.
    **This route runs in the `dn` Pod (external data network), NOT inside UPF** — it tells the DN where to
    send UE-destined packets. Inside UPF, BESS's `route_control.py` programs per-neighbor routes on `access`/`core`.
  - `dn` is a **standalone bare Pod** (1 container named `dn`, `kind: Pod` with no Deployment owner, command ending in
    `sleep infinity`) simulating an external server/router on N6. It has `ip_forward=1` and runs
    `iptables -t nat -A POSTROUTING -s 10.60.0.0/24 -o eth0 -j MASQUERADE` so UE traffic going beyond the N6 segment
    (e.g. Internet / `dns-primary` `8.8.8.8`) is source-NATed to `dn`'s pod IP (`eth0`) and can reach the real Internet
    via Flannel and host NAT, with replies un-NATed and routed back to UPF `172.22.1.3`.
- **UE-side routing (`rt_uesimtun0` policy routing)**:
  UERANSIM `nr-ue` does **not** replace the main default route on `eth0`. It adds policy rule
  `from 10.60.0.1 lookup rt_uesimtun0` (table `rt_uesimtun0`: `default dev uesimtun0 scope link`). Therefore:
  - `ping <ip>` without `-I` uses source `eth0` IP and exits Flannel directly (**bypasses 5G** — false positive!).
  - `ping -I uesimtun0 <ip>` (or `ping -I 10.60.0.1 <ip>`) forces traffic into the GTP-U tunnel through UPF and DN.
- **UE pool / SIM defaults (provisioned by SimApp via WebUI)**:
  - PLMN `208`/`93` (`mcc: '208'`, `mnc: '93'`), TAC `1`.
  - Slice `sst: 1`, `sd: "010203"`; DNN `internet`; UE IP pool `10.60.0.1/24` (`dns-primary: 8.8.8.8`).
    SMF interprets `10.60.0.1/24` as pool subnet `10.60.0.0/24` starting allocation at offset `1` (`10.60.0.1`).
  - Subscribers `208930100007500`..`208930100007509`, key `5122250214c33e723a5dd523fc145fc0`,
    OPC `981d464c7c52eb6e5036234984ad0bcf`. `../../ueransim/sdcore/ueransim.yaml` uses `208930100007500` (`10.60.0.1` on first session).

### Why these specific UPF settings work

1. **`mode: af_packet` + `cniPlugin: macvlan` + `ipam: static`**:
   Avoids DPDK, hugepages, SR-IOV/VFIO and any StorageClass/device-plugin requirements.
   BESS attaches its `access`/`core` interfaces directly in `af_packet` mode on top of the macvlan NICs.
2. **`ran.subnet: 172.22.2.0/24` (kept distinct from `172.22.0.0/24`)**:
   `bess-init` runs `ip route replace <ran.subnet> via <access.gateway>`. If `ran.subnet` were
   `172.22.0.0/24` (the connected N3 subnet), it would replace the kernel's connected route
   `172.22.0.0/24 dev access` and force N3 traffic through gateway MAC resolution.
   Keeping `ran.subnet` on a separate unused subnet preserves the connected `scope link` route on `access`.
3. **`route_control.py` neighbor learning + static MAC pinning**:
   BESS `routectl` (`route_control.py`) watches only `access` and `core` routes. Connected `scope link` routes
   are `on_link`, so `routectl` installs per-host `/32` routes (`172.22.0.11/32`, `172.22.1.1/32`, etc.)
   using each neighbor's MAC learned from ARP/netlink events. However, `route_control.py` caches routes by
   `(interface, prefix, len)` and neighbors by IP only — it ignores `RTM_DELNEIGH` and never updates an
   already-installed route when a neighbor keeps the same IP but gets a new random MAC on pod recreation.
   All four MACs are therefore pinned: UPF `access.mac`/`core.mac` (supported natively by the chart's
   `statefulset-upf.yaml`) and `"mac"` in `../../ueransim/sdcore/ueransim.yaml` Multus `networks` annotations (supported because the
   chart NADs set `"capabilities": {"mac": true}`).
4. **Separate dummy parent NICs (`n3-dummy` / `n6-dummy`) instead of sharing host NIC `ens3`**:
   Macvlan `bridge` mode floods L2 broadcasts to every macvlan subinterface on the same lower device, and
   Linux defaults to weak-host ARP (`arp_ignore=0`), so when `access` and `core` share `ens3` **both** interfaces
   answer ARP requests for each other's IPs. Whichever ARP reply arrives last wins on the peer, causing gNB to
   send GTP-U (`172.22.0.11 -> 172.22.0.3`) to `core`'s MAC (or DN to reply to `access`'s MAC) — packets
   then arrive on the wrong BESS port and are blackholed. Separate dummy lower devices give N3 and N6 fully
   isolated L2 broadcast domains (also keeping busy LAN broadcast traffic off `access`/`core`). Frames between
   macvlan subinterfaces on the same dummy lower device are still forwarded in-kernel by MAC address.
   Note: the host root network namespace itself cannot reach macvlan endpoints directly (standard Linux
   macvlan behavior) — run N6 pings from the `dn` Pod, not from the host. Dummy interfaces are node-local, so
   UPF, `ueransim` and `dn` pods must be scheduled on the same node (true on a single-node cluster).
5. **`gratuitousArp.enabled: false` (no `arping` sidecar)**:
   Upstream chart's `arping` sidecar runs `ping -c 2 <gateway>` from an image without `CAP_NET_RAW`, failing
   every 10s with `ping: permission denied (are you root?)`. Disabling it leaves `upf-0` with 4 containers
   (`bessd`, `routectl`, `web`, `pfcp-agent`) — `route_control.py` already probes `access.gateway` and
   `core.gateway` via its own ARP/ping thread and learns their MACs.

## Prerequisites

1. Kubernetes cluster with **Flannel** (`10.244.0.0/16`), **Multus thick**, and **Helm** installed —
   e.g. via `../../orchestrator/install-k8s.sh`.

   > **Multus thick resources and binary install (`../../orchestrator/multus-daemonset-thick.yml`)**:
   > Upstream Multus thick ships `limits: {cpu: "100m", memory: "50Mi"}`. Because Multus thick executes
   > delegate CNI plugins (`flannel`, `bridge`, `macvlan`, `host-local`) as child processes inside its own
   > container cgroup, creating ~12 pods at once causes **cgroup OOM kills of `multus-daemon`** and severe
   > CPU throttling. Its init `cp` of `/opt/cni/bin/multus-shim` can also fail with `Text file busy`
   > (`ETXTBSY`) when kubelet concurrently spawns `multus-shim` for other pods.
   > `../../orchestrator/multus-daemonset-thick.yml` fixes both:
   > - `requests: {cpu: "100m", memory: "100Mi"}`, `limits: {memory: "1Gi"}` (no CPU limit).
   > - Atomic binary replacement (`cp` to temp file + `mv -f`) which is immune to `ETXTBSY`.
   >
   > `install-k8s.sh` applies this local file directly. If fixing an already-running cluster, run:
   > `kubectl apply -f ../../orchestrator/multus-daemonset-thick.yml`

2. Host dummy interfaces `n3-dummy` and `n6-dummy`: create them with `./host-n3-n6-dummy.sh` before deploying
   (and again after a host reboot, unless persisted via systemd/networkd). They use MTU `1500` by default;
   UERANSIM `uesimtun0` MTU is `1400`.

3. Container images in containerd (`k8s.io` namespace). All chart images use `imagePullPolicy: IfNotPresent`.
   On hosts with slow `ghcr.io` access, **pre-pull and unpack all images before `helm install`** so pod
   startup does not compete with image unpacking I/O:
   - From `ghcr.io/omec-project` (`values.yaml` / chart defaults):
     `pod-init:rel-1.3.2`, `5gc-af:rel-1.0.1`, `5gc-amf:rel-3.3.4`, `5gc-ausf:rel-3.1.3`,
     `5gc-nrf:rel-3.1.4`, `5gc-nssf:rel-3.1.3`, `5gc-pcf:rel-3.2.4`, `5gc-smf:rel-4.3.7`,
     `5gc-udm:rel-3.1.3`, `5gc-udr:rel-3.1.3`, `5gc-webui:rel-3.1.7`, `upfadapter:rel-2.3.0`,
     `simapp:rel-1.10.2`, `upf-bess:rel-2.7.0`, `upf-pfcp:rel-2.7.0`.
   - Local images used by custom manifests: `docker.io/library/mongo:6.0` and
     `docker.io/library/docker_ueransim:v3.2.8` (built/tagged locally or loaded into containerd via
     `docker save <image> | ctr -n k8s.io images import -`, or `ctr -n k8s.io images pull docker.io/library/...`
     if Docker Hub is reachable).

## Deploy

Run from this directory (`5gc-deployments/sdcore/6.2.0`) with `KUBECONFIG` set (for root, `export KUBECONFIG=/etc/kubernetes/admin.conf`).
Use `/usr/bin/kubectl` if an older `/usr/local/bin/kubectl` shadows `PATH`.

```bash
export KUBECONFIG=/etc/kubernetes/admin.conf

# 0. Host L2 parent interfaces for N3 and N6 macvlan networks (re-run after host reboot)
./host-n3-n6-dummy.sh

# 1. External MongoDB replica set (creates namespace sdcore-5g, headless Service, StatefulSet, init Job)
kubectl apply -f mongodb-external.yaml
kubectl -n sdcore-5g wait --for=condition=complete job/mongodb-rs-init --timeout=180s
kubectl -n sdcore-5g logs job/mongodb-rs-init
# Expected: "MongoDB rs0 is PRIMARY"

# 2. Official SD-Core Helm chart 6.2.0 (namespace must be sdcore-5g: referenced in values.yaml MongoDB URL)
helm install sdcore-5g oci://ghcr.io/omec-project/sd-core \
  --version 6.2.0 \
  -n sdcore-5g \
  -f values.yaml
# For subsequent changes use: helm upgrade sdcore-5g oci://ghcr.io/omec-project/sd-core --version 6.2.0 -n sdcore-5g -f values.yaml
# If Helm fails writing its content cache under /root/.cache/helm with "read-only file system",
# point HELM_CACHE_HOME at another writable directory (e.g. export HELM_CACHE_HOME=/var/cache/helm).

# Wait for all 12 NF/UPF-adapter/WebUI/SimApp Deployments and upf-0 (4/4) to become Ready.
kubectl -n sdcore-5g rollout status deployment/webui --timeout=300s
kubectl -n sdcore-5g rollout status statefulset/upf --timeout=300s
kubectl -n sdcore-5g get pods

# 3. UERANSIM gNB + UE and N6 DN endpoint (test side in 5gc-deployments/ueransim/sdcore/;
# apply AFTER helm install so NADs access-net/core-net exist)
kubectl apply -f ../../ueransim/sdcore/ueransim.yaml
kubectl -n sdcore-5g wait --for=condition=Ready pod/ueransim pod/dn --timeout=120s
```

## Verify

```bash
# 1. gNB NG Setup and UE registration / PDU session logs
kubectl -n sdcore-5g logs ueransim -c gnb --tail=20
kubectl -n sdcore-5g logs ueransim -c ue --tail=30

# 2. UE TUN interface IP (allocated from pool subnet 10.60.0.0/24)
kubectl -n sdcore-5g exec ueransim -c ue -- ip addr show uesimtun0

# 3. N3 direct reachability (gNB net1 -> UPF access macvlan IP)
kubectl -n sdcore-5g exec ueransim -c gnb -- ping -I 172.22.0.11 -c 3 172.22.0.3

# 4. End-to-end N3/N6 user-plane ping over UE TUN to DN endpoint (172.22.1.1)
# Always pass -I uesimtun0 so ICMP enters the GTP-U tunnel instead of pod eth0 (Flannel).
kubectl -n sdcore-5g exec ueransim -c ue -- ping -I uesimtun0 -c 10 172.22.1.1

# 5. Full 1400-byte IP packet test with DF (1372 payload + 28 IP/ICMP headers = 1400B uesimtun0 MTU)
kubectl -n sdcore-5g exec ueransim -c ue -- ping -I uesimtun0 -c 5 -s 1372 -M do 172.22.1.1

# 6. Reverse direction DN -> UE (replace 10.60.0.1 with the UE's actual TUN IP if SMF assigned a later offset)
kubectl -n sdcore-5g exec dn -- ping -c 5 10.60.0.1

# 7. External Internet reachability through the 5G tunnel (UE -> GTP-U -> UPF -> DN NAT -> Internet -> 8.8.8.8)
kubectl -n sdcore-5g exec ueransim -c ue -- ip route get 8.8.8.8 from 10.60.0.1   # must show dev uesimtun0 table rt_uesimtun0
kubectl -n sdcore-5g exec ueransim -c ue -- ping -I uesimtun0 -c 5 8.8.8.8

# 8. UPF route/neighbor programming logs
kubectl -n sdcore-5g logs upf-0 -c routectl --tail=20
```

### Verified results (2026-12-31, single-node k8s v1.38.0, pool `10.60.0.1/24`, N3 `172.22.0.0/24` / N6 `172.22.1.0/24`, Helm revision 4)

- **Core pods**: all 12 Deployments (`af`, `amf`, `ausf`, `nrf`, `nssf`, `pcf`, `smf`, `udm`, `udr`,
  `upf-adapter`, `webui`, `simapp`) `1/1 Running`; `upf-0` `4/4 Running` (`gratuitousArp.enabled: false`);
  `mongodb-0` `1/1 Running`.
- **UE pool**: MongoDB `aether.webconsoleData.snapshots.devGroupData` holds `ue-ip-pool: "10.60.0.1/24"`; SMF config
  poll reports `UeSubnet:10.60.0.1/24`.
- **SMF**: `AssociatedSetUpSuccess` with UPF via `upf-adapter`; UPF N3 `transportLayerAddress` sent to gNB is
  `172.22.0.3`. First session after allocator reset: `allocated UE address 10.60.0.1, offset 1 in pool 10.60.0.0/24`
  and `PFCP Session Establishment accepted`.
- **gNB**: `NG Setup procedure is successful`, `PDU session resource(s) setup for UE[1] count[1]`.
- **UE (`208930100007500`)**: `Initial Registration is successful` and `PDU Session establishment is successful PSI[1]`;
  `uesimtun0` has IPv4 `10.60.0.1` (UERANSIM configures TUN prefix `/16`; DN route is `10.60.0.0/24 via 172.22.1.3 dev net1`).
- **L2 / MAC / ARP checks**:
  - UPF `access` (`172.22.0.3/24`, MAC `02:00:00:00:fc:03`) is on lower `n3-dummy` (ifindex `297`); `core`
    (`172.22.1.3/24`, MAC `02:00:00:00:fa:03`) is on lower `n6-dummy` (ifindex `298`).
  - gNB `net1@if297` (`172.22.0.11/24`, MAC `02:00:00:00:fc:0b`), DN `net1@if298` (`172.22.1.1/24`, MAC `02:00:00:00:fa:01`).
  - Neighbor tables: gNB `172.22.0.3 lladdr 02:00:00:00:fc:03 REACHABLE`, DN `172.22.1.3 lladdr 02:00:00:00:fa:03 REACHABLE`.
  - BESS `DstMAC` modules: `['accessDstMAC02000000FC0B', 'coreDstMAC02000000FA01']` only.
- **User plane pings (all `0% packet loss`)**:
  - N3 gNB → UPF (`172.22.0.11` → `172.22.0.3`): `5/5` received (rtt avg `0.136 ms`).
  - N6 UE TUN → DN (`172.22.1.1`):
    - With UE `10.60.0.1`: `10/10` received (rtt avg `1.868 ms`).
    - Also verified on a second session with UE `10.60.0.29` (same pool): `10/10` received (rtt avg `2.376 ms`).
  - Full 1400B IP DF ping (`-s 1372 -M do` → `172.22.1.1`): `5/5` received (rtt avg `2.825 ms` on `10.60.0.1`, `3.953 ms` on `10.60.0.29`).
  - DN → UE: `5/5` received for both `10.60.0.1` (rtt avg `2.672 ms`) and `10.60.0.29` (rtt avg `1.850 ms`).
  - Internet via `uesimtun0` (`ping -I uesimtun0 -c 5 8.8.8.8` with UE `10.60.0.1`): `5 packets transmitted, 5 received,
    0% packet loss` (`from 10.60.0.1 uesimtun0`, `ttl=101`, rtt avg `188.727 ms` — real external `8.8.8.8` reached through
    GTP-U → UPF `core` → `dn` MASQUERADE → `eth0` → Internet, NOT via Flannel `eth0`). Verified right after recreating
    only `dn` (`dn` pod IP changed from `10.244.0.69` to `10.244.0.70`), leaving `upf-0` and the UE session untouched.
    Before adding DN MASQUERADE, the same `ping -I uesimtun0 8.8.8.8` had 100% loss because un-NATed `10.60.0.1` packets
    forwarded out `dn` `eth0` were dropped as unroutable on the host/physical network.
- **Allocator note**: SMF allocates the next free offset in `10.60.0.0/24` (e.g. `10.60.0.29` when earlier sessions
  haven't all timed out yet). Restarting `smf` resets the allocator to `10.60.0.1` (verified above).

## Operations and troubleshooting

- **`dn` and `ueransim` are bare Pods**: `kubectl apply` cannot change Pod `args` or Multus network annotations
  on an existing Pod, and MAC/IP assignments only apply to a fresh sandbox. Always recreate them with
  `kubectl -n sdcore-5g delete pod dn ueransim` followed by `kubectl apply -f ../../ueransim/sdcore/ueransim.yaml`.
- **PFCP association rules with `upf-adapter` (why cause `72` `no association found for NodeID` happens)**:
  - `upf-adapter` initiates its PFCP Association Setup toward UPF `pfcp-agent` **only once**, when activating a UPF
    node. It never re-sends Association Setup on an already-active UPF node.
  - UPF `pfcp-agent` runs with `ReadTimeout: 15` (15s idle timeout) and `EnableHBTimer: false`. If its PFCP peer
    connection with `upf-adapter` carries **no PFCP packets for 15 seconds** (e.g. `smf` is restarted before
    `upf-adapter` finishes its first association, leaving a >15s SMF outage window), `pfcp-agent` logs
    `read timeout for connection ... is the SMF still alive?`, closes the socket and **deletes the association**.
    Afterwards it rejects every Session Establishment from that `upf-adapter` IP with cause `72`.
  - Likewise, if `upf-0` restarts, `pfcp-agent`'s association table is wiped while `upf-adapter` keeps running.
  - **Clean recovery without restarting `upf-0`** (SMF must be up **before** `upf-adapter` re-associates, and do
    **not** restart `smf` again afterward — once associated and active, SMF heartbeats keep the link alive):
    ```bash
    kubectl -n sdcore-5g rollout restart deployment/smf
    kubectl -n sdcore-5g rollout status deployment/smf --timeout=120s
    kubectl -n sdcore-5g rollout restart deployment/upf-adapter
    kubectl -n sdcore-5g rollout status deployment/upf-adapter --timeout=120s
    # Confirm association succeeded for the current upf-adapter pod IP (and no read timeout on it):
    kubectl -n sdcore-5g logs upf-0 -c pfcp-agent --since=2m | grep -E 'association setup done|read timeout'
    kubectl -n sdcore-5g delete pod ueransim dn --ignore-not-found --wait=true
    kubectl apply -f ../../ueransim/sdcore/ueransim.yaml
    ```
  - **If `upf-0` itself was restarted**: wait `upf-0` Ready first, then run the `smf`-then-`upf-adapter` sequence
    above (`upf-adapter` last so SMF traffic is already flowing when it associates).
  - **Restarting only `smf`** (`rollout restart deployment/smf` + recreating `ueransim`) while `upf-0` and an
    already-associated `upf-adapter` keep running preserves the PFCP association (verified) and resets the UE IP
    allocator so the next session gets `10.60.0.1`.
- **Changing the UE pool later**:
  1. Edit `ue-ip-pool` under `omec-sub-provision.config.simapp.cfgFiles.simapp.yaml.configuration.device-groups`
     in `values.yaml`. Keep the complete `device-groups` list item (IMSI list, MSISDN list, `ip-domains`, QoS,
     `site-info`) — Helm merges maps recursively but replaces lists wholesale.
  2. Update the return route in `../../ueransim/sdcore/ueransim.yaml` (`dn` container `args`) to match the new pool's network CIDR
     (e.g. pool `10.60.0.1/24` → route `10.60.0.0/24`).
  3. Run `helm upgrade sdcore-5g oci://ghcr.io/omec-project/sd-core --version 6.2.0 -n sdcore-5g -f values.yaml`
     (prefix with `HELM_CACHE_HOME=<writable-dir>` if `/root/.cache/helm` returns `read-only file system`).
  4. Restart `simapp` (`kubectl -n sdcore-5g rollout restart deployment/simapp`) so it pushes the new device group
     to WebUI/MongoDB, then restart `smf` (to apply `UeSubnet` cleanly and reset the IP allocator) and recreate
     `dn` and `ueransim`.

## Cleanup

```bash
export KUBECONFIG=/etc/kubernetes/admin.conf
kubectl -n sdcore-5g delete pod ueransim dn --ignore-not-found
kubectl -n sdcore-5g delete configmap ueransim-config --ignore-not-found
helm uninstall sdcore-5g -n sdcore-5g
kubectl -n sdcore-5g delete job mongodb-rs-init --ignore-not-found
kubectl -n sdcore-5g delete statefulset mongodb --ignore-not-found
kubectl -n sdcore-5g delete service mongodb --ignore-not-found
# Optional: remove the namespace and any remaining Completed pods
# kubectl delete namespace sdcore-5g
# Optional: remove the host dummy interfaces
# ip link del n3-dummy; ip link del n6-dummy
```
