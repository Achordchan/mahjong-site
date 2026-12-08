<?php get_header(); ?>
<main id="main" class="site-main">
  <div class="container">
    <?php tg_breadcrumbs(); ?>
    <header class="archive-header">
      <?php if (is_home()) : ?>
        <h1 class="archive-title"><?php echo esc_html(get_the_title(get_option('page_for_posts')) ?: 'Mahjong Guides'); ?></h1>
        <p class="archive-lede">Rules, setup tips and buying guides for American mahjong, written for new and seasoned players.</p>
      <?php elseif (is_search()) : ?>
        <h1 class="archive-title">Results for “<?php echo esc_html(get_search_query()); ?>”</h1>
      <?php else : ?>
        <?php the_archive_title('<h1 class="archive-title">', '</h1>'); the_archive_description('<div class="archive-lede">', '</div>'); ?>
      <?php endif; ?>
    </header>
    <?php if (have_posts()) : ?>
      <div class="post-grid">
        <?php while (have_posts()) : the_post(); get_template_part('template-parts/card', 'post'); endwhile; ?>
      </div>
      <?php the_posts_pagination(['mid_size' => 1, 'prev_text' => 'Previous', 'next_text' => 'Next']); ?>
    <?php else : ?>
      <p>Nothing here yet. Try a search, or <a href="<?php echo esc_url(home_url('/mahjong-mats/')); ?>">browse mahjong mats</a>.</p>
    <?php endif; ?>
  </div>
</main>
<?php get_footer();
