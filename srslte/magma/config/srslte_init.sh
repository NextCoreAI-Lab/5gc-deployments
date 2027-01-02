#!/bin/bash

# BSD 2-Clause License

# Copyright (c) 2020, Supreeth Herle
# All rights reserved.

# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions are met:

# 1. Redistributions of source code must retain the above copyright notice, this
#    list of conditions and the following disclaimer.

# 2. Redistributions in binary form must reproduce the above copyright notice,
#    this list of conditions and the following disclaimer in the documentation
#    and/or other materials provided with the distribution.

# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
# DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
# FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
# DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
# SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
# CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
# OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
# OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.


export IP_ADDR=$(awk 'END{print $1}' /etc/hosts)

mkdir -p /etc/srsran

if [[ -z "${COMPONENT_NAME:-}" ]]; then
    echo "Error: COMPONENT_NAME environment variable not set" >&2
    exit 1
fi

echo "Configuring component: '$COMPONENT_NAME'"
for pair in "rb_:rb.conf" "sib_:sib.conf" "rr_:rr.conf"; do
    src="/mnt/srslte/${pair%%:*}${COMPONENT_NAME}.conf"
    [ -f "$src" ] && cp "$src" "/etc/srsran/${pair#*:}"
done

case "$COMPONENT_NAME" in
    enb*)
        cp "/mnt/srslte/${COMPONENT_NAME}.conf" /etc/srsran/enb.conf
        sed -i "s|MME_IP|${MME_IP:-}|g; s|MNC|${MNC:-}|g; s|MCC|${MCC:-}|g; s|SRS_ENB_IP|${SRS_ENB_IP:-}|g; s|SRS_UE_IP|${SRS_UE_IP:-}|g" /etc/srsran/enb.conf
        BIN=/usr/local/bin/srsenb
        ;;
    gnb*)
        cp "/mnt/srslte/${COMPONENT_NAME}.conf" /etc/srsran/enb.conf
        sed -i "s|MME_IP|${AMF_IP:-}|g; s|MNC|${MNC:-}|g; s|MCC|${MCC:-}|g; s|SRS_ENB_IP|${SRS_ENB_IP:-}|g; s|SRS_UE_IP|${SRS_UE_IP:-}|g" /etc/srsran/enb.conf
        BIN=/usr/local/bin/srsenb
        ;;
    ue*)
        cp "/mnt/srslte/${COMPONENT_NAME}.conf" /etc/srsran/ue.conf
        sed -i "s|UE1_KI|${UE1_KI:-}|g; s|UE1_OP|${UE1_OP:-}|g; s|UE1_IMSI|${UE1_IMSI:-}|g; s|SRS_UE_IP|${SRS_UE_IP:-}|g; s|SRS_ENB_IP|${SRS_ENB_IP:-}|g; s|SRS_GNB_IP|${SRS_GNB_IP:-}|g" /etc/srsran/ue.conf
        BIN=/usr/local/bin/srsue
        ;;
    *)
        echo "Error: Invalid component name: '$COMPONENT_NAME'" >&2
        exit 1
        ;;
esac

# Workaround for dbus not running on Ubuntu 22.04 hosts; avahi is optional and absent in slim images.
service dbus start >/dev/null 2>&1 || true
if [ -x /etc/init.d/avahi-daemon ]; then
    service avahi-daemon start >/dev/null 2>&1 || true
fi

echo "Deploying component: '$COMPONENT_NAME'"
exec "$BIN"
