#!/bin/bash
# Builds the app image for linux/amd64 and pushes it to ECR with an immutable tag (git SHA).
# Usage: scripts/build-push.sh [tag]     (default tag: short git SHA of HEAD)
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX=ci-zhaniya-abuova-8580
TAG=${1:-$(git rev-parse --short HEAD)}
REPO=$(aws ecr describe-repositories --repository-names "$PREFIX-app" \
  --query 'repositories[0].repositoryUri' --output text)
aws ecr get-login-password --region us-east-1 |
  docker login --username AWS --password-stdin "${REPO%%/*}"
docker buildx build --platform linux/amd64 -t "$REPO:$TAG" --push .
echo "pushed $REPO:$TAG"
