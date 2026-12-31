#!/usr/bin/env bash
set -euo pipefail

# Single-node Kubernetes installer using containerd CRI, Flannel, Multus, and official Helm.
# Kubernetes v1.38 talks to containerd directly; Docker is not required and docker.list is not modified.
# Usage: sudo ./install-k8s.sh [apiserver-advertise-address]  (default: IP of NIC with internet route)
# Optional env: HELM_VERSION=v4.3.3 (override via sudo HELM_VERSION=... ./install-k8s.sh)

APISERVER_ADVERTISE_ADDRESS="${1:-$(ip -4 route get 223.5.5.5 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}')}"
IMAGE_REPO="${IMAGE_REPO:-registry.cn-hangzhou.aliyuncs.com/google_containers}"
K8S_DEB_URL="${K8S_DEB_URL:-https://pkgs.k8s.io/core:/stable:/v1.38/deb}"
CRI_SOCKET="unix:///run/containerd/containerd.sock"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run as root (e.g. sudo $0)" >&2
  exit 1
fi
if [ -z "$APISERVER_ADVERTISE_ADDRESS" ]; then
  echo "Cannot detect external NIC IP; please pass it explicitly: $0 <ip>" >&2
  exit 1
fi

# 1. Kubernetes apt repo
apt-get update
apt-get install -y ca-certificates curl gnupg apt-transport-https openssl
install -m 0755 -d /etc/apt/keyrings

curl -fsSL "${K8S_DEB_URL}/Release.key" | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] ${K8S_DEB_URL}/ /" \
  > /etc/apt/sources.list.d/kubernetes.list

# 2. Install containerd and kubeadm/kubelet/kubectl
apt-get update
apt-get install -y containerd.io kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl

containerd config default > /etc/containerd/config.toml
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
sed -i 's#sandbox_image = .*#sandbox_image = "'"$IMAGE_REPO"'/pause:3.10.2"#' /etc/containerd/config.toml
sed -i '/\[plugins\."io\.containerd\.grpc\.v1\.cri"\.registry\]/,+1s#config_path = ""#config_path = "/etc/containerd/certs.d"#' /etc/containerd/config.toml
install -m 0755 -d /etc/containerd/certs.d/ghcr.io
printf 'server = "https://ghcr.io"\n[host."https://ghcr.nju.edu.cn"]\n  capabilities = ["pull", "resolve"]\n' > /etc/containerd/certs.d/ghcr.io/hosts.toml
systemctl enable --now containerd kubelet
systemctl restart containerd

# 3. Disable swap
swapoff -a
sed -i '/swap/s/^#*/#/' /etc/fstab

# 4. Bridge traffic to iptables
modprobe bridge
modprobe br_netfilter
cat <<'EOF' > /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-ip6tables = 1
net.bridge.bridge-nf-call-iptables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system

# 5. Init Kubernetes
kubeadm init \
  --apiserver-advertise-address="$APISERVER_ADVERTISE_ADDRESS" \
  --image-repository "$IMAGE_REPO" \
  --cri-socket "$CRI_SOCKET" \
  --service-cidr=10.96.0.0/12 \
  --pod-network-cidr=10.244.0.0/16

mkdir -p /root/.kube
cp -f /etc/kubernetes/admin.conf /root/.kube/config
export KUBECONFIG=/etc/kubernetes/admin.conf

# 6. Deploy Flannel with kubectl (allow workloads on control-plane node)
kubectl taint nodes --all node-role.kubernetes.io/control-plane- || true
kubectl apply -f "$SCRIPT_DIR/kube-flannel.yml"
kubectl -n kube-flannel rollout status daemonset/kube-flannel-ds --timeout=300s

# 7. Deploy Multus (thick CNI) for secondary networks
kubectl apply -f "$SCRIPT_DIR/multus-daemonset-thick.yml"
kubectl -n kube-system rollout status daemonset/kube-multus-ds --timeout=600s

kubectl get nodes -o wide
kubectl get pods -A -o wide

# 8. Install Helm via official get-helm-4 script (verifies sha256; skips matching version)
HELM_VERSION="${HELM_VERSION:-v4.3.3}"
curl -fsSL --retry 3 -o /tmp/get-helm-4 https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4
HELM_INSTALL_DIR=/usr/local/bin bash /tmp/get-helm-4 --version "$HELM_VERSION" --no-sudo
rm -f /tmp/get-helm-4

