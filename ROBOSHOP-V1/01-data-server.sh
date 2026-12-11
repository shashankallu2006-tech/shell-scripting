#!/bin/bash
# RoboShop on RHEL 9 ? DATA SERVER
# Run this script as root on the matching EC2 instance only.
# Prerequisite: create the DNS records and security group rules in 05-security-groups.txt.
# Edit the configuration values below before running if your environment differs.
# Run: sudo bash 01-data-server.sh

set -Eeuo pipefail

ROLE="data"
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



# This instance installs and starts the services in the data role.
role_data() {
  require_dns rabbitmq cart user

  log "MongoDB 7.0"
  mongo_repo
  dnf install mongodb-org -y
  sed -i 's/127.0.0.1/0.0.0.0/' /etc/mongod.conf
  systemctl enable mongod
  systemctl restart mongod

  log "Redis 7"
  dnf module disable redis -y
  dnf module enable redis:7 -y
  dnf install redis -y
  sed -i -e 's/^bind 127.0.0.1.*/bind 0.0.0.0 -::1/' \
         -e 's/^protected-mode yes/protected-mode no/' /etc/redis/redis.conf
  systemctl enable redis
  systemctl restart redis

  log "MySQL 8.4"
  dnf module enable mysql:8.4 -y
  dnf install mysql-server -y
  systemctl enable --now mysqld
  if ! mysql -uroot -p"$MYSQL_ROOT_PASS" -e 'SELECT 1' &>/dev/null; then
    mysql -uroot -e "ALTER USER 'root'@'localhost' IDENTIFIED BY '$MYSQL_ROOT_PASS'; FLUSH PRIVILEGES;" \
      || mysql_secure_installation --set-root-pass "$MYSQL_ROOT_PASS"
  fi

  log "RabbitMQ"
  rabbitmq_repo
  dnf install erlang rabbitmq-server -y
  systemctl enable --now rabbitmq-server
  rabbitmqctl await_startup || sleep 20
  users=$(rabbitmqctl list_users 2>/dev/null || true)
  grep -q '^roboshop' <<<"$users" || rabbitmqctl add_user roboshop "$AMQP_PASS"
  rabbitmqctl set_permissions -p / roboshop ".*" ".*" ".*"

  log "Shipping master data (MySQL)"
  dbs=$(mysql -uroot -p"$MYSQL_ROOT_PASS" -N -e 'SHOW DATABASES' 2>/dev/null)
  if grep -qx cities <<<"$dbs"; then
    echo "cities database already loaded - skipping"
  else
    curl -fsSL -o /tmp/shipping-data.zip "$ART/shipping-v4.zip"
    rm -rf /tmp/shipping-db && mkdir -p /tmp/shipping-db
    unzip -oq /tmp/shipping-data.zip -d /tmp/shipping-db
    mysql -uroot -p"$MYSQL_ROOT_PASS" < /tmp/shipping-db/db/master-data.sql
    mysql -uroot -p"$MYSQL_ROOT_PASS" < /tmp/shipping-db/db/app-user.sql
  fi

  log "Payment (Python + gunicorn)"
  ensure_user
  dnf install python3.14 python3.14-pip -y
  fetch payment /app/payment
  python3.14 -m venv /app/payment/.venv
  /app/payment/.venv/bin/pip install -r /app/payment/requirements.txt
  cat > /etc/systemd/system/payment.service <<EOF
[Unit]
Description=Payment Service
After=network-online.target

[Service]
User=roboshop
WorkingDirectory=/app/payment
Environment=CART_HOST=cart.${DOMAIN}
Environment=CART_PORT=8080
Environment=USER_HOST=user.${DOMAIN}
Environment=USER_PORT=8080
Environment=AMQP_HOST=rabbitmq.${DOMAIN}
Environment=AMQP_USER=roboshop
Environment=AMQP_PASS=${AMQP_PASS}
ExecStart=/app/payment/.venv/bin/gunicorn --config gunicorn.conf.py --no-control-socket payment:app
SyslogIdentifier=payment
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

  log "Dispatch (Go)"
  dnf install golang -y
  fetch dispatch /app/dispatch
  (cd /app/dispatch && go build -o dispatch .)
  cat > /etc/systemd/system/dispatch.service <<EOF
[Unit]
Description=Dispatch Service
After=network-online.target

[Service]
User=roboshop
Environment=AMQP_HOST=rabbitmq.${DOMAIN}
Environment=AMQP_USER=roboshop
Environment=AMQP_PASS=${AMQP_PASS}
ExecStart=/app/dispatch/dispatch
SyslogIdentifier=dispatch
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  start payment dispatch

  log "Checks (roboshop-data)"
  for p in 27017 6379 3306 5672; do wait_port localhost "$p" && echo "OK   port $p"; done
  redis-cli ping
  check_http http://localhost:8080/health
  systemctl is-active dispatch
  echo "Next: run 'sudo bash roboshop.sh app' on roboshop-app"
}

log "Starting RoboShop data server setup (log: $LOG)"
dnf install unzip -y
role_data
log "Setup completed for the data server"
