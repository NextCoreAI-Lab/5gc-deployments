# Orc8r Official Upstream File Archive (Reference Only; Do Not Execute on This Live Host)

Source: `/root/5gc/magma` repository at git `HEAD = 1dd4cda2f42baff97de79905a4576b40412c7c19` (Magma v1.9.0). Every archived file listed in the table below is byte-for-byte unmodified (sha256 identical to `git show HEAD:`).

> Note: **This `README.md` itself is a self-written index and safety note for this deployment directory, not a verbatim upstream file.**

- The files in this directory are **never called by `../deploy_orc8r.sh` or any other production script**.
- Per the "no override files" requirement, upstream `docker-compose.override.yml` is **not stored in the deployment directory**. To view it, run `git -C /root/5gc/magma show HEAD:orc8r/cloud/docker/docker-compose.override.yml`. Its `test` / `postgres_test` definitions have already been inlined into the production `../docker-compose.yml`.

| File in this directory | Original upstream path (git HEAD `1dd4cda2`) | sha256 (first 16 hex chars) | Description |
|---|---|---|---|
| `run.py` | `orc8r/cloud/docker/run.py` | `2ca1612ba7cc28a2` | Official compose launcher wrapper (DANGEROUS: do not run directly on live deployment, see below) |
| `build.py` | `orc8r/cloud/docker/build.py` | `2ac3f54ad4eb7a39` | Official image build-from-source script (this deployment uses prebuilt 1.9.0 images and does not build from source) |
| `Makefile` | `orc8r/cloud/docker/Makefile` | `f0518add52964708` | Official make entry (`build` / `run` / `dev` targets all call `build.py` / `run.py` or `down`) |
| `docker-compose.yml` | `orc8r/cloud/docker/docker-compose.yml` | `46979bc42d0fcab6` | Official bare base compose (running it alone fails because `nginx` has no image/build; kept as the `diff -u` baseline for `../docker-compose.yml`) |
| `docker-compose.metrics.yml` | `orc8r/cloud/docker/docker-compose.metrics.yml` | `191f698db81a86c4` | Official metrics compose file verbatim (its 6 services are inlined verbatim into `../docker-compose.yml`) |

Additionally: `../fluentd/Dockerfile.official` is the verbatim official `orc8r/cloud/docker/fluentd/Dockerfile` (sha256 prefix `4878a52c0bbb16e3...`), kept for comparison on online hosts. Production builds use the offline `../fluentd/Dockerfile` (with exactly the same plugin versions as upstream).

## Why Production Uses `../deploy_orc8r.sh` Instead of Running Upstream `run.py` Directly
1. `run.py` reads and writes relative-path `.env` in the current directory and rewrites/appends `COMPOSE_FILE=docker-compose.yml:...:docker-compose.override.yml` (with a `# DO NOT COMMIT THIS CHANGE` line).
2. `run.py` finally executes `docker compose --compatibility up -d` (no `--no-deps`, no service allowlist): if an official `docker-compose.override.yml` is present in the directory, it triggers a full source build under `/tmp/magma_orc8r_build`; even a plain `up -d` on the current complete file without overrides will start non-default services such as `prometheus-configurer` / `alertmanager-configurer` (overwriting live `metrics-configs` files) and `user-grafana`, and may recreate running containers.
3. The `Makefile` `dev` target directly runs `docker compose down` (a hard red line on this host: never run `down` on the `orc8r` project).
4. `../deploy_orc8r.sh` only does the following: reports status read-only by default; with `--up`, runs `docker start` on existing stopped containers and `up -d --no-deps` only on containers that were never created. It never runs `down`, never passes `--remove-orphans`, and by default never starts `configurer` / `test` / `user-grafana`.
   - Note on `/etc/hosts`: when invoked as root (`sudo`), `deploy_orc8r.sh` also idempotently ensures `controller.magma.test`, `bootstrapper-controller.magma.test`, and `fluentd.magma.test` exist in the **host's** `/etc/hosts` pointing to `127.0.0.1` (in both read-only and `--up` modes). See Section 2.1 of `../../README.md` for full `/etc/hosts` details.
