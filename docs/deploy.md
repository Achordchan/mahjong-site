# Deploying to the server

Server: the owner's GreenCloud VPS (Ubuntu 22.04, SSH alias on the owner's Mac). It already runs other production
sites behind the host nginx. Rules: add only, never modify existing sites or containers.

## First install

0. The server has no GitHub access. Code is cloned on the owner's Mac and synced with
   `rsync -az --delete --exclude .git --exclude .env --exclude backups ./ chordv-origin:/opt/tilegather/`.
   The server's nginx is 1.18: use `listen 443 ssl http2;` (not the newer `http2 on;`).
1. Put the code in `/opt/tilegather` and create `.env` (chmod 600) from `.env.example` with random passwords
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

## Updates

Sync from the Mac (step 0), then on the server `cd /opt/tilegather && docker compose up -d` (theme and mu-plugins are bind-mounted, so a pull is enough
for PHP/CSS changes; PHP opcache picks them up within 60 s).

## Rollback

`docker compose down` (volumes stay), remove `/etc/nginx/sites-enabled/tilegather.com`, `nginx -t && systemctl reload nginx`.
