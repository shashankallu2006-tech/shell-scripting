#!/bin/bash
set -euo pipefail

ami_id="ami-0055977a6e828a4f4"
instance_type="t3.micro"
domain_name="devaiops.store"
hosted_zone_id="Z036590722IMMAFGRP5P5"

vpc_id="vpc-0310a90e823f82d27"
subnet_id="subnet-0d7406cce8da7bfb4"
key_name="linux"
sg_name="roboshop_data"

if [ "$#" -eq 0 ]; then
  echo "Usage: $0 web app cart data"
  exit 1
fi

sg_id=$(aws ec2 describe-security-groups \
  --filters "Name=group-name,Values=$sg_name" "Name=vpc-id,Values=$vpc_id" \
  --query 'SecurityGroups[0].GroupId' --output text)

if [ -z "$sg_id" ] || [ "$sg_id" = "None" ]; then
  echo "Security group '$sg_name' not found in $vpc_id" >&2
  exit 1
fi

for instance in "$@"; do
  echo "Creating instance: $instance"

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
    echo "Launch failed for $instance" >&2
    exit 1
  fi

  echo "$instance instance ID: $instance_id"
  aws ec2 wait instance-running --instance-ids "$instance_id"

  if [ "$instance" = "web" ]; then
    ip=$(aws ec2 describe-instances --instance-ids "$instance_id" \
      --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
    record="$domain_name"
  else
    ip=$(aws ec2 describe-instances --instance-ids "$instance_id" \
      --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)
    record="${instance}.${domain_name}"
  fi

  if [ -z "$ip" ] || [ "$ip" = "None" ]; then
    echo "Could not get an IP for $instance; skipping DNS update" >&2
    exit 1
  fi

  change_batch=$(cat <<EOF
{
  "Changes": [{
    "Action": "UPSERT",
    "ResourceRecordSet": {
      "Name": "$record",
      "Type": "A",
      "TTL": 60,
      "ResourceRecords": [{"Value": "$ip"}]
    }
  }]
}
EOF
)

  aws route53 change-resource-record-sets \
    --hosted-zone-id "$hosted_zone_id" \
    --change-batch "$change_batch"

  echo "Updated $record to $ip"
done