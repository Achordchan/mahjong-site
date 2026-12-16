#!/bin/sh
# WordPress + WooCommerce setup for Tilegather. Idempotent: safe to re-run.
# First install (by hand, once): docker compose --profile tools run --rm -e TG_BOOTSTRAP=1 wpcli sh /scripts/setup-wordpress.sh
# Later runs (deploys):          docker compose --profile tools run --rm wpcli sh /scripts/setup-wordpress.sh
# Needs env from .env (passed by docker compose): SITE_URL SITE_TITLE SITE_TAGLINE WP_ADMIN_*.
# scripts/deploy.sh runs this only from a commit carrying the next line (older versions deleted files on a live site):
# tilegather-deploy-contract: 1
set -eu
cd /var/www/html
# Option update that does not abort when the value is unchanged.
opt() { wp option update "$@" >/dev/null 2>&1 || wp option get "$1" >/dev/null 2>&1 || echo "WARN: could not set $1"; }

# Files: on an existing site the only file change this script can make is installing a plugin that is missing (its
# directory; WordPress loads only plugins the database lists as active). It never deletes files and never adds the
# Redis object-cache drop-in (wp-content/object-cache.php, which WordPress loads whatever the database says), so a
# full rollback (database restored, files kept) leaves WordPress loading exactly the code it loaded before. The
# clean-up of WordPress's bundled extras and enabling the drop-in run only right after a fresh install; on an
# existing site whose drop-in is missing, enable it by hand: docker compose --profile tools run --rm wpcli wp redis enable
# Installing (and the fresh-site clean-up below) needs TG_BOOTSTRAP=1. Without it, WordPress must answer that it is
# installed: a failed check (say the database briefly unreachable during a deploy) stops here instead of being
# taken for a new site, so it can never trigger an install or the clean-up on production.
FRESH=no
if wp core is-installed 2>/dev/null; then
  :
elif [ "${TG_BOOTSTRAP:-}" != 1 ]; then
  echo "ERROR: WordPress is not installed or the database is unreachable; nothing was changed." >&2
  echo "For a first install run this with -e TG_BOOTSTRAP=1." >&2
  exit 1
else
  FRESH=yes
  wp core install --url="$SITE_URL" --title="$SITE_TITLE" \
    --admin_user="$WP_ADMIN_USER" --admin_email="$WP_ADMIN_EMAIL" \
    --admin_password="$WP_ADMIN_PASSWORD" --skip-email
fi

# --- Plugins (local dev can pre-download zips into /zips because of a sandboxed network) ---
for p in woocommerce woocommerce-paypal-payments wordpress-seo redis-cache; do
  if wp plugin is-installed "$p"; then
    wp plugin activate "$p" || true
  elif [ -f "/zips/$p.zip" ]; then
    wp plugin install "/zips/$p.zip" --activate
  else
    wp plugin install "$p" --activate || { sleep 5; wp plugin install "$p" --activate; }
  fi
done
wp theme activate tilegather
if [ "$FRESH" = yes ]; then
  wp plugin delete akismet hello 2>/dev/null || true
  for t in $(wp theme list --field=name --status=inactive); do wp theme delete "$t" || true; done
  wp redis enable 2>/dev/null || true
fi

# --- Core settings ---
opt blogdescription "$SITE_TAGLINE"
opt timezone_string "America/New_York"
opt date_format "F j, Y"
opt permalink_structure "/guides/%postname%/"
opt default_comment_status closed
opt default_ping_status closed
# Search visibility (blog_public) and the WooCommerce coming-soon page are launch decisions;
# this script never changes them, so it is safe to re-run on the live server.
opt uploads_use_yearmonth_folders 0
opt thumbnail_size_w 400; opt thumbnail_size_h 400
opt medium_size_w 800;   wp option update medium_size_h 800
opt large_size_w 1600;   wp option update large_size_h 1600

# --- WooCommerce: USD, sell to US + Canada, no tax (duties included), free shipping over $39 ---
opt woocommerce_store_address "Ships from our partner warehouse"
opt woocommerce_default_country "CN"
opt woocommerce_currency "USD"
opt woocommerce_price_num_decimals 2
opt woocommerce_allowed_countries "specific"
opt woocommerce_specific_allowed_countries '["US","CA"]' --format=json
opt woocommerce_ship_to_countries ""
opt woocommerce_calc_taxes "no"
opt woocommerce_weight_unit "lbs"
opt woocommerce_dimension_unit "in"
opt woocommerce_enable_guest_checkout "yes"
opt woocommerce_enable_checkout_login_reminder "yes"
opt woocommerce_enable_signup_and_login_from_checkout "yes"
opt woocommerce_enable_reviews "yes"
opt woocommerce_review_rating_verification_required "yes"
opt woocommerce_enable_review_rating "yes"
opt woocommerce_manage_stock "no"
opt woocommerce_cart_redirect_after_add "no"
opt woocommerce_enable_ajax_add_to_cart "yes"
opt woocommerce_allow_tracking "no"
opt woocommerce_show_marketplace_suggestions "no"
opt woocommerce_analytics_enabled "yes"
opt woocommerce_permalinks '{"product_base":"/product","category_base":"collections","tag_base":"product-tag","attribute_base":"","use_verbose_page_rules":false}' --format=json
opt woocommerce_onboarding_profile '{"skipped":true}' --format=json
opt woocommerce_task_list_hidden "yes"
opt woocommerce_email_from_name "$SITE_TITLE"

# Shipping zone: US + Canada, free shipping (duties included)
if ! wp wc shipping_zone list --user=1 --field=name 2>/dev/null | grep -q "US & Canada"; then
  ZID=$(wp wc shipping_zone create --name="US & Canada" --order=1 --user=1 --porcelain)
  wp db query "INSERT INTO $(wp db prefix)woocommerce_shipping_zone_locations (zone_id, location_code, location_type) VALUES ($ZID,'US','country'),($ZID,'CA','country');"
  MID=$(wp wc shipping_zone_method create "$ZID" --method_id=free_shipping --user=1 --porcelain)
  wp wc shipping_zone_method update "$ZID" "$MID" --user=1 --settings='{"title":"Free shipping, duties included"}'
fi

# Shipping rates (2026-12-14): free on orders of $39 or more, flat $5.99 below that; duties always included.
# Settings are written with PHP: `wp wc shipping_zone_method update <zone> <instance>` updates the wrong
# instance in this WooCommerce version, which left the flat rate at $0 and renamed the free method.
wp eval '
$zone = null;
foreach (WC_Shipping_Zones::get_zones() as $z) { if ($z["zone_name"] === "US & Canada") { $zone = new WC_Shipping_Zone($z["id"]); break; } }
if (!$zone) return;
$free = $flat = null;
foreach ($zone->get_shipping_methods() as $m) {
  if ($m->id === "free_shipping" && !$free) $free = $m->instance_id;
  if ($m->id === "flat_rate" && !$flat) $flat = $m->instance_id;
}
if (!$free) $free = $zone->add_shipping_method("free_shipping");
if (!$flat) $flat = $zone->add_shipping_method("flat_rate");
update_option("woocommerce_free_shipping_{$free}_settings", ["title" => "Free shipping, duties included", "requires" => "min_amount", "min_amount" => "39", "ignore_discounts" => "no"]);
update_option("woocommerce_flat_rate_{$flat}_settings", ["title" => "Standard shipping, duties included", "tax_status" => "none", "cost" => "5.99"]);
global $wpdb;
$t = $wpdb->prefix . "woocommerce_shipping_zone_methods";
$wpdb->update($t, ["method_order" => 1, "is_enabled" => 1], ["instance_id" => $free]);
$wpdb->update($t, ["method_order" => 2, "is_enabled" => 1], ["instance_id" => $flat]);
WC_Cache_Helper::get_transient_version("shipping", true);
echo "shipping: free #$free (min 39), flat #$flat (5.99)\n";
'

# --- Pages ---
# Remove WordPress/WooCommerce sample content first (sample post, sample page, draft privacy page, refund draft).
for id in $(wp post list --post_type=post,page --post_status=any --name=hello-world --field=ID) \
          $(wp post list --post_type=page --post_status=any --name=sample-page --field=ID) \
          $(wp post list --post_type=page --post_status=draft --name=privacy-policy --field=ID) \
          $(wp post list --post_type=page --post_status=draft --name=refund_returns --field=ID); do
  wp post delete "$id" --force >/dev/null
done
mkpage() { # slug title [content]
  id=$(wp post list --post_type=page --post_status=publish --name="$1" --field=ID --format=ids)
  if [ -z "$id" ]; then id=$(wp post create --post_type=page --post_status=publish --post_name="$1" --post_title="$2" --post_content="${3:-}" --porcelain); fi
  echo "$id"
}
HOME_ID=$(mkpage home "Home")
GUIDES_ID=$(mkpage guides "Mahjong Guides")
opt show_on_front page
opt page_on_front "$HOME_ID"
opt page_for_posts "$GUIDES_ID"
mkpage about "About Tilegather" >/dev/null
mkpage contact "Contact" >/dev/null
mkpage shipping-returns "Shipping & Returns" >/dev/null
PRIV_ID=$(mkpage privacy-policy "Privacy Policy")
opt wp_page_for_privacy_policy "$PRIV_ID"
TERMS_ID=$(mkpage terms "Terms of Service")
opt woocommerce_terms_page_id "$TERMS_ID"
wp wc tool run install_pages --user=1 >/dev/null 2>&1 || true
for id in $(wp post list --post_type=page --post_status=draft --name=refund_returns --field=ID); do wp post delete "$id" --force >/dev/null; done

# --- Yoast basics ---
# Organization (name + logo) is what Yoast needs to output Organization schema and a publisher.
wp option patch update wpseo_titles company_or_person company 2>/dev/null || true
wp option patch update wpseo_titles company_name "$SITE_TITLE" 2>/dev/null || true
LOGO_ID=$(wp post list --post_type=attachment --meta_key=_tg_source --meta_value=logo-512.png --field=ID | head -n1)
if [ -z "$LOGO_ID" ]; then
  LOGO_ID=$(wp media import wp-content/themes/tilegather/assets/img/logo-512.png --title="Tilegather logo" --porcelain)
  wp post meta update "$LOGO_ID" _tg_source logo-512.png >/dev/null
fi
LOGO_URL=$(wp eval "echo wp_get_attachment_url($LOGO_ID);")
wp option patch update wpseo_titles company_logo "$LOGO_URL" 2>/dev/null || wp option patch insert wpseo_titles company_logo "$LOGO_URL"
wp option patch update wpseo_titles company_logo_id "$LOGO_ID" 2>/dev/null || wp option patch insert wpseo_titles company_logo_id "$LOGO_ID"
opt site_icon "$LOGO_ID"
# Default social share image for pages without their own (home, shop, categories, policies).
OG_ID=$(wp post list --post_type=attachment --meta_key=_tg_source --meta_value=og-default.jpg --field=ID | head -n1)
if [ -z "$OG_ID" ]; then
  OG_ID=$(wp media import wp-content/themes/tilegather/assets/img/og-default.jpg --title="Mahjong tiles on a green mat (illustration)" --alt="Illustration: American mahjong tiles and racks set up on a green table mat" --porcelain)
  wp post meta update "$OG_ID" _tg_source og-default.jpg >/dev/null
fi
OG_URL=$(wp eval "echo wp_get_attachment_url($OG_ID);")
wp option patch update wpseo_social og_default_image "$OG_URL" 2>/dev/null || wp option patch insert wpseo_social og_default_image "$OG_URL"
wp option patch update wpseo_social og_default_image_id "$OG_ID" 2>/dev/null || wp option patch insert wpseo_social og_default_image_id "$OG_ID"
wp option patch update wpseo_titles separator sc-pipe 2>/dev/null || true
# One-author site: no author archive (it would duplicate /guides/ and expose the login name),
# and the single "Guides" category archive would duplicate /guides/ too.
for k in disable-author noindex-author-wpseo noindex-tax-category; do
  wp option patch update wpseo_titles "$k" true --format=json 2>/dev/null || wp option patch insert wpseo_titles "$k" true --format=json 2>/dev/null || true
done

# Byline on guides: the publisher name, not the login name.
wp user update "$WP_ADMIN_USER" --display_name="Tilegather" --nickname="Tilegather" --user_nicename="tilegather" --quiet || true
# JPEG/PNG uploads are stored as WebP (theme image_editor_output_format), but WordPress keeps the
# original mime type on the attachment, so og:image:type and schema said image/jpeg. Match it to the file.
wp eval 'foreach (get_posts(["post_type"=>"attachment","post_status"=>"inherit","numberposts"=>-1,"fields"=>"ids"]) as $id) { $f = get_attached_file($id); if ($f && str_ends_with(strtolower($f), ".webp") && get_post_mime_type($id) !== "image/webp") { wp_update_post(["ID"=>$id,"post_mime_type"=>"image/webp"]); } }'
wp rewrite flush
# Rebuild Yoast's indexables so URLs stored before the front page was set (e.g. /home/) are refreshed.
wp yoast index --reindex --skip-confirmation >/dev/null 2>&1 || true
echo "setup done"
