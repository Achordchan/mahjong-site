<?php
get_header();
$img = get_template_directory_uri() . '/assets/img/';
$hol = tg_holiday() ? tg_holiday_copy() : null;
$cats = [
    ['mahjong-mats', 'Mahjong Mats', 'Quiet, cushioned play surfaces sized for a four-player table.', 'cat-mats.webp'],
    ['mahjong-bags', 'Mahjong Bags', 'Tote sets, velvet bags and drawstring rack bags that carry the whole game.', 'cat-bags.webp'],
    ['mahjong-racks', 'Racks & Pushers', 'Sturdy two-in-one racks that build and push your wall.', 'cat-racks.webp'],
    ['mahjong-gifts', 'Gifts', 'Ready-to-give sets for the mahj player in your life.', 'cat-gifts.webp'],
];
if ($hol && tg_holiday_phase() === 'christmas') {
    $gift_lines = ['For the friend who always hosts.', 'For the one who brings everything.', 'For the regulars at the table.', 'Little extras for your mahj friends.'];
    foreach ($cats as $i => $c) $cats[$i][2] = $gift_lines[$i];
}
?>
<main id="main" class="site-main">

  <?php if ($hol) : ?>
  <section class="hero hero--holiday">
    <div class="container hero-grid">
      <div class="hero-copy">
        <?php if (tg_holiday_phase() === 'christmas') echo tg_holiday_garland('light', 'tg-garland--hero'); ?>
        <p class="eyebrow"><?php echo esc_html($hol['eyebrow']); ?></p>
        <h1 class="hero-title"><?php echo wp_kses_post($hol['title']); ?></h1>
        <p class="hero-lede"><?php echo esc_html($hol['lede']); ?></p>
        <div class="hero-cta">
          <a class="btn btn--lg" href="<?php echo esc_url($hol['cta_url']); ?>"><?php echo esc_html($hol['cta']); ?></a>
          <a class="btn btn--ghost btn--lg" href="<?php echo esc_url($hol['cta2_url']); ?>"<?php echo str_ends_with($hol['cta2_url'], '.pdf') ? ' target="_blank" rel="noopener"' : ''; ?>><?php echo esc_html($hol['cta2']); ?></a>
        </div>
      </div>
      <figure class="hero-media">
        <img src="<?php echo esc_url($img . 'hero-holiday.webp'); ?>" width="1500" height="1000" alt="Illustration: a mahjong table set for an evening with friends in a living room with evergreen, candles and warm holiday lights" fetchpriority="high" decoding="async">
        <figcaption class="hero-caption">AI-generated illustration</figcaption>
      </figure>
    </div>
  </section>
  <?php else : ?>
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

  <?php endif; ?>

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
        <h2 class="section-title"><?php echo esc_html($hol['cats_title'] ?? 'Shop by category'); ?></h2>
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
          <h2 class="section-title"><?php echo esc_html($hol['picks_title'] ?? 'Table favorites'); ?></h2>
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

  <?php if ($hol && tg_holiday_phase() === 'christmas') : ?>
  <section class="section holiday-note-wrap">
    <div class="container">
      <div class="holiday-note">
        <?php echo tg_holiday_garland('dark', 'tg-garland--corner tg-garland--tl'); ?>
        <?php echo tg_holiday_garland('dark', 'tg-garland--corner tg-garland--br'); ?>
        <div class="holiday-note__copy">
          
          <p class="eyebrow">A Christmas invitation</p>
          <h2 class="section-title">Save them a seat at <em>mahj night</em></h2>
          <p>Print a little invitation to give on Christmas Day. Write what you picked out and what you’ll bring to the table. Their gift is expected to arrive in January, so you can pick a night together once it’s here.</p>
          <div class="holiday-note__cta">
            <a class="btn btn--lg" href="<?php echo esc_url(tg_holiday_note_url()); ?>" target="_blank" rel="noopener">Download free invitation (PDF)</a>
            <span class="holiday-note__fine">Free to print · two per US Letter page · no email needed</span>
          </div>
        </div>
        <a class="holiday-note__media" href="<?php echo esc_url(tg_holiday_note_url()); ?>" target="_blank" rel="noopener" aria-label="Open the printable invitation">
          <img src="<?php echo esc_url(tg_holiday_note_preview()); ?>" width="1100" height="685" alt="The printable Tilegather invitation: Save me a seat at mahj night, with lines for a name, the gift and a note" loading="lazy" decoding="async">
        </a>
      </div>
    </div>
  </section>
  <?php endif; ?>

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
        <?php if ($hol) : ?>
        <details open><summary><?php echo tg_holiday_phase() === 'christmas' ? 'Can I still give it for Christmas?' : 'When will my order arrive?'; ?></summary><p><?php if (tg_holiday_phase() === 'christmas') : ?>Yes: <a href="<?php echo esc_url(tg_holiday_note_url()); ?>" target="_blank" rel="noopener">print our free invitation</a> and give it on Christmas Day. The order itself is expected to arrive in January. It ships within 1–3 business days and takes about 8–15 business days to reach the US and Canada, with tracking by email.<?php else : ?>Orders placed now are expected to arrive in January. They ship within 1–3 business days and take about 8–15 business days to reach the US and Canada, with tracking by email.<?php endif; ?></p></details>
        <?php endif; ?>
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
