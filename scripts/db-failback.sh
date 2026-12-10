#!/bin/bash
# After the failover drill: the old primary (10.33.21.10) rejoins as a replica of 10.33.22.10,
# catches up (GTID auto-position), then a planned switchover gives the original roles back.
set -euo pipefail
cd "$(dirname "$0")/.."
R=scripts/ssm-run.sh
P=ci-zhaniya-abuova-8580
OLD=10.33.21.10
NEW=10.33.22.10
CHG="REPLPW=\$(aws secretsmanager get-secret-value --region us-east-1 --secret-id $P/db-replication --query SecretString --output text); mysql -e \"CHANGE REPLICATION SOURCE TO SOURCE_HOST='SRC', SOURCE_USER='repl', SOURCE_PASSWORD='\$REPLPW', SOURCE_AUTO_POSITION=1, SOURCE_SSL=1; START REPLICA;\"; unset REPLPW"
STATUS="mysql -e 'SHOW REPLICA STATUS\G' | grep -E 'Source_Host|Replica_IO_Running:|Replica_SQL_Running:|Seconds_Behind_Source|Last_(IO|SQL)_Error:'"

echo "===== 1. old primary $OLD starts again as a read-only replica of $NEW ====="
$R primary "systemctl start mysql; sleep 5; mysql -e 'SET PERSIST super_read_only = ON'; ${CHG/SRC/$NEW}; sleep 10; $STATUS"

echo "===== 2. planned switchover: stop writes on $NEW, wait until $OLD has every transaction ====="
$R replica "mysql -e 'SET PERSIST super_read_only = ON'"
G=$($R replica "mysql -N -e 'SELECT @@GLOBAL.gtid_executed'" | tr -d ' \t\n')
echo "gtid_executed on $NEW: $G"
$R primary "mysql -N -e \"SELECT WAIT_FOR_EXECUTED_GTID_SET('$G', 60) AS waited\"; mysql -e 'STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only = OFF; SET PERSIST read_only = OFF; SELECT @@hostname, @@read_only'"

echo "===== 3. app back to $OLD ====="
scripts/kubectl.sh "-n boardgames patch configmap app-config --type merge -p '{\"data\":{\"DB_URL\":\"mysql+pymysql://app_rw:\${DB_PASSWORD}@$OLD:3306/boardgames\"}}'"
scripts/kubectl.sh "-n boardgames rollout restart deployment/boardgames"
scripts/kubectl.sh "-n boardgames rollout status deployment/boardgames --timeout=240s"

echo "===== 4. $NEW becomes the replica of $OLD again ====="
$R replica "${CHG/SRC/$OLD}; sleep 10; $STATUS"
