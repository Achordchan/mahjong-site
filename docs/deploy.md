# Deploying to the server

Server: the owner's VPS (Ubuntu 22.04). It already runs other production
sites behind the host nginx. Rules: add only, never modify existing sites or containers.

## First install

0. The repository is public: `git clone https://github.com/Achordchan/mahjong-site.git /opt/tilegather`.
   The server's nginx is 1.18: use `listen 443 ssl http2;` (not the newer `http2 on;`).
1. In `/opt/tilegather` and create `.env` (chmod 600) from `.env.example` with random passwords
   (`openssl rand -base64 24`). `SITE_URL=https://tilegather.com`, `BIND_PORT=38090`.
2. `docker compose up -d`, then `docker compose --profile tools run --rm wpcli sh /scripts/setup-wordpress.sh`.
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
6. Backups: cron `scripts/backup.sh` nightly.

## Updates (automatic)

Every push to `main` (a merged pull request) runs `.github/workflows/deploy.yml`. It SSHes to the server with a
deploy-only key, and the server runs `/usr/local/sbin/tilegather-deploy` (an installed copy of `scripts/deploy.sh`):
database backup to `backups/db-predeploy-*.sql.gz` (root-only, only the newest 10 are kept), `git merge --ff-only`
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
| `wp-content/` (theme, mu-plugins) | graceful PHP-FPM reload so OPcache drops old code before the health check |

A theme-only push therefore never touches products, prices, shipping or plugin settings. When a section is
imported, the repository wins for the items it lists (names, prices, publish status, variations); existing stock
status is kept. If the importer cannot import an item (bad JSON, missing page, failed save), it lists each one
and the deploy fails, so the Actions run turns red instead of passing with content left out. The workflow then checks `/`, `/shop/` and `/guides/` over HTTPS.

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
# Install (and later update) the forced-command script atomically: a failed read never truncates the live copy.
git show FETCH_HEAD:scripts/deploy.sh > /usr/local/sbin/.tilegather-deploy.new \
  && bash -n /usr/local/sbin/.tilegather-deploy.new && chmod 755 /usr/local/sbin/.tilegather-deploy.new \
  && mv -f /usr/local/sbin/.tilegather-deploy.new /usr/local/sbin/tilegather-deploy \
  || { rm -f /usr/local/sbin/.tilegather-deploy.new; echo "deploy script NOT installed"; }
ssh-keygen -t ed25519 -N '' -C 'github-actions-tilegather-deploy' -f /root/.ssh/tilegather_deploy
echo "restrict,command=\"/usr/local/sbin/tilegather-deploy\" $(cat /root/.ssh/tilegather_deploy.pub)" >> /root/.ssh/authorized_keys
# DEPLOY_KNOWN_HOSTS, read from the server's own host key (not from a network scan):
echo "<server-ip> $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"          # SSH on port 22
echo "[<server-ip>]:<port> $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" # any other port
```

Then in GitHub: Settings > Environments > New environment `production`, set "Deployment branches and tags" to
"Selected branches" with `main` only, and add these environment secrets: `DEPLOY_SSH_KEY` (contents of
`/root/.ssh/tilegather_deploy`), `DEPLOY_HOST`, `DEPLOY_USER` (`root`), `DEPLOY_PORT` (if not 22),
`DEPLOY_KNOWN_HOSTS`. Delete the private key file from the server afterwards.

`restrict` turns off port forwarding, agent forwarding and terminals; `command=` makes the key run only the deploy,
which accepts nothing but `deploy [<sha>] [full]`. To revoke: delete that line from `/root/.ssh/authorized_keys`.
When `scripts/deploy.sh` changes, re-run the `git show` line by hand (the key keeps running the old copy until then).

### Manual update

`sudo /usr/local/sbin/tilegather-deploy`, or `sudo SSH_ORIGINAL_COMMAND='deploy full' /usr/local/sbin/tilegather-deploy`
for a full sync. Without the script: `cd /opt/tilegather && git pull && docker compose up -d` (theme and mu-plugins
are bind-mounted, so a pull is enough for PHP/CSS changes; opcache picks them up within 60 s).

## Rollback

A failed deploy prints the commit it started from (the last successful deploy, line 1 of `.deployed-commit`) and the
database dump taken before the first attempt of the change (`.rollback-dump` keeps it out of rotation until a
deploy succeeds; later retries dump a database that may already hold part of the change). There are two ways back.
Either way, then revert the commit on `main` so the next deploy does not bring it back.

**Code only.** `git reset --hard <previous commit>` in `/opt/tilegather`, `docker compose up -d`, and
`docker compose up -d --force-recreate --no-deps caddy wordpress` (single-file mounts keep the old file otherwise);
the failure output prints this command with the right commit. The pending steps stay, so the next deploy re-imports
the reverted content and puts back what the failed attempt changed. Reverting does not remove content, though: the
importer only creates and updates, so a guide, product or category that the failed deploy imported stays published
(unpublish it in WordPress admin). The one destructive step is variations: a variation removed from `products.json`
is deleted for good, and reverting recreates it with a new ID and default stock settings.

**Code, database and cache** (gets the previous state back exactly; it also undoes orders and edits made since the
dump was taken, so check first). Run as root; it holds the deploy lock so no deploy can run meanwhile, refuses to
start if one is running, and stops at the first failure:

```
cd /opt/tilegather && flock -n .deploy.lock bash -c 'set -euo pipefail
  base=$(sed -n 1p .deployed-commit); d=$(cat .rollback-dump); gzip -t "$d"
  git reset --hard "$base"
  docker compose up -d && docker compose up -d --force-recreate --no-deps caddy wordpress
  gunzip -c "$d" | docker compose exec -T db sh -c '\''MYSQL_PWD="$MARIADB_PASSWORD" exec mariadb -u"$MARIADB_USER" "$MARIADB_DATABASE"'\''
  docker compose --profile tools run --rm -T wpcli wp cache flush
  rm -f .deploy-pending .rollback-dump .deploy-attempt
  echo "rolled back to ${base:0:7} with $d"' || echo "ROLLBACK INCOMPLETE: see the error above"
```

It checks the archive before touching anything, catches a truncated archive (pipefail), flushes the Redis object
cache only after the restore succeeded, and clears the failed attempt's state (pending steps, rollback marker,
attempt id) only once code, containers, database and cache are all back; then the next deploy starts clean from
the last successful commit. If it prints `ROLLBACK INCOMPLETE`, the state files are kept: fix the cause and run it
again (or finish by hand) before deploying.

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
