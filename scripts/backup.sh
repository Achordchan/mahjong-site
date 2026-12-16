#!/bin/sh
# Nightly backup: database dump + uploads, keeps 14 days. Run from the repo directory on the server.
# Cron example: 30 3 * * * cd /opt/tilegather && sh scripts/backup.sh >> backups/backup.log 2>&1
set -eu
umask 077
cd "$(dirname "$0")/.."
. ./.env
mkdir -p backups
TS=$(date +%Y%m%d-%H%M)
# Password via MYSQL_PWD inside the container, so it never appears on a command line.
docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb-dump -u"$MARIADB_USER" --single-transaction --quick "$MARIADB_DATABASE"' | gzip > "backups/db-$TS.sql.gz"
docker compose exec -T wordpress tar -C /var/www/html/wp-content -czf - uploads > "backups/uploads-$TS.tgz"
find backups -name 'db-*.sql.gz' -mtime +14 -delete
find backups -name 'uploads-*.tgz' -mtime +14 -delete
echo "backup ok $TS"
