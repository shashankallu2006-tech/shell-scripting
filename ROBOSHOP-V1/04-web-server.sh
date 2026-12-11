#!/bin/bash
# RoboShop on RHEL 9 ? WEB SERVER
# Run this script as root on the matching EC2 instance only.
# Prerequisite: create the DNS records and security group rules in 05-security-groups.txt.
# Edit the configuration values below before running if your environment differs.
# Run: sudo bash 04-web-server.sh

set -Eeuo pipefail

ROLE="web"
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



# This instance installs and starts the services in the web role.
role_web() {
  require_dns mongodb catalogue user cart shipping payment
  ensure_user

  log "Catalogue service (Node.js, port 8080)"
  install_node
  fetch catalogue /app
  (cd /app && npm install)
  cat > /etc/systemd/system/catalogue.service <<EOF
[Unit]
Description=Catalogue Service
After=network-online.target

[Service]
User=roboshop
Environment=MONGO_URL="mongodb://mongodb.${DOMAIN}:27017/catalogue"
ExecStart=/bin/node /app/server.js
SyslogIdentifier=catalogue
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

  log "Catalogue master data (loaded once)"
  mongo_repo
  dnf install mongodb-mongosh -y
  wait_port "mongodb.$DOMAIN" 27017
  count=$(mongosh --host "mongodb.$DOMAIN" --quiet \
            --eval 'db.getSiblingDB("catalogue").products.countDocuments()' 2>/dev/null | tr -dc '0-9' || true)
  if [ "${count:-0}" -eq 0 ]; then
    mongosh --host "mongodb.$DOMAIN" < /app/db/master-data.js
  else
    echo "products already loaded ($count) - skipping"
  fi
  start catalogue

  log "Frontend (Nginx 1.26)"
  dnf module disable nginx -y
  dnf module enable nginx:1.26 -y
  dnf install nginx -y
  systemctl enable --now nginx
  rm -rf /usr/share/nginx/html/*
  fetch frontend /usr/share/nginx/html

  cat > /etc/nginx/default.d/roboshop.conf <<'EOF'
server_tokens off;

add_header X-Request-Id $request_id always;
add_header X-Content-Type-Options nosniff always;
add_header X-Frame-Options SAMEORIGIN always;
add_header Referrer-Policy strict-origin-when-cross-origin always;

gzip on;
gzip_types text/css application/javascript application/json image/svg+xml;
gzip_min_length 1024;

proxy_http_version 1.1;
proxy_set_header Host              $host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Request-Id      $request_id;
proxy_hide_header X-Request-Id;
proxy_connect_timeout 5s;
proxy_read_timeout    30s;

location /api/catalogue/ { proxy_pass http://catalogue.@DOMAIN@:8080/; }
location /api/user/      { proxy_pass http://user.@DOMAIN@:8080/; }
location /api/cart/      { proxy_pass http://cart.@DOMAIN@:8080/; }
location /api/shipping/  { proxy_pass http://shipping.@DOMAIN@:8081/; }
location /api/payment/   { proxy_pass http://payment.@DOMAIN@:8080/; }

error_page 502 = @bad_gateway;
error_page 504 = @gateway_timeout;
location @bad_gateway {
    default_type application/json;
    return 502 '{"message":"service not reachable (502 Bad Gateway from nginx)"}';
}
location @gateway_timeout {
    default_type application/json;
    return 504 '{"message":"service did not answer in time (504 Gateway Timeout from nginx)"}';
}

location = /health {
    stub_status on;
    access_log off;
}

location /images/ {
    expires 1h;
    try_files $uri /images/placeholder.jpg;
}

location /assets/ {
    expires max;
    try_files $uri =404;
}

location / {
    expires -1;
    try_files $uri $uri/ /index.html;
}
EOF
  sed -i "s/@DOMAIN@/$DOMAIN/g" /etc/nginx/default.d/roboshop.conf

  if [ "$(getenforce 2>/dev/null || echo Disabled)" = "Enforcing" ]; then
    setsebool -P httpd_can_network_connect 1
  fi
  nginx -t
  systemctl restart nginx

  if [ -n "${DUCK_DOMAIN:-}" ] && [ -n "${DUCK_TOKEN:-}" ]; then
    log "DuckDNS auto-update (${DUCK_DOMAIN}.duckdns.org)"
    mkdir -p /opt/duckdns
    cat > /opt/duckdns/update.sh <<EOF
#!/bin/bash
curl -s "https://www.duckdns.org/update?domains=${DUCK_DOMAIN}&token=${DUCK_TOKEN}&ip=" -o /opt/duckdns/last.log
EOF
    chmod 700 /opt/duckdns/update.sh
    dnf install cronie -y
    systemctl enable --now crond
    printf '%s\n' '@reboot root /opt/duckdns/update.sh' \
                  '*/5 * * * * root /opt/duckdns/update.sh' > /etc/cron.d/duckdns
    /opt/duckdns/update.sh
    echo "DuckDNS answer: $(cat /opt/duckdns/last.log)   (OK = updated, KO = wrong name or token)"
  else
    warn "DuckDNS skipped. Re-run with DUCK_DOMAIN=<name> DUCK_TOKEN=<token> to enable it."
  fi

  log "Checks (roboshop-web)"
  check_http http://localhost:8080/health
  for s in catalogue/health user/health cart/health shipping/actuator/health payment/health; do
    check_http "http://localhost/api/$s"
  done
  echo "Open http://<this server's public IP> or your DuckDNS name in a browser."
}

log "Starting RoboShop web server setup (log: $LOG)"
dnf install unzip -y
role_web
log "Setup completed for the web server"
