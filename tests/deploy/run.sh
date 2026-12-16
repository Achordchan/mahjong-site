#!/bin/bash
# Regression tests for scripts/deploy.sh and scripts/rollback.sh: bash tests/deploy/run.sh
# Builds a throwaway origin, developer clone and server checkout from this working tree's tracked files, runs the
# scripts against them with docker and curl replaced by tests/deploy/bin (Compose still renders the configuration for
# real, so the docker CLI with the compose plugin is needed), and checks the state files and the commands they ran.
# Nothing outside the temporary directory is touched. Exit status: 0 when every check passed.
set -euo pipefail   # setup stops at the first failure; the scenarios below run with set +e
REPO=$(cd "$(dirname "$0")/../.." && pwd)
REAL_DOCKER=$(command -v docker) || { echo "needs the docker CLI (with the compose plugin)"; exit 2; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
[ -d "$T" ]
export REAL_DOCKER DLOG=$T/dlog VOLDIR=$T/vol APP=$T/app
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export DUMPFAIL=$T/sw.dump REDISFAIL=$T/sw.redis IMPFAIL=$T/sw.import DOWNFAIL=$T/sw.down MARIAFAIL=$T/sw.maria
export UPFAIL=$T/sw.up OTHERUP=$T/sw.other
mkdir -p "$T/vol" "$T/bin"
cp "$REPO/tests/deploy/bin/docker" "$REPO/tests/deploy/bin/curl" "$T/bin/"
chmod 755 "$T/bin/docker" "$T/bin/curl"
# Never the real tools: with the PATH the scripts get, docker and curl must be these stubs.
for tool in docker curl; do
  found=$(PATH="$T/bin:$PATH" command -v "$tool")
  if [ "$found" != "$T/bin/$tool" ] || [ ! -x "$found" ]; then echo "stub $tool not in use ($found); not running"; exit 2; fi
done
for v in mahjong_db mahjong_wp mahjong_caddy_data mahjong_caddy_config; do
  echo com.docker.compose.project=mahjong > "$T/vol/$v"
done

git init -q --bare "$T/origin.git"
git init -q "$T/work"
(cd "$REPO" && git ls-files -z | xargs -0 cp --parents -t "$T/work")
(cd "$T/work" && git add -A && git commit -qm base && git push -q "$T/origin.git" HEAD:refs/heads/main)
git -C "$T/work" remote add origin "$T/origin.git"
git clone -q --branch main "$T/origin.git" "$T/app"
sed -e 's#^SITE_URL=.*#SITE_URL=https://tilegather.com/#' "$REPO/.env.example" > "$T/app/.env"
sed -e "s#/opt/tilegather#$T/app#g" -e 's/flock -w 2700 9/flock -w 1 9/' "$REPO/scripts/deploy.sh" > "$T/deploy.sh"
sed -e "s#/opt/tilegather#$T/app#g" "$REPO/scripts/rollback.sh" > "$T/rollback.sh"
# The copies must work on the temporary checkout only: an explicit check (errexit does not apply inside && lists).
for f in "$T/deploy.sh" "$T/rollback.sh"; do
  if ! grep -qF -- "$T/app" "$f"; then echo "$f does not use the test checkout; not running"; exit 2; fi
  rc=0; grep -qF /opt/tilegather "$f" || rc=$?
  if [ "$rc" != 1 ]; then echo "$f still names /opt/tilegather or cannot be read; not running"; exit 2; fi
done
set +e

PASS=0 FAIL=0
RC=0
deploy() { : > "$DLOG"; (cd "$T/app" && PATH="$T/bin:$PATH" bash "$T/deploy.sh") > "$T/out" 2>&1; RC=$?; }
rollback() { : > "$DLOG"; (cd "$T/app" && PATH="$T/bin:$PATH" bash "$T/rollback.sh" "$@") > "$T/out" 2>&1; RC=$?; }
on() { : > "$1"; }
off() { rm -f "$1"; }
# commit <message> <command...>: run the command in the developer clone, commit everything and push to main.
commit() { local msg=$1; shift; (cd "$T/work" && "$@" && git add -A && git commit -qm "$msg" && git push -q origin HEAD:main); }
revert_last() { (cd "$T/work" && git revert --no-edit HEAD >/dev/null && git push -q origin HEAD:main); }
touch_page() { echo " " >> "$(ls content/pages/* | head -n 1)"; }
check() {
  local what=$1; shift
  if "$@"; then PASS=$((PASS + 1)); echo "ok    $what"; else FAIL=$((FAIL + 1)); echo "FAIL  $what"; sed 's/^/      | /' "$T/out" | tail -n 15; fi
}
rc_is() { [ "$RC" = "$1" ]; }
failed() { [ "$RC" != 0 ]; }
logged() { grep -qF -- "$1" "$DLOG"; }
not_logged() { ! grep -qF -- "$1" "$DLOG"; }
said() { grep -qF -- "$1" "$T/out"; }
exists() { [ -e "$T/app/$1" ]; }
absent() { [ ! -e "$T/app/$1" ]; }
deployed_is_main() { [ "$(sed -n 1p "$T/app/.deployed-commit")" = "$(git -C "$T/work" rev-parse HEAD)" ]; }
phase_is() { [ "$(cat "$T/app/.restore-in-progress" 2>/dev/null)" = "$1" ]; }
backups() { ls "$T/app/backups" 2>/dev/null | wc -l; }

echo "== first run records the checkout as deployed"
deploy
check "first deploy succeeds" rc_is 0
check "records the deployed commit" deployed_is_main

echo "== successful content deploy"
commit "content" touch_page
deploy
check "deploy succeeds" rc_is 0
check "imports the changed section" logged "import-content.php pages"
check "flushes the object cache" logged "redis-cli FLUSHALL"
check "records the new commit" deployed_is_main
check "leaves no attempt state" absent .deploy-attempt

echo "== failed import, retry keeps the first recovery dump, revert deploys"
commit "bad content" touch_page
on "$IMPFAIL"
deploy
check "failed import fails the deploy" failed
check "keeps a rollback dump" exists .rollback-dump
FIRST_DUMP=$(cat "$T/app/.rollback-dump")
check "the rollback dump exists" exists "$FIRST_DUMP"
deploy
check "the retry fails too" failed
check "the retry keeps the first rollback dump" [ "$(cat "$T/app/.rollback-dump")" = "$FIRST_DUMP" ]
off "$IMPFAIL"
revert_last
deploy
check "the revert deploys" rc_is 0
check "the pending import is redone" logged "import-content.php pages"
check "attempt state is cleared" absent .rollback-dump

echo "== a first backup that fails leaves no attempt state"
commit "content 2" touch_page
on "$DUMPFAIL"
deploy
off "$DUMPFAIL"
check "deploy fails" failed
check "no attempt marker" absent .deploy-attempt
check "no rollback dump marker" absent .rollback-dump
deploy
check "the next deploy succeeds" rc_is 0

echo "== file-backed config: recreation on change, and again on code rollback"
add_config() {
  python3 - <<'PY'
p = "docker-compose.yml"; s = open(p).read()
s = s.replace("  redis:\n", "  redis:\n    configs: [{source: rcfg, target: /etc/test.conf}]\n", 1)
open(p, "w").write(s.rstrip("\n") + "\nconfigs:\n  rcfg:\n    file: ./content/test.conf\n")
PY
  echo a > content/test.conf
}
commit "redis config" add_config
deploy
check "adding a config from content/ deploys" rc_is 0
change_config() { echo b > content/test.conf; touch_page; }
commit "config change + content" change_config
on "$IMPFAIL"
deploy
off "$IMPFAIL"
check "deploy fails at the import" failed
check "plans a redis recreate" grep -qx recreate:redis "$T/app/.deploy-pending"
check "recreates redis" logged "compose up -d --force-recreate --no-deps redis"
rollback code
check "code rollback succeeds" rc_is 0
check "code rollback recreates redis too" logged "compose up -d --force-recreate --no-deps caddy wordpress redis"
check "code rollback waits for redis" logged "redis-cli PING"
revert_last
deploy
check "the revert deploys" rc_is 0
retarget() { echo b > content/test-b.conf; mv content/test.conf content/test-a.conf; ln -s test-a.conf content/test.conf; }
commit "config through a symlink" retarget
deploy
check "a config reached through a symlink deploys" rc_is 0
commit "retarget the symlink" sh -c 'ln -sfn test-b.conf content/test.conf'
deploy
check "retargeting the symlink deploys" rc_is 0
check "and recreates redis" logged "compose up -d --force-recreate --no-deps redis"
chain() { ln -sfn current.conf content/test.conf; ln -sfn test-a.conf content/current.conf; }
commit "config through two symlinks" chain
deploy
check "a config through two symlinks deploys" rc_is 0
commit "retarget the middle symlink" sh -c 'ln -sfn test-b.conf content/current.conf'
deploy
check "retargeting only the middle symlink recreates redis" logged "compose up -d --force-recreate --no-deps redis"
commit "point the declaration at another existing file" sed -i 's#file: ./content/test.conf#file: ./content/test-a.conf#' docker-compose.yml
deploy
check "switching the declaration to another existing file recreates redis" logged "compose up -d --force-recreate --no-deps redis"

echo "== a file mount added by a failed attempt and switched by the retry"
# Both files are deployed first, so neither has a content change when the mount comes: only the mount itself can
# make the deploy recreate db.
commit "two db config files" sh -c 'echo a > content/db-a.conf; echo b > content/db-b.conf'
deploy
check "the files deploy" rc_is 0
add_db_config() {
  python3 - <<'PY'
p = "docker-compose.yml"; s = open(p).read()
s = s.replace("  db:\n", "  db:\n    configs: [{source: dcfg, target: /etc/test-db.conf}]\n", 1)
s = s.replace("\nconfigs:\n", "\nconfigs:\n  dcfg:\n    file: ./content/db-a.conf\n", 1)
open(p, "w").write(s)
PY
  touch_page
}
commit "db config + content" add_db_config
on "$IMPFAIL"
deploy
off "$IMPFAIL"
check "the attempt fails at the import" failed
check "a new file mount alone plans a db recreate" grep -qx recreate:db "$T/app/.deploy-pending"
commit "db config from another existing file" sed -i 's#file: ./content/db-a.conf#file: ./content/db-b.conf#' docker-compose.yml
deploy
check "the retry deploys" rc_is 0
check "and recreates db" grep -q 'compose up -d --force-recreate --no-deps.* db' "$DLOG"

echo "== interrupted full restore: stopping needs a typed restore, started never goes back"
commit "bad content 2" touch_page
on "$IMPFAIL"
deploy
off "$IMPFAIL"
check "deploy fails" failed
on "$DOWNFAIL"
rollback full < /dev/null
off "$DOWNFAIL"
check "rollback stops when compose down fails" rc_is 1
check "marker says stopping" phase_is stopping
rollback full < /dev/null
check "without a typed restore it stops (exit 3)" rc_is 3
check "marker still says stopping" phase_is stopping
check "the database was started for checking" logged "compose up -d --no-deps db redis"
check "nothing was restored" not_logged 'exec mariadb -u'
rollback full <<< yes
check "any answer but restore stops" rc_is 3
on "$MARIAFAIL"
rollback full <<< restore
off "$MARIAFAIL"
check "a failure after restore keeps the run incomplete" rc_is 1
check "marker says started" phase_is started
rollback code
check "code is refused once the restore started" rc_is 3
rollback full < /dev/null
check "a retry from started needs no answer and finishes" rc_is 0
check "the dump was loaded" logged 'exec mariadb -u'
check "restore marker removed" absent .restore-in-progress
revert_last
deploy
check "the revert deploys" rc_is 0

echo "== full restore: a retry after restored never replays the dump; other running services stop it"
commit "bad content 3b" touch_page
on "$IMPFAIL"
deploy
off "$IMPFAIL"
check "deploy fails" failed
on "$OTHERUP"
rollback full <<< restore
off "$OTHERUP"
check "another running service stops the restore" rc_is 1
check "before anything was restored" not_logged 'exec mariadb -u'
check "db and redis were started without dependencies" logged "compose up -d --no-deps db redis"
on "$UPFAIL"
rollback full <<< restore
off "$UPFAIL"
check "bringing the site back fails" rc_is 1
check "marker says restored" phase_is restored
rollback full < /dev/null
check "the retry finishes" rc_is 0
check "without emptying the database again" not_logged 'mariadb -N -u"$MARIADB_USER" "$MARIADB_DATABASE"'
check "without loading the dump again" not_logged 'exec mariadb -u'
check "restore marker removed" absent .restore-in-progress
revert_last
deploy
check "the revert deploys" rc_is 0

echo "== refusals before anything changes"
echo '{}' > "$T/app/content/pages/stray.json"
n=$(backups)
deploy
check "untracked file in a mounted directory is refused" rc_is 1
check "no backup was taken" [ "$(backups)" = "$n" ]
rm -f "$T/app/content/pages/stray.json"
add_bind() {
  python3 - "$1" <<'PY'
import sys
p = "docker-compose.yml"; s = open(p).read()
open(p, "w").write(s.replace("      - ./content:/content:ro\n", "      - ./content:/content:ro\n      - %s\n" % sys.argv[1], 1))
PY
}
for spec in "../other-app:/other:ro" ".:/whole:ro" "./.env:/env:ro"; do
  commit "bind $spec" add_bind "$spec"
  deploy
  check "bind $spec is refused" rc_is 1
  revert_last
done
add_volumes_from() {
  python3 - <<'PY'
p = "docker-compose.yml"; s = open(p).read()
open(p, "w").write(s.replace("  wpcli:\n", "  wpcli:\n    volumes_from: [\"container:other-app\"]\n", 1))
PY
}
commit "volumes_from" add_volumes_from
deploy
check "volumes_from is refused" rc_is 1
revert_last
deploy
check "after the reverts the stack deploys" rc_is 0

echo "== pending setup or imports are never run from scripts older than the runner"
commit "bad content 3" touch_page
on "$IMPFAIL"
deploy
off "$IMPFAIL"
cp "$T/app/.deploy-pending" "$T/pending.before"
commit "legacy importer" sed -i '/tilegather-deploy-contract: 1/d' scripts/import-content.php
deploy
check "legacy importer is refused" rc_is 1
check "pending steps are unchanged" cmp -s "$T/pending.before" "$T/app/.deploy-pending"
revert_last
deploy
check "fixing forward (the importer back) deploys and imports" rc_is 0

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
