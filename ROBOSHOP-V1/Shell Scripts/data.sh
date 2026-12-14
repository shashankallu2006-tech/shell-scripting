#!/bin/bash

user_id=$(id -u)

logs_folder="/var/log/roboshop"
script_name="$(basename "$0")"
logs_file="${logs_folder}/${script_name}.log"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
REPO_DIR="$PROJECT_DIR/Repositories"
CONFIG_DIR="$PROJECT_DIR/Configurations"
SERVICE_DIR="$PROJECT_DIR/Service Files"

domain_name="devaiops.store"

private_hosted_zone_id="Z0038571BE1NX9UF3LJ9"

R="\e[31m"
G="\e[32m"
Y="\e[33m"
N="\e[0m"

if [ "$user_id" -ne 0 ]; then
  echo "Please run this script with sudo access.."
  exit 1
fi

if [ "$private_hosted_zone_id" = "REPLACE_WITH_PRIVATE_HOSTED_ZONE_ID" ]; then
  echo "Set private_hosted_zone_id to your private Route 53 hosted zone ID first." >&2
  exit 1
fi

mkdir -p "$logs_folder"
echo "Script started execution at $(date '+%F %T')" &>> "$logs_file"

validate(){
  if [ "$1" -ne 0 ]; then
    echo -e "${2}..${R}FAILED${N}" | tee -a "$logs_file"
    exit 1
  else
    echo -e "${2}..${G}SUCCESS${N}" | tee -a "$logs_file"
  fi
}

timestamp(){
    date "+%F %T" 
}

################################### MongoDB Setup ########################################

echo "$(timestamp) [INFO] ==== Script started MongoDB Setup =====" | tee -a $logs_file
dnf install unzip -y &>> "$logs_file"
validate $? "Installing unzip"


cp "$REPO_DIR/mongo.repo" /etc/yum.repos.d/mongo.repo
validate $? "Adding MongoDB repo"

dnf install mongodb-org -y &>> "$logs_file"
validate $? "Installing MongoDB"

systemctl enable mongod &>> "$logs_file"
systemctl start mongod &>> "$logs_file"
validate $? "Enabling and starting MongoDB"

sed -i 's/127.0.0.1/0.0.0.0/g' /etc/mongod.conf
validate $? "Allowing remote MongoDB connections"

systemctl restart mongod &>> "$logs_file"
validate $? "Restarting MongoDB"

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed MongoDB Setup =====" | tee -a $logs_file

######################################## Redis ###########################################

echo "$(timestamp) [INFO] ==== Script started MongoDB Setup =====" | tee -a $logs_file

dnf module disable redis -y &>> "$logs_file"
dnf module enable redis:7 -y &>> "$logs_file"
dnf install redis -y &>> "$logs_file"
validate $? "Enabling and installing Redis"

sed -i -e 's/^bind 127.0.0.1/bind 0.0.0.0/' \
       -e 's/^protected-mode yes/protected-mode no/' /etc/redis/redis.conf
validate $? "Configuring Redis remote access"

systemctl enable redis &>> "$logs_file"
systemctl start redis &>> "$logs_file"
validate $? "Enabling and starting Redis"

######################################### MySQL ##########################################

echo "$(timestamp) [INFO] ==== Script started MongoDB Setup =====" | tee -a $logs_file

dnf module enable mysql:8.4 -y &>> "$logs_file"
validate $? "Enabling MySQL module"

dnf install mysql-server -y &>> "$logs_file"
validate $? "Installing MySQL"

systemctl enable mysqld &>> "$logs_file"
systemctl start mysqld &>> "$logs_file"
validate $? "Enabling and starting MySQL"

mysql_secure_installation --set-root-pass 'RoboShop@1' &>> "$logs_file"
validate $? "Setting the MySQL root password"

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed RabbitMQ Setup =====" | tee -a $logs_file

######################################## RabbitMQ ########################################

echo "$(timestamp) [INFO] ==== Script started RabbitMQ Setup =====" | tee -a $logs_file

cp "$REPO_DIR/rabbitmq.repo" /etc/yum.repos.d/rabbitmq.repo
validate $? "Adding RabbitMQ repo"

dnf install erlang rabbitmq-server -y &>> "$logs_file"
validate $? "Installing RabbitMQ"

systemctl enable rabbitmq-server &>> "$logs_file"
systemctl start rabbitmq-server &>> "$logs_file"
validate $? "Enabling and starting RabbitMQ"

rabbitmqctl list_users 2>> "$logs_file" | awk '{print $1}' | grep -qx 'roboshop'
if [ $? -ne 0 ]; then
  rabbitmqctl add_user roboshop roboshop123 &>> "$logs_file"
  validate $? "Creating RabbitMQ user for Roboshop"
else
  echo -e "$(date '+%F %T') RabbitMQ user already exists..${Y}SKIPPING${N}" | tee -a "$logs_file"
fi

rabbitmqctl set_permissions -p / roboshop ".*" ".*" ".*" &>> "$logs_file"
validate $? "Setting RabbitMQ permissions"

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed RabbitMQ Setup =====" | tee -a $logs_file

###################################### Route 53 records ##################################

echo "$(timestamp) [INFO] ==== Script started Route53 Records Setup =====" | tee -a $logs_file

# Install AWS CLI because this script uses it to update Route 53.
dnf install awscli-2 -y &>> "$logs_file"
validate $? "Installing AWS CLI"

# Read this EC2 instance's private IP using IMDSv2.
metadata_token=$(curl -fsS -X PUT \
  "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
validate $? "Getting EC2 metadata token"

data_private_ip=$(curl -fsS \
  -H "X-aws-ec2-metadata-token: $metadata_token" \
  "http://169.254.169.254/latest/meta-data/local-ipv4")
validate $? "Getting data instance private IP"

update_r53_record(){
  local record_name="$1"
  local change_batch
  change_batch=$(cat <<EOF
{
  "Changes": [{
    "Action": "UPSERT",
    "ResourceRecordSet": {
      "Name": "${record_name}.${domain_name}",
      "Type": "A",
      "TTL": 60,
      "ResourceRecords": [{"Value": "$data_private_ip"}]
    }
  }]
}
EOF
)

  aws route53 change-resource-record-sets \
    --hosted-zone-id "$private_hosted_zone_id" \
    --change-batch "$change_batch" >> "$logs_file" 2>&1
  validate $? "Updating ${record_name}.${domain_name}"
}

# These services all run on this same data instance, so their private DNS
# records all point to this instance's private IP.
for service in data mongodb redis mysql rabbitmq; do
  update_r53_record "$service"
done

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed Route 53 Records Setup =====" | tee -a $logs_file

######################################### PAYMENT ########################################

echo "$(timestamp) [INFO] ==== Script started Payment Setup =====" | tee -a $logs_file

dnf install python3.14 python3.14-pip -y &>> "$logs_file"
validate $? "Installing Python and pip"

if ! id roboshop &>> "$logs_file"; then
  useradd --system --home /app --shell /sbin/nologin \
    --comment "roboshop system user" roboshop &>> "$logs_file"
  validate $? "Creating system user"
else
  echo -e "$(date '+%F %T') System user roboshop already exists..${Y}SKIPPING${N}" | tee -a "$logs_file"
fi

rm -rf /app
validate $? "Removing old payment application"

mkdir -p /app
validate $? "Creating app directory"

curl -fL -o /tmp/payment.zip \
  https://raw.githubusercontent.com/daws-92s/roboshop-documentation/refs/heads/main/artifacts/payment-v4.zip \
  &>> "$logs_file"
validate $? "Downloading payment"

unzip -o /tmp/payment.zip -d /app &>> "$logs_file"
validate $? "Unzipping payment"

python3.14 -m venv /app/.venv &>> "$logs_file"
validate $? "Creating virtual environment"

/app/.venv/bin/pip install -r /app/requirements.txt &>> "$logs_file"
validate $? "Installing payment dependencies"

cp "$SERVICE_DIR/payment.service" /etc/systemd/system/payment.service
validate $? "Installing payment.service from script directory"

systemctl daemon-reload &>> "$logs_file"
validate $? "Reloading systemd"
systemctl enable payment &>> "$logs_file"
systemctl restart payment &>> "$logs_file"
validate $? "Enabling and starting payment"

echo "Script completed at $(date '+%F %T')" | tee -a "$logs_file"

echo "$(timestamp) [INFO] Script completed in $SECONDS seconds"
echo "$(timestamp) [INFO] ==== Script completed Payment Setup =====" | tee -a $logs_file
