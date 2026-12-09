<article <?php post_class('post-card'); ?>>
  <a class="post-card-link" href="<?php the_permalink(); ?>">
    <span class="card-media">
      <?php if (has_post_thumbnail()) the_post_thumbnail('tg-card', (in_the_loop() && $GLOBALS['wp_query']->current_post === 0 && !is_paged()) ? ['loading' => 'eager', 'fetchpriority' => 'high'] : ['loading' => 'lazy']); else echo '<span class="card-placeholder">' . tg_icon('tile') . '</span>'; ?>
    </span>
    <span class="post-card-body">
      <span class="eyebrow"><?php echo esc_html(get_the_category()[0]->name ?? 'Guide'); ?></span>
      <h2 class="post-card-title"><?php the_title(); ?></h2>
      <span class="post-card-excerpt"><?php echo esc_html(get_the_excerpt()); ?></span>
    </span>
  </a>
</article>
