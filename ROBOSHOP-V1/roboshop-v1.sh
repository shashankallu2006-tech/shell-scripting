#!/bin/bash

ami_id="ami-0055977a6e828a4f4"
instance_type="t3.micro"
domain_name="devaiops.store"
hosted_zone_id="Z036590722IMMAFGRP5P5"

# ---- added: network settings (fill these in) ----
vpc_id="vpc-0310a90e823f82d27"            # the VPC your subnet belongs to
subnet_id="subnet-0d7406cce8da7bfb4"      # a public subnet in that VPC
key_name="linux"                 # your key pair name, needed to SSH in
sg_name="roboshop_data"          # your security group name (must be in that VPC)

case "$vpc_id $subnet_id" in
    *xxxx*) echo "Edit vpc_id and subnet_id at the top of the script first."; exit 1 ;;
esac

# added: --security-groups (names) only works in a default VPC, so look up the group ID
sg_id=$(aws ec2 describe-security-groups \
        --filters "Name=group-name,Values=$sg_name" "Name=vpc-id,Values=$vpc_id" \
        --query 'SecurityGroups[0].GroupId' --output text)
if [ -z "$sg_id" ] || [ "$sg_id" == "None" ]; then
    echo "Security group '$sg_name' not found in $vpc_id"
    exit 1
fi
# -------------------------------------------------

for instance in $@
do
    echo "Creating instance: $instance"

    instance_id=$(aws ec2 run-instances \
            --image-id $ami_id \
            --instance-type $instance_type \
            --subnet-id $subnet_id \
            --security-group-ids $sg_id \
            --key-name $key_name \
            --associate-public-ip-address \
            --tag-specifications "ResourceType=instance,Tags=[{Key=linux,Value=roboshop.$instance}]" \
            --query 'Instances[0].InstanceId' \
            --output text
    )

    # added: stop if the launch failed, so no DNS record is written for nothing
    if [ -z "$instance_id" ] || [ "$instance_id" == "None" ]; then
        echo "Launch failed for $instance"
        exit 1
    fi

    echo "$instance instance ID: $instance_id"

    # added: wait until it is running, otherwise the public IP is still empty
    aws ec2 wait instance-running --instance-ids $instance_id

    if [ $instance != "roboshop.web" ]; then
        IP=$( aws ec2 describe-instances --instance-ids $instance_id \
             --query 'Reservations[].Instances[].PrivateIpAddress' --output text
        )
        r53_record="${instance}.${domain_name}"
    else
        IP=$( aws ec2 describe-instances --instance-ids $instance_id \
             --query 'Reservations[].Instances[].PublicIpAddress' --output text
        )
        r53_record="${domain_name}"
    fi

    # update R53 record
    echo "Record: ${r53_record}"
    aws route53 change-resource-record-sets \
    --hosted-zone-id $hosted_zone_id \
    --change-batch '{
        "Changes": [
            {
                "Action": "UPSERT",
                "ResourceRecordSet": {
                    "Name": "'$r53_record'",
                    "Type": "A",
                    "TTL": 1,
                    "ResourceRecords": [{"Value": "'$IP'"}]
                }
            }
        ]
    }'

    echo "Updated R53 record for $instance"
done