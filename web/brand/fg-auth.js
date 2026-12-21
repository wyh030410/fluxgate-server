/* Fluxgate sign-in modal, guest gating and header user menu.
   Loaded by the static home page (web/home.html) and injected by nginx into new-api's SPA.
   Plain browser JS, no build step. Exposes window.FluxgateAuth = {open, openGate, getUser}. */
(function () {
  'use strict';
  if (window.top !== window.self) return;
  if (window.FluxgateAuth || window.__fgAuthLoaded) return;
  window.__fgAuthLoaded = true;

  var D = document, root = D.documentElement;
  var CACHE_KEY = 'fg-auth-profile';
  var LOCK_NAME = 'new-api:auth-refresh';
  var isHome = !!D.querySelector('meta[name="fluxgate-page"][content="static-home"]');
  var isStaticPage = location.pathname === '/' || location.pathname === '/models.html' || location.pathname === '/docs.html';

  /* ---------- protected paths ---------- */
  var PROTECTED = [
    ['/console', '控制台'], ['/dashboard', '控制台'], ['/playground', '操练场'], ['/keys', '令牌'],
    ['/wallet', '钱包'], ['/usage-logs', '使用日志'], ['/profile', '个人设置'], ['/security', '安全设置'],
    ['/chat2link', '聊天链接'], ['/chat', '聊天'], ['/channels', '渠道管理'], ['/models', '模型管理'],
    ['/users', '用户管理'], ['/subscriptions', '订阅管理'], ['/redemption-codes', '兑换码'],
    ['/system-settings', '系统设置'], ['/system-info', '系统信息'], ['/task-plugins', '任务插件'],
    ['/request-processing', '请求处理']
  ];
  function labelFor(path) {
    if (!path) return '';
    for (var i = 0; i < PROTECTED.length; i++) {
      var p = PROTECTED[i][0];
      if (path === p || path.indexOf(p + '/') === 0) return PROTECTED[i][1];
    }
    return '';
  }
  function pathOf(target) {
    try { return new URL(target, location.origin).pathname; } catch (e) { return ''; }
  }
  /* Same-origin path+search+hash from a redirect value, or null. Accepts TanStack's JSON-quoted form. */
  function parseTarget(v) {
    if (!v) return null;
    v = String(v);
    if (v.length > 1 && v.charAt(0) === '"' && v.charAt(v.length - 1) === '"') v = v.slice(1, -1);
    try {
      var u = new URL(v, location.origin);
      if (u.origin !== location.origin || u.pathname.startsWith('//')) return null;
      return u.pathname + u.search + u.hash;
    } catch (e) { return null; }
  }
  function isLoginPath(p) { return p === '/login' || p === '/sign-in'; }
  function defaultTarget() {
    if (isHome) return null;
    if (isLoginPath(location.pathname)) {
      return parseTarget(new URLSearchParams(location.search).get('redirect')) || '/dashboard';
    }
    return location.pathname + location.search + location.hash;
  }

  /* ---------- session ---------- */
  function hasSession() { return /(?:^|;\s*)new_api_has_session=/.test(D.cookie); }
  function readCache() {
    try {
      var c = JSON.parse(sessionStorage.getItem(CACHE_KEY) || 'null');
      if (c && c.id) return c;
    } catch (e) {}
    return null;
  }
  function writeCache(u) { try { sessionStorage.setItem(CACHE_KEY, JSON.stringify(u)); } catch (e) {} }
  function clearCache() { try { sessionStorage.removeItem(CACHE_KEY); } catch (e) {} }
  /*
   * A cached profile is display-only data, never an authentication decision.
   * The server endpoint used below must reject expired and revoked sessions
   * before returning this shape.  Do not add a client-side expiry fallback:
   * the gateway owns identity, expiry and revocation semantics.
   */
  function verifiedUserFromServer(d) {
    var user = d && d.user ? d.user : d;
    var session = d && d.session;
    if (!user || !user.id || !session || !session.sid) return null;
    return {
      id: user.id, username: user.username || '', display_name: user.display_name || '',
      avatar: user.avatar || user.avatar_url || '', sid: session.sid, ts: Date.now()
    };
  }
  function learnUser(user) {
    if (!user) return null;
    writeCache(user);
    if (H.slot) renderUser(user);
    return user;
  }
  function authPath(url) {
    try { return new URL(url, location.href).pathname; } catch (e) { return ''; }
  }
  function observesAuth(url) {
    var path = authPath(url);
    return path === '/api/user/auth/refresh' || path === '/api/user/login' || path === '/api/user/login/2fa' || path === '/api/user/self';
  }
  function observeAuthResponse(url, status, body) {
    if (!observesAuth(url)) return;
    var path = authPath(url), data = body && body.success ? body.data : null, user = verifiedUserFromServer(data);
    if (user) { learnUser(user); return; }
    if (path === '/api/user/auth/refresh' && (status === 401 || !hasSession())) {
      clearCache();
      if (H.slot) renderGuest();
    }
  }
  /* nginx injects this classic script before the SPA's deferred module bundle. */
  function observeSpaAuthTraffic() {
    if (!isStaticPage && window.XMLHttpRequest && XMLHttpRequest.prototype) {
      var xo = XMLHttpRequest.prototype.open, xs = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__fgAuthURL = url;
        return xo.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        if (observesAuth(xhr.__fgAuthURL)) xhr.addEventListener('load', function () {
          var body = null;
          try { body = JSON.parse(xhr.responseText); } catch (e) {}
          observeAuthResponse(xhr.__fgAuthURL, xhr.status, body);
        });
        return xs.apply(this, arguments);
      };
    }
    if (!isStaticPage && window.fetch) {
      var originalFetch = window.fetch;
      window.fetch = function (input) {
        var url = typeof input === 'string' ? input : input && input.url;
        var result = originalFetch.apply(this, arguments);
        if (observesAuth(url)) result.then(function (response) {
          response.clone().json().then(function (body) { observeAuthResponse(url, response.status, body); }, function () {});
        }, function () {});
        return result;
      };
    }
  }
  observeSpaAuthTraffic();
  function postJSON(url, body, headers) {
    var h = { 'Content-Type': 'application/json' }, k;
    for (k in headers || {}) h[k] = headers[k];
    return fetch(url, {
      method: 'POST', credentials: 'same-origin', headers: h,
      body: body === undefined ? undefined : JSON.stringify(body)
    }).then(function (r) {
      return r.json().catch(function () { return null; }).then(function (j) { return { status: r.status, body: j }; });
    });
  }
  function refresh() {
    function run() {
      return fetch('/api/user/auth/refresh', { method: 'POST', credentials: 'same-origin' }).then(function (r) {
        return r.json().catch(function () { return null; }).then(function (j) { return { status: r.status, body: j }; });
      });
    }
    try {
      if (navigator.locks && navigator.locks.request) return navigator.locks.request(LOCK_NAME, { mode: 'exclusive' }, run);
    } catch (e) {}
    return run();
  }
  var userPromise = null;
  function getUser() {
    if (!hasSession()) { clearCache(); return Promise.resolve(null); }
    /* The SPA owns its refresh. Its XHR/fetch response is observed above. */
    if (!isStaticPage) return Promise.resolve(null);
    if (userPromise) return userPromise;
    userPromise = refresh().then(function (res) {
      var u = res.body && res.body.success ? verifiedUserFromServer(res.body.data) : null;
      if (u) learnUser(u); else clearCache();
      return u;
    }, function () { return null; }).then(function (u) { userPromise = null; return u; });
    return userPromise;
  }
  function logout() {
    var c = readCache();
    function send(sid) { return postJSON('/api/user/auth/logout', undefined, sid ? { 'X-Auth-Session': sid } : {}); }
    return send(c && c.sid).then(function (res) {
      if (res.status !== 409) return;
      return refresh().then(function (fresh) {
        var u = fresh.body && fresh.body.success ? bundleUser(fresh.body.data) : null;
        if (u && u.sid) return send(u.sid);
      });
    }).catch(function () {}).then(function () { clearCache(); });
  }

  var contractStore = window.FluxgateContractRetry || (function () {
    var prefix = 'fg-contract-retry:v1:';
    function key(url) { var u = new URL(url, location.href); return prefix + u.origin + u.pathname; }
    function deadline(url) { var d = Number(sessionStorage.getItem(key(url)) || 0); if (!isFinite(d) || d <= Date.now()) { sessionStorage.removeItem(key(url)); return 0; } return d; }
    function remember(url, header) {
      var n = Number(header), at = Date.parse(header || '');
      var seconds = isFinite(n) && n >= 0 ? Math.ceil(n) : (isFinite(at) ? Math.max(0, Math.ceil((at - Date.now()) / 1000)) : 0);
      var d = Date.now() + seconds * 1000;
      sessionStorage.setItem(key(url), String(d)); return d;
    }
    function clear(url) { sessionStorage.removeItem(key(url)); }
    return { deadline: deadline, remember: remember, clear: clear };
  })();
  var statusPromise = null;
  var statusRetryTimer = null;
  var statusCountdownTimer = null;
  function retryAfter(value) {
    var seconds = Number(value);
    if (isFinite(seconds) && seconds >= 0) return Math.ceil(seconds);
    var at = Date.parse(value || '');
    return isFinite(at) ? Math.max(0, Math.ceil((at - Date.now()) / 1000)) : null;
  }
  function getStatus() {
    if (!statusPromise) {
      var store = contractStore, blockedUntil = store.deadline('/api/status');
      if (blockedUntil) return Promise.resolve({ __fgStatusUnavailable: true, retryAt: blockedUntil });
      statusPromise = fetch('/api/status', { credentials: 'same-origin' })
        .then(function (r) { return r.json().catch(function () { return null; }).then(function (j) {
          if (r.ok) { contractStore.clear('/api/status'); return (j && j.data) || {}; }
          if (r.status === 503 && j && j.error === 'pending_contract') {
            var until = contractStore.remember('/api/status', r.headers.get('Retry-After'));
            return { __fgStatusUnavailable: true, retryAt: until };
          }
          throw new Error('status unavailable');
        }); })
        .catch(function () { statusPromise = null; return {}; });
    }
    return statusPromise;
  }

  /* ---------- helpers ---------- */
  function onReady(cb) { if (D.readyState !== 'loading') cb(); else D.addEventListener('DOMContentLoaded', cb); }
  /* Wait until gate-v2.js's human-check overlay (#fg-gate) is gone; it may not exist. */
  function whenGateGone(cb) {
    if (!D.getElementById('fg-gate')) { cb(); return; }
    var mo = new MutationObserver(function () {
      if (!D.getElementById('fg-gate')) { mo.disconnect(); cb(); }
    });
    mo.observe(root, { childList: true });
  }
  function el(tag, cls, text) {
    var n = D.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  }
  var calm = !!(window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches);

  /* ---------- styles ---------- */
  var CSS = [
    '.fga-root{position:fixed;inset:0;z-index:2147483600;font:15px/1.6 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei","Segoe UI",sans-serif;color:var(--fga-text);-webkit-font-smoothing:antialiased;text-align:left;',
    '--fga-text:#141413;--fga-muted:#5e5d59;--fga-caption:#87867f;--fga-card:rgba(250,249,245,.78);--fga-solid:#faf9f5;--fga-line:rgba(20,20,19,.10);',
    '--fga-field:rgba(255,255,255,.66);--fga-field-hover:rgba(255,255,255,.9);--fga-field-line:rgba(20,20,19,.14);--fga-accent:#c96442;--fga-ring:rgba(201,100,66,.20);',
    '--fga-btn:#b5533a;--fga-btn-hover:#a1472f;--fga-btn-text:#fff;--fga-hi:rgba(255,255,255,.8);--fga-shadow:0 24px 70px -24px rgba(23,36,59,.24);',
    '--fga-scrim:rgba(20,20,19,.26);--fga-foot:rgba(240,238,230,.6);--fga-err:#b42318;--fga-err-bg:rgba(180,35,24,.07);--fga-err-line:rgba(180,35,24,.22);',
    '--fga-notice:rgba(201,100,66,.08);--fga-notice-line:rgba(201,100,66,.24)}',
    'html[data-theme="dark"] .fga-root,html.dark .fga-root{--fga-text:#faf9f5;--fga-muted:#b0aea5;--fga-caption:#8f8d84;--fga-card:rgba(36,35,31,.78);--fga-solid:#24231f;--fga-line:rgba(250,249,245,.10);',
    '--fga-field:rgba(250,249,245,.05);--fga-field-hover:rgba(250,249,245,.09);--fga-field-line:rgba(250,249,245,.16);--fga-accent:#e08a6b;--fga-ring:rgba(224,138,107,.25);',
    '--fga-btn:#d97757;--fga-btn-hover:#e08a6b;--fga-btn-text:#141413;--fga-hi:rgba(255,255,255,.07);--fga-shadow:0 24px 70px -24px rgba(0,0,0,.6);',
    '--fga-scrim:rgba(0,0,0,.5);--fga-foot:rgba(20,20,19,.35);--fga-err:#f97066;--fga-err-bg:rgba(249,112,102,.08);--fga-err-line:rgba(249,112,102,.25);',
    '--fga-notice:rgba(224,138,107,.10);--fga-notice-line:rgba(224,138,107,.28)}',
    '.fga-root *{box-sizing:border-box}',
    '.fga-scrim{position:absolute;inset:0;background:var(--fga-scrim);-webkit-backdrop-filter:blur(6px);backdrop-filter:blur(6px);opacity:0;transition:opacity .22s ease}',
    '.fga-wrap{position:absolute;inset:0;display:flex;padding:24px 16px;overflow-y:auto;overscroll-behavior:contain}',
    '.fga-card{position:relative;width:100%;max-width:400px;margin:auto;border-radius:26px;background:var(--fga-card);-webkit-backdrop-filter:blur(24px) saturate(1.7);backdrop-filter:blur(24px) saturate(1.7);',
    'border:1px solid var(--fga-line);box-shadow:var(--fga-shadow),inset 0 1px 0 var(--fga-hi);overflow:hidden;outline:none;',
    'opacity:0;transform:translateY(10px) scale(.96);transition:opacity .22s cubic-bezier(.16,1,.3,1),transform .22s cubic-bezier(.16,1,.3,1)}',
    '@supports not ((backdrop-filter:blur(1px)) or (-webkit-backdrop-filter:blur(1px))){.fga-card{background:var(--fga-solid)}}',
    '.fga-root.is-open .fga-scrim{opacity:1}',
    '.fga-root.is-open .fga-card{opacity:1;transform:none}',
    '.fga-root.is-closing .fga-scrim{opacity:0;transition:opacity .16s ease}',
    '.fga-root.is-closing .fga-card{opacity:0;transform:translateY(6px) scale(.97);transition:opacity .16s ease,transform .16s ease}',
    '.fga-body{padding:36px 28px 24px}',
    '.fga-x{position:absolute;top:14px;right:14px;width:32px;height:32px;padding:0;border:0;border-radius:10px;background:transparent;color:var(--fga-muted);display:flex;align-items:center;justify-content:center;cursor:pointer;transition:background-color .15s,color .15s}',
    '.fga-x:hover{background:var(--fga-line);color:var(--fga-text)}',
    '.fga-root :focus-visible{outline:2px solid var(--fga-accent);outline-offset:2px}',
    '.fga-root .fga-card:focus,.fga-root .fga-card:focus-visible{outline:none}',
    '.fga-notice{margin:10px 0 22px;padding:12px 14px;border-radius:14px;background:var(--fga-notice);border:1px solid var(--fga-notice-line)}',
    '.fga-notice b{display:block;font-size:14.5px;font-weight:600;color:var(--fga-text)}',
    '.fga-notice .fga-ntext{display:block;margin-top:2px;font-size:13.5px;color:var(--fga-muted)}',
    '.fga-title{margin:0;text-align:center;font:600 26px/1.3 "Noto Serif SC","Songti SC",Georgia,serif;letter-spacing:-.01em;color:var(--fga-text)}',
    '.fga-sub{margin:6px 0 24px;text-align:center;color:var(--fga-muted);font-size:14.5px}',
    '.fga-google{width:100%;height:46px;display:flex;align-items:center;justify-content:center;gap:10px;padding:0 16px;border:1px solid var(--fga-field-line);border-radius:12px;background:var(--fga-field);color:var(--fga-text);',
    'font-family:inherit;font-size:15px;font-weight:500;cursor:pointer;transition:background-color .18s,border-color .18s,box-shadow .18s,transform .18s}',
    '.fga-google:hover{background:var(--fga-field-hover);box-shadow:0 8px 20px -14px rgba(23,36,59,.35);transform:translateY(-1px)}',
    '.fga-google:active{transform:none}',
    '.fga-google svg{flex:none}',
    '.fga-google[aria-disabled="true"]{cursor:not-allowed;opacity:.55;box-shadow:none;transform:none}',
    '.fga-google[aria-disabled="true"]:hover{background:var(--fga-field)}',
    '.fga-gnote{margin:8px 0 0;text-align:center;font-size:12.5px;color:var(--fga-caption)}',
    '.fga-div{display:flex;align-items:center;gap:12px;margin:20px 0 16px;color:var(--fga-caption);font-size:12.5px;white-space:nowrap}',
    '.fga-div::before,.fga-div::after{content:"";flex:1;height:1px;background:var(--fga-line)}',
    '.fga-label{display:block;margin:0 0 6px;font-size:14px;font-weight:500;color:var(--fga-text)}',
    '.fga-row{display:flex;align-items:baseline;justify-content:space-between;gap:12px;margin-top:16px}',
    '.fga-row .fga-label{margin-bottom:6px}',
    '.fga-link{color:var(--fga-muted);font-size:13.5px;text-decoration:none;transition:color .15s}',
    '.fga-link:hover{color:var(--fga-accent);text-decoration:underline;text-underline-offset:3px}',
    '.fga-input{display:block;width:100%;height:46px;margin:0;padding:0 14px;border:1px solid var(--fga-field-line);border-radius:12px;background:var(--fga-field);color:var(--fga-text);',
    'font-family:inherit;font-size:15px;line-height:1.2;outline:none;transition:border-color .18s,box-shadow .18s,background-color .18s;-webkit-appearance:none;appearance:none}',
    '.fga-input::placeholder{color:var(--fga-caption);opacity:1}',
    '.fga-input:hover{background:var(--fga-field-hover)}',
    '.fga-root .fga-input:focus-visible{outline:none}',
    '.fga-input:focus{border-color:var(--fga-accent);box-shadow:0 0 0 3px var(--fga-ring);background:var(--fga-field-hover)}',
    '.fga-input[aria-invalid="true"]{border-color:var(--fga-err)}',
    '.fga-pw{position:relative}',
    '.fga-pw .fga-input{padding-right:46px}',
    '.fga-pw .fga-input::-ms-reveal{display:none}',
    '.fga-eye{position:absolute;top:50%;right:7px;width:34px;height:34px;margin-top:-17px;padding:0;border:0;border-radius:9px;background:transparent;color:var(--fga-caption);display:flex;align-items:center;justify-content:center;cursor:pointer;transition:color .15s,background-color .15s}',
    '.fga-eye:hover{color:var(--fga-text);background:var(--fga-line)}',
    '.fga-err{margin:14px 0 0;padding:9px 12px;border-radius:10px;border:1px solid var(--fga-err-line);background:var(--fga-err-bg);color:var(--fga-err);font-size:13.5px;line-height:1.5}',
    '.fga-err.is-shake{animation:fga-shake .38s cubic-bezier(.36,.07,.19,.97)}',
    '@keyframes fga-shake{10%,90%{transform:translateX(-1px)}20%,80%{transform:translateX(2px)}30%,50%,70%{transform:translateX(-4px)}40%,60%{transform:translateX(4px)}}',
    '.fga-submit{position:relative;width:100%;height:46px;margin-top:20px;display:flex;align-items:center;justify-content:center;gap:8px;border:0;border-radius:12px;background:var(--fga-btn);color:var(--fga-btn-text);',
    'font-family:inherit;font-size:15.5px;font-weight:600;text-decoration:none;cursor:pointer;box-shadow:0 10px 24px -14px rgba(181,83,58,.7);transition:background-color .18s,box-shadow .18s,transform .18s}',
    '.fga-submit:hover{background:var(--fga-btn-hover);transform:translateY(-1px);box-shadow:0 14px 28px -14px rgba(181,83,58,.75)}',
    '.fga-submit:active{transform:none}',
    '.fga-submit[disabled]{cursor:progress;transform:none;opacity:.85}',
    '.fga-spin{display:none;width:16px;height:16px;border:2px solid currentColor;border-right-color:transparent;border-radius:50%;animation:fga-rot .7s linear infinite}',
    '.is-busy .fga-spin{display:inline-block}',
    '@keyframes fga-rot{to{transform:rotate(360deg)}}',
    '.fga-alt{margin:0}',
    '.fga-alt p{margin:0;font-size:13.5px;color:var(--fga-muted);text-align:center}',
    '.fga-foot{padding:14px 20px;border-top:1px solid var(--fga-line);background:var(--fga-foot);text-align:center;font-size:14px;color:var(--fga-muted)}',
    '.fga-foot a{margin-left:4px;color:var(--fga-text);font-weight:600;text-decoration:underline;text-underline-offset:3px;text-decoration-color:var(--fga-accent)}',
    '.fga-foot a:hover{color:var(--fga-accent)}',
    '.fga-root [hidden]{display:none!important}',
    'html.fga-lock,html.fga-lock body{overflow:hidden!important}',
    '@media (max-width:420px){.fga-body{padding:34px 20px 20px}.fga-title{font-size:23px}}',
    /* header user menu (static home) */
    '.fga-user{position:relative;display:inline-flex;align-items:center;gap:12px}',
    '.fga-ubtn{display:inline-flex;align-items:center;gap:8px;max-width:100%;margin:0;padding:3px 9px 3px 3px;border:1px solid transparent;border-radius:999px;background:none;color:var(--fg-text,#141413);font:inherit;cursor:pointer;transition:background-color .18s,border-color .18s}',
    '.fga-ubtn:hover,.fga-ubtn[aria-expanded="true"]{background:var(--fg-surface,#f0eee6);border-color:var(--fg-line,rgba(20,20,19,.1))}',
    '.fga-ava{flex:none;width:28px;height:28px;border-radius:50%;display:flex;align-items:center;justify-content:center;background:linear-gradient(135deg,#d97757,#b5533a);color:#fff;font:600 13px/1 -apple-system,"PingFang SC","Microsoft YaHei",sans-serif;box-shadow:inset 0 1px 0 rgba(255,255,255,.25)}',
    '.fga-ava img{width:100%;height:100%;border-radius:50%;object-fit:cover}',
    '.fga-uname{max-width:9em;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:14.5px}',
    '.fga-chev{flex:none;color:var(--fg-muted,#5e5d59);transition:transform .2s ease}',
    '.fga-ubtn[aria-expanded="true"] .fga-chev{transform:rotate(180deg)}',
    '.fga-menu{position:absolute;right:0;top:calc(100% + 8px);z-index:70;min-width:172px;padding:6px;border-radius:14px;background:var(--fg-bg,#faf9f5);border:1px solid var(--fg-line,rgba(20,20,19,.1));',
    'box-shadow:0 18px 44px -18px rgba(23,36,59,.32);opacity:0;visibility:hidden;transform:translateY(-4px) scale(.98);transform-origin:top right;',
    'transition:opacity .16s ease,transform .16s cubic-bezier(.16,1,.3,1),visibility 0s linear .16s}',
    '.fga-menu.is-open{opacity:1;visibility:visible;transform:none;transition:opacity .18s ease,transform .22s cubic-bezier(.16,1,.3,1),visibility 0s}',
    '.fga-menu .fga-mi{display:block;width:100%;margin:0;padding:8px 12px;border:0;border-radius:9px;background:none;color:var(--fg-text,#141413);font:inherit;font-size:14.5px;line-height:1.4;text-align:left;text-decoration:none;cursor:pointer;transition:background-color .15s}',
    '.fga-menu .fga-mi:hover,.fga-menu .fga-mi:focus-visible{background:var(--fg-surface-hover,#e8e6dc);color:var(--fg-text,#141413);outline:none}',
    '.fga-menu .fga-sep{height:1px;margin:5px 6px;background:var(--fg-line,rgba(20,20,19,.1))}',
    '.fga-menu .fga-mi.is-danger{color:var(--fg-accent,#c96442)}',
    '@media (max-width:560px){.fga-uname{display:none}.fga-ubtn{padding-right:6px}}',
    '@media (max-width:400px){.fga-user .fga-console{display:none}}',
    '@media (prefers-reduced-motion:reduce){.fga-root,.fga-root *,.fga-menu,.fga-chev{transition:none!important;animation:none!important}.fga-spin{animation:fga-rot 1.4s linear infinite!important}}'
  ].join('\n');
  function injectStyle() {
    if (D.getElementById('fga-style')) return;
    var st = D.createElement('style');
    st.id = 'fga-style';
    st.textContent = CSS;
    (D.head || root).appendChild(st);
  }
  injectStyle();

  /* ---------- icons (drawn here) ---------- */
  /* Google "G": four arc segments on one circle (opening at the upper right) plus the crossbar. */
  var ICON_G = '<svg width="18" height="18" viewBox="0 0 24 24" aria-hidden="true" focusable="false">' +
    '<g fill="none" stroke-width="3.6">' +
    '<circle cx="12" cy="12" r="8" stroke="#4285F4" stroke-dasharray="6.28 50.27" stroke-dashoffset="0"/>' +
    '<circle cx="12" cy="12" r="8" stroke="#34A853" stroke-dasharray="12.57 50.27" stroke-dashoffset="-6.28"/>' +
    '<circle cx="12" cy="12" r="8" stroke="#FBBC05" stroke-dasharray="9.77 50.27" stroke-dashoffset="-18.85"/>' +
    '<circle cx="12" cy="12" r="8" stroke="#EA4335" stroke-dasharray="15.36 50.27" stroke-dashoffset="-28.62"/>' +
    '</g><rect x="12" y="10.2" width="7.8" height="3.6" fill="#4285F4"/></svg>';
  var ICON_X = '<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true" focusable="false"><path d="M3.5 3.5l9 9M12.5 3.5l-9 9" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>';
  var ICON_EYE = '<svg width="18" height="18" viewBox="0 0 24 24" aria-hidden="true" focusable="false" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z"/><circle cx="12" cy="12" r="3"/></svg>';
  var ICON_EYE_OFF = '<svg width="18" height="18" viewBox="0 0 24 24" aria-hidden="true" focusable="false" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z"/><circle cx="12" cy="12" r="3"/><path d="M4 4l16 16"/></svg>';
  var ICON_CHEV = '<svg class="fga-chev" width="12" height="12" viewBox="0 0 12 12" aria-hidden="true" focusable="false"><path d="M3 4.5l3 3 3-3" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  /* ---------- modal ---------- */
  var S = {
    el: null, open: false, pending: false, queued: null, opts: null, prevFocus: null,
    busy: false, refs: null, scrollPad: ''
  };

  function build() {
    var r = el('div', 'fga-root');
    r.innerHTML =
      '<div class="fga-scrim"></div>' +
      '<div class="fga-wrap">' +
        '<div class="fga-card" role="dialog" aria-modal="true" aria-labelledby="fga-title" aria-describedby="fga-sub" tabindex="-1">' +
          '<button type="button" class="fga-x" aria-label="关闭">' + ICON_X + '</button>' +
          '<div class="fga-body">' +
            '<div class="fga-notice" hidden>' +
              '<b>请登录后查看</b><span class="fga-ntext" aria-live="polite"></span>' +
            '</div>' +
            '<h2 class="fga-title" id="fga-title">欢迎回来</h2>' +
            '<p class="fga-sub" id="fga-sub">登录 Fluxgate 账号继续</p>' +
            '<button type="button" class="fga-google" aria-disabled="true">' + ICON_G + '<span>使用 Google 账号登录</span></button>' +
            '<p class="fga-gnote" id="fga-gnote" hidden>Google 登录即将开放</p>' +
            '<div class="fga-div" role="separator"><span>或使用账号密码</span></div>' +
            '<form class="fga-form" novalidate>' +
              '<label class="fga-label" for="fga-user">用户名或邮箱</label>' +
              '<input class="fga-input" id="fga-user" name="username" type="text" autocomplete="username" autocapitalize="off" spellcheck="false" placeholder="请输入用户名或邮箱" required>' +
              '<div class="fga-row"><label class="fga-label" for="fga-pass">密码</label><a class="fga-link" href="/forgot-password">忘记密码？</a></div>' +
              '<div class="fga-pw"><input class="fga-input" id="fga-pass" name="password" type="password" autocomplete="current-password" placeholder="请输入密码" required>' +
              '<button type="button" class="fga-eye" aria-label="显示密码" aria-pressed="false" aria-controls="fga-pass">' + ICON_EYE + '</button></div>' +
              '<div class="fga-err" id="fga-err" role="alert" hidden></div>' +
              '<button type="submit" class="fga-submit"><span class="fga-spin" aria-hidden="true"></span><span class="fga-btext">登录</span></button>' +
            '</form>' +
            '<div class="fga-alt" hidden>' +
              '<p>当前站点开启了额外的安全验证，请在完整登录页完成登录。</p>' +
              '<a class="fga-submit" href="/sign-in">前往登录页</a>' +
            '</div>' +
          '</div>' +
          '<div class="fga-foot">还没有账号？<a href="/sign-up">注册</a></div>' +
        '</div>' +
      '</div>';
    var q = function (s) { return r.querySelector(s); };
    S.refs = {
      wrap: q('.fga-wrap'), card: q('.fga-card'), x: q('.fga-x'), notice: q('.fga-notice'), ntext: q('.fga-ntext'),
      google: q('.fga-google'), gnote: q('.fga-gnote'),
      form: q('.fga-form'), user: q('#fga-user'), pass: q('#fga-pass'), eye: q('.fga-eye'), err: q('.fga-err'),
      submit: q('.fga-form .fga-submit'), btext: q('.fga-btext'), alt: q('.fga-alt'), altLink: q('.fga-alt a'), div: q('.fga-div')
    };
    var R = S.refs;

    R.x.addEventListener('click', function () { dismiss(); });
    var downOnWrap = false;
    R.wrap.addEventListener('mousedown', function (e) { downOnWrap = e.target === R.wrap; });
    R.wrap.addEventListener('click', function (e) { if (e.target === R.wrap && downOnWrap) dismiss(); downOnWrap = false; });

    R.eye.addEventListener('click', function () {
      var show = R.pass.type === 'password';
      R.pass.type = show ? 'text' : 'password';
      R.eye.setAttribute('aria-pressed', String(show));
      R.eye.setAttribute('aria-label', show ? '隐藏密码' : '显示密码');
      R.eye.innerHTML = show ? ICON_EYE_OFF : ICON_EYE;
      R.pass.focus();
    });

    R.form.addEventListener('input', function () {
      R.user.removeAttribute('aria-invalid'); R.pass.removeAttribute('aria-invalid');
    });
    R.form.addEventListener('submit', submit);
    R.google.addEventListener('click', googleLogin);
    r.addEventListener('keydown', onKey);
    return r;
  }

  function focusables() {
    var list = S.refs.card.querySelectorAll('a[href],button:not([disabled]),input:not([disabled]),[tabindex]:not([tabindex="-1"])');
    var out = [];
    for (var i = 0; i < list.length; i++) {
      if (list[i].offsetWidth || list[i].offsetHeight || list[i].getClientRects().length) out.push(list[i]);
    }
    return out;
  }
  function onKey(e) {
    if (!S.open) return;
    if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); dismiss(); return; }
    if (e.key !== 'Tab') return;
    var f = focusables();
    if (!f.length) { e.preventDefault(); S.refs.card.focus(); return; }
    var first = f[0], last = f[f.length - 1], a = D.activeElement;
    if (e.shiftKey && (a === first || !S.refs.card.contains(a))) { e.preventDefault(); last.focus(); }
    else if (!e.shiftKey && (a === last || !S.refs.card.contains(a))) { e.preventDefault(); first.focus(); }
  }
  /* Keep focus inside the dialog if something outside grabs it. */
  function onFocusIn(e) {
    if (S.open && S.el && !S.el.contains(e.target)) {
      try { (S.refs.user.offsetParent ? S.refs.user : S.refs.card).focus({ preventScroll: true }); } catch (err) {}
    }
  }

  function lockScroll() {
    var gap = window.innerWidth - root.clientWidth;
    root.classList.add('fga-lock');
    if (gap > 0 && D.body) { S.scrollPad = D.body.style.paddingRight; D.body.style.paddingRight = gap + 'px'; S.padSet = true; }
  }
  function unlockScroll() {
    root.classList.remove('fga-lock');
    if (S.padSet && D.body) { D.body.style.paddingRight = S.scrollPad; S.padSet = false; }
  }

  function show(opts) {
    opts = opts || {};
    if (S.open) { configure(opts); return; }
    if (S.pending) {
      if (!(S.queued && S.queued.gate && !opts.gate)) S.queued = opts; /* a gate request wins over a plain one */
      return;
    }
    S.pending = true; S.queued = opts;
    onReady(function () {
      whenGateGone(function () {
        S.pending = false;
        var o = S.queued; S.queued = null;
        mount(o);
      });
    });
  }

  function mount(opts) {
    if (S.el && S.el.parentNode) S.el.parentNode.removeChild(S.el);
    clearTimeout(S.closeTimer);
    S.el = build();
    S.prevFocus = D.activeElement;
    root.appendChild(S.el); /* on <html>, outside the React root, so SPA re-renders/redirects don't remove it */
    lockScroll();
    S.open = true; S.busy = false;
    configure(opts);
    D.addEventListener('focusin', onFocusIn, true);
    void S.el.offsetWidth;
    S.el.classList.add('is-open');
    var coarse = window.matchMedia && matchMedia('(pointer: coarse)').matches;
    setTimeout(function () {
      if (!S.open) return;
      var t = !coarse && !S.refs.form.hidden ? S.refs.user : S.refs.card;
      try { t.focus({ preventScroll: true }); } catch (e) { t.focus(); }
    }, 30);
    getStatus().then(applyStatus);
  }

  function configure(opts) {
    var R = S.refs;
    S.opts = {
      gate: !!opts.gate,
      target: opts.target != null ? opts.target : (opts.gate ? null : defaultTarget()),
      label: opts.label || ''
    };
    if (S.opts.gate) {
      R.notice.hidden = false;
      R.ntext.textContent = '登录后即可访问「' + S.opts.label + '」';
    } else {
      R.notice.hidden = true;
    }
    var t = S.opts.target || defaultTarget();
    R.altLink.setAttribute('href', '/sign-in' + (t ? '?redirect=' + encodeURIComponent(t) : ''));
  }

  function applyStatus(st) {
    if (!S.open || !S.refs) return;
    var R = S.refs;
    S.status = st || {};
    if (st && st.__fgStatusUnavailable) {
      R.notice.hidden = false;
      function renderPendingStatus() {
        var seconds = st.retryAt ? Math.max(0, Math.ceil((st.retryAt - Date.now()) / 1000)) : null;
        var later = seconds == null ? '请稍后重试。' : (seconds ? '将在 ' + seconds + ' 秒后自动重试。' : '正在重新检查。');
        R.ntext.textContent = '站点状态暂不可用，登录方式和开放状态未确认。' + later;
      }
      renderPendingStatus();
      clearTimeout(statusRetryTimer);
      clearInterval(statusCountdownTimer);
      statusCountdownTimer = setInterval(renderPendingStatus, 1000);
      if (st.retryAt) statusRetryTimer = setTimeout(function () { statusPromise = null; if (S.open) getStatus().then(applyStatus); }, Math.max(0, st.retryAt - Date.now()) + 20);
      return;
    }
    clearTimeout(statusRetryTimer);
    clearInterval(statusCountdownTimer);
    if (S.opts.gate) {
      R.notice.hidden = false;
      R.ntext.textContent = '登录后即可访问「' + S.opts.label + '」。';
    } else {
      R.notice.hidden = true;
      R.ntext.textContent = '';
    }
    var oidc = !!(st && st.oidc_enabled && st.oidc_client_id && st.oidc_authorization_endpoint);
    R.google.setAttribute('aria-disabled', oidc ? 'false' : 'true');
    R.gnote.hidden = oidc;
    if (oidc) R.google.removeAttribute('aria-describedby'); else R.google.setAttribute('aria-describedby', 'fga-gnote');
    var needFull = !!(st && (st.turnstile_check || st.password_login_encryption_enabled));
    R.form.hidden = needFull;
    R.alt.hidden = !needFull;
    if (needFull && D.activeElement === R.user) { try { R.card.focus({ preventScroll: true }); } catch (e) {} }
  }

  /* Gate exit: back to the static home (or just close when already there). */
  function leave() {
    if (isHome) { close(); return; }
    location.assign('/');
  }
  function dismiss() {
    if (S.opts && S.opts.gate) leave(); else close();
  }

  function close() {
    if (!S.open) return;
    S.open = false;
    D.removeEventListener('focusin', onFocusIn, true);
    var node = S.el;
    node.classList.remove('is-open');
    node.classList.add('is-closing');
    S.closeTimer = setTimeout(function () {
      if (node.parentNode) node.parentNode.removeChild(node);
      if (S.el === node) S.el = null;
    }, calm ? 0 : 170);
    unlockScroll();
    var pf = S.prevFocus;
    S.prevFocus = null;
    if (pf && pf.focus && D.contains(pf)) { try { pf.focus({ preventScroll: true }); } catch (e) {} }
  }

  /* ---------- actions ---------- */
  function showError(msg) {
    var e = S.refs.err;
    e.textContent = msg;
    e.hidden = false;
    e.classList.remove('is-shake'); void e.offsetWidth;
    if (!calm) e.classList.add('is-shake');
  }
  function hideError() { S.refs.err.hidden = true; S.refs.err.textContent = ''; }
  function setBusy(on) {
    var R = S.refs;
    S.busy = on;
    R.submit.disabled = on;
    R.submit.classList.toggle('is-busy', on);
    R.submit.setAttribute('aria-busy', String(on));
    R.btext.textContent = on ? '登录中…' : '登录';
  }

  function submit(e) {
    e.preventDefault();
    if (S.busy) return;
    var R = S.refs, u = R.user.value.trim(), p = R.pass.value;
    if (!u) { R.user.setAttribute('aria-invalid', 'true'); showError('请输入用户名或邮箱'); R.user.focus(); return; }
    if (!p) { R.pass.setAttribute('aria-invalid', 'true'); showError('请输入密码'); R.pass.focus(); return; }
    hideError();
    setBusy(true);
    postJSON('/api/user/login?turnstile=', { username: u, password: p }).then(function (res) {
      var j = res.body;
      if (j && j.success) {
        var d = j.data || {};
        var user = verifiedUserFromServer(d);
        if (user) { onLoggedIn(user); return; }
        /* 2FA or another verification step: finish on the full sign-in page */
        var t = S.opts.target || defaultTarget() || '/dashboard';
        location.assign('/sign-in?redirect=' + encodeURIComponent(t));
        return;
      }
      setBusy(false);
      var msg = (j && j.message) || (res.status === 429 ? '尝试次数过多，请稍后再试' : '登录失败，请检查用户名和密码');
      showError(msg);
      R.pass.select();
    }).catch(function () {
      setBusy(false);
      showError('网络异常，请稍后再试');
    });
  }

  function onLoggedIn(user) {
    writeCache(user);
    var t = S.opts && S.opts.target;
    if (t) { location.assign(t); return; }
    if (H.slot && !D.querySelector('.fg-nav-spa')) { close(); renderUser(user); return; }
    location.reload();
  }

  function googleLogin() {
    var R = S.refs;
    if (R.google.getAttribute('aria-disabled') === 'true' || S.gBusy) return;
    var st = S.status || {};
    S.gBusy = true;
    R.google.setAttribute('aria-busy', 'true');
    var aff = '';
    try { aff = localStorage.getItem('aff') || ''; } catch (e) {}
    var body = { provider: 'oidc', intent: 'login' };
    if (aff) body.aff = aff;
    postJSON('/api/oauth/state', body).then(function (res) {
      var j = res.body, state = '', url = '';
      if (j && j.success) {
        if (typeof j.data === 'string') state = j.data;
        else if (j.data && typeof j.data.flow_token === 'string') { state = j.data.flow_token; url = j.data.authorization_url || ''; }
      }
      if (!state) throw new Error((j && j.message) || '');
      /* new-api's OAuth callback page reads this key to decide where to land */
      var t = S.opts.target || defaultTarget();
      if (t) { try { sessionStorage.setItem('oauth_login_redirect:' + state, t); } catch (e) {} }
      if (!url) {
        var u = new URL(st.oidc_authorization_endpoint);
        u.searchParams.set('client_id', st.oidc_client_id);
        u.searchParams.set('redirect_uri', location.origin + '/oauth/oidc');
        u.searchParams.set('response_type', 'code');
        u.searchParams.set('scope', 'openid profile email');
        u.searchParams.set('state', state);
        url = u.toString();
      }
      location.assign(url);
    }).catch(function (err) {
      S.gBusy = false;
      R.google.removeAttribute('aria-busy');
      showError((err && err.message) || 'Google 登录暂时无法使用，请稍后再试');
    });
  }

  /* ---------- header user menu (provided by fg-nav on every page) ---------- */
  var H = { slot: null, guestHTML: '', menuOpen: false };
  function initHeader() {
    var slot = D.querySelector('[data-fg-auth-slot]');
    if (slot !== H.slot) {
      H.slot = slot;
      H.guestHTML = H.slot ? H.slot.innerHTML : '';
      H.menuOpen = false;
    }
    if (!H.slot) return;
    if (!hasSession()) { clearCache(); renderGuest(); return; }
    if (!isStaticPage) {
      D.documentElement.classList.remove('fg-authed');
      H.slot.innerHTML = '';
      return;
    }
    getUser().then(function (u) { if (u) renderUser(u); else renderGuest(); });
  }
  function syncSessionHint() {
    if (hasSession()) return;
    if (readCache()) clearCache();
    if (H.slot) renderGuest();
  }
  function renderGuest() {
    D.documentElement.classList.remove('fg-authed');
    if (!H.slot) return;
    closeMenu(false);
    H.slot.innerHTML = H.guestHTML;
  }
  function renderUser(u) {
    if (!H.slot) return;
    D.documentElement.classList.add('fg-authed');
    var name = u.display_name || u.username || '用户';
    var box = el('div', 'fga-user');
    var btn = el('button', 'fga-ubtn');
    btn.type = 'button';
    btn.id = 'fga-ubtn';
    btn.setAttribute('aria-haspopup', 'menu');
    btn.setAttribute('aria-expanded', 'false');
    btn.setAttribute('aria-controls', 'fga-menu');
    btn.setAttribute('aria-label', '账号菜单：' + name);
    var ava = el('span', 'fga-ava', u.avatar ? '' : Array.from(name)[0].toUpperCase());
    ava.setAttribute('aria-hidden', 'true');
    if (u.avatar) {
      var avatar = D.createElement('img');
      avatar.src = u.avatar;
      avatar.alt = '';
      ava.appendChild(avatar);
    }
    btn.appendChild(ava);
    btn.appendChild(el('span', 'fga-uname', name));
    btn.insertAdjacentHTML('beforeend', ICON_CHEV);
    var menu = el('div', 'fga-menu');
    menu.id = 'fga-menu';
    menu.setAttribute('role', 'menu');
    menu.setAttribute('aria-labelledby', 'fga-ubtn');
    var items = [['/dashboard', '控制台'], ['/wallet', '钱包'], ['/profile', '个人设置']];
    items.forEach(function (it) {
      var a = el('a', 'fga-mi', it[1]);
      a.href = it[0];
      a.setAttribute('role', 'menuitem');
      a.tabIndex = -1;
      menu.appendChild(a);
    });
    menu.appendChild(el('div', 'fga-sep'));
    var out = el('button', 'fga-mi is-danger', '退出登录');
    out.type = 'button';
    out.setAttribute('role', 'menuitem');
    out.tabIndex = -1;
    menu.appendChild(out);
    box.appendChild(btn);
    box.appendChild(menu);
    H.slot.innerHTML = '';
    H.slot.appendChild(box);
    H.btn = btn; H.menu = menu; H.box = box;

    btn.addEventListener('click', function () { if (H.menuOpen) closeMenu(true); else openMenu(false); });
    btn.addEventListener('keydown', function (e) {
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); openMenu(true, e.key === 'ArrowUp'); }
    });
    menu.addEventListener('keydown', function (e) {
      var mi = [].slice.call(menu.querySelectorAll('.fga-mi')), i = mi.indexOf(D.activeElement);
      if (e.key === 'ArrowDown') { e.preventDefault(); mi[(i + 1) % mi.length].focus(); }
      else if (e.key === 'ArrowUp') { e.preventDefault(); mi[(i - 1 + mi.length) % mi.length].focus(); }
      else if (e.key === 'Home') { e.preventDefault(); mi[0].focus(); }
      else if (e.key === 'End') { e.preventDefault(); mi[mi.length - 1].focus(); }
      else if (e.key === 'Escape') { e.preventDefault(); closeMenu(true); }
      else if (e.key === 'Tab') { closeMenu(false); }
    });
    out.addEventListener('click', function () {
      out.disabled = true;
      out.textContent = '正在退出…';
      logout().then(function () {
        renderGuest();
        if (D.querySelector('.fg-nav-spa')) { location.assign('/'); return; }
        var login = H.slot && H.slot.querySelector('a');
        if (login) { try { login.focus({ preventScroll: true }); } catch (e) {} }
      });
    });
  }
  function openMenu(focusFirst, fromEnd) {
    if (!H.menu) return;
    H.menuOpen = true;
    H.menu.classList.add('is-open');
    H.btn.setAttribute('aria-expanded', 'true');
    if (focusFirst) {
      var mi = H.menu.querySelectorAll('.fga-mi');
      setTimeout(function () { mi[fromEnd ? mi.length - 1 : 0].focus(); }, 0);
    }
  }
  function closeMenu(refocus) {
    if (!H.menu || !H.menuOpen) return;
    H.menuOpen = false;
    H.menu.classList.remove('is-open');
    H.btn.setAttribute('aria-expanded', 'false');
    if (refocus) H.btn.focus();
  }
  D.addEventListener('pointerdown', function (e) {
    if (H.menuOpen && H.box && !H.box.contains(e.target)) closeMenu(false);
  }, true);
  /* Fallback used by auth-session-sync when BroadcastChannel is unavailable. */
  window.addEventListener('storage', function (e) {
    if (e.key !== 'new-api:auth-session:event' || !e.newValue) return;
    try {
      var event = JSON.parse(e.newValue);
      if (event && event.kind === 'signed_out') { clearCache(); renderGuest(); }
    } catch (err) {}
  });
  try {
    var authSyncChannel = window.BroadcastChannel && new BroadcastChannel('new-api:auth-session');
    if (authSyncChannel) authSyncChannel.addEventListener('message', function (e) {
      if (e.data && e.data.kind === 'signed_out') { clearCache(); renderGuest(); }
    });
  } catch (e) {}

  /* ---------- link interception (capture phase, any page) ---------- */
  function findAnchor(e) {
    var path = e.composedPath ? e.composedPath() : [], i, n;
    for (i = 0; i < path.length; i++) {
      n = path[i];
      if (n && n.tagName === 'A' && n.hasAttribute && n.hasAttribute('href')) return n;
    }
    n = e.target && e.target.nodeType === 1 ? e.target : e.target && e.target.parentElement;
    return n && n.closest ? n.closest('a[href]') : null;
  }
  function stop(e) { e.preventDefault(); e.stopImmediatePropagation(); }
  window.addEventListener('click', function (e) {
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    var a = findAnchor(e);
    if (!a || a.hasAttribute('download')) return;
    if (S.el && S.el.contains(a)) return;
    var tg = (a.getAttribute('target') || '').toLowerCase();
    if (tg && tg !== '_self' && tg !== '_top') return;
    var u;
    try { u = new URL(a.href, location.href); } catch (err) { return; }
    if (u.origin !== location.origin || u.pathname.startsWith('//')) return;
    if (isLoginPath(u.pathname)) {
      stop(e);
      show({ target: parseTarget(u.searchParams.get('redirect')) || defaultTarget() });
      return;
    }
    var label = labelFor(u.pathname);
    if (label && !hasSession()) {
      stop(e);
      openGate(u.pathname + u.search + u.hash);
    }
  }, true);

  /* ---------- SPA route watch (stale cookie: router bounces to /sign-in?redirect=...) ---------- */
  var lastPath = '';
  function checkRoute() {
    var p = location.pathname, prev = lastPath;
    lastPath = p;
    if (isHome || p === prev || !isLoginPath(p)) return;
    var t = parseTarget(new URLSearchParams(location.search).get('redirect'));
    if (t && labelFor(pathOf(t)) && !S.open && !S.pending) openGate(t);
  }
  if (!isHome) {
    ['pushState', 'replaceState'].forEach(function (k) {
      var orig = history[k];
      if (typeof orig !== 'function') return;
      history[k] = function () {
        var r = orig.apply(this, arguments);
        try { checkRoute(); } catch (e) {}
        return r;
      };
    });
    window.addEventListener('popstate', function () { try { checkRoute(); } catch (e) {} });
    checkRoute();
  }

  /* ---------- public API ---------- */
  function openGate(target) {
    target = parseTarget(target) || '/dashboard';
    show({ gate: true, target: target, label: labelFor(pathOf(target)) || '该页面' });
  }
  window.FluxgateAuth = {
    open: function (opts) { show({ target: opts && opts.target }); },
    openGate: openGate,
    getUser: getUser
  };

  /* ---------- start ---------- */
  onReady(function () { initHeader(); });
  D.addEventListener('fg-nav-ready', initHeader);
  /* Cookies have no change event; keep a disappeared session hint from leaving a stale profile visible. */
  setInterval(syncSessionHint, 15000);
  if (!isHome && labelFor(location.pathname) && !hasSession()) {
    openGate(location.pathname + location.search + location.hash);
  }
})();
