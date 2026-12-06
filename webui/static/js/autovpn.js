/* Copyright (c) 2026 Eng. Abdelrahman Rabie. All rights reserved. */
(() => {
  'use strict';
  const root = document.documentElement;
  const updateThemeButtons = () => {
    const label = `Switch to ${root.dataset.theme === 'dark' ? 'light' : 'dark'} mode`;
    document.querySelectorAll('[data-theme-toggle]').forEach(button => {
      button.setAttribute('aria-label', label);
      button.title = label;
      const text = button.querySelector('[data-theme-label]');
      if (text) text.textContent = label;
    });
  };
  document.querySelectorAll('[data-theme-toggle]').forEach(button => {
    button.addEventListener('click', () => {
      const theme = root.dataset.theme === 'dark' ? 'light' : 'dark';
      document.cookie = `autovpn_theme=${theme}; path=/; max-age=31536000; SameSite=Lax`;
      root.dataset.theme = theme;
      updateThemeButtons();
    });
  });
  updateThemeButtons();

  // One same-origin request to the existing Flask Usage route. Never estimate.
  const traffic = document.querySelector('[data-traffic-source]');
  if (traffic) {
    const total = traffic.querySelector('[data-traffic-total]');
    const caption = traffic.querySelector('[data-traffic-caption]');
    const description = document.querySelector('[data-traffic-description]');
    const controller = new AbortController();
    const timeout = window.setTimeout(() => controller.abort(), 10000);
    fetch(traffic.dataset.trafficSource, { credentials: 'same-origin', signal: controller.signal })
      .then(response => { if (!response.ok) throw new Error('Usage unavailable'); return response.text(); })
      .then(html => {
        const summary = new DOMParser().parseFromString(html, 'text/html').querySelector('[data-usage-summary]');
        if (!summary) throw new Error('No measured summary');
        const gb = Number(summary.dataset.measuredGb);
        const users = Number(summary.dataset.measuredUsers);
        const all = Number(summary.dataset.totalUsers);
        if (![gb, users, all].every(Number.isFinite) || gb < 0 || users < 0 || users > all) throw new Error('Invalid summary');
        if (total) { total.textContent = users ? gb.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : 'n/a'; }
        if (caption) caption.textContent = users ? `${users} of ${all} users measured` : 'No measured counters available';
        if (description && users) description.textContent = `Measured consumption across ${users} users. Collection runs every 5 minutes. Unavailable counters are excluded, never estimated.`;
      })
      .catch(() => { if (caption) caption.textContent = 'View measured traffic on Usage'; })
      .finally(() => window.clearTimeout(timeout));
  }

  const sidebar = document.querySelector('#sidebar');
  const navToggle = document.querySelector('[data-nav-toggle]');
  const backdrop = document.querySelector('[data-nav-close]');
  const setNav = open => {
    document.body.classList.toggle('nav-open', open);
    if (navToggle) {
      navToggle.setAttribute('aria-expanded', String(open));
      navToggle.setAttribute('aria-label', open ? 'Close navigation' : 'Open navigation');
    }
    if (backdrop) backdrop.hidden = !open;
    if (sidebar && window.innerWidth <= 760) sidebar.inert = !open;
    if (open && sidebar) sidebar.querySelector('a')?.focus();
  };
  if (navToggle) navToggle.addEventListener('click', () => setNav(!document.body.classList.contains('nav-open')));
  if (backdrop) backdrop.addEventListener('click', () => { setNav(false); navToggle?.focus(); });
  sidebar?.querySelectorAll('.nav-link').forEach(link => link.addEventListener('click', () => {
    if (window.innerWidth <= 760) { setNav(false); navToggle?.focus(); }
  }));
  const syncNav = () => {
    if (window.innerWidth > 760) { setNav(false); if (sidebar) sidebar.inert = false; }
    else if (sidebar) sidebar.inert = !document.body.classList.contains('nav-open');
  };
  window.addEventListener('resize', syncNav);
  syncNav();
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && document.body.classList.contains('nav-open')) { setNav(false); navToggle?.focus(); }
    if (event.key === 'Tab' && document.body.classList.contains('nav-open') && sidebar) {
      const focusable = [...sidebar.querySelectorAll('a, button')].filter(el => !el.disabled);
      const first = focusable[0];
      const last = focusable[focusable.length - 1];
      if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last?.focus(); }
      else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first?.focus(); }
    }
  });

  document.querySelectorAll('[data-dismiss-flash]').forEach(button => button.addEventListener('click', () => button.closest('.flash')?.remove()));
  document.querySelectorAll('[data-password-toggle]').forEach(button => {
    button.addEventListener('click', () => {
      const input = document.getElementById(button.dataset.passwordToggle);
      if (!input) return;
      const show = input.type === 'password';
      input.type = show ? 'text' : 'password';
      button.textContent = show ? 'Hide' : 'Show';
      button.setAttribute('aria-pressed', String(show));
    });
  });
  document.querySelectorAll('[data-open-details]').forEach(button => {
    button.addEventListener('click', () => {
      const details = document.getElementById(button.dataset.openDetails);
      if (!details) return;
      details.open = true;
      details.scrollIntoView({ behavior: 'smooth', block: 'start' });
      details.querySelector('input, select')?.focus({ preventScroll: true });
    });
  });
  if (location.hash === '#create-users') {
    const create = document.getElementById('create-users');
    if (create) create.open = true;
  }

  document.querySelectorAll('[data-table-filter]').forEach(container => {
    const search = container.querySelector('[data-search]');
    const filter = container.querySelector('[data-filter]');
    const rows = [...container.querySelectorAll('tbody tr[data-search-row]')];
    const noResults = container.querySelector('[data-no-results]');
    const counter = container.querySelector('[data-visible-count]');
    const applyFilter = () => {
      const query = (search?.value || '').trim().toLowerCase();
      const chosen = filter?.value || '';
      let visible = 0;
      rows.forEach(row => {
        const match = (!query || (row.dataset.searchRow || '').toLowerCase().includes(query)) && (!chosen || row.dataset.filterValue === chosen);
        row.hidden = !match;
        if (match) visible += 1;
      });
      if (noResults) noResults.hidden = visible !== 0 || rows.length === 0;
      if (counter) counter.textContent = String(visible);
    };
    search?.addEventListener('input', applyFilter);
    filter?.addEventListener('change', applyFilter);
    applyFilter();
  });

  const views = [...document.querySelectorAll('[data-view]')];
  const applyView = () => {
    if (!views.length) return;
    const chosen = location.hash === '#settings' ? 'settings' : 'tools';
    views.forEach(view => { view.hidden = view.dataset.view !== chosen; });
    document.querySelectorAll('[data-view-link], [data-nav-view]').forEach(link => {
      const current = (link.dataset.viewLink || link.dataset.navView) === chosen;
      link.classList.toggle('active', current);
      if (current) link.setAttribute('aria-current', 'page');
      else link.removeAttribute('aria-current');
    });
    const label = document.querySelector('[data-page-label]');
    if (label) label.textContent = chosen === 'settings' ? 'Settings' : 'Tools';
  };
  window.addEventListener('hashchange', applyView);
  applyView();

  document.querySelectorAll('form[method="post"]').forEach(form => {
    form.addEventListener('submit', event => {
      let message = form.dataset.confirm;
      if (form.dataset.serviceToggle !== undefined) {
        const service = form.elements.namedItem('service')?.value;
        const action = form.elements.namedItem('action')?.value;
        message = service === 'autovpn-webui' && action === 'disable'
          ? 'Disable the web panel itself? It will not start again at boot. You will need SSH access to enable it.'
          : `${action === 'disable' ? 'Disable' : 'Enable'} ${service} at boot?`;
      }
      if (message && !window.confirm(message)) { event.preventDefault(); return; }
      const file = form.querySelector('input[name="backup_file"]')?.files?.[0];
      if (file && file.size > 100 * 1024 * 1024) { event.preventDefault(); window.alert('Backup file is too large. The maximum file size is 100 MB.'); return; }
      // Keep submit controls enabled: their name/value may be part of Flask's contract.
      // Actual success/error feedback always comes from the server after redirect.
      const button = event.submitter;
      if (button) { button.setAttribute('aria-busy', 'true'); button.classList.add('is-submitting'); }
      if (views.length) {
        try { sessionStorage.setItem('autovpn_tools_return', location.hash === '#settings' ? '#settings' : '#tools'); } catch (_) { /* Optional tab memory. */ }
      }
    });
  });
  if (views.length && !location.hash) {
    try {
      const returnTab = sessionStorage.getItem('autovpn_tools_return');
      if (returnTab) { sessionStorage.removeItem('autovpn_tools_return'); history.replaceState(null, '', returnTab); applyView(); }
    } catch (_) { /* Storage restrictions must not affect server forms. */ }
  }
})();
