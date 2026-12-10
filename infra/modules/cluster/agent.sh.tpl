#!/bin/bash
# k3s AGENT bootstrap (launch template of the Auto Scaling Group).
# Joins the cluster at boot; the token comes from Secrets Manager, never from this file.
set -euo pipefail
exec > >(tee -a /var/log/k3s-bootstrap.log) 2>&1
export DEBIAN_FRONTEND=noninteractive
export AWS_DEFAULT_REGION=${region}
echo "bootstrap start $(date -u +%FT%TZ)"

for i in 1 2 3 4 5 6; do
  apt-get update -y && break
  sleep 20
done
apt-get install -y unattended-upgrades curl unzip
for i in 1 2 3 4 5; do
  curl -fsSL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/awscliv2.zip && break
  sleep 15
done
unzip -q -o /tmp/awscliv2.zip -d /tmp
/tmp/aws/install --update

systemctl disable --now ssh.socket ssh.service 2>/dev/null || true

IMDS=$(curl -sX PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS" http://169.254.169.254/latest/meta-data/placement/availability-zone)
MYIP=$(hostname -I | awk '{print $1}')

for i in $(seq 1 10); do
  K3S_TOKEN=$(aws secretsmanager get-secret-value --secret-id "${prefix}/k3s-token" --query SecretString --output text) && break
  sleep 10
done
[ -n "$K3S_TOKEN" ] || { echo "no k3s token"; exit 1; }

# wait for the k3s server API (up to 15 min)
for i in $(seq 1 90); do
  curl -ksf https://${server_ip}:6443/ping >/dev/null && break
  sleep 10
done

for i in 1 2 3 4 5; do
  curl -sfL https://get.k3s.io -o /tmp/k3s-install.sh && break
  sleep 15
done
INSTALL_K3S_VERSION='${k3s_version}' K3S_URL="https://${server_ip}:6443" K3S_TOKEN="$K3S_TOKEN" \
  sh /tmp/k3s-install.sh agent \
  --node-ip "$MYIP" \
  --node-label "topology.kubernetes.io/zone=$AZ"
unset K3S_TOKEN

touch /var/log/k3s-bootstrap.done
echo "bootstrap done $(date -u +%FT%TZ)"
