<?php
defined('ABSPATH') || exit;
if (!class_exists('WooCommerce')) return;

// Replace default content wrappers with the theme's container.
remove_action('woocommerce_before_main_content', 'woocommerce_output_content_wrapper', 10);
remove_action('woocommerce_after_main_content', 'woocommerce_output_content_wrapper_end', 10);
remove_action('woocommerce_sidebar', 'woocommerce_get_sidebar', 10);
add_action('woocommerce_before_main_content', fn() => print('<main id="main" class="site-main wc-main"><div class="container">'), 10);
add_action('woocommerce_after_main_content', fn() => print('</div></main>'), 10);

add_filter('woocommerce_breadcrumb_defaults', fn($d) => array_merge($d, [
    'delimiter'   => '<span class="sep" aria-hidden="true">/</span>',
    'wrap_before' => '<nav class="breadcrumbs" aria-label="Breadcrumb">',
    'wrap_after'  => '</nav>',
]));

add_filter('loop_shop_per_page', fn() => 12);
add_filter('loop_shop_columns', fn() => 3);
add_filter('woocommerce_output_related_products_args', fn($a) => array_merge($a, ['posts_per_page' => 4, 'columns' => 4]));
add_filter('woocommerce_upsell_display_args', fn($a) => array_merge($a, ['posts_per_page' => 4, 'columns' => 4]));

// Cart count fragment for the header.
add_filter('woocommerce_add_to_cart_fragments', function ($f) {
    $f['span.cart-count'] = tg_cart_count_html();
    return $f;
});
function tg_cart_count_html(): string {
    $n = (function_exists('WC') && WC()->cart) ? WC()->cart->get_cart_contents_count() : 0;
    return '<span class="cart-count' . ($n ? '' : ' is-empty') . '" aria-label="' . esc_attr($n . ' items in cart') . '">' . (int) $n . '</span>';
}

// Shipping/returns reassurance under the add-to-cart button.
add_action('woocommerce_single_product_summary', function () {
    echo '<ul class="pdp-assurance">';
    foreach (tg_trust_items() as [$icon, $title]) {
        echo '<li>' . tg_icon($icon) . '<span>' . esc_html($title) . '</span></li>';
    }
    echo '</ul>';
}, 35);

// Delivery estimate line.
add_action('woocommerce_single_product_summary', function () {
    echo '<p class="pdp-delivery">Ships in 1–3 business days. Delivered in about 8–15 business days to the US and Canada.</p>';
}, 36);

// Show the category intro (term description) above products, and long-form content below the grid.
remove_action('woocommerce_archive_description', 'woocommerce_taxonomy_archive_description', 10);
add_action('woocommerce_archive_description', function () {
    if (is_product_taxonomy() && 0 === absint(get_query_var('paged'))) {
        $d = term_description();
        if ($d) echo '<div class="term-intro">' . wc_format_content(wp_kses_post($d)) . '</div>';
    }
}, 10);
add_action('woocommerce_after_main_content', function () {
    if (!is_product_category() || absint(get_query_var('paged')) > 1) return;
    $html = tg_term_bottom_content(get_queried_object_id());
    if ($html) echo '<div class="container"><section class="term-content prose">' . $html . '</section></div>';
}, 5);

// Cleaner product loop: wrap image for consistent aspect ratio.
remove_action('woocommerce_before_shop_loop_item_title', 'woocommerce_template_loop_product_thumbnail', 10);
add_action('woocommerce_before_shop_loop_item_title', function () {
    echo '<span class="card-media">' . woocommerce_get_product_thumbnail('woocommerce_thumbnail') . '</span>';
}, 10);

// Remove the shop page title duplication; we render our own heading in archive header.
add_filter('woocommerce_show_page_title', '__return_true');

// Shipping: free on orders of $39 or more, flat $5.99 below (set in scripts/setup-wordpress.sh).
const TG_FREE_SHIPPING_MIN = 39;
const TG_FLAT_SHIPPING = 5.99;

// When free shipping applies, hide the paid rate so checkout shows one option.
add_filter('woocommerce_package_rates', function ($rates) {
    $free = array_filter($rates, fn($r) => $r->get_method_id() === 'free_shipping');
    return $free ? $free : $rates;
}, 100);

// Checkout: keep fields lean.
add_filter('woocommerce_checkout_fields', function ($f) {
    unset($f['billing']['billing_company'], $f['shipping']['shipping_company']);
    if (isset($f['order']['order_comments'])) $f['order']['order_comments']['placeholder'] = 'Notes about your order (optional)';
    return $f;
});

/**
 * Product structured data: brand, US and Canada shipping (free at $39 or more,
 * $5.99 below) with delivery times, and the 30-day return policy (see the
 * Shipping & Returns page).
 */
add_filter('woocommerce_structured_data_product', function ($markup, $product) {
    $markup['brand'] = ['@type' => 'Brand', 'name' => 'Tilegather'];
    if (empty($markup['offers'])) return $markup;
    $shipping = [];
    $rate = ((float) $product->get_price() >= TG_FREE_SHIPPING_MIN) ? 0 : TG_FLAT_SHIPPING;
    foreach (['US', 'CA'] as $country) {
        $shipping[] = [
            '@type' => 'OfferShippingDetails',
            'shippingRate' => ['@type' => 'MonetaryAmount', 'value' => $rate, 'currency' => get_woocommerce_currency()],
            'shippingDestination' => ['@type' => 'DefinedRegion', 'addressCountry' => $country],
            'deliveryTime' => [
                '@type' => 'ShippingDeliveryTime',
                'handlingTime' => ['@type' => 'QuantitativeValue', 'minValue' => 1, 'maxValue' => 3, 'unitCode' => 'DAY'],
                'transitTime' => ['@type' => 'QuantitativeValue', 'minValue' => 8, 'maxValue' => 15, 'unitCode' => 'DAY'],
            ],
        ];
    }
    $returns = [
        '@type' => 'MerchantReturnPolicy',
        'applicableCountry' => ['US', 'CA'],
        'returnPolicyCategory' => 'https://schema.org/MerchantReturnFiniteReturnWindow',
        'merchantReturnDays' => 30,
        'returnMethod' => 'https://schema.org/ReturnByMail',
        'returnFees' => 'https://schema.org/ReturnFeesCustomerResponsibility',
    ];
    foreach ($markup['offers'] as &$offer) {
        $offer['shippingDetails'] = $shipping;
        $offer['hasMerchantReturnPolicy'] = $returns;
    }
    unset($offer);
    return $markup;
}, 10, 2);
