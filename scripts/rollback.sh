#!/bin/bash
# Roll the server back after a failed deploy (see Rollback in docs/deploy.md). Run as root on the server:
#   bash /opt/tilegather/scripts/rollback.sh code   # code and containers back to the last successful deploy
#   bash /opt/tilegather/scripts/rollback.sh full   # code, containers, database and cache, exactly as before the change
# Both hold the deploy lock for the whole run (refusing to start while a deploy runs, and keeping deploys out until
# done) and stop at the first failure. Then revert the failed commit on main so the next deploy does not bring it back.
#
# code: the failed attempt's pending steps stay, so the next deploy re-imports the reverted content.
# full: also restores the dump taken before the failed change. It undoes orders and edits made since that dump, so
#   check first. The site is taken offline (caddy and wordpress stopped: no visitors, admins or WP-Cron can write)
#   while the database is restored and the cache flushed, then brought back and checked. Only when all of that
#   succeeded are the failed attempt's state files removed; on any failure they stay and the site may stay offline
#   until the cause is fixed and the script is run again.
#
# The whole body is in main(), so bash has read all of it before git reset rewrites this file.
set -euo pipefail
trap 'rc=$?; [ "$rc" = 0 ] || [ "$rc" = 3 ] || [ "$rc" = 64 ] || [ "$rc" = 75 ] || echo "ROLLBACK INCOMPLETE (exit $rc): state files kept; fix the cause and run it again before deploying" >&2' EXIT

main() {
  local mode=${1:-}
  case "$mode" in code|full) ;; *) echo "usage: $0 code|full" >&2; exit 64 ;; esac
  local APP_DIR=/opt/tilegather
  cd "$APP_DIR"
  exec 9>"$APP_DIR/.deploy.lock"
  if ! flock -n 9; then echo "a deploy is running; try again when it has finished" >&2; exit 75; fi
  # shellcheck disable=SC1091
  . ./.env

  local base done_attempt attempt dump
  base=$(sed -n 1p .deployed-commit)
  done_attempt=$(sed -n 2p .deployed-commit)
  attempt=$(cat .deploy-attempt 2>/dev/null || true)
  if [ -z "$attempt" ] || [ ! -e .rollback-dump ]; then
    echo "no failed deploy to roll back (no attempt in progress)" >&2; exit 3
  fi
  if [ "$attempt" = "$done_attempt" ]; then
    echo "the last deploy ($(cut -c1-7 <<<"$base")) succeeded; only its clean-up was interrupted. Nothing to roll back;" >&2
    echo "the next deploy clears its leftover state." >&2
    exit 3
  fi
  git cat-file -e "$base^{commit}"

  if [ "$mode" = code ]; then
    git reset --hard "$base"
    docker compose up -d
    docker compose up -d --force-recreate --no-deps caddy wordpress
    echo "code rolled back to ${base:0:7}; pending steps kept for the next deploy"
    return 0
  fi

  dump=$(cat .rollback-dump)
  [ -f "$dump" ] && [ -s "$dump" ] && gzip -t "$dump" || { echo "rollback dump '$dump' is missing or damaged" >&2; exit 1; }
  echo "taking the site offline"
  docker compose stop caddy wordpress
  git reset --hard "$base"
  docker compose up -d db redis
  gunzip -c "$dump" | docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb -u"$MARIADB_USER" "$MARIADB_DATABASE"'
  docker compose --profile tools run --rm -T wpcli wp cache flush
  echo "bringing the site back"
  docker compose up -d
  docker compose up -d --force-recreate --no-deps caddy wordpress
  local path code i
  for path in / /shop/ /guides/; do
    code=000
    for i in $(seq 1 12); do
      code=$(curl -s --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' -H 'Host: tilegather.com' \
        -H 'X-Forwarded-Proto: https' "http://127.0.0.1:${BIND_PORT:-38090}$path" || true)
      [ "$code" = 200 ] && break
      sleep 5
    done
    [ "$code" = 200 ] || { echo "page $path returns $code after the rollback" >&2; exit 1; }
  done
  rm -f .deploy-pending .rollback-dump .deploy-attempt
  echo "rolled back to ${base:0:7} with $dump (/, /shop/, /guides/ return 200)"
}

main "$@"
exit
