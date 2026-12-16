# Deploying to the server

Server: the owner's VPS (Ubuntu 22.04). It already runs other production
sites behind the host nginx. Rules: add only, never modify existing sites or containers.

## First install

0. The repository is public: `git clone https://github.com/Achordchan/mahjong-site.git /opt/tilegather`.
   The server's nginx is 1.18: use `listen 443 ssl http2;` (not the newer `http2 on;`).
1. In `/opt/tilegather` and create `.env` (chmod 600) from `.env.example` with random passwords
   (`openssl rand -base64 24`). `SITE_URL=https://tilegather.com`, `BIND_PORT=38090`.
2. `docker compose up -d`, then `docker compose --profile tools run --rm -e TG_BOOTSTRAP=1 wpcli sh /scripts/setup-wordpress.sh`
   (`TG_BOOTSTRAP=1` allows the install; without it, as in deploys, setup stops unless WordPress is already installed).
   Check: `curl -sI -H 'Host: tilegather.com' http://127.0.0.1:38090/` returns 200.
3. Temporary certificate: `mkdir -p /etc/ssl/tilegather && cd /etc/ssl/tilegather &&
   openssl req -x509 -nodes -newkey rsa:2048 -days 30 -subj "/CN=tilegather.com" -keyout selfsigned.key -out selfsigned.pem &&
   ln -sf selfsigned.pem fullchain.pem && ln -sf selfsigned.key privkey.pem && chmod 600 selfsigned.key`.
4. `tar czf /root/nginx-backup-$(date +%Y%m%d).tgz /etc/nginx`, copy `deploy/nginx/tilegather.com.conf` to
   `/etc/nginx/sites-available/tilegather.com`, symlink into `sites-enabled`, `nginx -t && systemctl reload nginx`.
   Re-check the other sites still answer. Check: `curl -skI --resolve tilegather.com:443:127.0.0.1 https://tilegather.com/` → 200.
5. DNS in Cloudflare: `tilegather.com` and `www` → server IP, proxied (orange), SSL mode "Full" for now.
   Then `certbot certonly --webroot -w /var/www/letsencrypt -d tilegather.com -d www.tilegather.com --deploy-hook "systemctl reload nginx"`,
   point the symlinks at `/etc/letsencrypt/live/tilegather.com/{fullchain,privkey}.pem`, `nginx -t && systemctl reload nginx`,
   and switch Cloudflare SSL mode to "Full (strict)".
6. Backups: install `scripts/backup.sh` as `/usr/local/sbin/tilegather-backup` (the loop under "One-time setup") and run it
   nightly from root's crontab: `30 3 * * * /usr/local/sbin/tilegather-backup >> /opt/tilegather/backups/backup.log 2>&1`.
   It takes the deploy lock (waiting up to 30 min for a running deploy or rollback) and skips the night, with an
   error in the log, while a full rollback is unfinished, so it never keeps a dump of a half-restored database.

## Updates (automatic)

Every push to `main` (a merged pull request) runs `.github/workflows/deploy.yml`. It SSHes to the server with a
deploy-only key, and the server runs `/usr/local/sbin/tilegather-deploy` (an installed copy of `scripts/deploy.sh`):
database backup to `backups/predeploy-*.sql.gz` (root-only, only the newest 10 are kept), `git merge --ff-only`
to origin/main (it stops without changing anything if the server's commit is not in main), `docker compose up -d`,
then only what changed since the last successful deploy (recorded in `.deployed-commit`, so a failed step is
retried by the next deploy; steps a failed deploy did not finish stay listed in `.deploy-pending` and are redone
even if a later commit reverts the files) needs:

| Changed | Runs |
| --- | --- |
| `content/<section>/` | `import-content.php <section>` (categories, pages, posts, products) |
| `scripts/import-content.php` | every import section |
| `scripts/setup-wordpress.sh` | `setup-wordpress.sh` |
| `caddy/`, `php/` | recreate the caddy / wordpress container |
| any single file a running service bind-mounts (also a file-backed config or secret) | recreate that service (Docker keeps the file it mounted); `tilegather-rollback code` recreates it again |
| `wp-content/` (theme, mu-plugins) | graceful PHP-FPM reload so OPcache drops old code before the health check |

After `setup-wordpress.sh` or an import (also a failed one) the site's Redis object cache is flushed
(`redis-cli FLUSHALL` in its own container, which must answer `OK`, or the deploy fails): WP-CLI writes straight
to the database without the storefront's cache settings, so this is what makes new prices and pages show.

Setup and imports run in a WP-CLI container named `tilegather-deploy-wpcli`. If a deploy is cut off while one runs
(say the SSH session drops), that container can keep writing to the database after the lock is released, so a
deploy, rollback or nightly backup refuses to start, changing nothing, while it still runs (or when Docker cannot
be asked): let it finish (`docker logs -f tilegather-deploy-wpcli`) or stop it, then run again. A finished one is
removed by whichever of them runs next.

A theme-only push therefore never touches products, prices, shipping or plugin settings. When a section is
imported, the repository wins for the items it lists (names, prices, publish status, variations); existing stock
status is kept. If the importer cannot import an item (bad JSON, missing page, failed save), it lists each one
and the deploy fails, so the Actions run turns red instead of passing with content left out. Before the deploy is
recorded as successful, the server checks that `/`, `/shop/` and `/guides/` return 200 both from the stack directly
and at the public address (`SITE_URL`, through Cloudflare and the host nginx); if either fails, the previous commit
and the kept dump stay the rollback point. The workflow then checks the same pages from outside as well.

Manual run: Actions > Deploy > Run workflow on `main`. Tick "full sync" to also run `setup-wordpress.sh` and every
import section (this resets shipping and store settings to the repository's values).

Merging to `main` is therefore the go-live step: merge only what should be on the live site. The deploy runs as
root and applies the repository's `docker-compose.yml`, so push access to `main` is the server's security
boundary: keep the repository owner as the only person who can push or merge.

### One-time setup (on the server, as root)

```
# Do not git pull first: the first automatic deploy compares against the commit the server is on now.
# (Before the pull request that adds deploy.sh is merged, fetch its branch instead of main.)
cd /opt/tilegather && git fetch origin main
# Install (and later update) the forced-command deploy script, the rollback and migration scripts and the nightly backup outside
# the checkout (a code rollback must not bring back older copies), atomically: a failed read never truncates a live copy.
for f in deploy rollback backup migrate; do
  git show "FETCH_HEAD:scripts/$f.sh" > "/usr/local/sbin/.tilegather-$f.new" \
    && bash -n "/usr/local/sbin/.tilegather-$f.new" && chmod 755 "/usr/local/sbin/.tilegather-$f.new" \
    && mv -f "/usr/local/sbin/.tilegather-$f.new" "/usr/local/sbin/tilegather-$f" \
    || { rm -f "/usr/local/sbin/.tilegather-$f.new"; echo "$f script NOT installed"; }
done
# The deploy's health check fetches the public site from this server: this must print 200 (if Cloudflare
# challenges the server, add a WAF skip rule for the server's own IP).
curl -s -o /dev/null -w '%{http_code}\n' -L https://tilegather.com/
# deploy and rollback read SITE_URL and BIND_PORT as Compose resolves them; this must print both (update Docker
# Compose if "config --environment" is unknown):
docker compose -f docker-compose.yml config --environment | grep -E '^(SITE_URL|BIND_PORT)='
# The deploy's Compose check also uses python3 (part of Ubuntu); this must print a version:
python3 --version
ssh-keygen -t ed25519 -N '' -C 'github-actions-tilegather-deploy' -f /root/.ssh/tilegather_deploy
echo "restrict,command=\"/usr/local/sbin/tilegather-deploy\" $(cat /root/.ssh/tilegather_deploy.pub)" >> /root/.ssh/authorized_keys
# DEPLOY_KNOWN_HOSTS, read from the server's own host key (not from a network scan):
echo "<server-ip> $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"          # SSH on port 22
echo "[<server-ip>]:<port> $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" # any other port
# Nightly backup from the installed copy. The log directory must exist before cron can open the log.
install -d -m 700 -o root -g root /opt/tilegather/backups
# root's crontab also holds the other services' jobs: save it first, only write it back if that worked, and remove
# only Tilegather's own two exact commands: the old `cd /opt/tilegather && sh scripts/backup.sh` (also with bash or
# ./) and a line that runs /usr/local/sbin/tilegather-backup, so re-running this leaves exactly one. Check the
# printed diff: only those lines may differ.
# The new crontab is built in a file and installed only if saving, filtering (grep exit 0 or 1, never 2 = error)
# and appending all worked; any failure leaves the current crontab untouched.
# P matches a job's schedule: five fields made only of cron characters (the first starting with a digit or *, so
# never a comment, a variable line or an @macro) or one @macro such as @daily. Both commands therefore only match
# in the command position, not as an argument of some other job.
P='^[[:space:]]*(@[[:alpha:]]+|[0-9*][0-9A-Za-z*/,-]*([[:space:]]+[0-9A-Za-z*/,-]+){4})[[:space:]]+'
B=/root/crontab.bak-$(date +%Y%m%d-%H%M%S); N="$B.new"
crontab -l > "$B" \
  && { grep -Ev -e "${P}cd /opt/tilegather[[:space:]]*&&[[:space:]]*((sh|bash)[[:space:]]+)?(\./)?scripts/backup\.sh([[:space:]]|$)" \
                -e "${P}/usr/local/sbin/tilegather-backup([[:space:]]|$)" "$B" > "$N"; [ $? -le 1 ]; } \
  && echo '30 3 * * * /usr/local/sbin/tilegather-backup >> /opt/tilegather/backups/backup.log 2>&1' >> "$N" \
  && crontab "$N" && { echo "crontab installed; changes:"; diff "$B" <(crontab -l) || true; } \
  || echo "crontab NOT changed: look at $B and $N"
```

Then in GitHub: Settings > Environments > New environment `production`, set "Deployment branches and tags" to
"Selected branches" with `main` only, and add these environment secrets: `DEPLOY_SSH_KEY` (contents of
`/root/.ssh/tilegather_deploy`), `DEPLOY_HOST`, `DEPLOY_USER` (`root`), `DEPLOY_PORT` (if not 22),
`DEPLOY_KNOWN_HOSTS`. Delete the private key file from the server afterwards.

`restrict` turns off port forwarding, agent forwarding and terminals; `command=` makes the key run only the deploy,
which accepts nothing but `deploy [<sha>] [full]`. To revoke: delete that line from `/root/.ssh/authorized_keys`.
When `scripts/deploy.sh`, `rollback.sh`, `backup.sh` or `migrate.sh` changes, re-run the install loop by hand (the server keeps
running the old copies until then).

### Manual update

`sudo /usr/local/sbin/tilegather-deploy`, or `sudo SSH_ORIGINAL_COMMAND='deploy full' /usr/local/sbin/tilegather-deploy`
for a full sync. Always go through this command (never `git pull` and `docker compose up` by hand): it takes the
deploy lock, refuses to run during an unfinished rollback, and does the backup, pending steps and page checks.

### What a deploy refuses (nothing is changed)

Before touching anything, a deploy checks the incoming commit and stops if it: tracks a server-local path (`.env`,
`backups/`, the deploy, rollback and migration state files), adds another Compose file, has a `docker-compose.yml`
that Compose rejects with that commit's files and the server's `.env`, changes the Compose project name, points a live
named-volume mount (database, WordPress files, Caddy certificates) at another volume or changes the definition
(driver, options) of a live volume, adds a volume that is not a plain local one (a driver, driver options such as a
bind of a host directory, or external), or drops, moves or changes the kind of a live bind mount (wpcli's `/scripts` and
`/content`, theme, mu-plugins, PHP and Caddy configuration), or adds a new mount beneath a live one (say under
`/content` or `/var/www/html`). Bind sources are compared as the kernel resolves them: a source outside the checkout,
written that way or reached through a symlink, is refused (the stack mounts nothing of the other applications), so is
one that is not under `caddy/`, `content/`, `php/`, `scripts/` or `wp-content/` (the checkout root itself holds `.env`,
the backups and the deploy state), and a symlink to another file of the checkout counts as a move. File-backed configs
and secrets must be files under the same directories, and one volume may not be declared twice with different settings. It
also stops while a directory the stack mounts from the checkout (`caddy/`, `content/`, `php/`, `scripts/`,
`wp-content/`) holds a file Git does not track, ignored files included: WP-CLI would import it, or WordPress load it, as
if it had been reviewed (checked again just before setup and imports). A deploy whose first backup fails leaves no
attempt state behind. Because other applications run on this server, it also stops if the Compose project
has a container that is not this checkout's (by Compose's working-directory label), if a named volume the commit uses
exists for another project or is used by another application's container, or if a volume the live stack mounts is
missing (Compose would start it empty). Rollbacks make the same container and volume checks against the last deploy's
configuration, and the nightly backup is skipped while the project has a container that is not this checkout's.

Only one of those is a migration: giving a named volume a new name, so the data moves to a new volume. That is done by
hand on the server with the installed copy of `scripts/migrate.sh`, as root in a terminal, and the commit must rename
volumes and change nothing else (below). Every other refused change is not supported at all, by a deploy or a
migration: push a commit that undoes it (the next deploy then goes through), and if the stack really must change that
way, plan it as a separate, reviewed manual change.

```
tilegather-migrate <commit>   # the pushed commit with the new docker-compose.yml
```

Mounts are compared with the last successful deploy (line 1 of `.deployed-commit`), so the migration must end by
recording its commit there; the script does that, and only when every step before it worked. It first takes the deploy
lock (deploys and backups wait, and it refuses if one is running), then refuses, changing nothing, unless the commit
is on `main`, directly extends the last successful deploy and changes nothing but `docker-compose.yml` (deploy
content, theme or setup changes normally first, so none is skipped), and no failed deploy or rollback is pending.

Next it checks the new `docker-compose.yml`: Compose must accept it, and a migration may change which Docker volumes
hold the data, nothing else. Rendered across all profiles with the server's `.env`, the new configuration must be the
last deploy's with only the names of top-level volumes changed: every service, mount, subpath, bind, port, project
name and volume definition stays as it is (an image upgrade or any other change goes through a normal deploy, before
or after), so a volume always moves whole. A renamed volume must get a name the last deploy did not use, and no two
volumes that were separate may be renamed to the same new one; at least one must be renamed (a commit that moves no
data is a normal deploy). Rendered with `BIND_PORT` set to a private port and to the public one, the only published
port must be Caddy's on `127.0.0.1:$BIND_PORT`, and nothing else may change with it (project name, volumes, mounts),
so that the private trial below runs exactly what goes public; rendered with `BIND_PORT` unset, as the public start
runs, it must be the public rendering. The configuration as it will run must be this site's alone on this shared
server: neither the last deploy's nor the new Compose project may have a container that is not this checkout's (one
without a working-directory label counts as foreign); no existing volume it or the last deploy names may be used by a
container outside this checkout, whatever its labels; a volume mounted by the last deploy's services (those a plain
`docker compose up` runs, with the profiles `.env` enables) must exist (it is the copy's source and the fallback), and
one of the last deploy's that exists must belong to one of those two projects; and any other volume, the destination
of the copy, must not exist yet, except on a retry with this migration's own label (see below), and may set nothing
but its name in `docker-compose.yml` (no driver, driver options, labels or `external`), since the script creates it as
a plain local volume.

Then, still under the lock, it backs up the database and uploads as `backups/premigrate-<commit>-<time>-<pid>.sql.gz`
and `…-uploads.tgz`: names no other run can overwrite, both checked with `gzip -t` and the uploads archive with `tar
-tzf`, and left alone by the nightly and deploy rotations (delete them by hand once the migration has proved itself).
It writes `.migrate-in-progress` (the target commit, that backup's name and a digest of the old and new configurations
as rendered with the server's `.env`, across all profiles and with only the profiles `.env` enables), so that from
here on a retry always resumes with that backup, creates the new volumes itself, empty and labeled
`tilegather.migration=<backup name>`, then stops every container of the stack, under both the last deploy's and the
new configuration, so that no order, admin change or WP-Cron job writes to the old database after it is copied and
MariaDB's files are at rest: the site is down from here. On a retry before the cutover, the volumes an earlier run
created (which may hold a partial copy or what the private trial wrote) are removed, with the stopped containers that
mount them (each checked again to be this checkout's, and the volume to carry this migration's label right before it
is removed), and created empty again, so every copy starts clean. It fast-forwards the checkout and opens a shell:
copy the data into those new volumes with throwaway containers (for example `docker run --rm -v OLD:/from:ro -v
NEW:/to alpine cp -a /from/. /to/`) and start no container of the stack, since a service's dependencies could bring up
Caddy on the public port; do not edit tracked files or move the checkout, a fix belongs in a new commit, then `exit`,
or `exit 1` to stop.

After the shell no container of the stack may be running, the checkout must still be exactly the commit with no
tracked file changed, the configuration must still pass the checks above, render exactly as it did before the shell
and as the digest records (so a change to `.env` cannot rename the project or a volume behind them), and still be this
site's alone, every new volume carrying this migration's label. The script then starts the new configuration with
Caddy on a free private port instead of `BIND_PORT` (the host nginx, the only way in for the public, still gets no
answer), checks that every service runs a container with the new configuration (Compose's config hash) mounting the
configured named volumes and bind sources, and that `/`, `/shop/` and `/guides/` load there (retried for up to two
minutes while the containers start), and prints a `curl` line to try it. Only when you type `yes`, and the
configuration still matches the digest and passes the ownership checks again, and the checkout is still exactly the
commit with no tracked file changed, does it mark the cutover in `.migrate-in-progress`, restart Caddy on `BIND_PORT`,
check the services and pages again and record the commit, then remove `.migrate-in-progress`. Otherwise it stops and
says so: fix the cause and run `tilegather-migrate <commit>` again. Every retry first requires the configuration to
match that digest. Before the cutover a retry resumes with the first run's backup (verified again) instead of dumping
the half-migrated stack; after it, a retry warns that the new database is live and only repeats the checks and the
record, without stopping the stack or opening the copy shell again.

Up to the `yes`, no customer can have written to any of the stack's storage (the host nginx gets no answer from the
private trial), so falling back is simple. The old volumes of the renamed ones have not been written to since the
stop: the copy only reads them. The volumes the migration kept are the same in both configurations, so the private
trial ran on them: what it wrote (your own test requests, WP-Cron, caches) stays there after a fallback, but no order
or customer change does. With the checkout still at the new commit, remove the new containers and keep every volume,
then start the last deploy on its volumes:

```
cd /opt/tilegather
docker compose down --remove-orphans      # the new configuration's containers; no -v, every volume stays
git reset --hard <last deploy>            # line 1 of .deployed-commit
docker compose up -d
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: tilegather.com' -H 'X-Forwarded-Proto: https' http://127.0.0.1:38090/
rm .migrate-in-progress                   # only once the old site answers 200
```

After the `yes` the site is public and the new database is live: fix forward. A fallback from then on means
reconciling what the new database accepted (orders and their customers above all) into the old one by hand; never just
restart the old storage, copy again or restore the premigration backup over it. While `.migrate-in-progress` exists,
automatic deploys, the nightly backup and rollbacks refuse to run. The migration commit's own automatic deploy waits
for the lock and then finds the server already at that commit.

## Rollback

A failed deploy prints the commit it started from (the last successful deploy) and the database dump taken before
the first attempt of the change (`.rollback-dump` keeps it out of rotation until a deploy succeeds; later retries
dump a database that may already hold part of the change). Roll back with the installed copy of
`scripts/rollback.sh` (it lives outside the checkout, so it still works after the checkout is reset to a commit
without it), as root:

- `tilegather-rollback code`: checkout and containers back to the last successful deploy, and the Redis object
  cache flushed (it must answer `OK`), since the failed deploy may have written to the database without reaching
  its own flush; then `/`, `/shop/` and `/guides/` must load completely with 200. The pending steps stay,
  so the next deploy re-imports the reverted content and puts back what the failed attempt changed. It does not
  remove content: the importer only creates and updates, so a guide, product or category the failed deploy
  imported stays published (unpublish it in WordPress admin). The one destructive step is variations: a variation
  removed from `products.json` is deleted for good, and reverting recreates it with a new ID and default stock
  settings.
- `tilegather-rollback full`: also restores the dump, so the database comes back exactly as it was. Files in the
  WordPress volume (plugins, uploads) are not restored, and need not be: on an existing site a deploy only adds
  files there, a missing plugin's directory (setup), which WordPress loads only if the database lists it as active,
  and uploaded images (imports), which only the posts that refer to them use. It never deletes files and never
  touches the Redis drop-in (`object-cache.php`, enabled only at first install), so after the restore WordPress
  loads exactly the code it loaded before and every file the restored database refers to is there. It undoes orders
  and edits made since the dump was taken, so check first. The site goes offline (the checkout is reset first, then every container of the stack is
  removed with that known-good `docker-compose.yml`, including services only the failed commit defined, and only db
  and redis are started again, so no visitor, admin or WP-Cron can write), once MariaDB reports ready the database is emptied (so tables the
  failed change created go too) and the dump loaded into it, the site's Redis object cache is flushed
  (`redis-cli FLUSHALL` in its own container, which must answer `OK`), then the site is started and `/`, `/shop/`, `/guides/` must load completely with 200. Progress
  is kept in `.restore-in-progress`: while it exists, automatic deploys refuse to run. It says `stopping` until no
  container started from the checkout is left running, db and redis are started again on their own, and a person has
  typed `restore` at the prompt (the site is offline by then and the database readable, the prompt shows how, so nothing written before can be missed; the prompt gives the time the backup started, in UTC, from its
file name, since writes made during the dump are not in it; anything else stops there with the site offline and the
  database untouched), then `started`. A run interrupted at `stopping` has not
  touched the database, but the site may have taken orders in between: the next run says so, and `full` then takes
  the site offline again and restores the dump over those orders too (check first, as for the first run), while
  `code` keeps the database and clears the marker once the site is back. A retry after `started` never goes back to
  `stopping` (the database may be half restored, so `code` stays refused), and a retry after the database was
  restored only restarts and checks the site (it never replays the dump over orders taken since). When
  everything passed, the failed attempt's state files and `.restore-in-progress` are removed and the next deploy
  starts clean.

Both hold the deploy lock for the whole run (they refuse to start while a deploy or the nightly backup runs, and no
deploy or backup can start until they finish; a deploy that was already waiting for the lock stops without changing
anything once a rollback has run, so it cannot re-apply the commit just rolled back) and stop at the first failure with `ROLLBACK INCOMPLETE`, keeping their state: fix the cause and run
the same command again. They refuse when there is no failed attempt, including when the last deploy succeeded and
only its clean-up was interrupted, and `code` refuses while a `full` rollback is unfinished (past `stopping`). If
`.restore-in-progress` holds anything but `stopping`, `started` or `restored`, both refuse: check the database and site by hand. Afterwards revert the
failed commit on `main` so the next deploy does not bring it back.

If the kept dump from before a failed change goes missing or is damaged (or `.rollback-dump` itself is emptied), the next deploy stops and says so rather
than treating a newer dump (which already holds part of the change) as the recovery point. Check the file; to
use a fresh backup instead (it will already hold part of the failed change), remove `/opt/tilegather/.rollback-dump`
and deploy again. The check runs before any new dump, so repeated pushes do not pile up backups meanwhile.

If a failed deploy left the database container down (for example a bad database setting in `docker-compose.yml`),
push the fix as usual. When the database is down, the kept dump from before the failed change is intact and this
is a retry, the deploy updates the checkout and containers first, waits for the database, and takes a fresh backup
before setup or imports run; if that backup fails it stops. In every other case (a first attempt, or a database
that is up but cannot be dumped, such as a full disk) it changes nothing without a fresh backup.

Removing the site entirely: `docker compose down` (volumes stay), remove `/etc/nginx/sites-enabled/tilegather.com`, `nginx -t && systemctl reload nginx`.

### Reverting past the deploy runner

The deploy runs a commit's own `setup-wordpress.sh` and `import-content.php` only if they carry the line
`tilegather-deploy-contract: 1`; older versions deleted files on a live site or imported without reporting failures.
So if the first deploy of the runner fails and `main` is reverted to a commit from before it while setup or imports
are pending, the deploy refuses before changing anything in production. Prefer fixing forward (a new commit on top of
the runner). If the revert is really wanted: on the server run `tilegather-rollback code` (or `full`, which also
restores the database), then remove `/opt/tilegather/.deploy-pending` (the failed attempt's steps, which the old
scripts must not replay) and deploy on the server with `sudo /usr/local/sbin/tilegather-deploy` (it fetches the
current `main`; the revert also removed the workflow, and re-running an old workflow run asks for a superseded
commit). That works only if the reverted commit has nothing to set up or import compared with the last successful
deploy: check first with `git -C /opt/tilegather diff --stat "$(sed -n 1p /opt/tilegather/.deployed-commit)"
origin/main -- scripts/setup-wordpress.sh scripts/import-content.php content/` (after `git fetch`). If it lists
anything (say content merged before the runner and never deployed), the deploy refuses again: revert that too, or
fix forward with a commit that keeps the runner's scripts.
Once the runner has deployed successfully, a revert past it changes those scripts and is always refused: fix forward.

### Tests

`bash tests/deploy/run.sh` runs the deploy and rollback scripts against throwaway Git repositories, with docker and
curl stubbed (Compose still renders the configuration, so the docker CLI with the compose plugin is needed): a
successful deploy, a failed import with its retry and revert, a failed first backup, a file-backed config change
with code rollback, a full restore interrupted at each stage (including after the database was restored), the refusals (stray files, binds outside the repository
directories, `volumes_from`) and a revert to scripts older than the runner. It refuses to run unless `docker` and `curl` resolve to
its stubs. The "Deploy script tests" workflow runs
it on every pull request that changes the scripts.
