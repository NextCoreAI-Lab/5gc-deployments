# NMS Build Compatibility Workarounds (Non-Official, Inactive by Default)

> Note: **This `README.md` is a self-written note for this deployment directory.** The `Dockerfile` and `yarn.lock` in this directory are modified compatibility copies, not upstream originals.

This directory stores copies of two temporary workarounds that were used during the very first NMS image build. **Official builds do NOT use them by default**:
in the source tree, `/root/5gc/magma/nms/Dockerfile` and `yarn.lock` have been restored to the verbatim upstream v1.9.0 HEAD versions as required by the "official files first" policy.

- `Dockerfile`: identical to upstream except `RUN NODE_OPTIONS=--max-old-space-size=4096 yarn run build` (prevents webpack heap out-of-memory when host RAM is tight).
- `yarn.lock`: identical to upstream except download registry `registry.yarnpkg.com` -> `registry.npmmirror.com` (all `integrity` SHA512 hashes are completely unchanged).

When are they needed? Only when **rebuilding the NMS image from scratch on this host** and either upstream registry downloads time out or `yarn run build` runs out of memory. Temporarily copy them into `$NMS_SRC` for the build, then immediately restore the official originals afterward. Exact commands are in the final section of `../official/README.md`.
