#!/usr/bin/env bash
# ===========================================================================
#  GROUPE 20 - Tests fonctionnels et de securite
#
#  A executer sur la VM Serveur :
#
#      bash test-demo.sh
#
#  Chaque test affiche OK / ECHEC et le script renvoie un code non nul si au
#  moins un test echoue (utilisable dans un pipeline).
# ===========================================================================

set -uo pipefail

PKI_DIR="${PKI_DIR:-/home/kali/pki}"
NS="demo"
VAULT_NS="vault"
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"

PASS=0
FAIL=0

ok()   { printf '\033[1;32m  [OK]\033[0m    %s\n' "$*"; PASS=$((PASS + 1)); }
ko()   { printf '\033[1;31m  [ECHEC]\033[0m %s\n' "$*"; FAIL=$((FAIL + 1)); }
head_() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

vault_() {
  kubectl -n "$VAULT_NS" exec -i vault-0 -- env \
    VAULT_ADDR=https://127.0.0.1:8200 \
    VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
    VAULT_TOKEN="${VAULT_TOKEN:-}" vault "$@"
}

# ---------------------------------------------------------------------------
head_ "1. Cluster Kubernetes"
# ---------------------------------------------------------------------------
NODES_READY=$(kubectl get nodes --no-headers 2>/dev/null | grep -c ' Ready ')
if [ "$NODES_READY" -ge 1 ]; then
  ok "noeud(s) Ready : $NODES_READY"
else
  ko "aucun noeud Ready"
fi

NOT_RUNNING=$(kubectl get pods -A --no-headers 2>/dev/null \
  | grep -v Completed | grep -v Terminating | awk '$4 != "Running"' | wc -l)
if [ "$NOT_RUNNING" -eq 0 ]; then
  ok "tous les pods sont Running"
else
  ko "$NOT_RUNNING pod(s) ne sont pas Running"
  kubectl get pods -A --no-headers | grep -v Completed | awk '$4 != "Running"'
fi

# ---------------------------------------------------------------------------
head_ "2. Vault : etat et moteurs"
# ---------------------------------------------------------------------------
STATUS=$(vault_ status -format=json 2>/dev/null)
if [ -n "$STATUS" ] && [ "$(printf '%s' "$STATUS" | jq -r .sealed)" = "false" ]; then
  ok "Vault initialise et descelle"
else
  ko "Vault scelle ou injoignable"
fi

export VAULT_TOKEN
VAULT_TOKEN=$(jq -r '.root_token' "$PKI_DIR/vault-init.json" 2>/dev/null)
MOUNTS=$(vault_ secrets list 2>/dev/null)
for m in pki/ pki_int/ secret/; do
  if printf '%s\n' "$MOUNTS" | grep -q "^$m"; then
    ok "moteur $m actif"
  else
    ko "moteur $m absent"
  fi
done

AUTH=$(vault_ auth list 2>/dev/null)
for a in approle/ kubernetes/; do
  if printf '%s\n' "$AUTH" | grep -q "^$a"; then
    ok "methode d'authentification $a active"
  else
    ko "methode $a absente"
  fi
done

if vault_ audit list 2>/dev/null | grep -q '^file/'; then
  ok "audit log Vault actif"
else
  ko "audit log Vault inactif"
fi

# ---------------------------------------------------------------------------
head_ "3. PKI : chaine de confiance (OpenSSL)"
# ---------------------------------------------------------------------------
ROOT_CA="$PKI_DIR/vault-root-ca.crt"
INT_CHAIN="$PKI_DIR/vault-int-chain.crt"

if [ -f "$ROOT_CA" ]; then
  ok "CA racine presente : $ROOT_CA"
else
  ko "CA racine absente"
fi

CERT_READY=$(kubectl -n "$NS" get certificate app-tls \
  -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
if [ "$CERT_READY" = "True" ]; then
  ok "certificat app-tls Ready=True (emis par Vault via cert-manager)"
else
  ko "certificat app-tls non pret (Ready=$CERT_READY)"
fi

kubectl -n "$NS" get secret app-tls -o jsonpath='{.data.tls\.crt}' 2>/dev/null \
  | base64 -d > /tmp/test-app.crt 2>/dev/null
if [ -s /tmp/test-app.crt ]; then
  ISSUER=$(openssl x509 -in /tmp/test-app.crt -noout -issuer 2>/dev/null)
  SUBJECT=$(openssl x509 -in /tmp/test-app.crt -noout -subject 2>/dev/null)
  ok "certificat servi : $SUBJECT / $ISSUER"
  if openssl verify -CAfile "$ROOT_CA" -untrusted "$INT_CHAIN" /tmp/test-app.crt >/dev/null 2>&1; then
    ok "chaine verifiee : feuille -> intermediaire -> racine"
  else
    ko "chaine de certificats invalide"
  fi
else
  ko "secret app-tls illisible"
fi

# ---------------------------------------------------------------------------
head_ "4. Application : disponibilite HTTPS"
# ---------------------------------------------------------------------------
NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
NODE_PORT=$(kubectl -n kube-system get svc traefik \
  -o jsonpath='{.spec.ports[?(@.name=="websecure")].nodePort}')
BASE="https://app.grp20.local:$NODE_PORT"
CURL_OPTS=(--cacert "$ROOT_CA" --resolve "app.grp20.local:$NODE_PORT:$NODE_IP" -fsS)

for path in /healthz /secret /pki; do
  if BODY=$(curl "${CURL_OPTS[@]}" "$BASE$path" 2>/dev/null); then
    ok "$path repond en HTTPS (200)"
  else
    ko "$path injoignable"
  fi
done

if printf '%s' "${BODY:-}" | grep -q intermediate_ca_count; then
  ok "l'application interroge bien l'API PKI de Vault"
fi

# ---------------------------------------------------------------------------
head_ "5. Securite : moindre privilege AppRole"
# ---------------------------------------------------------------------------
# shellcheck disable=SC1091
. "$PKI_DIR/approle.env"

TOKEN=$(vault_ write -field=token auth/approle/login \
  role_id="$VAULT_ROLE_ID" secret_id="$VAULT_SECRET_ID" 2>/dev/null)
if [ -n "$TOKEN" ]; then
  ok "AppRole demo-app obtient un jeton"
else
  ko "AppRole demo-app ne peut pas s'authentifier"
fi

SECRET_READ=$(kubectl -n "$VAULT_NS" exec -i vault-0 -- env \
  VAULT_ADDR=https://127.0.0.1:8200 \
  VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
  VAULT_TOKEN="$TOKEN" vault kv get -field=db_password secret/demo/config 2>/dev/null)
if [ -n "$SECRET_READ" ]; then
  ok "AppRole lit secret/demo/config (autorise par la politique demo-app)"
else
  ko "AppRole ne peut pas lire secret/demo/config"
fi

if kubectl -n "$VAULT_NS" exec -i vault-0 -- env \
     VAULT_ADDR=https://127.0.0.1:8200 \
     VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
     VAULT_TOKEN="$TOKEN" vault list pki_int/certs >/dev/null 2>&1; then
  ko "AppRole a pu lister pki_int/certs (privileges trop larges)"
else
  ok "AppRole refuse sur pki_int/certs (permission denied attendu)"
fi

# ---------------------------------------------------------------------------
head_ "6. Rotation des certificats"
# ---------------------------------------------------------------------------
DURATION=$(kubectl -n "$NS" get certificate app-tls -o jsonpath='{.spec.duration}' 2>/dev/null)
RENEW=$(kubectl -n "$NS" get certificate app-tls -o jsonpath='{.spec.renewBefore}' 2>/dev/null)
if [ -n "$DURATION" ] && [ -n "$RENEW" ]; then
  ok "duree=$DURATION renouvellement=$RENEW (renouvellement automatique par cert-manager)"
else
  ko "duree de validite non definie"
fi

EXPIRY=$(openssl x509 -in /tmp/test-app.crt -noout -enddate 2>/dev/null | cut -d= -f2)
[ -n "$EXPIRY" ] && ok "expiration du certificat : $EXPIRY"

# ---------------------------------------------------------------------------
head_ "7. Jenkins"
# ---------------------------------------------------------------------------
if systemctl is-active --quiet jenkins; then
  ok "service Jenkins actif"
else
  ko "service Jenkins inactif"
fi

if [ -d /var/lib/jenkins/jobs/grp20-vault-demo ]; then
  ok "job pipeline grp20-vault-demo present"
else
  ko "job pipeline absent"
fi

# ---------------------------------------------------------------------------
printf '\n==========================================\n'
printf ' RESULTAT : %d reussis / %d echoues\n' "$PASS" "$FAIL"
printf '==========================================\n\n'

[ "$FAIL" -eq 0 ] || exit 1
