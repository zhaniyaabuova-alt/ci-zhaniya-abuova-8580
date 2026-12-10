#!/bin/bash
# k3s SERVER bootstrap (cloud-init, first boot only).
# No secrets here: the join token is read from Secrets Manager with the instance role.
set -euo pipefail
exec > >(tee -a /var/log/k3s-bootstrap.log) 2>&1
export DEBIAN_FRONTEND=noninteractive
export AWS_DEFAULT_REGION=${region}
echo "bootstrap start $(date -u +%FT%TZ)"

# 1. Packages + AWS CLI v2 (retry: NAT may need a moment)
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

# 2. Hardening: no SSH (access is through SSM Session Manager)
systemctl disable --now ssh.socket ssh.service 2>/dev/null || true

# 3. Zone of this VM -> node label topology.kubernetes.io/zone
IMDS=$(curl -sX PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS" http://169.254.169.254/latest/meta-data/placement/availability-zone)
MYIP=$(hostname -I | awk '{print $1}')

# 4. Join token from Secrets Manager
for i in $(seq 1 10); do
  K3S_TOKEN=$(aws secretsmanager get-secret-value --secret-id "${prefix}/k3s-token" --query SecretString --output text) && break
  sleep 10
done
[ -n "$K3S_TOKEN" ] || { echo "no k3s token"; exit 1; }

# 5. Traefik ingress is reached by the ALB through NodePort 30080 on every node
mkdir -p /var/lib/rancher/k3s/server/manifests
cat > /var/lib/rancher/k3s/server/manifests/traefik-config.yaml <<'YAML'
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: traefik
  namespace: kube-system
spec:
  valuesContent: |-
    deployment:
      replicas: 2
    service:
      type: NodePort
    ports:
      web:
        nodePort: 30080
YAML

# 6. k3s server (servicelb off: the cloud ALB is the load balancer)
for i in 1 2 3 4 5; do
  curl -sfL https://get.k3s.io -o /tmp/k3s-install.sh && break
  sleep 15
done
INSTALL_K3S_VERSION='${k3s_version}' K3S_TOKEN="$K3S_TOKEN" sh /tmp/k3s-install.sh server \
  --disable servicelb \
  --write-kubeconfig-mode 0600 \
  --node-ip "$MYIP" \
  --node-label "topology.kubernetes.io/zone=$AZ"
unset K3S_TOKEN

for i in $(seq 1 60); do
  k3s kubectl get nodes 2>/dev/null | grep -q " Ready" && break
  sleep 5
done
k3s kubectl get nodes -o wide

# 7. Image pull secret for ECR, built on the node (ECR tokens live 12 h -> refresh every 6 h and at boot)
cat > /usr/local/bin/ecr-pull-secret <<'SCR'
#!/bin/bash
set -euo pipefail
export AWS_DEFAULT_REGION=${region}
K="k3s kubectl"
$K create namespace ${namespace} --dry-run=client -o yaml | $K apply -f - >/dev/null
$K -n ${namespace} create secret docker-registry ecr-pull \
  --docker-server=${registry} --docker-username=AWS \
  --docker-password="$(aws ecr get-login-password)" \
  --dry-run=client -o yaml | $K apply -f - >/dev/null
echo "ecr-pull refreshed $(date -u +%FT%TZ)"
SCR
chmod 0700 /usr/local/bin/ecr-pull-secret
cat > /etc/cron.d/ecr-pull-secret <<'CRN'
0 */6 * * * root /usr/local/bin/ecr-pull-secret >> /var/log/ecr-pull-secret.log 2>&1
@reboot root sleep 90 && /usr/local/bin/ecr-pull-secret >> /var/log/ecr-pull-secret.log 2>&1
CRN
/usr/local/bin/ecr-pull-secret >> /var/log/ecr-pull-secret.log 2>&1 || echo "WARN: first ecr-pull-secret failed"

touch /var/log/k3s-bootstrap.done
echo "bootstrap done $(date -u +%FT%TZ)"
