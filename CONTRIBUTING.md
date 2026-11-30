# Convention de contribution

## Branches

| Branche | Rôle |
|---|---|
| `main` | état stable, toujours déployable |
| `develop` | intégration des évolutions |
| `feat/<sujet>` | nouvelle fonctionnalité |
| `fix/<sujet>` | correction |

Toute évolution passe par une branche dédiée puis une revue avant fusion dans
`develop`, et `develop` est fusionnée dans `main` uniquement quand la chaîne
Jenkins est verte.

## Messages de commit

Format : `<type>: <description à l impératif>`

Types utilisés : `chore`, `feat`, `fix`, `test`, `docs`, `ci`.

Exemple : `fix(k8s): corriger le chemin de montage du certificat`

## Avant de pousser

```bash
bash -n setup-all.sh
bash -n test-demo.sh
bash test-demo.sh          # doit renvoyer 0 échec
```

## Ce qui ne doit jamais être commité

`pki/`, `*.key`, `vault-init.json`, `approle.env`, `.env*`
