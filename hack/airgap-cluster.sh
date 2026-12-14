#!/usr/bin/env bash
# Harness 2: an air-gapped deployment.
#
# - a kind cluster whose node cannot reach anything outside the kind Docker
#   network (iptables REJECT for the node and for pods, IPv4 and IPv6)
# - the Zarf CLI runs in a container attached only to an --internal Docker
#   network shared with the node: it can reach the API server and nothing else
# - the kit directory is the only input: zarf (linux), the init package, the
#   app package, kubeconfig
#
# Usage:
#   hack/airgap-cluster.sh up   <kit-dir>       create cluster, block egress, prove isolation
#   hack/airgap-cluster.sh zarf <kit-dir> ARGS  run the Zarf CLI from the kit, offline
#   hack/airgap-cluster.sh down                 delete cluster and network
set -euo pipefail
NAME=zvr-airgap NODE=zvr-airgap-control-plane NET=zvr-airgap-net

case "$1" in
up)
  KIT=$2
  kind create cluster --name "$NAME" --wait 120s
  V4=$(docker network inspect kind --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' | grep -v : | head -1)
  V6=$(docker network inspect kind --format '{{range .IPAM.Config}}{{.Subnet}} {{end}}' | tr ' ' '\n' | grep : | head -1)
  # Service (10.96.0.0/12) and pod (10.244.0.0/16) traffic stays on the node.
  # Without the ACCEPTs, the API server's calls to ClusterIPs (e.g. the Zarf
  # agent webhook) are routed via eth0 and hit the REJECT.
  docker exec "$NODE" sh -c "
    for c in OUTPUT FORWARD; do
      iptables -I \$c 1 -d 10.96.0.0/12 -j ACCEPT
      iptables -I \$c 1 -d 10.244.0.0/16 -j ACCEPT
    done
    iptables  -I OUTPUT  3 -o eth0 ! -d $V4 -j REJECT
    iptables  -I FORWARD 3 -o eth0 ! -d $V4 -j REJECT
    ip6tables -I OUTPUT  1 -o eth0 ! -d $V6 -j REJECT
    ip6tables -I FORWARD 1 -o eth0 ! -d $V6 -j REJECT"
  docker network create --internal "$NET" >/dev/null
  docker network connect "$NET" "$NODE"
  kind get kubeconfig --name "$NAME" --internal > "$KIT/kubeconfig"

  echo "=== proof: the node cannot pull an image"
  if docker exec "$NODE" timeout 40 crictl pull docker.io/library/busybox:1.37.0; then echo "NODE HAS EGRESS"; exit 1; fi
  echo "=== proof: the CLI container has no internet but reaches the API server"
  docker run --rm --network "$NET" -v "$KIT:/kit:ro" -e KUBECONFIG=/kit/kubeconfig -e HOME=/tmp busybox:1.37.0 sh -c '
    if wget -q -T 5 -O /dev/null http://1.1.1.1/; then echo "CLI HAS INTERNET"; exit 1; fi
    /kit/zarf tools kubectl get nodes'
  ;;
zarf)
  KIT=$2; shift 2
  docker run --rm --network "$NET" -v "$KIT:/kit:ro" -w /kit \
    -e KUBECONFIG=/kit/kubeconfig -e HOME=/tmp busybox:1.37.0 /kit/zarf "$@" --no-color
  ;;
down)
  kind delete cluster --name "$NAME"
  docker network rm "$NET"
  ;;
esac
