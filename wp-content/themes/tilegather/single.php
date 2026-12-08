<?php get_header(); ?>
<main id="main" class="site-main">
  <?php while (have_posts()) : the_post(); ?>
  <article <?php post_class('article'); ?>>
    <div class="container container--narrow">
      <?php tg_breadcrumbs(); ?>
      <header class="article-header">
        <h1 class="article-title"><?php the_title(); ?></h1>
        <p class="article-meta">
          By <?php the_author(); ?> · Updated <time datetime="<?php echo esc_attr(get_the_modified_date('c')); ?>"><?php echo esc_html(get_the_modified_date()); ?></time>
          · <?php echo esc_html(max(1, (int) round(str_word_count(wp_strip_all_tags(get_the_content())) / 230))); ?> min read
        </p>
      </header>
      <?php if (has_post_thumbnail()) : ?>
        <figure class="article-hero"><?php the_post_thumbnail('large', ['fetchpriority' => 'high', 'loading' => 'eager']); ?></figure>
      <?php endif; ?>
      <div class="prose"><?php the_content(); ?></div>
    </div>
  </article>
  <?php
  $related = new WP_Query(['post_type' => 'post', 'posts_per_page' => 3, 'post__not_in' => [get_the_ID()], 'ignore_sticky_posts' => true]);
  if ($related->have_posts()) : ?>
    <section class="section section--tint">
      <div class="container">
        <h2 class="section-title">More mahjong guides</h2>
        <div class="post-grid"><?php while ($related->have_posts()) : $related->the_post(); get_template_part('template-parts/card', 'post'); endwhile; wp_reset_postdata(); ?></div>
      </div>
    </section>
  <?php endif; endwhile; ?>
</main>
<?php get_footer();
