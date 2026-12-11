#!/bin/bash

set -Eeuo pipefail

# ------------------------------ USER SETTINGS ------------------------------
AWS_REGION="us-east-1"                
AMI_ID="ami-0220d79f3f480ecf5"    
SUBNET_ID="subnet-03a850902864af5f3"         
INSTANCE_TYPE="t3.micro"              
KEY_NAME="linux"

SG_DATA="sg-0ec4472e746fc999d"
SG_APP="sg-0a93ba2f351b678c7"
SG_CART="sg-049fe3ea9c49a8697"
SG_WEB="sg-0605f005f090e7366"

INSTANCE_PROFILE="${INSTANCE_PROFILE:-}"   # leave empty if you do not use an IAM instance profile

# ------------------------------ PRE-CHECK ---------------------------------
command -v aws >/dev/null 2>&1 || { echo "ERROR: Install AWS CLI first." >&2; exit 1; }

for value in "$AMI_ID" "$SUBNET_ID" "$KEY_NAME" "$SG_DATA" "$SG_APP" "$SG_CART" "$SG_WEB"; do
  if [[ "$value" == *REPLACE* ]]; then
    echo "ERROR: Replace all REPLACE_ME values in the USER SETTINGS section." >&2
    exit 1
  fi
done

for f in 01-data-server.sh 02-app-server.sh 03-cart-server.sh 04-web-server.sh; do
  [[ -f "$f" ]] || { echo "ERROR: $f not found in $(pwd) - run this from the folder that has the four server scripts." >&2; exit 1; }
done

AWS_DEFAULT_REGION="$AWS_REGION" aws sts get-caller-identity >/dev/null
echo "AWS account and credentials verified."
echo "Launching four instances in $AWS_REGION..."

launch_instance() {
  local name="$1" security_group="$2" user_data_file="$3"
  local args=(
    ec2 run-instances
    --image-id "$AMI_ID"
    --instance-type "$INSTANCE_TYPE"
    --key-name "$KEY_NAME"
    --subnet-id "$SUBNET_ID"
    --security-group-ids "$security_group"
    --user-data "file://$user_data_file"
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=roboshop-$name}]"
    --query 'Instances[0].InstanceId'
    --output text
  )
  if [[ -n "${INSTANCE_PROFILE:-}" ]]; then
    args+=(--iam-instance-profile "Name=${INSTANCE_PROFILE}")
  fi
  AWS_DEFAULT_REGION="$AWS_REGION" aws "${args[@]}"
}

# These scripts need to be in the current directory when you run this file.
DATA_ID=$(launch_instance data "$SG_DATA" 01-data-server.sh)
APP_ID=$(launch_instance app "$SG_APP" 02-app-server.sh)
CART_ID=$(launch_instance cart "$SG_CART" 03-cart-server.sh)
WEB_ID=$(launch_instance web "$SG_WEB" 04-web-server.sh)

cat <<SUMMARY

Launch requests submitted:
  data: $DATA_ID
  app:  $APP_ID
  cart: $CART_ID
  web:  $WEB_ID
SUMMARY