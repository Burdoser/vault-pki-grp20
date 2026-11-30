#!/usr/bin/env bash
# ===========================================================================
#  GROUPE 20 - Demonstration depuis la VM CLIENT
#
#      bash demo-client.sh <IP_SERVEUR>
#
#  Montre : resolution DNS locale, chaine TLS emise par Vault, contenu du
#  certificat, acces HTTPS, secrets masques, et acces Jenkins.
# ===========================================================================

set -uo pipefail

SERVER_IP="${1:-192.168.56.102}"
APP_HOST="app.grp20.local"
PORT=30443
BASE="https://${APP_HOST}:${PORT}"

step() { printf '\n\033[1;34m=== %s ===\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m  [OK]\033[0m %s\n' "$*"; }
ko()   { printf '\033[1;31m  [ECHEC]\033[0m %s\n' "$*"; }

step "1. Resolution du nom"
getent hosts "$APP_HOST" || ko "$APP_HOST non resolu (lancer setup-client.sh)"

step "2. Chaine de confiance presentee par le serveur"
rm -f /tmp/chain-*.pem
echo | openssl s_client -connect "${SERVER_IP}:${PORT}" -servername "$APP_HOST" \
  -showcerts 2>/dev/null > /tmp/chain-raw.txt
awk '/BEGIN CERTIFICATE/{n++} n{print > "/tmp/chain-" n ".pem"}' /tmp/chain-raw.txt
i=0
for f in /tmp/chain-*.pem; do
  [ -f "$f" ] || continue
  i=$((i + 1))
  printf '  [%d] ' "$i"
  openssl x509 -in "$f" -noout -subject -issuer 2>/dev/null | tr '\n' ' '
  echo
done
[ "$i" -ge 2 ] && ok "$i certificats presentes (feuille + intermediaire)" \
               || ko "chaine incomplete"
rm -f /tmp/chain-raw.txt /tmp/chain-*.pem

step "3. Detail du certificat de feuille"
echo | openssl s_client -connect "${SERVER_IP}:${PORT}" -servername "$APP_HOST" 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates -ext subjectAltName 2>/dev/null \
  | sed 's/^/  /'

step "4. Verification OpenSSL sans -k"
if echo | openssl s_client -connect "${SERVER_IP}:${PORT}" -servername "$APP_HOST" \
     -CAfile /etc/ssl/certs/ca-certificates.crt -verify_return_error >/dev/null 2>&1; then
  ok "chaine valide jusqu'a la CA racine du groupe"
else
  ko "chaine non valide"
fi

step "5. Acces HTTPS (curl, sans -k)"
for p in /healthz /secret /pki; do
  code=$(curl -s -o /tmp/out.$$ -w '%{http_code}' "${BASE}${p}" 2>/dev/null)
  if [ "$code" = "200" ]; then
    ok "$p -> 200"
    sed 's/^/    /' /tmp/out.$$ ; echo
  else
    ko "$p -> $code"
  fi
done

step "6. Page applicative"
curl -s "${BASE}/" 2>/dev/null | sed -e 's/<[^>]*>//g' | grep -vE '^\s*$' | sed 's/^/  /'

step "7. Appels insecurs (comparaison)"
printf '  sans la CA (/dev/null) : '
echo | openssl s_client -connect "${SERVER_IP}:${PORT}" -servername "$APP_HOST" \
  -CAfile /dev/null >/dev/null 2>&1 && ok "accepte" || echo "rejete (attendu)"
printf '  via l adresse IP (sans SNI) : '
curl -s -o /dev/null -w '%{http_code}\n' --cacert /etc/ssl/certs/ca-certificates.crt \
  "https://${SERVER_IP}:${PORT}/healthz" 2>/dev/null || echo "echec (attendu, SNI requis)"

step "8. Jenkins"
code=$(curl -s -o /dev/null -w '%{http_code}' "http://${SERVER_IP}:8080/login")
if [ "$code" = "200" ]; then
  ok "http://${SERVER_IP}:8080 -> 200 (identifiants kali / grp20admin)"
else
  ko "jenkins -> $code"
fi

rm -f /tmp/out.$$
printf '\n'
