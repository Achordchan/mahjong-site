<footer class="site-footer">
  <div class="container footer-grid">
    <div class="footer-brand">
      <a class="brand brand--light" href="<?php echo esc_url(home_url('/')); ?>">
        <span class="brand-mark" aria-hidden="true"><?php echo tg_icon('tile'); ?></span>
        <span class="brand-name">Tilegather</span>
      </a>
      <p>Mats, bags and racks made for American mahjong, for every game night at your table.</p>
      <p class="footer-contact">Questions? Email <a href="mailto:support@tilegather.com">support@tilegather.com</a><?php if (tg_chat_enabled()) : ?> or <a href="/contact/" data-open-chat>chat with us</a><?php endif; ?>. We reply within 1 to 2 business days.</p>
    </div>
    <?php
    $cols = ['footer_shop' => 'Shop', 'footer_help' => 'Help', 'footer_learn' => 'Learn'];
    $fallback = [
        'footer_shop'  => [['Mahjong Mats', '/mahjong-mats/'], ['Bags', '/mahjong-bags/'], ['Racks & Pushers', '/mahjong-racks/'], ['Gifts', '/mahjong-gifts/']],
        'footer_help'  => [['Shipping & Returns', '/shipping-returns/'], ['Contact', '/contact/'], ['Track your order', '/my-account/']],
        'footer_learn' => [['Mahjong Guides', '/guides/'], ['About Tilegather', '/about/']],
    ];
    foreach ($cols as $loc => $title) : ?>
      <nav class="footer-col" aria-label="<?php echo esc_attr($title); ?>">
        <h2 class="footer-title"><?php echo esc_html($title); ?></h2>
        <?php if (has_nav_menu($loc)) {
            wp_nav_menu(['theme_location' => $loc, 'container' => false, 'depth' => 1]);
        } else {
            echo '<ul class="menu">';
            foreach ($fallback[$loc] as [$l, $p]) printf('<li><a href="%s">%s</a></li>', esc_url(home_url($p)), esc_html($l));
            echo '</ul>';
        } ?>
      </nav>
    <?php endforeach; ?>
  </div>
  <div class="container footer-bottom">
    <p>&copy; <?php echo esc_html(wp_date('Y')); ?> Tilegather. Not affiliated with the National Mah Jongg League.</p>
    <p><a href="<?php echo esc_url(get_privacy_policy_url()); ?>">Privacy</a> · <a href="<?php echo esc_url(home_url('/terms/')); ?>">Terms</a></p>
  </div>
</footer>
<?php wp_footer(); ?>
</body>
</html>
