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
database backup to `backups/db-predeploy-*.sql.gz` (only the newest 10 are kept), `git merge --ff-only` to origin/main, `docker compose up -d`,
`setup-wordpress.sh`, `import-content.php`, then a home-page check. The workflow then checks `/`, `/shop/` and
`/guides/` over HTTPS. It can also be run by hand: Actions > Deploy > Run workflow.

Merging to `main` is therefore the go-live step: merge only what should be on the live site.

### One-time setup (on the server, as root)

```
install -m 755 /opt/tilegather/scripts/deploy.sh /usr/local/sbin/tilegather-deploy
ssh-keygen -t ed25519 -N '' -C 'github-actions-tilegather-deploy' -f /root/.ssh/tilegather_deploy
echo "restrict,command=\"/usr/local/sbin/tilegather-deploy\" $(cat /root/.ssh/tilegather_deploy.pub)" >> /root/.ssh/authorized_keys
ssh-keyscan -p <port> <server-ip>     # output = DEPLOY_KNOWN_HOSTS (or copy /etc/ssh/ssh_host_*_key.pub lines as "<ip> <key>")
```

Then add the repository secrets listed at the top of the workflow (`DEPLOY_SSH_KEY` = contents of
`/root/.ssh/tilegather_deploy`), and delete the private key file from the server.
`restrict` turns off port forwarding, agent forwarding and terminals; `command=` makes the key run only the deploy.
To revoke: delete that line from `/root/.ssh/authorized_keys`.
When `scripts/deploy.sh` changes, re-run the `install` line by hand (the key keeps running the old copy until then).

### Manual update

`sudo /usr/local/sbin/tilegather-deploy` (or `cd /opt/tilegather && git pull && docker compose up -d`;
theme and mu-plugins are bind-mounted, so a pull is enough for PHP/CSS changes; opcache picks them up within 60 s).

## Rollback

`docker compose down` (volumes stay), remove `/etc/nginx/sites-enabled/tilegather.com`, `nginx -t && systemctl reload nginx`.
