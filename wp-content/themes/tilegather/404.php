<?php get_header(); ?>
<main id="main" class="site-main">
  <div class="container container--narrow center">
    <p class="eyebrow">404</p>
    <h1 class="page-title">That tile isn't in the wall</h1>
    <p>The page you were looking for has moved or never existed.</p>
    <?php get_search_form(); ?>
    <p><a class="btn" href="<?php echo esc_url(home_url('/mahjong-mats/')); ?>">Shop mahjong mats</a></p>
  </div>
</main>
<?php get_footer();
