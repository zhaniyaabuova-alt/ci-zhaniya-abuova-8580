#!/bin/bash
# Usage: scripts/kubectl.sh get pods -n boardgames -o wide
# Runs kubectl on the k3s server through SSM (the API is private, no kubeconfig leaves the server).
exec "$(dirname "$0")/ssm-run.sh" k3s-server "k3s kubectl $*"
