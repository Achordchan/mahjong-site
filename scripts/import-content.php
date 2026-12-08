<?php
/**
 * Import category content from /content/categories/*.json + *.html.
 * Run: docker compose --profile tools run --rm wpcli wp eval-file /scripts/import-content.php
 * JSON keys: slug, name, seo_title, meta_description, intro, parent (optional slug).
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
delete_transient('tg_top_cat_slugs');
flush_rewrite_rules(false);
