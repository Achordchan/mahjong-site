<?php
/**
 * Holiday 2026 campaign: seasonal copy, gift-note links and the January delivery notice.
 *
 * Phases (America/New_York):
 *   'christmas' until Dec 25 23:59, 'newyear' Dec 26 – Jan 3, then off for good (auto-expiry Jan 4 00:00).
 * Switch: wp option tg_holiday_mode = 'preview' (default: only with ?holiday_preview=1) | 'auto' | 'off' | 'christmas' | 'newyear',
 *   e.g. `wp option update tg_holiday_mode off`.
 * Rollback: set the option to off, or revert the commit. Styles live in main.css under body.tg-holiday.
 * The gift-note PDF (assets/holiday/) stays reachable after the campaign so old links keep working.
 */
defined('ABSPATH') || exit;

const TG_HOLIDAY_NEWYEAR_FROM = '2026-12-26 00:00';
const TG_HOLIDAY_END          = '2027-01-04 00:00';

function tg_holiday_phase(): string {
    static $phase = null;
    if ($phase !== null) return $phase;
    $mode = get_option('tg_holiday_mode', 'preview');
    // 'preview' (the default until switched on): only visible with ?holiday_preview=1 (or =newyear).
    if ($mode === 'preview') {
        $p = isset($_GET['holiday_preview']) ? sanitize_key(wp_unslash($_GET['holiday_preview'])) : '';
        if ($p === '') return $phase = '';
        if ($p === 'newyear') return $phase = 'newyear';
    } elseif (in_array($mode, ['off', 'christmas', 'newyear'], true)) {
        return $phase = ($mode === 'off' ? '' : $mode);
    }
    $tz  = new DateTimeZone('America/New_York');
    $now = new DateTimeImmutable('now', $tz);
    if ($now >= new DateTimeImmutable(TG_HOLIDAY_END, $tz)) return $phase = '';
    return $phase = ($now >= new DateTimeImmutable(TG_HOLIDAY_NEWYEAR_FROM, $tz) ? 'newyear' : 'christmas');
}

function tg_holiday(): bool {
    return tg_holiday_phase() !== '';
}

function tg_holiday_note_url(): string {
    return get_template_directory_uri() . '/assets/holiday/tilegather-holiday-gift-note-2026.pdf';
}

function tg_holiday_note_preview(): string {
    return get_template_directory_uri() . '/assets/holiday/gift-note-preview.webp';
}

/** Copy for the current phase. Keys: announce, eyebrow, title, lede, cta, cta_url, cta2, cta2_url, cats_title, picks_title. */
function tg_holiday_copy(): array {
    $note = tg_holiday_note_url();
    if (tg_holiday_phase() === 'newyear') {
        return [
            'announce'    => 'A new year of mahj nights <span class="announce-star" aria-hidden="true">✦</span> Delivery expected in January',
            'eyebrow'     => 'New year at the table',
            'title'       => 'Make room for more <em>mahj nights</em>',
            'lede'        => 'Refresh your table with quiet mats, printed bags and two-in-one racks for your next get-together. Orders placed now are expected to arrive in January.',
            'cta'         => 'Shop table essentials',
            'cta_url'     => home_url('/mahjong-mats/'),
            'cta2'        => 'New to mahjong? Start here',
            'cta2_url'    => home_url('/guides/'),
            'cats_title'  => 'Everything for the next game',
            'picks_title' => 'Table favorites',
        ];
    }
    return [
        'announce'    => 'Gift it for Christmas: <a href="' . esc_url($note) . '" target="_blank" rel="noopener">print a free invitation</a><span class="announce-opt"> to give on the day</span> <span class="announce-star" aria-hidden="true">✦</span> January delivery expected',
        'eyebrow'     => 'The Christmas edit',
        'title'       => 'A new year of <em>mahj nights</em>',
        'lede'        => 'Gift a quiet mat, a printed bag or two-in-one racks. Print a free invitation to give on Christmas Day; the gift is expected to arrive in January.',
        'cta'         => 'Shop mahjong gifts',
        'cta_url'     => home_url('/mahjong-gifts/'),
        'cta2'        => 'Print a free invitation',
        'cta2_url'    => $note,
        'cats_title'  => 'Gifts for every mahj night',
        'picks_title' => 'Our holiday picks',
    ];
}

add_filter('body_class', function ($c) {
    if (tg_holiday()) { $c[] = 'tg-holiday'; $c[] = 'tg-holiday--' . tg_holiday_phase(); }
    return $c;
});

/** The one-line January delivery notice used on product pages, cart and checkout. */
function tg_holiday_delivery_html(string $context = 'pdp'): string {
    if (!tg_holiday()) return '';
    $icon = '<svg class="tg-hd-icon" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="3.5" y="5" width="17" height="15.5" rx="2.5"/><path d="M3.5 10h17M8 3v4M16 3v4"/></svg>';
    if (tg_holiday_phase() === 'newyear') {
        $title = 'Estimated delivery: January';
        $text  = 'Ships in 1–3 business days, then about 8–15 business days to the US and Canada.';
    } else {
        // Christmas: lead with the gift, keep the delivery month stated plainly (no "won't arrive" framing).
        $title = $context === 'cart' ? 'Shopping for Christmas?' : 'Giving it for Christmas?';
        $text  = '<a href="' . esc_url(tg_holiday_note_url()) . '" target="_blank" rel="noopener">Print a free invitation</a> to give on the day. Delivery is expected in January.';
        $icon  = '<svg class="tg-hd-icon" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="3.5" y="9" width="17" height="11.5" rx="1.5"/><path d="M2.5 9h19M12 9v11.5M12 9c-1.5-3.5-5.5-4.5-6-2s3 2 6 2zM12 9c1.5-3.5 5.5-4.5 6-2s-3 2-6 2z"/></svg>';
    }
    return '<div class="tg-holiday-delivery tg-holiday-delivery--' . esc_attr($context) . '">' . $icon
        . '<p><strong>' . esc_html($title) . '</strong> <span>' . wp_kses_post($text) . '</span></p></div>';
}

// Product page: right under the price.
add_action('woocommerce_single_product_summary', function () {
    echo tg_holiday_delivery_html('pdp');
}, 11);

// Cart and checkout (classic hooks and the blocks).
add_action('woocommerce_before_cart_table', fn() => print(tg_holiday_delivery_html('cart')));
add_action('woocommerce_review_order_before_payment', fn() => print(tg_holiday_delivery_html('cart')));
foreach (['woocommerce/cart', 'woocommerce/checkout'] as $tg_hblock) {
    add_filter("render_block_$tg_hblock", function ($html) {
        if (!tg_holiday() || !WC()->cart || WC()->cart->is_empty()) return $html;
        return tg_holiday_delivery_html('cart') . $html;
    }, 20);
}

/** Small decorative sprig (evergreen leaves + cranberry berries). */
function tg_holiday_sprig(string $class = ''): string {
    return '<svg class="tg-sprig ' . esc_attr($class) . '" viewBox="0 0 120 80" aria-hidden="true" focusable="false">'
        . '<path transform="translate(60,46) rotate(-160)" d="M0,0 C10,-14 34,-16 52,-6 C46,-2 44,4 48,8 C40,8 36,12 36,18 C28,14 22,16 18,20 C16,12 8,6 0,0Z" fill="#1f4d3f"/>'
        . '<path transform="translate(62,48) rotate(-20)" d="M0,0 C10,-14 34,-16 52,-6 C46,-2 44,4 48,8 C40,8 36,12 36,18 C28,14 22,16 18,20 C16,12 8,6 0,0Z" fill="#2c6a55"/>'
        . '<circle cx="56" cy="52" r="6" fill="#9a3d42"/><circle cx="67" cy="54" r="5.5" fill="#b0484e"/><circle cx="61" cy="61" r="5.5" fill="#8a3439"/>'
        . '</svg>';
}

/** Decorative garland (evergreen leaves, cranberry berries, bow). $tone: light (for cream) or dark (for green). */
function tg_holiday_garland(string $tone = 'light', string $class = ''): string {
    $svg = $tone === 'dark'
        ? '<svg class="tg-garland tg-garland--dark" viewBox="0 0 240 80" aria-hidden="true" focusable="false"><path d="M12,40 Q120,70 228,36" stroke="#d8bd86" stroke-width="1" fill="none" stroke-linecap="round"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(16.3,41.2) rotate(229.7) scale(0.48)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(16.3,41.2) rotate(160.1) scale(0.52)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(22.6,42.8) rotate(221.8) scale(0.51)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(22.6,42.8) rotate(168.5) scale(0.47)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(28.9,44.3) rotate(230.0) scale(0.60)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(28.9,44.3) rotate(154.6) scale(0.52)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(35.2,45.7) rotate(232.1) scale(0.59)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(35.2,45.7) rotate(152.9) scale(0.62)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(41.5,47.0) rotate(215.7) scale(0.54)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(41.5,47.0) rotate(152.6) scale(0.65)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(47.7,48.2) rotate(224.6) scale(0.69)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(47.7,48.2) rotate(150.5) scale(0.62)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(54.0,49.3) rotate(224.1) scale(0.61)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(54.0,49.3) rotate(147.8) scale(0.61)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(60.3,50.2) rotate(224.6) scale(0.58)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(60.3,50.2) rotate(154.9) scale(0.75)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(66.6,51.1) rotate(212.0) scale(0.60)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(66.6,51.1) rotate(158.7) scale(0.79)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(72.9,51.8) rotate(221.5) scale(0.82)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(72.9,51.8) rotate(152.4) scale(0.74)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(79.2,52.5) rotate(228.6) scale(0.69)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(79.2,52.5) rotate(154.3) scale(0.63)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(85.4,53.0) rotate(227.1) scale(0.67)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(85.4,53.0) rotate(143.0) scale(0.65)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(91.7,53.4) rotate(227.1) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(91.7,53.4) rotate(148.7) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(98.0,53.7) rotate(216.3) scale(0.75)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(98.0,53.7) rotate(148.5) scale(0.71)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(104.3,54.0) rotate(226.9) scale(0.90)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(104.3,54.0) rotate(132.5) scale(0.68)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(135.7,53.4) rotate(29.7) scale(0.87)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(135.7,53.4) rotate(-27.6) scale(0.71)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(142.0,52.9) rotate(25.2) scale(0.85)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(142.0,52.9) rotate(-49.1) scale(0.76)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(148.3,52.4) rotate(19.9) scale(0.79)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(148.3,52.4) rotate(-28.9) scale(0.74)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(154.6,51.7) rotate(19.8) scale(0.78)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(154.6,51.7) rotate(-52.0) scale(0.68)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(160.8,51.0) rotate(23.6) scale(0.68)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(160.8,51.0) rotate(-49.3) scale(0.66)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(167.1,50.1) rotate(32.5) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(167.1,50.1) rotate(-47.1) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(173.4,49.1) rotate(16.5) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(173.4,49.1) rotate(-38.6) scale(0.74)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(179.7,48.0) rotate(23.6) scale(0.76)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(179.7,48.0) rotate(-41.0) scale(0.61)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(186.0,46.8) rotate(15.0) scale(0.65)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(186.0,46.8) rotate(-41.6) scale(0.73)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(192.3,45.5) rotate(30.2) scale(0.54)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(192.3,45.5) rotate(-46.8) scale(0.54)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(198.5,44.1) rotate(17.2) scale(0.60)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(198.5,44.1) rotate(-38.6) scale(0.53)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(204.8,42.6) rotate(34.4) scale(0.59)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(204.8,42.6) rotate(-52.4) scale(0.64)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#8fb59c" transform="translate(211.1,40.9) rotate(31.6) scale(0.57)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#c3d8c7" transform="translate(211.1,40.9) rotate(-38.6) scale(0.56)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(217.4,39.2) rotate(8.8) scale(0.48)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(217.4,39.2) rotate(-64.9) scale(0.44)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#a9c7b1" transform="translate(223.7,37.3) rotate(25.3) scale(0.53)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#6f9a80" transform="translate(223.7,37.3) rotate(-60.5) scale(0.53)"/><circle cx="52.7" cy="52.4" r="2.4" fill="#d9737a"/><circle cx="57.4" cy="53.0" r="2.2" fill="#c45a62"/><circle cx="55.2" cy="48.8" r="2.1" fill="#e48b90"/><circle cx="87.3" cy="56.3" r="2.4" fill="#d9737a"/><circle cx="92.0" cy="56.9" r="2.2" fill="#c45a62"/><circle cx="89.8" cy="52.7" r="2.1" fill="#e48b90"/><circle cx="147.7" cy="55.2" r="2.4" fill="#d9737a"/><circle cx="152.4" cy="55.8" r="2.2" fill="#c45a62"/><circle cx="150.2" cy="51.6" r="2.1" fill="#e48b90"/><circle cx="182.3" cy="50.0" r="2.4" fill="#d9737a"/><circle cx="187.0" cy="50.6" r="2.2" fill="#c45a62"/><circle cx="184.8" cy="46.4" r="2.1" fill="#e48b90"/><circle cx="37.9" cy="39.3" r="1.1" fill="#d8bd86"/><circle cx="72.5" cy="44.8" r="1.1" fill="#d8bd86"/><circle cx="167.5" cy="43.0" r="1.1" fill="#d8bd86"/><circle cx="202.1" cy="36.2" r="1.1" fill="#d8bd86"/><g transform="translate(120.0,53.0) scale(.8)" fill="#d9737a"><path d="M0,0 C-10,-10 -20,-6 -18,2 C-16,8 -6,4 0,0Z"/><path d="M0,0 C10,-10 20,-6 18,2 C16,8 6,4 0,0Z"/><path d="M-1,1 L-8,16 L-4,14 L-2,17Z"/><path d="M1,1 L8,16 L4,14 L2,17Z"/><circle r="3"/></g></svg>'
        : '<svg class="tg-garland tg-garland--light" viewBox="0 0 240 80" aria-hidden="true" focusable="false"><path d="M12,40 Q120,70 228,36" stroke="#b99a61" stroke-width="1" fill="none" stroke-linecap="round"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(16.3,41.2) rotate(229.7) scale(0.48)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(16.3,41.2) rotate(160.1) scale(0.52)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(22.6,42.8) rotate(221.8) scale(0.51)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(22.6,42.8) rotate(168.5) scale(0.47)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(28.9,44.3) rotate(230.0) scale(0.60)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(28.9,44.3) rotate(154.6) scale(0.52)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(35.2,45.7) rotate(232.1) scale(0.59)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(35.2,45.7) rotate(152.9) scale(0.62)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(41.5,47.0) rotate(215.7) scale(0.54)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(41.5,47.0) rotate(152.6) scale(0.65)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(47.7,48.2) rotate(224.6) scale(0.69)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(47.7,48.2) rotate(150.5) scale(0.62)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(54.0,49.3) rotate(224.1) scale(0.61)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(54.0,49.3) rotate(147.8) scale(0.61)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(60.3,50.2) rotate(224.6) scale(0.58)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(60.3,50.2) rotate(154.9) scale(0.75)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(66.6,51.1) rotate(212.0) scale(0.60)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(66.6,51.1) rotate(158.7) scale(0.79)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(72.9,51.8) rotate(221.5) scale(0.82)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(72.9,51.8) rotate(152.4) scale(0.74)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(79.2,52.5) rotate(228.6) scale(0.69)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(79.2,52.5) rotate(154.3) scale(0.63)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(85.4,53.0) rotate(227.1) scale(0.67)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(85.4,53.0) rotate(143.0) scale(0.65)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(91.7,53.4) rotate(227.1) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(91.7,53.4) rotate(148.7) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(98.0,53.7) rotate(216.3) scale(0.75)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(98.0,53.7) rotate(148.5) scale(0.71)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(104.3,54.0) rotate(226.9) scale(0.90)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(104.3,54.0) rotate(132.5) scale(0.68)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(135.7,53.4) rotate(29.7) scale(0.87)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(135.7,53.4) rotate(-27.6) scale(0.71)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(142.0,52.9) rotate(25.2) scale(0.85)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(142.0,52.9) rotate(-49.1) scale(0.76)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(148.3,52.4) rotate(19.9) scale(0.79)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(148.3,52.4) rotate(-28.9) scale(0.74)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(154.6,51.7) rotate(19.8) scale(0.78)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(154.6,51.7) rotate(-52.0) scale(0.68)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(160.8,51.0) rotate(23.6) scale(0.68)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(160.8,51.0) rotate(-49.3) scale(0.66)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(167.1,50.1) rotate(32.5) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(167.1,50.1) rotate(-47.1) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(173.4,49.1) rotate(16.5) scale(0.70)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(173.4,49.1) rotate(-38.6) scale(0.74)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(179.7,48.0) rotate(23.6) scale(0.76)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(179.7,48.0) rotate(-41.0) scale(0.61)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(186.0,46.8) rotate(15.0) scale(0.65)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(186.0,46.8) rotate(-41.6) scale(0.73)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(192.3,45.5) rotate(30.2) scale(0.54)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(192.3,45.5) rotate(-46.8) scale(0.54)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(198.5,44.1) rotate(17.2) scale(0.60)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(198.5,44.1) rotate(-38.6) scale(0.53)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(204.8,42.6) rotate(34.4) scale(0.59)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(204.8,42.6) rotate(-52.4) scale(0.64)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#285846" transform="translate(211.1,40.9) rotate(31.6) scale(0.57)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#3a6a52" transform="translate(211.1,40.9) rotate(-38.6) scale(0.56)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(217.4,39.2) rotate(8.8) scale(0.48)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(217.4,39.2) rotate(-64.9) scale(0.44)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#47725a" transform="translate(223.7,37.3) rotate(25.3) scale(0.53)"/><path d="M0,0 C4,-4.5 13,-5 20,0 C13,5 4,4.5 0,0Z" fill="#1f4d3f" transform="translate(223.7,37.3) rotate(-60.5) scale(0.53)"/><circle cx="52.7" cy="52.4" r="2.4" fill="#a33f46"/><circle cx="57.4" cy="53.0" r="2.2" fill="#8a3439"/><circle cx="55.2" cy="48.8" r="2.1" fill="#b0484e"/><circle cx="87.3" cy="56.3" r="2.4" fill="#a33f46"/><circle cx="92.0" cy="56.9" r="2.2" fill="#8a3439"/><circle cx="89.8" cy="52.7" r="2.1" fill="#b0484e"/><circle cx="147.7" cy="55.2" r="2.4" fill="#a33f46"/><circle cx="152.4" cy="55.8" r="2.2" fill="#8a3439"/><circle cx="150.2" cy="51.6" r="2.1" fill="#b0484e"/><circle cx="182.3" cy="50.0" r="2.4" fill="#a33f46"/><circle cx="187.0" cy="50.6" r="2.2" fill="#8a3439"/><circle cx="184.8" cy="46.4" r="2.1" fill="#b0484e"/><circle cx="37.9" cy="39.3" r="1.1" fill="#b99a61"/><circle cx="72.5" cy="44.8" r="1.1" fill="#b99a61"/><circle cx="167.5" cy="43.0" r="1.1" fill="#b99a61"/><circle cx="202.1" cy="36.2" r="1.1" fill="#b99a61"/><g transform="translate(120.0,53.0) scale(.8)" fill="#87343c"><path d="M0,0 C-10,-10 -20,-6 -18,2 C-16,8 -6,4 0,0Z"/><path d="M0,0 C10,-10 20,-6 18,2 C16,8 6,4 0,0Z"/><path d="M-1,1 L-8,16 L-4,14 L-2,17Z"/><path d="M1,1 L8,16 L4,14 L2,17Z"/><circle r="3"/></g></svg>';
    return str_replace('class="tg-garland ', 'class="tg-garland ' . esc_attr($class) . ' ', $svg);
}
