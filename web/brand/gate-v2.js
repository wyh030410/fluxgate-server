/* Fluxgate entry check: a drag-to-confirm overlay shown once per browser tab session. */
(function(){
  var KEY='fg-human';
  try{ if(sessionStorage.getItem(KEY)==='1') return; }catch(e){ return; }
  if(window.top!==window.self) return;
  var root=document.documentElement, box=document.createElement('div');
  box.id='fg-gate';
  box.innerHTML='<style>'+
    '#fg-gate{position:fixed;inset:0;z-index:2147483647;background:#faf9f5;display:flex;align-items:center;justify-content:center;font:16px/1.6 Inter,"PingFang SC","Microsoft YaHei",sans-serif;color:#141413}'+
    '#fg-gate .card{width:min(360px,calc(100vw - 48px));text-align:center}'+
    '#fg-gate img{width:56px;height:56px;border-radius:14px;box-shadow:0 10px 24px -12px rgba(20,20,19,.4)}'+
    '#fg-gate h1{font:700 24px/1.3 "Noto Serif SC","Songti SC",serif;margin:18px 0 6px}'+
    '#fg-gate p{margin:0 0 22px;color:#5e5d59;font-size:15px}'+
    '#fg-gate .track{position:relative;height:52px;border-radius:26px;background:#f0eee6;overflow:hidden;touch-action:none;user-select:none;-webkit-user-select:none}'+
    '#fg-gate .fill{position:absolute;inset:0 auto 0 0;width:0;background:#c96442;opacity:.28}'+
    '#fg-gate .knob{position:absolute;top:4px;left:4px;width:44px;height:44px;border-radius:50%;background:#141413;cursor:grab;display:flex;align-items:center;justify-content:center;outline-offset:3px}'+
    '#fg-gate .knob:focus-visible{outline:2px solid #c96442}'+
    '#fg-gate .knob::before{content:"";width:9px;height:9px;border-top:2px solid #fff;border-right:2px solid #fff;transform:translateX(-2px) rotate(45deg)}'+
    '#fg-gate.ok .knob{background:#c96442}#fg-gate.ok .fill{opacity:.4}'+
    '#fg-gate.out{opacity:0;transition:opacity .25s}'+
    '</style><div class="card" role="dialog" aria-modal="true" aria-labelledby="fg-t">'+
    '<img src="/brand/logo.svg?v=2" alt=""><h1 id="fg-t">&#35831;&#23436;&#25104;&#20154;&#26426;&#39564;&#35777;</h1><p id="fg-s">&#25353;&#20303;&#28369;&#22359;&#65292;&#25302;&#21040;&#26368;&#21491;&#36793;</p>'+
    '<div class="track"><div class="fill"></div><div class="knob" tabindex="0" role="slider" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0" aria-labelledby="fg-s"></div></div></div>';
  root.appendChild(box);
  var prev=root.style.overflow; root.style.overflow='hidden';
  var track=box.querySelector('.track'), knob=box.querySelector('.knob'), fill=box.querySelector('.fill'), hint=box.querySelector('#fg-s');
  var x=0, start=0, grab=0, moves=0, t0=0, down=false, done=false;
  function max(){ return track.clientWidth-52; }
  function set(v){ x=Math.max(0,Math.min(max(),v)); knob.style.transform='translateX('+x+'px)'; fill.style.width=(x+48)+'px'; knob.setAttribute('aria-valuenow',String(Math.round(x/max()*100))); }
  function pass(){
    done=true; box.className='ok'; hint.innerHTML='&#39564;&#35777;&#36890;&#36807;';
    try{ sessionStorage.setItem(KEY,'1'); }catch(e){}
    setTimeout(function(){ box.className='ok out'; },350);
    setTimeout(function(){ root.style.overflow=prev; if(box.parentNode) box.parentNode.removeChild(box); },650);
  }
  knob.addEventListener('pointerdown',function(e){ if(done||!e.isTrusted) return; down=true; moves=0; t0=Date.now(); start=e.clientX; grab=x; knob.setPointerCapture(e.pointerId); e.preventDefault(); });
  knob.addEventListener('pointermove',function(e){ if(!down||done||!e.isTrusted) return; moves++; set(grab+e.clientX-start); });
  function up(){ if(!down||done) return; down=false; if(x>=max()-2&&moves>=4&&Date.now()-t0>150){ pass(); return; } set(0); }
  knob.addEventListener('pointerup',up); knob.addEventListener('pointercancel',up);
  knob.addEventListener('keydown',function(e){
    if(done||!e.isTrusted) return;
    if(e.key==='ArrowRight'){ set(x+max()/8); e.preventDefault(); if(x>=max()-2) pass(); }
    else if(e.key==='ArrowLeft'){ set(x-max()/8); e.preventDefault(); }
  });
  document.addEventListener('keydown',function(e){ if(!done&&e.key==='Tab'){ e.preventDefault(); knob.focus(); } },true);
  setTimeout(function(){ try{ knob.focus({preventScroll:true}); }catch(e){} },0);
})();

/* Fluxgate home link: in new-api's SPA, the logo and "Home" link (<a href="/">) use
   client-side routing, which renders the SPA home route (home.html in a sandboxed
   iframe where downloads do not work). Turn those clicks into a full top-level load
   so nginx serves the static home page at "/". Separate IIFE so the entry-check
   early returns above do not skip it. */
(function () {
  if (window.top !== window.self) return;
  window.addEventListener('click', function (e) {
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    // The static home page marks itself; there "/" links already do a normal full load.
    if (document.querySelector('meta[name="fluxgate-page"][content="static-home"]')) return;
    var path = e.composedPath ? e.composedPath() : [], a = null, n, i;
    for (i = 0; i < path.length; i++) {
      n = path[i];
      if (n && n.tagName === 'A' && typeof n.href === 'string' && n.hasAttribute('href')) { a = n; break; }
    }
    if (!a) {
      n = e.target && e.target.nodeType === 1 ? e.target : e.target && e.target.parentElement;
      a = n && n.closest ? n.closest('a[href]') : null;
      if (a && typeof a.href !== 'string') a = null;
    }
    if (!a || a.hasAttribute('download')) return;
    var target = (a.getAttribute('target') || '').toLowerCase();
    if (target && target !== '_self' && target !== '_top') return;
    var u;
    try { u = new URL(a.href, location.href); } catch (err) { return; }
    if (u.origin !== location.origin || u.pathname !== '/') return;
    e.preventDefault();
    e.stopImmediatePropagation();
    window.location.assign('/' + u.search + u.hash);
  }, true);
})();

/* Fluxgate playground: remove the optional sampling-parameter control.
   The channel also strips incompatible sampling fields server-side. */
(function () {
  var parameterLabels = {
    'parameters': true,
    '\u53c2\u6570': true,
    '\u53c3\u6578': true,
    'param\u00e8tres': true,
    '\u043f\u0430\u0440\u0430\u043c\u0435\u0442\u0440\u044b': true,
    '\u30d1\u30e9\u30e1\u30fc\u30bf': true,
    'tham s\u1ed1': true
  };

  function removeParameterControl() {
    var buttons = document.querySelectorAll('button[aria-label]');
    for (var i = 0; i < buttons.length; i++) {
      var label = (buttons[i].getAttribute('aria-label') || '').trim().toLowerCase();
      if (parameterLabels[label]) {
        buttons[i].style.display = 'none';
        buttons[i].setAttribute('aria-hidden', 'true');
        buttons[i].setAttribute('tabindex', '-1');
      }
    }
  }

  removeParameterControl();
  new MutationObserver(removeParameterControl).observe(document.documentElement, {
    childList: true,
    subtree: true
  });
})();
