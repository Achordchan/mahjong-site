#!/bin/bash
# tilegather-migrate <commit>: apply by hand a commit that an automatic deploy refuses because it changes the stack's
# storage or mounts (another volume, a moved bind mount…; see "What a deploy refuses" in docs/deploy.md), and record
# it as the last successful deploy so later deploys compare against it.
# Runs as the installed copy /usr/local/sbin/tilegather-migrate, as root, in a terminal on the server.
#
# The commit must directly extend the last successful deploy and change nothing but docker-compose.yml: content, theme
# or setup changes go through a normal deploy first, so none is skipped. Steps, each stopping the script (and so the
# record) when it fails: take the deploy lock (deploys and backups wait); check that no failed deploy or rollback is
# pending; check the new Compose file (valid, and changing where data lives, not how the stack is wired: see
# stack_check); back up the database and uploads under names of their own; write .migrate-in-progress (the target
# commit and that backup; deploys, backups and rollbacks refuse while it exists); create the new volumes, labeled with
# this migration (owned_check); stop the stack (no writes during the copy); fast-forward the checkout; open a shell
# for the copy, which must exit successfully; check the checkout, stack_check, the rendering (unchanged since before
# the shell) and owned_check again; start the new configuration with Caddy on a private port, so no customer can write
# to it yet, and check every service and the pages there; ask for an explicit confirmation; open it on BIND_PORT,
# check the pages again; only then record the commit in .deployed-commit and remove .migrate-in-progress.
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

# What a migration may change is where data lives, not how the stack is wired. The new configuration (all profiles,
# so the one-off wpcli service is included though it runs no container) is compared with the last successful deploy:
# - every bind of a checkout path (theme, mu-plugins, PHP and Caddy configuration, wpcli's /scripts and /content) is
#   still there, same service, target and source: deploys change those files and rely on them reaching containers;
# - every named volume (database, WordPress files, Caddy data) stays a named volume, never a bind (the deploy guards
#   volumes by name, and data inside the checkout or in an unguarded host path is out of its reach), an anonymous
#   volume or tmpfs, which a later down/up or recreate would replace with an empty one;
# - mounts that shared one storage (the WordPress files volume in wordpress, wpcli and caddy, the theme…) still share
#   one, with named volumes compared by resolved name and subpath and binds by real path (read-only modes may differ);
# - storage that was separate stays separate: a mount that moves goes to a volume the last deploy did not use, and
#   never to the same volume as a mount whose storage was another volume or bind, and a volume moves whole, each
#   mount keeping its subpath (so storages that did not overlap still do not);
# - nothing new is mounted beneath another mount (a volume at /content/posts or wp-content/plugins, a tmpfs, a config
#   or secret), which would hide what deploys write or what the services share.
STACK_CHECK='
import json, os, sys
old_cfg, new_cfg = (json.load(open(p)) for p in sys.argv[1:3]); app = os.path.realpath(sys.argv[3])
tracked = set(open(sys.argv[4]).read().split("\0")) - {""}
def entries(cfg):
    """Every mount of every service as {service: {target: identity}}: named volumes by resolved name and normalized
    subpath, binds by real path, configs and secrets by source; anonymous volumes and tmpfs are private storage."""
    volumes = cfg.get("volumes") or {}; result = {}
    for name, svc in (cfg.get("services") or {}).items():
        out = {}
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
        result[name] = {os.path.normpath(t): i for t, i in out.items() if t}
    return result
old, new = entries(old_cfg), entries(new_cfg)
in_checkout = lambda i: i[0] == "bind" and (i[1] == app or i[1].startswith(app + "/"))
persistent = lambda i: i is not None and i[0] in ("volume", "bind")
bad = []
for svc, mounts in old.items():
    now = new.get(svc, {})
    for t, i in mounts.items():
        if in_checkout(i) and now.get(t) != i:
            bad.append("%s %s is no longer ./%s of the checkout" % (svc, t, os.path.relpath(i[1], app)))
        elif i[0] == "volume" and (now.get(t) or ("",))[0] != "volume":
            bad.append("%s %s is no longer a named volume" % (svc, t))
        elif i[0] == "bind" and now.get(t) != i and (now.get(t) or ("",))[0] != "volume":
            bad.append("%s %s is no longer %s or a named volume" % (svc, t, i[1]))
shared = {}
for svc, mounts in old.items():
    for t, i in mounts.items():
        if persistent(i):
            shared.setdefault(i, []).append((svc, t))
for places in shared.values():
    if len(places) > 1 and len({new.get(s, {}).get(t) for s, t in places}) > 1:
        bad.append("%s no longer share one storage" % ", ".join("%s %s" % p for p in sorted(places)))
old_names = {i[1] for m in old.values() for i in m.values() if i[0] == "volume"}
moved = {}
for svc, mounts in old.items():
    for t, i in mounts.items():
        n = new.get(svc, {}).get(t)
        if not persistent(i) or n == i or n is None or n[0] != "volume":
            continue
        if n[1] in old_names:
            bad.append("%s %s moves to volume %s, which the last deploy already uses; data moves to a new volume" % (svc, t, n[1]))
        if i[0] == "volume" and n[2] != i[2]:
            bad.append("%s %s moves from subpath /%s to /%s; a volume moves whole, subpaths stay" % (svc, t, i[2], n[2]))
        moved.setdefault(n[1], set()).add(i[1] if i[0] == "volume" else i)
        moved.setdefault(n, set()).add(i)
for dest, sources in moved.items():
    if len(sources) > 1:
        where = "volume %s" % dest if isinstance(dest, str) else "volume %s at subpath /%s" % dest[1:]
        bad.append("%s would receive the data of %d separate storages" % (where, len(sources)))
for svc, mounts in new.items():
    for t, i in mounts.items():
        if old.get(svc, {}).get(t) != i and any(t.startswith(p.rstrip("/") + "/") for p in mounts if p != t):
            bad.append("%s %s is a new mount beneath another mount" % (svc, t))
for svc, mounts in new.items():
    for t, i in mounts.items():
        if in_checkout(i) and old.get(svc, {}).get(t) != i and os.path.relpath(i[1], app) not in tracked:
            bad.append("%s %s binds ./%s, which is not in the commit (server-local data does not belong in the checkout)"
                       % (svc, t, os.path.relpath(i[1], app)))
        elif i[0] == "bind" and not in_checkout(i) and old.get(svc, {}).get(t) != i:
            bad.append("%s %s binds %s outside the checkout, which automatic deploys do not guard; move data to a"
                       " named volume instead" % (svc, t, i[1]))
if bad:
    print("; ".join(sorted(set(bad)))); sys.exit(1)
'
# stack_check <compose file>: prints what the configuration in that file breaks, and fails, if anything. Run in
# $(...), so it removes its own temporary files.
stack_check() {
  local new old yml paths rc=0
  new=$(mktemp); old=$(mktemp); paths=$(mktemp); yml=$(mktemp "$APP_DIR/.compose-check.XXXXXX.yml")
  if ! docker compose --project-directory "$APP_DIR" -f "$1" --profile '*' config --format json > "$new"; then
    echo "docker compose config failed"; rc=1
  elif ! git show "$BASE:docker-compose.yml" > "$yml" \
    || ! docker compose --project-directory "$APP_DIR" -f "$yml" --profile '*' config --format json > "$old"; then
    echo "cannot read the configuration of the last deploy ${BASE:0:7}"; rc=1
  elif ! git ls-tree -r -t -z --name-only "$M" > "$paths"; then
    echo "cannot list the files of ${M:0:7}"; rc=1
  else
    python3 -I -c "$STACK_CHECK" "$old" "$new" "$APP_DIR" "$paths" || rc=1
  fi
  rm -f "$new" "$old" "$paths" "$yml"
  return $rc
}

# ports_ok <compose file> <private port> <public port>: rendered with BIND_PORT set to either port, the only published
# port of the whole stack is caddy on 127.0.0.1:<that port>, and nothing else in the configuration changes with it
# (project name, volumes, mounts…): the private trial runs on exactly the storage and containers that go public. The
# public start runs with BIND_PORT unset, so that rendering must be the one checked with <public port>.
PORTS_CHECK='
import json, sys
a, b, c = (json.load(open(p)) for p in sys.argv[1:4]); pa, pb = sys.argv[4], sys.argv[5]
bad = []
def published(cfg):
    return [(name, p.get("host_ip") or "0.0.0.0", str(p.get("published") or ""))
            for name, svc in (cfg.get("services") or {}).items() for p in svc.get("ports") or []]
for cfg, port in ((a, pa), (b, pb)):
    found = published(cfg)
    if found != [("caddy", "127.0.0.1", port)]:
        bad.append("with BIND_PORT=%s the stack publishes %s, not only caddy on 127.0.0.1:%s"
                   % (port, ", ".join("%s %s:%s" % f for f in found) or "nothing", port))
def without_port(cfg):
    cfg = json.loads(json.dumps(cfg))
    ((cfg.get("services") or {}).get("caddy") or {}).pop("ports", None)
    return cfg
if without_port(a) != without_port(b):
    bad.append("BIND_PORT changes more than the published port of caddy")
if c != b:
    bad.append("the configuration as .env alone renders it is not the one with BIND_PORT=%s" % pb)
if bad:
    print("; ".join(bad)); sys.exit(1)
'
ports_ok() {
  local a b c rc=0
  a=$(mktemp); b=$(mktemp); c=$(mktemp)
  if BIND_PORT=$2 docker compose --project-directory "$APP_DIR" -f "$1" --profile '*' config --format json > "$a" \
    && BIND_PORT=$3 docker compose --project-directory "$APP_DIR" -f "$1" --profile '*' config --format json > "$b" \
    && env -u BIND_PORT docker compose --project-directory "$APP_DIR" -f "$1" --profile '*' config --format json > "$c"; then
    python3 -I -c "$PORTS_CHECK" "$a" "$b" "$c" "$2" "$3" || rc=1
  else
    echo "docker compose config failed"; rc=1
  fi
  rm -f "$a" "$b" "$c"
  return $rc
}
# public_port: BIND_PORT as .env sets it (the port the host nginx proxies to).
public_port() {
  local p
  p=$(env -u BIND_PORT docker compose config --environment | awk 'index($0, "BIND_PORT=") == 1 { v = substr($0, 11) } END { print v }') || return 1
  echo "${p:-38090}"
}
# project_of <compose file>: the Compose project name it resolves to.
project_of() {
  docker compose --project-directory "$APP_DIR" -f "$1" config --format json | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])'
}

# render <compose file>: the whole configuration (all profiles) as the public start runs it, BIND_PORT from .env.
render() {
  env -u BIND_PORT docker compose --project-directory "$APP_DIR" -f "$1" --profile '*' config --format json
}
VOLUMES_OF='
import json, sys
for key, v in (json.load(sys.stdin).get("volumes") or {}).items():
    print(key, v.get("name") or key)
'
# this_site <container id> <working dir>: the container belongs to this checkout (Compose's working-directory label).
this_site() { [ -n "$2" ] && [ "$(realpath -m "$2")" = "$(realpath "$APP_DIR")" ]; }
# owned_check <compose file> before|after: prints why, and fails, unless what the configuration in that file runs as
# and mounts is this site's alone, on a server shared with other applications:
# - every container of the last deploy's and of the new Compose project belongs to this checkout (stopping them, or
#   up --remove-orphans, then never touches another application);
# - every volume it or the last deploy names that exists is used by no container outside this checkout, whatever its
#   labels;
# - a volume the last deploy's services mount exists; one of the last deploy that exists belongs to the old or new
#   project; any other volume is a destination of this
#   migration, which this script creates itself with the label tilegather.migration=<backup id>: before that, such a
#   volume may exist only with this migration's label (a retry), and after the shell it must exist with it.
owned_check() {
  local newp project rows cid dir names vols key vol owner users mig
  newp=$(project_of "$1") || { echo "cannot resolve the Compose project name"; return 1; }
  for project in "$OLD_PROJECT" "$newp"; do
    rows=$(docker ps -a --filter "label=com.docker.compose.project=$project" \
      --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}') \
      || { echo "cannot list the containers of project $project"; return 1; }
    while read -r cid dir; do
      [ -n "$cid" ] || continue
      this_site "$cid" "$dir" \
        || { echo "Compose project $project has container $cid of ${dir:-an unknown directory}, not this site"; return 1; }
    done <<< "$rows"
  done
  names=$(docker volume ls -q) || { echo "cannot list Docker volumes"; return 1; }
  vols=$(render "$1" | python3 -I -c "$VOLUMES_OF" | cut -d' ' -f2) \
    || { echo "cannot list the volumes of the configuration"; return 1; }
  # The last deploy's volumes too, even those the new configuration drops: the copy reads from them.
  vols=$(printf '%s\n%s\n' "$vols" "$OLD_VOLUMES" | sort -u)
  while read -r vol; do
    [ -n "$vol" ] || continue
    if ! grep -Fxq -- "$vol" <<< "$names"; then
      ! grep -Fxq -- "$vol" <<< "$OLD_SOURCES" \
        || { echo "volume $vol of the last deploy is missing (the copy's source and the fallback); check by hand"; return 1; }
      grep -Fxq -- "$vol" <<< "$OLD_VOLUMES" || [ "$2" = before ] || { echo "volume $vol was not created"; return 1; }
      continue
    fi
    users=$(docker ps -a --filter "volume=$vol" --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}') \
      || { echo "cannot list the containers using volume $vol"; return 1; }
    while read -r cid dir; do
      [ -n "$cid" ] || continue
      this_site "$cid" "$dir" \
        || { echo "volume $vol is used by container $cid of ${dir:-an unknown directory}, not this site"; return 1; }
    done <<< "$users"
    if grep -Fxq -- "$vol" <<< "$OLD_VOLUMES"; then
      owner=$(docker volume inspect -f '{{index .Labels "com.docker.compose.project"}}' "$vol") \
        || { echo "cannot inspect volume $vol"; return 1; }
      [ "$owner" = "$OLD_PROJECT" ] || [ "$owner" = "$newp" ] \
        || { echo "volume $vol of the last deploy belongs to ${owner:-no Compose project}, not this site"; return 1; }
    else
      mig=$(docker volume inspect -f '{{index .Labels "tilegather.migration"}}' "$vol") \
        || { echo "cannot inspect volume $vol"; return 1; }
      [ -n "${ID:-}" ] && [ "$mig" = "$ID" ] \
        || { echo "volume $vol already exists and was not created by this migration"; return 1; }
    fi
  done <<< "$vols"
}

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
# .migrate-in-progress: line 1 the full target commit, line 2 the id of the backup pair taken before anything changed,
# line 3 the digest of the configuration checked (see DIGEST), line 4 "public" once the cutover has begun. It is
# written only once both backup files exist and the Compose file passed, before anything is stopped.
RESUME=""; PHASE=""; ID=""; RD=""
if [ -e .migrate-in-progress ]; then
  [ -f .migrate-in-progress ] || stop ".migrate-in-progress is not a file; check it by hand"
  RM=$(sed -n 1p .migrate-in-progress); ID=$(sed -n 2p .migrate-in-progress); RD=$(sed -n 3p .migrate-in-progress)
  PHASE=$(sed -n 4p .migrate-in-progress)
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
  case "$PHASE" in
    "") ;;
    public) [ "$HEAD" = "$M" ] || stop ".migrate-in-progress says the new configuration was opened to the public, but the checkout is at ${HEAD:0:7}; check by hand"
            echo "WARNING: this migration was already opened to the public: the new database is live and may hold orders."
            echo "Resuming without stopping the stack or copying again; only the checks and the record are left." ;;
    *) stop ".migrate-in-progress has an unknown phase '$PHASE'; check by hand" ;;
  esac
  echo "resuming the migration to ${M:0:7}; backup from the first run: backups/$ID.sql.gz and backups/$ID-uploads.tgz"
else
  [ "$HEAD" = "$BASE" ] || stop "the checkout is at ${HEAD:0:7}, not the last deploy ${BASE:0:7}, and no migration is in progress"
fi

git merge-base --is-ancestor "$BASE" "$M" || stop "${M:0:7} does not extend the last deploy ${BASE:0:7}"
CHANGED=$(git diff --name-only "$BASE" "$M")
[ "$CHANGED" = docker-compose.yml ] \
  || stop "${M:0:7} must change only docker-compose.yml since ${BASE:0:7} (it changes: $(echo $CHANGED)); deploy the rest first"

# The new docker-compose.yml must be valid with this directory's files and .env, and change only where data lives,
# before anything else happens.
CHECK=$(mktemp "$APP_DIR/.compose-check.XXXXXX.yml"); TMPFILES+=("$CHECK")
git show "$M:docker-compose.yml" > "$CHECK" && docker compose --project-directory "$APP_DIR" -f "$CHECK" config -q \
  || stop "docker-compose.yml at ${M:0:7} is invalid; this run changed nothing"
miss=$(stack_check "$CHECK") \
  || stop "docker-compose.yml at ${M:0:7} rewires the stack, which no migration may do: ${miss:-see above}; this run changed nothing"
PORT=$(public_port) || stop "docker compose config --environment failed; this run changed nothing"
case "$PORT" in *[!0-9]*) stop "BIND_PORT in .env is not a port number; this run changed nothing" ;; esac
TRIAL=1; [ "$PORT" != 1 ] || TRIAL=2
miss=$(ports_ok "$CHECK" "$TRIAL" "$PORT") \
  || stop "docker-compose.yml at ${M:0:7} cannot be tried on a private port: ${miss:-see above}; this run changed nothing"
OLD_YML=$(mktemp "$APP_DIR/.compose-check.XXXXXX.yml"); TMPFILES+=("$OLD_YML")
git show "$BASE:docker-compose.yml" > "$OLD_YML" || stop "cannot read docker-compose.yml of ${BASE:0:7}; this run changed nothing"
OLD_PROJECT=$(project_of "$OLD_YML") || stop "cannot resolve the Compose project name of ${BASE:0:7}; this run changed nothing"
OLD_RENDER=$(mktemp); TMPFILES+=("$OLD_RENDER")
render "$OLD_YML" > "$OLD_RENDER" && OLD_VOLUMES=$(python3 -I -c "$VOLUMES_OF" < "$OLD_RENDER" | cut -d' ' -f2) \
  || stop "cannot list the volumes of ${BASE:0:7}; this run changed nothing"
# The volumes the last deploy's running services (those outside any profile) mount: the data that must still exist.
OLD_SOURCES=$(python3 -I -c '
import json, sys
cfg = json.load(sys.stdin); vols = cfg.get("volumes") or {}
for svc in (cfg.get("services") or {}).values():
    if not svc.get("profiles"):
        for v in svc.get("volumes") or []:
            if v.get("type") == "volume" and v.get("source"):
                print((vols.get(v["source"]) or {}).get("name") or v["source"])
' < "$OLD_RENDER" | sort -u) || stop "cannot list the volumes of ${BASE:0:7}; this run changed nothing"
# The configuration as it will run (BIND_PORT unset, as the public start runs it) is saved here and must be exactly
# the same after the shell: a change to .env during the copy cannot rename the project or the volumes behind the checks.
RENDER=$(mktemp); TMPFILES+=("$RENDER")
render "$CHECK" > "$RENDER" || stop "docker compose config failed; this run changed nothing"
# Its digest, with the last deploy's rendering, is recorded in .migrate-in-progress by the first run: every retry must
# find exactly that configuration, so .env cannot change what the migration was checked and confirmed with.
DIGEST=$({ render "$OLD_YML" && cat "$RENDER"; } | sha256sum | cut -d' ' -f1) && [ ${#DIGEST} = 64 ] \
  || stop "docker compose config failed; this run changed nothing"
[ -z "$RESUME" ] || [ "$RD" = "$DIGEST" ] \
  || stop "the configuration no longer renders as when this migration started (.env changed?); restore it and run $0 $M again"
# The script creates the new volumes itself (see below) as plain local volumes, so a new volume may set nothing but
# its name: a driver, driver options or labels in docker-compose.yml would not be honoured, and an external volume
# would have to exist already, which no destination may. A volume the last deploy used keeps its definition exactly:
# Docker cannot change the driver or options of an existing volume, so other backing storage means a new volume.
miss=$(python3 -I -c '
import json, sys
def volumes(path):
    return {(v.get("name") or k): {x: y for x, y in v.items() if x != "name"}
            for k, v in (json.load(open(path)).get("volumes") or {}).items()}
old, new = volumes(sys.argv[2]), volumes(sys.argv[1]); bad = []
for name, v in sorted(new.items()):
    if name in old:
        if v != old[name]:
            bad.append("volume %s changes its definition (driver, options, labels or external); move the data to a"
                       " new volume instead" % name)
    else:
        extra = sorted(k for k, x in v.items() if x not in (None, False, {}, []))
        if extra:
            bad.append("new volume %s sets %s (a new volume may set only its name)" % (name, ", ".join(extra)))
if bad:
    print("; ".join(bad)); sys.exit(1)
' "$RENDER" "$OLD_RENDER") || stop "${miss:-the new volumes cannot be created}: this run changed nothing"
miss=$(owned_check "$CHECK" before) || stop "${miss:-ownership check failed}: this run changed nothing"
NEW_PROJECT=$(project_of "$CHECK") || stop "cannot resolve the Compose project name; this run changed nothing"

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

# The marker goes down before anything is stopped, so a run cut off from here on (a failed stop, a closed terminal)
# is always resumed with this backup instead of a dump of a stopped or half-migrated stack.
if [ -z "$RESUME" ]; then
  printf '%s\n%s\n%s\n' "$M" "$ID" "$DIGEST" > .migrate-in-progress.tmp
  mv .migrate-in-progress.tmp .migrate-in-progress
fi
if [ "$PHASE" != public ]; then
  # The new volumes (any the last deploy did not use) are created here, empty and labeled with this migration, so
  # the copy can only go to storage this migration made; a retry finds them by that label.
  CREATED=""; REUSED=()
  while read -r key vol; do
    [ -n "$vol" ] && ! grep -Fxq -- "$vol" <<< "$OLD_VOLUMES" || continue
    names=$(docker volume ls -q) || stop "cannot list Docker volumes; check docker volume ls and run $0 $M again"
    if grep -Fxq -- "$vol" <<< "$names"; then
      REUSED+=("$key $vol")
    else
      docker volume create --label "tilegather.migration=$ID" --label "com.docker.compose.project=$NEW_PROJECT" \
        --label "com.docker.compose.volume=$key" "$vol" >/dev/null \
        || stop "could not create volume $vol; check docker volume ls and run $0 $M again"
    fi
    # docker volume create also succeeds on a volume someone else created meanwhile: the label decides.
    [ "$(docker volume inspect -f '{{index .Labels "tilegather.migration"}}' "$vol")" = "$ID" ] \
      || stop "volume $vol was not created by this migration; check it by hand, then run $0 $M again"
    CREATED+=" $vol"
  done <<< "$(python3 -I -c "$VOLUMES_OF" < "$RENDER")"
  # A write-free cutover: the lock keeps deploys and backups out, but customers, administrators and WP-Cron write to
  # the database through the running stack. Every container of the stack, under the last deploy's configuration and
  # under the new one (a retry may find either running), is stopped before the shell opens, so the data is copied
  # with nothing writing to it and MariaDB's files are at rest; the site is down until the migration starts it again.
  docker compose --project-directory "$APP_DIR" -f "$OLD_YML" --profile '*' stop \
    && docker compose --project-directory "$APP_DIR" -f "$CHECK" --profile '*' stop \
    || stop "could not stop the stack; check docker compose ps and run $0 $M again"
  # A retry before the cutover starts the copy over: a volume of this migration left by an earlier run may hold a
  # partial copy or what the private trial wrote, so it is removed, with the stopped containers that mount it (all of
  # this site, see owned_check; up recreates them), and created empty again. No customer has written to it yet.
  for entry in "${REUSED[@]}"; do
    key=${entry%% *}; vol=${entry#* }
    rows=$(docker ps -a --filter "volume=$vol" --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}') \
      || stop "cannot list the containers using volume $vol; run $0 $M again"
    ids=()
    while read -r cid dir; do
      [ -n "$cid" ] || continue
      this_site "$cid" "$dir" || stop "volume $vol is used by container $cid of ${dir:-an unknown directory}, not this site; check by hand"
      ids+=("$cid")
    done <<< "$rows"
    [ ${#ids[@]} -eq 0 ] || docker rm "${ids[@]}" >/dev/null \
      || stop "could not remove the stopped containers using volume $vol; run $0 $M again"
    docker volume rm "$vol" >/dev/null \
      && docker volume create --label "tilegather.migration=$ID" --label "com.docker.compose.project=$NEW_PROJECT" \
        --label "com.docker.compose.volume=$key" "$vol" >/dev/null \
      && [ "$(docker volume inspect -f '{{index .Labels "tilegather.migration"}}' "$vol")" = "$ID" ] \
      || stop "could not recreate volume $vol empty; check docker volume ls and run $0 $M again"
  done
  [ "$HEAD" = "$M" ] || git merge --ff-only --no-overwrite-ignore --quiet "$M"
  echo "Checkout at ${M:0:7}; the deploy lock is held and the stack is stopped (the site is down). Migrate now in"
  CREATED=${CREATED# }
  echo "this shell into the new, empty volumes it created (${CREATED:-none}), with throwaway containers, for example"
  echo "  docker run --rm -v OLD_VOLUME:/from:ro -v NEW_VOLUME:/to alpine cp -a /from/. /to/"
  echo "and start no container of the stack: after the shell this script starts the new configuration on a private"
  echo "port, checks it, and opens it to the public only when you confirm. Do not edit tracked files or move the"
  echo "checkout. Leave with 'exit' when the data is copied, or 'exit 1' to stop without recording."
  bash -i || stop "the migration shell exited with an error: not recorded. Run $0 $M again, or abandon the migration (docs/deploy.md)"
  # Nothing of the stack may have been started in the shell: a service's dependencies could have brought up Caddy on
  # the public port, open to orders before any check.
  for f in "$OLD_YML" "$APP_DIR/docker-compose.yml"; do
    running=$(docker compose --project-directory "$APP_DIR" -f "$f" --profile '*' ps -q) \
      || stop "cannot list the stack's containers: not recorded"
    [ -z "$running" ] || stop "containers of the stack were started in the shell ($(docker compose --project-directory "$APP_DIR" -f "$f" --profile '*' ps --format '{{.Service}}' | tr '\n' ' ')): not recorded. Stop them (docker compose stop); if caddy ran, check whether the new database took orders (docs/deploy.md), then run $0 $M again"
  done
fi

# What runs must be what gets recorded: the checkout exactly at the commit, with no tracked file changed.
[ "$(git rev-parse HEAD)" = "$M" ] || stop "the checkout moved to $(git rev-parse --short HEAD) during the migration: not recorded. Return it to ${M:0:7} and run $0 $M again"
STATUS=$(git status --porcelain --untracked-files=no) || stop "git status failed: not recorded"
[ -z "$STATUS" ] || stop "tracked files changed during the migration ($(echo $STATUS)): not recorded. Undo the changes (the fix belongs in a new commit) and run $0 $M again"

miss=$(stack_check "$APP_DIR/docker-compose.yml") || stop "the configuration rewires the stack: ${miss:-see above}: not recorded"
# Nor may .env have changed what the stack runs as (project, volume names…) since the checks before the shell, and
# what it runs as must still be this site's alone, with every new volume the one this migration created.
AFTER=$(mktemp); TMPFILES+=("$AFTER")
render "$APP_DIR/docker-compose.yml" > "$AFTER" && cmp -s "$RENDER" "$AFTER" \
  && [ "$({ render "$OLD_YML" && cat "$AFTER"; } | sha256sum | cut -d' ' -f1)" = "$DIGEST" ] \
  || stop "the configuration no longer renders as it did before the shell (.env changed?): not recorded. Restore it and run $0 $M again"
miss=$(owned_check "$APP_DIR/docker-compose.yml" after) || stop "${miss:-ownership check failed}: not recorded"

# Every service of the stack must run the new configuration (Compose's config hash on the container), not the
# containers from before the migration that could still answer the page checks. The hash covers the service's own
# definition but not top-level volume names, so the mounts of every container are compared too: each named volume
# (by its resolved name) and bind source of the service must be mounted at its target.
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
verify_running() {
  local cfg mnt services svc want ids id got miss
  cfg=$(mktemp); mnt=$(mktemp); TMPFILES+=("$cfg" "$mnt")
  docker compose config --format json > "$cfg" || stop "docker compose config failed: not recorded"
  services=$(docker compose config --services) || stop "docker compose config failed: not recorded"
  while read -r svc; do
    [ -n "$svc" ] || continue
    want=$(docker compose config --hash "$svc" | awk -v s="$svc" '$1 == s { print $2 }') || want=""
    ids=$(docker compose ps -q "$svc") || ids=""
    [ -n "$want" ] && [ -n "$ids" ] || stop "service $svc is not running the new configuration: not recorded"
    for id in $ids; do
      got=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.config-hash"}}' "$id") || got=""
      [ "$got" = "$want" ] || stop "service $svc still runs an older configuration: not recorded"
      docker inspect -f '{{json .Mounts}}' "$id" > "$mnt" || stop "docker inspect failed for service $svc: not recorded"
      miss=$(python3 -I -c "$MOUNTS_MATCH" "$cfg" "$svc" "$mnt") \
        || stop "service $svc does not mount ${miss:-what the configuration says}: not recorded"
    done
  done <<< "$services"
}
# pages_ok <port>: /, /shop/ and /guides/ answer 200 through Caddy on that local port, retried for up to two minutes
# while WordPress and Caddy start (neither has a readiness check).
pages_ok() {
  local path code deadline=$((SECONDS + 120))
  for path in / /shop/ /guides/; do
    while :; do
      code=$(curl -s --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' -H 'Host: tilegather.com' \
        -H 'X-Forwarded-Proto: https' "http://127.0.0.1:$1$path") || code="failed"
      [ "$code" = 200 ] && break
      [ $SECONDS -lt $deadline ] || { echo "page $path answers $code on port $1"; return 1; }
      sleep 5
    done
  done
}

# The public reaches the site only through the host nginx, which proxies to BIND_PORT. The new configuration is
# first started with Caddy on a free private port instead (Compose takes BIND_PORT from the environment before .env),
# so the checks and the operator can try it while no customer can write to the new database; a failure up to here
# leaves the old storage the only one that has taken orders, and falling back stays simple.
unset BIND_PORT
PORT=$(public_port) || stop "docker compose config failed after the migration: not recorded. Fix it and run $0 $M again"
if [ "$PHASE" != public ]; then
  PRIVATE=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])') \
    || stop "could not find a free local port: not recorded"
  [ "$PRIVATE" != "$PORT" ] || stop "the free port is the public one: not recorded; run $0 $M again"
  miss=$(ports_ok "$APP_DIR/docker-compose.yml" "$PRIVATE" "$PORT") \
    || stop "the configuration cannot be tried on a private port (${miss:-see docker compose config}): not recorded; the site is down"
  export BIND_PORT=$PRIVATE
  docker compose up -d --remove-orphans || stop "could not start the new configuration on port $PRIVATE: not recorded; the site is down"
  verify_running
  miss=$(pages_ok "$PRIVATE") || stop "$miss: not recorded; the site is down (not open to the public). Fix it and run $0 $M again, or fall back (docs/deploy.md)"
  echo "The new configuration runs privately: curl -H 'Host: tilegather.com' -H 'X-Forwarded-Proto: https' http://127.0.0.1:$PRIVATE/"
  read -r -p "Is the data migrated and checked there? Type yes to open the site to the public and record ${M:0:7}: " answer \
    || answer=""
  [ "$answer" = yes ] || stop "not confirmed: not recorded; the site is down (not open to the public). Run $0 $M again when the migration is done"
fi

# From here the site is public and the new database is live: a stop after this point means fixing forward, and a
# fallback must reconcile what the new database accepted (docs/deploy.md).
unset BIND_PORT
# The configuration about to go public must still be the one checked and tried (the confirmation can take a while).
render "$APP_DIR/docker-compose.yml" > "$AFTER" \
  && [ "$({ render "$OLD_YML" && cat "$AFTER"; } | sha256sum | cut -d' ' -f1)" = "$DIGEST" ] \
  || stop "the configuration no longer renders as when this migration started (.env changed?): not opened, not recorded. Restore it and run $0 $M again"
miss=$(owned_check "$APP_DIR/docker-compose.yml" after) || stop "${miss:-ownership check failed}: not opened, not recorded"
[ "$(git rev-parse HEAD)" = "$M" ] || stop "the checkout moved to $(git rev-parse --short HEAD): not opened, not recorded. Return it to ${M:0:7} and run $0 $M again"
STATUS=$(git status --porcelain --untracked-files=no) || stop "git status failed: not opened, not recorded"
[ -z "$STATUS" ] || stop "tracked files changed ($(echo $STATUS)): not opened, not recorded. Undo the changes and run $0 $M again"
printf '%s\n%s\n%s\npublic\n' "$M" "$ID" "$DIGEST" > .migrate-in-progress.tmp && mv .migrate-in-progress.tmp .migrate-in-progress \
  || stop "could not record the cutover in .migrate-in-progress: not opened, not recorded; the site is down"
docker compose up -d --remove-orphans || stop "could not open the new configuration on port $PORT: not recorded. It may be live; fix forward"
verify_running
miss=$(pages_ok "$PORT") || stop "$miss: not recorded. The new database may already be live; fix forward and run $0 $M again"
printf '%s\n%s\n' "$M" "manual-$(date +%Y%m%d%H%M%S)" > .deployed-commit.tmp
mv .deployed-commit.tmp .deployed-commit
rm -f .migrate-in-progress
echo "recorded ${M:0:7} as the last successful deploy; the backup backups/$ID.sql.gz stays until you delete it"
