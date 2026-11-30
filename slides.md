---
marp: true
theme: default
paginate: true
size: 16:9
header: 'Groupe 20 — Vault · OpenSSL · cert-manager'
footer: 'Projet Cloud Avancés'
style: |
  section { font-size: 24px; }
  section.lead h1 { font-size: 52px; }
  section.lead h2 { font-size: 30px; color: #475569; font-weight: 400; }
  h1 { color: #0f172a; }
  h2 { color: #1e40af; border-bottom: 2px solid #dbeafe; padding-bottom: 6px; }
  table { font-size: 20px; }
  code { background: #f1f5f9; color: #0f172a; }
  pre { font-size: 17px; }
  .columns { display: grid; grid-template-columns: 1fr 1fr; gap: 28px; }
  .small { font-size: 19px; }
  .ok { color: #15803d; font-weight: 600; }
  .ko { color: #b91c1c; font-weight: 600; }
---

<!-- _class: lead -->
<!-- _paginate: false -->

# Gestion centralisée des secrets et des certificats

## HashiCorp Vault · OpenSSL · cert-manager

**Groupe 20** — Youssef Kadri · Marouan Satouri

Projet Cloud Avancés — Axe 3 : Sécurité des infrastructures et DevSecOps

---

## 1. Problématique

Aujourd'hui, dans une application classique :

- les mots de passe de base de données traînent dans des fichiers de configuration ;
- les certificats TLS sont copiés à la main et oubliés jusqu'à l'expiration ;
- personne ne sait qui a lu quel secret, ni quand ;
- la révocation d'un accès impose de redéployer l'application.

**Objectif du projet** : centraliser les secrets et l'émission des certificats,
automatiser leur cycle de vie et tracer tous les accès.

---

## 2. Architecture matérielle (imposée par le cahier des charges)

```
        PC Windows 11 — hyperviseur + administration
                        |
        +---------------+---------------+
        |                               |
  VM Client (Ubuntu)              VM Serveur (Ubuntu)
  2 vCPU / 4 Go / 20 Go           4 vCPU / 8 Go / 50 Go
  tests, curl, openssl            K3s, Vault, cert-manager
  192.168.56.101                  Jenkins, Docker
                                  192.168.56.102
        |                               |
        +-------- Host-Only ------------+
               192.168.56.0/24
        +-------- NAT (Internet) -------+
```

- **NAT** : mises à jour, GitHub, Docker Hub
- **Host-Only** : trafic isolé client ↔ serveur, aucun accès Internet

---

## 3. Socle technologique

| Outil | Rôle dans le projet | Exigé |
|---|---|---|
| **Git / GitHub** | versionnement, branches `main` et `develop` | ✅ |
| **Jenkins** | pipeline CI/CD en 7 étapes | ✅ |
| **Docker** | image de l'application (non-root) | ✅ |
| **Docker Hub** | publication des images versionnées | ✅ |
| **Kubernetes (K3s)** | déploiement et orchestration | ✅ |
| **HashiCorp Vault** | coffre de secrets + autorité de certification | ✅ |
| **OpenSSL** | CA racine et vérification des chaînes | ✅ |
| **cert-manager** | émission et renouvellement automatiques | ✅ |

---

## 4. Chaîne de confiance des certificats

```
GRP20 Root CA            OpenSSL — 10 ans, clé 4096 bits
      │
      └── GRP20 Root CA          Vault  pki/   — 10 ans
              │
              └── GRP20 Intermediate CA   Vault  pki_int/  — 5 ans
                      │
                      ├── app.grp20.local    cert-manager — 90 j, renouvelé à 60 j
                      └── demo.grp20.local   cert-manager — 90 j
```

**Deux racines, deux usages distincts :**

- la racine **OpenSSL** protège le canal TLS de l'API Vault (secret `vault-tls`) ;
- la racine **interne de Vault** signe les certificats applicatifs.

---

## 5. Vault : ce qui est réellement configuré

<div class="columns">
<div>

**Moteurs de secrets**

- `pki/` — racine interne
- `pki_int/` — intermédiaire + rôle `grp20`
- `secret/` — KV v2 (`secret/demo/config`)

**Authentification**

- `approle/` — rôle `demo-app`
- `kubernetes/` — rôle `cert-manager`

</div>
<div>

**Sécurité**

- audit log fichier actif
- politique `demo-app` limitée à `secret/data/demo/*`
- politique `pki-issuer` limitée à la signature
- TTL des jetons : 1 h (max 4 h)

**TLS**

- listener HTTPS avec le certificat OpenSSL
- `disable_mlock` (conteneur non privilégié)

</div>
</div>

---

## 6. Contrôle d'accès : la preuve

<div class="columns">
<div>

**Ce qui est autorisé**

```bash
# AppRole -> lecture du secret
vault kv get secret/demo/config
```

<span class="ok">✔ api_key, db_password retournés</span>

</div>
<div>

**Ce qui est refusé**

```bash
# AppRole -> lister la PKI
vault list pki_int/certs
```

<span class="ko">✘ permission denied</span>

</div>
</div>

Le même jeton ne peut **pas** lire les secrets d'un autre service, ni
manipuler l'autorité de certification. C'est le principe du moindre privilège.

---

## 7. cert-manager : intégration avec Vault

```yaml
apiVersion: cert-manager.io/v1
kind: Issuer
metadata:
  name: vault-issuer
  namespace: demo
spec:
  vault:
    server: https://vault.vault.svc:8200
    path: pki_int/sign/grp20
    caBundleSecretRef: { name: vault-ca, key: ca.crt }
    auth:
      kubernetes:
        mountPath: /v1/auth/kubernetes
        role: cert-manager
        serviceAccountRef: { name: vault-issuer }
```

1. cert-manager obtient un jeton de service account
2. Vault vérifie ce jeton via l'API Kubernetes (`TokenReview`)
3. Vault signe la demande avec l'intermédiaire
4. le certificat est stocké dans un `Secret` Kubernetes
5. à 60 jours, cert-manager renouvelle **sans intervention**

---

## 8. Kubernetes : ressources déployées

| Ressource | Contenu |
|---|---|
| `ConfigMap` | configuration non sensible (URL Vault, chemins, port) |
| `Secret` | `vault-ca`, `vault-approle`, `app-tls` |
| `Deployment` | 2 replicas, non-root, rootfs lecture seule, capabilities supprimées |
| `Service` | ClusterIP port 80 → 8080 |
| `Certificate` | `app.grp20.local`, 90 jours |
| `Ingress` | Traefik, TLS terminé avec le certificat Vault |

**Stratégie** : `RollingUpdate` avec `maxUnavailable: 0` → aucun downtime.

---

## 9. Pipeline CI/CD

```groovy
Checkout  →  Lint & tests  →  Build image  →  Scan Trivy
   →  Push Docker Hub  →  Deploy K3s  →  Vérifier certificat & HTTPS
```

- déclenchement : GitHub `main` (build #7 = `7-026c7b3`)
- tag d'image = `<numéro de build>-<sha court>` → traçabilité totale
- étape de vérification : `cert Ready=True` **et** appel HTTPS réel
- en cas d'échec : `kubectl describe pods` automatique dans les logs

<span class="ok">Dernier build : SUCCESS — image publiée et déployée</span>

---

## 10. Application de démonstration

<div class="columns">
<div>

**Rôle**

Prouver que l'infrastructure fonctionne de bout en bout :

- lit un secret via AppRole
- interroge l'API PKI
- est servie en HTTPS avec un certificat Vault

</div>
<div>

**Endpoints**

| Chemin | Réponse |
|---|---|
| `/` | page HTML |
| `/healthz` | `{"status":"ok"}` |
| `/secret` | clés du secret, valeurs masquées |
| `/pki` | nombre de CA dans la chaîne |

</div>
</div>

```bash
curl https://app.grp20.local:30443/secret
{"keys":["api_key","db_password"], ...}
```

---

## 11. Résultats mesurés

<div class="columns">
<div>

**Infrastructure**

- Vault `Initialized true` / `Sealed false`
- 11 pods `Running`
- certificats `Ready=True`
- ingress `192.168.56.102:30443`

</div>
<div>

**Validation**

- `test-demo.sh` → **24 réussis / 0 échoué**
- build Jenkins #7 → **SUCCESS**
- image `marwen216/vault-demo:7-026c7b3`
- chaîne vérifiée par `openssl verify`

</div>
</div>

---

## 11bis. Sortie réelle de Vault

```text
$ vault status
Seal Type          shamir
Initialized        true
Sealed             false

$ vault secrets list
pki/               pki     ...
pki_int/           pki     ...
secret/            kv      ...

$ vault auth list
approle/       approle       ...
kubernetes/    kubernetes    ...

$ vault audit list
file/    file    n/a
```

<span class="ok">Aucun secret n'est stocké en clair hors de Vault.</span>

---

## 12. Sécurité : synthèse

| Mesure | Mise en œuvre |
|---|---|
| Moindre privilège | 2 politiques Vault, portée minimale |
| Pas de secret en clair | secrets dans Vault, `ConfigMap` pour le reste |
| Authentification machine | AppRole + auth Kubernetes (pas de mot de passe) |
| Rotation | certificats 90 j, renouvellement automatique à 60 j |
| Traçabilité | audit log Vault (chaque requête) |
| Durcissement conteneur | non-root, rootfs RO, seccomp, capabilities `drop ALL` |
| Secrets hors dépôt | `.gitignore` + `pki/` exclu, vérifié sur GitHub |

---

## 13. Démonstration en direct

<div class="small">

| # | Depuis | Action |
|---|---|---|
| 1 | Client | `bash demo-client.sh 192.168.56.102` → chaîne TLS, `openssl` sans `-k` |
| 2 | Client | navigateur `https://app.grp20.local:30443` → cadenas valide |
| 3 | Client | `http://192.168.56.102:8080` → Jenkins |
| 4 | Serveur | `bash test-demo.sh` → 24/24 |
| 5 | Serveur | `vault list pki_int/certs` + `vault audit list` |
| 6 | Serveur | relancer le pipeline (push + deploy) |
| 7 | Serveur | `kubectl -n demo delete secret app-tls` → régénération automatique |

</div>

---

## 14. Difficultés rencontrées et solutions

| Problème | Cause | Solution |
|---|---|---|
| certificat absent dans Vault | `path:` de `extraVolumes` crée un sous-dossier | `volumes` + `volumeMounts` explicites |
| `pki_int` recréé à chaque exécution | `grep -q` + `pipefail` = faux négatif | fonction `has_line` |
| Vault scellé après redémarrage | pas d'auto-unseal | service systemd `vault-unseal` |
| Jenkins injoignable du client | écoute sur `127.0.0.1` | `JENKINS_LISTEN_ADDRESS=0.0.0.0` |
| import d'image refusé | socket containerd réservé à root | règle sudoers ciblée |

---

## 15. Perspectives

- **Auto-unseal** avec un KMS (transit de Vault ou cloud KMS)
- **Haute disponibilité** : Vault en mode Raft 3 nœuds, K3s multi-nœuds
- **Rotation des secrets** : leases courts + renouvellement automatique
- **mTLS** entre services (cert-manager + trust-manager)
- **GitOps** : Argo CD pour remplacer `kubectl apply`
- **Supervision** : métriques Vault et cert-manager dans Prometheus/Grafana

---

<!-- _class: lead -->
<!-- _paginate: false -->

# Merci

**Questions ?**

Dépôt : `github.com/Burdoser/vault-pki-grp20`

Groupe 20 — Youssef Kadri · Marouan Satouri
