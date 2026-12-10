#!/bin/bash
# Runs ON the k3s server (started by scripts/k8s-deploy.sh through SSM).
# 1) fresh ECR pull secret  2) Kubernetes Secret built from Secrets Manager (never in git)
# 3) apply manifests with the image tag  4) wait for the rollout; fail if readiness probes fail.
set -euo pipefail
IMAGE=${1:?usage: remote-deploy.sh <repo:tag>}
TAG=${IMAGE##*:}
PREFIX=ci-zhaniya-abuova-8580
NS=boardgames
export AWS_DEFAULT_REGION=us-east-1
K="k3s kubectl"
D=/opt/k8s
rm -rf "$D" && mkdir -p "$D"
aws s3 sync "s3://$PREFIX-files/deploy/k8s/" "$D/" --only-show-errors

$K apply -f "$D/00-namespace.yaml"
/usr/local/bin/ecr-pull-secret

# Secret files only for root, removed right after use
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
chmod 700 "$T"
aws secretsmanager get-secret-value --secret-id "$PREFIX/db-app-rw" --query SecretString --output text >"$T/db-password"
aws secretsmanager get-secret-value --secret-id "$PREFIX/app-secret-key" --query SecretString --output text >"$T/secret-key"
$K -n "$NS" create secret generic app-secrets \
  --from-file=db-password="$T/db-password" --from-file=secret-key="$T/secret-key" \
  --dry-run=client -o yaml | $K apply -f -

for f in 10-configmap 30-service 40-ingress 50-hpa 60-pdb; do
  $K apply -f "$D/$f.yaml"
done
sed -e "s|IMAGE_PLACEHOLDER|$IMAGE|" -e "s|TAG_PLACEHOLDER|\"$TAG\"|" "$D/20-deployment.yaml" | $K apply -f -
$K -n "$NS" annotate deployment/boardgames kubernetes.io/change-cause="image $TAG" --overwrite

if ! $K -n "$NS" rollout status deployment/boardgames --timeout=240s; then
  echo "ROLLOUT FAILED"
  $K -n "$NS" get pods -o wide
  $K -n "$NS" describe pods | tail -n 40
  exit 1
fi
$K -n "$NS" get pods -o wide
echo "DEPLOYED $IMAGE"
