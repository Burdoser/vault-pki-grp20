#!/usr/bin/env bash
# Prepare le depot Git local, les identifiants et le job Jenkins du groupe 20.
#
#   sudo bash setup-jenkins.sh <dockerhub_user> <dockerhub_token> [git_url] [git_branch]
#
# Exemple :
#   sudo bash setup-jenkins.sh youssef abcdef12-3456-... 
#
# Sans argument Docker Hub, le job est cree mais l'etape "Push Docker Hub"
# doit etre desactivee (parametre PUSH=false) ou l'identifiant cree a la main.

set -euo pipefail

REPO_DIR="/opt/grp20"
JENKINS_HOME_DIR="/var/lib/jenkins"
SRC_DIR="${SRC_DIR:-$(cd "$(dirname "$0")" && pwd)}"
DH_USER="${1:-}"
DH_TOKEN="${2:-}"
GIT_URL="${3:-${GIT_URL:-file:///opt/grp20}}"
GIT_BRANCH="${4:-${GIT_BRANCH:-*/master}}"
GITHUB_USER="${GITHUB_USER:-}"
GITHUB_TOKEN="${GITHUB_TOKEN:-}"

PROJECT_FILES=(
  "app/app.py"
  "app/Dockerfile"
  "app/requirements.txt"
  "k8s/app.yaml"
  "Jenkinsfile"
  "README.md"
  "CONTRIBUTING.md"
  ".gitignore"
  ".gitattributes"
  "setup-all.sh"
  "deploy-app.sh"
  "setup-jenkins.sh"
  "test-demo.sh"
)

echo "==> 1. Depot Git local dans $REPO_DIR"
rm -rf "$REPO_DIR"
mkdir -p "$REPO_DIR"

for f in "${PROJECT_FILES[@]}"; do
  if [ -f "$SRC_DIR/$f" ]; then
    mkdir -p "$REPO_DIR/$(dirname "$f")"
    cp "$SRC_DIR/$f" "$REPO_DIR/$f"
  else
    echo "  [!!] fichier absent, ignore : $f"
  fi
done

git config --global --add safe.directory "$REPO_DIR" 2>/dev/null || true
chown -R jenkins:jenkins "$REPO_DIR"

if [ "${GIT_URL#file://}" != "$GIT_URL" ]; then
  echo "==> 1. Depot Git local dans $REPO_DIR"

  for f in "${PROJECT_FILES[@]}"; do
    if [ -f "$SRC_DIR/$f" ]; then
      mkdir -p "$REPO_DIR/$(dirname "$f")"
      cp "$SRC_DIR/$f" "$REPO_DIR/$f"
    else
      echo "  [!!] fichier absent, ignore : $f"
    fi
  done

  git config --global --add safe.directory "$REPO_DIR" 2>/dev/null || true
  chown -R jenkins:jenkins "$REPO_DIR"

  sudo -u jenkins git -C "$REPO_DIR" init -q -b "${GIT_BRANCH#\*/}"
  sudo -u jenkins git -C "$REPO_DIR" config user.email "grp20@local"
  sudo -u jenkins git -C "$REPO_DIR" config user.name "Groupe 20"
  sudo -u jenkins git -C "$REPO_DIR" add -A
  sudo -u jenkins git -C "$REPO_DIR" commit -q -m "Groupe 20 : infrastructure Vault + cert-manager + pipeline Jenkins"
  echo "  fichiers versionnes : $(sudo -u jenkins git -C "$REPO_DIR" ls-files | wc -l)"
  echo "  commits             : $(sudo -u jenkins git -C "$REPO_DIR" rev-list --count HEAD)"
else
  echo "==> 1. Depot distant GitHub : $GIT_URL ($GIT_BRANCH)"
  echo "  (le depot local $REPO_DIR n'est pas utilise)"
fi

echo "==> 2. Configuration Jenkins (identifiants + job)"
install -d -m 750 -o root -g jenkins /etc/grp20
cat > /etc/grp20/jenkins-secrets.env <<ENVEOF
# Genere par setup-jenkins.sh - ne pas commiter
DOCKERHUB_USER=${DH_USER}
DOCKERHUB_TOKEN=${DH_TOKEN}
GITHUB_USER=${GITHUB_USER}
GITHUB_TOKEN=${GITHUB_TOKEN}
GIT_URL=${GIT_URL}
GIT_BRANCH=${GIT_BRANCH}
ENVEOF
chown root:jenkins /etc/grp20/jenkins-secrets.env
chmod 640 /etc/grp20/jenkins-secrets.env

install -d -m 755 "$JENKINS_HOME_DIR/init.groovy.d"
if [ -f "$SRC_DIR/jenkins/init.groovy.d/10-grp20.groovy" ]; then
  install -m 644 -o jenkins -g jenkins \
    "$SRC_DIR/jenkins/init.groovy.d/10-grp20.groovy" \
    "$JENKINS_HOME_DIR/init.groovy.d/10-grp20.groovy"
  echo "  script d'initialisation installe"
else
  echo "  [!!] jenkins/init.groovy.d/10-grp20.groovy introuvable"
fi

echo "==> 3. Redemarrage de Jenkins"
systemctl restart jenkins
for _ in $(seq 1 80); do
  if curl -fsS -o /dev/null http://127.0.0.1:8080/login 2>/dev/null; then break; fi
  sleep 3
done
echo "  jenkins : $(systemctl is-active jenkins)"

echo "==> 4. Verification"
grep -E 'credential|job ' /var/log/jenkins/jenkins.log 2>/dev/null | tail -5 || true
ls "$JENKINS_HOME_DIR/jobs" 2>/dev/null | sed 's/^/  job : /'

IP=$(hostname -I | awk '{print $1}')
echo
echo "==> Termine"
echo "  Jenkins : http://$IP:8080"
echo "  Job     : grp20-vault-demo"
echo "  Depot   : $REPO_DIR (${GIT_BRANCH})"
if [ -z "$DH_USER" ]; then
  echo
  echo "  [!!] Aucun identifiant Docker Hub : relancer avec"
  echo "       sudo bash setup-jenkins.sh <user> <token>"
fi
