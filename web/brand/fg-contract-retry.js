/* Same-origin pending-contract cooldowns. Values are only absolute deadlines. */
(function (W) {
  'use strict';
  var prefix = 'fg-contract-retry:v1:';
  function urlKey(url) { var u = new URL(url, location.href); return prefix + u.origin + u.pathname; }
  function deadline(url) {
    var value = Number(sessionStorage.getItem(urlKey(url)) || 0);
    if (!isFinite(value) || value <= Date.now()) { sessionStorage.removeItem(urlKey(url)); return 0; }
    return value;
  }
  function retryAfter(value) {
    var seconds = Number(value);
    if (isFinite(seconds) && seconds >= 0) return Math.ceil(seconds);
    var at = Date.parse(value || '');
    return isFinite(at) ? Math.max(0, Math.ceil((at - Date.now()) / 1000)) : null;
  }
  function remember(url, value) {
    var seconds = retryAfter(value);
    var until = Date.now() + Math.max(0, seconds == null ? 0 : seconds) * 1000;
    sessionStorage.setItem(urlKey(url), String(until));
    return until;
  }
  function clear(url) { sessionStorage.removeItem(urlKey(url)); }
  W.FluxgateContractRetry = { deadline: deadline, remember: remember, clear: clear, retryAfter: retryAfter };
})(window);
