(() => {
  const toggle = document.querySelector('.nav-toggle');
  const nav = document.getElementById('site-nav');
  if (toggle && nav) {
    toggle.addEventListener('click', () => {
      const open = toggle.getAttribute('aria-expanded') === 'true';
      toggle.setAttribute('aria-expanded', String(!open));
      document.body.classList.toggle('nav-open', !open);
    });
  }
  const st = document.querySelector('[data-search-toggle]');
  const panel = document.querySelector('.search-panel');
  if (st && panel) {
    st.addEventListener('click', (e) => {
      e.preventDefault();
      panel.hidden = !panel.hidden;
      if (!panel.hidden) panel.querySelector('input[type=search]')?.focus();
    });
  }
})();
