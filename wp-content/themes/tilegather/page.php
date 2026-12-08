<?php get_header(); ?>
<main id="main" class="site-main">
  <?php while (have_posts()) : the_post();
    $is_wc = function_exists('is_cart') && (is_cart() || is_checkout() || is_account_page()); ?>
  <div class="container <?php echo $is_wc ? '' : 'container--narrow'; ?>">
    <?php if (!$is_wc) tg_breadcrumbs(); ?>
    <header class="page-header"><h1 class="page-title"><?php the_title(); ?></h1></header>
    <div class="<?php echo $is_wc ? 'wc-page' : 'prose'; ?>"><?php the_content(); ?></div>
  </div>
  <?php endwhile; ?>
</main>
<?php get_footer();
