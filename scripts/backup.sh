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
# Nor while a manual migration is unfinished (tilegather-migrate): the stack may be half-migrated, and that migration
# keeps its own backup from before it started.
if [ -e .migrate-in-progress ]; then
  echo "$(date '+%F %T') backup skipped: a manual migration is unfinished (.migrate-in-progress)" >&2; exit 1
fi
# wpcli_clear: succeeds only when Docker confirms that no WP-CLI container from a deploy (scripts/deploy.sh names
# them tilegather-deploy-wpcli; one cut off with its deploy can keep writing after the lock is released) remains.
# A finished or never-started one (exited, dead, created) is removed under the lock; docker rm refuses a container
# that is running by then. Anything else, including a Docker query that fails, refuses.
wpcli_clear() {
  local row id st svc dir
  if ! row=$(docker container ls -a --filter 'name=^tilegather-deploy-wpcli$' \
      --format '{{.ID}} {{.State}} {{.Label "com.docker.compose.service"}} {{.Label "com.docker.compose.project.working_dir"}}'); then
    echo "cannot ask Docker whether tilegather-deploy-wpcli exists" >&2; return 1
  fi
  [ -n "$row" ] || return 0
  read -r id st svc dir <<< "$row"
  # Only this checkout's wpcli run is ever removed: another application's container of that name is left alone.
  if [ "$svc" != wpcli ] || [ -z "$dir" ] || [ "$(realpath -m "$dir")" != "$(realpath "$APP_DIR")" ]; then
    echo "a container named tilegather-deploy-wpcli ($id) is not this site's wpcli run; check it by hand" >&2; return 1
  fi
  case "$st" in
    exited|dead|created)
      if docker rm "$id" >/dev/null; then return 0; fi
      echo "could not remove the finished WP-CLI container tilegather-deploy-wpcli" >&2; return 1 ;;
    *) echo "WP-CLI container tilegather-deploy-wpcli from an interrupted deploy is still $st." >&2
       echo "Let it finish (docker logs -f tilegather-deploy-wpcli) or stop it (docker stop tilegather-deploy-wpcli)." >&2
       return 1 ;;
  esac
}
if ! wpcli_clear; then echo "$(date '+%F %T') backup skipped: no backup tonight" >&2; exit 1; fi
# Nothing is read from .env here: the database settings are used inside the db container, where Compose set them.
# Every docker compose call uses exactly this file: no automatic discovery of compose.yaml & co., no override files,
# whatever the checkout or .env holds (Compose gives the environment precedence over .env).
export COMPOSE_FILE=docker-compose.yml
# docker compose exec picks containers by project and service labels: on this shared server every container of the
# project must be this checkout's, or the backup could read another application's database and files.
if ! PROJECT=$(docker compose config --format json | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])') \
  || [ -z "$PROJECT" ] \
  || ! ROWS=$(docker ps -a --filter "label=com.docker.compose.project=$PROJECT" \
       --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}'); then
  echo "$(date '+%F %T') backup skipped: cannot list the stack's containers" >&2; exit 1
fi
while read -r cid dir; do
  [ -n "$cid" ] || continue
  if [ -z "$dir" ] || [ "$(realpath -m "$dir")" != "$(realpath "$APP_DIR")" ]; then
    echo "$(date '+%F %T') backup skipped: Compose project $PROJECT has container $cid of ${dir:-an unknown directory}, not this site" >&2
    exit 1
  fi
done <<< "$ROWS"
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
