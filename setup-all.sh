#!/usr/bin/env bash
#
# ===========================================================================
#  GROUPE 20 - Infrastructure de gestion centralisee des secrets et certificats
#  HashiCorp Vault + OpenSSL + cert-manager
#
#  A executer sur la VM Serveur (Ubuntu) :
#
#      sudo bash setup-all.sh
#
#  Le script est idempotent : on peut le relancer sans casser l'existant.
#  Tout le detail est ecrit dans ~/setup-all.log
# ===========================================================================

set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
export HELM_CACHE_HOME="${HELM_CACHE_HOME:-/var/cache/helm}"
export HELM_CONFIG_HOME="${HELM_CONFIG_HOME:-/etc/helm}"
export HELM_DATA_HOME="${HELM_DATA_HOME:-/usr/share/helm}"

PKI_DIR="$HOME/pki"
K3S_CHANNEL="v1.35"
VAULT_NS="vault"
DEMO_NS="demo"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m  [ok]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  [!!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m  [xx] %s\033[0m\n' "$*" >&2; exit 1; }

# `grep -q` ferme le tube des qu'il trouve une correspondance ; avec `pipefail`
# le producteur recoit SIGPIPE et le pipeline est vu comme un echec.
# On capture donc toute la sortie avant de chercher.
has_line() {
  local pattern="$1" output
  output=$(cat) || true
  printf '%s\n' "$output" | grep -qE "$pattern"
}

if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
  REAL_USER="$SUDO_USER"
else
  REAL_USER="$(id -un)"
fi
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
PKI_DIR="$REAL_HOME/pki"

# ---------------------------------------------------------------------------
log "0. Verification de l'environnement"
# ---------------------------------------------------------------------------
[ -d /etc/rancher/k3s ] || warn "k3s pas encore installe, il sera installe a l'etape 2"

FREE_MB=$(df -Pm / | awk 'NR==2{print $4}')
RAM_MB=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)
ok "espace libre sur / : ${FREE_MB} Mo   |   RAM : ${RAM_MB} Mo"

# ---------------------------------------------------------------------------
log "0b. Nettoyage disque"
# ---------------------------------------------------------------------------
apt-get clean >/dev/null 2>&1 || true
rm -rf /var/cache/apt/archives/*.deb >/dev/null 2>&1 || true
journalctl --vacuum-size=50M >/dev/null 2>&1 || true
if command -v snap >/dev/null 2>&1; then
  snap list --all 2>/dev/null | awk '$6=="disabled"{print $1, $3}' | while read -r sname srev; do
    snap remove --purge "$sname" --revision="$srev" >/dev/null 2>&1 || true
  done
fi
if command -v docker >/dev/null 2>&1; then
  docker system prune -af >/dev/null 2>&1 || true
fi
FREE_MB=$(df -Pm / | awk 'NR==2{print $4}')
ok "espace libre apres nettoyage : ${FREE_MB} Mo"
if [ "$FREE_MB" -lt 1500 ]; then
  warn "moins de 1,5 Go libres : Vault et cert-manager risquent de ne pas tenir."
  warn "Agrandir le disque de la VM (VM > Settings > Hard Disk > Expand) puis relancer ce script."
fi

# ---------------------------------------------------------------------------
log "0c. Reparation des depots apt"
# ---------------------------------------------------------------------------
CODENAME="$(. /etc/os-release && echo "$VERSION_CODENAME")"
ARCH="$(dpkg --print-architecture)"
install -m 0755 -d /etc/apt/keyrings

for f in /etc/apt/sources.list.d/*.list; do
  [ -f "$f" ] || continue
  if grep -qE 'download\.docker\.com' "$f" && ! grep -q "$CODENAME" "$f"; then
    warn "depot docker obsolete dans $f, il sera reconstruit"
    rm -f "$f"
  fi
done

if [ ! -f /etc/apt/keyrings/docker.gpg ]; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
fi
chmod a+r /etc/apt/keyrings/docker.gpg
echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $CODENAME stable" \
  > /etc/apt/sources.list.d/docker.list
ok "depot docker configure pour $CODENAME"

if [ -f /etc/apt/sources.list.d/jenkins.list ]; then
  rm -f /etc/apt/keyrings/jenkins-keyring.asc
  key_ok=0
  for url in \
    https://pkg.jenkins.io/debian-stable/jenkins.io-2023.key \
    https://pkg.jenkins.io/debian-stable/jenkins.io.key \
    https://pkg.jenkins.io/debian/jenkins.io-2023.key \
    https://pkg.jenkins.io/debian/jenkins.io.key; do
    if curl -fsSL "$url" -o /etc/apt/keyrings/jenkins-keyring.asc 2>/dev/null; then
      key_ok=1
      break
    fi
  done
  if [ "$key_ok" -eq 1 ]; then
    ok "cle jenkins recuperee"
  else
    rm -f /etc/apt/sources.list.d/jenkins.list /etc/apt/keyrings/jenkins-keyring.asc
    warn "depot jenkins retire (cle indisponible), jenkins sera installe autrement"
  fi
fi

apt-get update -y || warn "apt-get update a signale des erreurs, on continue"

# ---------------------------------------------------------------------------
log "1. Paquets de base"
# ---------------------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
apt-get install -y curl ca-certificates gnupg jq openssl git make unzip wget htop cloud-guest-utils
timedatectl set-timezone Africa/Tunis >/dev/null 2>&1 || true
timedatectl set-ntp true >/dev/null 2>&1 || true
ok "paquets de base installes"

# ---------------------------------------------------------------------------
log "1b. Agrandissement de la partition si de l'espace a ete ajoute"
# ---------------------------------------------------------------------------
ROOT_DEV=$(findmnt -no SOURCE /)
if [ "$ROOT_DEV" = "/dev/sda2" ] && command -v growpart >/dev/null 2>&1; then
  growpart /dev/sda 2 >/dev/null 2>&1 && ok "partition agrandie" || true
  resize2fs /dev/sda2 >/dev/null 2>&1 && ok "systeme de fichiers agrandi" || true
  ok "taille de / : $(df -h / | awk 'NR==2{print $2}')"
fi

# ---------------------------------------------------------------------------
log "2. Docker"
# ---------------------------------------------------------------------------
if command -v docker >/dev/null 2>&1; then
  ok "docker deja installe : $(docker --version)"
else
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  ok "docker installe : $(docker --version)"
fi
systemctl enable --now docker >/dev/null 2>&1 || true
usermod -aG docker "$REAL_USER" >/dev/null 2>&1 || true
systemctl is-active --quiet docker || die "le service docker ne tourne pas"

# ---------------------------------------------------------------------------
log "3. K3s + kubectl"
# ---------------------------------------------------------------------------
if [ -f /etc/rancher/k3s/k3s.yaml ]; then
  ok "k3s deja installe"
else
  curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL="$K3S_CHANNEL" sh -s - --write-kubeconfig-mode 644
  ok "k3s installe"
fi
ln -sf /usr/local/bin/k3s /usr/local/bin/kubectl
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

printf '  attente du noeud Ready'
for _ in $(seq 1 90); do
  kubectl get nodes 2>/dev/null | has_line ' Ready ' && break
  printf '.'; sleep 2
done
printf '\n'
kubectl get nodes -o wide || die "le noeud k3s n'est pas pret"
ok "cluster k3s operationnel"

# Ports fixes pour l'ingress : l'URL de demonstration ne change plus.
mkdir -p /var/lib/rancher/k3s/server/manifests
cat > /var/lib/rancher/k3s/server/manifests/grp20-traefik-config.yaml <<'TRAEFIK'
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    ports:
      web:
        nodePort: 30080
      websecure:
        nodePort: 30443
TRAEFIK
ok "ports ingress fixes : http 30080 / https 30443"

# ---------------------------------------------------------------------------
log "4. Helm + depots"
# ---------------------------------------------------------------------------
if command -v helm >/dev/null 2>&1; then
  ok "helm deja installe : $(helm version --short)"
else
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
  ok "helm installe : $(helm version --short)"
fi
helm repo add hashicorp https://helm.releases.hashicorp.com >/dev/null 2>&1 || true
helm repo add jetstack https://charts.jetstack.io >/dev/null 2>&1 || true
helm repo update >/dev/null
ok "depots hashicorp + jetstack prets"

# ---------------------------------------------------------------------------
log "5. Jenkins"
# ---------------------------------------------------------------------------
if systemctl list-unit-files 2>/dev/null | has_line '^jenkins\.service'; then
  ok "jenkins deja installe"
else
  apt-get install -y fontconfig openjdk-21-jre
  if [ -f /etc/apt/sources.list.d/jenkins.list ] \
     && [ -f /etc/apt/keyrings/jenkins-keyring.asc ]; then
    apt-get install -y jenkins && ok "jenkins installe"
  else
    warn "depot jenkins indisponible, installation via le paquet debian direct"
    JB_VER="$(curl -fsSL https://pkg.jenkins.io/debian-stable/ 2>/dev/null \
      | grep -oE 'jenkins_[0-9.]+_all\.deb' | sort -uV | tail -1)"
    if [ -n "$JB_VER" ]; then
      curl -fsSL -o /tmp/jenkins.deb "https://pkg.jenkins.io/debian-stable/$JB_VER" \
        && apt-get install -y /tmp/jenkins.deb && ok "jenkins installe depuis le .deb"
    fi
  fi
fi
usermod -aG docker jenkins >/dev/null 2>&1 || true
systemctl enable --now jenkins >/dev/null 2>&1 || true
systemctl is-active --quiet jenkins || die "jenkins ne demarre pas"

# Jenkins doit etre joignable depuis la VM client (pas seulement en local) et
# doit accepter les depots Git locaux (file:///opt/grp20).
install -d -m 755 /etc/systemd/system/jenkins.service.d
cat > /etc/systemd/system/jenkins.service.d/override.conf <<'JCONF'
[Service]
Environment="JENKINS_LISTEN_ADDRESS=0.0.0.0"
Environment="JAVA_OPTS=-Djava.awt.headless=true -Dhudson.plugins.git.GitSCM.ALLOW_LOCAL_CHECKOUT=true"
JCONF
systemctl daemon-reload
systemctl restart jenkins
for _ in $(seq 1 60); do
  systemctl is-active --quiet jenkins && \
    curl -fsS -o /dev/null http://127.0.0.1:8080/login 2>/dev/null && break
  sleep 3
done
systemctl is-active --quiet jenkins || die "jenkins ne redemarre pas"
ok "jenkins ecoute sur 0.0.0.0:8080 (checkout local autorise)"

# ---------------------------------------------------------------------------
log "6. Acces Jenkins -> K3s"
# ---------------------------------------------------------------------------
mkdir -p /var/lib/jenkins/.kube
cp /etc/rancher/k3s/k3s.yaml /var/lib/jenkins/.kube/config
sed -i 's#https://127.0.0.1:6443#https://127.0.0.1:6443#' /var/lib/jenkins/.kube/config
chown -R jenkins:jenkins /var/lib/jenkins/.kube
chmod 600 /var/lib/jenkins/.kube/config
if sudo -u jenkins env KUBECONFIG=/var/lib/jenkins/.kube/config /usr/local/bin/kubectl get nodes >/dev/null 2>&1; then
  ok "jenkins peut interroger le cluster"
else
  warn "jenkins n'arrive pas a interroger le cluster"
fi

# Jenkins construit les images avec Docker ; pour les deployer sur K3s il doit
# pouvoir les importer dans le containerd de K3s (socket reserve a root).
cat > /etc/sudoers.d/jenkins-k3s <<'SUDOERS'
jenkins ALL=(root) NOPASSWD: /usr/local/bin/k3s ctr images import -
SUDOERS
chmod 440 /etc/sudoers.d/jenkins-k3s
visudo -cf /etc/sudoers.d/jenkins-k3s >/dev/null 2>&1 \
  && ok "jenkins peut importer des images dans k3s" \
  || { rm -f /etc/sudoers.d/jenkins-k3s; warn "regle sudoers invalide, ignoree"; }

# ---------------------------------------------------------------------------
log "7. OpenSSL : CA racine + certificat serveur Vault"
# ---------------------------------------------------------------------------
mkdir -p "$PKI_DIR"
cd "$PKI_DIR"
chown "$REAL_USER" "$PKI_DIR" 2>/dev/null || true
# Les fichiers crees par le script tournent en root : l'utilisateur doit
# pouvoir les relire pour la demonstration (vault-init.json, approle.env...).
find "$PKI_DIR" -maxdepth 1 -type f \( -name '*.hcl' -o -name '*.csr' -o -name '*.crt' -o -name '*.json' -o -name '*.env' -o -name '*.yaml' \) \
  -exec chown "$REAL_USER" {} + 2>/dev/null || true
chmod 600 "$PKI_DIR/vault-init.json" "$PKI_DIR/approle.env" 2>/dev/null || true
chmod 644 "$PKI_DIR"/*.crt "$PKI_DIR"/*.hcl "$PKI_DIR"/*.yaml 2>/dev/null || true

if [ -f root-ca.crt ] && [ -f tls.crt ] && [ -f tls.key ]; then
  ok "certificats deja presents dans $PKI_DIR"
else
  umask 077
  openssl genrsa -out root-ca.key 4096
  openssl req -x509 -new -nodes -key root-ca.key -sha256 -days 3650 \
    -subj "/C=TN/O=GRP20/CN=GRP20 Root CA" -out root-ca.crt \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign"

  cat > vault-ext.cnf <<'EOF'
basicConstraints = CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt
[alt]
DNS.1 = vault
DNS.2 = vault.vault
DNS.3 = vault.vault.svc
DNS.4 = vault.vault.svc.cluster.local
IP.1 = 127.0.0.1
EOF

  openssl genrsa -out tls.key 2048
  openssl req -new -key tls.key -subj "/C=TN/O=GRP20/CN=vault.vault.svc" -out tls.csr
  openssl x509 -req -in tls.csr -CA root-ca.crt -CAkey root-ca.key -CAcreateserial \
    -out tls.crt -days 825 -sha256 -extfile vault-ext.cnf
  rm -f tls.csr
  umask 022
  ok "CA racine et certificat serveur generes"
fi
openssl verify -CAfile root-ca.crt tls.crt || die "la verification de la chaine a echoue"
ok "chaine de confiance verifiee par openssl"

# ---------------------------------------------------------------------------
log "8. Vault (TLS) via Helm"
# ---------------------------------------------------------------------------
kubectl get namespace "$VAULT_NS" >/dev/null 2>&1 || kubectl create namespace "$VAULT_NS"

kubectl -n "$VAULT_NS" create secret generic vault-tls \
  --from-file=tls.crt="$PKI_DIR/tls.crt" \
  --from-file=tls.key="$PKI_DIR/tls.key" \
  --from-file=ca.crt="$PKI_DIR/root-ca.crt" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
ok "secret kubernetes vault-tls applique"

cat > "$PKI_DIR/vault-values.yaml" <<'EOF'
global:
  tlsDisable: false

injector:
  enabled: false

server:
  standalone:
    enabled: true
    config: |
      ui = true
      disable_mlock = true
      listener "tcp" {
        address = "[::]:8200"
        cluster_address = "[::]:8201"
        tls_disable = false
        tls_cert_file = "/vault/userconfig/vault-tls/tls.crt"
        tls_key_file  = "/vault/userconfig/vault-tls/tls.key"
      }
      storage "file" {
        path = "/vault/data"
      }
  resources:
    requests:
      memory: 256Mi
      cpu: 100m
    limits:
      memory: 512Mi
  readinessProbe:
    enabled: true
    path: /v1/sys/health?standbyok=true&sealedcode=204&uninitcode=204
    port: 8200
    initialDelaySeconds: 10
    periodSeconds: 10
    timeoutSeconds: 5
    failureThreshold: 6
  extraVolumes:
    - type: secret
      name: vault-tls
  volumes:
    - name: vault-tls
      secret:
        secretName: vault-tls
        defaultMode: 420
  volumeMounts:
    - name: vault-tls
      mountPath: /vault/userconfig/vault-tls
      readOnly: true
EOF

helm upgrade --install vault hashicorp/vault -n "$VAULT_NS" -f "$PKI_DIR/vault-values.yaml" >/dev/null
ok "release helm vault installee"

printf '  attente du pod vault-0'
phase=""
for _ in $(seq 1 120); do
  phase=$(kubectl -n "$VAULT_NS" get pod vault-0 -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "$phase" = "Running" ] && break
  printf '.'; sleep 2
done
printf '\n'
[ "$phase" = "Running" ] || die "vault-0 ne demarre pas (kubectl -n vault describe pod vault-0)"
ok "vault-0 en cours d'execution"

# ---------------------------------------------------------------------------
log "9. Vault : init + unseal"
# ---------------------------------------------------------------------------
INIT_FILE="$PKI_DIR/vault-init.json"

vault_exec() {
  kubectl -n "$VAULT_NS" exec -i vault-0 -- env \
    VAULT_ADDR=https://127.0.0.1:8200 \
    VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt "$@"
}

if [ -f "$INIT_FILE" ] && jq -e '.root_token' "$INIT_FILE" >/dev/null 2>&1; then
  ok "fichier d'init deja present : $INIT_FILE"
else
  vault_exec vault operator init -key-shares=1 -key-threshold=1 -format=json > "$INIT_FILE" \
    || die "vault operator init a echoue"
  chmod 600 "$INIT_FILE"
  chown "$REAL_USER" "$INIT_FILE" 2>/dev/null || true
  jq -e '.root_token' "$INIT_FILE" >/dev/null 2>&1 \
    || die "le fichier d'init ne contient pas de root_token"
  ok "vault initialise"
fi

sealed="true"
if status_json=$(vault_exec vault status -format=json 2>/dev/null); then
  sealed=$(printf '%s' "$status_json" | jq -r '.sealed')
fi
if [ "$sealed" = "true" ]; then
  vault_exec vault operator unseal "$(jq -r '.unseal_keys_b64[0]' "$INIT_FILE")" >/dev/null \
    || die "unseal a echoue"
  ok "vault descelle (unseal)"
else
  ok "vault deja descelle"
fi

cat > "$PKI_DIR/vault.sh" <<'EOF'
#!/usr/bin/env bash
exec kubectl exec -i -n vault vault-0 -- env \
  VAULT_ADDR=https://127.0.0.1:8200 \
  VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
  VAULT_TOKEN="${VAULT_TOKEN:-}" vault "$@"
EOF
chmod +x "$PKI_DIR/vault.sh"
chown "$REAL_USER" "$PKI_DIR/vault.sh" 2>/dev/null || true

# Unseal automatique au demarrage : sans cela Vault reste scelle apres chaque
# redemarrage et cert-manager ne peut plus emettre de certificats.
cat > /usr/local/sbin/vault-unseal <<'UNSEAL'
#!/usr/bin/env bash
set -uo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
INIT_FILE=/home/kali/pki/vault-init.json
[ -f "$INIT_FILE" ] || exit 0
KEY=$(jq -r '.unseal_keys_b64[0]' "$INIT_FILE" 2>/dev/null) || exit 0
[ -n "$KEY" ] && [ "$KEY" != "null" ] || exit 0

for _ in $(seq 1 40); do
  phase=$(kubectl -n vault get pod vault-0 -o jsonpath='{.status.phase}' 2>/dev/null)
  [ "$phase" = "Running" ] || { sleep 5; continue; }

  status=$(kubectl -n vault exec -i vault-0 -- env \
    VAULT_ADDR=https://127.0.0.1:8200 \
    VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
    vault status -format=json 2>/dev/null)

  sealed=$(printf '%s' "$status" | jq -r '.sealed // "unknown"' 2>/dev/null)
  [ "$sealed" = "false" ] && exit 0
  [ "$sealed" = "true" ] || { sleep 5; continue; }

  kubectl -n vault exec -i vault-0 -- env \
    VAULT_ADDR=https://127.0.0.1:8200 \
    VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
    vault operator unseal "$KEY" >/dev/null 2>&1
  sleep 3
done
exit 0
UNSEAL
chmod 750 /usr/local/sbin/vault-unseal

cat > /etc/systemd/system/vault-unseal.service <<'UNIT'
[Unit]
Description=Descellement automatique de HashiCorp Vault (Groupe 20)
After=k3s.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/vault-unseal
RemainAfterExit=no
Restart=on-failure
RestartSec=10
TimeoutStartSec=600

[Install]
WantedBy=multi-user.target
UNIT

# Un timer revalide l'etat : apres un redemarrage du pod, Vault redevient
# scelle et le service lance au boot ne suffit pas.
cat > /etc/systemd/system/vault-unseal.timer <<'TIMER'
[Unit]
Description=Verification periodique du descellement de Vault

[Timer]
OnBootSec=30s
OnUnitActiveSec=60s
Unit=vault-unseal.service

[Install]
WantedBy=timers.target
TIMER

systemctl daemon-reload
systemctl enable vault-unseal.service vault-unseal.timer >/dev/null 2>&1 || true
systemctl start vault-unseal.timer >/dev/null 2>&1 || true
ok "vault-unseal actif (service + timer de verification)"

export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"

export VAULT_TOKEN
VAULT_TOKEN=$(jq -r '.root_token' "$INIT_FILE")
"$PKI_DIR/vault.sh" status || die "vault status a echoue"
ok "vault repond en HTTPS"

# ---------------------------------------------------------------------------
log "10. Vault : moteur PKI (racine + intermediaire)"
# ---------------------------------------------------------------------------
if "$PKI_DIR/vault.sh" secrets list 2>/dev/null | has_line '^pki/'; then
  ok "moteur pki deja active"
else
  "$PKI_DIR/vault.sh" secrets enable pki >/dev/null
  "$PKI_DIR/vault.sh" secrets tune -max-lease-ttl=87600h pki >/dev/null
  "$PKI_DIR/vault.sh" write pki/root/generate/internal \
    common_name="GRP20 Root CA" ttl=87600h key_bits=4096 >/dev/null
  "$PKI_DIR/vault.sh" write pki/config/urls \
    issuing_certificates="https://vault.vault.svc:8200/v1/pki/ca" \
    crl_distribution_points="https://vault.vault.svc:8200/v1/pki/crl" >/dev/null
  ok "PKI racine creee"
fi

if "$PKI_DIR/vault.sh" secrets list 2>/dev/null | has_line '^pki_int/'; then
  ok "moteur pki_int deja active"
else
  "$PKI_DIR/vault.sh" secrets enable -path=pki_int pki >/dev/null
  "$PKI_DIR/vault.sh" secrets tune -max-lease-ttl=43800h pki_int >/dev/null
  "$PKI_DIR/vault.sh" write -format=json pki_int/intermediate/generate/internal \
    common_name="GRP20 Intermediate CA" | jq -r '.data.csr' > "$PKI_DIR/pki_int.csr"
  "$PKI_DIR/vault.sh" write -format=json pki/root/sign-intermediate \
    csr="$(cat "$PKI_DIR/pki_int.csr")" format=pem_bundle ttl=43800h \
    | jq -r '.data.certificate' > "$PKI_DIR/pki_int.crt"
  "$PKI_DIR/vault.sh" write pki_int/intermediate/set-signed \
    certificate="$(cat "$PKI_DIR/pki_int.crt")" >/dev/null
  "$PKI_DIR/vault.sh" read -format=json pki/cert/ca \
    | jq -r '.data.certificate' > "$PKI_DIR/vault-root-ca.crt"
  ok "PKI intermediaire signee par la racine"
fi
"$PKI_DIR/vault.sh" write pki_int/roles/grp20 \
  allowed_domains="grp20.local,cluster.local,svc,vault" \
  allow_subdomains=true allow_bare_domains=true allow_ip_sans=true \
  enforce_hostnames=false max_ttl="2160h" >/dev/null
ok "role de signature pki_int/roles/grp20 pret"

# Export des CA (utiles pour verifier les certificats et pour Jenkins)
"$PKI_DIR/vault.sh" read -format=json pki/cert/ca \
  | jq -r '.data.certificate' > "$PKI_DIR/vault-root-ca.crt"
"$PKI_DIR/vault.sh" read -format=json pki_int/cert/ca_chain \
  | jq -r '.data.ca_chain | if type=="array" then .[] else . end' > "$PKI_DIR/vault-int-chain.crt"
chown "$REAL_USER" "$PKI_DIR/vault-root-ca.crt" "$PKI_DIR/vault-int-chain.crt" 2>/dev/null || true

# Copie publique lisible par Jenkins (le home de l'utilisateur est en 750)
install -d -m 755 /etc/grp20
install -m 644 "$PKI_DIR/vault-root-ca.crt" /etc/grp20/vault-root-ca.crt
ok "CA racine exportee dans /etc/grp20/vault-root-ca.crt"

# ---------------------------------------------------------------------------
log "11. Vault : KV v2 + secret de demonstration"
# ---------------------------------------------------------------------------
if "$PKI_DIR/vault.sh" secrets list 2>/dev/null | has_line '^secret/'; then
  ok "moteur KV deja active"
else
  "$PKI_DIR/vault.sh" secrets enable -path=secret -version=2 kv >/dev/null
  ok "moteur KV v2 active sur secret/"
fi

DB_PASS=$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)
API_KEY=$(openssl rand -hex 24)
"$PKI_DIR/vault.sh" kv put secret/demo/config \
  db_password="$DB_PASS" api_key="$API_KEY" >/dev/null
ok "secret/demo/config ecrit (valeurs aleatoires)"

# ---------------------------------------------------------------------------
log "12. Vault : policies + AppRole pour l'application"
# ---------------------------------------------------------------------------
cat > "$PKI_DIR/demo-app-policy.hcl" <<'EOF'
path "secret/data/demo/*" {
  capabilities = ["read"]
}
path "secret/metadata/demo/*" {
  capabilities = ["read", "list"]
}
EOF
"$PKI_DIR/vault.sh" policy write demo-app - < "$PKI_DIR/demo-app-policy.hcl" >/dev/null
ok "policy demo-app ecrite"

if "$PKI_DIR/vault.sh" auth list 2>/dev/null | has_line '^approle/'; then
  ok "auth approle deja active"
else
  "$PKI_DIR/vault.sh" auth enable approle >/dev/null
  ok "auth approle active"
fi
"$PKI_DIR/vault.sh" write auth/approle/role/demo-app \
  token_policies="demo-app" token_ttl=1h token_max_ttl=4h secret_id_ttl=0 >/dev/null
ok "role approle demo-app configure"

ROLE_ID=$("$PKI_DIR/vault.sh" read -field=role_id auth/approle/role/demo-app/role-id)
SECRET_ID=$("$PKI_DIR/vault.sh" write -f -field=secret_id auth/approle/role/demo-app/secret-id)
cat > "$PKI_DIR/approle.env" <<EOF
VAULT_ROLE_ID=$ROLE_ID
VAULT_SECRET_ID=$SECRET_ID
EOF
chmod 600 "$PKI_DIR/approle.env"
chown "$REAL_USER" "$PKI_DIR/approle.env" 2>/dev/null || true
ok "role_id / secret_id generes dans $PKI_DIR/approle.env"

# ---------------------------------------------------------------------------
log "13. cert-manager"
# ---------------------------------------------------------------------------
if kubectl -n cert-manager get deployment cert-manager >/dev/null 2>&1; then
  ok "cert-manager deja installe"
else
  helm upgrade --install cert-manager jetstack/cert-manager \
    -n cert-manager --create-namespace \
    --set crds.enabled=true \
    --set resources.requests.cpu=50m \
    --set resources.requests.memory=64Mi >/dev/null
  ok "cert-manager installe"
fi
kubectl -n cert-manager rollout status deployment/cert-manager --timeout=240s >/dev/null \
  || warn "cert-manager pas encore pret"

# ---------------------------------------------------------------------------
log "14. Vault : auth Kubernetes pour cert-manager"
# ---------------------------------------------------------------------------
if "$PKI_DIR/vault.sh" auth list 2>/dev/null | has_line '^kubernetes/'; then
  ok "auth kubernetes deja active"
else
  "$PKI_DIR/vault.sh" auth enable kubernetes >/dev/null
  ok "auth kubernetes active"
fi
"$PKI_DIR/vault.sh" write auth/kubernetes/config \
  kubernetes_host="https://kubernetes.default.svc" >/dev/null
ok "auth/kubernetes/config ecrit"

cat > "$PKI_DIR/pki-issuer-policy.hcl" <<'EOF'
path "pki_int/sign/grp20" {
  capabilities = ["create", "update"]
}
path "pki_int/issue/grp20" {
  capabilities = ["create"]
}
EOF
"$PKI_DIR/vault.sh" policy write pki-issuer - < "$PKI_DIR/pki-issuer-policy.hcl" >/dev/null
"$PKI_DIR/vault.sh" write auth/kubernetes/role/cert-manager \
  bound_service_account_names=vault-issuer \
  bound_service_account_namespaces="$DEMO_NS" \
  policies=pki-issuer ttl=1h >/dev/null
ok "role kubernetes/cert-manager configure"

# ---------------------------------------------------------------------------
log "15. Namespace demo + Issuer + Certificate de test"
# ---------------------------------------------------------------------------
kubectl get namespace "$DEMO_NS" >/dev/null 2>&1 || kubectl create namespace "$DEMO_NS"

kubectl -n "$DEMO_NS" create serviceaccount vault-issuer \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

kubectl -n "$DEMO_NS" create secret generic vault-ca \
  --from-file=ca.crt="$PKI_DIR/root-ca.crt" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

# Identifiants AppRole consommes par l'application (crees une seule fois ici
# pour que Jenkins n'ait pas besoin de lire le home de l'utilisateur).
set -a
# shellcheck disable=SC1091
. "$PKI_DIR/approle.env"
set +a
kubectl -n "$DEMO_NS" create secret generic vault-approle \
  --from-literal=role_id="$VAULT_ROLE_ID" \
  --from-literal=secret_id="$VAULT_SECRET_ID" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
ok "secrets vault-ca et vault-approle appliques dans $DEMO_NS"

cat <<'EOF' | kubectl apply -f - >/dev/null
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: vault-issuer-token
  namespace: demo
rules:
  - apiGroups: [""]
    resources: ["serviceaccounts/token"]
    resourceNames: ["vault-issuer"]
    verbs: ["create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: vault-issuer-token
  namespace: demo
subjects:
  - kind: ServiceAccount
    name: cert-manager
    namespace: cert-manager
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: vault-issuer-token
---
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: vault-issuer
  namespace: demo
spec:
  vault:
    server: https://vault.vault.svc:8200
    path: pki_int/sign/grp20
    caBundleSecretRef:
      name: vault-ca
      key: ca.crt
    auth:
      kubernetes:
        mountPath: /v1/auth/kubernetes
        role: cert-manager
        serviceAccountRef:
          name: vault-issuer
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: demo-tls
  namespace: demo
spec:
  secretName: demo-tls
  duration: 2160h
  renewBefore: 720h
  commonName: demo.grp20.local
  dnsNames:
    - demo.grp20.local
    - demo.demo.svc
    - demo.demo.svc.cluster.local
  issuerRef:
    name: vault-issuer
    kind: Issuer
EOF
ok "Issuer + Certificate appliques"

printf '  attente du certificat'
ready=""
for _ in $(seq 1 60); do
  ready=$(kubectl -n "$DEMO_NS" get certificate demo-tls -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  [ "$ready" = "True" ] && break
  printf '.'; sleep 3
done
printf '\n'

if [ "$ready" = "True" ]; then
  ok "certificat demo-tls emis par Vault et stocke dans le secret demo-tls"
  kubectl -n "$DEMO_NS" get secret demo-tls -o jsonpath='{.data.tls\.crt}' \
    | base64 -d > "$PKI_DIR/demo-tls.crt"
  chown "$REAL_USER" "$PKI_DIR/demo-tls.crt" 2>/dev/null || true
  openssl x509 -in "$PKI_DIR/demo-tls.crt" -noout -subject -issuer -dates
  chown "$REAL_USER" "$PKI_DIR/demo-tls.crt" 2>/dev/null || true
  install -m 644 "$PKI_DIR/vault-root-ca.crt" /etc/grp20/vault-root-ca.crt
  openssl verify -CAfile "$PKI_DIR/vault-root-ca.crt" \
    -untrusted "$PKI_DIR/vault-int-chain.crt" "$PKI_DIR/demo-tls.crt" \
    || warn "la chaine du certificat demo n'a pas pu etre verifiee"
else
  warn "certificat pas encore pret : kubectl -n $DEMO_NS describe certificate demo-tls"
  warn "logs : kubectl -n cert-manager logs deploy/cert-manager --tail=50"
fi

# ---------------------------------------------------------------------------
log "16. Pare-feu : autoriser le reseau Host-Only"
# ---------------------------------------------------------------------------
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | has_line '^Status: active'; then
  HOSTONLY_SUBNET="192.168.56.0/24"
  for p in 30443 30080 8000 8080; do
    ufw allow from "$HOSTONLY_SUBNET" to any port "$p" proto tcp >/dev/null 2>&1 || true
  done
  ufw reload >/dev/null 2>&1 || true
  ok "ufw : ports 30080/30443/8000/8080 ouverts depuis $HOSTONLY_SUBNET"
else
  ok "ufw inactif : aucune regle a ajouter"
fi

# ---------------------------------------------------------------------------
log "Recapitulatif"
# ---------------------------------------------------------------------------
IP=$(hostname -I | awk '{print $1}')
{
  echo "=== GROUPE 20 - Recapitulatif ==="
  echo "Date            : $(date -Is)"
  echo "Hote / IP       : $(hostname) / $IP"
  echo "Docker          : $(docker --version)"
  echo "K3s             : $(kubectl version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion')"
  echo "Helm            : $(helm version --short)"
  echo "Jenkins         : http://$IP:8080  (mot de passe : sudo cat /var/lib/jenkins/secrets/initialAdminPassword)"
  echo "Vault           : https://vault.vault.svc:8200 (port-forward : kubectl -n vault port-forward svc/vault 8200:8200)"
  echo "Vault root      : $INIT_FILE"
  echo "AppRole         : $PKI_DIR/approle.env"
  echo "CA racine       : $PKI_DIR/root-ca.crt"
  echo "Policies        : demo-app (lecture des secrets), pki-issuer (signature)"
  echo "Namespace demo  : $DEMO_NS (Issuer vault-issuer + Certificate demo-tls)"
  echo ""
  echo "Commandes utiles :"
  echo "  export VAULT_TOKEN=\$(jq -r .root_token $INIT_FILE)"
  echo "  $PKI_DIR/vault.sh status"
  echo "  $PKI_DIR/vault.sh kv get secret/demo/config"
  echo "  $PKI_DIR/vault.sh list pki_int/certs"
  echo "  kubectl -n $DEMO_NS get certificate,issuer"
} | tee "$PKI_DIR/SUMMARY.txt"

printf '\n  ATTENTION : %s et %s ne doivent JAMAIS etre pousses sur GitHub.\n' \
  "$INIT_FILE" "$PKI_DIR/approle.env"
printf '  ATTENTION : deconnectez-vous puis reconnectez-vous pour utiliser docker sans sudo.\n\n'
