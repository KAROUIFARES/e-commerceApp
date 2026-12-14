# E-Commerce App — microservices, CI/CD et surveillance continue

Back-office vendeur d'une boutique en ligne, découpé en microservices **.NET 10** et **Node.js**,
avec un frontend **React**. Le projet couvre toute la chaîne DevOps : conteneurisation **Docker**,
orchestration **Docker Compose**, pipeline **Jenkins** (build → Docker Hub → déploiement) et
surveillance continue avec **Prometheus**, **Grafana**, **cAdvisor** et **Alertmanager**.

## Démo

![Démonstration : application, pipeline Jenkins et surveillance](docs/demo/demo.gif)

**Chaîne DevOps :** Git / GitHub → Jenkins → Docker / Docker Hub → Docker Compose → cAdvisor → Prometheus → Alertmanager (e-mail), sur une VM Ubuntu provisionnée avec Vagrant.

| Tableau de bord vendeur | Pipeline Jenkins |
|---|---|
| ![Dashboard de l'application](docs/demo/02-dashboard.jpg) | ![Pipeline Jenkins au vert](docs/demo/06-jenkins-pipeline.jpg) |

| Cibles Prometheus | Alerte déclenchée |
|---|---|
| ![Cibles Prometheus UP](docs/demo/07-prometheus-targets.jpg) | ![ContainerDown en Firing](docs/demo/10-alerte-firing.jpg) |

Autres écrans : [connexion](docs/demo/01-connexion.jpg) · [clients](docs/demo/03-clients.jpg) · [produits](docs/demo/04-produits.jpg) · [commandes](docs/demo/05-commandes.jpg) · [build en cours](docs/demo/09-jenkins-en-cours.jpg) · [règles d'alerte](docs/demo/08-prometheus-alertes.jpg) · [Alertmanager](docs/demo/11-alertmanager.jpg).
Les données affichées sont fictives, créées par [`docs/demo/seed-demo.ps1`](docs/demo/seed-demo.ps1).

## Architecture

```text
Back-office vendeur (React + nginx, :5173) : connexion → Dashboard / Clients / Produits / Commandes
      │  HTTP + JWT
      ▼
API Gateway (.NET / YARP, :5000) ── vérifie le JWT + la session dans Redis
      ├─ /api/auth/*       → identity-service  (.NET)   inscription, connexion, tokens dans Redis
      ├─ /api/products/*   → product-service   (.NET)   produits et stock
      ├─ /api/customers/*  → customer-service  (.NET)   clients
      └─ /api/orders/*     → order-service     (Node)   commandes

RabbitMQ (exchange topic « ecommerce.events ») — communication asynchrone
  order.created    order → customer (total dépensé) et → product (stock -1)
  order.cancelled  order → customer et → product (stock restitué)

MongoDB (une base par service) · Redis (sessions) · RabbitMQ (événements)
```

## Structure du dépôt

```text
.
├── frontend/              React (Vite) — Dockerfile multi-étapes, servi par nginx
├── services/
│   ├── ApiGateWay/        .NET 10 — YARP, JWT, CORS
│   ├── identity-service/  .NET 10 — signUp / signIn, Redis
│   ├── product-service/   .NET 10 — produits, consommateur RabbitMQ
│   ├── customer-service/  .NET 10 — clients, consommateur RabbitMQ
│   └── order-service/     Node.js 24 — commandes, producteur RabbitMQ
├── monitoring/            Prometheus, Grafana, cAdvisor, Alertmanager (voir monitoring/README.md)
├── docs/                  rapports PDF et guides (dont docs/MONITORING.md)
├── docker-compose.yml     application complète : 6 services + MongoDB, RabbitMQ, Redis
└── Jenkinsfile            pipeline CD : build, push Docker Hub, docker compose up, smoke test
```

## Lancer l'application avec Docker

```bash
docker compose build            # construit les 6 images
docker compose up -d            # démarre les 9 conteneurs en arrière-plan
docker compose ps               # état des conteneurs
curl http://localhost:5000/health   # {"status":"ok","redis":"up"}
docker compose down             # arrêt (les volumes de données sont conservés)
```

Interface : **http://localhost:5173** · Console RabbitMQ : **http://localhost:15672** (guest / guest).

Variables optionnelles dans un fichier `.env` à la racine (ignoré par git) :

| Variable | Défaut | Rôle |
|---|---|---|
| `DOCKERHUB_USER` | `karouifares` | compte Docker Hub dans le nom des images |
| `TAG` | `1.0.0` | version des images (Jenkins : `1.0.<numéro de build>`) |
| `MONGO_PASSWORD` | `admin123` | mot de passe administrateur MongoDB |
| `JWT_KEY` | clé de développement | clé de signature des tokens (≥ 32 caractères) |
| `API_URL` | `http://localhost:5000` | adresse du gateway vue par le navigateur |

## Pipeline CI/CD (Jenkins)

Le `Jenkinsfile` tourne sur un Jenkins installé dans une VM Ubuntu (Vagrant). Il scrute GitHub
chaque minute (`pollSCM`) et, à chaque nouveau commit :

| Étape | Commande | Rôle |
|---|---|---|
| Git | `checkout scm` | récupère le commit |
| Configure Docker Hub | credentials `dockerhub-credentials` | lit le Docker ID |
| Building image | `docker compose build` | construit les images |
| Deploy Image | `docker login` + `docker compose push` | publie les images sur Docker Hub (tag `1.0.<build>`) |
| Docker Compose Up | `docker compose up -d` | déploie l'application, sans bloquer le pipeline |
| Smoke test | `curl …/health` | vérifie que le gateway répond |

## Surveillance continue

Le dossier [`monitoring/`](monitoring/) contient la configuration complète :

| Outil | Rôle | Adresse (depuis Windows) |
|---|---|---|
| Plugin Jenkins « Prometheus metrics » | expose les métriques de Jenkins | http://localhost:8080/prometheus |
| cAdvisor | consommation CPU / mémoire / réseau de chaque conteneur | réseau Docker interne |
| Prometheus | collecte, historique, règles d'alerte | http://localhost:9090 |
| Grafana | dashboards (Jenkins 9964 + ressources des conteneurs) | http://localhost:3001 |
| Alertmanager | alertes par e-mail (panne, puis résolution) | http://localhost:9093 |

```bash
docker network create monitoring                      # une seule fois
cp monitoring/alertmanager/alertmanager.example.yml monitoring/alertmanager/alertmanager.yml
# éditer alertmanager.yml (adresses + mot de passe d'application Google)
docker compose -f monitoring/docker-compose.yml up -d
```

Détails, explications et commandes de test : [`monitoring/README.md`](monitoring/README.md) et
[`docs/MONITORING.md`](docs/MONITORING.md).

## Développement local (sans Docker pour les services)

```bash
# Infrastructure seule
docker compose up -d mongo rabbitmq redis

# Services (un terminal chacun)
cd services/identity-service && dotnet run --launch-profile http   # :5180
cd services/product-service  && dotnet run --launch-profile http   # :5165
cd services/customer-service && dotnet run --launch-profile http   # :5157
cd services/order-service    && npm install && npm run dev         # :3100
cd services/ApiGateWay       && dotnet run --launch-profile http   # :5000
cd frontend                  && npm install && npm run dev         # :5173
```

## Authentification et sessions

Toutes les routes sauf `/api/auth/*` exigent un token. `signup` / `signin` renvoient un JWT (HS256, 60 min).
Son identifiant `jti` est enregistré dans Redis (`auth:token:{jti}`, TTL = durée du token). Le gateway
refuse tout token dont la clé a disparu : supprimer la clé révoque la session.

## Documentation

| Document | Contenu |
|---|---|
| `docs/Rapport_DevOps_Docker_Jenkins.pdf` | Dockerfiles, docker-compose et Jenkinsfile expliqués |
| `docs/Rapport_Surveillance_Continue.pdf` | monitoring complet : étapes, code, concepts, questions de compréhension |
| `docs/Guide_Surveillance_Prometheus_Grafana.pdf` | surveiller Jenkins avec Prometheus et Grafana |
| `docs/Guide_Ressources_Conteneurs_Grafana.pdf` | consommation des conteneurs avec cAdvisor |
| `docs/MONITORING.md` | toutes les commandes du monitoring, commentées, avec tests |
