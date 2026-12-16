#!/bin/bash
# tilegather-migrate <commit>: apply by hand a commit that an automatic deploy refuses because it changes the stack's
# storage or mounts (another volume, a moved bind mount…; see "What a deploy refuses" in docs/deploy.md), and record
# it as the last successful deploy so later deploys compare against it.
# Runs as the installed copy /usr/local/sbin/tilegather-migrate, as root, in a terminal on the server.
#
# The commit must directly extend the last successful deploy and change nothing but docker-compose.yml: content,
# theme or setup changes go through a normal deploy first, so none is skipped. Steps, each stopping the script
# (and so the record) when it fails: take the deploy lock (deploys and backups wait); check that no failed deploy
# or rollback is pending; back up the database and uploads under names of their own; check the new Compose file;
# fast-forward the checkout; open a shell for the migration itself, which must exit successfully; ask for an
# explicit confirmation; check that every service runs the new configuration and that /, /shop/ and /guides/ load;
# only then record the commit in .deployed-commit.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail
umask 077
APP_DIR=/opt/tilegather
BRANCH=main
WANT=${1:-}
if ! [[ $WANT =~ ^[0-9a-f]{7,40}$ ]]; then echo "usage: $0 <commit>" >&2; exit 64; fi
stop() { echo "STOP: $*" >&2; exit 1; }

cd "$APP_DIR"
exec 9>"$APP_DIR/.deploy.lock"
flock -n 9 || stop "a deploy, rollback or backup is running; try again when it has finished"
export COMPOSE_FILE=docker-compose.yml

BASE=$(sed -n 1p .deployed-commit) || stop "cannot read .deployed-commit"
HEAD=$(git rev-parse HEAD)
git fetch --quiet origin "$BRANCH"
M=$(git rev-parse --verify --quiet "$WANT^{commit}") || stop "$WANT is not a commit on origin/$BRANCH"
git merge-base --is-ancestor "$M" FETCH_HEAD || stop "${M:0:7} is not on origin/$BRANCH"
[ ! -e .deploy-attempt ] && [ ! -e .deploy-pending ] && [ ! -e .restore-in-progress ] \
  || stop "a failed deploy or a rollback is unfinished; finish it first (docs/deploy.md, Rollback)"
[ -z "$(git status --porcelain --untracked-files=no)" ] || stop "tracked files changed on the server"
# The checkout is at the last deploy, or already at this commit when a previous run stopped after the update.
[ "$HEAD" = "$BASE" ] || [ "$HEAD" = "$M" ] || stop "the checkout is at ${HEAD:0:7}, not the last deploy ${BASE:0:7}"
git merge-base --is-ancestor "$BASE" "$M" || stop "${M:0:7} does not extend the last deploy ${BASE:0:7}"
CHANGED=$(git diff --name-only "$BASE" "$M")
[ "$CHANGED" = docker-compose.yml ] \
  || stop "${M:0:7} must change only docker-compose.yml since ${BASE:0:7} (it changes: $(echo $CHANGED)); deploy the rest first"

# Backup under the lock, with names of its own (commit, second and process id), published with ln, which never
# replaces an existing file: no run, even within the same second, can overwrite another run's files, and
# the nightly rotation (db-*, uploads-*) and the deploy's (predeploy-*) leave premigrate-* alone. Delete them by hand
# once the migration has proved itself.
mkdir -p backups
# A retry after the update (HEAD is already M) keeps the first run's backup, taken before anything changed, and does
# not add another copy of the half-migrated state.
FIRST=$(find backups -maxdepth 1 -name "premigrate-${M:0:7}-*.sql.gz" -print | sort | sed -n 1p)
if [ "$HEAD" = "$M" ] && [ -n "$FIRST" ] && [ -f "${FIRST%.sql.gz}-uploads.tgz" ]; then
  echo "backup: kept from the first run, $FIRST and ${FIRST%.sql.gz}-uploads.tgz"
else
  UNCHANGED="nothing was changed"
  [ "$HEAD" = "$BASE" ] || UNCHANGED="not recorded (the checkout is already at ${M:0:7})"
  ID="premigrate-${M:0:7}-$(date +%Y%m%d-%H%M%S)-$$"
  trap 'rm -f "backups/.partial-$ID.sql.gz" "backups/.partial-$ID.tgz"' EXIT
  docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb-dump -u"$MARIADB_USER" --single-transaction --quick "$MARIADB_DATABASE"' \
    | gzip > "backups/.partial-$ID.sql.gz" || stop "the database backup failed; $UNCHANGED"
  docker compose exec -T wordpress tar -C /var/www/html/wp-content -czf - uploads > "backups/.partial-$ID.tgz" \
    || stop "the uploads backup failed; $UNCHANGED"
  ln "backups/.partial-$ID.sql.gz" "backups/$ID.sql.gz" && ln "backups/.partial-$ID.tgz" "backups/$ID-uploads.tgz" \
    || stop "could not publish the backup $ID; $UNCHANGED"
  rm -f "backups/.partial-$ID.sql.gz" "backups/.partial-$ID.tgz"
  echo "backup: backups/$ID.sql.gz and backups/$ID-uploads.tgz"
fi

# The new docker-compose.yml must be valid with this directory's files and .env before the checkout moves.
CHECK=$(mktemp "$APP_DIR/.compose-check.XXXXXX.yml")
if ! git show "$M:docker-compose.yml" > "$CHECK" || ! docker compose --project-directory "$APP_DIR" -f "$CHECK" config -q; then
  rm -f "$CHECK"; stop "docker-compose.yml at ${M:0:7} is invalid; nothing was changed"
fi
rm -f "$CHECK"

git merge --ff-only --no-overwrite-ignore --quiet "$M"
echo "Checkout at ${M:0:7}; the deploy lock is held. Migrate now in this shell: copy and check the data, then"
echo "docker compose up -d --remove-orphans. Leave with 'exit' when done, or 'exit 1' to stop without recording."
bash -i || stop "the migration shell exited with an error: not recorded. Run $0 $WANT again, or undo the migration and git reset --hard ${BASE:0:7}"

read -r -p "Is the data migrated and checked on the new configuration? Type yes to record ${M:0:7}: " answer \
  || answer=""
[ "$answer" = yes ] || stop "not confirmed: not recorded. Run $0 $WANT again when the migration is done"

# Every service of the stack must run the new configuration (Compose's config hash on the container), not the
# containers from before the migration that could still answer the page checks.
SERVICES=$(docker compose config --services) || stop "docker compose config failed: not recorded"
while read -r svc; do
  [ -n "$svc" ] || continue
  want=$(docker compose config --hash "$svc" | awk -v s="$svc" '$1 == s { print $2 }') || want=""
  ids=$(docker compose ps -q "$svc") || ids=""
  [ -n "$want" ] && [ -n "$ids" ] || stop "service $svc is not running the new configuration: not recorded"
  for id in $ids; do
    got=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$id") || got=""
    [ "$got" = "$want" ] || stop "service $svc still runs an older configuration (docker compose up -d --remove-orphans): not recorded"
  done
done <<< "$SERVICES"

PORT=$(docker compose config --environment | awk 'index($0, "BIND_PORT=") == 1 { v = substr($0, 11) } END { print v }') \
  || stop "docker compose config failed after the migration: not recorded. Fix it and run $0 $WANT again"
PORT=${PORT:-38090}
for path in / /shop/ /guides/; do
  code=$(curl -s --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' -H 'Host: tilegather.com' \
    -H 'X-Forwarded-Proto: https' "http://127.0.0.1:$PORT$path") || code="failed"
  [ "$code" = 200 ] || stop "page $path answers $code: not recorded. Fix it and run $0 $WANT again, or undo the migration and git reset --hard ${BASE:0:7}"
done
printf '%s\n%s\n' "$M" "manual-$(date +%Y%m%d%H%M%S)" > .deployed-commit.tmp
mv .deployed-commit.tmp .deployed-commit
echo "recorded ${M:0:7} as the last successful deploy"
