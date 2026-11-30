#!/usr/bin/env bash
# Deploiement manuel de l'application de demonstration (sans Jenkins).
# Utile pour verifier les manifestes k8s avant la premiere execution du pipeline.
#
#   sudo bash deploy-app.sh [tag]
#
# Sans argument, un tag horodate est genere (force la mise a jour de l'image).

set -euo pipefail

TAG="${1:-$(date +%Y%m%d-%H%M%S)}"
NS="demo"
PKI_DIR="/home/kali/pki"
APP_DIR="$(cd "$(dirname "$0")" && pwd)/app"
K8S_DIR="$(cd "$(dirname "$0")" && pwd)/k8s"
IMAGE="vault-demo:$TAG"

export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"

echo "==> 1. Construction de l'image $IMAGE"
docker build -t "$IMAGE" "$APP_DIR"

echo "==> 2. Import de l'image dans le cluster k3s"
docker save "$IMAGE" | k3s ctr images import -

echo "==> 3. Secret AppRole dans le namespace $NS"
if [ -f "$PKI_DIR/approle.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$PKI_DIR/approle.env"
  set +a
  kubectl -n "$NS" create secret generic vault-approle \
    --from-literal=role_id="$VAULT_ROLE_ID" \
    --from-literal=secret_id="$VAULT_SECRET_ID" \
    --dry-run=client -o yaml | kubectl apply -f -
else
  echo "  approle.env absent : secret vault-approle laisse tel quel"
fi

echo "==> 4. Application des manifestes"
sed "s#IMAGE_PLACEHOLDER#${IMAGE}#g" "$K8S_DIR/app.yaml" | kubectl apply -f -

echo "==> 5. Attente du deploiement"
kubectl -n "$NS" rollout status deployment/vault-demo --timeout=240s

echo "==> 6. Attente du certificat app-tls"
ready=""
for _ in $(seq 1 40); do
  ready=$(kubectl -n "$NS" get certificate app-tls \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  [ "$ready" = "True" ] && break
  sleep 3
done

echo "==> 7. Verification"
kubectl -n "$NS" get deploy,svc,ingress,certificate

HOSTIP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
NODEPORT=$(kubectl -n kube-system get svc traefik -o jsonpath='{.spec.ports[?(@.name=="websecure")].nodePort}')
echo
echo "Test HTTPS (CA = ~/pki/vault-root-ca.crt) :"
echo "  curl -s --cacert ~/pki/vault-root-ca.crt --resolve app.grp20.local:$NODEPORT:$HOSTIP https://app.grp20.local:$NODEPORT/healthz"
echo "  curl -s --cacert ~/pki/vault-root-ca.crt --resolve app.grp20.local:$NODEPORT:$HOSTIP https://app.grp20.local:$NODEPORT/secret"
