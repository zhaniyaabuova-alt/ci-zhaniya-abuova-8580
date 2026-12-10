#!/bin/bash
# Creates the app table as the DB owner (root on the primary), so the app user app_rw
# keeps DML-only rights. Safe to run again. Same columns as app/db.py (Item).
set -euo pipefail
"$(dirname "$0")/ssm-run.sh" primary "mysql boardgames -e 'CREATE TABLE IF NOT EXISTS items (id INT NOT NULL AUTO_INCREMENT PRIMARY KEY, title VARCHAR(200) NOT NULL, description TEXT NOT NULL, created_at DATETIME NOT NULL, attachment_key VARCHAR(300) NULL, attachment_name VARCHAR(200) NULL, attachment_type VARCHAR(100) NULL) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4; SHOW TABLES; DESCRIBE items;'"
