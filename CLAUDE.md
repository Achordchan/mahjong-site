# Repo notes for Claude

- The production server also runs the owner's other production services (host nginx on 80/443, other docker containers).
  Only ever add files/containers for this site. Never edit other nginx sites, never `docker system prune`, never restart nginx (use `nginx -t && systemctl reload nginx`).
- The stack binds only 127.0.0.1:38090; host nginx terminates TLS and proxies to it.
- Never commit `.env`, database dumps, or credentials.
- Theme changes: keep CSS in `wp-content/themes/tilegather/assets/css/main.css`; check desktop (1366) and mobile (390) renders before pushing.
- Product images must come from real supplier photos (edits allowed, no invented product details). Scene images may be generated.
- Do not use competitor brand names (Oh My Mahjong, The Mahjong Line, etc.) and never reproduce National Mah Jongg League card hands.
- Avoid gambling language (PayPal restrictions).
