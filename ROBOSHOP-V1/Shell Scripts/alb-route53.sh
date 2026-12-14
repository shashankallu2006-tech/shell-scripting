#!/bin/bash
set -euo pipefail

# Public Route 53 zone and website hostname (an alias A record to the ALB).
public_hosted_zone_id="Z036590722IMMAFGRP5P5"
domain_name="roboshop.devaiops.store"

alb_name="ROBOSHOP"

if [ "$alb_name" = "REPLACE_WITH_YOUR_ALB_NAME" ]; then
  echo "Set alb_name to the exact ALB name first." >&2
  exit 1
fi

aws_region="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null || true)}}"
if [ -z "$aws_region" ]; then
  echo "Set AWS_REGION or configure a default AWS CLI region." >&2
  exit 1
fi

zone_is_private=$(aws route53 get-hosted-zone \
  --id "$public_hosted_zone_id" \
  --query 'HostedZone.Config.PrivateZone' \
  --output text)
if [ "$zone_is_private" != "False" ]; then
  echo "Hosted zone $public_hosted_zone_id is not a public zone." >&2
  exit 1
fi

lb_details=$(aws elbv2 describe-load-balancers \
  --names "$alb_name" \
  --region "$aws_region" \
  --query 'LoadBalancers[0].[DNSName,CanonicalHostedZoneId]' \
  --output text)

read -r alb_dns_name alb_canonical_zone_id <<< "$lb_details"
if [ -z "${alb_dns_name:-}" ] || [ "$alb_dns_name" = "None" ] || \
   [ -z "${alb_canonical_zone_id:-}" ] || [ "$alb_canonical_zone_id" = "None" ]; then
  echo "Could not find ALB '$alb_name' in region '$aws_region'." >&2
  exit 1
fi

change_batch=$(cat <<EOF
{
  "Changes": [{
    "Action": "UPSERT",
    "ResourceRecordSet": {
      "Name": "$domain_name",
      "Type": "A",
      "AliasTarget": {
        "HostedZoneId": "$alb_canonical_zone_id",
        "DNSName": "$alb_dns_name",
        "EvaluateTargetHealth": true
      }
    }
  }]
}
EOF
)

aws route53 change-resource-record-sets \
  --hosted-zone-id "$public_hosted_zone_id" \
  --change-batch "$change_batch"

echo "Updated public Alias A record: $domain_name -> $alb_dns_name"
