/* Fluxgate's shared, browser-only navigation. */
(function () {
  'use strict';
  if (window.top !== window.self || window.__fgNavLoaded) return;
  window.__fgNavLoaded = true;
  var D = document, R = D.documentElement, mounted = false, appPage = false;
  var path = location.pathname;
  if (path !== '/' && path !== '/models.html' && path !== '/docs.html') { try { if (localStorage.getItem('i18nextLng') === null) localStorage.setItem('i18nextLng', 'zhCN'); } catch (e) {} }
  var links = [['\u9996\u9875', '/'], ['\u6a21\u578b\u5e7f\u573a', '/models.html'], ['\u6587\u6863', '/docs.html'], ['\u4e0b\u8f7d\u5ba2\u6237\u7aef', '/#download'], ['\u63a7\u5236\u53f0', '/dashboard']];
  var icons = {
    menu: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 7h16M4 12h16M4 17h16"/></svg>',
    side: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5h15M4 12h15M4 19h15M4 5v14"/></svg>',
    sun: '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M4.93 19.07l1.41-1.41M17.66 6.34l1.41-1.41"/></svg>'
  };
  var CSS = ':root{--app-header-height:56px!important}.fg-nav{position:sticky;top:0;z-index:2147483000;height:56px;background:var(--fg-bg,#faf9f5);border-bottom:1px solid var(--fg-line,rgba(20,20,19,.1));color:var(--fg-text,#141413);font:14px/1.35 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei","Segoe UI",sans-serif}.fg-nav.fg-nav-spa{position:fixed;left:0;right:0}.fg-nav-inner{height:56px;max-width:1180px;margin:auto;padding:0 28px;display:flex;align-items:center;gap:18px}.fg-nav a{color:inherit;text-decoration:none}.fg-nav-brand{display:inline-flex;align-items:center;gap:9px;flex:none;font:600 19px/1 "Noto Serif SC","Songti SC",Georgia,serif}.fg-nav-brand img{width:28px;height:28px}.fg-nav-links{display:flex;gap:4px}.fg-nav-links a,.fg-nav-panel a{padding:7px 9px;border-radius:8px;white-space:nowrap;color:var(--fg-muted,#5e5d59)}.fg-nav-links a:hover,.fg-nav-links a[aria-current="page"],.fg-nav-panel a:hover,.fg-nav-panel a[aria-current="page"]{color:var(--fg-text,#141413);background:var(--fg-surface,#f0eee6)}.fg-nav-spacer{flex:1}.fg-nav-actions,.fg-nav-auth{display:flex;align-items:center;gap:8px;flex:none}.fg-nav-icon{width:32px;height:32px;padding:0;border:0;border-radius:9px;background:transparent;color:inherit;display:inline-flex;align-items:center;justify-content:center;cursor:pointer}.fg-nav-icon:hover{background:var(--fg-surface,#f0eee6)}.fg-nav-icon svg{width:18px;height:18px;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round}.fg-nav-side,.fg-nav-mobile{display:none}.fg-nav-spa .fg-nav-side{display:inline-flex}.fg-nav-auth>a{white-space:nowrap}.fg-nav-auth>a:last-child{padding:7px 11px;border-radius:9px;background:var(--fg-accent,#c96442);color:#fff}.fg-nav-panel{display:none}html[data-theme="dark"] .fg-nav,html.dark .fg-nav{--fg-bg:#1f1e1b;--fg-text:#f5f4ee;--fg-muted:#b0aea5;--fg-surface:#2b2925;--fg-line:rgba(245,244,238,.12);--fg-accent:#e08a6b}[data-slot="sidebar-wrapper"]{--app-header-height:56px!important}[data-slot="sidebar-wrapper"]>header,#root header.fixed{visibility:hidden!important}#root footer,#root a[href*="github.com/QuantumNous"],#root a[href*="docs.newapi.pro"]{display:none!important}#root .relative.grid.h-svh>a[href="/"]:first-child{display:none!important}body.fg-nav-public #root{padding-top:56px!important}@media(max-width:760px){.fg-nav-inner{padding:0 10px;gap:5px}.fg-nav-brand{font-size:17px}.fg-nav-brand img{width:25px;height:25px}.fg-nav-links{display:none}.fg-nav-mobile{display:inline-flex}.fg-nav-actions{gap:2px}.fg-nav-auth{gap:4px}.fg-nav-auth>a:first-child{font-size:13px}.fg-nav-auth>a:last-child{padding:6px 8px;font-size:13px}.fg-nav-auth .fga-uname{display:none}.fg-nav-panel{display:flex;flex-direction:column;gap:2px;position:absolute;top:57px;left:8px;right:8px;padding:8px;border:1px solid var(--fg-line,rgba(20,20,19,.1));border-radius:12px;background:var(--fg-bg,#faf9f5);box-shadow:0 18px 42px -24px rgba(20,20,19,.45);opacity:0;visibility:hidden;transform:translateY(-7px);transition:.18s}.fg-nav-panel a{display:flex;align-items:center;width:100%;min-height:44px;padding:10px 12px;text-align:left;white-space:normal}.fg-nav-panel a+a{border-top:1px solid var(--fg-line,rgba(20,20,19,.1))}.fg-nav-panel.is-open{opacity:1;visibility:visible;transform:none}.fg-nav-icon{width:44px;height:44px;border-radius:11px}.fg-nav-brand{min-height:44px}.fg-nav .fga-ubtn{min-height:44px}}@media(max-width:350px){.fg-nav-brand b,.fg-nav-auth>a:first-child{display:none}.fg-nav-inner{padding:0 6px}.fg-nav-icon{width:40px}}@media(prefers-reduced-motion:reduce){.fg-nav,.fg-nav *{transition:none!important}}';
  CSS += '.fg-nav.is-scrolled{background:color-mix(in srgb,var(--fg-bg,#faf9f5) 86%,transparent);-webkit-backdrop-filter:blur(14px);backdrop-filter:blur(14px);box-shadow:0 8px 28px -21px rgba(20,20,19,.55)}';
  CSS += '.fg-nav{z-index:60}.fg-nav.fg-nav-spa{z-index:45}.fg-nav-spa .fg-nav-side{display:none}.fg-nav-spa.has-sidebar .fg-nav-side{display:inline-flex}';
  // Phones: when the console sidebar carries the site links (the SPA sets data-fg-site-nav-in-sidebar on <body>),
  // the sidebar button is the only menu and the separate site-navigation button is hidden. It must not shrink below 44px.
  CSS += '@media(max-width:760px){.fg-nav-spa.has-site-sidebar .fg-nav-mobile,.fg-nav-spa.has-site-sidebar .fg-nav-panel{display:none}.fg-nav-spa.has-sidebar .fg-nav-side{flex:none}}';
  // 761-767px: the header keeps its desktop links, but the console sidebar is already a drawer (the SPA docks it
  // from 768px). Give the drawer button the same 44px tap target it has on phones; flex:none keeps the inline links
  // from squeezing it below 44px wide (it shrank to 18-34px there before). The row has no other shrinkable item, so
  // a tighter inner padding and gap give back the width the button no longer absorbs.
  CSS += '@media(min-width:761px) and (max-width:767px){.fg-nav-spa.has-sidebar .fg-nav-side{flex:none;width:44px;height:44px;border-radius:11px}.fg-nav-spa.has-sidebar .fg-nav-inner{padding:0 12px;gap:10px}}';
  function style() { var s = D.createElement('style'); s.id = 'fg-nav-style'; s.textContent = CSS; (D.head || R).appendChild(s); }
  function current(href) { var p = location.pathname; return (href === '/' && p === '/') || (href === '/models.html' && p === '/models.html') || (href === '/docs.html' && p === '/docs.html') || (href === '/dashboard' && p !== '/' && p !== '/models.html' && p !== '/docs.html'); }
  function anchors(cls) { return links.map(function (x) { return '<a class="' + cls + '" href="' + x[1] + '"' + (current(x[1]) ? ' aria-current="page"' : '') + '>' + x[0] + '</a>'; }).join(''); }
  function themeTitle(mode) { return mode === 'light' ? '浅色' : mode === 'dark' ? '深色' : '跟随系统'; }
  function mode() { try { return localStorage.getItem('fluxgate-theme') || 'system'; } catch (e) { return 'system'; } }
  function applyTheme(m) { var actual = m === 'system' ? (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light') : m; R.dataset.theme = actual; R.dataset.themePref = m; D.querySelectorAll('model-plaza').forEach(function (p) { p.setAttribute('theme', actual); }); }
  function cycle() { var old = mode(), next = old === 'light' ? 'dark' : old === 'dark' ? 'system' : 'light'; try { localStorage.setItem('fluxgate-theme', next); localStorage.setItem('newapi:theme:v1:mode', next); } catch (e) {} if (appPage) location.reload(); else { applyTheme(next); updateTheme(); } }
  function updateTheme() { var b = D.querySelector('.fg-nav-theme'); if (b) { var t = themeTitle(mode()); b.title = b.setAttribute('aria-label', '外观：' + t + '（点击切换）') || t; } }
  function toggleSidebar() { var b = D.querySelector('[data-sidebar="trigger"]'); if (b) b.click(); }
  function mount() {
    if (mounted || !D.body) return; mounted = true; style();
    var host = D.getElementById('fg-nav');
    appPage = !host;
    var nav = D.createElement('header'); nav.className = 'fg-nav' + (appPage ? ' fg-nav-spa' : ''); nav.setAttribute('role', 'banner');
    nav.innerHTML = '<div class="fg-nav-inner"><button class="fg-nav-icon fg-nav-side" type="button" aria-label="打开侧边栏">' + icons.side + '</button><a class="fg-nav-brand" href="/" aria-label="Fluxgate 首页"><img src="/brand/logo.svg?v=2" alt=""><b>Fluxgate</b></a><nav class="fg-nav-links" aria-label="主导航">' + anchors('fg-nav-link') + '</nav><span class="fg-nav-spacer"></span><div class="fg-nav-actions"><button class="fg-nav-icon fg-nav-mobile" type="button" aria-label="打开导航" aria-expanded="false">' + icons.menu + '</button><button class="fg-nav-icon fg-nav-theme" type="button">' + icons.sun + '</button><span class="fg-nav-auth" data-fg-auth-slot><a href="/login">登录</a><a href="/sign-up">注册</a></span></div></div><nav class="fg-nav-panel" aria-label="移动导航">' + anchors('fg-nav-mobile-link') + '</nav>';
    if (host) host.replaceWith(nav); else D.body.appendChild(nav);
    if (!appPage && !host) D.body.classList.add('fg-nav-public');
    if (appPage) R.style.setProperty('--app-header-height', '56px', 'important');
    nav.querySelector('.fg-nav-theme').addEventListener('click', cycle); updateTheme();
    var side = nav.querySelector('.fg-nav-side');
    if (side) side.addEventListener('click', toggleSidebar);
    function syncSpaChrome() {
      if (!appPage) return;
      var sidebarPage = !!D.querySelector('[data-slot="sidebar-wrapper"]');
      nav.classList.toggle('has-sidebar', sidebarPage);
      var siteInSidebar = sidebarPage && D.body.hasAttribute('data-fg-site-nav-in-sidebar');
      nav.classList.toggle('has-site-sidebar', siteInSidebar);
      if (side) side.setAttribute('aria-label', siteInSidebar && narrow.matches ? '打开菜单' : '打开侧边栏');
      D.body.classList.toggle('fg-nav-public', !sidebarPage);
      nav.querySelectorAll('.fg-nav-link[href="/dashboard"],.fg-nav-mobile-link[href="/dashboard"]').forEach(function (a) { if (sidebarPage && current('/dashboard')) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current'); });
    }
    var narrow = matchMedia('(max-width: 760px)');
    if (appPage) { syncSpaChrome(); new MutationObserver(syncSpaChrome).observe(D.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['data-fg-site-nav-in-sidebar'] }); narrow.addEventListener('change', syncSpaChrome); }
    var mobile = nav.querySelector('.fg-nav-mobile'), panel = nav.querySelector('.fg-nav-panel');
    mobile.addEventListener('click', function () { var on = panel.classList.toggle('is-open'); mobile.setAttribute('aria-expanded', String(on)); });
    D.addEventListener('click', function (e) { if (!nav.contains(e.target)) { panel.classList.remove('is-open'); mobile.setAttribute('aria-expanded', 'false'); } });
    window.addEventListener('scroll', function () { nav.classList.toggle('is-scrolled', window.scrollY > 8); }, { passive: true });
    window.FluxgateNav = { slot: nav.querySelector('[data-fg-auth-slot]') }; D.dispatchEvent(new Event('fg-nav-ready'));
    routeWatch();
  }
  function redirected(path) { if (path === '/') return '/'; if (path === '/pricing' || path.indexOf('/pricing/') === 0) return '/models.html'; if (path === '/rankings' || path === '/about') return '/'; if (path === '/console/topup') return '/wallet'; if (path === '/console' || path.indexOf('/console/') === 0) return '/dashboard'; return ''; }
  function redirect(url, replace) { var to = redirected(url.pathname); if (to) { (replace ? location.replace : location.assign).call(location, to + url.search + url.hash); return true; } return false; }
  function routeWatch() {
    if (!appPage) return;
    window.addEventListener('click', function (e) { if (e.defaultPrevented || e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return; var a = e.target.closest && e.target.closest('a[href]'); if (!a) return; var u; try { u = new URL(a.href, location.href); } catch (_) { return; } if (u.origin === location.origin && redirected(u.pathname)) { e.preventDefault(); e.stopImmediatePropagation(); redirect(u); } }, true);
    ['pushState', 'replaceState'].forEach(function (k) { var old = history[k]; history[k] = function (s, t, u) { var next = u == null ? new URL(location.href) : new URL(u, location.href); if (redirected(next.pathname)) { redirect(next, k === 'replaceState'); return; } return old.apply(history, arguments); }; });
    window.addEventListener('popstate', function () { redirect(new URL(location.href), true); });
  }
  if (D.readyState === 'loading') D.addEventListener('DOMContentLoaded', mount); else mount();
})();
