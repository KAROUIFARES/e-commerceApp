# Monitoring — Prometheus, Grafana, cAdvisor, Alertmanager

Surveillance de **Jenkins** et des **9 conteneurs de l'application** (`ecomm-*`).

```text
monitoring/
├── docker-compose.yml                         cadvisor, prometheus, alertmanager, grafana
├── prometheus/
│   ├── prometheus.yml                         cibles : prometheus, jenkins, cadvisor
│   └── alert.rules.yml                        5 règles d'alerte
├── alertmanager/
│   ├── alertmanager.example.yml               modèle (à copier en alertmanager.yml)
│   └── alertmanager.yml                       NON versionné : contient le mot de passe SMTP
└── grafana/
    ├── provisioning/datasources/prometheus.yml    source Prometheus créée automatiquement
    ├── provisioning/dashboards/dashboards.yml     chargement automatique des dashboards
    └── dashboards/containers.json                 dashboard « ressources des conteneurs »
```

## Fonctionnement

```text
Jenkins (/prometheus) ─┐
                        ├─► Prometheus ─► règles d'alerte ─► Alertmanager ─► e-mail
cAdvisor (/metrics) ───┘        │
                                 └─► Grafana (dashboards)
```

- **Modèle pull** : Prometheus lit chaque cible toutes les 15 à 30 s ; une cible qui ne répond plus passe à DOWN.
- **cAdvisor** lit les compteurs du noyau (cgroups) pour chaque conteneur et les publie au format Prometheus.
- **Alertmanager** regroupe les alertes, évite les doublons et envoie un e-mail à l'alerte puis à la résolution.

## Prérequis

- Docker et Docker Compose v2 sur l'hôte (VM Ubuntu).
- Plugin Jenkins **Prometheus metrics** installé (expose `http://<hôte>:8080/prometheus`).
- Réseau Docker partagé : `docker network create monitoring`.

## Lancement

```bash
# Depuis la racine du dépôt
cp monitoring/alertmanager/alertmanager.example.yml monitoring/alertmanager/alertmanager.yml
nano monitoring/alertmanager/alertmanager.yml     # adresses + mot de passe d'application Google
docker compose -f monitoring/docker-compose.yml up -d
```

> Si les conteneurs ont déjà été lancés à la main avec `docker run`, supprimez-les d'abord
> (`docker rm -f cadvisor prometheus grafana alertmanager`). Les volumes `prometheus-data`,
> `grafana-data` et `alertmanager-data` sont réutilisés : les données sont conservées.

## Accès

| Outil | VM | Windows (redirection Vagrant) |
|---|---|---|
| Prometheus | :9090 | http://localhost:9090 |
| Grafana | :3000 | http://localhost:3001 (admin / admin au premier lancement) |
| Alertmanager | :9093 | http://localhost:9093 |

Grafana démarre avec la source **Prometheus** et le dashboard **« Application e-commerce — ressources
des conteneurs »** (dossier *E-commerce*). Le dashboard Jenkins s'importe depuis grafana.com :
*Dashboards → New → Import → 9964*.

## Règles d'alerte

| Alerte | Condition | Délai |
|---|---|---|
| `JenkinsDown` | Prometheus ne lit plus Jenkins (`up == 0`) | 1 min |
| `JenkinsBuildFailed` | dernier build en échec (résultat 2) | immédiat |
| `ContainerDown` | moins de 9 conteneurs `ecomm-*` actifs | 1 min |
| `ContainerHighMemory` | un conteneur > 512 Mio | 5 min |
| `ContainerHighCPU` | un conteneur > 80 % d'un cœur | 5 min |

## Tests

```bash
# Syntaxe
docker exec prometheus promtool check config /etc/prometheus/prometheus.yml
docker exec prometheus promtool check rules /etc/prometheus/alert.rules.yml
docker exec alertmanager amtool check-config /etc/alertmanager/alertmanager.yml

# Cibles : http://localhost:9090/targets → prometheus, jenkins, cadvisor UP

# E-mail sans rien casser
docker exec alertmanager amtool alert add AlerteTest severity=info \
  --annotation=summary="Test Alertmanager" --alertmanager.url=http://localhost:9093

# Panne réelle : FIRING puis RESOLVED
docker stop ecomm-frontend-1     # ContainerDown → e-mail après ~1-2 min
docker start ecomm-frontend-1    # e-mail RESOLVED
```

## Points d'attention

- **cAdvisor ≥ 0.54** est nécessaire avec Docker 29 (stockage des images via containerd) ; les images
  récentes sont sur `ghcr.io/google/cadvisor`, avec un tag sans « v ».
- **Mot de passe d'application** Google obligatoire pour l'envoi SMTP (erreur 534 sinon).
- Dans les conteneurs, utiliser les **noms** (`prometheus`, `cadvisor`, `alertmanager`) et
  `host.docker.internal` pour Jenkins, jamais `localhost`.
- Seuils Grafana : comparés à la valeur brute (octets) — 512 Mio = `536870912`.

Toutes les commandes commentées : [`../docs/MONITORING.md`](../docs/MONITORING.md).
