#!/bin/bash
# tilegather-migrate <commit>: apply by hand a commit that an automatic deploy refuses because it changes the stack's
# storage or mounts (another volume, a moved bind mount…; see "What a deploy refuses" in docs/deploy.md), and record
# it as the last successful deploy so later deploys compare against it.
# Runs as the installed copy /usr/local/sbin/tilegather-migrate, as root, in a terminal on the server.
#
# The commit must directly extend the last successful deploy and change nothing but docker-compose.yml: content,
# theme or setup changes go through a normal deploy first, so none is skipped. Steps: nightly backup; take the
# deploy lock (deploys and backups wait); check that no failed deploy or rollback is pending; fast-forward the
# checkout to the commit; open a shell for the migration itself; when that shell exits, check /, /shop/ and /guides/
# and only then record the commit in .deployed-commit. Every failed step stops before the record.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail
umask 077
APP_DIR=/opt/tilegather
BRANCH=main
WANT=${1:-}
if ! [[ $WANT =~ ^[0-9a-f]{7,40}$ ]]; then echo "usage: $0 <commit>" >&2; exit 64; fi
stop() { echo "STOP: $*" >&2; exit 1; }

# Backup first; it takes the deploy lock itself, so it runs before this script takes it.
"$(dirname "$0")/tilegather-backup" || stop "the backup failed; nothing was changed"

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

# The new docker-compose.yml must be valid with this directory's files and .env before the checkout moves.
CHECK=$(mktemp "$APP_DIR/.compose-check.XXXXXX.yml")
if ! git show "$M:docker-compose.yml" > "$CHECK" || ! docker compose --project-directory "$APP_DIR" -f "$CHECK" config -q; then
  rm -f "$CHECK"; stop "docker-compose.yml at ${M:0:7} is invalid; nothing was changed"
fi
rm -f "$CHECK"

git merge --ff-only --no-overwrite-ignore --quiet "$M"
echo "Checkout at ${M:0:7}; the deploy lock is held. Migrate now in this shell (copy the data, docker compose up -d"
echo "--remove-orphans, …). Type exit when the site works on the new configuration; nothing is recorded before that."
bash -i || true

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
