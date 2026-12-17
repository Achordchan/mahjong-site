# Tilegather (tilegather.com)

American mahjong accessories store: WordPress + WooCommerce, organic SEO only (no paid ads).
Markets: United States and Canada, free shipping with duties included, PayPal checkout.

## Layout

| Path | What |
|---|---|
| `docker-compose.yml` | Production stack: MariaDB, Redis, WordPress PHP-FPM, internal Caddy on `127.0.0.1:38090` |
| `docker-compose.local.yml` | Local dev override (site on http://localhost:8080) |
| `caddy/Caddyfile` | Internal web server (static files + PHP), no TLS |
| `deploy/nginx/tilegather.com.conf` | Host nginx site (TLS) that proxies to the stack |
| `php/` | PHP and PHP-FPM tuning |
| `wp-content/themes/tilegather/` | Custom theme (classic PHP theme, WooCommerce-ready) |
| `wp-content/mu-plugins/` | Site behaviour independent of the theme (short collection URLs, head cleanup) |
| `scripts/setup-wordpress.sh` | Idempotent WordPress + WooCommerce setup (wp-cli) |
| `scripts/backup.sh` | Database + uploads backup |
| `docs/deploy.md` | Server deployment and update steps |

## Local development

```sh
cp .env.example .env   # set SITE_URL=http://localhost:8080 and passwords
docker compose -f docker-compose.yml -f docker-compose.local.yml up -d
docker compose -f docker-compose.yml -f docker-compose.local.yml --profile tools run --rm -e TG_BOOTSTRAP=1 wpcli sh /scripts/setup-wordpress.sh
```

## URLs

- Top-level product categories: `/mahjong-mats/`, `/mahjong-bags/`, `/mahjong-racks/`, `/mahjong-accessories/`, `/mahjong-gifts/` (the long `/collections/...` form 301-redirects).
- Products: `/product/<slug>/`. Guides (blog): `/guides/<slug>/`, index at `/guides/`.
