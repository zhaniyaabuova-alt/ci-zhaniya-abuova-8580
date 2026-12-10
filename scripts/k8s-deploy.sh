#!/bin/bash
# Deploys one image tag to the k3s cluster:
#   k8s/ manifests -> S3 -> the k3s server applies them (through SSM) and waits for the rollout.
# Usage: scripts/k8s-deploy.sh <image-tag>
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=${1:?usage: scripts/k8s-deploy.sh <image-tag>}
PREFIX=ci-zhaniya-abuova-8580
B=$PREFIX-files
REPO=$(aws ecr describe-repositories --repository-names "$PREFIX-app" \
  --query 'repositories[0].repositoryUri' --output text)
aws ecr describe-images --repository-name "$PREFIX-app" --image-ids imageTag="$TAG" >/dev/null ||
  { echo "image tag $TAG is not in ECR" >&2; exit 1; }
aws s3 sync k8s/ "s3://$B/deploy/k8s/" --delete --only-show-errors
aws s3 cp scripts/remote-deploy.sh "s3://$B/deploy/remote-deploy.sh" --only-show-errors
scripts/ssm-run.sh k3s-server "export AWS_DEFAULT_REGION=us-east-1; aws s3 cp s3://$B/deploy/remote-deploy.sh /tmp/remote-deploy.sh --only-show-errors && bash /tmp/remote-deploy.sh $REPO:$TAG"
