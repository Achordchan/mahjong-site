#!/bin/bash
# Server-side deploy for Tilegather: back up the database, fast-forward /opt/tilegather to origin/main,
# restart changed containers, re-run the idempotent WordPress setup and the content import, then health-check.
#
# GitHub Actions reaches this through a dedicated SSH key whose authorized_keys line forces this command, so
# that key can run nothing else. The forced command points at an installed copy outside the repo
# (/usr/local/sbin/tilegather-deploy): pulling a new version of this file does not change what the key may run.
# Install or update the copy by hand: install -m 755 /opt/tilegather/scripts/deploy.sh /usr/local/sbin/tilegather-deploy
#
# It never touches other sites, host nginx, the .env file, blog_public or the coming-soon switch.
set -euo pipefail
APP_DIR=/opt/tilegather
BRANCH=main
LOCK=/tmp/tilegather-deploy.lock

exec 9>"$LOCK"
if ! flock -n 9; then echo "another deploy is running"; exit 75; fi

cd "$APP_DIR"
. ./.env
log() { echo "[$(date -u +%H:%M:%S)] $*"; }

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  log "ERROR: tracked files changed on the server; refusing to deploy over them"; git status --short --untracked-files=no; exit 1
fi

OLD=$(git rev-parse HEAD)
git fetch --quiet origin "$BRANCH"
NEW=$(git rev-parse FETCH_HEAD)
log "server at ${OLD:0:7}, origin/$BRANCH at ${NEW:0:7}"

mkdir -p backups
TS=$(date +%Y%m%d-%H%M%S)
docker compose exec -T db mariadb-dump -u"$DB_USER" -p"$DB_PASSWORD" --single-transaction --quick "$DB_NAME" \
  | gzip > "backups/db-predeploy-$TS.sql.gz"
log "database backup backups/db-predeploy-$TS.sql.gz"
# Keep only the newest KEEP pre-deploy dumps so frequent deploys cannot fill the disk
# (the nightly scripts/backup.sh keeps its own copies for 14 days).
KEEP=10
ls -1t backups/db-predeploy-*.sql.gz 2>/dev/null | tail -n +$((KEEP + 1)) | xargs -r rm -f

git merge --ff-only --quiet FETCH_HEAD
docker compose up -d 2>&1 | tail -n 20
docker compose --profile tools run --rm -T wpcli sh /scripts/setup-wordpress.sh 2>&1 | tail -n 20
docker compose --profile tools run --rm -T wpcli wp eval-file /scripts/import-content.php 2>&1 | tail -n 40

i=0; code=000
while [ $i -lt 12 ]; do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: tilegather.com' -H 'X-Forwarded-Proto: https' "http://127.0.0.1:${BIND_PORT:-38090}/" || true)
  [ "$code" = 200 ] && break
  i=$((i + 1)); sleep 5
done
if [ "$code" != 200 ]; then
  log "ERROR: home page returned $code after deploy. Roll back code with: cd $APP_DIR && git reset --hard $OLD && docker compose up -d"
  exit 1
fi
log "deployed $(git log -1 --format='%h %s') (home page 200)"
