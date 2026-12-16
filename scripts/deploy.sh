#!/bin/bash
# Server-side deploy for Tilegather: back up the database, fast-forward /opt/tilegather to origin/main,
# apply only what the new commits change, then health-check.
#
# GitHub Actions reaches this through a dedicated SSH key whose authorized_keys line forces this command, so
# that key can run nothing else. The forced command points at an installed copy outside the repo
# (/usr/local/sbin/tilegather-deploy): pulling a new version of this file does not change what the key may run.
# Install or update the copy (and scripts/rollback.sh as /usr/local/sbin/tilegather-rollback) by hand without moving
# the checkout, with the atomic temp-file-then-rename command in docs/deploy.md.
#
# Trust boundary: this runs as root and applies the repository's docker-compose.yml, so whoever can push to main
# controls the server. Only the owner can push to main; keep it that way (see docs/deploy.md).
#
# What runs, decided by the files changed between the last successfully deployed commit (kept in
# .deployed-commit, written only after every step and the health check pass, so a failed import is retried by the
# next deploy) and the new commit, plus whatever a failed deploy left in .deploy-pending:
#   content/categories|pages|posts|products  -> import-content.php for those sections only
#   scripts/import-content.php                -> import every section
#   scripts/setup-wordpress.sh                -> re-run setup (it resets shipping, plugins and store settings to
#                                                the repository's values, so it never runs on an unrelated push)
#   caddy/*, php/*                             -> recreate the caddy / wordpress container (single-file bind mounts
#                                                keep the old file until the container is recreated)
#   wp-content/ (theme, mu-plugins)            -> graceful PHP-FPM reload, so OPcache drops the old bytecode before
#                                                the health check (it would otherwise revalidate only after 60 s)
# Setup and import output is shown in full; an item the importer cannot import fails the deploy.
# "deploy <sha> full" (a manual run with full sync) runs setup and every import section.
# With a <sha>, origin/main must still be at that commit; if main has moved on, this run exits 78 without changing
# anything and the newer workflow run deploys the newer commit.
#
# It never touches other sites, host nginx, the .env file, blog_public or the coming-soon switch.
set -euo pipefail
APP_DIR=/opt/tilegather
BRANCH=main
KEEP_BACKUPS=10
# Exit codes 64 (request refused), 75 (server busy) and 78 (superseded) tell the workflow "nothing was changed"; 78
# even counts as success there. Only the explicit exits that set INTENDED_EXIT may return them: any other failure
# that happens to end with one of these codes (say from setup or the importer) is reported as 1.
INTENDED_EXIT=""
exit_code() {
  local rc=$1
  if [ "$rc" != "$INTENDED_EXIT" ]; then
    case $rc in 64|75|78) echo "(a step failed with exit $rc; reported as 1)" >&2; rc=1 ;; esac
  fi
  echo "$rc"
}
trap 'exit "$(exit_code $?)"' EXIT
# One fixed container name for every WP-CLI run of a deploy: if a deploy is cut off (SSH session or Compose client
# killed), its WP-CLI container can keep running without holding the lock. Nothing may start under the lock while
# such a container still runs.
WPCLI_NAME=tilegather-deploy-wpcli

# The SSH client's command text arrives here; accept only "deploy [<sha>] [full]".
REQ=${SSH_ORIGINAL_COMMAND:-deploy}
if ! [[ $REQ =~ ^deploy(\ [0-9a-f]{7,40})?(\ full)?$ ]]; then echo "refused: $REQ"; INTENDED_EXIT=64; exit 64; fi
FULL=no; [[ $REQ == *" full" ]] && FULL=yes
WANT=""; [[ $REQ =~ ^deploy\ ([0-9a-f]{7,40}) ]] && WANT=${BASH_REMATCH[1]}

cd "$APP_DIR"
exec 9>"$APP_DIR/.deploy.lock"
# Waits for a running deploy, rollback or nightly backup (all share this lock) instead of failing the push. A
# rollback changes .rollback-generation before it changes anything; if that happened while this deploy waited, the
# operator has just taken the site back from the commit this run would deploy, so it stops (a person decides).
GEN_BEFORE=$(cat .rollback-generation 2>/dev/null || true)
# 45 min covers a long preceding deploy (a full sync) plus a nightly backup; runs are not queued anywhere else, so
# this wait is what lets a push that lands during a slow deploy still deploy afterwards (or find itself superseded).
if ! flock -w 2700 9; then echo "another deploy, rollback or backup still holds the lock after 45 min; nothing was changed"; INTENDED_EXIT=75; exit 75; fi
if [ "$(cat .rollback-generation 2>/dev/null || true)" != "$GEN_BEFORE" ]; then
  echo "ERROR: a rollback ran while this deploy was waiting; nothing was changed. Revert the failed commit on main"
  echo "(that push deploys), or re-run this workflow once the cause is fixed."
  exit 1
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
if ! wpcli_clear; then echo "ERROR: nothing was changed; deploy again once it is cleared."; exit 1; fi
# Every docker compose call uses exactly this file: no automatic discovery of compose.yaml & co., no override files,
# whatever the checkout or .env holds (Compose gives the environment precedence over .env).
export COMPOSE_FILE=docker-compose.yml
log() { echo "[$(date -u +%H:%M:%S)] $*"; }
# env_get KEY: the value Docker Compose itself resolves for KEY from ./.env (its dotenv parsing and ${VAR}
# interpolation, environment taking precedence), via "docker compose config --environment". .env is never run as
# shell code. Only the requested key is printed; the rest (passwords) stays in the pipe. Prints nothing if unset.
env_get() {
  docker compose config --environment | awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { print v }'
}
if [ ! -f .env ]; then log "ERROR: $APP_DIR/.env is missing; nothing was changed."; exit 1; fi
# The public address the health check uses before a deploy counts as successful, and the stack's local port.
if ! SITE_URL=$(env_get SITE_URL) || ! BIND_PORT=$(env_get BIND_PORT); then
  log "ERROR: docker compose config --environment failed (see above); nothing was changed."; exit 1
fi
BIND_PORT=${BIND_PORT:-38090}
if [ -z "$SITE_URL" ]; then log "ERROR: SITE_URL is not set in .env; nothing was changed."; exit 1; fi
case "$BIND_PORT" in *[!0-9]*) log "ERROR: BIND_PORT in .env is not a port number; nothing was changed."; exit 1 ;; esac
if [ -e .restore-in-progress ]; then
  log "ERROR: a full database rollback is unfinished ($(cat .restore-in-progress)); nothing was changed."
  log "Finish it on the server with: tilegather-rollback full"
  exit 1
fi
if [ -e .migrate-in-progress ]; then
  log "ERROR: a manual migration is unfinished ($(sed -n 1p .migrate-in-progress 2>/dev/null || true)); nothing was changed."
  log "Finish it on the server with tilegather-migrate, or abandon it (docs/deploy.md)"
  exit 1
fi

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  log "ERROR: tracked files changed on the server; refusing to deploy over them"; git status --short --untracked-files=no; exit 1
fi
# The stack bind-mounts these directories from the checkout, and WP-CLI imports whatever content/ holds: a file Git
# does not track there (untracked or ignored, say a copied-in JSON file) would be imported or loaded as if it had been
# reviewed and merged. Only files of the deployed commit may be there; checked again just before setup and imports.
MOUNTED_PATHS=(caddy content php scripts wp-content)
untracked_mounted() { git status --porcelain --ignored --untracked-files=all -- "${MOUNTED_PATHS[@]}"; }
if ! EXTRA=$(untracked_mounted); then log "ERROR: git status failed; nothing was changed."; exit 1; fi
if [ -n "$EXTRA" ]; then
  log "ERROR: files Git does not track are in directories the stack mounts; move them out of $APP_DIR; nothing was changed:"
  printf '%s\n' "$EXTRA" >&2; exit 1
fi

OLD=$(git rev-parse HEAD)
# First run: the checkout is the last deployed state (it was updated only by hand until now).
[ -s .deployed-commit ] || git rev-parse HEAD > .deployed-commit
# .deployed-commit: line 1 the last successfully deployed commit, line 2 the id of the attempt that deployed it.
BASE=$(sed -n 1p .deployed-commit)
DONE_ATTEMPT=$(sed -n 2p .deployed-commit)
# .deploy-pending and .rollback-dump belong to the attempt named in .deploy-attempt. If .deployed-commit already
# names that attempt, it succeeded and was interrupted while removing them (they are removed right after
# .deployed-commit is replaced): discard them so this deploy neither redoes its steps nor keeps its old dump. This
# also holds when a full sync redeploys the same commit.
if [ -s .deploy-attempt ] && [ "$(cat .deploy-attempt)" = "$DONE_ATTEMPT" ]; then
  log "clearing leftovers of attempt $(cat .deploy-attempt), which finished"
  rm -f .deploy-pending .rollback-dump .deploy-attempt
fi
git fetch --quiet origin "$BRANCH"
NEW=$(git rev-parse FETCH_HEAD)
log "server at ${OLD:0:7}, last deployed ${BASE:0:7}, origin/$BRANCH at ${NEW:0:7}, full sync: $FULL"
if [ -n "$WANT" ] && [[ $NEW != "$WANT"* ]]; then
  log "superseded: this run is for ${WANT:0:7} but origin/$BRANCH is at ${NEW:0:7}; nothing changed, the newer run deploys it."
  INTENDED_EXIT=78; exit 78
fi
for c in "$OLD" "$BASE"; do
  if ! git merge-base --is-ancestor "$c" "$NEW"; then
    log "ERROR: commit ${c:0:7} on the server is not in origin/$BRANCH (history was rewritten or main was reset)."
    log "Nothing was changed. Reconcile by hand on the server after checking what differs."
    exit 1
  fi
done
# Paths reserved for the server whatever any .gitignore says: .env (but .env.example), backups/ and the deploy,
# rollback and check state files. A commit that tracks one of them is refused before anything changes, before the
# commit is even checked out for the Compose check (a .gitignore that stopped ignoring them would not stop this).
# Each name is refused as a path and as a directory prefix (.restore-in-progress/README would make the marker exist);
# the tree is read NUL-delimited so Git's filename quoting cannot hide a name.
RESERVED=$(git ls-tree -r -z --name-only "$NEW" \
  | { grep -zEx '(\.env|backups|\.deploy\.lock|\.(deployed-commit|deploy-pending|deploy-attempt|rollback-dump|rollback-generation|restore-in-progress|migrate-in-progress)(\.tmp)?|\.compose-check\.[^/]*)(/.*)?' || true; } \
  | tr '\0' ' ')
RESERVED=${RESERVED% }
if [ -n "$RESERVED" ]; then
  log "ERROR: ${NEW:0:7} tracks paths reserved for the server: $(echo $RESERVED); nothing was changed."; exit 1
fi
# Server-local files (.env with the credentials, backups/, the deploy state files…) are untracked and ignored, and
# Git's checkout may overwrite ignored files. A commit that starts tracking any path the server's .gitignore ignores
# (a force-added .env, say) is refused before anything changes; the update below also uses --no-overwrite-ignore.
IGNORED_ADDED=""
if ! git diff --no-renames --name-only --diff-filter=A -z "$OLD" "$NEW" > "$APP_DIR/.compose-check.added"; then
  rm -f "$APP_DIR/.compose-check.added"; log "ERROR: git diff failed listing the files ${NEW:0:7} adds; nothing was changed."; exit 1
fi
irc=0
IGNORED_ADDED=$(git check-ignore --no-index -z --stdin < "$APP_DIR/.compose-check.added" | tr '\0' ' ') || irc=$?
rm -f "$APP_DIR/.compose-check.added"; IGNORED_ADDED=${IGNORED_ADDED% }
case $irc in
  0) log "ERROR: ${NEW:0:7} tracks server-local (ignored) files: $IGNORED_ADDED; nothing was changed."; exit 1 ;;
  1) ;;
  *) log "ERROR: git check-ignore failed ($irc); nothing was changed."; exit 1 ;;
esac
# Only docker-compose.yml configures the stack. Another Compose file at the top of the new commit (compose.yaml,
# an override file…) would be picked up by anyone running docker compose by hand there, so it is refused.
EXTRA_COMPOSE=$(git ls-tree --name-only "$NEW" | grep -Ex '(docker-)?compose(\.override)?\.ya?ml|.*\.override\.ya?ml' | grep -vx docker-compose.yml || true)
if [ -n "$EXTRA_COMPOSE" ]; then
  log "ERROR: ${NEW:0:7} adds another Compose file ($(echo $EXTRA_COMPOSE)); only docker-compose.yml is used. Nothing was changed."
  exit 1
fi
# A broken docker-compose.yml must never reach the checkout: every later deploy (and its backup) runs Compose
# from this directory, so it would stay stuck. Validate the new file first, together with the new commit's other
# files (an env_file, the files it bind-mounts…) and this directory's .env.
# The new commit is checked out (through a temporary index, with the same filters and attributes as the real update)
# into a private temporary directory named like this one (so a project name derived from the directory stays the
# same), with a copy of .env; it is removed right after (and any copy left by an interrupted run is removed here
# first, under the lock). The reserved-path check above already refused a commit that tracks .env itself.
find "$APP_DIR" -maxdepth 1 -name '.compose-check.*' -exec rm -rf {} +
CHECK_PARENT=$(mktemp -d "$APP_DIR/.compose-check.XXXXXX")
CHECK_DIR=$CHECK_PARENT/$(basename "$APP_DIR")
if ! { mkdir "$CHECK_DIR" && GIT_INDEX_FILE="$CHECK_PARENT/index" git read-tree "$NEW" \
       && GIT_INDEX_FILE="$CHECK_PARENT/index" git checkout-index -a --prefix="$CHECK_DIR/" \
       && [ ! -e "$CHECK_DIR/.env" ] && [ ! -L "$CHECK_DIR/.env" ] \
       && cp -p --remove-destination .env "$CHECK_DIR/.env"; }; then
  rm -rf "$CHECK_PARENT"; log "ERROR: could not check out ${NEW:0:7} to check its Compose file; nothing was changed."; exit 1
fi
# The mounts and project name that must be kept are those of the last successful deploy (BASE): after a failed
# deploy the checkout holds the failed commit, and reverting a mount it added must stay possible. When the checkout
# is not at BASE, BASE is checked out the same way next to the new commit and used as the reference.
REF_DIR=$APP_DIR
if [ "$BASE" != "$OLD" ]; then
  REF_DIR=$CHECK_PARENT/base/$(basename "$APP_DIR")
  if ! { mkdir -p "$REF_DIR" && GIT_INDEX_FILE="$CHECK_PARENT/base-index" git read-tree "$BASE" \
         && GIT_INDEX_FILE="$CHECK_PARENT/base-index" git checkout-index -a --prefix="$REF_DIR/" \
         && [ ! -e "$REF_DIR/.env" ] && [ ! -L "$REF_DIR/.env" ] \
         && cp -p --remove-destination .env "$REF_DIR/.env"; }; then
    rm -rf "$CHECK_PARENT"; log "ERROR: could not check out ${BASE:0:7} to compare with; nothing was changed."; exit 1
  fi
fi
if ! docker compose --project-directory "$CHECK_DIR" -f "$CHECK_DIR/docker-compose.yml" --profile tools --profile '*' \
     config -q; then
  rm -rf "$CHECK_PARENT"; log "ERROR: docker-compose.yml at ${NEW:0:7} is invalid with that commit's files; nothing was changed."; exit 1
fi
# Compose does not require bind-mount sources to exist (it would create an empty directory in place of a missing
# file such as php/zz-site.ini), nor that they are of the right kind, and it happily points a service at another
# named volume. So, for every service including those behind a profile (wpcli, used by setup and imports), the live
# directory and the new commit's are both rendered and compared mount by mount (service + container target):
# - every bind mount of the live stack as last deployed successfully (wpcli's /scripts and /content, the PHP and
#   Caddy configuration…) must still be there, from the same path of the checkout (the deploy and the importer rely
#   on that layout), and every bind source inside the new commit's directory must exist there and must still be a
#   file or a directory as the live mount of the same service and target is;
# - no new mount of any kind (volume, tmpfs, config or secret file) may be added beneath a live mount of the same
#   service (it would hide files);
# - every named-volume mount of the live stack (the database in /var/lib/mysql, WordPress, Caddy's certificates) must
#   still be there and resolve to the same Docker volume and the same subpath in it, and every live volume keeps its
#   definition (driver, options…), which Docker cannot change in place. Moving data to another volume is a manual
#   migration.
read -r -d '' MOUNT_CHECK <<'PY' || true
import json, os, subprocess, sys

allowed = set(sys.argv[3].split())

def mounts(d):
    out = subprocess.run(["docker", "compose", "--project-directory", d, "-f", os.path.join(d, "docker-compose.yml"),
                          "--profile", "tools", "--profile", "*", "config", "--format", "json"],
                         stdout=subprocess.PIPE, check=True).stdout
    cfg = json.loads(out)
    # Bind sources are compared as the kernel resolves them (symlinks followed): any source outside the checkout,
    # written that way or reached through a symlink, is refused, and a retained mount must resolve to the same file
    # or directory of its checkout.
    root = os.path.realpath(d)
    top = cfg.get("volumes") or {}
    binds, vols, every, escapes = {}, {}, set(), []
    # Every declaration is indexed by the Docker volume it resolves to; two declarations of one volume must agree,
    # or the check below would see only one of them.
    defs = {}
    for k, v in top.items():
        res, body = v.get("name") or k, {x: y for x, y in v.items() if x != "name"}
        if res in defs and defs[res] != body:
            escapes.append(f"volume {res} is declared more than once with different definitions;")
        defs.setdefault(res, body)
    # File-backed configs and secrets are host files too: each must be a regular file inside the checkout.
    for kind_ in ("configs", "secrets"):
        for k, c in (cfg.get(kind_) or {}).items():
            if (c or {}).get("file"):
                src = os.path.realpath(os.path.abspath(c["file"]))
                if not (src.startswith(root + os.sep) and os.path.isfile(src)):
                    escapes.append(f"{kind_[:-1]} {k}: file {c['file']} is not a file inside the checkout ({src});")
                elif os.path.relpath(src, root).split(os.sep)[0] not in allowed:
                    # Same directories as bind mounts: never .env, backups or other server-local files.
                    escapes.append(f"{kind_[:-1]} {k}: file {os.path.relpath(src, root)} is not under {', '.join(sorted(allowed))};")
    for name, svc in (cfg.get("services") or {}).items():
        # Ways for a container to reach storage, devices or namespaces beyond the mounts checked here (another
        # container's mounts, host devices, the host's processes or network): none is used by this stack.
        for key in ("volumes_from", "devices", "device_cgroup_rules", "privileged", "cap_add", "security_opt",
                    "pid", "ipc", "uts", "userns_mode", "network_mode", "cgroup_parent", "cgroup"):
            if svc.get(key):
                escapes.append(f"{name}: sets {key}, which an automatic deploy does not allow;")
        for t in svc.get("tmpfs") or []:
            every.add((name, t.split(":")[0].rstrip("/") or "/"))
        # configs and secrets are mounted as files too (default targets /<name> and /run/secrets/<name>).
        for kind_, base in (("configs", "/"), ("secrets", "/run/secrets/")):
            for c in svc.get(kind_) or []:
                c = c if isinstance(c, dict) else {"source": c}
                t = c.get("target") or c.get("source") or ""
                every.add((name, os.path.normpath(t if t.startswith("/") else base + t)))
        for v in svc.get("volumes") or []:
            key = (name, v.get("target") or "")
            every.add((name, (v.get("target") or "").rstrip("/") or "/"))
            if v.get("type") == "bind":
                given = os.path.abspath(v.get("source") or "")
                src = os.path.realpath(given)
                if src.startswith(root + os.sep):
                    binds[key] = src
                    if os.path.relpath(src, root).split(os.sep)[0] not in allowed:
                        # The checkout root also holds .env, backups/, .git and the deploy state; the stack mounts
                        # only the repository directories checked for stray files (MOUNTED_PATHS).
                        escapes.append(f"{name}: bind source {os.path.relpath(src, root)} is not under {', '.join(sorted(allowed))};")
                elif src == root:
                    escapes.append(f"{name}: bind source {v.get('source')} is the whole checkout (with .env and backups);")
                else:
                    # This server runs other applications: the stack mounts nothing from outside its own checkout.
                    escapes.append(f"{name}: bind source {os.path.relpath(given, os.path.abspath(d))} resolves to {src}, outside the checkout;")
            elif v.get("type") == "volume" and v.get("source"):
                sub = os.path.normpath("/" + ((v.get("volume") or {}).get("subpath") or "")).lstrip("/")
                vols[key] = ((top.get(v["source"]) or {}).get("name") or v["source"]) + (":" + sub if sub else "")
    return root, binds, vols, every, defs, escapes

def kind(p):
    return "file" if os.path.isfile(p) else "directory" if os.path.isdir(p) else None

live_root, live_binds, live_vols, live_every, live_defs, _ = mounts(sys.argv[1])
root, new_binds, new_vols, new_every, new_defs, escapes = mounts(sys.argv[2])
for line in escapes:
    print(line)
# Docker cannot change the driver or options of an existing volume: a live volume keeps its definition.
for vol in sorted(set(live_defs) & set(new_defs)):
    if live_defs[vol] != new_defs[vol]:
        print(f"volume {vol} would change its definition (driver, options, labels or external);")
# A new volume is a plain local one: a driver, driver options (say a bind of a host directory) or external could make
# Compose mount storage outside this site, which this server shares with other applications.
for vol in sorted(set(new_defs) - set(live_defs)):
    extra = sorted(set(new_defs[vol]) - {"labels"})
    if extra:
        print(f"new volume {vol} sets {', '.join(extra)} (only plain named volumes may be added);")
for (name, target), src in sorted(new_binds.items()):
    rel = os.path.relpath(src, root)
    k = kind(src)
    old = kind(live_binds[(name, target)]) if (name, target) in live_binds else None
    if k is None:
        print(f"{name}: {rel} is missing;")
    elif old not in (None, k):
        print(f"{name}: {rel} is a {k} but the live mount at {target} is a {old};")
for (name, target), src in sorted(live_binds.items()):
    was = os.path.relpath(src, live_root)
    if (name, target) not in new_binds:
        print(f"{name}: {target} would no longer be mounted from {was};")
    elif os.path.relpath(new_binds[(name, target)], root) != was:
        print(f"{name}: {target} would be mounted from {os.path.relpath(new_binds[(name, target)], root)} instead of {was};")
for (name, target), vol in sorted(live_vols.items()):
    if new_vols.get((name, target)) != vol:
        print(f"{name}: {target} would no longer use volume {vol} (new: {new_vols.get((name, target)) or 'none'});")
# A new mount of any kind (bind, volume, anonymous, tmpfs) beneath a live mount would hide part of it.
live_targets = {(n, t.rstrip("/") or "/") for (n, t) in list(live_binds) + list(live_vols)}
for (name, target) in sorted(new_every - live_every):
    for (n, t) in sorted(live_targets):
        if n == name and target.startswith(t.rstrip("/") + "/"):
            print(f"{name}: a new mount at {target} would hide part of the live mount at {t};")
PY
if ! BAD_MOUNTS=$(python3 -I -c "$MOUNT_CHECK" "$REF_DIR" "$CHECK_DIR" "${MOUNTED_PATHS[*]}"); then
  rm -rf "$CHECK_PARENT"; log "ERROR: could not list the mounts of ${NEW:0:7}; nothing was changed."; exit 1
fi
if [ -n "$BAD_MOUNTS" ]; then
  rm -rf "$CHECK_PARENT"
  log "ERROR: ${NEW:0:7} changes mounts the live stack depends on: $(echo $BAD_MOUNTS) nothing was changed."; exit 1
fi
# The Compose project name decides which containers and named volumes (the database!) the stack uses. A commit that
# changed it would start a second, empty stack beside the live one (which could keep answering the health checks),
# and backups would then dump the wrong database. That is a manual migration, never an automatic deploy.
project_name() { docker compose --project-directory "$1" -f "$1/docker-compose.yml" config 2>/dev/null | sed -n 's/^name: //p' | head -n 1; }
CUR_PROJECT=$(project_name "$REF_DIR") || CUR_PROJECT=""
NEW_PROJECT=$(project_name "$CHECK_DIR") || NEW_PROJECT=""
# Every named volume the new commit uses (resolved names, all profiles), checked below.
if ! STACK_VOLUMES=$(docker compose --project-directory "$CHECK_DIR" -f "$CHECK_DIR/docker-compose.yml" --profile '*' \
    config --format json | python3 -I -c '
import json, sys
print("\n".join(sorted({v.get("name") or k for k, v in (json.load(sys.stdin).get("volumes") or {}).items()})))
'); then
  rm -rf "$CHECK_PARENT"; log "ERROR: could not list the volumes of ${NEW:0:7}; nothing was changed."; exit 1
fi
# The volumes the live stack's services mount (the last successful deploy, as a plain docker compose up runs it with
# the profiles .env enables): its data. They must exist; Compose would silently create an empty one in its place.
if ! REQUIRED_VOLUMES=$(docker compose --project-directory "$REF_DIR" -f "$REF_DIR/docker-compose.yml" config --format json \
    | python3 -I -c 'import json, sys
cfg = json.load(sys.stdin); vols = cfg.get("volumes") or {}
print("\n".join(sorted({(vols.get(v["source"]) or {}).get("name") or v["source"]
                         for svc in (cfg.get("services") or {}).values() for v in svc.get("volumes") or []
                         if v.get("type") == "volume" and v.get("source")})))
'); then
  rm -rf "$CHECK_PARENT"; log "ERROR: could not list the volumes of the live stack; nothing was changed."; exit 1
fi
# Single files bind-mounted into the services a plain docker compose up runs: Docker keeps the file it mounted, so a
# container only sees a new version of one when it is recreated (directories show their new files at once).
read -r -d '' FILE_MOUNTS <<'PY' || true
import json, os, subprocess, sys

def files(d):
    """{service: {(kind, target): path of the mounted file, resolved, relative to the checkout}} for every file the
    services of a plain docker compose up mount from checkout d: bind mounts, and file-backed configs and secrets."""
    out = subprocess.run(["docker", "compose", "--project-directory", d, "-f", os.path.join(d, "docker-compose.yml"),
                          "config", "--format", "json"], stdout=subprocess.PIPE, check=True).stdout
    cfg, root, res = json.loads(out), os.path.realpath(d), {}
    for name, svc in (cfg.get("services") or {}).items():
        res[name] = {}
        m = []
        for v in svc.get("volumes") or []:
            if v.get("type") == "bind":
                m.append((("bind", v.get("target") or ""), v.get("source") or ""))
        for kind, base in (("configs", "/"), ("secrets", "/run/secrets/")):
            for c in svc.get(kind) or []:
                c = c if isinstance(c, dict) else {"source": c}
                t = c.get("target") or c.get("source") or ""
                m.append(((kind, t if t.startswith("/") else base + t),
                          ((cfg.get(kind) or {}).get(c.get("source") or "") or {}).get("file") or ""))
        for key, s in m:
            src = os.path.realpath(s) if s else ""
            if src and os.path.isfile(src) and src.startswith(root + os.sep):
                res[name][key] = os.path.relpath(src, root)
    return res

live, new = files(sys.argv[1]), files(sys.argv[2])
for name, mounts in sorted(new.items()):
    # A service that mounts another file now (a changed declaration, a symlink anywhere on the way that points
    # elsewhere, or a first or last file mount) is recreated even if no file's content changed. Also when the live
    # stack has no such service: a failed attempt may have started it with other files.
    if live.get(name, {}) != mounts:
        print(f"R\t{name}\t")
    for rel in sorted(set(mounts.values())):
        # One record per line, tab-separated: a name that cannot be written that way exactly (control characters,
        # surrounding spaces) is refused rather than silently misread.
        if any(ord(ch) < 32 or ord(ch) == 127 for ch in name + rel) or rel != rel.strip() or name != name.strip():
            sys.exit(f"mounted file {rel!r} of {name!r} has a name the deploy cannot track")
        print(f"F\t{name}\t{rel}")
PY
if ! FILE_BINDS=$(python3 -I -c "$FILE_MOUNTS" "$REF_DIR" "$CHECK_DIR"); then
  rm -rf "$CHECK_PARENT"; log "ERROR: could not list the file mounts of ${NEW:0:7}; nothing was changed."; exit 1
fi
rm -rf "$CHECK_PARENT"
if [ -z "$CUR_PROJECT" ] || [ "$CUR_PROJECT" != "$NEW_PROJECT" ]; then
  log "ERROR: the Compose project name would change from '${CUR_PROJECT:-?}' to '${NEW_PROJECT:-?}'; nothing was changed."
  log "That moves the site to new containers and volumes: migrate by hand on the server, or keep the name."
  exit 1
fi
# This server runs other applications: up --remove-orphans and recreates act on every container of the project, so
# each must be this checkout's (Compose's working-directory label; a container without one counts as foreign). And
# every volume the commit uses that exists must be this project's and used by no other application's container,
# kept or added alike: Compose mounts whatever volume carries the name, another application's data included.
this_site() { [ -n "$1" ] && [ "$(realpath -m "$1")" = "$(realpath "$APP_DIR")" ]; }
if ! ROWS=$(docker ps -a --filter "label=com.docker.compose.project=$CUR_PROJECT" \
    --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}'); then
  log "ERROR: cannot list the containers of project $CUR_PROJECT; nothing was changed."; exit 1
fi
while read -r cid dir; do
  [ -n "$cid" ] || continue
  if ! this_site "$dir"; then
    log "ERROR: Compose project $CUR_PROJECT has container $cid of ${dir:-an unknown directory}, not this site; nothing was changed."; exit 1
  fi
done <<< "$ROWS"
if ! VOLUME_NAMES=$(docker volume ls -q); then log "ERROR: cannot list Docker volumes; nothing was changed."; exit 1; fi
while read -r vol; do
  [ -z "$vol" ] || grep -Fxq -- "$vol" <<< "$VOLUME_NAMES" \
    || { log "ERROR: volume $vol of the live stack is missing (Compose would start it empty); restore it first; nothing was changed."; exit 1; }
done <<< "$REQUIRED_VOLUMES"
if [ -n "$STACK_VOLUMES" ]; then
  while read -r vol; do
    [ -n "$vol" ] && grep -Fxq -- "$vol" <<< "$VOLUME_NAMES" || continue
    owner=$(docker volume inspect -f '{{index .Labels "com.docker.compose.project"}}' "$vol") || owner=""
    users=$(docker ps -a --filter "volume=$vol" --format '{{.ID}} {{.Label "com.docker.compose.project.working_dir"}}') \
      || { log "ERROR: cannot list the containers using volume $vol; nothing was changed."; exit 1; }
    while read -r cid dir; do
      [ -n "$cid" ] || continue
      this_site "$dir" || { log "ERROR: volume $vol is used by container $cid of ${dir:-an unknown directory}; nothing was changed."; exit 1; }
    done <<< "$users"
    if [ "$owner" != "$CUR_PROJECT" ]; then
      log "ERROR: volume $vol of ${NEW:0:7} exists for ${owner:-something other than this site}, not project $CUR_PROJECT; nothing was changed."
      exit 1
    fi
  done <<< "$STACK_VOLUMES"
fi

# Work to do = what changed since the last successful deploy, plus anything a failed deploy left pending
# (.deploy-pending). Keeping the pending list matters when a later commit reverts a partly applied one: the diff
# from the last good commit is then empty, but the half-applied import or config still has to be redone.
# Paths are compared with pathspecs, so Git's quoting of unusual file names cannot hide a change.
# git diff --quiet: 0 = no change, 1 = changed, anything else = Git error, which stops the deploy (inside the
# planning below a failed comparison must not be read as "changed" and trigger setup or a full import).
changed() {
  local rc=0
  git diff --quiet "$BASE" "$NEW" -- "$@" || rc=$?
  case $rc in 0) return 1 ;; 1) return 0 ;; *) log "ERROR: git diff failed ($rc) for $*"; exit 1 ;; esac
}
OPS=()
[ -s .deploy-pending ] && mapfile -t OPS < .deploy-pending
if changed caddy/; then OPS+=(recreate:caddy); fi
if changed php/; then OPS+=(recreate:wordpress); fi
while IFS=$'\t' read -r kind svc rel; do
  case "$kind" in
    R) OPS+=("recreate:$svc") ;;
    F) if changed ":(literal)$rel"; then OPS+=("recreate:$svc"); fi ;;
  esac
done <<< "$FILE_BINDS"
if changed wp-content/; then OPS+=(reload:php); fi
if [ "$FULL" = yes ] || changed scripts/setup-wordpress.sh; then OPS+=(setup); fi
for s in categories pages posts products; do
  if [ "$FULL" = yes ] || changed scripts/import-content.php "content/$s/"; then OPS+=("import:$s"); fi
done
# Planned before the backup and any attempt state, so a refusal below leaves the pending list and recovery point as
# they were. Written to .deploy-pending only after the backup (below).
planned() { [ ${#OPS[@]} -gt 0 ] && printf '%s\n' "${OPS[@]}" | grep -x -- "$1" >/dev/null; }
# Setup and imports run the commit's own scripts. A commit from before this runner (say a revert past it after a
# failed deploy, with the failed attempt's setup and imports still pending) has versions that deleted files on a live
# site or imported without reporting failures: never run those automatically. See Rollback in docs/deploy.md.
# grep reads to the end (no -q), so git show never dies of SIGPIPE under pipefail on a large script.
contract_ok() { git show "$NEW:$1" | grep 'tilegather-deploy-contract: 1$' >/dev/null; }
if { planned setup && ! contract_ok scripts/setup-wordpress.sh; } \
    || { planned 'import:.*' && ! contract_ok scripts/import-content.php; }; then
  log "ERROR: ${NEW:0:7} has setup or import scripts from before this deploy runner, and steps are pending for them"
  log "(${OPS[*]}); they are not run automatically. Nothing was changed."
  log "See \"Reverting past the deploy runner\" in docs/deploy.md."
  exit 1
fi

# Backups hold customer data: readable by root only.
# Every dump gets its own name (time + this process's PID), and is published with ln, which never replaces an existing
# file: a retry in the same second can neither overwrite the protected rollback dump nor any other.
# The name holds the moment the dump starts (its snapshot), in UTC (Z), which the rollback shows as the cut-off.
dump_name() { echo "predeploy-$(date -u +%Y%m%d-%H%M%SZ)-$$-$1.sql.gz"; }
DUMP=$(dump_name a)
# take_dump <name>: dump the database to backups/<name>; returns non-zero on failure or if that name exists.
# Explicit "|| exit 1" on each step: errexit does not apply inside a subshell whose status is tested.
take_dump() (
  umask 077
  mkdir -p backups && chmod 700 backups || exit 1
  # Written under a temporary name and renamed only when the whole dump succeeded, so an interrupted dump is never
  # mistaken for the newest predeploy-*.sql.gz.
  trap 'rm -f "backups/.partial-$1"' EXIT
  # The password goes through MYSQL_PWD inside the container, never on a command line (visible in ps).
  docker compose exec -T db sh -c 'MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb-dump -u"$MARIADB_USER" --single-transaction --quick "$MARIADB_DATABASE"' \
    | gzip > "backups/.partial-$1" || exit 1
  ln "backups/.partial-$1" "backups/$1" || exit 1   # fails if backups/$1 exists; the trap removes the partial name
  log "database backup backups/$1"
)
dump_ok() { [ -f "$1" ] && [ -s "$1" ] && gzip -t "$1" 2>/dev/null; }
db_up() { docker compose exec -T db healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1; }
# Checked before taking a new dump, so repeated pushes cannot pile up dumps while the recovery point is broken.
# An existing marker that is empty or names a missing or damaged file means the only recovery point from before the
# failed change is lost; a fresh dump would already hold part of that change, so it must not silently take its
# place. A person decides.
if [ -e .rollback-dump ] && ! dump_ok "$(cat .rollback-dump)"; then
  REC=$(cat .rollback-dump)
  log "ERROR: the backup from before the failed change (${REC:-none recorded: .rollback-dump is empty}) is missing or damaged; nothing was changed."
  log "Check it on the server. To use a fresh backup (taken after part of the change) as the recovery point instead: rm $APP_DIR/.rollback-dump, then deploy again."
  exit 1
fi
DB_RECOVERY=no
if ! take_dump "$DUMP"; then
  # A deploy never changes anything without a fresh backup, with one exception: the database is down, this retries
  # a failed deploy, and the dump from before that change is kept and intact. The database may be down because of
  # the very change this run fixes (say a bad database setting in docker-compose.yml), so the checkout and the
  # containers are updated first; a fresh backup is then required before setup or imports touch the database.
  if ! db_up && [ -e .rollback-dump ]; then   # its dump was validated above
    log "WARNING: database is down; updating containers first. $(cat .rollback-dump) holds the database from before the failed change."
    DB_RECOVERY=yes
  else
    log "ERROR: database backup failed; nothing was changed."; exit 1
  fi
fi
# The attempt id is recorded only once the backup worked (or the kept dump stands in for it), so a run that fails
# its first backup leaves no attempt state behind; it is still written before any other attempt state
# (.rollback-dump, .deploy-pending), so the leftovers check above can always tell whose state it is.
if [ ! -s .deploy-attempt ]; then
  echo "$(date +%Y%m%d%H%M%S)-$$-$RANDOM" > .deploy-attempt.tmp && mv .deploy-attempt.tmp .deploy-attempt
fi
ATTEMPT=$(cat .deploy-attempt)
# The rollback dump is the one taken before the first attempt of the current change: retries of a failed deploy
# dump a database that already holds part of the change, so they must not replace it. It is kept out of rotation
# until a deploy succeeds. .rollback-dump is removed only by a successful deploy, so its presence alone means an
# earlier attempt failed (even one whose plan had no steps, such as a docker-compose.yml-only change).
# Created only when absent (an existing one was validated above).
if [ ! -e .rollback-dump ]; then
  echo "backups/$DUMP" > .rollback-dump.tmp
  mv .rollback-dump.tmp .rollback-dump
fi
ROLLBACK_DUMP=$(cat .rollback-dump)
# Keep only the newest KEEP_BACKUPS pre-deploy dumps (plus the rollback dump) so frequent deploys cannot fill the
# disk (the nightly scripts/backup.sh keeps its own copies for 14 days).
ls -1t backups/predeploy-*.sql.gz 2>/dev/null | { grep -vxF "$ROLLBACK_DUMP" || true; } | tail -n +$((KEEP_BACKUPS + 1)) | xargs -r rm -f

if [ ${#OPS[@]} -gt 0 ]; then printf '%s\n' "${OPS[@]}" | sort -u > .deploy-pending.tmp; else : > .deploy-pending.tmp; fi
mv .deploy-pending.tmp .deploy-pending
has() { grep -qx "$1" .deploy-pending; }
log "to apply: $(tr '\n' ' ' < .deploy-pending)"

# From here on production changes. Any failure (compose, setup, import, page check) prints how to get back to the
# last successful deploy, then keeps its exit status.
on_exit() {
  local rc=$?
  [ "$rc" = 0 ] && return 0
  log "ERROR: deploy failed (exit $rc). Pending steps stay in .deploy-pending and are retried by the next deploy."
  log "Roll back to ${BASE:0:7} on the server with: tilegather-rollback code   (or full, to restore the database too)"
  log "Database from before this change (kept until a deploy succeeds): $APP_DIR/$ROLLBACK_DUMP"
  log "Reverting the commit does not unpublish content it imported; see Rollback in docs/deploy.md."
  exit "$(exit_code "$rc")"
}
trap on_exit EXIT

git merge --ff-only --no-overwrite-ignore --quiet "$NEW"
if [ "$(git rev-parse HEAD)" != "$NEW" ]; then log "ERROR: checkout is not at ${NEW:0:7} after the update"; exit 1; fi

# Every service with a recreate step that this commit runs (a step left by a failed attempt may name one it dropped).
RECREATE=()
ACTIVE=$(docker compose config --services)
while read -r svc; do
  if [ -n "$svc" ] && grep -qxF -- "$svc" <<< "$ACTIVE"; then RECREATE+=("$svc"); fi
done < <(sed -n 's/^recreate://p' .deploy-pending)
# --remove-orphans: a service the new docker-compose.yml no longer defines stops now, so the health checks below
# test the stack exactly as this commit defines it.
docker compose up -d --remove-orphans 2>&1 | tail -n 20
if [ ${#RECREATE[@]} -gt 0 ]; then
  log "recreating ${RECREATE[*]} (mounted config changed)"
  docker compose up -d --force-recreate --no-deps "${RECREATE[@]}" 2>&1 | tail -n 20
fi
if has reload:php && ! has recreate:wordpress; then
  log "reloading PHP-FPM (theme or mu-plugin code changed)"
  docker compose kill -s USR2 wordpress 2>&1 | tail -n 2   # SIGUSR2 = php-fpm graceful reload; the container keeps running
  sleep 2
fi

if [ "$DB_RECOVERY" = yes ]; then
  for _ in $(seq 1 30); do db_up && break; sleep 2; done
  if ! take_dump "$(dump_name r)"; then log "ERROR: database still unavailable after applying Compose"; exit 1; fi
fi
DB_CHANGED=no rc=0
if has setup || grep -q '^import:' .deploy-pending; then
  if ! EXTRA=$(untracked_mounted); then log "ERROR: git status failed"; exit 1; fi
  if [ -n "$EXTRA" ]; then
    log "ERROR: files Git does not track appeared in directories the stack mounts; nothing was imported:"
    printf '%s\n' "$EXTRA" >&2; exit 1
  fi
fi
if has setup; then
  log "running setup-wordpress.sh"
  DB_CHANGED=yes
  docker compose --profile tools run --rm -T --name "$WPCLI_NAME" wpcli sh /scripts/setup-wordpress.sh 2>&1 || rc=$?
fi

SECTIONS=()
for s in categories pages posts products; do
  if has "import:$s"; then SECTIONS+=("$s"); fi
done
if [ "$rc" != 0 ]; then
  log "ERROR: setup-wordpress.sh failed (exit $rc)"
elif [ ${#SECTIONS[@]} -gt 0 ]; then
  log "importing content: ${SECTIONS[*]}"
  DB_CHANGED=yes
  docker compose --profile tools run --rm -T --name "$WPCLI_NAME" wpcli wp eval-file /scripts/import-content.php "${SECTIONS[@]}" 2>&1 || rc=$?
else
  log "no content changes to import"
fi
# WP-CLI runs without the storefront's WP_REDIS_HOST, so its writes do not reach the object cache: clear the site's
# own Redis container directly, also after a failed step (which may have saved part of its changes), so visitors
# never get cached data that no longer matches the database. The deploy only succeeds if this worked.
if [ "$DB_CHANGED" = yes ]; then
  # Only Redis's reply is compared (Compose warnings stay on stderr, in the log); the command must also succeed.
  # Redis may have just been recreated (and has no health check): it must answer PING first, for up to 30 s.
  for _ in $(seq 1 15); do [ "$(docker compose exec -T redis redis-cli PING 2>/dev/null)" = PONG ] && break; sleep 2; done
  frc=0; flushed=$(docker compose exec -T redis redis-cli FLUSHALL) || frc=$?
  if [ "$frc" != 0 ] || [ "$flushed" != OK ]; then log "ERROR: Redis flush failed (exit $frc): $flushed"; exit 1; fi
  log "object cache flushed"
fi
if [ "$rc" != 0 ]; then exit "$rc"; fi

# Healthy = each of these pages loads completely (curl exit 0) with HTTP 200 twice: from the stack directly, and
# then over the public HTTPS address (Cloudflare -> host nginx -> this stack, following redirects, exactly as the
# workflow checks it afterwards). Only then is the deploy recorded as successful; until then the previous commit
# and the kept dump stay the rollback point.
# All six checks share one 5-minute deadline (retrying every 5 s, at most 20 s a try), so together with the
# lock wait and the deploy work the run ends well inside the workflow's timeout and Actions sees the result.
CHECK_DEADLINE=$((SECONDS + 300))
check_url() {
  local label=$1 code=000; shift
  while :; do
    if code=$(curl -s --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' "$@") && [ "$code" = 200 ]; then return 0; fi
    if [ $((SECONDS + 25)) -ge "$CHECK_DEADLINE" ]; then break; fi
    sleep 5
  done
  log "$label: last status $code (health-check time used up)"
  return 1
}
PUBLIC=${SITE_URL%/}  # checked non-empty at the start
for path in / /shop/ /guides/; do
  check_url "page $path" -H 'Host: tilegather.com' -H 'X-Forwarded-Proto: https' "http://127.0.0.1:$BIND_PORT$path" || exit 1
done
for path in / /shop/ /guides/; do
  check_url "public $PUBLIC$path" -L "$PUBLIC$path" || exit 1
done
printf '%s\n%s\n' "$NEW" "$ATTEMPT" > .deployed-commit.tmp
mv .deployed-commit.tmp .deployed-commit
rm -f .deploy-pending .rollback-dump .deploy-attempt
trap - EXIT
log "deployed $(git log -1 --format='%h %s') (/, /shop/, /guides/ return 200 directly and at $PUBLIC)"
