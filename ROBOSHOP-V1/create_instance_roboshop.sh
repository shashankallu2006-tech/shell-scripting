#!/bin/bash
# Create the four RoboShop EC2 instances.
#
# Before running:
# 1. Edit every value in the USER SETTINGS section.
# 2. Create four security groups manually and enter their IDs below.
# 3. Keep this file and the four deployment scripts in the same folder.
# 4. Run from a machine with AWS CLI configured and permission to launch EC2.
#
# The instance user-data runs the matching setup script on first boot.
# For AWS console launches instead, create instances manually and run each
# matching 0x-*-server.sh script on its instance.

set -Eeuo pipefail

# ------------------------------ USER SETTINGS ------------------------------
AWS_REGION="us-east-1"                 # Change to your AWS region
AMI_ID="ami-0055977a6e828a4f4"    # RHEL 9 AMI in us-east-1
SUBNET_ID="subnet-01749e9a05c981365 "          # Shared subnet for all four instances
INSTANCE_TYPE="t3.micro"              # Instance size
KEY_NAME="linux"   # Existing EC2 key pair name

# Create these security groups manually in AWS and paste their IDs here.
# Configure their rules using 05-security-groups.txt.
SG_DATA="sg-0ec4472e746fc999d"
SG_APP="sg-0a93ba2f351b678c7"
SG_CART="sg-049fe3ea9c49a8697"
SG_WEB="sg-0605f005f090e7366"

# Optional IAM instance profile name. Leave empty if not needed.
INSTANCE_PROFILE="${INSTANCE_PROFILE:-}"

# ------------------------------ PRE-FLIGHT ---------------------------------
command -v aws >/dev/null 2>&1 || { echo "ERROR: Install AWS CLI first." >&2; exit 1; }

for value in "$AMI_ID" "$SUBNET_ID" "$KEY_NAME" "$SG_DATA" "$SG_APP" "$SG_CART" "$SG_WEB"; do
  if [[ "$value" == *REPLACE* ]]; then
    echo "ERROR: Replace all REPLACE_ME values in the USER SETTINGS section." >&2
    exit 1
  fi
done

AWS_REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null || true)}}"

if [[ -z "$AWS_REGION" ]]; then
  echo "ERROR: Set AWS_REGION or configure a default AWS CLI region." >&2
  exit 1
fi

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

Wait for EC2 status checks and the RoboShop scripts to finish. Review each
instance's console output or /var/log/roboshop-setup.log. Configure private DNS
records before the deployments that require them; the scripts wait for DNS.
SUMMARY
