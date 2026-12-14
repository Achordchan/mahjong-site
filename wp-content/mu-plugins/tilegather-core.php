<?php
/**
 * Plugin Name: Tilegather Core
 * Description: Site-specific behaviour that must not depend on the theme: short collection URLs, head cleanup.
 */

defined('ABSPATH') || exit;

/**
 * Short collection URLs: top-level product categories live at /{slug}/ (e.g. /mahjong-mats/)
 * instead of /collections/{slug}/. Child categories keep the default base.
 */
function tg_top_level_cat_slugs(): array {
    $slugs = get_transient('tg_top_cat_slugs');
    if ($slugs === false) {
        $terms = get_terms(['taxonomy' => 'product_cat', 'parent' => 0, 'hide_empty' => false, 'fields' => 'id=>slug']);
        $slugs = is_wp_error($terms) ? [] : array_values(array_diff($terms, ['uncategorized']));
        set_transient('tg_top_cat_slugs', $slugs, DAY_IN_SECONDS);
    }
    return $slugs;
}

add_action('init', function () {
    $slugs = tg_top_level_cat_slugs();
    if (!$slugs) return;
    $re = implode('|', array_map('preg_quote', $slugs));
    add_rewrite_rule("^($re)/page/([0-9]+)/?$", 'index.php?product_cat=$matches[1]&paged=$matches[2]', 'top');
    add_rewrite_rule("^($re)/?$", 'index.php?product_cat=$matches[1]', 'top');
}, 20);

add_filter('term_link', function ($url, $term, $taxonomy) {
    if ($taxonomy === 'product_cat' && (int) $term->parent === 0 && $term->slug !== 'uncategorized') {
        return home_url(user_trailingslashit($term->slug));
    }
    return $url;
}, 10, 3);

// Redirect the long form to the short form so only one URL gets indexed.
add_action('template_redirect', function () {
    if (!is_product_category()) return;
    $term = get_queried_object();
    if (!$term || (int) $term->parent !== 0) return;
    $path = trim(parse_url($_SERVER['REQUEST_URI'] ?? '', PHP_URL_PATH), '/');
    $base = trim(get_option('woocommerce_permalinks')['category_base'] ?? 'collections', '/');
    if (str_starts_with($path, $base . '/')) {
        wp_safe_redirect(get_term_link($term), 301);
        exit;
    }
});

// Rebuild rules when top-level categories change.
foreach (['created_product_cat', 'edited_product_cat', 'delete_product_cat'] as $hook) {
    add_action($hook, function () {
        delete_transient('tg_top_cat_slugs');
        update_option('tg_flush_rules', 1);
    });
}
add_action('init', function () {
    if (get_option('tg_flush_rules')) {
        delete_option('tg_flush_rules');
        flush_rewrite_rules(false);
    }
}, 99);

// Head cleanup.
remove_action('wp_head', 'wp_generator');
remove_action('wp_head', 'wlwmanifest_link');
remove_action('wp_head', 'rsd_link');
remove_action('wp_head', 'wp_shortlink_wp_head');
// Do not advertise the REST API root in <head> or the Link header (crawlers were picking up /wp-json/).
remove_action('wp_head', 'rest_output_link_wp_head', 10);
remove_action('template_redirect', 'rest_output_link_header', 11);
remove_action('template_redirect', 'wp_shortlink_header', 11);
remove_action('wp_head', 'print_emoji_detection_script', 7);
remove_action('wp_print_styles', 'print_emoji_styles');
add_filter('xmlrpc_enabled', '__return_false');

// Product category archives have no feeds (their short URLs would 404 on /feed/), so do not advertise them.
add_action('wp', function () {
    if (function_exists('is_product_category') && is_product_category()) {
        remove_action('wp_head', 'feed_links_extra', 3);
    }
});

// Product review feeds (/product/<slug>/feed/) are thin noindex pages; stop advertising them.
add_action('wp', function () {
    if (is_singular('product')) {
        remove_action('wp_head', 'feed_links_extra', 3);
    }
});

// Keep crawlers out of AJAX endpoints, the REST API, per-item feeds and internal search results.
// Root /feed/ stays crawlable; "/*/feed/" needs a path segment before /feed/.
add_filter('robots_txt', function ($output, $public) {
    if (!$public) return $output;
    $rules = implode("\n", [
        'Disallow: /?wc-ajax=',
        'Disallow: /*?wc-ajax=',
        'Disallow: /wp-json/',
        'Disallow: /*/feed/',
        'Disallow: /?s=',
        'Disallow: /?s&',
        'Disallow: /search/',
        'Disallow: /wp-admin/admin-ajax.php?action=rest-nonce',
    ]);
    $anchor = "Allow: /wp-admin/admin-ajax.php";
    if (strpos($output, $anchor) !== false) {
        return str_replace($anchor, $rules . "\n" . $anchor, $output);
    }
    return "User-agent: *\n" . $rules . "\n\n" . $output;
}, 20, 2);

// Do not list user accounts to anonymous visitors through the REST API (it exposes login slugs).
add_filter('rest_endpoints', function ($endpoints) {
    if (is_user_logged_in()) return $endpoints;
    unset($endpoints['/wp/v2/users'], $endpoints['/wp/v2/users/(?P<id>[\\d]+)']);
    return $endpoints;
});

// Cart, checkout and account pages are noindex; keep them out of the XML sitemap too.
add_filter('wpseo_exclude_from_sitemap_by_post_ids', function ($ids) {
    if (!function_exists('wc_get_page_id')) return $ids;
    foreach (['cart', 'checkout', 'myaccount'] as $p) {
        $id = wc_get_page_id($p);
        if ($id > 0) $ids[] = $id;
    }
    return $ids;
});
