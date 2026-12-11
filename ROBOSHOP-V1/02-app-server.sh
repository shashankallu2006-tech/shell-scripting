#!/bin/bash
# RoboShop on RHEL 9 ? APPLICATION SERVER
# Run this script as root on the matching EC2 instance only.
# Prerequisite: create the DNS records and security group rules in 05-security-groups.txt.
# Edit the configuration values below before running if your environment differs.
# Run: sudo bash 02-app-server.sh

set -Eeuo pipefail

ROLE="app"
DOMAIN="${DOMAIN:-roboshop.internal}"
ART="https://raw.githubusercontent.com/daws-92s/roboshop-documentation/refs/heads/main/artifacts"
MYSQL_ROOT_PASS="${MYSQL_ROOT_PASS:-RoboShop@1}"
AMQP_PASS="${AMQP_PASS:-roboshop123}"
LOG=/var/log/roboshop-setup.log

# Run by hand (terminal): fail fast. Run as EC2 user data (no terminal): wait up to 30 min
# for the Route 53 records and for other servers, so all four servers can be launched together.
export HOME="${HOME:-/root}"
if [ -t 0 ]; then DEFAULT_DNS_WAIT=0;    DEFAULT_PORT_WAIT=150
else              DEFAULT_DNS_WAIT=1800; DEFAULT_PORT_WAIT=1800; fi

# ---------------------------------------------------------------- helpers
log()  { echo -e "\n\e[1;34m==> $*\e[0m"; }
warn() { echo -e "\e[1;33m!!  $*\e[0m"; }
die()  { echo -e "\e[1;31mERROR: $*\e[0m" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "run as root:  sudo bash $0 ${ROLE:-<role>}"
case "$ROLE" in data|app|cart|web) ;; *) die "invalid internal role" ;; esac

exec > >(tee -a "$LOG") 2>&1
trap 'die "failed at line $LINENO (full log: $LOG)"' ERR

require_dns() {
  [ "${SKIP_DNS_CHECK:-0}" = 1 ] && return 0
  local n missing waited=0 limit="${WAIT_DNS_SECS:-$DEFAULT_DNS_WAIT}"
  while :; do
    missing=""
    for n in "$@"; do
      getent hosts "$n.$DOMAIN" >/dev/null || missing="$missing $n"
    done
    [ -z "$missing" ] && return 0
    [ "$waited" -ge "$limit" ] && die "DNS names not resolving:$missing  (create the Route 53 records, or run with SKIP_DNS_CHECK=1)"
    warn "waiting for DNS:$missing   (${waited}s of ${limit}s) - create the Route 53 records"
    sleep 15; waited=$((waited + 15))
  done
}

wait_port() {   # host port
  local waited=0 limit="${WAIT_PORT_SECS:-$DEFAULT_PORT_WAIT}"
  until timeout 2 bash -c "</dev/tcp/$1/$2" 2>/dev/null; do
    [ "$waited" -ge "$limit" ] && die "$1:$2 not reachable - check the security group and that the service is running"
    sleep 5; waited=$((waited + 5))
  done
}

check_http() {  # url
  local i
  for i in $(seq 1 24); do
    if curl -fsS "$1" >/dev/null 2>&1; then echo "OK   $1"; return 0; fi
    sleep 5
  done
  warn "no healthy answer from $1  (see: journalctl -u <service> -n 50)"
}

ensure_user() {
  id roboshop &>/dev/null || \
    useradd --system --home /app --shell /sbin/nologin --comment "roboshop system user" roboshop
}

fetch() {       # artifact-name target-dir
  mkdir -p "$2"
  curl -fsSL -o "/tmp/$1.zip" "$ART/$1-v4.zip"
  unzip -oq "/tmp/$1.zip" -d "$2"
}

start() {       # service...
  systemctl daemon-reload
  systemctl enable "$@" >/dev/null 2>&1
  systemctl restart "$@"
}

install_node() {
  dnf module disable nodejs -y
  dnf module enable nodejs:24 -y
  dnf install nodejs -y
}

mongo_repo() {
  cat > /etc/yum.repos.d/mongo.repo <<'EOF'
[mongodb-org-7.0]
name=MongoDB Repository
baseurl=https://repo.mongodb.org/yum/redhat/9/mongodb-org/7.0/x86_64/
enabled=1
gpgcheck=0
EOF
}

rabbitmq_repo() {
  cat > /etc/yum.repos.d/rabbitmq.repo <<'EOF'
[modern-erlang]
name=modern-erlang-el9
baseurl=https://yum1.rabbitmq.com/erlang/el/9/$basearch
        https://yum2.rabbitmq.com/erlang/el/9/$basearch
repo_gpgcheck=1
enabled=1
gpgkey=https://github.com/rabbitmq/signing-keys/releases/download/3.0/cloudsmith.rabbitmq-erlang.E495BB49CC4BBE5B.key
gpgcheck=1
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
metadata_expire=300
pkg_gpgcheck=1
autorefresh=1
type=rpm-md

[modern-erlang-noarch]
name=modern-erlang-el9-noarch
baseurl=https://yum1.rabbitmq.com/erlang/el/9/noarch
        https://yum2.rabbitmq.com/erlang/el/9/noarch
repo_gpgcheck=1
enabled=1
gpgkey=https://github.com/rabbitmq/signing-keys/releases/download/3.0/cloudsmith.rabbitmq-erlang.E495BB49CC4BBE5B.key
       https://github.com/rabbitmq/signing-keys/releases/download/3.0/rabbitmq-release-signing-key.asc
gpgcheck=1
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
metadata_expire=300
pkg_gpgcheck=1
autorefresh=1
type=rpm-md

[rabbitmq-el9]
name=rabbitmq-el9
baseurl=https://yum2.rabbitmq.com/rabbitmq/el/9/$basearch
        https://yum1.rabbitmq.com/rabbitmq/el/9/$basearch
repo_gpgcheck=1
enabled=1
gpgkey=https://github.com/rabbitmq/signing-keys/releases/download/3.0/cloudsmith.rabbitmq-server.9F4587F226208342.key
       https://github.com/rabbitmq/signing-keys/releases/download/3.0/rabbitmq-release-signing-key.asc
gpgcheck=1
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
metadata_expire=300
pkg_gpgcheck=1
autorefresh=1
type=rpm-md

[rabbitmq-el9-noarch]
name=rabbitmq-el9-noarch
baseurl=https://yum2.rabbitmq.com/rabbitmq/el/9/noarch
        https://yum1.rabbitmq.com/rabbitmq/el/9/noarch
repo_gpgcheck=1
enabled=1
gpgkey=https://github.com/rabbitmq/signing-keys/releases/download/3.0/cloudsmith.rabbitmq-server.9F4587F226208342.key
       https://github.com/rabbitmq/signing-keys/releases/download/3.0/rabbitmq-release-signing-key.asc
gpgcheck=1
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
metadata_expire=300
pkg_gpgcheck=1
autorefresh=1
type=rpm-md
EOF
}



# This instance installs and starts the services in the app role.
role_app() {
  require_dns mongodb redis mysql cart
  ensure_user

  log "User service (Node.js, port 8080)"
  install_node
  fetch user /app/user
  (cd /app/user && npm install)
  cat > /etc/systemd/system/user.service <<EOF
[Unit]
Description=User Service
After=network-online.target

[Service]
User=roboshop
Environment=REDIS_URL="redis://redis.${DOMAIN}:6379"
Environment=MONGO_URL="mongodb://mongodb.${DOMAIN}:27017/users"
ExecStart=/bin/node /app/user/server.js
SyslogIdentifier=user
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

  log "Shipping service (Java 25 + Maven, port 8081)"
  dnf module enable maven:3.9 -y
  dnf install maven java-25-openjdk-devel -y
  JBIN=$(ls -d /usr/lib/jvm/java-25-openjdk*/bin/java 2>/dev/null | head -1 || true)
  [ -n "$JBIN" ] || die "java-25-openjdk not found under /usr/lib/jvm"
  alternatives --set java "$JBIN"
  JAVA_HOME=$(dirname "$(dirname "$(readlink -f /usr/bin/java)")")
  export JAVA_HOME
  echo "export JAVA_HOME=$JAVA_HOME" > /etc/profile.d/java.sh
  java -version

  fetch shipping /app/shipping
  if [ ! -f /app/shipping/shipping.jar ]; then
    (cd /app/shipping && mvn clean package && mv -f target/shipping.jar shipping.jar)
  else
    echo "shipping.jar already built - skipping (delete it to rebuild)"
  fi
  cat > /etc/systemd/system/shipping.service <<EOF
[Unit]
Description=Shipping Service
After=network-online.target

[Service]
User=roboshop
Environment=CART_ENDPOINT=cart.${DOMAIN}:8080
Environment=DB_HOST=mysql.${DOMAIN}
Environment=DB_USER=shipping
Environment=DB_PASSWORD=${MYSQL_ROOT_PASS}
Environment=SERVER_PORT=8081
ExecStart=/bin/java -jar /app/shipping/shipping.jar
SyslogIdentifier=shipping
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  start user shipping

  log "Checks (roboshop-app)"
  check_http http://localhost:8080/health
  check_http http://localhost:8081/actuator/health
  echo "Next: run 'sudo bash roboshop.sh cart' on roboshop-cart"
}

log "Starting RoboShop app server setup (log: $LOG)"
dnf install unzip -y
role_app
log "Setup completed for the app server"
