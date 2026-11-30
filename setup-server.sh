#!/usr/bin/env bash
#
# Groupe 20 - Infrastructure de gestion centralisee des secrets et des certificats
# HashiCorp Vault + OpenSSL + cert-manager
#
# A executer sur la VM Serveur (Ubuntu Server), en tant qu'utilisateur normal
# disposant de sudo :
#
#     bash setup-server.sh
#
# Le script est idempotent : on peut le relancer sans casser l'existant.

set -euo pipefail

PKI_DIR="$HOME/pki"
K3S_CHANNEL="v1.35"
VAULT_NS="vault"
VAULT_RELEASE="vault"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m  [ok]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  [!!] %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m  [xx] %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" -ne 0 ] || die "Ne pas lancer en root. Lancer avec votre utilisateur normal (le script utilise sudo)."
command -v sudo >/dev/null || die "sudo introuvable"
sudo -v || die "sudo a echoue"

# ---------------------------------------------------------------------------
log "0. Paquets de base"
# ---------------------------------------------------------------------------
sudo apt-get update -y
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
  curl ca-certificates gnupg jq openssl git make unzip wget htop
sudo timedatectl set-timezone Africa/Tunis >/dev/null 2>&1 || true
sudo timedatectl set-ntp true >/dev/null 2>&1 || true
ok "paquets de base installes"

# ---------------------------------------------------------------------------
log "0b. Nettoyage disque"
# ---------------------------------------------------------------------------
sudo apt-get clean >/dev/null 2>&1 || true
sudo journalctl --vacuum-size=50M >/dev/null 2>&1 || true
sudo rm -rf /var/cache/apt/archives/*.deb >/dev/null 2>&1 || true
if command -v snap >/dev/null 2>&1; then
  snap list --all 2>/dev/null | awk '/disabled/{print $1, $3}' | while read -r name rev; do
    sudo snap remove --purge "$name" --revision="$rev" >/dev/null 2>&1 || true
  done
fi
FREE_MB=$(df -Pm / | awk 'NR==2{print $4}')
ok "espace libre sur / : ${FREE_MB} Mo"
if [ "$FREE_MB" -lt 1200 ]; then
  warn "moins de 1,2 Go libres : Vault et cert-manager risquent de ne pas tenir"
  warn "agrandir le disque de la VM (VMware : Settings > Hard Disk > Expand)"
fi

# ---------------------------------------------------------------------------
log "1. Docker"
# ---------------------------------------------------------------------------
if command -v docker >/dev/null 2>&1; then
  ok "docker deja installe : $(docker --version)"
else
  sudo install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    | sudo gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
  sudo chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update -y
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
    docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  sudo systemctl enable --now docker
  ok "docker installe : $(docker --version)"
fi
sudo usermod -aG docker "$USER" >/dev/null 2>&1 || true
sudo systemctl is-active --quiet docker || die "le service docker ne tourne pas"

# ---------------------------------------------------------------------------
log "2. K3s + kubectl"
# ---------------------------------------------------------------------------
if sudo test -f /etc/rancher/k3s/k3s.yaml; then
  ok "k3s deja installe"
else
  curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL="$K3S_CHANNEL" sh -s - --write-kubeconfig-mode 644
  ok "k3s installe"
fi
sudo ln -sf /usr/local/bin/k3s /usr/local/bin/kubectl

if ! kubectl get nodes >/dev/null 2>&1; then
  export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
fi

printf '  attente du noeud Ready'
for _ in $(seq 1 60); do
  if kubectl get nodes 2>/dev/null | grep -q ' Ready '; then break; fi
  printf '.'
  sleep 2
done
printf '\n'
kubectl get nodes -o wide || die "le noeud k3s n'est pas pret"
ok "cluster k3s operationnel"

# ---------------------------------------------------------------------------
log "3. Helm + depots"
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
log "4. Jenkins"
# ---------------------------------------------------------------------------
if systemctl list-unit-files 2>/dev/null | grep -q '^jenkins\.service'; then
  ok "jenkins deja installe"
else
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y fontconfig openjdk-21-jre
  sudo mkdir -p /etc/apt/keyrings
  sudo wget -qO /etc/apt/keyrings/jenkins-keyring.asc \
    https://pkg.jenkins.io/debian-stable/jenkins.io-2023.key
  echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
    | sudo tee /etc/apt/sources.list.d/jenkins.list >/dev/null
  sudo apt-get update -y
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y jenkins
  ok "jenkins installe"
fi
sudo usermod -aG docker jenkins >/dev/null 2>&1 || true
sudo systemctl enable --now jenkins >/dev/null 2>&1 || true
sudo systemctl is-active --quiet jenkins || die "jenkins ne demarre pas"
ok "jenkins actif sur le port 8080"

# ---------------------------------------------------------------------------
log "5. Acces Jenkins -> K3s"
# ---------------------------------------------------------------------------
sudo mkdir -p /var/lib/jenkins/.kube
sudo cp /etc/rancher/k3s/k3s.yaml /var/lib/jenkins/.kube/config
sudo chown -R jenkins:jenkins /var/lib/jenkins/.kube
sudo chmod 600 /var/lib/jenkins/.kube/config
if sudo -u jenkins /usr/local/bin/kubectl get nodes >/dev/null 2>&1; then
  ok "jenkins peut interroger le cluster"
else
  warn "jenkins n'arrive pas encore a interroger le cluster (voir /var/lib/jenkins/.kube/config)"
fi

# ---------------------------------------------------------------------------
log "6. OpenSSL : CA racine + certificat serveur Vault"
# ---------------------------------------------------------------------------
mkdir -p "$PKI_DIR"
cd "$PKI_DIR"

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
log "7. Vault (TLS) via Helm"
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
  extraVolumes:
    - type: secret
      name: vault-tls
      path: vault-tls
EOF

helm upgrade --install "$VAULT_RELEASE" hashicorp/vault -n "$VAULT_NS" -f "$PKI_DIR/vault-values.yaml" >/dev/null
ok "release helm vault installee"

printf '  attente du pod vault-0'
phase=""
for _ in $(seq 1 90); do
  phase=$(kubectl -n "$VAULT_NS" get pod vault-0 -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "$phase" = "Running" ] && break
  printf '.'
  sleep 2
done
printf '\n'
[ "$phase" = "Running" ] || die "vault-0 ne demarre pas (kubectl -n vault describe pod vault-0)"
ok "vault-0 en cours d'execution"

# ---------------------------------------------------------------------------
log "8. Vault : init + unseal"
# ---------------------------------------------------------------------------
INIT_FILE="$PKI_DIR/vault-init.json"

vault_exec() {
  kubectl -n "$VAULT_NS" exec -i vault-0 -- env \
    VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
    VAULT_ADDR=https://127.0.0.1:8200 "$@"
}

if [ -f "$INIT_FILE" ] && jq -e '.root_token' "$INIT_FILE" >/dev/null 2>&1; then
  ok "fichier d'init deja present : $INIT_FILE"
else
  vault_exec vault operator init -key-shares=1 -key-threshold=1 -format=json > "$INIT_FILE" \
    || die "vault operator init a echoue"
  chmod 600 "$INIT_FILE"
  jq -e '.root_token' "$INIT_FILE" >/dev/null 2>&1 \
    || die "le fichier d'init ne contient pas de root_token"
  ok "vault initialise, cles sauvegardees dans $INIT_FILE"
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
  VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt \
  VAULT_TOKEN="${VAULT_TOKEN:-}" vault "$@"
EOF
chmod +x "$PKI_DIR/vault.sh"

"$PKI_DIR/vault.sh" status || die "vault status a echoue"
ok "vault repond en HTTPS"

# ---------------------------------------------------------------------------
log "9. cert-manager"
# ---------------------------------------------------------------------------
if kubectl get namespace cert-manager >/dev/null 2>&1 \
   && kubectl -n cert-manager get deployment cert-manager >/dev/null 2>&1; then
  ok "cert-manager deja installe"
else
  helm upgrade --install cert-manager jetstack/cert-manager \
    -n cert-manager --create-namespace \
    --set crds.enabled=true >/dev/null
  ok "cert-manager installe"
fi
kubectl -n cert-manager rollout status deployment/cert-manager --timeout=180s >/dev/null \
  || warn "cert-manager pas encore pret (verifier kubectl -n cert-manager get pods)"

# ---------------------------------------------------------------------------
log "Recapitulatif"
# ---------------------------------------------------------------------------
IP=$(hostname -I | awk '{print $1}')
printf '  Docker        : %s\n' "$(docker --version)"
printf '  K3s           : %s\n' "$(kubectl version -o json 2>/dev/null | jq -r '.serverVersion.gitVersion' 2>/dev/null || echo '?')"
printf '  Helm          : %s\n' "$(helm version --short)"
printf '  Jenkins       : http://%s:8080\n' "$IP"
printf '  Vault (UI)    : kubectl -n vault port-forward svc/vault 8200:8200  ->  https://localhost:8200\n'
printf '  Fichiers PKI  : %s\n' "$PKI_DIR"
printf '  Root token    : jq -r .root_token %s\n' "$INIT_FILE"
printf '\n  Prochaines etapes :\n'
printf '    export VAULT_TOKEN=$(jq -r .root_token %s)\n' "$INIT_FILE"
printf '    %s/ vault.sh secrets enable pki\n' "$PKI_DIR"
printf '    mot de passe Jenkins initial : sudo cat /var/lib/jenkins/secrets/initialAdminPassword\n'
printf '\n  ATTENTION : deconnectez-vous puis reconnectez-vous pour utiliser docker sans sudo.\n'
printf '  ATTENTION : %s ne doit JAMAIS etre pousse sur GitHub.\n\n' "$INIT_FILE"
