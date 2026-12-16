#!/bin/sh
# Nightly backup: database dump + uploads, keeps 14 days. Run from the repo directory on the server.
# Cron example: 30 3 * * * cd /opt/tilegather && sh scripts/backup.sh >> backups/backup.log 2>&1
set -eu
umask 077
cd "$(dirname "$0")/.."
. ./.env
mkdir -p backups
TS=$(date +%Y%m%d-%H%M)
docker compose exec -T db mariadb-dump -u"$DB_USER" -p"$DB_PASSWORD" --single-transaction --quick "$DB_NAME" | gzip > "backups/db-$TS.sql.gz"
docker compose exec -T wordpress tar -C /var/www/html/wp-content -czf - uploads > "backups/uploads-$TS.tgz"
find backups -name 'db-*.sql.gz' -mtime +14 -delete
find backups -name 'uploads-*.tgz' -mtime +14 -delete
echo "backup ok $TS"
