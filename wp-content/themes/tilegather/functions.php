<?php
defined('ABSPATH') || exit;

define('TG_VER', '1.0.0');

require __DIR__ . '/inc/woocommerce.php';
require __DIR__ . '/inc/template-tags.php';
require __DIR__ . '/inc/term-content.php';
require __DIR__ . '/inc/chat.php';
require __DIR__ . '/inc/holiday.php';

add_action('after_setup_theme', function () {
    add_theme_support('title-tag');
    add_theme_support('post-thumbnails');
    add_theme_support('html5', ['search-form', 'gallery', 'caption', 'style', 'script', 'navigation-widgets']);
    add_theme_support('custom-logo', ['height' => 64, 'width' => 240, 'flex-width' => true, 'flex-height' => true]);
    add_theme_support('responsive-embeds');
    add_theme_support('woocommerce', [
        'thumbnail_image_width' => 600,
        'single_image_width'    => 900,
        'product_grid'          => ['default_columns' => 3, 'default_rows' => 4, 'min_columns' => 2, 'max_columns' => 4],
    ]);
    // No hover zoom: it downloads every full-size gallery image up front. The lightbox still shows them.
    add_theme_support('wc-product-gallery-lightbox');
    add_theme_support('wc-product-gallery-slider');
    register_nav_menus([
        'primary' => 'Primary',
        'footer_shop' => 'Footer: Shop',
        'footer_help' => 'Footer: Help',
        'footer_learn' => 'Footer: Learn',
    ]);
    add_image_size('tg-card', 720, 540, true);
});

add_action('wp_enqueue_scripts', function () {
    $uri = get_template_directory_uri();
    wp_enqueue_style('tg-fonts', $uri . '/assets/css/fonts.css', [], TG_VER);
    wp_enqueue_style('tg-main', $uri . '/assets/css/main.css', ['tg-fonts'], filemtime(__DIR__ . '/assets/css/main.css'));
    wp_enqueue_script('tg-main', $uri . '/assets/js/main.js', [], filemtime(__DIR__ . '/assets/js/main.js'), ['strategy' => 'defer', 'in_footer' => true]);
    // Block library CSS is only needed on posts/pages that use blocks.
    if (is_front_page() || (function_exists('is_woocommerce') && is_woocommerce())) {
        wp_dequeue_style('wp-block-library');
        wp_dequeue_style('global-styles');
        wp_dequeue_style('classic-theme-styles');
    }
}, 20);

// Preload the two font files used above the fold.
add_action('wp_head', function () {
    $uri = get_template_directory_uri() . '/assets/fonts/';
    foreach (['fraunces-latin.woff2', 'figtree-latin.woff2'] as $f) {
        printf('<link rel="preload" href="%s" as="font" type="font/woff2" crossorigin>' . "\n", esc_url($uri . $f));
    }
    echo '<meta name="theme-color" content="#1f4d3f">' . "\n";
    if (!has_site_icon()) {
        echo '<link rel="icon" href="' . esc_url(get_template_directory_uri() . '/assets/img/logo-512.png') . '" sizes="512x512">' . "\n";
        echo '<link rel="apple-touch-icon" href="' . esc_url(get_template_directory_uri() . '/assets/img/logo-512.png') . '">' . "\n";
    }
}, 1);

add_filter('excerpt_length', fn() => 26);
add_filter('excerpt_more', fn() => '…');

// Allow SVG-free, simple fallback menu when none is assigned.
function tg_fallback_menu(): void {
    $items = [
        ['Mahjong Mats', '/mahjong-mats/'],
        ['Bags', '/mahjong-bags/'],
        ['Racks & Pushers', '/mahjong-racks/'],
        ['Gifts', '/mahjong-gifts/'],
        ['Guides', '/guides/'],
    ];
    echo '<ul class="menu">';
    foreach ($items as [$label, $path]) {
        printf('<li><a href="%s">%s</a></li>', esc_url(home_url($path)), esc_html($label));
    }
    echo '</ul>';
}

/**
 * Schema: guides are written by the Tilegather team, so the Article author is
 * the Organization, not a WordPress user Person.
 */
add_filter('wpseo_schema_article', function ($data) {
    $data['author'] = ['@id' => home_url('/#organization')];
    return $data;
});
add_filter('wpseo_schema_webpage', function ($data) {
    unset($data['author']);
    return $data;
});
add_filter('wpseo_schema_graph_pieces', function ($pieces) {
    return array_values(array_filter($pieces, function ($p) {
        return !($p instanceof \Yoast\WP\SEO\Generators\Schema\Author);
    }));
}, 20);

// New image sub-sizes are saved as WebP (originals stay as uploaded).
add_filter('image_editor_output_format', function ($formats) {
    $formats['image/jpeg'] = 'image/webp';
    $formats['image/png']  = 'image/webp';
    return $formats;
});

// Product cards show 2 across on phones and 3 to 4 on wider screens, so tell the browser
// how wide they really are and it picks a 400-600px file instead of the original.
add_filter('wp_get_attachment_image_attributes', function ($attr, $attachment, $size) {
    if ($size === 'woocommerce_thumbnail' && !empty($attr['srcset'])) {
        $attr['sizes'] = '(max-width: 760px) 50vw, (max-width: 1100px) 33vw, 380px';
    }
    return $attr;
}, 10, 3);

// Leave the 1600px originals out of srcset: the 900px WebP is sharp enough for the product gallery
// on phones and desktops, and the originals (300-500 KB JPEGs) still open in the lightbox.
add_filter('max_srcset_image_width', fn() => 1000);
