<?php
/**
 * Plugin Name: Tilegather mail (SMTP)
 * Description: Sends all site mail (WooCommerce order emails included) through the SMTP relay set in .env.
 *
 * Settings come from the container environment (docker-compose passes them from .env):
 *   SMTP_HOST, SMTP_PORT (587 = STARTTLS, 465 = implicit TLS), SMTP_USER, SMTP_PASS,
 *   MAIL_FROM (default orders@<site host>), MAIL_FROM_NAME (default the site title).
 * With SMTP_HOST or SMTP_PASS empty, nothing changes. Credentials never live in the database or the repo.
 */
defined('ABSPATH') || exit;

function tg_mail_env(string $key, string $default = ''): string {
    $v = getenv($key);
    return ($v === false || $v === '') ? $default : trim($v);
}

function tg_mail_from_address(): string {
    $host = wp_parse_url(home_url(), PHP_URL_HOST) ?: 'localhost';
    $host = preg_replace('/^www\./', '', $host);
    return tg_mail_env('MAIL_FROM', 'orders@' . $host);
}

if (tg_mail_env('SMTP_HOST') !== '' && tg_mail_env('SMTP_PASS') !== '') {
    add_action('phpmailer_init', function ($mailer) {
        $port = (int) tg_mail_env('SMTP_PORT', '587');
        $mailer->isSMTP();
        $mailer->Host       = tg_mail_env('SMTP_HOST');
        $mailer->Port       = $port;
        $mailer->SMTPAuth   = true;
        $mailer->Username   = tg_mail_env('SMTP_USER');
        $mailer->Password   = tg_mail_env('SMTP_PASS');
        // SMTP_SECURE=none is only for a local test relay; real relays use TLS.
        $secure = tg_mail_env('SMTP_SECURE', $port === 465 ? 'ssl' : 'tls');
        $mailer->SMTPSecure  = $secure === 'none' ? '' : $secure;
        $mailer->SMTPAutoTLS = $secure !== 'none';
        $mailer->Timeout    = 15;
        // Envelope sender = the From address, so SPF/DMARC align with the authenticated domain.
        $mailer->Sender     = tg_mail_from_address();
    });
}

// One From address for WordPress and WooCommerce mail, on our own domain.
add_filter('wp_mail_from', fn() => tg_mail_from_address(), 20);
add_filter('wp_mail_from_name', fn() => tg_mail_env('MAIL_FROM_NAME', get_bloginfo('name')), 20);
add_filter('woocommerce_email_from_address', fn() => tg_mail_from_address(), 20);
add_filter('woocommerce_email_from_name', fn() => tg_mail_env('MAIL_FROM_NAME', get_bloginfo('name')), 20);

// Replies go to the support inbox (forwarded by Cloudflare Email Routing).
add_filter('wp_mail', function ($args) {
    $reply = tg_mail_env('MAIL_REPLY_TO', 'support@' . preg_replace('/^www\./', '', (string) wp_parse_url(home_url(), PHP_URL_HOST)));
    $headers = $args['headers'] ?? [];
    if (!is_array($headers)) {
        $headers = $headers === '' ? [] : explode("\n", str_replace("\r\n", "\n", $headers));
    }
    foreach ($headers as $h) {
        if (stripos((string) $h, 'reply-to:') === 0) {
            return $args;
        }
    }
    $headers[] = 'Reply-To: ' . $reply;
    $args['headers'] = $headers;
    return $args;
});

// Log failures to the PHP error log (docker logs) so a broken relay is visible.
add_action('wp_mail_failed', function ($error) {
    error_log('[tilegather-mail] send failed: ' . $error->get_error_message());
});
