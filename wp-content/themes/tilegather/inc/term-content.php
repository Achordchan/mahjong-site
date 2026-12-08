<?php
defined('ABSPATH') || exit;

/**
 * Long-form SEO content shown below the product grid on category pages.
 * Stored as term meta "tg_bottom_content" (HTML). Editable in Products → Categories.
 */
function tg_term_bottom_content(int $term_id): string {
    $html = (string) get_term_meta($term_id, 'tg_bottom_content', true);
    return $html ? wp_kses_post(wpautop($html)) : '';
}

add_action('product_cat_edit_form_fields', function ($term) {
    $v = (string) get_term_meta($term->term_id, 'tg_bottom_content', true);
    echo '<tr class="form-field"><th scope="row"><label for="tg_bottom_content">Content below products</label></th><td>';
    wp_editor($v, 'tg_bottom_content', ['textarea_rows' => 14, 'media_buttons' => true]);
    echo '<p class="description">Buying guide and FAQ shown under the product grid (first page only).</p></td></tr>';
});
add_action('edited_product_cat', function ($term_id) {
    if (isset($_POST['tg_bottom_content']) && current_user_can('manage_product_terms')) {
        update_term_meta($term_id, 'tg_bottom_content', wp_kses_post(wp_unslash($_POST['tg_bottom_content'])));
    }
});
