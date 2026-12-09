<?php
/**
 * IndexNow for Bing, Yandex and other participating engines (Google does not use it).
 * - Serves the key file at /<key>.txt (the key is public by design).
 * - Pings IndexNow when a post, page or product is published or updated.
 * Only on the production host, so local and staging copies never ping.
 */

if (!defined('ABSPATH')) exit;

const TG_INDEXNOW_KEY  = 'c7962578afac16d8b95561881bc6e56d';
const TG_INDEXNOW_HOST = 'tilegather.com';

add_action('init', function () {
    $path = parse_url($_SERVER['REQUEST_URI'] ?? '', PHP_URL_PATH);
    if ($path === '/' . TG_INDEXNOW_KEY . '.txt') {
        status_header(200);
        header('Content-Type: text/plain; charset=utf-8');
        header('X-Robots-Tag: noindex');
        echo TG_INDEXNOW_KEY;
        exit;
    }
}, 0);

function tg_indexnow_ping(array $urls): void {
    if (wp_parse_url(home_url(), PHP_URL_HOST) !== TG_INDEXNOW_HOST || !$urls) return;
    wp_remote_post('https://api.indexnow.org/indexnow', [
        'blocking' => false,
        'timeout'  => 5,
        'headers'  => ['Content-Type' => 'application/json; charset=utf-8'],
        'body'     => wp_json_encode([
            'host'        => TG_INDEXNOW_HOST,
            'key'         => TG_INDEXNOW_KEY,
            'keyLocation' => 'https://' . TG_INDEXNOW_HOST . '/' . TG_INDEXNOW_KEY . '.txt',
            'urlList'     => array_values(array_unique($urls)),
        ]),
    ]);
}

add_action('transition_post_status', function ($new, $old, $post) {
    if ($new !== 'publish' || wp_is_post_revision($post) || wp_is_post_autosave($post)) return;
    if (!in_array($post->post_type, ['post', 'page', 'product'], true)) return;
    if (!empty($post->post_password)) return;
    // Bulk imports re-save everything; skip CLI runs to avoid flooding the endpoint.
    if (defined('WP_CLI') && WP_CLI) return;
    tg_indexnow_ping([get_permalink($post)]);
}, 10, 3);
