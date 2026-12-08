<form role="search" method="get" class="search-form" action="<?php echo esc_url(home_url('/')); ?>">
  <label class="screen-reader-text" for="s-<?php echo esc_attr(wp_unique_id()); ?>">Search</label>
  <input type="search" id="s-<?php echo esc_attr(wp_unique_id()); ?>" name="s" placeholder="Search mats, bags, racks, guides…" value="<?php echo esc_attr(get_search_query()); ?>">
  <button type="submit" class="btn">Search</button>
</form>
