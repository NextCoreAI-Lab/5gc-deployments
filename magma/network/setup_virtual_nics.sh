#!/usr/bin/env bash
# Magma virtual secondary NIC manager.
#
# Purpose:
#   Magma Docker AGW normally expects two NIC roles on the host:
#     1) NAT / S5-S8 egress (nat_iface in pipelined.yml, e.g. ens3) - always kept on a physical NIC.
#     2) Secondary management / S11 / TR-069 NIC (mme.yml s11_iface_name, pipelined.yml enodeb_iface,
#        enodebd.yml tr069.interface, e.g. ens8 with 192.168.60.100/24).
#   When the host has ONLY ONE physical NIC, this script creates a virtual NIC (veth pair or dummy)
#   to take role 2 so the AGW starts cleanly and runs 4G/5G normally. S1AP / N2 (br-ran), S1-U / N3
#   (OVS gtp_br0) and NAT (nat_iface on ens3) are NOT affected.
#
# Why virtual NIC works here (verified against Magma v1.9.0 source and live containers):
#   - All AGW containers use network_mode: host, so a host virtual interface is directly visible to
#     magmad (generate_oai_config.py), oai_mme, pipelined and enodebd.
#   - pipelined uses enodeb_iface only for optional IRQ/ethtool tuning (guarded / try-except, dp_irq not
#     set), IPv6 solicitation (has fallback) and node_state_manager (downlink_ip_address=10.60.0.1 is set,
#     so it does not read the IP from enodeb_iface). eBPF is disabled (ebpf.enabled=false).
#   - Keeping the same IP CIDR (default 192.168.60.100/24) on the virtual NIC means mme.conf S11 and
#     enodebd TR-069 / perf_mgmt_port bindings do not change their IP addresses.
#
# Modes / usage:
#   bash setup_virtual_nics.sh                              # status only (read-only)
#   sudo bash setup_virtual_nics.sh --mode auto --apply     # use physical 2nd NIC if present, else virtual
#   sudo bash setup_virtual_nics.sh --mode virtual --apply  # force virtual NIC (veth) and switch AGW configs
#   sudo bash setup_virtual_nics.sh --mode virtual --type dummy --apply
#   sudo bash setup_virtual_nics.sh --mode virtual --disable-physical-link --apply
#                                                           # also bring physical 2nd NIC DOWN to simulate a true 1-NIC host
#   sudo bash setup_virtual_nics.sh --restore               # switch back to physical 2nd NIC (incl. IPv6) and remove virtual NIC
#   sudo bash setup_virtual_nics.sh --ensure-links-only     # (systemd boot helper) only recreate link+IP, no yml/container changes
#   sudo bash setup_virtual_nics.sh --install-boot-unit     # install & enable systemd boot unit for virtual NIC links
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGW_CONFIG_DIR="${AGW_CONFIG_DIR:-/var/opt/magma/configs}"
STATE_DIR="${STATE_DIR:-/var/opt/magma/network}"
STATE_FILE="$STATE_DIR/virtual_nics.state"
BACKUP_DIR="$STATE_DIR/backup"
DOCKER_DIR="${DOCKER_DIR:-/var/opt/magma/docker}"

MODE="status"
NIC_TYPE="veth"
VIFACE="magma_s1"
IP_CIDR=""
PHYS_IFACE=""
NAT_IFACE="ens3"
DISABLE_PHYS_LINK=0
INSTALL_BOOT_UNIT=0
DO_APPLY=0
USER_SET_IFACE=0
USER_SET_PHYS=0
USER_SET_CIDR=0

log()  { echo "[setup_virtual_nics] $*"; }
die()  { echo "[setup_virtual_nics] ERROR: $*" >&2; exit 1; }

usage() {
    sed -n '2,38p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --mode) MODE="${2:?missing value for --mode}"; shift 2 ;;
        --type) NIC_TYPE="${2:?missing value for --type}"; shift 2 ;;
        --iface) VIFACE="${2:?missing value for --iface}"; USER_SET_IFACE=1; shift 2 ;;
        --ip-cidr) IP_CIDR="${2:?missing value for --ip-cidr}"; USER_SET_CIDR=1; shift 2 ;;
        --physical-iface) PHYS_IFACE="${2:?missing value for --physical-iface}"; USER_SET_PHYS=1; shift 2 ;;
        --disable-physical-link) DISABLE_PHYS_LINK=1; shift ;;
        --apply) DO_APPLY=1; shift ;;
        --restore) MODE="physical"; DO_APPLY=1; shift ;;
        --ensure-links-only) MODE="ensure-links"; shift ;;
        --install-boot-unit) INSTALL_BOOT_UNIT=1; DO_APPLY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown argument: $1 (use --help)" ;;
    esac
done

[ "$(id -u)" -eq 0 ] || { if [ "$MODE" != "status" ] || [ "$DO_APPLY" -eq 1 ]; then die "Must run as root for changes"; fi; }

case "$NIC_TYPE" in
    veth|dummy) ;;
    *) die "--type must be veth or dummy" ;;
esac
[ "${#VIFACE}" -le 13 ] || die "Interface name '$VIFACE' too long (max 13 chars so '${VIFACE}p' fits 15)"

# Read scalar from simple yaml (first matching top-level or indented key)
read_yaml_key() {
    local file="$1" key="$2"
    sed -n "s/^[[:space:]]*${key}:[[:space:]]*[\"']\\{0,1\\}\\([^\"'#[:space:]]*\\)[\"']\\{0,1\\}.*$/\1/p" "$file" 2>/dev/null | head -1
}

# Get IPv4 CIDR on an interface
get_iface_cidr() {
    local iface="$1"
    ip -4 -o addr show dev "$iface" 2>/dev/null | awk '{print $4; exit}' || true
}

# Detect physical NICs (interfaces that have a backing /sys/class/net/<if>/device or are PCI/virtual-ethernet with permanent addr)
list_physical_ifaces() {
    local n
    for p in /sys/class/net/*; do
        n=$(basename "$p")
        case "$n" in
            lo|docker*|br-*|br[0-9]*|veth*|gtp*|uplink*|mtr0|dhcp0|li_port|ipfix0|proxy_port*|FlClash|dummy*) continue ;;
        esac
        # Skip bridges, OVS internal ports and wireguard/tun
        if [ -L "$p/master" ] || [ "$(cat "$p/type" 2>/dev/null)" != "1" ]; then
            continue
        fi
        # Exclude typical software interfaces without physical device when they are OVS/bridge/dummy/tun
        local kind
        kind=$(basename "$(readlink -f "$p" 2>/dev/null)" 2>/dev/null || true)
        if [ -e "$p/device" ] || [[ "$n" =~ ^(enp|ens|eth)[0-9]+$ ]]; then
            # Exclude if it is our virtual interface or NAT iface if not desired by caller
            echo "$n"
        fi
    done | grep -v "^${VIFACE}$" || true
}

detect_orig_phys() {
    if [ -n "$PHYS_IFACE" ]; then
        echo "$PHYS_IFACE"
        return 0
    fi
    # Prefer the current mme.yml s11_iface_name if it is not a virtual interface created by us
    local cur_s11
    cur_s11=$(read_yaml_key "$AGW_CONFIG_DIR/mme.yml" s11_iface_name)
    if [ -n "$cur_s11" ] && [ "$cur_s11" != "$VIFACE" ] && [ "$cur_s11" != "lo" ]; then
        echo "$cur_s11"
        return 0
    fi
    # Else first physical NIC that is not NAT_IFACE
    local cand
    for cand in $(list_physical_ifaces); do
        [ "$cand" = "$NAT_IFACE" ] && continue
        echo "$cand"
        return 0
    done
    # Last resort fallback
    echo "ens8"
}

detect_ip_cidr() {
    if [ -n "$IP_CIDR" ]; then
        echo "$IP_CIDR"
        return 0
    fi
    local orig_phys c
    orig_phys=$(detect_orig_phys)
    c=$(get_iface_cidr "$orig_phys")
    if [ -n "$c" ]; then
        echo "$c"
        return 0
    fi
    echo "192.168.60.100/24"
}

# Find physical second NIC candidate (not NAT_IFACE, not virtual VIFACE, not bridge/OVS)
find_second_physical_nic() {
    local orig_phys cand
    orig_phys=$(detect_orig_phys)
    if [ -n "$orig_phys" ] && [ "$orig_phys" != "$NAT_IFACE" ] && [ -e "/sys/class/net/$orig_phys" ]; then
        # Must be a real physical NIC (has device) or explicitly provided via --physical-iface
        if [ -e "/sys/class/net/$orig_phys/device" ] || [ -n "$PHYS_IFACE" ]; then
            echo "$orig_phys"
            return 0
        fi
    fi
    for cand in $(list_physical_ifaces); do
        [ "$cand" = "$NAT_IFACE" ] && continue
        [ -e "/sys/class/net/$cand/device" ] || continue
        echo "$cand"
        return 0
    done
    echo ""
}

print_status() {
    echo "=== Magma NIC & yml status ==="
    echo "NAT_IFACE (primary physical): $NAT_IFACE"
    echo "Physical NICs detected: $(list_physical_ifaces | tr '\n' ' ')"
    echo "State file ($STATE_FILE):"
    if [ -f "$STATE_FILE" ]; then
        sed 's/^/  /' "$STATE_FILE"
    else
        echo "  (none - not in virtual NIC mode)"
    fi
    for y in mme.yml pipelined.yml enodebd.yml; do
        if [ -f "$AGW_CONFIG_DIR/$y" ]; then
            echo "--- $AGW_CONFIG_DIR/$y ---"
            grep -nE "s11_iface_name|s1ap_iface_name|nat_iface|enodeb_iface|interface:|public_ip" "$AGW_CONFIG_DIR/$y" || true
        fi
    done
    echo "--- Links ---"
    ip -br link show | grep -E "^(lo|ens|eth|enp|magma_)" || true
    ip -br addr show | grep -E "^(lo|ens|eth|enp|magma_)" || true
}

install_boot_unit() {
    local src="$SCRIPT_DIR/magma-virtual-nics.service"
    local dst="/etc/systemd/system/magma-virtual-nics.service"
    [ -f "$src" ] || die "Missing unit template: $src"
    cp "$src" "$dst"
    chmod 644 "$dst"
    systemctl daemon-reload
    systemctl enable magma-virtual-nics.service
    log "Installed and enabled magma-virtual-nics.service (recreates virtual links before docker at boot)."
}

disable_boot_unit_if_present() {
    if systemctl list-unit-files magma-virtual-nics.service >/dev/null 2>&1; then
        if systemctl is-enabled magma-virtual-nics.service >/dev/null 2>&1; then
            systemctl disable magma-virtual-nics.service >/dev/null 2>&1 || true
            log "Disabled magma-virtual-nics.service to avoid recreating virtual NIC at boot."
        fi
    fi
}

# Ensure interface is UP, IPv6 enabled, and has a usable link-local IPv6 address.
# Required because pipelined ipv6_solicitation.py does netifaces.ifaddresses(iface)[AF_INET6]
# and crashes with KeyError: 10 if the interface has no IPv6 address.
ensure_ipv6_on_iface() {
    local iface="$1" mac ll
    [ -e "/sys/class/net/$iface" ] || die "Interface $iface does not exist for IPv6 check"
    ip link set "$iface" up
    sysctl -w "net.ipv6.conf.$iface.disable_ipv6=0" >/dev/null 2>&1 || true
    if ! ip -6 -o addr show dev "$iface" | awk '{print $4}' | grep -q '^fe80:'; then
        mac=$(cat "/sys/class/net/$iface/address")
        ll=$(python3 - "$mac" <<'PY6'
import sys
b = [int(x, 16) for x in sys.argv[1].split(":")]
e = [b[0] ^ 2, b[1], b[2], 0xff, 0xfe, b[3], b[4], b[5]]
g = [format((e[i] << 8) | e[i+1], "02x") for i in range(0, 8, 2)]
print("fe80::" + ":".join(g))
PY6
)
        log "Adding IPv6 link-local $ll/64 to $iface (needed by pipelined ipv6_solicitation)"
        ip -6 addr replace "$ll/64" dev "$iface" nodad
    fi
}

# Create / ensure virtual NIC link and IP only (no yml or container changes).
# Args: <nic_type> <viface> <ip_cidr> <orig_phys> <disable_phys_link>
ensure_virtual_link() {
    local ntype="$1" vif="$2" cidr="$3" orig_phys="$4" disable_phys="$5"
    local ip_only="${cidr%/*}"

    if [ -e "/sys/class/net/$vif" ]; then
        # Safety: never touch a physical PCI device
        if [ -e "/sys/class/net/$vif/device" ]; then
            die "Interface $vif exists and is a PHYSICAL device; refusing to overwrite. Choose another --iface."
        fi
        local link_info
        link_info=$(ip -d -o link show dev "$vif" 2>/dev/null || true)
        if [ "$ntype" = "veth" ] && ! echo "$link_info" | grep -q "veth"; then
            log "Existing $vif is not veth; recreating as veth."
            ip link del "$vif"
        elif [ "$ntype" = "dummy" ] && ! echo "$link_info" | grep -q "dummy"; then
            log "Existing $vif is not dummy; recreating as dummy."
            ip link del "$vif"
        fi
    fi

    if [ "$ntype" = "veth" ]; then
        if ! ip link show "$vif" >/dev/null 2>&1; then
            ip link add "$vif" type veth peer name "${vif}p"
            log "Created veth pair: $vif <-> ${vif}p"
        fi
        ip link set "${vif}p" up
        ip link set "$vif" up
    else
        modprobe dummy 2>/dev/null || true
        if ! ip link show "$vif" >/dev/null 2>&1; then
            ip link add "$vif" type dummy
            log "Created dummy interface: $vif"
        fi
        ip link set "$vif" up
    fi

    # Remove this specific IPv4 address from other interfaces (notably orig_phys) to avoid duplicate IP
    local other_if
    for other_if in $(ip -4 -o addr show | awk -v ip="$ip_only" -v self="$vif" '{split($4,a,"/"); if (a[1]==ip && $2!=self) print $2}'); do
        if [ -n "$orig_phys" ] && [ "$other_if" = "$NAT_IFACE" ]; then
            die "IP $ip_only is also on NAT interface $NAT_IFACE; refusing to disturb primary uplink."
        fi
        log "Moving $ip_only off $other_if -> $vif"
        ip addr del "$cidr" dev "$other_if" 2>/dev/null || true
    done
    ip addr replace "$cidr" dev "$vif"
    # Allow local/forwarded packets on virtual iface like any LAN interface
    sysctl -w "net.ipv4.conf.$vif.rp_filter=2" >/dev/null 2>&1 || true
    sysctl -w "net.ipv6.conf.$vif.accept_ra=0" >/dev/null 2>&1 || true

    ensure_ipv6_on_iface "$vif"

    if [ "$disable_phys" = "1" ] && [ -n "$orig_phys" ] && [ "$orig_phys" != "$NAT_IFACE" ]; then
        if ip link show "$orig_phys" >/dev/null 2>&1; then
            ip link set "$orig_phys" down
            log "Set physical secondary NIC $orig_phys DOWN (simulating a host with only one physical NIC $NAT_IFACE)."
        fi
    fi
}

# Update interface names in the three AGW override yaml files (preserving comments/formatting).
update_ymls() {
    local target_iface="$1" target_ip="$2" target_cidr="$3"
    mkdir -p "$BACKUP_DIR"
    local f
    for f in mme.yml pipelined.yml enodebd.yml; do
        if [ -f "$AGW_CONFIG_DIR/$f" ] && [ ! -f "$BACKUP_DIR/$f.orig" ]; then
            cp -a "$AGW_CONFIG_DIR/$f" "$BACKUP_DIR/$f.orig"
        fi
    done

    python3 - "$AGW_CONFIG_DIR" "$target_iface" "$target_ip" <<'PYEOF'
import re, sys
cfg_dir, iface, ip_addr = sys.argv[1], sys.argv[2], sys.argv[3]

def patch_file(name, pattern, repl, flags=0):
    path = f"{cfg_dir}/{name}"
    txt = open(path).read()
    new_txt, n = re.subn(pattern, repl, txt, flags=flags)
    if n == 0:
        raise SystemExit(f"ERROR: no match for pattern {pattern!r} in {path}")
    if new_txt != txt:
        open(path, "w").write(new_txt)
        print(f"Updated {path} ({n} field(s))")
    else:
        print(f"Unchanged {path}")

patch_file("mme.yml", r'(?m)^(s11_iface_name:\s*).*$', lambda m: f'{m.group(1)}"{iface}"')
patch_file("pipelined.yml", r'(?m)^(enodeb_iface:\s*).*$', lambda m: f'{m.group(1)}"{iface}"')
# enodebd.yml: tr069 block interface + public_ip
txt = open(f"{cfg_dir}/enodebd.yml").read()
txt_new, n1 = re.subn(r'(?m)^(\s*interface:\s*).*$', lambda m: f'{m.group(1)}"{iface}"', txt, count=1)
if n1 == 0:
    raise SystemExit("ERROR: enodebd.yml missing interface key")
txt_new, n2 = re.subn(r'(?m)^(\s*public_ip:\s*).*$', lambda m: f'{m.group(1)}{ip_addr}', txt_new, count=1)
if n2 == 0:
    raise SystemExit("ERROR: enodebd.yml missing public_ip key")
if txt_new != txt:
    open(f"{cfg_dir}/enodebd.yml", "w").write(txt_new)
    print(f"Updated {cfg_dir}/enodebd.yml")
else:
    print(f"Unchanged {cfg_dir}/enodebd.yml")
PYEOF
}

regenerate_oai_and_restart() {
    local expect_iface="$1" expect_ip="$2"
    # Must ensure target interface has IPv6 BEFORE restarting pipelined (ipv6_solicitation KeyError: 10 otherwise)
    ensure_ipv6_on_iface "$expect_iface"
    log "Regenerating OAI mme.conf / spgw.conf via magmad..."
    docker exec magmad python3 /usr/local/bin/generate_oai_config.py >/dev/null
    if [ -f /var/opt/magma/tmp/mme.conf ]; then
        grep -qE "^[[:space:]]*MME_INTERFACE_NAME_FOR_S11_MME[[:space:]]*=[[:space:]]*\"${expect_iface}\"" /var/opt/magma/tmp/mme.conf \
            || die "mme.conf MME_INTERFACE_NAME_FOR_S11_MME was not set to ${expect_iface}"
        grep -qE "MME_IPV4_ADDRESS_FOR_S11_MME[[:space:]]*=[[:space:]]*\"${expect_ip}/" /var/opt/magma/tmp/mme.conf \
            || die "mme.conf MME_IPV4_ADDRESS_FOR_S11_MME does not contain expected IP ${expect_ip}"
        log "Verified mme.conf: MME_INTERFACE_NAME_FOR_S11_MME=\"${expect_iface}\", S11 IP ${expect_ip}"
    fi

    # Restart ONLY via docker restart (never recreate containers -> keeps pipelined writable-layer patches).
    # S1AP interface (br-ran) is unchanged, so sctpd SCTP listeners stay up and do not need restart.
    local c
    for c in oai_mme pipelined enodebd; do
        if docker inspect "$c" >/dev/null 2>&1; then
            log "Restarting container $c..."
            docker restart "$c" >/dev/null
        else
            log "Container $c not present, skipping restart."
        fi
    done

    log "Waiting for oai_mme, pipelined, enodebd to become healthy..."
    for c in oai_mme pipelined enodebd; do
        if ! docker inspect "$c" >/dev/null 2>&1; then
            continue
        fi
        local ok=0 i h
        for i in $(seq 1 120); do
            h=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null || echo unknown)
            if [ "$h" = "healthy" ] || [ "$h" = "running" ]; then
                ok=1
                break
            fi
            sleep 1
        done
        if [ "$ok" -ne 1 ]; then
            echo "[setup_virtual_nics] Last logs of $c:" >&2
            docker logs --tail 60 "$c" >&2 || true
            die "Container $c did not become healthy within 120s"
        fi
        log "$c is $h."
    done
}

write_state() {
    local mode="$1" ntype="$2" vif="$3" cidr="$4" orig_phys="$5" phys_down="$6" orig_ipv6="${7:-}"
    mkdir -p "$STATE_DIR"
    cat > "$STATE_FILE" <<EOF
MODE=$mode
NIC_TYPE=$ntype
VIFACE=$vif
IP_CIDR=$cidr
ORIG_PHYS=$orig_phys
ORIG_PHYS_LINK_DOWN=$phys_down
NAT_IFACE=$NAT_IFACE
ORIG_IPV6_GLOBAL=$orig_ipv6
EOF
    chmod 600 "$STATE_FILE"
}

# ---------------- ensure-links-only (systemd boot path) ----------------
if [ "$MODE" = "ensure-links" ]; then
    if [ ! -f "$STATE_FILE" ]; then
        exit 0
    fi
    # shellcheck disable=SC1090
    source "$STATE_FILE"
    if [ "${MODE:-}" = "virtual" ]; then
        ensure_virtual_link "$NIC_TYPE" "$VIFACE" "$IP_CIDR" "${ORIG_PHYS:-}" 0
        log "Boot ensure-links done: $VIFACE ($NIC_TYPE) has $IP_CIDR"
    fi
    exit 0
fi

# ---------------- install boot unit only or with apply ----------------
if [ "$INSTALL_BOOT_UNIT" -eq 1 ] && [ "$MODE" = "status" ]; then
    install_boot_unit
    exit 0
fi

# ---------------- status only ----------------
if [ "$MODE" = "status" ] && [ "$DO_APPLY" -eq 0 ]; then
    print_status
    exit 0
fi

# ---------------- restore to physical secondary NIC ----------------
if [ "$MODE" = "physical" ]; then
    [ "$(id -u)" -eq 0 ] || die "Must run as root"
    # Load saved virtual-mode state first, then let explicit CLI flags override
    if [ -f "$STATE_FILE" ]; then
        [ "$USER_SET_IFACE" -eq 1 ] || VIFACE=$(sed -n 's/^VIFACE=//p' "$STATE_FILE" | head -1)
        if [ "$USER_SET_PHYS" -eq 0 ]; then
            SAVED_PHYS=$(sed -n 's/^ORIG_PHYS=//p' "$STATE_FILE" | head -1)
            [ -n "$SAVED_PHYS" ] && PHYS_IFACE="$SAVED_PHYS"
        fi
        if [ "$USER_SET_CIDR" -eq 0 ]; then
            SAVED_CIDR=$(sed -n 's/^IP_CIDR=//p' "$STATE_FILE" | head -1)
            [ -n "$SAVED_CIDR" ] && IP_CIDR="$SAVED_CIDR"
        fi
    fi
    CIDR=$(detect_ip_cidr)
    TARGET_PHYS=$(detect_orig_phys)
    [ -n "$TARGET_PHYS" ] && [ "$TARGET_PHYS" != "$VIFACE" ] || die "Could not determine physical secondary interface name"
    [ "$TARGET_PHYS" != "$NAT_IFACE" ] || die "Physical secondary interface resolved to NAT_IFACE ($NAT_IFACE); pass --physical-iface explicitly"

    log "Restoring physical secondary NIC: $TARGET_PHYS ($CIDR), removing virtual NIC role from $VIFACE"

    # 1. Remove IP from virtual interface first, then bring physical NIC up with IP + original IPv6 globals
    if ip link show "$VIFACE" >/dev/null 2>&1; then
        ip addr del "$CIDR" dev "$VIFACE" 2>/dev/null || true
    fi
    ip link show "$TARGET_PHYS" >/dev/null 2>&1 || die "Physical interface $TARGET_PHYS does not exist on this host"
    ip link set "$TARGET_PHYS" up
    ip addr replace "$CIDR" dev "$TARGET_PHYS"
    SAVED_V6=""
    if [ -f "$STATE_FILE" ]; then
        SAVED_V6=$(sed -n 's/^ORIG_IPV6_GLOBAL=//p' "$STATE_FILE" | head -1)
    fi
    for c6 in $SAVED_V6; do
        ip -6 addr replace "$c6" dev "$TARGET_PHYS" nodad 2>/dev/null || true
    done
    ensure_ipv6_on_iface "$TARGET_PHYS"

    # 2. Restore yml interface names (use original backup value if present, else TARGET_PHYS)
    restore_iface="$TARGET_PHYS"
    if [ -f "$BACKUP_DIR/mme.yml.orig" ]; then
        b_s11=$(read_yaml_key "$BACKUP_DIR/mme.yml.orig" s11_iface_name)
        if [ -n "$b_s11" ] && [ "$b_s11" != "magma_s1" ]; then
            restore_iface="$b_s11"
        fi
    fi
    update_ymls "$restore_iface" "${CIDR%/*}" "$CIDR"

    # 3. Remove virtual NIC pair and state BEFORE restarting containers so host & state are cleanly physical
    #    even if a subsequent container health check fails.
    if ip link show "$VIFACE" >/dev/null 2>&1; then
        ip link del "$VIFACE" 2>/dev/null || true
        log "Deleted virtual NIC $VIFACE"
    fi
    rm -f "$STATE_FILE"
    disable_boot_unit_if_present

    # 4. Regenerate config and restart services (ensures restore_iface has IPv6 for pipelined)
    ensure_ipv6_on_iface "$restore_iface"
    regenerate_oai_and_restart "$restore_iface" "${CIDR%/*}"

    log "Restored physical mode. Secondary interface is now $restore_iface with $CIDR."
    ip -br addr show "$TARGET_PHYS" || true
    exit 0
fi

# ---------------- virtual or auto mode ----------------
if [ "$MODE" != "virtual" ] && [ "$MODE" != "auto" ]; then
    die "Invalid --mode '$MODE' (expected auto|virtual|physical)"
fi
[ "$(id -u)" -eq 0 ] || die "Must run as root for --apply"

TARGET_CIDR=$(detect_ip_cidr)
TARGET_IP="${TARGET_CIDR%/*}"

if [ "$MODE" = "auto" ]; then
    # Auto mode with --apply: if currently in virtual mode and physical NIC absent, keep virtual; else pick real physical NIC
    SECOND_PHYS=$(find_second_physical_nic)
    # Check if candidate is currently DOWN and has no IP -> still considered physically present; auto keeps physical if link device exists
    if [ -n "$SECOND_PHYS" ] && [ -e "/sys/class/net/$SECOND_PHYS/device" ]; then
        log "auto mode: detected second physical NIC '$SECOND_PHYS'. Using physical NIC (use --mode virtual to force virtual)."
        PHYS_IFACE="$SECOND_PHYS"
        MODE="physical"
        exec bash "$0" --mode physical --physical-iface "$SECOND_PHYS" --ip-cidr "$TARGET_CIDR" --apply
    else
        log "auto mode: no second physical NIC found (only primary '$NAT_IFACE'); switching to virtual NIC mode."
        MODE="virtual"
    fi
fi

# MODE == virtual
ORIG_PHYS_FOR_STATE=$(detect_orig_phys)
# Preserve any global IPv6 CIDRs on the physical secondary NIC so --restore can put them back
ORIG_IPV6_FOR_STATE=""
if ip link show "$ORIG_PHYS_FOR_STATE" >/dev/null 2>&1; then
    ORIG_IPV6_FOR_STATE=$(ip -6 -o addr show dev "$ORIG_PHYS_FOR_STATE" scope global | awk '{print $4}' | tr '\n' ' ' | sed 's/[[:space:]]*$//')
fi
log "Applying virtual NIC mode: type=$NIC_TYPE iface=$VIFACE cidr=$TARGET_CIDR disable_phys_link=$DISABLE_PHYS_LINK"
ensure_virtual_link "$NIC_TYPE" "$VIFACE" "$TARGET_CIDR" "$ORIG_PHYS_FOR_STATE" "$DISABLE_PHYS_LINK"

update_ymls "$VIFACE" "$TARGET_IP" "$TARGET_CIDR"
if [ "$DO_APPLY" -eq 1 ]; then
    regenerate_oai_and_restart "$VIFACE" "$TARGET_IP"
    write_state "virtual" "$NIC_TYPE" "$VIFACE" "$TARGET_CIDR" "$ORIG_PHYS_FOR_STATE" "$DISABLE_PHYS_LINK" "$ORIG_IPV6_FOR_STATE"
    if [ "$INSTALL_BOOT_UNIT" -eq 1 ]; then
        install_boot_unit
    fi
    log "Virtual NIC mode active."
    echo "=== Resulting interfaces ==="
    ip -br addr show "$VIFACE"
    if ip link show "$(detect_orig_phys)" >/dev/null 2>&1; then
        ip -br addr show "$(detect_orig_phys)"
    fi
    echo "To revert back to physical secondary NIC: bash $0 --restore"
fi
