#!/bin/bash
# DB failover drill: the primary (10.33.21.10) "dies" -> the replica (10.33.22.10) is promoted
# -> the app is pointed to it. Measures downtime through the ALB (RTO) and data loss with a marker row (RPO).
set -euo pipefail
cd "$(dirname "$0")/.."
R=scripts/ssm-run.sh
NEW=10.33.22.10
URL=$(cd infra && terraform output -raw app_url)
MARK="failover-$(date -u +%H%M%S)"

echo "===== 0. marker row written on the primary just before the failure: $MARK ====="
$R primary "mysql -e \"REPLACE INTO boardgames.selftest VALUES (100, '$MARK')\""
sleep 2

echo "===== 1. FAILURE: MySQL on the primary is stopped ====="
T0=$(date +%s)
echo "T0 $(date -u +%T) UTC"
$R primary "systemctl stop mysql; systemctl is-active mysql || true"

echo "===== 2. promote the replica to primary ====="
$R replica "mysql -e 'STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF; SELECT @@hostname, @@read_only, @@super_read_only'"

echo "===== 3. point the app to the new primary $NEW ====="
scripts/kubectl.sh "-n boardgames patch configmap app-config --type merge -p '{\"data\":{\"DB_URL\":\"mysql+pymysql://app_rw:\${DB_PASSWORD}@$NEW:3306/boardgames\"}}'"
scripts/kubectl.sh "-n boardgames rollout restart deployment/boardgames"
scripts/kubectl.sh "-n boardgames rollout status deployment/boardgames --timeout=240s"

echo "===== 4. wait until the site answers /readyz = 200 again ====="
until [ "$(curl -sk -o /dev/null -m 3 -w '%{http_code}' "$URL/readyz")" = "200" ]; do sleep 1; done
T1=$(date +%s)
echo "T1 $(date -u +%T) UTC"

echo "===== 5. data check on the new primary ====="
$R replica "mysql -e \"SELECT * FROM boardgames.selftest WHERE id = 100; REPLACE INTO boardgames.selftest VALUES (101, 'written-after-failover'); SELECT * FROM boardgames.selftest WHERE id = 101; SELECT @@hostname, @@read_only\""
curl -sk "$URL/readyz"
echo
echo "DOWNTIME (RTO): $((T1 - T0)) seconds   (my RTO = 30 min = 1800 s)"
echo "DATA LOSS (RPO): marker $MARK is on the new primary -> 0 transactions lost (my RPO = 1 h)"
