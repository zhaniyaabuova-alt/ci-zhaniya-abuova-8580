#!/bin/bash
# Usage: scripts/ssm-run.sh primary|replica|k3s-server 'shell command'
# Runs a command on a private server through SSM (no SSH) and prints the output.
# Exits non-zero if the command failed, so CI can use it too.
set -euo pipefail
PREFIX=ci-zhaniya-abuova-8580
case "$1" in
  primary | replica) NAME="$PREFIX-db-$1" ;;
  *) NAME="$PREFIX-$1" ;;
esac
ID=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=$NAME" "Name=instance-state-name,Values=running" \
  --query "Reservations[0].Instances[0].InstanceId" --output text)
if [ "$ID" = "None" ] || [ -z "$ID" ]; then
  echo "no running instance named $NAME" >&2
  exit 1
fi
# SSM runs without HOME, so mysql would not read /root/.my.cnf
CMDLINE="export HOME=/root; export PATH=\$PATH:/snap/bin:/usr/local/bin; $2"
ESC=$(printf '%s' "$CMDLINE" | sed 's/\\/\\\\/g; s/"/\\"/g')
CMD=$(aws ssm send-command --instance-ids "$ID" --document-name AWS-RunShellScript \
  --parameters "{\"commands\":[\"$ESC\"]}" --query Command.CommandId --output text)
sleep 2
S=Pending
for i in $(seq 1 150); do
  S=$(aws ssm get-command-invocation --command-id "$CMD" --instance-id "$ID" \
    --query Status --output text 2>/dev/null || echo Pending)
  case "$S" in Success | Failed | Cancelled | TimedOut) break ;; esac
  sleep 2
done
aws ssm get-command-invocation --command-id "$CMD" --instance-id "$ID" \
  --query '[StandardOutputContent,StandardErrorContent]' --output text
[ "$S" = "Success" ] || { echo "SSM status: $S" >&2; exit 1; }
