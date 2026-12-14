<?php
get_header();
$img = get_template_directory_uri() . '/assets/img/';
$cats = [
    ['mahjong-mats', 'Mahjong Mats', 'Quiet, cushioned play surfaces sized for a four-player table.', 'cat-mats.webp'],
    ['mahjong-bags', 'Mahjong Bags', 'Tote sets, velvet bags and drawstring rack bags that carry the whole game.', 'cat-bags.webp'],
    ['mahjong-racks', 'Racks & Pushers', 'Sturdy two-in-one racks that build and push your wall.', 'cat-racks.webp'],
    ['mahjong-gifts', 'Gifts', 'Ready-to-give sets for the mahj player in your life.', 'cat-gifts.webp'],
];
?>
<main id="main" class="site-main">

  <section class="hero">
    <div class="container hero-grid">
      <div class="hero-copy">
        <p class="eyebrow">American mahjong accessories</p>
        <h1 class="hero-title">Set the table for <em>mahj night</em></h1>
        <p class="hero-lede">Soft, quiet mats, two-in-one racks and printed bags, designed for the American game. Duties included, and shipping is free to the US and Canada on orders over $39.</p>
        <div class="hero-cta">
          <a class="btn btn--lg" href="<?php echo esc_url(home_url('/mahjong-mats/')); ?>">Shop mahjong mats</a>
          <a class="btn btn--ghost btn--lg" href="<?php echo esc_url(home_url('/guides/')); ?>">New to mahjong? Start here</a>
        </div>
      </div>
      <figure class="hero-media">
        <img src="<?php echo esc_url($img . 'hero.webp'); ?>" width="1500" height="1000" alt="A green mahjong mat on a wooden table with four racks and the wall built for play" fetchpriority="high" decoding="async">
      </figure>
    </div>
  </section>

  <section class="trust-bar" aria-label="Why shop with us">
    <div class="container trust-grid">
      <?php foreach (tg_trust_items() as [$icon, $title, $text]) : ?>
        <div class="trust-item"><?php echo tg_icon($icon); ?><div><strong><?php echo esc_html($title); ?></strong><span><?php echo esc_html($text); ?></span></div></div>
      <?php endforeach; ?>
    </div>
  </section>

  <section class="section">
    <div class="container">
      <div class="section-head">
        <h2 class="section-title">Shop by category</h2>
      </div>
      <div class="cat-grid">
        <?php foreach ($cats as [$slug, $name, $blurb, $file]) : ?>
          <a class="cat-card" href="<?php echo esc_url(home_url("/$slug/")); ?>">
            <span class="card-media"><img src="<?php echo esc_url($img . $file); ?>" width="720" height="720" alt="" loading="lazy" decoding="async"></span>
            <span class="cat-card-body"><span class="cat-card-title"><?php echo esc_html($name); ?> <?php echo tg_icon('arrow'); ?></span><span class="cat-card-text"><?php echo esc_html($blurb); ?></span></span>
          </a>
        <?php endforeach; ?>
      </div>
    </div>
  </section>

  <?php if (function_exists('wc_get_products')) :
    $products = wc_get_products(['status' => 'publish', 'limit' => 8, 'orderby' => 'menu_order', 'order' => 'ASC', 'visibility' => 'catalog']);
    if ($products) : ?>
    <section class="section section--tint">
      <div class="container">
        <div class="section-head">
          <h2 class="section-title">Table favorites</h2>
          <a class="link-arrow" href="<?php echo esc_url(wc_get_page_permalink('shop')); ?>">Shop all <?php echo tg_icon('arrow'); ?></a>
        </div>
        <div class="woocommerce">
        <?php
        wc_set_loop_prop('columns', 4);
        woocommerce_product_loop_start();
        foreach ($products as $p) { $GLOBALS['post'] = get_post($p->get_id()); setup_postdata($GLOBALS['post']); wc_get_template_part('content', 'product'); }
        woocommerce_product_loop_end();
        wp_reset_postdata(); wc_reset_loop();
        ?>
        </div>
      </div>
    </section>
  <?php endif; endif; ?>

  <section class="section">
    <div class="container story">
      <figure class="story-media"><img src="<?php echo esc_url($img . 'story.webp'); ?>" width="1000" height="1000" alt="Close-up of mahjong tiles on a cushioned mat" loading="lazy" decoding="async"></figure>
      <div class="story-copy">
        <p class="eyebrow">Made for the American game</p>
        <h2 class="section-title">Quieter tiles, faster walls, a table that looks the part</h2>
        <p>American mahjong is played with 152 tiles, four racks and a lot of shuffling. Our mats are sized to cover a standard card table, with a soft top that softens the clatter and a non-slip base that keeps the wall where you built it.</p>
        <p>Two-in-one racks hold your hand and your wall, and the pusher arm slides the wall to the center without lifting a tile. Tote sets and rack bags keep everything together between games.</p>
        <a class="btn" href="<?php echo esc_url(home_url('/mahjong-racks/')); ?>">See racks &amp; pushers</a>
      </div>
    </div>
  </section>

  <?php $guides = new WP_Query(['post_type' => 'post', 'posts_per_page' => 3, 'ignore_sticky_posts' => true]);
  if ($guides->have_posts()) : ?>
  <section class="section section--tint">
    <div class="container">
      <div class="section-head">
        <h2 class="section-title">Learn the game</h2>
        <a class="link-arrow" href="<?php echo esc_url(home_url('/guides/')); ?>">All guides <?php echo tg_icon('arrow'); ?></a>
      </div>
      <div class="post-grid"><?php while ($guides->have_posts()) : $guides->the_post(); get_template_part('template-parts/card', 'post'); endwhile; wp_reset_postdata(); ?></div>
    </div>
  </section>
  <?php endif; ?>

  <section class="section">
    <div class="container container--narrow">
      <h2 class="section-title center">Questions, answered</h2>
      <div class="faq">
        <details><summary>How long does shipping take?</summary><p>Orders ship within 1–3 business days and usually arrive in 8–15 business days in the US and Canada. You'll get a tracking number by email as soon as your order ships.</p></details>
        <details><summary>Will I pay customs or import fees?</summary><p>No. Duties and import fees are included in the price. Shipping is free on orders of $39 or more and $5.99 on smaller orders.</p></details>
        <details><summary>What size mat do I need?</summary><p>Most card tables are 34 to 36 inches square. A mat of about 31 inches (80 cm) square covers the playing area and leaves the table edge free for racks.</p></details>
        <details><summary>Do your racks fit American mahjong tiles?</summary><p>Yes. Our racks are 17.5 inches long, the standard length for a 19-stack wall of American tiles. The two-in-one sets also have a pusher arm built in.</p></details>
        <details><summary>Can I return something?</summary><p>Yes, within 30 days of delivery. See our <a href="<?php echo esc_url(home_url('/shipping-returns/')); ?>">shipping &amp; returns policy</a> for details.</p></details>
      </div>
    </div>
  </section>

</main>
<?php get_footer();
