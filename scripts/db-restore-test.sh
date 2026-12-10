#!/bin/bash
# Restore test: fresh logical backup -> restore into a NEW database -> check the data -> time vs RTO (30 min).
set -euo pipefail
R="$(dirname "$0")/ssm-run.sh"
B=ci-zhaniya-abuova-8580-files
echo "===== 1. fresh logical backup on the replica ====="
$R replica "runuser -u dbbackup -- /usr/local/bin/db-logical-backup"
echo "===== 2. restore the newest backup into a new database on the primary ====="
$R primary "export AWS_DEFAULT_REGION=us-east-1; set -e; START=\$(date +%s); echo \"start \$(date -u +%T) UTC\"; F=\$(aws s3 ls s3://$B/backups/mysql/ | sort | tail -n 1 | awk '{print \$4}'); echo \"backup file: \$F\"; aws s3 cp s3://$B/backups/mysql/\$F /tmp/restore.sql.gz --only-show-errors; mysql -e 'DROP DATABASE IF EXISTS boardgames_restore; CREATE DATABASE boardgames_restore'; gunzip -c /tmp/restore.sql.gz | mysql boardgames_restore; rm -f /tmp/restore.sql.gz; END=\$(date +%s); echo \"end   \$(date -u +%T) UTC\"; echo '--- tables and data in the restored database:'; mysql -e 'SHOW TABLES FROM boardgames_restore; SELECT * FROM boardgames_restore.selftest'; echo \"RESTORE TIME: \$((END-START)) seconds (my RTO = 30 min = 1800 s)\""
