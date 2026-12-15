<!doctype html>
<html <?php language_attributes(); ?>>
<head>
<meta charset="<?php bloginfo('charset'); ?>">
<meta name="viewport" content="width=device-width, initial-scale=1">
<?php wp_head(); ?>
</head>
<body <?php body_class(); ?>>
<?php wp_body_open(); ?>
<a class="skip-link" href="#main">Skip to content</a>
<?php if (tg_holiday()) : $tgh = tg_holiday_copy(); ?>
<div class="announce announce--holiday"><?php echo wp_kses_post($tgh['announce']); ?></div>
<?php else : ?>
<div class="announce">Free shipping over $39 · US &amp; Canada · duties paid</div>
<?php endif; ?>
<header class="site-header">
  <div class="container header-inner">
    <button class="icon-btn nav-toggle" aria-controls="site-nav" aria-expanded="false" aria-label="Open menu"><?php echo tg_icon('menu'); ?></button>
    <a class="brand" href="<?php echo esc_url(home_url('/')); ?>" rel="home">
      <?php if (has_custom_logo()) : the_custom_logo(); else : ?>
        <span class="brand-mark" aria-hidden="true"><?php echo tg_icon('tile'); ?></span>
        <span class="brand-name">Tilegather</span>
      <?php endif; ?>
    </a>
    <nav id="site-nav" class="site-nav" aria-label="Primary">
      <?php wp_nav_menu(['theme_location' => 'primary', 'container' => false, 'fallback_cb' => 'tg_fallback_menu', 'depth' => 2]); ?>
    </nav>
    <div class="header-actions">
      <a class="icon-btn" href="<?php echo esc_url(home_url('/?s=&post_type=product')); ?>" data-search-toggle aria-label="Search"><?php echo tg_icon('search'); ?></a>
      <?php if (function_exists('wc_get_cart_url')) : ?>
        <a class="icon-btn" href="<?php echo esc_url(wc_get_page_permalink('myaccount')); ?>" aria-label="Account"><?php echo tg_icon('user'); ?></a>
        <a class="icon-btn cart-link" href="<?php echo esc_url(wc_get_cart_url()); ?>" aria-label="Cart"><?php echo tg_icon('cart'); ?><?php echo tg_cart_count_html(); ?></a>
      <?php endif; ?>
    </div>
  </div>
  <div class="search-panel" hidden>
    <div class="container"><?php get_search_form(); ?></div>
  </div>
</header>
