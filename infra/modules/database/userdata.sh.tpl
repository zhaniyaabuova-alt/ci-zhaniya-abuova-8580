#!/bin/bash
# MySQL ${role} server bootstrap (cloud-init, first boot only).
# No secrets here: passwords are read from Secrets Manager with the instance role.
set -euo pipefail
exec > >(tee -a /var/log/db-bootstrap.log) 2>&1
export DEBIAN_FRONTEND=noninteractive
export PATH=$PATH:/snap/bin
export AWS_DEFAULT_REGION=${region}
echo "bootstrap start $(date -u +%FT%TZ)"

# 1. Packages (retry: NAT may need a moment)
for i in 1 2 3 4 5 6; do
  apt-get update -y && break
  sleep 20
done
apt-get install -y mysql-server rsync unattended-upgrades netcat-openbsd gzip cron
systemctl stop mysql

for i in 1 2 3 4 5; do
  snap wait system seed.loaded
  snap install aws-cli --classic && break
  sleep 15
done
aws --version

# 2. Hardening: no SSH at all (access is through SSM Session Manager)
systemctl disable --now ssh.socket ssh.service 2>/dev/null || true
useradd --system --no-create-home --shell /usr/sbin/nologin dbbackup || true

# 3. Separate data disk: /data, and MySQL datadir bind-mounted from it
VOLID=$(echo "${volume_id}" | tr -d '-')
DEV=/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_$VOLID
for i in $(seq 1 60); do
  [ -e "$DEV" ] && break
  sleep 5
done
[ -e "$DEV" ] || { echo "data disk did not appear"; exit 1; }
blkid "$DEV" >/dev/null 2>&1 || mkfs.ext4 -q -L mysqldata "$DEV"
mkdir -p /data
UUID=$(blkid -s UUID -o value "$DEV")
echo "UUID=$UUID /data ext4 defaults,nofail 0 2" >> /etc/fstab
systemctl daemon-reload
mount /data
mkdir -p /data/mysql
rsync -a /var/lib/mysql/ /data/mysql/
chown mysql:mysql /data/mysql
echo "/data/mysql /var/lib/mysql none bind,nofail 0 0" >> /etc/fstab
systemctl daemon-reload
mount /var/lib/mysql

# 4. MySQL configuration: GTID replication, port 33060 closed
cat > /etc/mysql/mysql.conf.d/zz-platform.cnf <<CFG
[mysqld]
bind-address = 0.0.0.0
mysqlx = OFF
skip-name-resolve
server-id = ${server_id}
binlog_format = ROW
gtid_mode = ON
enforce_gtid_consistency = ON
log_replica_updates = ON
relay_log = relay-bin
binlog_expire_logs_seconds = 259200
innodb_buffer_pool_size = 512M
max_connections = 200
CFG
systemctl enable mysql
systemctl start mysql
for i in $(seq 1 30); do
  mysqladmin ping --silent && break
  sleep 2
done

# 5. Secrets from Secrets Manager (instance role, no keys)
getsec() {
  for i in 1 2 3 4 5 6 7 8 9 10; do
    aws secretsmanager get-secret-value --secret-id "${prefix}/$1" --query SecretString --output text && return 0
    sleep 10
  done
  return 1
}
ROOTPW=$(getsec mysql-root)
ADMINPW=$(getsec db-admin)
RWPW=$(getsec db-app-rw)
ROPW=$(getsec db-app-ro)
REPLPW=$(getsec db-replication)

# 6. Local setup, NOT replicated (sql_log_bin=0): password policy and root
mysql <<SQL
SET sql_log_bin = 0;
INSTALL COMPONENT 'file://component_validate_password';
SET PERSIST validate_password.length = ${pw_length};
SET PERSIST validate_password.policy = 'MEDIUM';
SET PERSIST validate_password.special_char_count = ${special_count};
ALTER USER 'root'@'localhost' IDENTIFIED WITH caching_sha2_password BY '$ROOTPW';
SQL
( umask 077; printf '[client]\nuser=root\npassword="%s"\n' "$ROOTPW" > /root/.my.cnf )

# 7. Role specific part
if [ "${role}" = "primary" ]; then
mysql <<SQL
CREATE DATABASE IF NOT EXISTS ${db_name};
CREATE USER IF NOT EXISTS 'admin'@'${host_pattern}' IDENTIFIED BY '$ADMINPW';
GRANT ALL PRIVILEGES ON ${db_name}.* TO 'admin'@'${host_pattern}' WITH GRANT OPTION;
CREATE USER IF NOT EXISTS 'app_rw'@'${host_pattern}' IDENTIFIED BY '$RWPW';
GRANT SELECT, INSERT, UPDATE, DELETE ON ${db_name}.* TO 'app_rw'@'${host_pattern}';
CREATE USER IF NOT EXISTS 'app_ro'@'${host_pattern}' IDENTIFIED BY '$ROPW';
GRANT SELECT ON ${db_name}.* TO 'app_ro'@'${host_pattern}';
CREATE USER IF NOT EXISTS 'repl'@'${host_pattern}' IDENTIFIED BY '$REPLPW';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'${host_pattern}';
SQL
fi

if [ "${role}" = "replica" ]; then
  # wait until the primary is up and has created the replication user
  for i in $(seq 1 80); do
    if MYSQL_PWD="$REPLPW" mysql -h ${primary_ip} -u repl -e "SELECT 1" >/dev/null 2>&1; then
      break
    fi
    sleep 15
  done
mysql <<SQL
SET sql_log_bin = 0;
CHANGE REPLICATION SOURCE TO SOURCE_HOST='${primary_ip}', SOURCE_USER='repl', SOURCE_PASSWORD='$REPLPW', SOURCE_AUTO_POSITION=1, SOURCE_SSL=1;
START REPLICA;
SQL
  sleep 20
  mysql -e "SET PERSIST read_only = ON; SET PERSIST super_read_only = ON;"
  mysql -e "SHOW REPLICA STATUS\G" | grep -E "Replica_IO_Running:|Replica_SQL_Running:|Seconds_Behind_Source|Last_(IO|SQL)_Error:" || true
fi

# 8. Backups: hourly EBS snapshot (both servers), logical dump every 30 min (replica)
touch /var/log/db-snapshot.log /var/log/db-logical-backup.log
chown dbbackup:dbbackup /var/log/db-snapshot.log /var/log/db-logical-backup.log

cat > /usr/local/bin/db-snapshot <<'SNP'
#!/bin/bash
# Snapshot of this server's MySQL data disk; deletes snapshots older than the retention.
set -euo pipefail
export PATH=$PATH:/snap/bin
export AWS_DEFAULT_REGION=${region}
VOL=${volume_id}
aws ec2 create-snapshot --volume-id "$VOL" \
  --description "${prefix} ${role} data disk" \
  --tag-specifications 'ResourceType=snapshot,Tags=[{Key=Project,Value=${prefix}},{Key=Role,Value=${role}},{Key=Name,Value=${prefix}-db-${role}-data}]' >/dev/null
CUT=$(date -u -d "${retention_days} days ago" +%s)
aws ec2 describe-snapshots --owner-ids self \
  --filters "Name=volume-id,Values=$VOL" "Name=tag:Project,Values=${prefix}" \
  --query "Snapshots[].[SnapshotId,StartTime]" --output text |
while read -r ID ST; do
  if [ -n "$ID" ] && [ "$(date -u -d "$ST" +%s)" -lt "$CUT" ]; then
    aws ec2 delete-snapshot --snapshot-id "$ID"
  fi
done
echo "snapshot ok $(date -u +%FT%TZ)"
SNP
chmod 0755 /usr/local/bin/db-snapshot
echo "5 * * * * dbbackup /usr/local/bin/db-snapshot >> /var/log/db-snapshot.log 2>&1" > /etc/cron.d/db-snapshot

if [ "${role}" = "replica" ]; then
  ( umask 077; printf '[client]\nuser=admin\npassword="%s"\n' "$ADMINPW" > /etc/mysql-backup.cnf )
  chown dbbackup:dbbackup /etc/mysql-backup.cnf
  chmod 0400 /etc/mysql-backup.cnf

cat > /usr/local/bin/db-logical-backup <<'BKP'
#!/bin/bash
# Logical backup of the app schema, uploaded to the bucket (lifecycle expires it).
set -euo pipefail
export PATH=$PATH:/snap/bin
export AWS_DEFAULT_REGION=${region}
TS=$(date -u +%Y%m%dT%H%M%SZ)
F=/var/tmp/${db_name}-$TS.sql.gz
trap 'rm -f "$F"' EXIT
mysqldump --defaults-extra-file=/etc/mysql-backup.cnf --host "$(hostname -I | awk '{print $1}')" \
  --single-transaction --no-tablespaces --routines --triggers --events --set-gtid-purged=OFF ${db_name} | gzip > "$F"
aws s3 cp "$F" "s3://${bucket}/backups/mysql/${db_name}-$TS.sql.gz" --only-show-errors
echo "backup ok $TS"
BKP
  chmod 0755 /usr/local/bin/db-logical-backup
  echo "*/30 * * * * dbbackup /usr/local/bin/db-logical-backup >> /var/log/db-logical-backup.log 2>&1" > /etc/cron.d/db-logical-backup
fi

# 9. Self test used for the report evidence (run it on the primary)
cat > /usr/local/bin/db-selftest <<'CHK'
#!/bin/bash
export PATH=$PATH:/snap/bin
export AWS_DEFAULT_REGION=${region}
H=$(hostname -I | awk '{print $1}')
pw() { aws secretsmanager get-secret-value --secret-id "${prefix}/$1" --query SecretString --output text; }
run() { echo "--- $1"; MYSQL_PWD="$(pw $3)" mysql -u "$2" -h "$H" -e "$4" 2>&1; }
mysql -e "CREATE TABLE IF NOT EXISTS ${db_name}.selftest (id INT PRIMARY KEY, note VARCHAR(50))"
run "app_rw INSERT (allowed)" app_rw db-app-rw "REPLACE INTO ${db_name}.selftest VALUES (1,'hello')"
run "app_ro SELECT (allowed)" app_ro db-app-ro "SELECT * FROM ${db_name}.selftest"
run "app_ro INSERT (must be DENIED)" app_ro db-app-ro "INSERT INTO ${db_name}.selftest VALUES (2,'x')"
run "app_rw CREATE TABLE (must be DENIED)" app_rw db-app-rw "CREATE TABLE ${db_name}.evil (id INT)"
run "admin reads mysql.user (must be DENIED)" admin db-admin "SELECT user FROM mysql.user"
echo "--- weak password, too short (must be REJECTED)"
mysql -e "CREATE USER 'weak1'@'${host_pattern}' IDENTIFIED BY 'Ab1!'" 2>&1
echo "--- weak password, long but no symbol (must be REJECTED)"
mysql -e "CREATE USER 'weak2'@'${host_pattern}' IDENTIFIED BY 'Abcdefghijklmn1234567'" 2>&1
echo "--- policy variables"
mysql -e "SHOW VARIABLES LIKE 'validate_password%'"
CHK
chmod 0755 /usr/local/bin/db-selftest

# first snapshot and first logical backup right away (also proves the IAM access)
runuser -u dbbackup -- /usr/local/bin/db-snapshot >> /var/log/db-snapshot.log 2>&1 || echo "WARN: first snapshot failed"
if [ "${role}" = "replica" ]; then
  runuser -u dbbackup -- /usr/local/bin/db-logical-backup >> /var/log/db-logical-backup.log 2>&1 || echo "WARN: first logical backup failed"
fi

unset ROOTPW ADMINPW RWPW ROPW REPLPW
touch /var/log/db-bootstrap.done
echo "bootstrap done $(date -u +%FT%TZ)"
