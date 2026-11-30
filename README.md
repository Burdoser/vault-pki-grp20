# Groupe 20 — Infrastructure de gestion centralisée des secrets et des certificats

**HashiCorp Vault + OpenSSL + cert-manager**, déployés sur Kubernetes (K3s) avec un pipeline CI/CD Jenkins.

Projet cloud avancé — Axe 3 (Sécurité des infrastructures et DevSecOps), sujet n°20.

---

## 1. Objectif

Mettre en place une infrastructure capable de :

- stocker des **secrets** de façon centralisée (moteur KV v2 de Vault) ;
- **émettre et renouveler automatiquement** des certificats TLS (PKI de Vault + cert-manager) ;
- garantir un **contrôle d'accès** par politiques (AppRole, auth Kubernetes) ;
- **tracer** tous les accès (audit log Vault) ;
- livrer tout cela via un **pipeline CI/CD** (GitHub → Jenkins → Docker Hub → K3s).

---

## 2. Architecture

```
                 PC Windows 11 (hôte)
                 hyperviseur + administration
                           |
           +---------------+---------------+
           |                               |
   VM Client (Ubuntu)              VM Serveur (Ubuntu)
   2 vCPU / 4 Go / 20 Go           4 vCPU / 8 Go / 50 Go
   tests, curl, openssl            K3s + Vault + cert-manager
   navigateur                      Jenkins + Docker
   .101                            .102
           |                               |
           +-------- Host-Only ------------+
                  192.168.56.0/24
           +-------- NAT (Internet) -------+
```

Deux réseaux sont nécessaires : **NAT** pour les mises à jour, Docker Hub et
GitHub, et **Host-Only** pour la communication isolée client ↔ serveur.

Répartition des adresses : client `192.168.56.101`, serveur `192.168.56.102`.
L'ingress applicatif est publié sur le port NodePort **30443** et Jenkins sur
**8080**.

Sur la VM Serveur :

| Composant | Rôle |
|---|---|
| **K3s** | Distribution Kubernetes légère (cluster mono-nœud) |
| **Vault** | Coffre de secrets + autorité de certification (PKI) |
| **cert-manager** | Demande et renouvelle les certificats auprès de Vault |
| **Traefik** | Ingress controller (fourni par K3s) |
| **Jenkins** | Orchestration du pipeline CI/CD |
| **Docker** | Construction et publication des images |
| **OpenSSL** | Création de la CA racine et vérification des chaînes |

---

## 3. Chaîne de confiance des certificats

```
GRP20 Root CA                (OpenSSL, hors ligne, 10 ans)
      |
      +-- GRP20 Root CA        (Vault pki/ — racine interne, 10 ans)
              |
              +-- GRP20 Intermediate CA   (Vault pki_int/, 5 ans)
                      |
                      +-- app.grp20.local  (cert-manager, 90 jours, renouvelé à 60 j)
                      +-- demo.grp20.local (cert-manager, 90 jours)
```

Deux racines coexistent volontairement :

- la **racine OpenSSL** protège le canal TLS de l'API Vault (secret `vault-tls`) ;
- la **racine interne de Vault** signe les certificats applicatifs via l'intermédiaire.

---

## 4. Structure du dépôt

```
.
├── app/                     Application de démonstration
│   ├── app.py               Flask : lit un secret Vault, expose /secret et /pki
│   ├── Dockerfile           Image non-root, healthcheck
│   └── requirements.txt
├── k8s/
│   └── app.yaml             ConfigMap, Deployment, Service, Certificate, Ingress
├── jenkins/
│   └── init.groovy.d/
│       └── 10-grp20.groovy  Création des credentials et du job au démarrage
├── Jenkinsfile              Pipeline CI/CD (7 étapes)
├── setup-all.sh             Installation complète de la VM Serveur (idempotent)
├── setup-jenkins.sh         Credentials + job Jenkins (dépôt local ou GitHub)
├── deploy-app.sh            Déploiement manuel (sans Jenkins)
├── test-demo.sh             24 tests fonctionnels et de sécurité (serveur)
├── setup-client.sh          Préparation de la VM client (CA, /etc/hosts)
├── demo-client.sh           Démonstration TLS et HTTPS depuis le client
├── prepare-host-only.ps1    Ajout de l'adaptateur Host-Only aux deux VM
├── slides.md                Support de présentation (Marp, 18 pages)
├── slides.pdf               Version PDF prête à projeter
├── CONTRIBUTING.md          Convention de branches et de commits
├── run-setup.py             Lance setup-all.sh depuis le poste Windows
└── README.md
```

---

## 5. Installation

### 5.1 Prérequis

- VM Serveur Ubuntu 24.04/26.04, 4 vCPU, 6 Go RAM, **25 Go de disque minimum**
- Accès Internet (NAT) et accès SSH depuis la VM Client (Host-Only)
- Utilisateur avec `sudo`

### 5.2 Installation automatique

Copier le projet sur la VM puis :

```bash
chmod +x setup-all.sh
sudo bash setup-all.sh 2>&1 | tee ~/setup.log
```

Le script est **idempotent** : on peut le relancer sans casser l'existant. Il installe et configure :

| # | Étape |
|---|---|
| 0 | vérification de l'environnement, nettoyage disque, réparation des dépôts apt |
| 1 | paquets de base, agrandissement de la partition si de l'espace a été ajouté |
| 2 | Docker (+ utilisateur dans le groupe `docker`) |
| 3 | K3s + kubectl |
| 4 | Helm + dépôts `hashicorp` et `jetstack` |
| 5 | Jenkins (écoute sur `0.0.0.0:8080`) |
| 6 | accès Jenkins → K3s (kubeconfig + règle sudoers pour `k3s ctr images import`) |
| 7 | CA racine OpenSSL + certificat serveur Vault |
| 8 | Vault en HTTPS via Helm |
| 9 | `vault operator init` + unseal + service `vault-unseal` (descellement au démarrage) |
| 10 | PKI racine + PKI intermédiaire + rôle de signature + export des CA |
| 11 | KV v2 + secret de démonstration |
| 12 | politiques + AppRole `demo-app` |
| 13 | cert-manager |
| 14 | auth Kubernetes pour cert-manager |
| 15 | namespace `demo`, secrets `vault-ca`/`vault-approle`, Issuer, Certificate |

À la fin, le récapitulatif est écrit dans `~/pki/SUMMARY.txt`.

### 5.3 Depuis Windows (facultatif)

```powershell
python run-setup.py
```

Le script copie `setup-all.sh` par SFTP puis l'exécute avec `sudo` et affiche la sortie en direct.

### 5.4 Jenkins : identifiants et job

```bash
sudo bash setup-jenkins.sh marwen216 <token_dockerhub>
```

Compte Jenkins utilisé : `kali` / `grp20admin` (compte créé lors de l'assistant d'installation).

---

## 6. Utilisation

### 6.1 Vault

```bash
export VAULT_TOKEN=$(jq -r .root_token ~/pki/vault-init.json)
~/pki/vault.sh status
~/pki/vault.sh secrets list
~/pki/vault.sh kv get secret/demo/config
~/pki/vault.sh list pki_int/certs
~/pki/vault.sh audit list
```

Interface web (depuis le poste Windows) :

```bash
kubectl -n vault port-forward svc/vault 8200:8200
# puis https://localhost:8200 avec le root token
```

### 6.2 Application de démonstration

```bash
NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
NODE_PORT=$(kubectl -n kube-system get svc traefik -o jsonpath='{.spec.ports[?(@.name=="websecure")].nodePort}')

curl -s --cacert ~/pki/vault-root-ca.crt \
  --resolve app.grp20.local:$NODE_PORT:$NODE_IP \
  https://app.grp20.local:$NODE_PORT/secret
```

Endpoints :

| Chemin | Rôle |
|---|---|
| `/` | page HTML |
| `/healthz` | sonde de disponibilité |
| `/secret` | lit `secret/demo/config` via AppRole (valeurs masquées) |
| `/pki` | nombre de CA dans la chaîne intermédiaire |

### 6.3 Certificats

```bash
kubectl -n demo get certificate,issuer
kubectl -n demo describe certificate app-tls
```

---

## 7. Pipeline CI/CD

| Étape | Contenu |
|---|---|
| Checkout | récupération du dépôt, calcul du tag `<build>-<sha>` |
| Lint & tests | `py_compile` + analyse AST |
| Build image | `docker build` avec deux tags |
| Scan Trivy | rapport HIGH/CRITICAL (non bloquant) |
| Push Docker Hub | publication versionnée + `latest` |
| Deploy K3s | `kubectl apply` + `rollout status` |
| Vérification | certificat `Ready=True` + appel HTTPS réel |

### Identifiants Jenkins

| ID | Type | Contenu |
|---|---|---|
| `dockerhub-token` | Username with password | `marwen216` + Access Token Docker Hub |
| `github-token` | Username with password | `Burdoser` + token GitHub (Contents: Read and write) |

Créés automatiquement par `setup-jenkins.sh` :

```bash
GITHUB_USER=Burdoser GITHUB_TOKEN=<token_github> \
  sudo -E bash setup-jenkins.sh marwen216 <token_dockerhub> \
    https://github.com/Burdoser/vault-pki-grp20.git '*/main'
```

Le kubeconfig de Jenkins est installé dans `/var/lib/jenkins/.kube/config`.

---

## 7bis. Dépôt GitHub et mise en place du job

Dépôt : <https://github.com/Burdoser/vault-pki-grp20>

| Branche | Rôle |
|---|---|
| `main` | branche déployée par le pipeline |
| `develop` | intégration (fusionnée dans `main` par merge `--no-ff`) |

`setup-jenkins.sh` réalise trois choses :

1. si l'URL Git commence par `file://`, construit un dépôt local `/opt/grp20` ; sinon utilise le dépôt distant ;
2. écrit `/etc/grp20/jenkins-secrets.env` (identifiants Docker Hub et GitHub, URL et branche) en `root:jenkins 640` ;
3. installe `jenkins/init.groovy.d/10-grp20.groovy`, exécuté au démarrage de Jenkins, qui :
   - enregistre les credentials `dockerhub-token` et `github-token` ;
   - crée ou met à jour le job pipeline `grp20-vault-demo` branché sur `main`.

### Réglages système nécessaires

| Réglage | Fichier | Raison |
|---|---|---|
| `JENKINS_LISTEN_ADDRESS=0.0.0.0` | `/etc/systemd/system/jenkins.service.d/override.conf` | accès depuis la VM client |
| `JAVA_OPTS=... -Dhudson.plugins.git.GitSCM.ALLOW_LOCAL_CHECKOUT=true` | idem | nécessaire uniquement si l'URL Git est en `file://` |
| `jenkins ALL=(root) NOPASSWD: /usr/local/bin/k3s ctr images import -` | `/etc/sudoers.d/jenkins-k3s` | import de l'image locale quand `PUSH=false` |

### Lancement d'un build

Interface : `http://192.168.51.129:8080/job/grp20-vault-demo/` → *Build with Parameters*.

Ligne de commande (avec un jeton d'API Jenkins) :

```bash
curl -u "kali:<api_token>" -X POST \
  "http://127.0.0.1:8080/job/grp20-vault-demo/buildWithParameters?RUN_SCAN=false&PUSH=true&DEPLOY=true"
```

> Un jeton d'API se crée dans *Jenkins → votre compte → Configure → API Token*.
> En cas d'erreur `403 No valid crumb`, récupérer d'abord un crumb :
> `curl -u user:token http://127.0.0.1:8080/crumbIssuer/api/json`

---

## 7ter. Résultat du pipeline (mesuré)

| Build | Résultat | Détail |
|---|---|---|
| #1 à #3 | FAILURE | checkout `file://` refusé (réglage `ALLOW_LOCAL_CHECKOUT` absent) |
| #4 | SUCCESS | image `vault-demo:4-596117a` construite |
| #5 | SUCCESS | image publiée `marwen216/vault-demo:5-596117a` |
| #6 | SUCCESS | image `marwen216/vault-demo:6-596117a`, cert `Ready=True`, `/healthz` et `/secret` en 200 |
| #7 | SUCCESS | **depuis GitHub** (`Burdoser/vault-pki-grp20` @ `main`), image publiée `marwen216/vault-demo:7-026c7b3` et déployée |

Tags publiés sur Docker Hub : `latest`, `5-596117a`, `6-596117a`, `7-026c7b3`.

---

## 8. Contrôle d'accès et sécurité

| Mesure | Mise en œuvre |
|---|---|
| Moindre privilège | politique `demo-app` limitée à `secret/data/demo/*` |
| Authentification applicative | AppRole (role_id + secret_id), TTL 1 h |
| Authentification cert-manager | auth Kubernetes, compte de service `vault-issuer` |
| Rotation | certificats 90 j renouvelés 30 j avant expiration |
| Tracé | audit log fichier activé dans Vault |
| Conteneur | non-root, rootfs en lecture seule, capabilities supprimées |
| Secrets Kubernetes | `vault-approle`, `vault-ca` créés hors du dépôt |

Fichiers **à ne jamais commiter** : `~/pki/vault-init.json`, `~/pki/approle.env`, `*.key`.

---

## 9. Vérifications

Le script `test-demo.sh` regroupe 24 contrôles (cluster, Vault, PKI, HTTPS,
moindre privilège, rotation, Jenkins) et renvoie un code non nul en cas d'échec :

```bash
bash test-demo.sh
```

Dernier relevé : **24 réussis / 0 échoué**.

```
Vault          Initialized true / Sealed false / v2.0.4
Moteurs        pki/  pki_int/  secret/  (kv v2)
Auth           approle/  kubernetes/
Audit          file/
Certificats    app-tls Ready=True (chaîne vérifiée par OpenSSL)
Application    /healthz 200   /secret 200   /pki 200
AppRole        lit secret/demo/config, refusé sur pki_int/certs
Jenkins        active — build #7 SUCCESS (depuis GitHub)
Disque         50 Go, ~31 Go libres
```

Commandes correspondantes :

```bash
# 1. Vault descellé
~/pki/vault.sh status | grep Sealed          # Sealed  false

# 2. Moteurs actifs
~/pki/vault.sh secrets list                  # pki/ pki_int/ secret/

# 3. Audit actif
~/pki/vault.sh audit list                    # file/

# 4. Certificat prêt
kubectl -n demo get certificate app-tls      # READY True

# 5. Chaîne vérifiée
openssl verify -CAfile ~/pki/vault-root-ca.crt \
  -untrusted ~/pki/vault-int-chain.crt ~/pki/demo-tls.crt   # OK

# 6. Refus d'accès non autorisé
# AppRole demo-app -> vault list pki_int/certs  => permission denied
```

---

## 10. Dépannage

| Symptôme | Cause | Solution |
|---|---|---|
| `Could not open lock file /var/lib/apt/lists/lock` | script lancé sans `sudo` | `sudo bash setup-all.sh` |
| `no such file /vault/userconfig/vault-tls/tls.crt` | volume mal monté | `server.volumes` + `volumeMounts` dans `vault-values.yaml` (le `path:` de `extraVolumes` crée un sous-dossier inutilisable) |
| `Kubernetes cluster unreachable` avec Helm | `KUBECONFIG` absent | `export KUBECONFIG=/etc/rancher/k3s/k3s.yaml` |
| `Vault verifie` en échec / `pki_int` recréé | `grep -q` + `pipefail` renvoie un faux négatif | le script utilise `has_line` (capture la sortie avant de filtrer) |
| Certificat `Ready=False` | issuer Vault non prêt | `kubectl -n demo describe issuer vault-issuer` |
| Vault `Sealed true` après redémarrage | Vault scellé au boot | le service `vault-unseal` le descelle automatiquement ; sinon `~/pki/vault.sh operator unseal <clé>` |
| Jenkins inaccessible depuis le client | écoute sur 127.0.0.1 | `JENKINS_LISTEN_ADDRESS=0.0.0.0` dans `jenkins.service.d/override.conf` |
| `Checkout of Git remote 'file://...' aborted` | checkout local interdit | `-Dhudson.plugins.git.GitSCM.ALLOW_LOCAL_CHECKOUT=true` dans `JAVA_OPTS` |
| `ctr: permission denied` sur le socket K3s | socket containerd réservé à root | règle sudoers `/etc/sudoers.d/jenkins-k3s` |
| `403 No valid crumb` sur l'API | protection CSRF | récupérer un crumb via `/crumbIssuer/api/json` |
| `trivy` bloqué sur le téléchargement de la base | base de vulnérabilités ~200 Mo | lancer avec `RUN_SCAN=false` |

---

## 11. Mise en place de l'environnement à deux VM

### 11.1 Réseau Host-Only sur l'hôte

1. VMware Workstation → **Edit → Virtual Network Editor** → *Change Settings*
2. **Add Network** → `VMnet1` → type **Host-only**
3. Sous-réseau `192.168.56.0`, masque `255.255.255.0`, décocher *Use local DHCP*
4. **Apply** (le pilote `VMnet1` apparaît sur Windows)

### 11.2 Adaptateur sur chaque VM (VM éteinte)

Pour la VM Client **et** la VM Serveur : *VM → Settings → Add → Network
Adapter → Custom: VMnet1*.

La VM Serveur garde en plus son adaptateur NAT (Internet).

### 11.3 Adresses fixes

Serveur :

```bash
sudo nmcli con mod "Wired connection 2" ipv4.method manual \
  ipv4.addresses 192.168.56.102/24 ipv4.never-default yes
sudo nmcli con up "Wired connection 2"
```

Client :

```bash
sudo nmcli con mod "Wired connection 2" ipv4.method manual \
  ipv4.addresses 192.168.56.101/24 ipv4.never-default yes
sudo nmcli con up "Wired connection 2"
```

> `ipv4.never-default yes` évite que la route Host-Only supplante la route
> Internet du NAT. Adapter le nom de connexion si nécessaire
> (`nmcli con show`).

### 11.4 Préparation du client

```bash
scp kali@192.168.56.102:/home/kali/setup-client.sh ~/
sudo bash ~/setup-client.sh 192.168.56.102
```

Le script installe curl/openssl, récupère la CA racine du groupe, l'ajoute au
magasin de confiance système et déclare `app.grp20.local` dans `/etc/hosts`.

### 11.5 Déroulé de la démonstration

| Ordre | Où | Action |
|---|---|---|
| 1 | Client | `kubectl`/`openSSL` : montrer que le certificat est signé par la CA |
| 2 | Client | `bash demo-client.sh 192.168.56.102` |
| 3 | Client | ouvrir `https://app.grp20.local:30443` dans le navigateur |
| 4 | Client | montrer `http://192.168.56.102:8080` (Jenkins) |
| 5 | Serveur | `bash test-demo.sh` → 24/24 |
| 6 | Serveur | Vault : `~/pki/vault.sh list pki_int/certs`, `audit list` |
| 7 | Serveur | relancer le pipeline (Push + Deploy) |
| 8 | Serveur | supprimer le secret `app-tls` → cert-manager le régénère |

---

## 12. Répartition

| Membre | Rôle |
|---|---|
| Youssef Kadri | Vault, PKI, politiques, pipeline |
| Marouan Satouri | Kubernetes, cert-manager, application, tests |
