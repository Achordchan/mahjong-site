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
    echo '<p class="pdp-delivery">Ships in 1–3 business days. Delivered in about 8–15 business days to the US and Canada. Orders of $89 or more get a free pack of card sleeves.</p>';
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

// Free gift: a pack of clear card sleeves is added at $0 once the other items reach $89,
// and removed again if the cart drops below that. It rides in the same parcel as the order.
const TG_GIFT_MIN = 89;
const TG_GIFT_SKU = 'TG-SLEEVE-2-CL';
add_action('woocommerce_before_calculate_totals', function ($cart) {
    static $busy = false;
    if ($busy || (is_admin() && !wp_doing_ajax())) return;
    $vid = wc_get_product_id_by_sku(TG_GIFT_SKU);
    if (!$vid) return;
    $busy = true;
    $sub = 0; $gift = null;
    foreach ($cart->get_cart() as $k => $item) {
        if (!empty($item['tg_free_gift'])) { $gift = $k; continue; }
        $sub += (float) $item['data']->get_price() * $item['quantity'];
    }
    if ($sub >= TG_GIFT_MIN && !$gift) {
        $cart->add_to_cart(wp_get_post_parent_id($vid), 1, $vid, wc_get_product_variation_attributes($vid), ['tg_free_gift' => 1]);
    } elseif ($sub < TG_GIFT_MIN && $gift) {
        $cart->remove_cart_item($gift);
    }
    foreach ($cart->get_cart() as $k => $item) {
        if (empty($item['tg_free_gift'])) continue;
        $item['data']->set_price(0);
        if ((int) $item['quantity'] !== 1) $cart->set_quantity($k, 1, false);
    }
    $busy = false;
}, 20);
add_filter('woocommerce_cart_item_name', function ($name, $item) {
    return empty($item['tg_free_gift']) ? $name : $name . ' <span class="tg-gift-tag">Free gift</span>';
}, 10, 2);
add_filter('woocommerce_cart_item_quantity', fn($q, $k, $item) => empty($item['tg_free_gift']) ? $q : '1', 10, 3);
add_filter('woocommerce_cart_item_remove_link', fn($l, $k) => empty(WC()->cart->get_cart()[$k]['tg_free_gift']) ? $l : '', 10, 2);
// Cart and checkout: say how far the order is from the free gift.
$tg_gift_note = function () {
    if (!WC()->cart) return;
    $sub = 0;
    foreach (WC()->cart->get_cart() as $item) {
        if (empty($item['tg_free_gift'])) $sub += (float) $item['data']->get_price() * $item['quantity'];
    }
    $msg = $sub >= TG_GIFT_MIN
        ? 'Your order gets a free pack of clear card sleeves.'
        : sprintf('Add %s more to get a free pack of clear card sleeves.', wc_price(TG_GIFT_MIN - $sub));
    echo '<p class="tg-gift-note">' . wp_kses_post($msg) . '</p>';
};
add_action('woocommerce_before_cart_table', $tg_gift_note);
add_action('woocommerce_review_order_before_payment', $tg_gift_note);
// The cart and checkout pages use the WooCommerce blocks: label the gift line, lock its quantity,
// and print the same note above each block.
add_filter('woocommerce_get_item_data', function ($data, $item) {
    if (!empty($item['tg_free_gift'])) $data[] = ['key' => 'Gift', 'value' => 'Free with orders of $' . TG_GIFT_MIN . ' or more'];
    return $data;
}, 10, 2);
add_filter('woocommerce_store_api_product_quantity_editable', fn($e, $p, $item) => empty($item['tg_free_gift']) ? $e : false, 10, 3);
foreach (['woocommerce/cart', 'woocommerce/checkout'] as $tg_block) {
    add_filter("render_block_$tg_block", function ($html) use ($tg_gift_note) {
        if (!WC()->cart || WC()->cart->is_empty()) return $html;
        ob_start(); $tg_gift_note();
        return ob_get_clean() . $html;
    });
}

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
