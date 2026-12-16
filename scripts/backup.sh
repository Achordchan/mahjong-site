#!/bin/bash
# Nightly backup: database dump + uploads, keeps 14 days.
# Runs as the installed copy /usr/local/sbin/tilegather-backup (see docs/deploy.md), outside the checkout, so a code
# rollback to an older commit cannot bring back a version without the lock and rollback checks below.
# Cron: 30 3 * * * /usr/local/sbin/tilegather-backup >> /opt/tilegather/backups/backup.log 2>&1
# Re-run under bash when started with sh, for pipefail: a failed dump must not pass as a backup.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail
umask 077
APP_DIR=/opt/tilegather
cd "$APP_DIR"
# The deploy lock, shared with deploys and rollbacks: never dump a database one of them is changing. Waits for a
# running one to finish (deploys and rollbacks take minutes).
exec 9>"$APP_DIR/.deploy.lock"
if ! flock -w 1800 9; then echo "$(date '+%F %T') backup skipped: a deploy or rollback still holds the lock after 30 min" >&2; exit 1; fi
# An unfinished full rollback can leave the database empty or half-restored; such a dump must never be kept as a
# nightly backup. Finish the rollback first (tilegather-rollback full).
if [ -e .restore-in-progress ]; then
  echo "$(date '+%F %T') backup skipped: a full database rollback is unfinished ($(cat .restore-in-progress))" >&2; exit 1
fi
# A WP-CLI container left by an interrupted deploy (scripts/deploy.sh names them tilegather-deploy-wpcli) may still
# be writing to the database; nothing may be backed up until it has stopped.
wpcli_state=$(docker container inspect -f '{{.State.Status}}' tilegather-deploy-wpcli 2>/dev/null || true)
case "$wpcli_state" in
  ""|exited|created|dead) ;;
  *) echo "$(date '+%F %T') backup skipped: WP-CLI container tilegather-deploy-wpcli from an interrupted deploy is still $wpcli_state; no backup tonight." >&2
     echo "Let it finish (docker logs -f tilegather-deploy-wpcli) or stop it (docker stop tilegather-deploy-wpcli)." >&2
     exit 1 ;;
esac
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
