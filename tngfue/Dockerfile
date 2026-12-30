# TNGFUE terminal image — builds the OFFICIAL free5gc/tngfue wpa_supplicant
# (EAP-VENDOR-TEST + IKEv2) by cloning https://github.com/free5gc/tngfue at
# build time. Also ships apt hostapd so the same image serves as TNAP.
# No official tngfue image exists on Docker Hub — this fills that gap.
# The source is NEVER patched: the commit below is the tested upstream tip.
FROM ubuntu:22.04

# Overridable so a new upstream commit can be built without editing this file.
# Pinned to the commit the full TNGF network-entry test passed on.
# Upstream is https://github.com/free5gc/tngfue.git, but this build host cannot
# reach it: TCP/443 completes and then TLS stalls (git clone times out after 135s),
# so the default goes through a read-only git proxy. Safe to swap mirrors because
# the TNGFUE_COMMIT assertion below pins content by hash, not by host. On a host
# with direct egress build with:
#   --build-arg TNGFUE_REPO=https://github.com/free5gc/tngfue.git
ARG TNGFUE_REPO=https://gh-proxy.com/https://github.com/free5gc/tngfue.git
ARG TNGFUE_COMMIT=4e8ad0720fac894858a07ba34d88a2be26ad3a44

ENV DEBIAN_FRONTEND=noninteractive
# netbase is REQUIRED at runtime, not a convenience: it ships /etc/protocols.
# eap_vendor_test.c calls getprotobyname("udp") before creating the IKE socket
# and dereferences the result unchecked (ppe->p_proto, offset 0x10). Without
# /etc/protocols that call returns NULL and wpa_supplicant segfaults the instant
# it emits IKE_SA_INIT -- i.e. right after EAP success, so registration stalls.
RUN apt-get update && apt-get install -y --no-install-recommends \
        git ca-certificates \
        make gcc libc6-dev libssl-dev libdbus-1-dev \
        libnl-3-dev libnl-genl-3-dev libnl-route-3-dev \
        hostapd iproute2 iputils-ping iw tcpdump procps kmod netbase \
    && rm -rf /var/lib/apt/lists/* \
    && grep -q '^udp' /etc/protocols && echo 'netbase OK: /etc/protocols present'

# Clone + pin instead of COPY src/: keeps the deployment dir free of a nested
# git checkout and makes the built revision explicit. --branch needs a ref we do
# not control, so clone then checkout the pinned sha (works for any commit).
# Verified: the cloned tree is byte-identical to the src/ checkout the test ran on.
RUN git clone --depth 50 "${TNGFUE_REPO}" /tngfue \
    && cd /tngfue && git checkout --detach "${TNGFUE_COMMIT}" \
    && test "$(git rev-parse HEAD)" = "${TNGFUE_COMMIT}" \
    && echo "tngfue source pinned at $(git log -1 --format='%h %ci %s')"

RUN cd /tngfue/wpa_supplicant && make -j"$(nproc)" && ls -la wpa_supplicant

WORKDIR /tngfue/wpa_supplicant
CMD ["sleep", "infinity"]