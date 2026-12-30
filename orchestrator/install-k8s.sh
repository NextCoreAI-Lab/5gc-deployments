#!/usr/bin/env bash
set -euo pipefail

# Single-node Kubernetes installer using Aliyun mirrors and Flannel.
# Usage: sudo ./install-k8s.sh [apiserver-advertise-address]  (default: IP of NIC with internet route)

APISERVER_ADVERTISE_ADDRESS="${1:-$(ip -4 route get 223.5.5.5 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}')}"
IMAGE_REPO="registry.cn-hangzhou.aliyuncs.com/google_containers"
K8S_DEB_URL="https://mirrors.aliyun.com/kubernetes-new/core/stable/v1.38/deb"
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

# 1. Aliyun apt repos (docker-ce for containerd, kubernetes)
apt-get update
apt-get install -y ca-certificates curl gnupg apt-transport-https
install -m 0755 -d /etc/apt/keyrings

curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/ubuntu/gpg | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://mirrors.aliyun.com/docker-ce/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  > /etc/apt/sources.list.d/docker.list

curl -fsSL "${K8S_DEB_URL}/Release.key" | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] ${K8S_DEB_URL}/ /" \
  | tee /etc/apt/sources.list.d/kubernetes.list

# 2. Install runtime and kubeadm/kubelet/kubectl
apt-get update
apt-get install -y containerd.io kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl

containerd config default > /etc/containerd/config.toml
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
systemctl enable --now containerd kubelet
systemctl restart containerd

# 3. Disable swap
swapoff -a
sed -i '/swap/s/^/#/g' /etc/fstab

# 4. Bridge traffic to iptables
modprobe bridge
modprobe br_netfilter
cat <<EOF > /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-ip6tables = 1
net.bridge.bridge-nf-call-iptables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system
echo 1 > /proc/sys/net/bridge/bridge-nf-call-iptables
echo 1 > /proc/sys/net/bridge/bridge-nf-call-ip6tables

# 5. Pre-pull images and init (v1.38 repo, kubeadm default version)
kubeadm config images pull --cri-socket "$CRI_SOCKET" --image-repository "$IMAGE_REPO"
kubeadm init \
  --apiserver-advertise-address="$APISERVER_ADVERTISE_ADDRESS" \
  --image-repository "$IMAGE_REPO" \
  --cri-socket "$CRI_SOCKET" \
  --service-cidr=10.96.0.0/12 \
  --pod-network-cidr=10.244.0.0/16

mkdir -p /root/.kube "$HOME/.kube"
cp -f /etc/kubernetes/admin.conf /root/.kube/config
cp -f /etc/kubernetes/admin.conf "$HOME/.kube/config"
export KUBECONFIG=/etc/kubernetes/admin.conf

# 6. Allow scheduling on master (new versions use control-plane taint)
kubectl taint nodes --all node-role.kubernetes.io/master- 2>/dev/null || true
kubectl taint nodes --all node-role.kubernetes.io/control-plane- 2>/dev/null || true

# 7. Pull Flannel images from Huawei Cloud (tag as official in containerd) and apply local manifest
for img in flannel:v0.29.0 flannel-cni-plugin:v1.10.0-flannel1; do
  src="swr.cn-north-4.myhuaweicloud.com/nextcoreai/$img"
  ctr -n k8s.io images pull "$src" || {
    src="swr.cn-north-4.myhuaweicloud.com/ddn-k8s/ghcr.io/flannel-io/$img"
    ctr -n k8s.io images pull "$src"
  }
  ctr -n k8s.io images tag --force "$src" "ghcr.io/flannel-io/$img"
done

kubectl apply -f "$SCRIPT_DIR/kube-flannel.yml"

# 8. Verify pods become Running (kube-flannel first, then kube-system)
kubectl -n kube-flannel rollout status daemonset/kube-flannel-ds --timeout=300s
for ns in kube-flannel kube-system; do
  deadline=$(( $(date +%s) + 300 ))
  while true; do
    phases=$(kubectl get pods -n "$ns" -o jsonpath='{range .items[*]}{.status.phase}{"\n"}{end}' 2>/dev/null || true)
    total=$(printf '%s\n' "$phases" | grep -c . || true)
    nonrunning=$(printf '%s\n' "$phases" | grep -cv '^Running$' || true)
    if [ "$total" -gt 0 ] && [ "$nonrunning" -eq 0 ]; then
      break
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "ERROR: pods in namespace $ns did not all reach Running within 300s" >&2
      kubectl get pods -n "$ns" -o wide >&2 || true
      exit 1
    fi
    sleep 5
  done
done

kubectl get nodes -o wide
kubectl get pods -A -o wide
