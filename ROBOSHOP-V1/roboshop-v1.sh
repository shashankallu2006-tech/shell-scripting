#!/bin/bash
set -euo pipefail

ami_id="ami-0055977a6e828a4f4"
instance_type="t3.small"
domain_name="devaiops.store"
public_hosted_zone_id="Z036590722IMMAFGRP5P5"
vpc_id="vpc-0310a90e823f82d27"
subnet_id="subnet-0d7406cce8da7bfb4"
key_name="linux"

if [ "$#" -eq 0 ]; then
  echo "Usage: $0 web app cart data" >&2
  exit 1
fi

for instance in "$@"; do
  case "$instance" in
    web|app|cart|data) ;;
    *) echo "Unknown instance role: $instance (use web, app, cart, or data)" >&2; exit 1 ;;
  esac
done

for instance in "$@"; do
  case "$instance" in
    web)  sg_name="roboshop_web" ;;
    app)  sg_name="roboshop_app" ;;
    cart) sg_name="roboshop_cart" ;;
    data) sg_name="roboshop_data" ;;
  esac

  sg_id=$(aws ec2 describe-security-groups \
    --filters "Name=group-name,Values=$sg_name" "Name=vpc-id,Values=$vpc_id" \
    --query 'SecurityGroups[0].GroupId' --output text)

  if [ -z "$sg_id" ] || [ "$sg_id" = "None" ]; then
    echo "Security group '$sg_name' not found in $vpc_id; skipping launch." >&2
    exit 1
  fi

  echo "Creating instance: roboshop-$instance"

  instance_id=$(aws ec2 run-instances \
    --image-id "$ami_id" \
    --instance-type "$instance_type" \
    --subnet-id "$subnet_id" \
    --security-group-ids "$sg_id" \
    --key-name "$key_name" \
    --associate-public-ip-address \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=roboshop-$instance}]" \
    --query 'Instances[0].InstanceId' \
    --output text)

  if [ -z "$instance_id" ] || [ "$instance_id" = "None" ]; then
    echo "Launch failed for roboshop-$instance" >&2
    exit 1
  fi

  echo "roboshop-$instance instance ID: $instance_id"
  aws ec2 wait instance-running --instance-ids "$instance_id"

  aws ec2 describe-instances --instance-ids "$instance_id" \
    --query 'Reservations[0].Instances[0].{Name:Tags[?Key==`Name`]|[0].Value,PrivateIP:PrivateIpAddress,PublicIP:PublicIpAddress,State:State.Name}' \
    --output table

  if [ "$instance" = "web" ]; then
    web_public_ip=$(aws ec2 describe-instances --instance-ids "$instance_id" \
      --query 'Reservations[0].Instances[0].PublicIpAddress' \
      --output text)

    if [ -z "$web_public_ip" ] || [ "$web_public_ip" = "None" ]; then
      echo "The web instance has no public IP; skipping Route 53 update." >&2
      exit 1
    fi

    zone_is_private=$(aws route53 get-hosted-zone \
      --id "$public_hosted_zone_id" \
      --query 'HostedZone.Config.PrivateZone' \
      --output text)

    if [ "$zone_is_private" != "False" ]; then
      echo "Hosted zone $public_hosted_zone_id is not a public hosted zone." >&2
      exit 1
    fi

    change_batch=$(cat <<EOF
{
  "Changes": [{
    "Action": "UPSERT",
    "ResourceRecordSet": {
      "Name": "$domain_name",
      "Type": "A",
      "TTL": 60,
      "ResourceRecords": [{"Value": "$web_public_ip"}]
    }
  }]
}
EOF
)

    aws route53 change-resource-record-sets \
      --hosted-zone-id "$public_hosted_zone_id" \
      --change-batch "$change_batch"

    echo "Updated public DNS: $domain_name -> $web_public_ip"
  fi
done
