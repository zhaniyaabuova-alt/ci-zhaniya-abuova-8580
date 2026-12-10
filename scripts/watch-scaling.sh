#!/bin/bash
# Records pod and node scaling every 20 s into evidence/scaling.csv (for the load-test graphs).
# Usage: scripts/watch-scaling.sh [minutes]
set -uo pipefail
cd "$(dirname "$0")/.."
MIN=${1:-20}
ASG=ci-zhaniya-abuova-8580-asg-k3s-agents
OUT=evidence/scaling.csv
mkdir -p evidence
echo "time_utc,hpa_cpu_pct,pods,ready_nodes,asg_desired,asg_inservice" | tee "$OUT"
END=$(($(date +%s) + MIN * 60))
while [ "$(date +%s)" -lt "$END" ]; do
  K=$(scripts/ssm-run.sh k3s-server "k3s kubectl -n boardgames get hpa boardgames -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization} {.status.currentReplicas}'; echo; k3s kubectl get nodes --no-headers | grep -c ' Ready '" 2>/dev/null | tr -s ' \t\n' ' ')
  A=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --query "AutoScalingGroups[0].[DesiredCapacity, length(Instances[?LifecycleState=='InService'])]" --output text | tr -s ' \t' ' ')
  set -- $K
  echo "$(date -u +%T),${1:-},${2:-},${3:-},$(echo $A | cut -d' ' -f1),$(echo $A | cut -d' ' -f2)" | tee -a "$OUT"
  sleep 20
done
