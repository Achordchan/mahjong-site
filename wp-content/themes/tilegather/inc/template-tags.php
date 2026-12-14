<?php
defined('ABSPATH') || exit;

/** Inline SVG icons (small, decorative). */
function tg_icon(string $name): string {
    $p = [
        'cart'   => '<path d="M3 4h2l2.4 11.2a2 2 0 0 0 2 1.6h7.7a2 2 0 0 0 2-1.5L21 8H6.2"/><circle cx="10" cy="20" r="1.4"/><circle cx="17" cy="20" r="1.4"/>',
        'search' => '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
        'menu'   => '<path d="M4 7h16M4 12h16M4 17h16"/>',
        'close'  => '<path d="M6 6l12 12M18 6 6 18"/>',
        'truck'  => '<path d="M3 6h11v9H3zM14 9h4l3 3v3h-7z"/><circle cx="7" cy="17.5" r="1.6"/><circle cx="17" cy="17.5" r="1.6"/>',
        'return' => '<path d="M9 14 4 9l5-5"/><path d="M4 9h11a5 5 0 0 1 0 10h-3"/>',
        'shield' => '<path d="M12 3 5 6v6c0 4.2 3 7.6 7 9 4-1.4 7-4.8 7-9V6z"/><path d="m9 12 2 2 4-4"/>',
        'tile'   => '<rect x="5" y="3" width="14" height="18" rx="2.5"/><circle cx="12" cy="11.5" r="3.4"/><circle cx="12" cy="11.5" r="1" fill="currentColor"/>',
        'arrow'  => '<path d="M5 12h14M13 6l6 6-6 6"/>',
        'user'   => '<circle cx="12" cy="8" r="4"/><path d="M4 21c1.5-4 4.5-6 8-6s6.5 2 8 6"/>',
    ][$name] ?? '';
    return '<svg class="icon icon-' . esc_attr($name) . '" viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">' . $p . '</svg>';
}

/** Breadcrumbs for non-Woo pages (Woo pages use woocommerce_breadcrumb). */
function tg_breadcrumbs(): void {
    if (is_front_page()) return;
    if (function_exists('yoast_breadcrumb')) {
        yoast_breadcrumb('<nav class="breadcrumbs" aria-label="Breadcrumb">', '</nav>');
        return;
    }
}

function tg_trust_items(): array {
    return [
        ['truck', 'Free shipping over $39', 'US & Canada, with duties and import fees included. No surprise charges at the door.'],
        ['return', '30-day returns', 'Not the right fit for your table? Send it back within 30 days.'],
        ['shield', 'Secure checkout', 'Pay with PayPal or any major card through PayPal.'],
    ];
}
