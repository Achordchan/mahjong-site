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
# write .migrate-in-progress (the target commit and that backup; deploys, backups and rollbacks refuse while it
# exists) and fast-forward the checkout; open a shell for the migration itself, which must exit successfully; check
# that the checkout is still exactly the commit; ask for an explicit confirmation; check that every service runs the
# new configuration with the configured volumes and bind mounts, and that /, /shop/ and /guides/ load; only then
# record the commit in .deployed-commit and remove .migrate-in-progress.
#
# A retry resumes from .migrate-in-progress: it reuses that first backup, taken before anything changed, and never
# dumps the half-migrated stack. To abandon a migration instead: undo it, git reset --hard to the last deploy and
# delete .migrate-in-progress.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail
umask 077
APP_DIR=/opt/tilegather
BRANCH=main
WANT=${1:-}
if ! [[ $WANT =~ ^[0-9a-f]{7,40}$ ]]; then echo "usage: $0 <commit>" >&2; exit 64; fi
stop() { echo "STOP: $*" >&2; exit 1; }
TMPFILES=()
# backup_ok <id>: both files of the pair are nonempty and pass gzip -t (the whole compressed stream and its trailer),
# and the uploads archive lists.
backup_ok() {
  [ -s "backups/$1.sql.gz" ] && gzip -t "backups/$1.sql.gz" 2>/dev/null \
    && [ -s "backups/$1-uploads.tgz" ] && gzip -t "backups/$1-uploads.tgz" 2>/dev/null \
    && tar -tzf "backups/$1-uploads.tgz" >/dev/null 2>&1
}
trap 'rm -f "${TMPFILES[@]}"' EXIT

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
STATUS=$(git status --porcelain --untracked-files=no) || stop "git status failed; nothing was changed"
[ -z "$STATUS" ] || stop "tracked files changed on the server"
# .migrate-in-progress: line 1 the full target commit, line 2 the id of the backup pair taken before anything changed.
# It is written only once both backup files exist and the Compose file passed, right before the checkout moves.
RESUME=""
if [ -e .migrate-in-progress ]; then
  [ -f .migrate-in-progress ] || stop ".migrate-in-progress is not a file; check it by hand"
  RM=$(sed -n 1p .migrate-in-progress); ID=$(sed -n 2p .migrate-in-progress)
  [ "$RM" = "$M" ] || stop "a migration to ${RM:0:7} is unfinished; finish it with $0 $RM, or abandon it (docs/deploy.md)"
  # A run cut off between recording the commit and removing the marker: the migration is done, only the marker is left.
  if [ "$BASE" = "$M" ] && [ "$HEAD" = "$M" ]; then
    rm -f .migrate-in-progress
    echo "${M:0:7} is already recorded as the last successful deploy; removed the leftover .migrate-in-progress"
    exit 0
  fi
  [[ $ID =~ ^premigrate-[0-9a-f]{7}-[0-9]{8}-[0-9]{6}-[0-9]+$ ]] && [ -f "backups/$ID.sql.gz" ] && [ -f "backups/$ID-uploads.tgz" ] \
    || stop "the backup recorded in .migrate-in-progress ($ID) is missing; check by hand before going on"
  backup_ok "$ID" || stop "the backup recorded in .migrate-in-progress ($ID) is empty or damaged; check by hand before going on"
  [ "$HEAD" = "$BASE" ] || [ "$HEAD" = "$M" ] || stop "the checkout is at ${HEAD:0:7}, neither ${BASE:0:7} nor ${M:0:7}"
  RESUME=1
  echo "resuming the migration to ${M:0:7}; backup from the first run: backups/$ID.sql.gz and backups/$ID-uploads.tgz"
else
  [ "$HEAD" = "$BASE" ] || stop "the checkout is at ${HEAD:0:7}, not the last deploy ${BASE:0:7}, and no migration is in progress"
fi

git merge-base --is-ancestor "$BASE" "$M" || stop "${M:0:7} does not extend the last deploy ${BASE:0:7}"
CHANGED=$(git diff --name-only "$BASE" "$M")
[ "$CHANGED" = docker-compose.yml ] \
  || stop "${M:0:7} must change only docker-compose.yml since ${BASE:0:7} (it changes: $(echo $CHANGED)); deploy the rest first"

if [ -z "$RESUME" ]; then
  # Backup under the lock, with names of its own (commit, second and process id), published with ln, which never
  # replaces an existing file: no run, even within the same second, can overwrite another run's files, and the
  # nightly rotation (db-*, uploads-*) and the deploy's (predeploy-*) leave premigrate-* alone. Delete them by hand
  # once the migration has proved itself.
  mkdir -p backups
  ID="premigrate-${M:0:7}-$(date +%Y%m%d-%H%M%S)-$$"
  TMPFILES+=("backups/.partial-$ID.sql.gz" "backups/.partial-$ID.tgz")
  docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb-dump -u"$MARIADB_USER" --single-transaction --quick "$MARIADB_DATABASE"' \
    | gzip > "backups/.partial-$ID.sql.gz" || stop "the database backup failed; nothing was changed"
  docker compose exec -T wordpress tar -C /var/www/html/wp-content -czf - uploads > "backups/.partial-$ID.tgz" \
    || stop "the uploads backup failed; nothing was changed"
  ID_PARTIAL=".partial-$ID"
  { gzip -t "backups/$ID_PARTIAL.sql.gz" && [ -s "backups/$ID_PARTIAL.tgz" ] && gzip -t "backups/$ID_PARTIAL.tgz" && tar -tzf "backups/$ID_PARTIAL.tgz" >/dev/null; } 2>/dev/null \
    || stop "the backup did not verify (gzip -t / tar -tzf); nothing was changed"
  ln "backups/.partial-$ID.sql.gz" "backups/$ID.sql.gz" && ln "backups/.partial-$ID.tgz" "backups/$ID-uploads.tgz" \
    || stop "could not publish the backup $ID; nothing was changed"
  echo "backup: backups/$ID.sql.gz and backups/$ID-uploads.tgz"
fi

# The new docker-compose.yml must be valid with this directory's files and .env before the checkout moves.
CHECK=$(mktemp "$APP_DIR/.compose-check.XXXXXX.yml"); TMPFILES+=("$CHECK")
git show "$M:docker-compose.yml" > "$CHECK" && docker compose --project-directory "$APP_DIR" -f "$CHECK" config -q \
  || stop "docker-compose.yml at ${M:0:7} is invalid; nothing was changed"

if [ -z "$RESUME" ]; then
  printf '%s\n%s\n' "$M" "$ID" > .migrate-in-progress.tmp
  mv .migrate-in-progress.tmp .migrate-in-progress
fi
[ "$HEAD" = "$M" ] || git merge --ff-only --no-overwrite-ignore --quiet "$M"
echo "Checkout at ${M:0:7}; the deploy lock is held. Migrate now in this shell: copy and check the data, then"
echo "docker compose up -d --remove-orphans. Do not edit tracked files or move the checkout. Leave with 'exit' when"
echo "done, or 'exit 1' to stop without recording."
bash -i || stop "the migration shell exited with an error: not recorded. Run $0 $M again, or abandon the migration (docs/deploy.md)"

# What runs must be what gets recorded: the checkout exactly at the commit, with no tracked file changed.
[ "$(git rev-parse HEAD)" = "$M" ] || stop "the checkout moved to $(git rev-parse --short HEAD) during the migration: not recorded. Return it to ${M:0:7} and run $0 $M again"
STATUS=$(git status --porcelain --untracked-files=no) || stop "git status failed: not recorded"
[ -z "$STATUS" ] || stop "tracked files changed during the migration ($(echo $STATUS)): not recorded. Undo the changes (the fix belongs in a new commit) and run $0 $M again"

read -r -p "Is the data migrated and checked on the new configuration? Type yes to record ${M:0:7}: " answer \
  || answer=""
[ "$answer" = yes ] || stop "not confirmed: not recorded. Run $0 $M again when the migration is done"

# Every service of the stack must run the new configuration (Compose's config hash on the container), not the
# containers from before the migration that could still answer the page checks. The hash covers the service's own
# definition but not top-level volume names, so the mounts of every container are compared too: each named volume
# (by its resolved name) and bind source of the service must be mounted at its target.
CFG=$(mktemp); MNT=$(mktemp); TMPFILES+=("$CFG" "$MNT")
docker compose config --format json > "$CFG" || stop "docker compose config failed: not recorded"
SERVICES=$(docker compose config --services) || stop "docker compose config failed: not recorded"
MOUNTS_MATCH='
import json, sys
cfg = json.load(open(sys.argv[1])); svc = sys.argv[2]; mounts = json.load(open(sys.argv[3])) or []
have = set()
for m in mounts:
    kind = m.get("Type")
    have.add((kind, m.get("Name") if kind == "volume" else m.get("Source"), m.get("Destination")))
volumes = cfg.get("volumes") or {}
missing = []
for v in cfg["services"][svc].get("volumes") or []:
    kind, src, tgt = v.get("type"), v.get("source"), v.get("target")
    if kind == "volume" and src:
        want = ("volume", (volumes.get(src) or {}).get("name") or src, tgt)
    elif kind == "bind":
        want = ("bind", src, tgt)
    else:
        continue
    if want not in have:
        missing.append("%s %s at %s" % want)
if missing:
    print("; ".join(missing)); sys.exit(1)
'
# The one-off WP-CLI service (profile tools) runs no container to inspect, but deploys run their imports in it:
# it must still bind the checkout's scripts/ at /scripts and content/ at /content with nothing mounted beneath them
# (volume, bind, tmpfs, config or secret). Under /var/www/html (the WordPress files volume, theme, mu-plugins) it
# must have exactly the wordpress service's mounts, named volume with subpath or bind source alike, none of them
# anonymous or tmpfs (private to each container); any other target the two share must match too.
TOOLS=$(mktemp); TMPFILES+=("$TOOLS")
docker compose --profile tools config --format json > "$TOOLS" || stop "docker compose --profile tools config failed: not recorded"
WPCLI_CHECK='
import json, os, sys
cfg = json.load(open(sys.argv[1])); app = os.path.realpath(sys.argv[2])
svcs = cfg.get("services") or {}; volumes = cfg.get("volumes") or {}
def entries(name):
    """Every mount of a service as target -> identity: named volumes by resolved name and normalized subpath,
    binds by real path; anonymous volumes and tmpfs are private storage of each container."""
    svc = svcs.get(name) or {}; out = {}
    for v in svc.get("volumes") or []:
        kind, src = v.get("type"), v.get("source")
        if kind == "volume" and src:
            sub = os.path.normpath("/" + ((v.get("volume") or {}).get("subpath") or "")).lstrip("/")
            ident = ("volume", (volumes.get(src) or {}).get("name") or src, sub)
        elif kind == "bind" and src:
            ident = ("bind", os.path.realpath(src))
        else:
            ident = ("private", kind)
        out[v.get("target")] = ident
    tmpfs = svc.get("tmpfs") or []
    for t in ([tmpfs] if isinstance(tmpfs, str) else tmpfs):
        out[t.split(":")[0]] = ("private", "tmpfs")
    for c in svc.get("configs") or []:
        out[c.get("target") or "/" + str(c.get("source"))] = ("config", c.get("source"))
    for s in svc.get("secrets") or []:
        t = str(s.get("target") or s.get("source"))
        out[t if t.startswith("/") else "/run/secrets/" + t] = ("secret", s.get("source"))
    return {os.path.normpath(t): i for t, i in out.items() if t}
def under(t, root):
    return t == root or t.startswith(root + "/")
if "wpcli" not in svcs:
    print("no wpcli service"); sys.exit(1)
cli, wp = entries("wpcli"), entries("wordpress")
bad = []
for target, sub in (("/scripts", "scripts"), ("/content", "content")):
    if cli.get(target) != ("bind", os.path.join(app, sub)):
        bad.append("%s is not %s/ of the checkout" % (target, sub))
    bad += ["%s is mounted beneath %s" % (t, target) for t in cli if t.startswith(target + "/")]
# The WordPress installation: wpcli must see exactly what the storefront sees, mount for mount, and it must be
# storage the two containers share (a named volume or a bind), not storage private to each container.
root = "/var/www/html"
wp_tree = {t: i for t, i in wp.items() if under(t, root)}
cli_tree = {t: i for t, i in cli.items() if under(t, root)}
if wp_tree.get(root, ("private",))[0] not in ("volume", "bind"):
    bad.append("%s of the wordpress service is not a named volume or bind" % root)
bad += ["%s is %s, which the two services cannot share" % (t, i[1]) for t, i in wp_tree.items() if i[0] == "private"]
for t in sorted(set(wp_tree) | set(cli_tree)):
    if wp_tree.get(t) != cli_tree.get(t):
        bad.append("%s is not mounted as in the wordpress service" % t)
for t, i in cli.items():
    if t in wp and not under(t, root) and i != wp[t]:
        bad.append("%s is not mounted as in the wordpress service" % t)
if bad:
    print("; ".join(sorted(set(bad)))); sys.exit(1)
'
miss=$(python3 -I -c "$WPCLI_CHECK" "$TOOLS" "$APP_DIR") \
  || stop "the wpcli service (profile tools) is wrong: ${miss:-see docker compose --profile tools config}: not recorded"

while read -r svc; do
  [ -n "$svc" ] || continue
  want=$(docker compose config --hash "$svc" | awk -v s="$svc" '$1 == s { print $2 }') || want=""
  ids=$(docker compose ps -q "$svc") || ids=""
  [ -n "$want" ] && [ -n "$ids" ] || stop "service $svc is not running the new configuration: not recorded"
  for id in $ids; do
    got=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$id") || got=""
    [ "$got" = "$want" ] || stop "service $svc still runs an older configuration (docker compose up -d --remove-orphans): not recorded"
    docker inspect -f '{{json .Mounts}}' "$id" > "$MNT" || stop "docker inspect failed for service $svc: not recorded"
    miss=$(python3 -I -c "$MOUNTS_MATCH" "$CFG" "$svc" "$MNT") \
      || stop "service $svc does not mount ${miss:-what the configuration says} (docker compose up -d --force-recreate $svc): not recorded"
  done
done <<< "$SERVICES"

PORT=$(docker compose config --environment | awk 'index($0, "BIND_PORT=") == 1 { v = substr($0, 11) } END { print v }') \
  || stop "docker compose config failed after the migration: not recorded. Fix it and run $0 $M again"
PORT=${PORT:-38090}
for path in / /shop/ /guides/; do
  code=$(curl -s --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' -H 'Host: tilegather.com' \
    -H 'X-Forwarded-Proto: https' "http://127.0.0.1:$PORT$path") || code="failed"
  [ "$code" = 200 ] || stop "page $path answers $code: not recorded. Fix it and run $0 $M again, or abandon the migration (docs/deploy.md)"
done
printf '%s\n%s\n' "$M" "manual-$(date +%Y%m%d%H%M%S)" > .deployed-commit.tmp
mv .deployed-commit.tmp .deployed-commit
rm -f .migrate-in-progress
echo "recorded ${M:0:7} as the last successful deploy; the backup backups/$ID.sql.gz stays until you delete it"
