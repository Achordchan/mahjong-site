<?php
/**
 * Import category content from /content/categories/*.json + *.html.
 * Run: docker compose --profile tools run --rm wpcli wp eval-file /scripts/import-content.php
 * JSON keys: slug, name, seo_title, meta_description, intro, parent (optional slug).
 * Also imports pages (/content/pages) and guide posts (/content/posts).
 */
$dir = '/content/categories';
foreach (glob("$dir/*.json") as $file) {
    $d = json_decode(file_get_contents($file), true);
    if (!$d || empty($d['slug'])) { WP_CLI::warning("skip $file"); continue; }
    $parent = 0;
    if (!empty($d['parent'])) { $p = get_term_by('slug', $d['parent'], 'product_cat'); $parent = $p ? $p->term_id : 0; }
    $term = get_term_by('slug', $d['slug'], 'product_cat');
    $args = ['name' => $d['name'], 'slug' => $d['slug'], 'description' => $d['intro'] ?? '', 'parent' => $parent];
    if ($term) { wp_update_term($term->term_id, 'product_cat', $args); $id = $term->term_id; }
    else { $r = wp_insert_term($d['name'], 'product_cat', $args); if (is_wp_error($r)) { WP_CLI::warning($r->get_error_message()); continue; } $id = $r['term_id']; }
    $html = "$dir/{$d['slug']}.html";
    if (is_file($html)) update_term_meta($id, 'tg_bottom_content', file_get_contents($html));
    // Yoast term SEO fields; re-save the term afterwards so Yoast rebuilds its indexable.
    if (class_exists('WPSEO_Taxonomy_Meta')) {
        WPSEO_Taxonomy_Meta::set_values($id, 'product_cat', [
            'wpseo_title' => $d['seo_title'] ?? '',
            'wpseo_desc'  => $d['meta_description'] ?? '',
        ]);
        wp_update_term($id, 'product_cat', ['description' => $d['intro'] ?? '']);
    }
    WP_CLI::success("{$d['slug']} (#$id)");
}
// Pages: /content/pages/<slug>.html replaces the content of the page with that slug.
foreach (glob('/content/pages/*.html') as $file) {
    $slug = basename($file, '.html');
    $page = get_page_by_path($slug);
    if (!$page) { WP_CLI::warning("no page /$slug/"); continue; }
    wp_update_post(['ID' => $page->ID, 'post_content' => file_get_contents($file)]);
    WP_CLI::success("page /$slug/");
}
// Posts: /content/posts/<slug>.json (title, excerpt, seo_title, meta_description, category, image, image_alt, date)
// plus <slug>.html (post body). Creates or updates the post with that slug and publishes it.
kses_remove_filters(); // posts carry inline SVG charts; content comes from this repo only.
foreach (glob('/content/posts/*.json') as $file) {
    $d = json_decode(file_get_contents($file), true);
    $slug = basename($file, '.json');
    $html = "/content/posts/$slug.html";
    if (!$d || !is_file($html)) { WP_CLI::warning("skip post $slug"); continue; }
    $existing = get_posts(['name' => $slug, 'post_type' => 'post', 'post_status' => 'any', 'numberposts' => 1]);
    $cat_id = 0;
    if (!empty($d['category'])) {
        $c = get_term_by('name', $d['category'], 'category');
        $cat_id = $c ? $c->term_id : (int) (wp_insert_term($d['category'], 'category')['term_id'] ?? 0);
    }
    $post = [
        'post_type' => 'post', 'post_name' => $slug, 'post_title' => $d['title'],
        'post_excerpt' => $d['excerpt'] ?? '', 'post_content' => file_get_contents($html),
        'post_status' => 'publish', 'post_author' => 1,
    ];
    if (!empty($d['date'])) { $post['post_date'] = $d['date'] . ' 09:00:00'; }
    if ($cat_id) { $post['post_category'] = [$cat_id]; }
    if ($existing) { $post['ID'] = $existing[0]->ID; $id = wp_update_post($post, true); }
    else { $id = wp_insert_post($post, true); }
    if (is_wp_error($id)) { WP_CLI::warning($id->get_error_message()); continue; }
    // Featured image: import once, keyed by file name.
    if (!empty($d['image']) && is_file("/content/posts/{$d['image']}")) {
        $att = get_posts(['post_type' => 'attachment', 'meta_key' => '_tg_source', 'meta_value' => $d['image'], 'numberposts' => 1]);
        if ($att) { $att_id = $att[0]->ID; }
        else {
            require_once ABSPATH . 'wp-admin/includes/image.php';
            require_once ABSPATH . 'wp-admin/includes/file.php';
            require_once ABSPATH . 'wp-admin/includes/media.php';
            $tmp = wp_tempnam($d['image']); copy("/content/posts/{$d['image']}", $tmp);
            $att_id = media_handle_sideload(['name' => $d['image'], 'tmp_name' => $tmp], $id);
            if (is_wp_error($att_id)) { WP_CLI::warning($att_id->get_error_message()); $att_id = 0; }
            else { update_post_meta($att_id, '_tg_source', $d['image']); }
        }
        if ($att_id) {
            update_post_meta($att_id, '_wp_attachment_image_alt', $d['image_alt'] ?? '');
            set_post_thumbnail($id, $att_id);
        }
    }
    update_post_meta($id, '_yoast_wpseo_title', $d['seo_title'] ?? '');
    update_post_meta($id, '_yoast_wpseo_metadesc', $d['meta_description'] ?? '');
    if (!empty($d['focus_keyword'])) update_post_meta($id, '_yoast_wpseo_focuskw', $d['focus_keyword']);
    WP_CLI::success("post /guides/$slug/ (#$id)");
}
delete_transient('tg_top_cat_slugs');
flush_rewrite_rules(false);
