---
marp: true
theme: default
paginate: true
size: 16:9
header: 'Groupe 20 — Secrets et certificats'
footer: 'Projet Cloud Avancés'
style: |
  section { font-size: 26px; }
  section.lead h1 { font-size: 50px; }
  section.lead h2 { font-size: 28px; color: #475569; font-weight: 400; }
  h1 { color: #0f172a; font-size: 40px; }
  h2 { color: #1e40af; border-bottom: 2px solid #dbeafe; padding-bottom: 6px; }
  .box { background: #eff6ff; border-left: 6px solid #2563eb; padding: 14px 20px; border-radius: 8px; font-size: 24px; }
  .warn { background: #fef2f2; border-left: 6px solid #dc2626; }
  .good { background: #f0fdf4; border-left: 6px solid #16a34a; }
  table { font-size: 21px; }
  code { background: #f1f5f9; }
  pre { font-size: 18px; }
  .big { font-size: 30px; }
  .muted { color: #64748b; font-size: 20px; }
  ul li { margin-bottom: 10px; }
---

<!-- _class: lead -->
<!-- _paginate: false -->

# Garder les secrets et les certificats au même endroit

## Projet Cloud Avancés — Groupe 20

**Youssef Kadri · Marouan Satouri**

---

## Le problème, en 3 phrases

Aujourd'hui, dans beaucoup de projets :

1. les **mots de passe** sont écrits dans des fichiers, visibles par tout le monde ;
2. les **certificats** (le cadenas des sites) sont copiés à la main et expirent sans prévenir ;
3. **personne ne sait** qui a lu quel mot de passe.

<div class="box">
Notre projet : un seul endroit sûr pour les mots de passe, et des certificats fabriqués et renouvelés tout seuls.
</div>

---

## L'image à retenir

<div class="big">

**Vault, c'est deux métiers dans un seul bâtiment :**

- un **coffre-fort** → il garde les mots de passe
- un **bureau des passeports** → il fabrique les certificats

</div>

<div class="box">
Personne n'entre librement : il faut une clé, et chaque passage est noté dans un registre.
</div>

---

## Les 3 outils de notre sujet

| Outil | Son métier | En une phrase |
|---|---|---|
| **HashiCorp Vault** | le coffre-fort + le bureau des passeports | garde les secrets et fabrique les certificats |
| **OpenSSL** | le **tampon officiel** | sert à créer l'autorité qui signe les certificats |
| **cert-manager** | l'**employé** du bureau | redemande un certificat avant qu'il expire |

<div class="box">
Vault = le bâtiment. OpenSSL = le tampon. cert-manager = l'employé qui va au bâtiment.
</div>

---

## Les outils obligatoires du cours

| Outil | À quoi il sert ici |
|---|---|
| **Git / GitHub** | garder l'historique du code, travailler à deux |
| **Jenkins** | le robot qui construit et livre automatiquement |
| **Docker** | emballer l'application dans une boîte |
| **Docker Hub** | le magasin où on range les boîtes |
| **Kubernetes (K3s)** | l'immeuble où les boîtes tournent |

<div class="muted">Tous les groupes doivent utiliser ces 5 outils. Nous avons ajouté les 3 du sujet 20.</div>

---

## L'architecture : 2 machines

```
      PC Windows  (on administre depuis ici)
              |
      +-------+--------+
      |                |
  VM CLIENT         VM SERVEUR
  on teste          tout le projet tourne ici
  .101              .102
      |                |
      +--- réseau privé ---+
           192.168.56.x
```

<div class="box">
Le client sert à <b>vérifier</b>. Le serveur <b>héberge</b>. Un réseau privé relie les deux.
</div>

---

## Un certificat, c'est quoi ?

<div class="big">

Une **carte d'identité pour un site web**.

</div>

Elle dit : « ce site est bien `app.grp20.local`, et voici qui l'a signé ».

Le navigateur vérifie **qui a signé**. S'il ne connaît pas le signataire → alerte.

<div class="box">
Notre site a une carte signée par notre propre autorité. Le client apprend à la connaître → plus d'alerte.
</div>

---

## Qui signe les cartes ? (3 étages)

```
  1. L'autorité RACINE          (créée avec OpenSSL)
             |
  2. L'autorité INTERMÉDIAIRE   (créée par Vault)
             |
  3. La carte du site           (demandée par cert-manager)
```

<div class="box">
On ne signe pas les cartes avec la racine directement : trop risqué.
La racine signe un intermédiaire, et c'est l'intermédiaire qui signe les cartes.
</div>

---

## Ce que Vault fait vraiment chez nous

<div class="big">

**3 choses, pas plus :**

</div>

1. **garder** les mots de passe de l'application
2. **fabriquer** les certificats du site
3. **noter** toutes les demandes dans un journal

<div class="good">
Le journal (audit) est activé : on peut prouver qui a lu quoi et quand.
</div>

---

## Qui a le droit de faire quoi ?

L'application reçoit une clé. Cette clé ouvre **une seule porte** :

<div class="box">
✅ elle peut lire <b>son</b> mot de passe<br>
❌ elle ne peut pas toucher aux certificats
</div>

<div class="warn">
C'est le principe du <b>moindre privilège</b> : donner le minimum nécessaire.
Si l'application est piratée, le pirate ne peut pas casser l'autorité de certification.
</div>

---

## Le certificat expire : qui le renouvelle ?

<div class="big">

Notre certificat dure **90 jours**.

</div>

À **60 jours**, **cert-manager** en redemande un nouveau à Vault, tout seul.

<div class="good">
Personne ne fait rien. Pas de site qui tombe à cause d'un certificat expiré.
</div>

<div class="muted">Nous l'avons prouvé en direct : on supprime le certificat, il revient en quelques secondes.</div>

---

## Où tourne l'application ?

**Kubernetes**, c'est l'immeuble. On lui donne un plan, il s'occupe du reste.

| Ce qu'on lui donne | Pourquoi |
|---|---|
| **2 copies** de l'application | si une tombe, l'autre répond |
| un **Service** | l'adresse interne |
| un **Ingress** | la porte d'entrée depuis l'extérieur |
| un **Certificate** | la carte du site |
| un **ConfigMap** | les réglages non secrets |

<div class="box">
L'application tourne sans les droits d'administrateur (non-root) : plus sûr.
</div>

---

## Le robot qui livre : le pipeline

```
1. on pousse le code sur GitHub
2. Jenkins le récupère
3. il construit la boîte (Docker)
4. il la publie (Docker Hub)
5. il la pose dans l'immeuble (Kubernetes)
6. il vérifie que le site répond
```

<div class="box">
À chaque fois, l'image reçoit un numéro : <b>build + numéro du commit</b>.
On peut toujours savoir quelle version tourne.
</div>

---

## Ce qu'on a obtenu

<div class="big">

- **24 tests** automatiques → **24 réussis, 0 échec**
- le pipeline passe en **succès**
- le cadenas du site est **valide** (vérifié sans `-k`)
- Vault répond, les certificats sont **prêts**

</div>

<div class="good">
Tout est vérifiable en une commande, pas « parce que ça marche chez moi ».
</div>

---

## La démonstration

<div class="big">

**Depuis le client :**

</div>

```bash
bash demo-client.sh 192.168.56.102
curl --cacert /etc/ssl/certs/ca-certificates.crt \
     https://app.grp20.local:30443/secret
```

<div class="box">
On montre : le certificat est signé par nous, le site répond, et l'application lit bien son mot de passe dans Vault.
</div>

---

## Ce qui a été difficile

| Problème | Ce qu'on a appris |
|---|---|
| Vault se reverrouille au redémarrage | il faut un service qui le rouvre automatiquement |
| le pare-feu bloquait le port du site | ouvrir seulement le réseau privé, pas tout Internet |
| le navigateur ne connaissait pas notre autorité | il faut l'installer sur le poste client |

<div class="muted">Trois problèmes réels, trois solutions qu'on peut expliquer.</div>

---

<!-- _class: lead -->
<!-- _paginate: false -->

# Merci

**Questions ?**

Le code est public : `github.com/Burdoser/vault-pki-grp20`

Groupe 20 — Youssef Kadri · Marouan Satouri
