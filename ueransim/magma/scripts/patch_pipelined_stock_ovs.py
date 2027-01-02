#!/usr/bin/env python3
"""Patch Magma pipelined Classifier to omit the proprietary 'qfi' OXM field on stock OVS.

Background:
Magma's 'pipelined' installs 5G tunnel flows on table 0 (Classifier) with a custom
OXM field 'qfi' (NXM class 0x0001, field 126) that only exists in Magma's patched OVS.
Stock Ubuntu OVS (e.g. 2.17.12) rejects any FlowMod containing 'qfi' with:
  - OFPET_BAD_MATCH / OFPBMC_BAD_FIELD (uplink match 'qfi=...')
  - OFPET_BAD_ACTION / OFPBAC_BAD_SET_LEN (downlink set_field qfi=...)
causing ALL 5G uplink/downlink tunnel flows in table 0 to be dropped while ARP
flows (installed afterwards without qfi) still succeed.

This script also fixes 5G uplink flow matching on stock OVS with ovs_multi_tunnel:
for 5G, sessiond sends uplink PDRs with far_action.gnb_ip_addr empty, so gtp_handler
falls back to self.config.gtp_port (32768) for in_port. However decapsulated N3 G-PDU
packets enter table 0 on the per-gNB gtpu port (e.g. g_247f50a, ofport 4), never on
32768, so the uplink flow never matches. We drop in_port from the 5G uplink match
(leaving only tunnel_id=i_teid, which is the UPF-local TEID and globally unique per
session). add and delete matches are kept symmetric; S8 and 4G flows are untouched.
"""
import argparse
import subprocess
import sys
import tempfile
import os

CONTAINER = os.environ.get("PIPELINED_CONTAINER", "pipelined")
REL_PATH = "/usr/local/lib/python3.8/dist-packages/magma/pipelined/app/classifier.py"

UP_ORIG = (
    "        if ng_flag and session_qfi:\n"
    "            match = MagmaMatch(tunnel_id=i_teid, qfi=session_qfi, in_port=gtp_portno)\n"
)
UP_NEW = (
    "        if False:  # stock OVS lacks Magma qfi OXM field\n"
    "            match = MagmaMatch(tunnel_id=i_teid, qfi=session_qfi, in_port=gtp_portno)\n"
)
DL_ORIG = (
    "            if session_qfi:\n"
    "                actions.append(parser.OFPActionSetField(qfi=session_qfi))\n"
)
DL_NEW = (
    "            if False:  # stock OVS lacks Magma qfi OXM field\n"
    "                actions.append(parser.OFPActionSetField(qfi=session_qfi))\n"
)
UP_PORT_ORIG = "        else:\n            match = MagmaMatch(tunnel_id=i_teid, in_port=gtp_portno)\n"
UP_PORT_NEW = "        else:\n            match = MagmaMatch(tunnel_id=i_teid)  # stock OVS: match N3 gtpu port by TEID only\n"

# (original, patched, expected occurrences)
RULES = [
    (UP_ORIG, UP_NEW, 2),
    (DL_ORIG, DL_NEW, 1),
    (UP_PORT_ORIG, UP_PORT_NEW, 2),
]


def run(cmd, check=True, input_data=None):
    return subprocess.run(cmd, check=check, input=input_data, capture_output=True, text=True)


def apply_rules(cur, revert=False):
    changed = False
    new = cur
    for orig, patched, expected in RULES:
        src, dst = (patched, orig) if revert else (orig, patched)
        n_src = new.count(src)
        n_dst = new.count(dst)
        if n_src == expected:
            new = new.replace(src, dst)
            changed = True
        elif n_src == 0 and n_dst == expected:
            continue
        else:
            raise RuntimeError(
                f"Pattern count mismatch: found src={n_src}, dst={n_dst}, expected {expected}; refusing to modify"
            )
    return new, changed


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--revert", action="store_true", help="Restore upstream classifier.py")
    ap.add_argument("--restart", action="store_true", help="Restart pipelined container if a change was applied")
    args = ap.parse_args()

    cur = run(["docker", "exec", CONTAINER, "cat", REL_PATH]).stdout
    try:
        new, changed = apply_rules(cur, revert=args.revert)
    except RuntimeError as e:
        print(str(e), file=sys.stderr)
        return 1

    if not changed:
        print("classifier.py already in desired state (idempotent no-op).")
        return 0

    with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False) as tf:
        tf.write(new)
        tmp_path = tf.name
    try:
        remote_tmp = REL_PATH + ".patchtmp"
        run(["docker", "cp", tmp_path, f"{CONTAINER}:{remote_tmp}"])
        # Syntax check before replacing, then remove stale bytecode cache
        run(["docker", "exec", CONTAINER, "python3", "-m", "py_compile", remote_tmp])
        run(["docker", "exec", CONTAINER, "mv", remote_tmp, REL_PATH])
        run([
            "docker", "exec", CONTAINER, "sh", "-c",
            "rm -f /usr/local/lib/python3.8/dist-packages/magma/pipelined/app/__pycache__/classifier.*.pyc",
        ])
        print(f"Patched {CONTAINER}:{REL_PATH} ({'reverted to upstream' if args.revert else 'qfi OXM + 5G uplink in_port fixed'}).")
        if args.restart:
            run(["docker", "restart", CONTAINER])
            print(f"Restarted {CONTAINER}.")
    finally:
        os.unlink(tmp_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
