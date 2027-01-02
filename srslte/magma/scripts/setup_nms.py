#!/usr/bin/env python3
"""Provision Magma NMS resources via NMS's own session API proxy (same calls as NMS UI)."""
import base64
import json
import re
import sys
import requests

requests.packages.urllib3.disable_warnings()

BASE = "https://magma-test.localhost"
API = BASE + "/nms/apicontroller/magma/v1"
NET = "lte-net"
GW = "agw-docker-1"
SERIAL = "1202000091183FP0045"
ENB_ID = 411  # 0x19B in srsENB enb_id
TAC = 1
ENB_IP = "172.21.0.110"
IMSI = "001010123456780"
KI_HEX = "00112233445566778899aabbccddeeff"
OPC_HEX = "63bfa50ee6523365ff14c1f45f88737d"
APN = "internet"


def get_csrf(html):
    m = re.search(r"var CONFIG = (\{.*?\});", html, re.S)
    if not m:
        raise RuntimeError("Could not find var CONFIG in page")
    return json.loads(m.group(1))["appData"]["csrfToken"]


def main():
    s = requests.Session()
    s.trust_env = False
    s.verify = False
    r = s.get(BASE + "/user/login", timeout=15)
    r.raise_for_status()
    csrf_login = get_csrf(r.text)
    r = s.post(
        BASE + "/user/login",
        data={"email": "admin@magma.test", "password": "password1234", "_csrf": csrf_login},
        allow_redirects=False,
        timeout=15,
    )
    print("Login status:", r.status_code, r.headers.get("location"))
    if r.status_code not in (302, 303):
        sys.exit(1)
    r = s.get(BASE + "/nms", timeout=15)
    r.raise_for_status()
    csrf = get_csrf(r.text)
    s.headers.update({"x-csrf-token": csrf, "Content-Type": "application/json"})

    def call(method, path, body=None):
        r = s.request(method, API + path, data=json.dumps(body) if body is not None else None, timeout=30)
        print(f"{method} {path} -> {r.status_code} {r.text[:500]}")
        return r

    # 1. APN configuration (official deploy_config_apn)
    apn_body = {
        "apn_name": APN,
        "apn_configuration": {
            "ambr": {"max_bandwidth_dl": 100000000, "max_bandwidth_ul": 100000000},
            "qos_profile": {
                "class_id": 9,
                "priority_level": 15,
                "preemption_capability": False,
                "preemption_vulnerability": False,
            },
        },
    }
    r = call("POST", f"/lte/{NET}/apns", apn_body)
    if r.status_code in (409, 400) and "exist" in r.text.lower():
        call("PUT", f"/lte/{NET}/apns/{APN}", apn_body)

    # 2. External eNodeB (eNodeB Managed Externally) per deploy_config_enodebd Manual configuration
    enb_body = {
        "name": "srslte-enb-1",
        "serial": SERIAL,
        "description": "External srsRAN eNodeB (ZMQ) on local host",
        "config": {
            "cell_id": ENB_ID,
            "device_class": "Baicells Nova-233 G2 OD FDD",
            "transmit_enabled": False,
        },
        "enodeb_config": {
            "config_type": "UNMANAGED",
            "unmanaged_config": {"cell_id": ENB_ID, "tac": TAC, "ip_address": ENB_IP},
        },
    }
    call("POST", f"/lte/{NET}/enodebs", enb_body)
    # Ensure saved even if already existed
    call("PUT", f"/lte/{NET}/enodebs/{SERIAL}", enb_body)

    # 3. Gateway RAN registration + disable eNodeB DHCP per official manual eNodeB guide
    call("PUT", f"/lte/{NET}/gateways/{GW}/cellular/ran", {"pci": 260, "transmit_enabled": True})
    call("PUT", f"/lte/{NET}/gateways/{GW}/connected_enodeb_serials", [SERIAL])
    call("PUT", f"/lte/{NET}/gateways/{GW}/cellular/dns", {
        "dhcp_server_enabled": False, "enable_caching": False, "local_ttl": 0,
    })

    # 4. Subscriber profile with APN and MILENAGE credentials
    sub_body = [{
        "id": "IMSI" + IMSI,
        "name": "srsue-zmq-1",
        "active_apns": [APN],
        "lte": {
            "auth_algo": "MILENAGE",
            "auth_key": base64.b64encode(bytes.fromhex(KI_HEX)).decode(),
            "auth_opc": base64.b64encode(bytes.fromhex(OPC_HEX)).decode(),
            "state": "ACTIVE",
            "sub_profile": "default",
        },
    }]
    call("POST", f"/lte/{NET}/subscribers", sub_body)
    sub_id = "IMSI" + IMSI
    call("PUT", f"/lte/{NET}/subscribers/{sub_id}", sub_body[0])

    # Read back summary
    print("\n=== Verification GETs ===")
    call("GET", f"/lte/{NET}/apns")
    call("GET", f"/lte/{NET}/enodebs")
    call("GET", f"/lte/{NET}/enodebs/{SERIAL}/state")
    call("GET", f"/lte/{NET}/gateways/{GW}")
    call("GET", f"/lte/{NET}/subscribers/{sub_id}")


if __name__ == "__main__":
    main()
