#!/usr/bin/env bash
# ===========================================================================
#  GROUPE 20 - Preparation de la VM CLIENT
#
#  A executer sur la VM Client (Ubuntu Desktop) :
#
#      sudo bash setup-client.sh <IP_SERVEUR>
#
#  Installe les outils de test, fait confiance a la CA du groupe et declare
#  les noms de service utilises par la demonstration.
# ===========================================================================

set -euo pipefail

SERVER_IP="${1:-192.168.56.102}"
CA_LOCAL_SRC="${2:-/etc/grp20/vault-root-ca.crt}"

DEPLOY_NS="demo"
APP_HOST="app.grp20.local"
DEMO_PORT=30443

[ "$(id -u)" -eq 0 ] || { echo "lancer avec sudo"; exit 1; }

echo "==> 1. Outils de test"
apt-get update -y >/dev/null
apt-get install -y --no-install-recommends curl openssl ca-certificates jq >/dev/null
echo "  ok"

echo "==> 2. Recuperation de la CA racine"
TMP_CA=$(mktemp)
if [ -r "$CA_LOCAL_SRC" ] && [ "$SERVER_IP" = "localhost" ]; then
  cp "$CA_LOCAL_SRC" "$TMP_CA"
else
  scp -o StrictHostKeyChecking=accept-new \
      "kali@${SERVER_IP}:${CA_LOCAL_SRC}" "$TMP_CA"
fi
openssl x509 -in "$TMP_CA" -noout -subject >/dev/null
echo "  CA recuperee : $(openssl x509 -in "$TMP_CA" -noout -subject)"

echo "==> 3. Ajout de la CA au magasin de confiance systeme"
install -m 644 "$TMP_CA" /usr/local/share/ca-certificates/grp20-root-ca.crt
update-ca-certificates >/dev/null 2>&1
rm -f "$TMP_CA"
echo "  ok (visible dans /etc/ssl/certs)"

echo "==> 4. Resolution des noms (/etc/hosts)"
for h in "$APP_HOST" demo.grp20.local jenkins.grp20.local; do
  if ! grep -qE "[[:space:]]${h}([[:space:]]|$)" /etc/hosts; then
    printf '%s\t%s\n' "$SERVER_IP" "$h" >> /etc/hosts
  fi
done
grep -E 'grp20' /etc/hosts

echo "==> 5. Verification de la connectivite"
if ping -c 2 -W 2 "$SERVER_IP" >/dev/null 2>&1; then
  echo "  ping $SERVER_IP : ok"
else
  echo "  [!!] ping $SERVER_IP echoue - verifier le reseau Host-Only"
fi
for p in 8080 "$DEMO_PORT"; do
  if timeout 3 bash -c "</dev/tcp/${SERVER_IP}/${p}" 2>/dev/null; then
    echo "  port $p ouvert"
  else
    echo "  [!!] port $p ferme"
  fi
done

echo
echo "Pret. Lancer la demonstration avec :"
echo "  bash demo-client.sh $SERVER_IP"
