/* Barra de progresso ao consultar a base de dados.
   O SQL Server nao informa o andamento de uma consulta, por isso a percentagem e uma ESTIMATIVA:
   baseia-se no tempo que a mesma consulta demorou da ultima vez (guardado neste browser) e nunca passa de 95%
   ate a resposta chegar. Na primeira vez mostra so o tempo decorrido. */
(function () {
  var css = '#ldbox{position:fixed;top:14px;left:50%;transform:translateX(-50%);z-index:1000;width:min(440px,calc(100vw - 24px));background:var(--glass-tint-strong,#fff);-webkit-backdrop-filter:var(--glass-blur,none);backdrop-filter:var(--glass-blur,none);color:var(--ink,#111);border:1px solid var(--glass-rim,#ccc);border-radius:var(--radius-glass,12px);padding:12px 16px;box-shadow:var(--glass-shine,none),0 0 0 1px var(--glass-edge,transparent),var(--glass-shadow-strong,0 10px 30px rgba(0,0,0,.22));font:500 13px/1.4 var(--font-sans,system-ui,sans-serif)}' +
    '#ldbox[hidden]{display:none}.ld-row{display:flex;justify-content:space-between;gap:10px;margin-bottom:8px}#ldpct{font-variant-numeric:tabular-nums;color:var(--muted,#666)}' +
    '.ld-track{height:6px;border-radius:999px;background:var(--line,#ddd);overflow:hidden}.ld-fill{height:100%;width:0;background:linear-gradient(90deg,var(--color-primary-strong,#112d4e),var(--accent,#3f72af));border-radius:999px;box-shadow:0 0 8px var(--accent,#3f72af);transition:width var(--motion-slow,260ms)}' +
    '.ld-ind .ld-fill{width:35%;transition:none;animation:ldmove 1.1s ease-in-out infinite alternate}@keyframes ldmove{from{transform:translateX(-30%)}to{transform:translateX(190%)}}' +
    '@media (prefers-reduced-motion:reduce){.ld-ind .ld-fill{animation:none;width:100%;opacity:.45}}';
  var st = document.createElement('style'); st.textContent = css; document.head.appendChild(st);

  var box, label, pct, track, fill, active = 0, timer = null, t0 = 0, expected = 0;
  function ensure() {
    if (box) return;
    box = document.createElement('div'); box.id = 'ldbox'; box.hidden = true; box.setAttribute('role', 'status');
    box.innerHTML = '<div class="ld-row"><span id="ldlabel"></span><span id="ldpct"></span></div><div class="ld-track" role="progressbar" aria-label="Progresso da consulta" aria-valuemin="0" aria-valuemax="100"><div class="ld-fill"></div></div>';
    document.body.appendChild(box);
    label = box.querySelector('#ldlabel'); pct = box.querySelector('#ldpct'); track = box.querySelector('.ld-track'); fill = box.querySelector('.ld-fill');
  }
  function key(url) { return 'ld:' + String(url).split('?')[0]; }
  function getLast(url) { try { return parseFloat(localStorage.getItem(key(url))) || 0; } catch (e) { return 0; } }
  function setLast(url, ms) { try { localStorage.setItem(key(url), String(ms)); } catch (e) {} }

  function tick() {
    var ms = Date.now() - t0, secs = Math.floor(ms / 1000);
    label.textContent = 'A consultar a base de dados… ' + secs + ' s';
    if (expected > 0) {
      var p = Math.min(95, Math.round(ms / expected * 100));
      box.classList.remove('ld-ind'); fill.style.width = p + '%'; pct.textContent = '~' + p + '%'; track.setAttribute('aria-valuenow', p);
      pct.title = 'Estimativa com base na última consulta';
    } else {
      box.classList.add('ld-ind'); fill.style.width = ''; pct.textContent = ''; track.removeAttribute('aria-valuenow');
    }
  }
  function start(url) {
    ensure(); active++;
    if (active === 1) { t0 = Date.now(); expected = getLast(url); box.hidden = false; tick(); timer = setInterval(tick, 400); }
  }
  function stop(done) {
    active = Math.max(0, active - 1);
    if (active) return;
    clearInterval(timer);
    if (done) { box.classList.remove('ld-ind'); fill.style.width = '100%'; pct.textContent = '100%'; label.textContent = 'Concluído'; setTimeout(function () { if (!active) box.hidden = true; }, 350); }
    else box.hidden = true;
  }

  window.Progress = {
    // igual ao fetch(), mas mostra o progresso; devolve { ok, status, json() }
    fetch: async function (url, opts) {
      start(url); var t = Date.now(), ok = false;
      try {
        var res = await fetch(url, opts);
        var text = await res.text(), data;
        try { data = JSON.parse(text); } catch (e) { data = { error: 'Resposta inesperada do servidor: ' + text.slice(0, 200) }; }
        if (res.ok) setLast(url, Date.now() - t);
        ok = true;
        return { ok: res.ok, status: res.status, json: async function () { return data; } };
      } finally { stop(ok); }
    }
  };
})();
