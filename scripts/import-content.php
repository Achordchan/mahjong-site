<?php
/**
 * Import category content from /content/categories/*.json + *.html.
 * Run: docker compose --profile tools run --rm wpcli wp eval-file /scripts/import-content.php
 * JSON keys: slug, name, seo_title, meta_description, intro, parent (optional slug).
 * Also imports pages (/content/pages) and guide posts (/content/posts).
 * Sections: pass any of categories pages posts products as arguments to import only those
 * (scripts/deploy.sh passes the sections whose content changed); no arguments imports everything.
 * The repository is the source of truth for what it imports: a section's import overwrites admin edits to the
 * same items (product names, prices, publish status, variations). Existing stock status is kept.
 */
$tg_sections = !empty($args) ? $args : ['categories', 'pages', 'posts', 'products'];
foreach ($tg_sections as $s) {
    if (!in_array($s, ['categories', 'pages', 'posts', 'products'], true)) WP_CLI::error("unknown section $s");
}
$tg_do = function ($s) use ($tg_sections) { return in_array($s, $tg_sections, true); };
// Every item that cannot be imported is reported and counted; the run then exits non-zero (see the end of the file)
// so a deploy does not pass with content silently left out.
$GLOBALS['tg_failures'] = 0;
function tg_warn($msg) { $GLOBALS['tg_failures']++; WP_CLI::warning($msg); }
// Returns '' when a products.json record has everything the import below reads, else what is wrong.
function tg_product_problem($d, $dir) {
    $is_str = function ($v) { return is_string($v) && trim($v) !== ''; };
    // Plain decimal notation only ("49", "49.5", 49): WooCommerce stores prices as decimal strings, and forms such as
    // "1e2" or INF would be mangled by its sanitising.
    $is_num = function ($v) {
        if (is_int($v)) return $v >= 0;
        if (is_float($v)) return is_finite($v) && $v >= 0;
        return is_string($v) && preg_match('/^\d+(\.\d+)?$/D', $v) === 1;
    };
    $is_price = function ($v) use ($is_num) { return $is_num($v) && (float) $v > 0; };
    if (!is_array($d)) return 'not an object';
    foreach (['sku', 'name', 'slug', 'short_description', 'description_file', 'category', 'image', 'seo_title', 'meta_description'] as $k) {
        if (!$is_str($d[$k] ?? null)) return "missing $k";
    }
    // SKUs are ASCII letters, digits, '.', '_' and '-', so the case-insensitive comparison below matches how the
    // database (utf8mb4_unicode_ci) compares them; accented variants could otherwise collide unseen.
    $sku_ok = function ($v) { return is_string($v) && preg_match('/^[A-Za-z0-9._-]+$/D', $v) === 1; };
    if (!$sku_ok($d['sku'])) return "SKU {$d['sku']} must use only A-Z, a-z, 0-9, '.', '_' and '-'";
    if (!is_file("$dir/{$d['description_file']}")) return "description file {$d['description_file']} not found";
    if (!$is_num($d['weight'] ?? null)) return 'missing or invalid weight';
    $dims = $d['dimensions'] ?? null;
    if (!is_array($dims) || !array_is_list($dims) || count($dims) !== 3 || count(array_filter($dims, $is_num)) !== 3) {
        return 'dimensions must be a list of three numbers [length, width, height]';
    }
    if (!is_array($d['gallery'] ?? null) || !array_is_list($d['gallery']) || count(array_filter($d['gallery'], $is_str)) !== count($d['gallery'])) return 'gallery must be a list of file names';
    if (isset($d['upsells']) && (!is_array($d['upsells']) || !array_is_list($d['upsells']) || count(array_filter($d['upsells'], $is_str)) !== count($d['upsells']))) return 'upsells must be a list of SKUs';
    // No variations (absent, null or []) means a simple product; anything else must be a non-empty list, because
    // the saving code reads variations[0] for the default option.
    if (($d['variations'] ?? null) === null || $d['variations'] === []) {
        return $is_price($d['price'] ?? null) ? '' : 'missing or invalid price';
    }
    if (!is_array($d['variations']) || !array_is_list($d['variations'])) return 'variations must be a list';
    $names = $d['attributes'] ?? (isset($d['attribute']) ? [$d['attribute']] : null);
    if (!is_array($names) || !$names) return 'missing attribute(s)';
    foreach ($d['variations'] as $j => $v) {
        if (!is_array($v) || !$is_str($v['sku'] ?? null)) return "variation $j: missing sku";
        if (!$sku_ok($v['sku'])) return "variation SKU {$v['sku']} must use only A-Z, a-z, 0-9, '.', '_' and '-'";
        if (isset($v['weight']) && !$is_num($v['weight'])) return "variation {$v['sku']}: invalid weight";
        if (isset($v['image']) && !$is_str($v['image'])) return "variation {$v['sku']}: invalid image";
        if (!$is_price($v['price'] ?? ($d['price'] ?? null))) return "variation {$v['sku']}: missing or invalid price";
        foreach ($names as $n) {
            $val = isset($d['attributes']) ? ($v['attrs'][$n] ?? null) : ($v['option'] ?? null);
            if (!$is_str($val)) return "variation {$v['sku']}: missing value for $n";
        }
    }
    return '';
}
// Records this import creates are listed in the tg_import_created option until scripts/deploy.sh reports a
// successful deploy (wp option delete tg_import_created). If a deploy fails and a later commit removes their source
// (for example a revert), the next import moves them to the trash instead of leaving them published.
function tg_note_created($kind, $key, $id) {
    $list = get_option('tg_import_created', []);
    $list[] = ['kind' => $kind, 'key' => $key, 'id' => (int) $id];
    update_option('tg_import_created', $list, false);
}
// Call it only with the complete set of source keys for $kind (every source file read and valid): a key missing
// because its source failed validation would otherwise remove a record whose source still exists.
// Idempotent: a record already gone (or already in the trash) counts as removed, and the list is saved after each
// removal, so an interrupted run never leaves an entry that fails on every retry.
function tg_reconcile_created($kind, $current_keys) {
    $list = get_option('tg_import_created', []);
    if (!is_array($list) || !$list) return;
    foreach ($list as $i => $e) {
        if (($e['kind'] ?? '') !== $kind || in_array($e['key'] ?? null, $current_keys, true)) continue;
        if ($kind === 'category') {
            $gone = !term_exists((int) $e['id'], 'product_cat');
            $r = $gone ? true : wp_delete_term((int) $e['id'], 'product_cat');
        } else {
            $post = get_post((int) $e['id']);
            $gone = !$post || $post->post_status === 'trash';
            $r = $gone ? true : wp_trash_post((int) $e['id']);
        }
        if (!$r || is_wp_error($r)) { tg_warn("could not remove $kind {$e['key']} (#{$e['id']}) created by a failed deploy"); continue; }
        if (!$gone) WP_CLI::log("removed $kind {$e['key']} (#{$e['id']}): created by a failed deploy, no longer in the repository");
        unset($list[$i]);
        if (!update_option('tg_import_created', array_values($list), false) && get_option('tg_import_created') != array_values($list)) {
            tg_warn('could not update tg_import_created'); return;
        }
    }
}
// Optional JSON file: missing -> [], present but not a JSON object/array -> counted failure and [].
function tg_json($file) {
    if (!is_file($file)) return [];
    $d = json_decode(file_get_contents($file), true);
    if (!is_array($d)) { tg_warn("invalid JSON in $file"); return []; }
    return $d;
}
$dir = '/content/categories';
// Parents first: a category whose parent does not exist yet waits for a later pass, so file order does not matter.
$cats = []; $cats_invalid = 0;
foreach ($tg_do('categories') ? glob("$dir/*.json") : [] as $file) {
    $d = json_decode(file_get_contents($file), true);
    if (!is_array($d) || !is_string($d['slug'] ?? null) || $d['slug'] === '' || !is_string($d['name'] ?? null) || trim($d['name']) === '') {
        tg_warn("skip $file: invalid JSON, no slug or no name"); $cats_invalid++; continue;
    }
    $cats[] = $d;
}
// Removing a category also drops its product links, so do it only when every category source is valid.
if ($tg_do('categories') && !$cats_invalid) tg_reconcile_created('category', array_column($cats, 'slug'));
$ordered = [];
while ($cats) {
    $known = array_column($ordered, 'slug');
    $ready = array_filter($cats, function ($d) use ($known) {
        return empty($d['parent']) || in_array($d['parent'], $known, true) || get_term_by('slug', $d['parent'], 'product_cat');
    });
    if (!$ready) {
        foreach ($cats as $d) tg_warn("category {$d['slug']}: parent {$d['parent']} not found");
        break;
    }
    foreach ($ready as $k => $d) { $ordered[] = $d; unset($cats[$k]); }
}
foreach ($ordered as $d) {
    $parent = 0;
    if (!empty($d['parent'])) {
        $p = get_term_by('slug', $d['parent'], 'product_cat');
        if (!$p) { tg_warn("category {$d['slug']}: parent {$d['parent']} was not created"); continue; }
        $parent = $p->term_id;
    }
    $term = get_term_by('slug', $d['slug'], 'product_cat');
    $args = ['name' => $d['name'], 'slug' => $d['slug'], 'description' => $d['intro'] ?? '', 'parent' => $parent];
    if ($term) {
        $r = wp_update_term($term->term_id, 'product_cat', $args);
        if (is_wp_error($r)) { tg_warn("category {$d['slug']}: " . $r->get_error_message()); continue; }
        $id = $term->term_id;
    }
    else {
        $r = wp_insert_term($d['name'], 'product_cat', $args);
        if (is_wp_error($r)) { tg_warn($r->get_error_message()); continue; }
        $id = $r['term_id'];
        tg_note_created('category', $d['slug'], $id);
    }
    $html = "$dir/{$d['slug']}.html";
    if (is_file($html)) update_term_meta($id, 'tg_bottom_content', file_get_contents($html));
    // Yoast term SEO fields; re-save the term afterwards so Yoast rebuilds its indexable.
    if (class_exists('WPSEO_Taxonomy_Meta')) {
        WPSEO_Taxonomy_Meta::set_values($id, 'product_cat', [
            'wpseo_title' => $d['seo_title'] ?? '',
            'wpseo_desc'  => $d['meta_description'] ?? '',
        ]);
        $r = wp_update_term($id, 'product_cat', ['description' => $d['intro'] ?? '']);
        if (is_wp_error($r)) { tg_warn("category {$d['slug']} SEO re-save: " . $r->get_error_message()); continue; }
    }
    WP_CLI::success("{$d['slug']} (#$id)");
}
// Pages: /content/pages/<slug>.html replaces the content of the page with that slug.
foreach ($tg_do('pages') ? glob('/content/pages/*.html') : [] as $file) {
    $slug = basename($file, '.html');
    $page = get_page_by_path($slug);
    if (!$page) { tg_warn("no page /$slug/"); continue; }
    $r = wp_update_post(['ID' => $page->ID, 'post_content' => file_get_contents($file)], true);
    if (is_wp_error($r)) { tg_warn("page /$slug/: " . $r->get_error_message()); continue; }
    WP_CLI::success("page /$slug/");
}
// Page SEO: /content/pages/meta.json maps a page slug (also home, guides, shop) to its Yoast title and description.
$page_meta = $tg_do('pages') ? tg_json('/content/pages/meta.json') : [];
foreach ($page_meta as $slug => $m) {
    $page = get_page_by_path($slug);
    if (!$page) { tg_warn("no page /$slug/ for meta"); continue; }
    if (!is_array($m) || !is_string($m['seo_title'] ?? null) || trim($m['seo_title']) === ''
        || !is_string($m['meta_description'] ?? null) || trim($m['meta_description']) === '') {
        tg_warn("page /$slug/ meta not updated: needs non-empty seo_title and meta_description strings"); continue;
    }
    update_post_meta($page->ID, '_yoast_wpseo_title', $m['seo_title']);
    update_post_meta($page->ID, '_yoast_wpseo_metadesc', $m['meta_description']);
    $r = wp_update_post(['ID' => $page->ID], true); // re-save so Yoast refreshes its indexable
    if (is_wp_error($r)) tg_warn("page /$slug/ meta re-save: " . $r->get_error_message());
}
// Posts: /content/posts/<slug>.json (title, excerpt, seo_title, meta_description, category, image, image_alt, date)
// plus <slug>.html (post body). Creates or updates the post with that slug and publishes it.
kses_remove_filters(); // posts carry inline SVG charts; content comes from this repo only.
if ($tg_do('posts')) tg_reconcile_created('post', array_map(function ($f) { return basename($f, '.json'); }, glob('/content/posts/*.json')));
foreach ($tg_do('posts') ? glob('/content/posts/*.json') : [] as $file) {
    $d = json_decode(file_get_contents($file), true);
    $slug = basename($file, '.json');
    $html = "/content/posts/$slug.html";
    if (is_array($d) && (!is_string($d['title'] ?? null) || trim($d['title']) === '')) { tg_warn("skip post $slug: missing title"); continue; }
    if (is_array($d) && !empty($d['image']) && (!is_string($d['image']) || !is_file("/content/posts/{$d['image']}"))) {
        tg_warn("skip post $slug: image file content/posts/" . (is_string($d['image']) ? $d['image'] : '?') . " not found"); continue;
    }
    if (!is_array($d) || !is_file($html)) { tg_warn("skip post $slug: invalid JSON or missing $slug.html"); continue; }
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
    else { $id = wp_insert_post($post, true); if (!is_wp_error($id)) tg_note_created('post', $slug, $id); }
    if (is_wp_error($id)) { tg_warn($id->get_error_message()); continue; }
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
            if (is_wp_error($att_id)) { tg_warn($att_id->get_error_message()); $att_id = 0; }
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
// Products: /content/products/products.json (+ description HTML files). Matched by parent SKU, so re-running updates in place.
// Images are looked up in the media library by file name; files in /content/products/img/ are uploaded if missing.
function tg_attachment_by_file($file) {
    global $wpdb;
    // 1. Uploaded by this script before: keyed by source file name, survives renames and format changes.
    $id = (int) $wpdb->get_var($wpdb->prepare(
        "SELECT post_id FROM {$wpdb->postmeta} WHERE meta_key = '_tg_source' AND meta_value = %s ORDER BY post_id ASC LIMIT 1", $file
    ));
    if (!$id) {
        // 2. By file name. Regenerating with the WebP output format can turn foo.jpg into foo.webp
        //    (the original is kept as original_image), so match the same base name with any image extension.
        //    Oldest match first, so the original upload wins over any later duplicate.
        $base = preg_replace('/\.(jpe?g|png|webp)$/i', '', $file);
        $names = array_unique([$file, "$base.jpg", "$base.jpeg", "$base.png", "$base.webp"]);
        $where = []; $args = [];
        foreach ($names as $n) {
            $where[] = 'meta_value = %s OR meta_value LIKE %s';
            $args[] = $n; $args[] = '%/' . $wpdb->esc_like($n);
        }
        $id = (int) $wpdb->get_var($wpdb->prepare(
            "SELECT post_id FROM {$wpdb->postmeta} WHERE meta_key = '_wp_attached_file' AND (" . implode(' OR ', $where) . ") ORDER BY post_id ASC LIMIT 1",
            ...$args
        ));
        if ($id) update_post_meta($id, '_tg_source', $file);
    }
    if ($id || !is_file("/content/products/img/$file")) return $id;
    require_once ABSPATH . 'wp-admin/includes/image.php';
    require_once ABSPATH . 'wp-admin/includes/file.php';
    require_once ABSPATH . 'wp-admin/includes/media.php';
    $tmp = wp_tempnam($file); copy("/content/products/img/$file", $tmp);
    $id = media_handle_sideload(['name' => $file, 'tmp_name' => $tmp], 0);
    if (is_wp_error($id)) return 0;
    update_post_meta($id, '_tg_source', $file);
    return (int) $id;
}
$pfile = '/content/products/products.json';
$products = [];
if ($tg_do('products')) {
    if (!function_exists('wc_get_product')) WP_CLI::error('products section requested but WooCommerce is not active');
    if (!is_file($pfile)) WP_CLI::error("products section requested but $pfile is missing");
    $failures_before = $GLOBALS['tg_failures'];
    $products = tg_json($pfile);
    // Decoded again without converting objects, because {} and [] both become an empty PHP array: the catalog
    // must be a JSON array, and so must any non-null "variations".
    $raw = json_decode(file_get_contents($pfile));
    if ($GLOBALS['tg_failures'] === $failures_before && !is_array($raw)) { tg_warn("$pfile must be a JSON list of products"); $products = []; }
    $catalog_read = $GLOBALS['tg_failures'] === $failures_before; // false: invalid JSON or not a list
    // Validate the whole catalog first; one bad record stops the products section before anything is saved.
    $bad = 0; $seen = [];
    foreach ($products as $i => $d) {
        $problem = tg_product_problem($d, '/content/products');
        $rv = is_object($raw[$i] ?? null) ? ($raw[$i]->variations ?? null) : null;
        if ($problem === '' && $rv !== null && !is_array($rv)) $problem = 'variations must be a list';
        // SKUs are how records find their WooCommerce products, so each must be unique across products and
        // variations; the category must already exist (the categories section runs before this one).
        if ($problem === '') {
            // Compared case-insensitively, like the database's utf8mb4_unicode_ci lookup.
            foreach (array_merge([$d['sku']], array_column($d['variations'] ?? [], 'sku')) as $sku) {
                $key = strtolower($sku);
                if (isset($seen[$key])) { $problem = "duplicate SKU $sku (also in {$seen[$key]})"; break; }
                $seen[$key] = $d['sku'];
            }
        }
        if ($problem === '' && !get_term_by('slug', $d['category'], 'product_cat')) $problem = "category {$d['category']} does not exist";
        if ($problem !== '') { tg_warn("$pfile item $i" . (is_array($d) && isset($d['sku']) ? " ({$d['sku']})" : '') . ": $problem"); $bad++; }
    }
    if ($bad) $products = [];
    // A valid catalog, even an empty one, is the complete set of products: reconcile against it.
    if ($catalog_read && !$bad) tg_reconcile_created('product', array_column($products, 'sku'));
}
$saved = [];
if ($products) {
    foreach ($products as $d) {
        // Every image the product uses must resolve before anything is saved; otherwise its current images stay.
        $refs = array_merge([$d['image']], $d['gallery'], array_column($d['variations'] ?? [], 'image'));
        $html_src = file_get_contents('/content/products/' . $d['description_file']);
        preg_match_all('#<img src="img/([^"]+)"#', $html_src, $m1);
        preg_match_all('#<video src="img/([^"]+)" poster="img/([^"]+)"#', $html_src, $m2);
        // Any local media reference, whatever the attribute order or quoting. The replacement below supports only
        // the two documented layouts, so a reference in any other markup would be published broken: refuse it.
        $loose = preg_match_all('#\b(?:src|poster)\s*=\s*["\']?img/#i', $html_src);
        if ($loose !== count($m1[1]) + 2 * count($m2[1])) {
            tg_warn("product {$d['sku']} not updated: {$d['description_file']} has img/ media outside the supported "
                . '<img src="img/…"> and <video src="img/…" poster="img/…"> layouts');
            continue;
        }
        $refs = array_unique(array_filter(array_merge($refs, $m1[1], $m2[1], $m2[2]), 'is_string'));
        $unresolved = array_values(array_filter($refs, function ($f) { return !tg_attachment_by_file($f); }));
        if ($unresolved) { tg_warn("product {$d['sku']} not updated, images not found: " . implode(', ', $unresolved)); continue; }
        $id = wc_get_product_id_by_sku($d['sku']);
        $was_new = !$id;
        $variable = !empty($d['variations']);
        $product = $id ? wc_get_product($id) : ($variable ? new WC_Product_Variable() : new WC_Product_Simple());
        if ($id && $variable && !$product->is_type('variable')) {
            // A simple product that gained options (e.g. a second finish) becomes variable.
            wp_set_object_terms($id, 'variable', 'product_type');
            wc_delete_product_transients($id);
            $product = new WC_Product_Variable($id);
        }
        $product->set_name($d['name']);
        $product->set_slug($d['slug']);
        $product->set_status('publish');
        $product->set_catalog_visibility('visible');
        $product->set_sku($d['sku']);
        $product->set_menu_order((int) ($d['menu_order'] ?? 0));
        $product->set_short_description($d['short_description']);
        $missing = [];
        // Detail images: <img src="img/<file>"> in a description becomes the media-library image (responsive, lazy).
        $desc = preg_replace_callback('#<img src="img/([^"]+)"[^>]*>#', function ($m) use (&$missing) {
            $aid = tg_attachment_by_file($m[1]);
            if (!$aid) { $missing[] = $m[1]; return ''; }
            return wp_get_attachment_image($aid, 'large', false, ['class' => 'tg-detail-img', 'loading' => 'lazy', 'sizes' => '(max-width: 860px) 100vw, 820px']);
        }, file_get_contents('/content/products/' . $d['description_file']));
        // Detail videos: <video src="img/<file>.mp4" poster="img/<file>.jpg" aria-label="..."></video> becomes a muted,
        // click-to-play player served from the media library (no autoplay, nothing loads until play).
        $desc = preg_replace_callback('#<video src="img/([^"]+)" poster="img/([^"]+)"([^>]*)></video>#', function ($m) use (&$missing) {
            $vid = tg_attachment_by_file($m[1]);
            $pid = tg_attachment_by_file($m[2]);
            if (!$vid || !$pid) { $missing[] = $m[1]; return ''; }
            return '<video class="tg-detail-video" controls muted playsinline preload="none" src="' . esc_url(wp_get_attachment_url($vid))
                . '" poster="' . esc_url(wp_get_attachment_image_url($pid, 'large')) . '"' . $m[3] . '></video>';
        }, $desc);
        $product->set_description($desc);
        $product->set_weight($d['weight']);
        [$l, $w, $h] = $d['dimensions'];
        $product->set_length($l); $product->set_width($w); $product->set_height($h);
        $product->set_reviews_allowed(true);
        $cat = get_term_by('slug', $d['category'], 'product_cat');
        if ($cat) $product->set_category_ids([$cat->term_id]);
        $img = tg_attachment_by_file($d['image']); if (!$img) $missing[] = $d['image'];
        $product->set_image_id($img);
        $gallery = [];
        foreach ($d['gallery'] as $g) { $gid = tg_attachment_by_file($g); if ($gid) $gallery[] = $gid; else $missing[] = $g; }
        $product->set_gallery_image_ids($gallery);
        if (!$variable) { $product->set_regular_price($d['price']); if (!$id) $product->set_stock_status('instock'); }
        else {
            // One attribute ("attribute" + variations[].option) or several
            // ("attributes": [names] + variations[].attrs: {name: value}).
            $names = $d['attributes'] ?? [$d['attribute']];
            $vals = function ($v) use ($d, $names) {
                return isset($d['attributes']) ? $v['attrs'] : [$names[0] => $v['option']];
            };
            $attrs = []; $defaults = [];
            foreach ($names as $n) {
                $opts = [];
                foreach ($d['variations'] as $v) { $o = $vals($v)[$n]; if (!in_array($o, $opts, true)) $opts[] = $o; }
                $attr = new WC_Product_Attribute();
                $attr->set_name($n);
                $attr->set_options($opts);
                $attr->set_visible(true);
                $attr->set_variation(true);
                $attrs[] = $attr;
                $defaults[sanitize_title($n)] = $vals($d['variations'][0])[$n];
            }
            $product->set_attributes($attrs);
            $product->set_default_attributes($defaults);
        }
        $id = $product->save();
        if ($was_new) tg_note_created('product', $d['sku'], $id);
        if ($variable) {
            $keep = [];
            foreach ($d['variations'] as $v) {
                $vid = wc_get_product_id_by_sku($v['sku']);
                $var = $vid ? wc_get_product($vid) : new WC_Product_Variation();
                $var->set_parent_id($id);
                $var->set_sku($v['sku']);
                $va = [];
                foreach ($vals($v) as $n => $o) $va[sanitize_title($n)] = $o;
                $var->set_attributes($va);
                $var->set_regular_price($v['price'] ?? $d['price']);
                $var->set_weight($v['weight'] ?? '');
                $var->set_description($v['note'] ?? '');
                if (!$vid) { $var->set_stock_status('instock'); $var->set_manage_stock(false); }
                $var->set_status('publish');
                $vimg = !empty($v['image']) ? tg_attachment_by_file($v['image']) : 0;
                if (!empty($v['image']) && !$vimg) $missing[] = $v['image'];
                $var->set_image_id($vimg);
                $keep[] = $var->save();
            }
            foreach (wc_get_product($id)->get_children() as $child) {
                if (!in_array($child, $keep, true)) wp_delete_post($child, true);
            }
            WC_Product_Variable::sync($id);
        }
        update_post_meta($id, '_yoast_wpseo_title', $d['seo_title']);
        update_post_meta($id, '_yoast_wpseo_metadesc', $d['meta_description']);
        $note = $missing ? ' (missing images: ' . implode(', ', array_unique($missing)) . ')' : '';
        $saved[$d['sku']] = true;
        WP_CLI::success("product {$d['sku']} (#$id)$note");
    }
    // "Pairs well with": products.json "upsells" lists SKUs, set once every product exists. Only products saved above
    // are touched, and a list with an unknown SKU is reported instead of being saved without it.
    foreach ($products as $d) {
        if (!isset($d['upsells']) || empty($saved[$d['sku']])) continue;
        $p = wc_get_product(wc_get_product_id_by_sku($d['sku']));
        if (!$p) { tg_warn("upsells for {$d['sku']}: product not found"); continue; }
        $ids = array_map('wc_get_product_id_by_sku', $d['upsells']);
        $unknown = array_values(array_diff_key($d['upsells'], array_filter($ids)));
        if ($unknown) { tg_warn("upsells for {$d['sku']} not updated, unknown SKUs: " . implode(', ', $unknown)); continue; }
        $p->set_upsell_ids(array_values($ids));
        $p->save();
    }
}
delete_transient('tg_top_cat_slugs');
// Image alt text: /content/products/image-alts.json maps a media file name to its alt text.
$alts = $tg_do('products') ? tg_json('/content/products/image-alts.json') : [];
foreach ($alts as $file => $alt) {
    $aid = tg_attachment_by_file($file);
    if ($aid) update_post_meta($aid, '_wp_attachment_image_alt', $alt);
    else tg_warn("alt: no media $file");
}
WP_CLI::success(count($alts) . ' image alts set');
flush_rewrite_rules(false);
if ($GLOBALS['tg_failures'] > 0) WP_CLI::error($GLOBALS['tg_failures'] . ' item(s) could not be imported; see the warnings above');
