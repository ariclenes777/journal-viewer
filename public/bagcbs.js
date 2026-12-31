/* Acrescenta ao ecra "Consultar barcode" o campo "CBS (cofre)": a caixa em que cada saco entrou no cofre.
   Le /api/bagcbs depois de cada verificacao. Nao altera nada na base de dados. */
(function () {
  var out = document.getElementById('out');
  if (!out || !window.MutationObserver) return;
  var lastSig = '';

  function esc(s) { return String(s).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
  function k(s) { return String(s == null ? '' : s).trim().toLowerCase(); }
  function fmt(v) {
    var m = String(v || '').match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/);
    return m ? m[3] + '-' + m[2] + '-' + m[1] + ' ' + m[4] + ':' + m[5] : String(v || '');
  }

  // Resumo: as CBS com destino cofre (primeira vez de cada uma); se nao houver, todas as CBS com a primeira data
  function summary(rows) {
    if (!rows.length) return { text: 'Sem registo', vault: false };
    var vault = rows.filter(function (r) { return /vault/i.test(r.Destino || ''); });
    var use = vault.length ? vault : rows, seen = {}, lines = [];
    use.forEach(function (r) {
      var c = String(r.CBS || '').trim();
      if (!c || seen[c]) return;
      seen[c] = 1;
      lines.push(c + '  (' + fmt(r.DataHora) + ')');
    });
    return { text: lines.join('\n') + (vault.length ? '' : '\nsem entrada no cofre registada'), vault: vault.length > 0 };
  }

  function addFact(res, label, text) {
    var old = res.querySelector('[data-bagcbs]');
    if (old) old.parentNode.removeChild(old);
    var facts = res.querySelector('.facts');
    if (!facts) {
      facts = document.createElement('div');
      facts.className = 'facts';
      var code = res.querySelector('.code');
      (code && code.parentNode ? code.parentNode : res).appendChild(facts);
    }
    var f = document.createElement('div');
    f.className = 'f key';
    f.setAttribute('data-bagcbs', '1');
    f.innerHTML = '<div class="k">' + esc(label) + '</div><div class="v" style="white-space:pre-line">' + esc(text) + '</div>';
    facts.appendChild(f);
  }

  function load() {
    var res = Array.prototype.slice.call(out.querySelectorAll('.res'));
    var items = res.map(function (r) { var c = r.querySelector('.code'); return { el: r, code: c ? c.textContent.trim() : '' }; })
                   .filter(function (x) { return x.code; });
    if (!items.length) return;
    var sig = items.map(function (x) { return x.code; }).join(',');
    if (sig === lastSig && out.querySelector('[data-bagcbs]')) return;
    lastSig = sig;
    items.forEach(function (x) { addFact(x.el, 'CBS (cofre)', 'a procurar...'); });
    // em lotes de 100 (limite do servidor), juntando as linhas
    var codes = items.map(function (x) { return x.code; }), chunks = [];
    for (var i = 0; i < codes.length; i += 100) chunks.push(codes.slice(i, i + 100));
    Promise.all(chunks.map(function (c) {
      return fetch('/api/bagcbs?codes=' + encodeURIComponent(c.join(',')))
        .then(function (r) { return r.json().then(function (d) { if (!r.ok) throw new Error(d.error || 'Erro'); return d; }); });
    }))
      .then(function (parts) { return { rows: parts.reduce(function (a, d) { return a.concat(d.rows || []); }, []) }; })
      .then(function (d) {
        items.forEach(function (x) {
          var rows = (d.rows || []).filter(function (r) { return k(r.Saco) === k(x.code); });
          addFact(x.el, 'CBS (cofre)', summary(rows).text);
        });
      })
      .catch(function (e) { items.forEach(function (x) { addFact(x.el, 'CBS (cofre)', 'Erro: ' + e.message); }); });
  }

  new MutationObserver(function () { setTimeout(load, 0); }).observe(out, { childList: true });
})();
