#!/bin/bash
# Roll the server back after a failed deploy (see Rollback in docs/deploy.md). Installed outside the checkout as
# /usr/local/sbin/tilegather-rollback (like the deploy script), so it survives resetting the checkout to a commit
# that does not contain it. Run as root:
#   tilegather-rollback code   # code and containers back to the last successful deploy
#   tilegather-rollback full   # code, containers, database and cache as before the failed change (WordPress files
#                              # are kept: on an existing site a deploy only adds files there, an inactive plugin's
#                              # directory or an uploaded image, never code WordPress loads; see setup-wordpress.sh)
# Both hold the deploy lock for the whole run (refusing to start while a deploy runs) and stop at the first failure.
# Afterwards revert the failed commit on main so the next deploy does not bring it back.
#
# code: the failed attempt's pending steps stay, so the next deploy re-imports the reverted content. Redis is flushed
#   and /, /shop/ and /guides/ must return 200 before it reports success.
# full: also restores the dump taken before the failed change. It undoes orders and edits made since that dump, so
#   check first. Progress is kept in .restore-in-progress, and scripts/deploy.sh refuses to run while that file
#   exists, so a half-finished restore is never deployed over:
#     stopping -> taking the site offline; the database is untouched, but the site may still have served visitors
#                 (and taken orders) since. Once nothing of the stack runs any more, a person types restore to
#                 accept losing every write since the dump (on the first run and on every retry from here);
#                 anything else stops with the site offline. code also works from here (nothing was restored), and
#                 clears the marker once the site is back.
#     started  -> site offline (every container of the stack removed using the known-good docker-compose.yml and
#                 none of this directory left running, then only db and redis started: no visitor, admin or WP-Cron
#                 writes), database restored, Redis cache flushed; a retry repeats this from the start (the
#                 database was not serving traffic)
#     restored -> database and cache are done; a retry only starts the containers and checks the pages, so orders
#                 taken after the site came back are never overwritten by replaying the dump
#   Only when /, /shop/ and /guides/ return 200 are the failed attempt's state files and .restore-in-progress removed.
#
# The whole body is in main(), so bash has read all of it before anything on disk changes.
set -euo pipefail
# A new rollback generation (.rollback-generation) is written before anything changes and again on exit, while the
# deploy lock is still held: a deploy that read the generation at any point before this rollback released the lock
# sees it changed once it gets the lock, and stops instead of re-applying the commit being rolled back.
GEN_PATH=""
bump_generation() {
  [ -n "$GEN_PATH" ] || return 0
  echo "$(date +%Y%m%d%H%M%S)-$$-$RANDOM" > "$GEN_PATH.tmp" && mv "$GEN_PATH.tmp" "$GEN_PATH"
}
trap 'rc=$?; bump_generation || echo "could not update .rollback-generation" >&2
case "$rc" in 0|3|64|75) ;; *) echo "ROLLBACK INCOMPLETE (exit $rc): state kept; fix the cause and run the same command again" >&2 ;; esac' EXIT

main() {
  local mode=${1:-}
  case "$mode" in code|full) ;; *) echo "usage: $0 code|full" >&2; exit 64 ;; esac
  local APP_DIR=/opt/tilegather
  cd "$APP_DIR"
  exec 9>"$APP_DIR/.deploy.lock"
  if ! flock -n 9; then echo "a deploy or the nightly backup is running; try again when it has finished" >&2; exit 75; fi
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
  if ! wpcli_clear; then echo "nothing was changed; run this again afterwards" >&2; exit 3; fi
  # check_site: /, /shop/ and /guides/ must each load completely (curl exit 0) with HTTP 200 from the stack.
  check_site() {
    local path code ok i
    for path in / /shop/ /guides/; do
      ok=no
      for i in $(seq 1 12); do
        # Both a complete transfer (curl exit 0) and HTTP 200: a 200 header followed by a cut-off body is a failure.
        if code=$(curl -s --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' -H 'Host: tilegather.com' \
            -H 'X-Forwarded-Proto: https' "http://127.0.0.1:$port$path") && [ "$code" = 200 ]; then
          ok=yes; break
        fi
        sleep 5
      done
      if [ "$ok" != yes ]; then echo "page $path does not load after the rollback (last status $code)" >&2; exit 1; fi
    done
  }
  # The object cache lives in the site's own Redis container (WP_REDIS_HOST=redis); clear it there directly. Only
  # Redis's reply is compared (Compose warnings stay on stderr); the command must also succeed.
  flush_redis() {
    local flushed frc=0 _
    # Redis may have just been recreated (and has no health check): it must answer PING first, for up to 30 s.
    for _ in $(seq 1 15); do [ "$(docker compose exec -T redis redis-cli PING 2>/dev/null)" = PONG ] && break; sleep 2; done
    flushed=$(docker compose exec -T redis redis-cli FLUSHALL) || frc=$?
    if [ "$frc" != 0 ] || [ "$flushed" != OK ]; then echo "Redis flush failed (exit $frc): $flushed" >&2; exit 1; fi
  }
  # Every docker compose call uses exactly this file: no automatic discovery of compose.yaml & co., no override files,
  # whatever the checkout or .env holds (Compose gives the environment precedence over .env).
  export COMPOSE_FILE=docker-compose.yml
  # env_get KEY: the value Docker Compose itself resolves for KEY from ./.env (its dotenv parsing and ${VAR}
  # interpolation, environment taking precedence), via "docker compose config --environment". .env is never run as
  # shell code. Only the requested key is printed; the rest (passwords) stays in the pipe. Prints nothing if unset.
  env_get() {
    docker compose config --environment | awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { print v }'
  }
  if [ ! -f .env ]; then echo "$APP_DIR/.env is missing; nothing was changed" >&2; exit 3; fi
  local port
  if ! port=$(env_get BIND_PORT); then echo "docker compose config --environment failed; nothing was changed" >&2; exit 3; fi
  port=${port:-38090}
  case "$port" in *[!0-9]*) echo "BIND_PORT in .env is not a port number; nothing was changed" >&2; exit 3 ;; esac

  if [ -e .migrate-in-progress ]; then
    echo "a manual migration is unfinished (.migrate-in-progress); finish or abandon it first (docs/deploy.md); nothing was changed" >&2; exit 3
  fi
  local base done_attempt attempt dump phase="" i
  base=$(sed -n 1p .deployed-commit)
  done_attempt=$(sed -n 2p .deployed-commit)
  attempt=$(cat .deploy-attempt 2>/dev/null || true)
  if [ -e .restore-in-progress ]; then
    phase=$(cat .restore-in-progress)
    if [ "$phase" != stopping ] && [ "$phase" != started ] && [ "$phase" != restored ]; then
      # Unknown state: replaying the dump could overwrite orders taken after an earlier restore. A person decides.
      echo ".restore-in-progress holds '$phase', not stopping, started or restored; check the database and site by hand" >&2; exit 3
    fi
    if [ "$phase" = stopping ]; then
      echo "an earlier full rollback stopped while taking the site offline: the database was not touched, but the site"
      echo "may have taken orders since. full restores the dump over them too (check first); code keeps the database."
    elif [ "$mode" = code ]; then
      echo "a full rollback is unfinished (phase: $phase); finish it with: $0 full" >&2; exit 3
    fi
  fi
  if [ -z "$phase" ]; then
    if [ -z "$attempt" ] || [ ! -e .rollback-dump ]; then
      echo "no failed deploy to roll back (no attempt in progress)" >&2; exit 3
    fi
    if [ "$attempt" = "$done_attempt" ]; then
      echo "the last deploy (${base:0:7}) succeeded; only its clean-up was interrupted. Nothing to roll back;" >&2
      echo "the next deploy clears its leftover state." >&2
      exit 3
    fi
  fi
  git cat-file -e "$base^{commit}"
  # This server runs other applications: the rollback's up --remove-orphans and down act on every container of the
  # project, so each must be this checkout's. Deploys never change the project name, so it is the last deploy's,
  # rendered from a full copy of that commit (with the server's .env, under this directory's name) since the failed
  # checkout may lack files the old docker-compose.yml needs.
  local project rows cid dir tmp ref allvols required names vol owner
  tmp=$(mktemp -d "$APP_DIR/.compose-check.XXXXXX"); ref=$tmp/$(basename "$APP_DIR")
  # Checked out as deploy.sh does (read-tree + checkout-index: every tracked file, whatever .gitattributes says).
  if mkdir "$ref" && GIT_INDEX_FILE="$tmp/index" git read-tree "$base" \
      && GIT_INDEX_FILE="$tmp/index" git checkout-index -a --prefix="$ref/" \
      && [ ! -e "$ref/.env" ] && [ ! -L "$ref/.env" ] && cp -p .env "$ref/.env"; then
    project=$(docker compose --project-directory "$ref" -f "$ref/docker-compose.yml" config --format json 2>/dev/null \
      | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])') || project=""
    # Its volumes: all of them (every profile) and those its running services mount (the profiles .env enables).
    allvols=$(docker compose --project-directory "$ref" -f "$ref/docker-compose.yml" --profile '*' config --format json \
      2>/dev/null | python3 -I -c 'import json, sys; print("\n".join({v.get("name") or k for k, v in (json.load(sys.stdin).get("volumes") or {}).items()}))') \
      || project=""
    required=$(docker compose --project-directory "$ref" -f "$ref/docker-compose.yml" config --format json 2>/dev/null \
      | python3 -I -c 'import json, sys
cfg = json.load(sys.stdin); vols = cfg.get("volumes") or {}
print("\n".join(sorted({(vols.get(v["source"]) or {}).get("name") or v["source"]
                         for svc in (cfg.get("services") or {}).values() for v in svc.get("volumes") or []
                         if v.get("type") == "volume" and v.get("source")})))
') || project=""
  else
    project=""
  fi
  rm -rf "$tmp"
  if [ -z "$project" ]; then
    echo "cannot resolve the Compose project of ${base:0:7}; nothing was changed" >&2; exit 1
  fi
  if ! rows=$(docker ps -a --filter "label=com.docker.compose.project=$project" \
      --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}'); then
    echo "cannot list containers; nothing was changed" >&2; exit 1
  fi
  while read -r cid dir; do
    [ -n "$cid" ] || continue
    if [ -z "$dir" ] || [ "$(realpath -m "$dir")" != "$(realpath "$APP_DIR")" ]; then
      echo "Compose project $project has container $cid of ${dir:-an unknown directory}, not this site; nothing was changed" >&2; exit 3
    fi
  done <<< "$rows"
  # The volumes it will mount, the database a full rollback empties and restores above all: the running stack's must
  # exist, and every one that exists must be this project's and used by no other application's container.
  if ! names=$(docker volume ls -q); then echo "cannot list Docker volumes; nothing was changed" >&2; exit 1; fi
  while read -r vol; do
    [ -z "$vol" ] || grep -Fxq -- "$vol" <<< "$names" \
      || { echo "volume $vol of ${base:0:7} is missing; restore it first; nothing was changed" >&2; exit 3; }
  done <<< "$required"
  while read -r vol; do
    [ -n "$vol" ] && grep -Fxq -- "$vol" <<< "$names" || continue
    owner=$(docker volume inspect -f '{{index .Labels "com.docker.compose.project"}}' "$vol") || owner=""
    [ "$owner" = "$project" ] \
      || { echo "volume $vol belongs to ${owner:-no Compose project}, not $project; nothing was changed" >&2; exit 3; }
    if ! rows=$(docker ps -a --filter "volume=$vol" --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}'); then
      echo "cannot list containers; nothing was changed" >&2; exit 1
    fi
    while read -r cid dir; do
      [ -n "$cid" ] || continue
      if [ -z "$dir" ] || [ "$(realpath -m "$dir")" != "$(realpath "$APP_DIR")" ]; then
        echo "volume $vol is used by container $cid of ${dir:-an unknown directory}, not this site; nothing was changed" >&2; exit 3
      fi
    done <<< "$rows"
  done <<< "$allvols"
  # From here on this rollback counts: new generation now, and again on exit (see bump_generation).
  GEN_PATH="$APP_DIR/.rollback-generation"
  bump_generation

  if [ "$mode" = code ]; then
    git reset --hard "$base"
    # --remove-orphans: services that only the failed commit's docker-compose.yml defined go too.
    docker compose up -d --remove-orphans
    # Recreated, so they mount the restored files again (Docker keeps a mounted file's old version): caddy and
    # wordpress always, and every other service the failed deploy planned to recreate because a file it mounts
    # changed, if the restored commit still runs it.
    local recreate=(caddy wordpress) active svc
    active=$(docker compose config --services)
    while read -r svc; do
      if [ -n "$svc" ] && [ "$svc" != caddy ] && [ "$svc" != wordpress ] && grep -qxF -- "$svc" <<< "$active"; then
        recreate+=("$svc")
      fi
    done < <(sed -n 's/^recreate://p' .deploy-pending 2>/dev/null)
    docker compose up -d --force-recreate --no-deps "${recreate[@]}"
    # The failed deploy (or a WP-CLI run it left behind) may have written to the database without reaching its own
    # Redis flush: clear the object cache so the storefront shows what the database holds.
    flush_redis
    check_site
    # Only a full rollback interrupted before touching the database can leave a marker here (stopping).
    rm -f .restore-in-progress
    echo "code rolled back to ${base:0:7} (/, /shop/, /guides/ return 200); pending steps kept for the next deploy"
    return 0
  fi

  if [ "$phase" != restored ]; then
    dump=$(cat .rollback-dump)
    if ! { [ -f "$dump" ] && [ -s "$dump" ] && gzip -t "$dump"; }; then
      echo "rollback dump '$dump' is missing or damaged" >&2; exit 1
    fi
    # stopping until the site is proven offline: an interruption before that leaves a site that may still take
    # orders, which a retry must not treat as safe to overwrite without saying so (see the header). A retry of a
    # started restore keeps started: the database may already be half restored, so code must stay refused.
    if [ "$phase" != started ]; then
      echo stopping > .restore-in-progress.tmp
      mv .restore-in-progress.tmp .restore-in-progress
    fi
    echo "taking the site offline"
    # With the known-good docker-compose.yml (checkout reset first), whatever the failed commit's file named or
    # renamed: down --remove-orphans removes every container of the stack (volumes stay), including services only
    # the failed file defined, and no container started from this directory may be left (say under a project name
    # the failed file changed) before the database is touched. Only db and redis come back for the restore.
    git reset --hard "$base"
    docker compose down --remove-orphans
    local running
    if ! running=$(docker ps -q --filter "label=com.docker.compose.project.working_dir=$APP_DIR"); then
      echo "cannot list containers" >&2; exit 1
    fi
    if [ -n "$running" ]; then
      echo "containers started from $APP_DIR are still running after compose down (stop them by hand): $running" >&2; exit 1
    fi
    # Only the database and the cache come back: no visitor, admin or WP-Cron can write, and the database can be read
    # before anything is restored.
    # --no-deps: a dependency of either (say a worker) must not start writing again.
    docker compose up -d --no-deps db redis
    local others
    if ! others=$(docker compose ps --status running --services); then echo "cannot list the stack's services" >&2; exit 1; fi
    others=$(grep -vx -e db -e redis <<< "$others" || true)
    if [ -n "$others" ]; then
      echo "services other than db and redis are running ($(echo $others)); stop them by hand first" >&2; exit 1
    fi
    for i in $(seq 1 30); do
      if docker compose exec -T db healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1; then break; fi
      if [ "$i" = 30 ]; then echo "database not ready after 60 s" >&2; exit 1; fi
      sleep 2
    done
    if [ "$phase" != started ]; then
      # Orders can arrive until the site is offline, also between a person's check and this point, and a retry
      # from stopping may follow a long outage: now that nothing can write any more, a person confirms the loss.
      local when answer=""
      # The dump's snapshot is taken when it starts; deploy.sh names it after that moment (server time), which the
      # file's modification time (its end) is not: writes during a long dump are not in it.
      if [[ $(basename "$dump") =~ ^predeploy-([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})([0-9]{2})(Z?)- ]]; then
        when="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}:${BASH_REMATCH[6]}"
        if [ -n "${BASH_REMATCH[7]}" ]; then
          when="$when UTC"
        else
          # Named by an older deploy.sh in server time, without its offset: a clock change since may shift it.
          when="$when server time of that day (check from an hour earlier: the name does not say the offset)"
        fi
      else
        when="an unknown time (check from before the failed deploy started)"
      fi
      echo "The site is offline and the database untouched (it is running, so it can be read: from another terminal,"
      echo "cd $APP_DIR && docker compose exec db sh -c 'MYSQL_PWD=\"\$MARIADB_PASSWORD\" mariadb -u\"\$MARIADB_USER\" \"\$MARIADB_DATABASE\"')."
      echo "Restoring replaces it with the backup $dump, which started at $when: every order, customer and edit"
      echo "from that time on is lost. Check them now."
      echo "Type restore to go on; anything else stops here, the site staying offline (bring it back without"
      echo "restoring: $0 code)."
      read -r answer || true
      if [ "$answer" != restore ]; then
        echo "not restored; the site is offline. Restore later with $0 full, or bring it back with $0 code" >&2; exit 3
      fi
    fi
    echo started > .restore-in-progress.tmp
    mv .restore-in-progress.tmp .restore-in-progress
    # Into an empty database: tables and views created after the dump (say by a plugin the failed change installed)
    # must go too. Views need DROP VIEW, so they go first; then every other table. The dump (mariadb-dump defaults)
    # holds tables, views and triggers but no stored routines or events, so those are left as they are.
    docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb -N -u"$MARIADB_USER" "$MARIADB_DATABASE"' <<'SQL'
SET FOREIGN_KEY_CHECKS = 0;
SET SESSION group_concat_max_len = 1000000;
SET @v = (SELECT GROUP_CONCAT(CONCAT('`', REPLACE(table_name, '`', '``'), '`')) FROM information_schema.tables
          WHERE table_schema = DATABASE() AND table_type = 'VIEW');
SET @s = IF(@v IS NULL, 'DO 0', CONCAT('DROP VIEW ', @v));
PREPARE st FROM @s;
EXECUTE st;
DEALLOCATE PREPARE st;
SET @t = (SELECT GROUP_CONCAT(CONCAT('`', REPLACE(table_name, '`', '``'), '`')) FROM information_schema.tables
          WHERE table_schema = DATABASE() AND table_type <> 'VIEW');
SET @s = IF(@t IS NULL, 'DO 0', CONCAT('DROP TABLE ', @t));
PREPARE st FROM @s;
EXECUTE st;
DEALLOCATE PREPARE st;
SQL
    local left
    left=$(docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb -N -u"$MARIADB_USER" -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()" "$MARIADB_DATABASE"')
    if [ "$left" != 0 ]; then echo "could not empty the database ($left tables left)" >&2; exit 1; fi
    gunzip -c "$dump" | docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb -u"$MARIADB_USER" "$MARIADB_DATABASE"'
    flush_redis
    echo restored > .restore-in-progress.tmp
    mv .restore-in-progress.tmp .restore-in-progress
  else
    echo "database already restored by an earlier run; starting the site and checking it"
    git reset --hard "$base"
  fi
  echo "bringing the site back"
  docker compose up -d --remove-orphans
  docker compose up -d --force-recreate --no-deps caddy wordpress
  check_site
  rm -f .deploy-pending .rollback-dump .deploy-attempt .restore-in-progress
  echo "rolled back to ${base:0:7} (/, /shop/, /guides/ return 200)"
}

main "$@"
exit
