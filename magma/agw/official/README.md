# AGW Official Upstream Deployment File Archive (Reference Only; Do Not Execute on This Live Host)

Source: `/root/5gc/magma` repository at git `HEAD = 1dd4cda2f42baff97de79905a4576b40412c7c19` (Magma v1.9.0). Every archived file listed in the table below is byte-for-byte unmodified (sha256 identical to `git show HEAD:`).

> Note: **This `README.md` itself is a self-written index and safety-audit note for this deployment directory, not a verbatim upstream file.** All other files in this directory are verbatim upstream files from the commit above.

- Note: `/opt/magma` on the host is a legacy `v1.8.0-12-g8c65755b74` checkout, **not** the v1.9.0 upstream baseline. All official files here are taken from the v1.9.0 source tree at git HEAD.
- The files in this directory are **never invoked by the production scripts or systemd units** and are **never copied over the running copy in `/var/opt/magma/docker/`**.

| File in this directory | Original upstream path (git HEAD `1dd4cda2`) | sha256 (first 16 hex chars) | Description |
|---|---|---|---|
| `agw_install_docker.sh` | `lte/gateway/deploy/agw_install_docker.sh` | `d5112c38071d45b3` | Official bare-metal install bootstrap script (DANGEROUS: do not run directly on this host) |
| `magma_docker.yml` | `lte/gateway/deploy/magma_docker.yml` | `3bec13ce2e65b1f4` | Official Docker AGW Ansible playbook (runs the `magma_deploy` and then `agw_docker` roles) |
| `agw_upgrade.sh` | `lte/gateway/deploy/roles/agw_docker/files/agw_upgrade.sh` | `526aa2036639d6b0` | Official AGW upgrade script (DANGEROUS: do not run directly on this host) |
| `env.j2` | `lte/gateway/deploy/roles/agw_docker/templates/env.j2` | `e2174bd0f56e9ba7` | Official deployment `.env` template (`../.env` is rendered from it and matches `/var/opt/magma/docker/.env`) |
| `agw_docker_tasks_main.yml` | `lte/gateway/deploy/roles/agw_docker/tasks/main.yml` | `7cfe43db2f9a4d23` | Official `agw_docker` role task list |
| `magma_deploy_tasks_main.yml` | `lte/gateway/deploy/roles/magma_deploy/tasks/main.yml` | `1639fdd6bf2852d7` | Official `magma_deploy` role task list |

## Why the Verbatim Upstream Scripts Are Dangerous on This Host (Ubuntu 22.04 jammy Live Deployment)
- `agw_install_docker.sh`:
  - When `RERUN=1` is not set, overwrites `/etc/resolv.conf` and `systemd-resolved` configuration (hardcoded `8.8.8.8` / `208.67.222.222`) and restarts it;
  - Runs `apt purge --auto-remove unattended-upgrades`, apt kernel holds, and `apt-get upgrade -y`;
  - Runs `rm -rf /opt/magma/` and re-clones (destroys the existing directory);
  - Edits GRUB `net.ifnames=0 biosdevname=0` and runs `update-grub2`, overwrites netplan `50-cloud-init.yaml` and runs `netplan apply` (on this host `ens8` would become `eth0` after reboot and immediately break connectivity);
  - Runs `pip3 install ansible==5.0.1`, polluting the system Python.
- `magma_deploy` role (`magma_deploy_tasks_main.yml`): hardcodes the `focal-1.9.0` apt repository, pins exact focal package versions such as `libsystemd-dev=245.4-4ubuntu3.24` and `libczmq-dev=4.2.0-2`, installs focal `openvswitch-datapath-dkms` / `libopenvswitch` (unsatisfiable dependencies under jammy `libssl3`), and takes over interfaces via ifupdown `/etc/network/interfaces.d/` (this host uses netplan + stock OVS netdev).
- `agw_upgrade.sh`: when `RUNNING_TAG != IMAGE_VERSION`, runs `docker stop $(docker ps -a -q)` (**stops ALL containers on the host**, including Orchestrator, NMS, Postgres, and UE test containers), plain `docker compose --compatibility up -d` (**full AGW container recreate without `--no-deps`**, losing the `pipelined` `classifier.py` stock-OVS patch and potentially hanging on `liagentd` / `waitForHealthyPods`), and `docker system prune -af`.

## Mapping Between Production Entry Points and Official `agw_docker` Role Steps
- Production entry point `../install_agw.sh` (hardened install/init wrapper) corresponds to the deployment actions of the `agw_docker` role:
  | Official `agw_docker` task | Implementation in this directory's hardened script |
  |---|---|
  | Create `/var/opt/magma*`, `/etc/magma/templates`, docker directory | `install_agw.sh` step 2 (idempotent `mkdir -p`, does not touch existing configs) |
  | sysctl `net.ipv4.ip_forward=1` | `install_agw.sh` step 8 (plus kernel parameters required by local OVS) |
  | `touch /etc/snowflake` | `install_agw.sh` step 2 |
  | Template `env.j2` into `/var/opt/magma/docker/.env` (0400) | Uses the rendered official result `../.env` directly (byte-identical to the running copy); copies only if missing or `--sync-compose` is given (step 4) |
  | Copy `lte/gateway/configs/*` -> `/etc/magma`, `orc8r/gateway/configs/templates/*` -> `/etc/magma/templates` | `install_agw.sh` step 3 (**seeds only on a new host where `/etc/magma/magmad.yml` does not exist**; never overwrites an already-configured host) |
  | Overwrite `pipelined.yml` with `pipelined.yml_prod`, set `magmad.yml` `init_system: docker` | `install_agw.sh` step 3 (same as the official task) |
  | Copy official `docker-compose.yaml` -> `/var/opt/magma/docker/` | `install_agw.sh` step 4 copies only this directory's verbatim `../docker-compose.yaml` (only if missing or `--sync-compose`) |
  | Copy `python/scripts/*` to `/usr/local/bin` | Already present in the local v1.9.0 running deployment; the script does not overwrite system directories again |
  | Copy `agw_upgrade.sh` and run it | `install_agw.sh` step 5 installs the **hardened** `../agw_upgrade.sh` (original archived at `./agw_upgrade.sh`); step 9 calls `../apply_configs.sh` + `../start_agw.sh` |
- Changes in the hardened `../agw_upgrade.sh` relative to the official `./agw_upgrade.sh`:
  1. Removed the blind-upgrade logic's global `docker stop "$CONTAINERS"` and `docker system prune -af` that ran when versions differed;
  2. Does not run `docker compose pull` (avoids hanging on unreachable registries; uses preloaded local images);
  3. Restricts `up -d` to the explicit 22 core AGW services with `--no-deps` (skips `liagentd` and `waitForHealthyPods`, avoiding dependency-gate hangs and never touching non-AGW containers);
  4. If `pipelined` is recreated, automatically detects and reapplies the stock-OVS `classifier.py` patch.
- `../start_agw.sh`, `../apply_configs.sh`: **no official equivalent exists** (officially there is only manual `docker compose up` or running `agw_upgrade.sh`). They are kept as local safety wrappers for start/stop and configuration-diff application.
- Official Ansible variables `docker_registry` / `image_version` etc. are reflected in `../.env` (currently `IMAGE_VERSION=1.9.0`, `DOCKER_REGISTRY=linuxfoundation.jfrog.io/magma-docker`).
