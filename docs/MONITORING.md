# Surveillance continue — commandes, code et tests

Monitoring de **Jenkins** et des **conteneurs de l'application e-commerce** avec **Prometheus**, **Grafana**, **cAdvisor** et **Alertmanager**, dans la VM Ubuntu 22.04 créée avec Vagrant.

> Toutes les commandes `bash` se lancent **dans la VM** (`vagrant ssh`), sauf indication contraire.
> Les commandes `powershell` se lancent **sur Windows**.

## Sommaire

1. [Architecture](#1-architecture)
2. [Préparer la VM](#2-préparer-la-vm)
3. [Jenkins : exposer les métriques](#3-jenkins--exposer-les-métriques)
4. [Réseau Docker commun](#4-réseau-docker-commun)
5. [cAdvisor : métriques des conteneurs](#5-cadvisor--métriques-des-conteneurs)
6. [Règles d'alerte](#6-règles-dalerte)
7. [Prometheus](#7-prometheus)
8. [Alertmanager : alertes par e-mail](#8-alertmanager--alertes-par-e-mail)
9. [Grafana](#9-grafana)
10. [Dashboard des conteneurs (requêtes PromQL)](#10-dashboard-des-conteneurs-requêtes-promql)
11. [Tests de bout en bout](#11-tests-de-bout-en-bout)
12. [Dépannage](#12-dépannage)
13. [Maintenance](#13-maintenance)

---

## 1. Architecture

```text
Windows (navigateur)
  localhost:8080 → Jenkins        localhost:9090 → Prometheus
  localhost:3001 → Grafana        localhost:9093 → Alertmanager
          │  (redirection de ports VirtualBox / Vagrant)
          ▼
VM Ubuntu (Vagrant)
  Jenkins (service système, :8080)  ── plugin « Prometheus metrics » ──► /prometheus
  Application ecomm-* (9 conteneurs, déployés par le pipeline Jenkins)

  Réseau Docker « monitoring »
    cAdvisor      ── publie /metrics : CPU, mémoire, réseau de chaque conteneur
    Prometheus    ── lit (pull) Jenkins et cAdvisor, stocke l'historique,
                     évalue les règles d'alerte
    Alertmanager  ── reçoit les alertes de Prometheus ──► e-mail (SMTP Google)
    Grafana       ── interroge Prometheus (PromQL) ──► dashboards
```

| Composant | Rôle | Port VM → Windows | Image |
|---|---|---|---|
| Plugin Prometheus metrics | Expose les métriques de Jenkins | 8080 → 8080 | plugin Jenkins |
| cAdvisor | Expose la consommation des conteneurs | non publié | `ghcr.io/google/cadvisor:0.55.1` |
| Prometheus | Collecte, stocke, évalue les alertes | 9090 → 9090 | `prom/prometheus` |
| Grafana | Tableaux de bord | 3000 → 3001 | `grafana/grafana` |
| Alertmanager | Regroupe et envoie les alertes | 9093 → 9093 | `prom/alertmanager` |

---

## 2. Préparer la VM

### 2.1 Docker sans `sudo`

```bash
# Ajoute l'utilisateur vagrant au groupe docker : seuls root et les membres
# de ce groupe peuvent utiliser le démon Docker.
# (Plus propre que le « chmod 666 /var/run/docker.sock » du cours, qui ouvre
#  Docker à tous les utilisateurs de la VM.)
sudo usermod -aG docker vagrant

# Le nouveau groupe n'est pris en compte qu'à la connexion suivante.
exit
# puis, sur Windows : vagrant ssh

# Vérification : la liste doit contenir « docker ».
groups
```

```bash
# Jenkins exécute le pipeline (docker compose build / push / up) :
# il doit lui aussi appartenir au groupe docker.
sudo usermod -aG docker jenkins

# Jenkins doit redémarrer pour obtenir le groupe (ne pas interrompre avec Ctrl+C).
sudo systemctl restart jenkins

# Vérification : un tableau (même vide) s'affiche, sans « permission denied ».
sudo -u jenkins docker ps
```

### 2.2 Redirection des ports (`Vagrantfile`)

```ruby
# Chaque ligne rend un port de la VM accessible sur localhost depuis Windows.
config.vm.network "forwarded_port", guest: 8080, host: 8080   # Jenkins
config.vm.network "forwarded_port", guest: 5000, host: 5000   # API Gateway de l'application
config.vm.network "forwarded_port", guest: 5173, host: 5173   # frontend de l'application
config.vm.network "forwarded_port", guest: 9090, host: 9090   # Prometheus
config.vm.network "forwarded_port", guest: 3000, host: 3001   # Grafana (3000 déjà pris par un Grafana sur Windows)
config.vm.network "forwarded_port", guest: 9093, host: 9093   # Alertmanager

# Ressources conseillées : la compilation .NET + 9 conteneurs + la surveillance
# saturent une VM de 4 Go sans swap.
config.vm.provider "virtualbox" do |vb|
  vb.memory = 6144
  vb.cpus   = 4
end

# Le réseau « host-only » n'est pas nécessaire (les redirections suffisent) et
# provoquait l'erreur VERR_INTNET_FLT_IF_NOT_FOUND : on le désactive.
# config.vm.network "private_network", ip: "192.168.56.10"
```

```powershell
# Appliquer la configuration du Vagrantfile (redémarre la VM).
vagrant reload

# Variante sans redémarrer : ajouter une redirection « à chaud ».
$vb = "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe"
& $vb list runningvms                                                   # nom de la VM
& $vb controlvm "<nom_de_la_vm>" natpf1 "prometheus,tcp,,9090,,9090"
& $vb controlvm "<nom_de_la_vm>" natpf1 "grafana,tcp,,3001,,3000"
& $vb controlvm "<nom_de_la_vm>" natpf1 "alertmanager,tcp,,9093,,9093"
```

### 2.3 Swap (recommandé)

```bash
# Réserve de 4 Go sur le disque : évite que la VM se fige quand la RAM est pleine
# (pendant un build, Jenkins ne répondait plus à Prometheus).
sudo fallocate -l 4G /swapfile        # crée le fichier
sudo chmod 600 /swapfile              # lisible par root uniquement
sudo mkswap /swapfile                 # le formate en zone d'échange
sudo swapon /swapfile                 # l'active immédiatement
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab   # l'active à chaque démarrage

free -h                               # la ligne « Swap: » doit afficher 4.0Gi
```

---

## 3. Jenkins : exposer les métriques

Dans l'interface Jenkins (http://localhost:8080) :

1. *Manage Jenkins → Plugins → Available plugins*
2. rechercher **Prometheus metrics**, cocher, *Install*

```bash
# Le plugin n'est actif qu'après un redémarrage de Jenkins.
sudo systemctl restart jenkins

# TEST : la page publiée par le plugin doit afficher des lignes « default_jenkins_... ».
curl -s http://localhost:8080/prometheus/ | grep -E "^default_jenkins_up"
# attendu : default_jenkins_up 1.0

# TEST : temps de réponse (doit rester sous la seconde au repos).
curl -s -o /dev/null -w "%{time_total} s\n" http://localhost:8080/prometheus/

# Liste des métriques disponibles (une ligne de description par métrique).
curl -s http://localhost:8080/prometheus/ | grep '^# HELP' | less
```

> Le plugin **publie** seulement les données ; c'est Prometheus qui vient les **lire** (modèle *pull*).
> `default_jenkins_builds_last_build_result_ordinal` : 0 = SUCCESS, 1 = UNSTABLE, 2 = FAILURE, 3 = NOT_BUILT, 4 = ABORTED.

---

## 4. Réseau Docker commun

```bash
# Réseau partagé par cAdvisor, Prometheus, Grafana et Alertmanager.
# Sur un même réseau, les conteneurs se joignent par leur NOM
# (ex. Grafana → http://prometheus:9090) : Docker fournit un DNS interne.
docker network create monitoring

# Tous les fichiers de configuration sont rangés dans ce dossier.
mkdir -p ~/monitoring && cd ~/monitoring
```

---

## 5. cAdvisor : métriques des conteneurs

```bash
docker run -d --name cadvisor --network monitoring --restart unless-stopped \
  --privileged --device=/dev/kmsg \
  -v /:/rootfs:ro -v /var/run:/var/run:ro -v /sys:/sys:ro \
  -v /var/lib/docker/:/var/lib/docker:ro -v /dev/disk/:/dev/disk:ro \
  ghcr.io/google/cadvisor:0.55.1 \
  --docker_only=true --housekeeping_interval=30s
```

| Option | Rôle |
|---|---|
| `--network monitoring` | joignable par Prometheus sous le nom `cadvisor` |
| `--restart unless-stopped` | redémarre avec la VM, sauf arrêt volontaire |
| `--privileged --device=/dev/kmsg` | accès aux informations du noyau |
| `-v /:/rootfs:ro` | système de fichiers de la VM (lecture seule) |
| `-v /var/run:/var/run:ro` | sockets de Docker et de containerd (pour les noms des conteneurs) |
| `-v /sys:/sys:ro` | compteurs des **cgroups** : CPU, mémoire, réseau de chaque conteneur |
| `-v /var/lib/docker/:/var/lib/docker:ro` | données de Docker |
| `-v /dev/disk/:/dev/disk:ro` | disques |
| `--docker_only=true` | ne mesure que les conteneurs Docker |
| `--housekeeping_interval=30s` | une mesure toutes les 30 s au lieu de 1 s (allège la VM) |

> **Pourquoi 0.55.1 ?** Docker 29 stocke les images via containerd. cAdvisor 0.49.1 (image du cours,
> `gcr.io/cadvisor/cadvisor`) ne trouvait plus les couches des conteneurs (`failed to identify the
> read-write layer ID`) et ne publiait que la VM entière. Corrigé à partir de cAdvisor 0.54.
> Les nouvelles images sont sur **ghcr.io**, avec un tag **sans « v »** (`0.55.1`).
>
> **Pas de `-p`** : cAdvisor écoute sur 8080, déjà utilisé par Jenkins sur la VM. Prometheus passe par le réseau Docker.

```bash
# TEST : le conteneur tourne.
docker ps --filter name=cadvisor --format 'table {{.Names}}\t{{.Status}}'

# TEST : plus aucune erreur de couche (attendu : 0).
docker logs cadvisor 2>&1 | grep -c "failed to identify the read-write layer"
```

---

## 6. Règles d'alerte

Fichier `~/monitoring/alert.rules.yml` :

```bash
cat > ~/monitoring/alert.rules.yml <<'EOF'
groups:
  # ---------------------------------------------------------------- Jenkins
  - name: jenkins
    rules:
      - alert: JenkinsDown
        # « up » est créée automatiquement par Prometheus pour chaque cible :
        # 1 si la dernière lecture a réussi, 0 sinon.
        expr: up{job="jenkins"} == 0
        # La condition doit rester vraie 1 minute (état « Pending ») avant
        # l'envoi (état « Firing ») : évite les fausses alertes sur un simple pic.
        for: 1m
        labels:
          severity: critical          # gravité (étiquette libre, utilisable pour router)
        annotations:
          summary: "Jenkins est injoignable"
          description: "Prometheus n'arrive plus à lire les métriques de Jenkins depuis 1 minute."

      - alert: JenkinsBuildFailed
        # Résultat du dernier build de chaque job : 2 = FAILURE.
        expr: default_jenkins_builds_last_build_result_ordinal == 2
        for: 0m                       # alerte immédiate
        labels:
          severity: warning
        annotations:
          # {{ $labels.x }} insère la valeur d'une étiquette dans le message.
          summary: "Échec du job {{ $labels.jenkins_job }}"
          description: "Le dernier build du job {{ $labels.jenkins_job }} a échoué."

  # ------------------------------------------------------------- Conteneurs
  - name: containers
    rules:
      - alert: ContainerDown
        # Nombre de conteneurs « ecomm » encore vus par cAdvisor.
        # Si aucun n'existe, count() ne renvoie rien : « or vector(0) » le remplace
        # par 0 pour que l'alerte se déclenche quand même.
        expr: (count(time() - container_last_seen{name=~"ecomm.*"} < 60) or vector(0)) < 9
        for: 1m
        labels:
          severity: critical
        annotations:
          summary: "Un conteneur de l'application est arrêté"
          description: "Seulement {{ $value }} conteneurs ecomm-* sur 9 sont actifs."

      - alert: ContainerHighMemory
        # Mémoire réellement utilisée (sans le cache libérable) > 512 Mio.
        # PromQL accepte les calculs : 512 * 1024 * 1024 octets.
        expr: container_memory_working_set_bytes{name=~"ecomm.*"} > 512 * 1024 * 1024
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "Mémoire élevée : {{ $labels.name }}"
          description: "{{ $labels.name }} utilise plus de 512 Mio depuis 5 minutes."

      - alert: ContainerHighCPU
        # rate() : vitesse d'augmentation du compteur de temps CPU, moyennée sur 2 min.
        # sum by (name) : un résultat par conteneur. * 100 : en % d'un cœur.
        expr: sum by (name) (rate(container_cpu_usage_seconds_total{name=~"ecomm.*"}[2m])) * 100 > 80
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "CPU élevé : {{ $labels.name }}"
          description: "{{ $labels.name }} dépasse 80 % d'un cœur depuis 5 minutes."
EOF
```

---

## 7. Prometheus

### 7.1 Configuration

Fichier `~/monitoring/prometheus.yml` :

```bash
cat > ~/monitoring/prometheus.yml <<'EOF'
global:
  scrape_interval: 15s            # fréquence de lecture des cibles (par défaut)
  evaluation_interval: 15s        # fréquence d'évaluation des règles d'alerte

rule_files:
  - /etc/prometheus/alert.rules.yml          # règles d'alerte (section 6)

alerting:
  alertmanagers:
    - static_configs:
        - targets: ['alertmanager:9093']     # destination des alertes (nom du conteneur)

scrape_configs:
  # Prometheus se surveille lui-même.
  - job_name: prometheus
    static_configs:
      - targets: ['localhost:9090']

  # Jenkins : le plugin publie sur /prometheus (et non sur /metrics, la valeur par défaut).
  # Attention : le cours écrit « metric_path » (diapo 19), paramètre qui n'existe pas.
  - job_name: jenkins
    metrics_path: /prometheus
    scrape_interval: 30s
    scrape_timeout: 25s           # Jenkins peut répondre lentement pendant un build
    static_configs:
      # Jenkins tourne sur la VM, PAS dans un conteneur : depuis le conteneur
      # Prometheus, « localhost » serait Prometheus lui-même.
      # host.docker.internal désigne la VM (option --add-host, section 7.2).
      - targets: ['host.docker.internal:8080']

  # cAdvisor : conteneur du réseau « monitoring », joint par son nom.
  - job_name: cadvisor
    scrape_interval: 30s
    static_configs:
      - targets: ['cadvisor:8080']
EOF
```

### 7.2 Lancement

```bash
docker run -d --name prometheus --network monitoring --restart unless-stopped \
  --add-host host.docker.internal:host-gateway \
  -p 9090:9090 \
  -v ~/monitoring/prometheus.yml:/etc/prometheus/prometheus.yml:ro \
  -v ~/monitoring/alert.rules.yml:/etc/prometheus/alert.rules.yml:ro \
  -v prometheus-data:/prometheus \
  prom/prometheus

# --add-host host.docker.internal:host-gateway  → le nom host.docker.internal pointe vers la VM
# -p 9090:9090                                  → interface web sur le port 9090 de la VM
# -v ...prometheus.yml:...:ro                   → notre configuration, montée en lecture seule
#                                                 (survit à la recréation du conteneur,
#                                                  contrairement à une modification « dans » le conteneur)
# -v prometheus-data:/prometheus                → volume nommé : l'historique est conservé
```

### 7.3 Tests

```bash
# Syntaxe de la configuration et des règles (attendu : SUCCESS).
docker exec prometheus promtool check config /etc/prometheus/prometheus.yml
docker exec prometheus promtool check rules  /etc/prometheus/alert.rules.yml

# Accès à Jenkins depuis le conteneur Prometheus (attendu : lignes « # HELP ... »).
docker exec prometheus wget -qO- http://host.docker.internal:8080/prometheus/ | head -3
```

Dans le navigateur Windows :

| Adresse | Attendu |
|---|---|
| http://localhost:9090/targets | `prometheus`, `jenkins`, `cadvisor` à **UP** |
| http://localhost:9090/alerts | les 5 règles, à **Inactive** si tout va bien |
| http://localhost:9090 (onglet *Query*) | requête `up` → une ligne par cible, valeur 1 |

Requêtes PromQL de test (onglet *Query*) :

```promql
# 1 si Jenkins est prêt à recevoir des requêtes
default_jenkins_up

# 1 si Prometheus arrive à lire Jenkins
up{job="jenkins"}

# Noms des conteneurs publiés par cAdvisor (attendu : ecomm-mongo, ecomm-api-gateway-1, ...)
count by (name) (container_memory_working_set_bytes)

# Nombre de conteneurs de l'application actifs (attendu : 9)
count(time() - container_last_seen{name=~"ecomm.*"} < 60)
```

---

## 8. Alertmanager : alertes par e-mail

### 8.1 Mot de passe d'application Google

Avec la validation en deux étapes, Google **refuse le mot de passe du compte** pour un programme
(erreur `534 Application-specific password required`). Il faut un **mot de passe d'application** :

1. https://myaccount.google.com/apppasswords (avec le compte **expéditeur**)
2. nom : `alertmanager` → **Créer**
3. copier les 16 lettres **sans les espaces**

> Ce mot de passe ne doit **jamais** être poussé sur GitHub. Il est révocable à tout moment sur la même page.

### 8.2 Configuration

Fichier `~/monitoring/alertmanager.yml` (remplacer les adresses et le mot de passe) :

```bash
cat > ~/monitoring/alertmanager.yml <<'EOF'
global:
  smtp_smarthost: 'smtp.gmail.com:587'                 # serveur d'envoi Google (STARTTLS)
  smtp_from: 'adresse.expediteur@enstab.ucar.tn'       # expéditeur
  smtp_auth_username: 'adresse.expediteur@enstab.ucar.tn'   # même compte que l'expéditeur
  smtp_auth_password: 'MOT_DE_PASSE_APPLICATION'       # 16 lettres, sans espaces
  smtp_require_tls: true                               # connexion chiffrée obligatoire

route:
  receiver: email            # destinataire par défaut
  group_by: ['alertname']    # un seul e-mail pour les alertes de même nom
  group_wait: 30s            # attente avant le premier envoi (regroupe les alertes simultanées)
  group_interval: 5m         # délai avant de signaler du nouveau dans un groupe déjà notifié
  repeat_interval: 3h        # rappel toutes les 3 h tant que l'alerte dure

receivers:
  - name: email
    email_configs:
      - to: 'adresse.destinataire@gmail.com'
        send_resolved: true  # e-mail aussi quand le problème est résolu
EOF
```

> Le domaine `enstab.ucar.tn` est hébergé chez Google Workspace (MX `smtp.google.com`), d'où `smtp.gmail.com`.

### 8.3 Lancement

```bash
docker run -d --name alertmanager --network monitoring --restart unless-stopped \
  -p 9093:9093 \
  -v ~/monitoring/alertmanager.yml:/etc/alertmanager/alertmanager.yml:ro \
  -v alertmanager-data:/alertmanager \
  prom/alertmanager

# -v alertmanager-data:/alertmanager → conserve les silences et l'état des notifications
```

### 8.4 Tests

```bash
# Syntaxe (attendu : SUCCESS).
docker exec alertmanager amtool check-config /etc/alertmanager/alertmanager.yml

# Vérifier que le conteneur voit la bonne configuration (les vraies adresses).
docker exec alertmanager grep -E "smtp_from|to:" /etc/alertmanager/alertmanager.yml

# Envoyer une alerte FACTICE directement à Alertmanager (teste l'envoi d'e-mails).
# Attendu : l'alerte apparaît sur http://localhost:9093 et un e-mail arrive ~30 s plus tard.
docker exec alertmanager amtool alert add AlerteTest severity=info \
  --annotation=summary="Test Alertmanager" \
  --alertmanager.url=http://localhost:9093

# Erreurs d'envoi de la dernière minute (attendu : aucune ligne).
docker logs --since 1m alertmanager 2>&1 | grep -i -E "error|failed"
```

Compteurs d'envoi, sans voir le mot de passe (http://localhost:9093/metrics) :

```text
alertmanager_notification_requests_total{integration="email"}         → tentatives
alertmanager_notification_requests_failed_total{integration="email"}  → échecs (doit rester stable)
```

---

## 9. Grafana

```bash
docker run -d --name grafana --network monitoring --restart unless-stopped \
  -p 3000:3000 \
  -v grafana-data:/var/lib/grafana \
  grafana/grafana

# -v grafana-data:/var/lib/grafana → conserve sources de données, dashboards, mot de passe
```

Dans le navigateur, **http://localhost:3001** :

1. connexion `admin` / `admin`, puis choisir un nouveau mot de passe ;
2. *Connections → Data sources → Add data source → Prometheus* :
   - Name : `Jenkins`
   - Prometheus server URL : **`http://prometheus:9090`**
   - **Save & test** → « Successfully queried the Prometheus API »
3. *Dashboards → New → Import* → identifiant **`9964`** → source `Jenkins` → **Import**.

> **Pas `http://localhost:9090`** : dans le conteneur Grafana, `localhost` est Grafana lui-même
> (erreur `dial tcp [::1]:9090: connect: connection refused`). `localhost:9090` ne marche que
> depuis le navigateur Windows, grâce à la redirection de ports.

```bash
# TEST : Grafana joint Prometheus par le réseau Docker (attendu : « Prometheus Server is Ready. »).
docker exec grafana wget -qO- http://prometheus:9090/-/ready

# Les deux conteneurs doivent être sur le même réseau (attendu : prometheus grafana ...).
docker network inspect monitoring --format '{{range .Containers}}{{.Name}} {{end}}'
```

---

## 10. Dashboard des conteneurs (requêtes PromQL)

*Dashboards → New → New dashboard → Add visualization* → source `Jenkins`, éditeur en mode **Code**,
légende `{{name}}`. Un panneau par requête :

```promql
# --- Panneau « CPU par conteneur » ------------------------------- Unit : Percent (0-100)
# rate(...[2m])  : temps CPU consommé par seconde, moyenné sur 2 minutes
#                  (la fenêtre doit couvrir plusieurs lectures de 30 s)
# sum by (name)  : un résultat par conteneur
# * 100          : en % d'UN cœur (100 % = un processeur entier ; la VM en a 2)
sum by (name) (rate(container_cpu_usage_seconds_total{name=~"ecomm.*"}[2m])) * 100

# --- Panneau « Mémoire par conteneur » ----------------------------- Unit : bytes(IEC)
# working_set = mémoire réellement utilisée, sans le cache libérable (proche de docker stats)
container_memory_working_set_bytes{name=~"ecomm.*"}

# --- Panneau « Réseau reçu » ----------------------------------- Unit : bytes/sec(IEC)
sum by (name) (rate(container_network_receive_bytes_total{name=~"ecomm.*"}[2m]))

# --- Panneau « Réseau envoyé » --------------------------------- Unit : bytes/sec(IEC)
sum by (name) (rate(container_network_transmit_bytes_total{name=~"ecomm.*"}[2m]))
```

**Seuils de couleur** : ils sont comparés à la **valeur brute**, pas à la valeur affichée.
L'unité `bytes(IEC)` ne fait que formater l'affichage. Pour la mémoire :

| Couleur | Valeur à saisir | Correspond à |
|---|---|---|
| vert | Base | < 512 Mio |
| orange | `536870912` | 512 Mio |
| rouge | `1073741824` | 1 Gio |

Panneaux complémentaires possibles :

```promql
# CPU total de l'application (% d'un cœur)
sum(rate(container_cpu_usage_seconds_total{name=~"ecomm.*"}[2m])) * 100

# Part de la RAM de la VM utilisée par l'application (%)
sum(container_memory_working_set_bytes{name=~"ecomm.*"}) / scalar(machine_memory_bytes) * 100

# Durée depuis le démarrage de chaque conteneur (retombe à 0 à chaque redémarrage)
time() - container_start_time_seconds{name=~"ecomm.*"}

# Nombre de conteneurs actifs
count(time() - container_last_seen{name=~"ecomm.*"} < 60)
```

Contrôle instantané, sans Grafana :

```bash
docker stats --no-stream \
  --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}' \
  $(docker ps -q --filter name=ecomm)
```

---

## 11. Tests de bout en bout

### 11.1 Tout est en place

```bash
# Conteneurs de surveillance (attendu : cadvisor, prometheus, grafana, alertmanager « Up »).
docker ps --filter network=monitoring --format 'table {{.Names}}\t{{.Status}}'

# Conteneurs de l'application (attendu : 9 conteneurs « Up »).
docker ps -a --filter name=ecomm --format 'table {{.Names}}\t{{.Status}}'
```

### 11.2 Activité Jenkins visible dans Grafana

```text
1. Grafana → dashboard 9964 → période « Last 6 hours », rafraîchissement 10s
2. Jenkins → job ecomm-pipeline → Build Now
3. Pendant le build : « Executor In-use » passe à 1, « Job Duration » évolue
4. Dashboard des conteneurs : pics de CPU au redémarrage des conteneurs ecomm-*
```

### 11.3 Alerte « conteneur arrêté » → e-mail FIRING puis RESOLVED

```bash
# 1. Provoquer la panne.
docker stop ecomm-frontend-1

# 2. Observer (environ 1 à 2 min) :
#    http://localhost:9090/alerts  → ContainerDown : Pending (jaune) puis Firing (rouge)
#    http://localhost:9093         → l'alerte apparaît
#    boîte mail                    → e-mail « [FIRING:1] ContainerDown »

# 3. Réparer.
docker start ecomm-frontend-1

# 4. Observer (environ 1 à 2 min) :
#    l'alerte disparaît des deux pages → e-mail « [RESOLVED] ContainerDown »
```

### 11.4 Alerte « Jenkins injoignable »

```bash
# À faire quand aucun build ne tourne.
sudo systemctl stop jenkins      # → JenkinsDown passe à Firing après ~1 à 2 min, e-mail
sudo systemctl start jenkins     # → e-mail RESOLVED
```

### 11.5 Alerte de test sans rien casser

```bash
docker exec alertmanager amtool alert add AlerteTest severity=info \
  --annotation=summary="Test Alertmanager" \
  --alertmanager.url=http://localhost:9093
```

---

## 12. Dépannage

| Symptôme | Commande de diagnostic | Cause / solution |
|---|---|---|
| `vagrant up` : `VERR_INTNET_FLT_IF_NOT_FOUND` | (Windows) Gestionnaire de périphériques, cartes réseau cachées | Adaptateurs « Host-Only » en double → désinstaller les désactivés, ou supprimer le `private_network` du Vagrantfile |
| `permission denied ... docker.sock` | `groups` | `sudo usermod -aG docker <utilisateur>` puis reconnexion |
| Prometheus ne démarre pas | `docker logs prometheus` ; `promtool check config` | Faute de syntaxe ; `metric_path` au lieu de `metrics_path` |
| Cible `jenkins` DOWN | `uptime` ; `free -h` ; `curl -w "%{time_total}" http://localhost:8080/prometheus/` | VM saturée → swap, plus de RAM, `scrape_timeout` |
| Cible `cadvisor` DOWN | `docker ps -a --filter name=cadvisor` | `docker start cadvisor` ; `docker network connect monitoring cadvisor` |
| Requêtes `name=~"ecomm.*"` vides | `docker logs cadvisor \| grep -i layer` | cAdvisor trop ancien pour Docker 29 → `ghcr.io/google/cadvisor:0.55.1` |
| Grafana : `connection refused` | `docker exec grafana wget -qO- http://prometheus:9090/-/ready` | URL de la source : `http://prometheus:9090` |
| Dashboard tout rouge | — | Seuils en octets (`536870912`, `1073741824`) |
| Pas d'e-mail, erreur `535` | `docker logs --since 2m alertmanager` | Adresse ou mot de passe d'application faux |
| Pas d'e-mail, erreur `534` | idem | Mot de passe normal utilisé → mot de passe d'application |
| Fichier modifié sans effet | `docker exec alertmanager cat /etc/alertmanager/alertmanager.yml` | `docker restart <conteneur>` après chaque modification |
| `ContainerDown` alors que tout tourne | `count(time() - container_last_seen{name=~"ecomm.*"} < 60)` | Adapter le `9` de la règle au nombre réel de conteneurs |

---

## 13. Maintenance

```bash
# Relire une configuration modifiée (prometheus.yml, alert.rules.yml, alertmanager.yml).
docker restart prometheus
docker restart alertmanager

# Recréer un conteneur (ex. nouvelle option du docker run) : les volumes sont conservés.
docker rm -f prometheus
# ... puis relancer la commande docker run de la section 7.2

# Arrêter / relancer toute la surveillance.
docker stop cadvisor prometheus grafana alertmanager
docker start cadvisor prometheus grafana alertmanager

# Relancer l'application après un redémarrage de la VM
# (ses conteneurs ont « restart: on-failure » et ne redémarrent pas seuls).
docker start $(docker ps -aq --filter name=ecomm)

# Supprimer définitivement la surveillance ET ses données (irréversible).
# docker rm -f cadvisor prometheus grafana alertmanager
# docker volume rm prometheus-data grafana-data alertmanager-data
# docker network rm monitoring
```

> **Fichiers à ne pas versionner** : `alertmanager.yml` (mot de passe d'application).
> Les autres (`prometheus.yml`, `alert.rules.yml`, export JSON des dashboards) peuvent être ajoutés au dépôt.
