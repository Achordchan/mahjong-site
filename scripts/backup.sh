#!/bin/bash
# Nightly backup: database dump + uploads, keeps 14 days. Run from the repo directory on the server.
# Cron example: 30 3 * * * cd /opt/tilegather && sh scripts/backup.sh >> backups/backup.log 2>&1
# Re-run under bash when started with sh (the cron line above), for pipefail: a failed dump must not pass as a backup.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
. ./.env
mkdir -p backups
TS=$(date +%Y%m%d-%H%M)
# Written under temporary names and renamed only when complete, so a failed run never leaves a file that looks good.
trap 'rm -f "backups/.partial-db-$TS.sql.gz" "backups/.partial-uploads-$TS.tgz"' EXIT
# Password via MYSQL_PWD inside the container, so it never appears on a command line.
docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb-dump -u"$MARIADB_USER" --single-transaction --quick "$MARIADB_DATABASE"' \
  | gzip > "backups/.partial-db-$TS.sql.gz"
mv "backups/.partial-db-$TS.sql.gz" "backups/db-$TS.sql.gz"
docker compose exec -T wordpress tar -C /var/www/html/wp-content -czf - uploads > "backups/.partial-uploads-$TS.tgz"
mv "backups/.partial-uploads-$TS.tgz" "backups/uploads-$TS.tgz"
# Only the nightly files. Pre-deploy dumps (predeploy-*.sql.gz, deliberately not named db-*) belong to
# scripts/deploy.sh, which keeps its own count and must never lose the dump a failed deploy still needs; older
# versions of this script, which a code rollback can bring back, match only db-*.sql.gz and so leave them alone too.
find backups -maxdepth 1 -name 'db-*.sql.gz' -mtime +14 -delete
find backups -maxdepth 1 -name 'uploads-*.tgz' -mtime +14 -delete
echo "backup ok $TS"
