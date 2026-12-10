#!/bin/bash
# Evidence for the report: bootstrap, replication, roles, password policy, disks, ports.
R="$(dirname "$0")/ssm-run.sh"
echo "===== 1. bootstrap finished ====="
$R primary "ls /var/log/db-bootstrap.done; tail -n 3 /var/log/db-bootstrap.log"
$R replica "ls /var/log/db-bootstrap.done; tail -n 3 /var/log/db-bootstrap.log"
echo "===== 2. replication (replica) ====="
$R replica "mysql -e 'SHOW REPLICA STATUS\G' | grep -E 'Source_Host|Replica_IO_Running:|Replica_SQL_Running:|Seconds_Behind_Source|Last_(IO|SQL)_Error:'"
echo "===== 3. roles and password policy (primary) ====="
$R primary "db-selftest"
echo "===== 4. row written on the primary is on the replica ====="
sleep 3
$R replica "mysql -e 'SELECT * FROM boardgames.selftest'"
echo "===== 5. separate data disk and open ports (primary) ====="
$R primary "lsblk -o NAME,SIZE,MOUNTPOINT; df -h /data /var/lib/mysql; ss -tulpn"
echo "===== 6. services run as non-root ====="
$R primary "ps -o user:12,cmd -C mysqld; systemctl is-active mysql"
echo "===== 7. snapshots (primary) ====="
$R primary "export PATH=\$PATH:/snap/bin; tail -n 2 /var/log/db-snapshot.log"
