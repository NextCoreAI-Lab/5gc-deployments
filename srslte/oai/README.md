# srsRAN 4G chain for OAI LTE (oai-lte)

ZMQ-based srsENB + srsUE terminal chain targeting the OAI LTE core in
`../../oai/lte-v1.2.0/` (see its README.md for the core bring-up order).

| File | Role |
|---|---|
| `docker-compose-oai-4g.yaml` | srsenb_zmq (172.26.0.150) + srsue_zmq (172.26.0.151) on `oai-lte-public-net` |
| `config/` | srsRAN configs + `srslte_init.sh` renderer (copied from `../srsepc/config/`, shared design) |

Chain vs `../srsepc/`: PLMN 222/01, MME `172.26.0.149`, APN `oai.ipv4`
(patched in `config/ue_zmq.conf`), and HSS-provisioned credentials below.

## UE credentials (must match the oai_hss provisioning)

| Item | Value |
|---|---|
| IMSI | `222010100001120` |
| K | `fec86ba6eb707ed08905757b1bb44b8f` |
| OPc | `c42449363bbad02b66d16bc975d77cc1` (HSS-derived from OP_KEY + LTE_K; verified in `vhss.users_imsi`) |
| APN | `oai.ipv4` |

## Run

```bash
cd ../../oai/lte-v1.2.0 && docker compose up -d   # core up first
docker rm -f srsenb_zmq srsue_zmq                 # if another srsRAN chain is running
docker compose -f docker-compose-oai-4g.yaml up -d
docker logs -f srsue_zmq                          # wait: "Network attach successful. IP: 12.1.1.x"
```

Acceptance criteria + data-path proof live in the header of
`docker-compose-oai-4g.yaml`.

Teardown:

```bash
docker compose -f docker-compose-oai-4g.yaml down
cd ../../oai/lte-v1.2.0 && docker compose down
```
