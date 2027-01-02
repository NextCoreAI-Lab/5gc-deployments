# OAI LTE (4G EPC) — lte-v1.2.0

OAI 4G EPC per [openair-epc-fed](https://github.com/OPENAIRINTERFACE/openair-epc-fed)
(`docker-compose/magma-mme-demo` layout), adapted for this repo.

**Version note**: there is no "lte-v2.2.2" — the OAI 4G EPC line ends at **v1.2.0**
(v2.2.x images belong to the CN5G 5G line). The legacy `oai-mme` was obsoleted on
2022-02-25 and has no pullable tags; the only supported MME is **magma-mme**.

## Files

| File | Role |
|---|---|
| `docker-compose.yaml` | Full EPC stack: cassandra + db_init + oai_hss + redis + magma_mme + oai_spgwc + oai_spgwu |
| `oai_db.cql` | Cassandra schema for the HSS (vendored from openair-hss `src/hss_rel14/db/`) |
| `mme.conf` | magma-mme (oai_mme) config; S1-MME/S11 = `172.26.0.149/24`, SGW S11 = `172.26.0.132` |
| `mme_fd.sprint.conf` | freeDiameter template; `mme-cfg.sh` seds `@VARS@` -> `mme_fd.conf` |
| `mme-cfg.sh` | MME entrypoint: render fd conf, fix redis bind, gen S6a cert, start sctpd + oai_mme |
| `redis_extern.conf` | redis config for magma-mme (bind `172.26.0.148:6380`) |

## Images (verified pullable)

| Image | Tag |
|---|---|
| `oaisoftwarealliance/magma-mme` | `latest` (only tag; `v1.2.0` does not exist) |
| `oaisoftwarealliance/oai-hss` | `v1.2.0` |
| `oaisoftwarealliance/oai-spgwc` | `v1.2.0` |
| `oaisoftwarealliance/oai-spgwu-tiny` | `v1.2.0` |
| `redis` | `6.0.5` |
| `cassandra` | `2.1` |

## Provisioned subscribers (auto, on oai_hss start)

| Item | Value |
|---|---|
| IMSI | `222010100001120` … `222010100001149` (FIRST_IMSI + NB_USERS=30) |
| K | `fec86ba6eb707ed08905757b1bb44b8f` (LTE_K) |
| OPc | `c42449363bbad02b66d16bc975d77cc1` |
| APN | `oai.ipv4` / `oai2.ipv4` |
| PLMN / TAC | 222 / 01 / TAC 1 (must match the eNB) |

⚠ The OPc is **derived** from `OP_KEY` + `LTE_K` (MILENAGE): OP_KEY also lands in the
rendered `hss_rel14.json` as `optkey` and the HSS uses it for vector generation, so the
DB value is neither the raw OP (`1006020f...`) nor the provisioning tool's built-in
default (`8e27b6af...`). Always trust the cqlsh query below over any documentation.

UE IP pool `12.1.1.2 - 12.1.1.254`; NAT (MASQUERADE) runs inside the spgwu container
(`NETWORK_UE_NAT_OPTION: yes`) — no host iptables change needed.

## Network plan

| Network | Subnet | Members |
|---|---|---|
| `oai-lte-public-net` | 172.26.0.0/24 | hss .130, spgwc .132, spgwu .133, redis .148, mme .149, eNB .150*, UE .151* |
| `oai-lte-private-net` | 172.26.1.0/24 | cassandra .10, hss .11, db_init .12 |

\* used by the terminal chain `../../srslte/oai/`.

## Bring-up

```bash
cd oai/lte-v1.2.0
docker compose up -d cassandra db_init        # 1. DB schema
docker logs -f oai-lte-db-init                #    wait for: OK
docker compose up -d                          # 2. everything else
docker compose ps                             # 3. all healthy
```

Sanity check the provisioned row (OPc must be `c4244936...`):

```bash
docker exec oai-lte-cassandra cqlsh 172.26.1.10 -k vhss \
  -e "select imsi, opc, mmehost from users_imsi limit 2;"
```

Terminal chain: `../../srslte/oai/docker-compose-oai-4g.yaml` (srsRAN ZMQ eNB + srsUE).

mme (oai_mme) logs go to syslog inside the container, not stdout:
`docker exec oai-lte-mme tail -f /var/log/mme.log`

Teardown: `docker compose down`.
