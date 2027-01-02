# NMS Official Upstream File Archive (Reference Only, Not Used at Runtime)

Source: `/root/5gc/magma` repository at git `HEAD = 1dd4cda2f42baff97de79905a4576b40412c7c19` (Magma v1.9.0). Every archived file listed in the table below is byte-for-byte unmodified (sha256 identical to `git show HEAD:`).

> Note: **This `README.md` itself is a self-written index and safety note for this deployment directory, not a verbatim upstream file.**

- The archived files in this directory are **not referenced by any deployment script**. The production compose file is `../docker-compose.yml` in the parent directory (a minimal-change single file based on official `nms/docker-compose.yml`, with no override).
- Verbatim upstream `nms/scripts/dev_setup.sh` was placed directly in its official filename at `../dev_setup.sh` (also sha256-verified against git HEAD; see below).

| File in this directory | Original upstream path (git HEAD `1dd4cda2`) | sha256 (first 16 hex chars) | Description |
|---|---|---|---|
| `Makefile` | `nms/Makefile` | `249afe1091b876e3` | Official build entry (the `build` target hardcodes context to the current directory `.`, so it is meant to run under the source `nms/` directory; this archived copy is not executed in the deployment directory) |
| `docker-compose.yml` | `nms/docker-compose.yml` | `14fbf106ec04ee38` | Official compose file verbatim; every difference against `../docker-compose.yml` can be inspected directly with `diff -u` |

## Official Script Placed Directly at the Production Location
- `../dev_setup.sh`: byte-for-byte from official `nms/scripts/dev_setup.sh` (`chmod 0755`, sha256 prefix `7d636cf57de7c6f9`, not a single byte changed).
  - Purpose: first-time NMS initialization — runs `yarn migrate`, sets the `admin@magma.test` password to `password1234`, creates organization `magma-test`, and writes `host.docker.internal` into the **container's** `/etc/hosts` (via `docker compose exec`, not the host's `/etc/hosts`).
  - How it works on this host: running `docker compose exec ...` from the parent directory `nms/` already hits the running `magmalte` container because `COMPOSE_PROJECT_NAME=magmalte` is set in `.env`, so no script modification is needed.
  - Safety warning: **this host is already initialized — do NOT run it just to "test scripts"**, or it will reset the admin password to `password1234` and re-run migrations. It was only placed here verbatim and has never been executed on the live NMS.

## Source-Tree `nms/Dockerfile` and `nms/yarn.lock` (Restored to Official HEAD)

- During the first NMS image build, these two files under `/root/5gc/magma/nms/` in the source tree had been modified (they did not show up in `git status` / `git diff` at the time because `nms/` was outside sparse-checkout):
  1. `Dockerfile`: `RUN yarn run build` changed to `RUN NODE_OPTIONS=--max-old-space-size=4096 yarn run build` (increasing webpack heap size limit for static build).
  2. `yarn.lock`: `https://registry.yarnpkg.com` replaced with `https://registry.npmmirror.com` (download registry domain only; all `integrity` SHA512 hashes unchanged).
- Per the "official deployment files first" requirement, **both files have now been restored to the verbatim official HEAD originals** (sha256 / git blob hashes match `git show HEAD:` exactly). Neither is bind-mounted into any running container, so restoring them did not affect the running NMS and does not change the rendered result of `../docker-compose.yml`.
- The compatibility build files previously used for this host's restricted network/memory environment are saved at **`../compat/Dockerfile`** and **`../compat/yarn.lock`** (reference only, inactive by default; the production compose build uses official `NMS_SRC/Dockerfile`).
- If rebuilding the NMS image from scratch on this host in the future hits slow `registry.yarnpkg.com` downloads or webpack OOM in `yarn run build`, you may temporarily copy the two files from `../compat/` over `$NMS_SRC/`, then restore the official originals after the build:
  ```bash
  DEP=/root/5gc/Auto5GC/5gc-deployments/magma
  NMS_SRC=/root/5gc/magma/nms
  cp "$DEP/nms/compat/Dockerfile" "$NMS_SRC/Dockerfile"
  cp "$DEP/nms/compat/yarn.lock"  "$NMS_SRC/yarn.lock"
  # Run docker compose build magmalte under $DEP/nms (the daily --up mode never rebuilds images; manage with deploy_nms.sh afterward)
  ```
  After the build finishes, restore the official originals (no manual diff needed):
  ```bash
  git -C /root/5gc/magma show HEAD:nms/Dockerfile > "$NMS_SRC/Dockerfile"
  git -C /root/5gc/magma show HEAD:nms/yarn.lock > "$NMS_SRC/yarn.lock"
  ```
  For routine operation (no from-scratch rebuild) you never need to touch these two files: the running `magmalte` image is already built, and the source bind mounts only cover the 7 code directories.
