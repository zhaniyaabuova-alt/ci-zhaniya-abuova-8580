#!/bin/bash
# Usage: scripts/ssm-run.sh primary|replica 'shell command'
# Runs a command on a DB server through SSM and prints the output.
set -euo pipefail
PREFIX=ci-zhaniya-abuova-8580
ID=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=$PREFIX-db-$1" "Name=instance-state-name,Values=running" \
  --query "Reservations[0].Instances[0].InstanceId" --output text)
ESC=$(printf '%s' "$2" | sed 's/\\/\\\\/g; s/"/\\"/g')
CMD=$(aws ssm send-command --instance-ids "$ID" --document-name AWS-RunShellScript \
  --parameters "{\"commands\":[\"$ESC\"]}" --query Command.CommandId --output text)
sleep 2
for i in $(seq 1 60); do
  S=$(aws ssm get-command-invocation --command-id "$CMD" --instance-id "$ID" \
    --query Status --output text 2>/dev/null || echo Pending)
  case "$S" in Success|Failed|Cancelled|TimedOut) break ;; esac
  sleep 2
done
aws ssm get-command-invocation --command-id "$CMD" --instance-id "$ID" \
  --query '[StandardOutputContent,StandardErrorContent]' --output text
