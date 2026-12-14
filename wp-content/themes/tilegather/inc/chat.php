<?php
/**
 * Live chat (tawk.to). Free; the owner answers from the tawk.to phone app.
 *
 * Set TG_TAWK_PROPERTY and TG_TAWK_WIDGET from the chat's Direct Chat Link
 * (https://tawk.to/chat/<property>/<widget>). Both are public IDs, not secrets.
 * Left empty, nothing is output.
 */
const TG_TAWK_PROPERTY = '';
const TG_TAWK_WIDGET   = '';

function tg_chat_enabled(): bool {
    return TG_TAWK_PROPERTY !== '' && TG_TAWK_WIDGET !== '';
}

// Load the widget only after the first interaction or 6 seconds, so it does
// not slow down the first paint (Core Web Vitals) on product and guide pages.
add_action('wp_footer', function () {
    if (!tg_chat_enabled() || is_admin()) {
        return;
    }
    $src = sprintf('https://embed.tawk.to/%s/%s', rawurlencode(TG_TAWK_PROPERTY), rawurlencode(TG_TAWK_WIDGET));
    ?>
<script>
(function () {
  var loaded = false;
  function load() {
    if (loaded) return; loaded = true;
    window.Tawk_API = window.Tawk_API || {}; window.Tawk_LoadStart = new Date();
    var s = document.createElement('script');
    s.async = true; s.src = <?php echo wp_json_encode($src); ?>; s.charset = 'UTF-8';
    s.setAttribute('crossorigin', '*');
    document.body.appendChild(s);
  }
  ['scroll', 'pointerdown', 'keydown', 'touchstart'].forEach(function (e) {
    window.addEventListener(e, load, { once: true, passive: true });
  });
  setTimeout(load, 6000);
  document.addEventListener('click', function (e) {
    var a = e.target.closest && e.target.closest('[data-open-chat]');
    if (!a) return;
    e.preventDefault(); load();
    (function open(n) {
      if (window.Tawk_API && typeof window.Tawk_API.maximize === 'function') { window.Tawk_API.maximize(); }
      else if (n > 0) { setTimeout(function () { open(n - 1); }, 300); }
    })(30);
  });
})();
</script>
    <?php
}, 50);
