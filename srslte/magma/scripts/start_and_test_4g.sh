#!/usr/bin/env bash
# One-shot 4G srsLTE ZMQ bring-up and attach/data-plane verification against Magma Docker AGW.
#
# What it does (safe to re-run):
#   1. Ensures external docker network srslte_mgmt (172.22.1.0/24) and host RAN bridge br-ran exist.
#   2. Removes gate files, recreates ONLY srsenb_zmq and srsue_zmq (--no-deps, project `magma`, never `down`)
#      so their /mnt/srslte bind mount points at THIS directory's config/ (clean netns, clean RRC state).
#      Both containers block inside their startup loop until gate files are touched.
#   3. Runs setup_s1u_veth.sh (wires S1-U veth into OVS gtp_br0 with cookie=0x6e7731, gtpu port, tc csum fix,
#      NAT/FORWARD, and RAN control-plane veth ran0 172.21.0.110 via network/setup_ran_ctrl_net.sh).
#   4. Provisions NMS idempotently (setup_nms.py), touches .s1u_ready, waits for eNB mme_connected=true.
#   5. Touches .ue_ready, waits for UE tun_srsue IP in 10.60.0.0/24, re-runs setup_s1u_veth.sh to add UE test routes.
#   6. Warm-up pings, then asserts 0% packet loss to 10.1.0.1 (mtr0 gateway) and 223.5.5.5 (NAT egress).
#
# Usage:
#   sudo bash start_and_test_4g.sh
#   sudo bash start_and_test_4g.sh --no-recreate   # docker restart existing containers instead of recreating them
#   sudo bash start_and_test_4g.sh --skip-nms      # skip NMS provisioning step
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CFG_DIR="$SCRIPT_DIR/../config"
COMPOSE_FILE="$SCRIPT_DIR/../docker-compose.yaml"
PROJECT="magma"
ENB_C="srsenb_zmq"
UE_C="srsue_zmq"
# srsRAN_4G image from Huawei Cloud SWR (pulled automatically when missing; never built locally)
IMAGE="swr.cn-north-4.myhuaweicloud.com/cn_5gc/docker_srslte:v23.11"
ENB_SERIAL="1202000091183FP0045"
RAN_CTRL_SCRIPT="$SCRIPT_DIR/../../../magma/network/setup_ran_ctrl_net.sh"

DO_RECREATE=1
DO_NMS=1
for arg in "$@"; do
    case "$arg" in
        --no-recreate) DO_RECREATE=0 ;;
        --skip-nms) DO_NMS=0 ;;
        -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

log() { echo "[start_and_test_4g] $*"; }
die() { echo "[start_and_test_4g] ERROR: $*" >&2; exit 1; }

[ -f "$COMPOSE_FILE" ] || die "Missing $COMPOSE_FILE"
docker image inspect "$IMAGE" >/dev/null 2>&1 || { log "Image not present locally; pulling $IMAGE from Huawei Cloud SWR..."; docker pull "$IMAGE" || die "Failed to pull $IMAGE from SWR."; }

echo "==> [1/6] Ensuring srslte_mgmt network and br-ran control-plane bridge"
if ! docker network inspect srslte_mgmt >/dev/null 2>&1; then
    log "Creating external bridge network srslte_mgmt (172.22.1.0/24)..."
    docker network create --driver bridge --subnet 172.22.1.0/24 --gateway 172.22.1.1 srslte_mgmt >/dev/null
elif [ "$(docker network inspect srslte_mgmt --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}')" != "172.22.1.0/24" ]; then
    die "srslte_mgmt already exists with a different subnet (old 192.168.62.0/24?). Remove the old srsenb_zmq/srsue_zmq containers first (docker rm -f srsenb_zmq srsue_zmq), then run: docker network rm srslte_mgmt"
fi
bash "$RAN_CTRL_SCRIPT" --bridge-only

echo "==> [2/6] Starting $ENB_C and $UE_C gated (project $PROJECT, --no-deps, never 'down')"
rm -f "$CFG_DIR/.s1u_ready" "$CFG_DIR/.ue_ready"

# Verify compose can find the two services in our file
SVCS=$(docker compose -p "$PROJECT" -f "$COMPOSE_FILE" config --services 2>/dev/null || true)
for s in srsenb_zmq srsue_zmq; do
    echo "$SVCS" | grep -qx "$s" || die "Service $s missing in $COMPOSE_FILE"
done

# Ensure both containers exist in compose project or adopt/recreate them safely with --no-deps.
# Explicitly listing service names + --no-deps guarantees no other container in project `magma` is touched.
if [ "$DO_RECREATE" -eq 1 ]; then
    # Remove stale standalone containers with the same names that are not managed by this compose service set
    for c in "$ENB_C" "$UE_C"; do
        if docker inspect "$c" >/dev/null 2>&1; then
            PROJ=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$c" 2>/dev/null || true)
            SVC=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "$c" 2>/dev/null || true)
            if [ "$PROJ" != "$PROJECT" ] || { [ "$SVC" != "srsenb_zmq" ] && [ "$SVC" != "srsue_zmq" ]; }; then
                die "Container $c exists outside expected compose labels (project=$PROJ service=$SVC); refusing to touch it."
            fi
        fi
    done
    (cd "$SCRIPT_DIR" && docker compose -p "$PROJECT" -f "$COMPOSE_FILE" up -d --no-deps --force-recreate srsenb_zmq srsue_zmq)
else
    # Keep container objects; restart processes so they re-enter the gate loops with cleared flags
    for c in "$ENB_C" "$UE_C"; do
        if ! docker inspect "$c" >/dev/null 2>&1; then
            (cd "$SCRIPT_DIR" && docker compose -p "$PROJECT" -f "$COMPOSE_FILE" up -d --no-deps "$c")
        else
            docker restart "$c" >/dev/null
        fi
    done
fi
sleep 1
for c in "$ENB_C" "$UE_C"; do
    st=$(docker inspect -f '{{.State.Status}}' "$c")
    [ "$st" = "running" ] || die "Container $c is not running (status=$st)"
done

echo "==> [3/6] Wiring S1-U (gtp_br0, cookie=0x6e7731) and RAN control-plane (ran0 172.21.0.110)"
bash "$SCRIPT_DIR/setup_s1u_veth.sh"

if [ "$DO_NMS" -eq 1 ]; then
    echo "==> [4/6] Provisioning NMS (APN, external eNodeB, gateway RAN, subscriber) via setup_nms.py"
    python3 "$SCRIPT_DIR/setup_nms.py"
else
    echo "==> [4/6] Skipping NMS provisioning (--skip-nms)"
fi

log "Touching .s1u_ready so srsenb starts S1 Setup..."
touch "$CFG_DIR/.s1u_ready"

log "Waiting for eNodeB S1 Setup (mme_connected=true via NMS state API)..."
RC_ENB=0
python3 - "$ENB_SERIAL" <<'PYEOF' || RC_ENB=$?
import sys, time, json, re
import requests
requests.packages.urllib3.disable_warnings()

serial = sys.argv[1]
base = "https://magma-test.localhost"
s = requests.Session()
s.trust_env = False
s.verify = False

def csrf(html):
    m = re.search(r"var CONFIG = (\{.*?\});", html, re.S)
    if not m:
        raise RuntimeError("no CSRF config in page")
    return json.loads(m.group(1))["appData"]["csrfToken"]

r = s.get(base + "/user/login", timeout=10); r.raise_for_status()
r = s.post(base + "/user/login", data={"email": "admin@magma.test", "password": "password1234", "_csrf": csrf(r.text)},
           allow_redirects=False, timeout=10)
if r.status_code not in (302, 303):
    raise SystemExit(f"NMS login failed: {r.status_code}")
r = s.get(base + "/nms", timeout=10); r.raise_for_status()
s.headers.update({"x-csrf-token": csrf(r.text), "Content-Type": "application/json"})

url = f"{base}/nms/apicontroller/magma/v1/lte/lte-net/enodebs/{serial}/state"
deadline = time.time() + 90
last = None
while time.time() < deadline:
    try:
        resp = s.get(url, timeout=10)
        if resp.status_code == 200:
            data = resp.json()
            last = data
            # mme_connected may be nested or top-level depending on NMS version
            if data.get("mme_connected") is True or data.get("mmeConnected") is True:
                print(f"eNodeB {serial} mme_connected=true")
                sys.exit(0)
    except Exception as e:
        last = str(e)
    time.sleep(2)
print(f"WARNING: mme_connected not confirmed via NMS state within 90s (last={str(last)[:300]}); checking enb.log...", file=sys.stderr)
sys.exit(2)
PYEOF
if [ "$RC_ENB" -ne 0 ]; then
    # NMS state lags behind the AGW (magmad checkin interval); eventd's s1_setup_success
    # plus a live SCTP association on :36412 is authoritative enough to proceed.
    log "Fallback check: eventd s1_setup_success + established SCTP on :36412..."
    SCTP_EST=$(ss -Y state established '( sport = :36412 )' 2>/dev/null | grep -c ESTAB || true)
    if docker logs eventd 2>&1 | grep -q "s1_setup_success" && [ "${SCTP_EST:-0}" -ge 1 ]; then
        log "S1 Setup confirmed via eventd + SCTP; continuing to UE attach (UE attach is the authoritative check)."
    else
        docker logs --tail 30 eventd 2>&1 || true
        docker logs --tail 30 oai_mme 2>&1 || true
        die "eNodeB did not reach S1 connected state."
    fi
fi

echo "==> [5/6] Touching .ue_ready and waiting for UE attach + tun_srsue IP in 10.60.0.0/24"
touch "$CFG_DIR/.ue_ready"

UE_PID=$(docker inspect -f '{{.State.Pid}}' "$UE_C")
UE_IP=""
for i in $(seq 1 120); do
    UE_LINE=$(nsenter -t "$UE_PID" -n ip -4 -o addr show dev tun_srsue 2>/dev/null | head -1 || true)
    if [ -n "$UE_LINE" ]; then
        UE_IP=$(echo "$UE_LINE" | awk '{split($4,a,"/"); print a[1]}')
        break
    fi
    if [ $((i % 15)) -eq 0 ]; then
        log "Still waiting for tun_srsue... ($i s)"
        tail -n 5 "$CFG_DIR/ue.log" 2>/dev/null || true
    fi
    sleep 1
done

if [ -z "$UE_IP" ]; then
    tail -n 50 "$CFG_DIR/ue.log" 2>/dev/null || true
    docker logs --tail 40 oai_mme 2>&1 || true
    die "UE did not obtain tun_srsue IP within 120s"
fi

case "$UE_IP" in
    10.60.0.*) log "UE attached and obtained IP $UE_IP on tun_srsue (expected 10.60.0.0/24 pool)." ;;
    *) die "UE obtained unexpected IP $UE_IP (expected 10.60.0.0/24)" ;;
esac

# Re-run S1-U script so it installs UE test routes via tun_srsue (now that tun_srsue exists)
bash "$SCRIPT_DIR/setup_s1u_veth.sh"
nsenter -t "$UE_PID" -n ip -4 addr show dev tun_srsue
nsenter -t "$UE_PID" -n ip route

echo "==> [6/6] 4G user-plane ping tests (warm-up then 0% loss assertions)"
nsenter -t "$UE_PID" -n ping -I tun_srsue -c 5 -W 2 10.1.0.1 >/dev/null 2>&1 || true

RC=0
echo "--- Ping 10.1.0.1 (AGW mtr0 gateway IP) ---"
OUT1=$(nsenter -t "$UE_PID" -n ping -I tun_srsue -c 5 -W 2 10.1.0.1 || true)
echo "$OUT1"
grep -q " 0% packet loss" <<<"$OUT1" || RC=1

echo "--- Ping 223.5.5.5 (public IP via AGW NAT MASQUERADE) ---"
OUT2=$(nsenter -t "$UE_PID" -n ping -I tun_srsue -c 5 -W 2 223.5.5.5 || true)
echo "$OUT2"
if ! grep -q " 0% packet loss" <<<"$OUT2"; then
    log "Public ping had loss on first attempt; retrying once after brief settle..."
    sleep 3
    OUT2=$(nsenter -t "$UE_PID" -n ping -I tun_srsue -c 5 -W 2 223.5.5.5 || true)
    echo "$OUT2"
    grep -q " 0% packet loss" <<<"$OUT2" || RC=1
fi

echo "----- OVS S1-U flow counters (cookie=0x6e7731) -----"
ovs-ofctl -O OpenFlow13 dump-flows gtp_br0 "cookie=0x6e7731/-1" || true

if [ "$RC" -eq 0 ]; then
    echo "SUCCESS: 4G eNB S1 Setup + UE attach ($UE_IP) + S1-U user-plane ping all passed."
else
    echo "PARTIAL/FAIL: UE got IP $UE_IP but one or more pings failed." >&2
fi
exit "$RC"
