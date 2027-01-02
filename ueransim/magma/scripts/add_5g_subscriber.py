#!/usr/bin/env python3
"""Add or update a 5G (or dual-mode) subscriber via the NMS/Orchestrator REST API.

Reuses the official Magma v1 REST API proxied by NMS (magmalte apicontroller -> controller obsidian):
  - POST /magma/v1/lte/{network_id}/subscribers                 body: [mutable_subscriber] -> 201
  - PUT  /magma/v1/lte/{network_id}/subscribers/{subscriber_id} body:  mutable_subscriber -> 204
  - GET  /magma/v1/lte/{network_id}/subscribers/{subscriber_id}                           -> 200

Key points for 5G SA (Magma v1.9.0):
  - id must match regex ^(IMSI\\d{10,15})$ e.g. "IMSI001010123456781".
  - lte.auth_key and lte.auth_opc are base64-encoded raw 16-byte keys (OPc, NOT OP, when UE opType='OPC').
  - lte.auth_algo = "MILENAGE", lte.state = "ACTIVE", lte.sub_profile = "default".
  - active_apns lists allowed APN/DNN names (here ["internet"], matching UE sessions[].apn).
  - forbidden_network_types enum: "EPC" (4G EPC) and "5GC" (5G core):
      ["EPC"] -> forbid 4G EPC, allow 5G SA only (recommended for a dedicated 5G test UE);
      []      -> allow both 4G EPC and 5G SA (dual-mode);
      ["5GC"] -> forbid 5G core, allow 4G LTE only.
  - AMF value (default 0x8000 -> base64 "gAA=") is a network-level EPC parameter (`lte_auth_amf`),
    already set in network EPC config; UE `amf: '8000'` in ue.yaml must match it.
  - SUCI null scheme is selected on the UE side (ue.yaml `protectionScheme: 0`), which Magma v1.9 supports.

Examples:
  python3 add_5g_subscriber.py                       # upsert default 5G UE subscriber
  python3 add_5g_subscriber.py --dry-run             # print payload only
  python3 add_5g_subscriber.py --imsi 001010123456782 --forbidden none --name ue-dual
"""
import argparse
import base64
import json
import re
import sys

import requests
import urllib3

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)


def extract_csrf(html):
    m = re.search(r"var CONFIG = (\{.*?\});", html, re.S)
    if not m:
        raise RuntimeError("Could not find `var CONFIG = {...};` in NMS HTML (login/session failed?)")
    return json.loads(m.group(1))["appData"]["csrfToken"]


def nms_login(base, email, password):
    s = requests.Session()
    # Never use host proxy env (e.g. SOCKS ALL_PROXY), connect directly like a browser on localhost.
    s.trust_env = False
    s.verify = False
    r = s.get(base + "/user/login", timeout=20)
    r.raise_for_status()
    csrf_login = extract_csrf(r.text)
    r = s.post(
        base + "/user/login",
        data={"email": email, "password": password, "_csrf": csrf_login},
        allow_redirects=False,
        timeout=20,
    )
    if r.status_code not in (301, 302, 303):
        raise RuntimeError(f"NMS login failed with HTTP {r.status_code}: {r.text[:200]}")
    r = s.get(base + "/nms", timeout=30)
    r.raise_for_status()
    s.headers.update({"x-csrf-token": extract_csrf(r.text), "Content-Type": "application/json"})
    return s


def b64_hex(h):
    return base64.b64encode(bytes.fromhex(h)).decode("ascii")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", default="https://magma-test.localhost", help="NMS base URL (nginx :443)")
    ap.add_argument("--email", default="admin@magma.test")
    ap.add_argument("--password", default="password1234")
    ap.add_argument("--network-id", default="lte-net")
    ap.add_argument("--imsi", default="001010123456781")
    ap.add_argument("--key", default="00112233445566778899aabbccddeeff", help="Ki hex (32 hex chars)")
    ap.add_argument("--opc", default="63bfa50ee6523365ff14c1f45f88737d", help="OPc hex (32 hex chars)")
    ap.add_argument("--dnn", default="internet", help="DNN / APN name (also UE sessions[].apn)")
    ap.add_argument("--extra-apn", action="append", default=[], help="Additional allowed APN/DNN (repeatable)")
    ap.add_argument("--forbidden", default="EPC", choices=["EPC", "5GC", "none"],
                    help="EPC=5G-only, 5GC=4G-only, none=4G+5G both allowed")
    ap.add_argument("--name", default="ueransim-ue-5g-1")
    ap.add_argument("--sub-profile", default="default")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    sub_id = "IMSI" + args.imsi
    if not re.match(r"^IMSI\d{10,15}$", sub_id):
        raise SystemExit(f"Invalid subscriber id {sub_id}; expected ^(IMSI\\d{{10,15}})$")
    if len(args.key) != 32 or len(args.opc) != 32:
        raise SystemExit("Ki and OPc must each be 32 hex characters (16 bytes).")

    forbidden = [] if args.forbidden == "none" else [args.forbidden]
    apns = [args.dnn] + [a for a in args.extra_apn if a != args.dnn]

    payload = {
        "id": sub_id,
        "name": args.name,
        "active_apns": apns,
        "forbidden_network_types": forbidden,
        "lte": {
            "auth_algo": "MILENAGE",
            "auth_key": b64_hex(args.key),
            "auth_opc": b64_hex(args.opc),
            "state": "ACTIVE",
            "sub_profile": args.sub_profile,
        },
    }

    print("Subscriber payload (mutable_subscriber):")
    print(json.dumps(payload, indent=2))
    if args.dry_run:
        return 0

    api = f"{args.base.rstrip('/')}/nms/apicontroller/magma/v1"
    s = nms_login(args.base.rstrip("/"), args.email, args.password)

    url_one = f"{api}/lte/{args.network_id}/subscribers/{sub_id}"
    r = s.get(url_one, timeout=30)
    if r.status_code == 200:
        r = s.put(url_one, data=json.dumps(payload), timeout=30)
        if r.status_code != 204:
            raise SystemExit(f"PUT update failed: HTTP {r.status_code} {r.text}")
        print(f"Updated existing subscriber {sub_id} (HTTP 204).")
    else:
        r = s.post(
            f"{api}/lte/{args.network_id}/subscribers",
            data=json.dumps([payload]),
            timeout=30,
        )
        if r.status_code != 201:
            raise SystemExit(f"POST create failed: HTTP {r.status_code} {r.text}")
        print(f"Created subscriber {sub_id} (HTTP 201).")

    r = s.get(url_one, timeout=30)
    r.raise_for_status()
    got = r.json()
    print(f"Verified via API GET: id={got.get('id')} active_apns={got.get('active_apns')} "
          f"forbidden_network_types={got.get('forbidden_network_types')} state={got.get('lte', {}).get('state')}")
    print("NOTE: AGW subscriberdb syncs from Orchestrator periodically (check subscriberdb syncInterval in "
          "gateway.mconfig, here ~352s). After AGW sync, verify locally with:")
    print(f"  docker exec subscriberdb python3 /usr/local/bin/subscriber_cli.py get {sub_id}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
