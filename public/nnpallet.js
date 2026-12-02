/* Conversao de ficheiros de paletes do fabricante para a estrutura NNPallet do Compass.
   Funciona no browser (window.NNPallet) e em Node (para testes). Recebe a biblioteca XLSX por parametro. */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.NNPallet = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  // Estrutura de destino (igual ao ficheiro NNPallet_BNA-SEDE_20261127_6700000955.xlsx; "SUFFIC" e a grafia do modelo)
  var HEADERS = ['Pallet Prefix', 'Pallet Number', 'Box Prefix', 'BOX ID', 'QUANTITY', 'CURRENCY CODE', 'DENOMINATION', 'SERIES', 'PREFIX', 'SUFFIC', 'STARTING #'];
  var KEYS = ['palletPrefix', 'palletNumber', 'boxPrefix', 'boxId', 'quantity', 'currency', 'denomination', 'series', 'prefix', 'suffix', 'starting'];
  var FIXED = { palletPrefix: 'B', boxPrefix: 'B', series: 2020 };
  var NUMERIC = { palletNumber: 1, boxId: 1, quantity: 1, series: 1, starting: 1 };
  var OPTIONAL = { suffix: 1 };
  var MATCH = {
    palletPrefix: function (n) { return n === 'PALLETPREFIX'; },
    palletNumber: function (n) { return n === 'PALLETNUMBER'; },
    boxPrefix: function (n) { return n === 'BOXPREFIX'; },
    boxId: function (n) { return n === 'BOXID'; },
    quantity: function (n) { return n === 'QUANTITY'; },
    currency: function (n) { return n === 'CURRENCYCODE' || n === 'CURRENCY'; },
    denomination: function (n) { return n === 'DENOMINATION'; },
    series: function (n) { return n === 'SERIES'; },
    prefix: function (n) { return n === 'PREFIX'; },
    suffix: function (n) { return n === 'SUFFIX' || n === 'SUFFIC'; },
    starting: function (n) { return n.indexOf('STARTING') === 0; }
  };
  var norm = function (s) { return String(s == null ? '' : s).toUpperCase().replace(/[^A-Z0-9]/g, ''); };
  var label = function (k) { return HEADERS[KEYS.indexOf(k)]; };
  var blank = function (v) { return v === undefined || v === null || (typeof v === 'string' && v.trim() === ''); };

  // Leitor de celulas: usa o valor guardado pelo Excel; se nao existir, calcula formulas simples (=A3, =D3+1, =K3+10000)
  function makeReader(XLSX, ws) {
    var mergeTop = {};
    (ws['!merges'] || []).forEach(function (m) {
      for (var r = m.s.r; r <= m.e.r; r++) for (var c = m.s.c; c <= m.e.c; c++) if (r !== m.s.r || c !== m.s.c) mergeTop[r + ',' + c] = { r: m.s.r, c: m.s.c };
    });
    var memo = {}, visiting = {};
    function get(r, c) {
      var k = r + ',' + c;
      if (Object.prototype.hasOwnProperty.call(memo, k)) return memo[k];
      var top = mergeTop[k], v;
      if (top) v = get(top.r, top.c);
      else {
        var cell = ws[XLSX.utils.encode_cell({ r: r, c: c })];
        if (!cell) v = undefined;
        else if (cell.f && (cell.t === 'z' || cell.v === undefined || cell.v === null)) v = evalF(String(cell.f), r, c, k);   // formula sem valor guardado
        else if (cell.v !== undefined && cell.v !== null && cell.t !== 'e' && cell.t !== 'z') v = cell.v;
        else v = undefined;
      }
      memo[k] = v;
      return v;
    }
    function evalF(f, r, c, k) {
      var addr = XLSX.utils.encode_cell({ r: r, c: c });
      if (visiting[k]) throw new Error('Fórmula circular na célula ' + addr + '.');
      var m = f.trim().replace(/^=/, '').replace(/\$/g, '').match(/^([A-Za-z]{1,3})(\d+)\s*(?:([+-])\s*(\d+(?:\.\d+)?))?$/);
      if (!m) throw new Error('Fórmula não suportada na célula ' + addr + ' (=' + f + '). Abre o ficheiro no Excel, guarda-o e tenta de novo.');
      visiting[k] = true;
      var ref = XLSX.utils.decode_cell(m[1].toUpperCase() + m[2]);
      var v = get(ref.r, ref.c);
      if (m[3]) { var n = Number(m[4]); v = Number(v) + (m[3] === '+' ? n : -n); }
      delete visiting[k];
      return v;
    }
    return get;
  }

  // Procura a linha de cabecalho (pode ocupar 2 linhas unidas) e as colunas pelo nome
  function locate(XLSX, ws, get) {
    if (!ws || !ws['!ref']) return { missing: HEADERS.slice() };
    var range = XLSX.utils.decode_range(ws['!ref']), bestMissing = null;
    for (var r = range.s.r; r <= Math.min(range.e.r, range.s.r + 29); r++) {
      var map = {};
      for (var c = range.s.c; c <= range.e.c; c++) {
        var n = norm(get(r, c));
        if (!n) continue;
        KEYS.forEach(function (k) { if (map[k] === undefined && MATCH[k](n)) map[k] = c; });
      }
      if (map.boxId === undefined) continue;
      var missing = KEYS.filter(function (k) { return !OPTIONAL[k] && map[k] === undefined; }).map(label);
      if (!missing.length) {
        // o cabecalho pode ocupar varias linhas unidas (ex.: A1:A2): os dados comecam depois delas
        var end = r;
        (ws['!merges'] || []).forEach(function (m) { if (m.s.r === r && m.e.r > end) end = m.e.r; });
        return { headerRow: r, headerEnd: end, cols: map, range: range };
      }
      if (!bestMissing || missing.length < bestMissing.length) bestMissing = missing;
    }
    return { missing: bestMissing };
  }

  function normValue(key, raw, problems, rowNo) {
    if (blank(raw)) return NUMERIC[key] ? undefined : (OPTIONAL[key] ? '' : undefined);
    if (NUMERIC[key]) {
      if (typeof raw === 'number') return raw;
      var s = String(raw).replace(/[\s ]/g, '');
      if (/^-?\d+(\.\d+)?$/.test(s)) return Number(s);
      problems.push('Linha ' + rowNo + ': ' + label(key) + ' “' + raw + '” não é um número.');
      return String(raw).trim();
    }
    return typeof raw === 'string' ? raw.trim() : String(raw);
  }

  function convert(XLSX, data) {
    var wb;
    try { wb = XLSX.read(data, { type: 'array', cellFormula: true, cellStyles: false, sheetStubs: true }); }
    catch (e) { throw new Error('Não consegui abrir o ficheiro. Confirma que é um Excel (.xlsx) válido.'); }
    var found = null, lastMissing = null, get;
    for (var i = 0; i < wb.SheetNames.length && !found; i++) {
      var ws = wb.Sheets[wb.SheetNames[i]];
      var g = makeReader(XLSX, ws);
      var loc = locate(XLSX, ws, g);
      if (loc.cols) found = { sheet: wb.SheetNames[i], ws: ws, get: g, loc: loc };
      else if (loc.missing && (!lastMissing || loc.missing.length < lastMissing.length)) lastMissing = loc.missing;
    }
    if (!found) {
      throw new Error(lastMissing && lastMissing.length < HEADERS.length
        ? 'Não encontrei estas colunas no ficheiro: ' + lastMissing.join(', ') + '.'
        : 'Não encontrei o cabeçalho esperado (Pallet Prefix, Pallet Number, Box Prefix, BOX ID, QUANTITY, …). Confirma que é o ficheiro do fabricante.');
    }
    get = found.get;
    var cols = found.loc.cols, range = found.loc.range, errors = [], warnings = [], info = [];
    var rows = [], srcRows = [], keysUsed = KEYS.filter(function (k) { return cols[k] !== undefined; });
    var probs = [];

    try {
      for (var r = found.loc.headerEnd + 1; r <= range.e.r; r++) {
        var raw = {}, any = false;
        keysUsed.forEach(function (k) { var v = get(r, cols[k]); raw[k] = v; if (!blank(v)) any = true; });
        if (!any) continue;
        var o = {};
        KEYS.forEach(function (k) { o[k] = cols[k] === undefined ? (OPTIONAL[k] ? '' : undefined) : normValue(k, raw[k], probs, r + 1); });
        // regras Compass: prefixo base "B" (o espaço/junto escolhe-se em applyFormat) e série fixa
        o.palletPrefix = FIXED.palletPrefix; o.boxPrefix = FIXED.boxPrefix; o.series = FIXED.series;
        rows.push(KEYS.map(function (k) { return o[k] === undefined ? '' : o[k]; }));
        o._row = r + 1;
        srcRows.push(o);
      }
    } catch (e) {
      if (e instanceof RangeError) throw new Error('O ficheiro tem fórmulas demasiado encadeadas. Abre-o no Excel, guarda-o e tenta de novo.');
      throw e;
    }

    if (!rows.length) errors.push('Não há linhas de dados por baixo do cabeçalho.');
    probs.slice(0, 5).forEach(function (p) { errors.push(p); });
    if (probs.length > 5) errors.push('… e mais ' + (probs.length - 5) + ' valores que não são números.');

    // campos obrigatorios em falta
    var req = KEYS.filter(function (k) { return !OPTIONAL[k]; }), miss = {};
    srcRows.forEach(function (o) { req.forEach(function (k) { if (blank(o[k])) (miss[k] = miss[k] || []).push(o._row); }); });
    Object.keys(miss).forEach(function (k) {
      errors.push(label(k) + ' em falta em ' + miss[k].length + ' linha(s) (ex.: linha ' + miss[k].slice(0, 3).join(', ') + ').');
    });

    // verificacoes de consistencia (avisos)
    var seen = {}, dup = [];
    srcRows.forEach(function (o) { if (blank(o.boxId)) return; if (seen[o.boxId]) dup.push(o.boxId); seen[o.boxId] = 1; });
    if (dup.length) warnings.push('BOX ID repetido(s): ' + dup.slice(0, 5).join(', ') + (dup.length > 5 ? ' … (' + dup.length + ' no total)' : '') + '.');

    var gaps = 0, gapEx = [];
    for (var a = 1; a < srcRows.length; a++) {
      if (typeof srcRows[a].boxId === 'number' && typeof srcRows[a - 1].boxId === 'number' && srcRows[a].boxId !== srcRows[a - 1].boxId + 1) { gaps++; if (gapEx.length < 3) gapEx.push('linha ' + srcRows[a]._row); }
    }
    if (gaps) warnings.push('BOX ID não consecutivos em ' + gaps + ' ponto(s) (' + gapEx.join(', ') + ').');

    var jumps = 0, jumpEx = [];
    for (var b = 1; b < srcRows.length; b++) {
      var p = srcRows[b - 1], q = srcRows[b];
      if (p.series === q.series && p.prefix === q.prefix && typeof p.starting === 'number' && typeof q.starting === 'number' && typeof p.quantity === 'number' && q.starting !== p.starting + p.quantity) {
        jumps++; if (jumpEx.length < 3) jumpEx.push('linha ' + q._row);
      }
    }
    if (jumps) warnings.push('STARTING # não segue a QUANTITY em ' + jumps + ' ponto(s) da mesma série/prefixo (' + jumpEx.join(', ') + ').');

    var pallets = [], palCount = {}, palRuns = 0, lastPal = null;
    srcRows.forEach(function (o) {
      if (o.palletNumber !== lastPal) { palRuns++; lastPal = o.palletNumber; }
      if (palCount[o.palletNumber] === undefined) { palCount[o.palletNumber] = 0; pallets.push(o.palletNumber); }
      palCount[o.palletNumber]++;
    });
    if (palRuns > pallets.length) warnings.push('Há paletes cujas caixas aparecem em blocos separados.');
    var sizes = {}, common = 0, commonN = 0;
    pallets.forEach(function (pn) { sizes[palCount[pn]] = (sizes[palCount[pn]] || 0) + 1; });
    Object.keys(sizes).forEach(function (s) { if (sizes[s] > commonN) { commonN = sizes[s]; common = Number(s); } });
    var odd = pallets.filter(function (pn) { return palCount[pn] !== common; });
    if (odd.length && pallets.length > 1) info.push('Paletes com número diferente de caixas (a maioria tem ' + common + '): ' + odd.slice(0, 5).map(function (pn) { return pn + ' (' + palCount[pn] + ')'; }).join(', ') + (odd.length > 5 ? ' …' : '') + '.');

    var uniq = function (k) { var u = [], s = {}; srcRows.forEach(function (o) { var v = o[k]; if (!blank(v) && !s[v]) { s[v] = 1; u.push(v); } }); return u; };
    var stats = {
      boxes: rows.length,
      pallets: pallets.length,
      palletFirst: pallets[0], palletLast: pallets[pallets.length - 1],
      quantity: srcRows.reduce(function (t, o) { return t + (typeof o.quantity === 'number' ? o.quantity : 0); }, 0),
      denominations: uniq('denomination'), currencies: uniq('currency'), series: uniq('series'), prefixes: uniq('prefix'),
      boxFirst: srcRows.length ? srcRows[0].boxId : undefined, boxLast: srcRows.length ? srcRows[srcRows.length - 1].boxId : undefined
    };
    info.unshift('Ficheiro reconhecido: folha “' + found.sheet + '”, cabeçalho na linha ' + (found.loc.headerRow + 1) + (found.loc.headerEnd > found.loc.headerRow ? ' (até à ' + (found.loc.headerEnd + 1) + ')' : '') + ', ' + rows.length + ' linhas de dados.');
    return { sheet: found.sheet, headerRow: found.loc.headerRow + 1, rows: rows, stats: stats, errors: errors, warnings: warnings, info: info };
  }

  function toBuffer(XLSX, rows) {
    var ws = XLSX.utils.aoa_to_sheet([HEADERS].concat(rows));
    var wb = XLSX.utils.book_new();
    XLSX.utils.book_append_sheet(wb, ws, 'Sheet1');
    return XLSX.write(wb, { bookType: 'xlsx', type: 'array', compression: true, bookSST: true });   // textos partilhados, como no modelo (SUFFIC vazio fica como texto vazio)
  }

  var part = function (s) { return String(s == null ? '' : s).trim().replace(/\s+/g, '-').replace(/[^A-Za-z0-9_-]/g, ''); };
  function ymd(d) { d = d || new Date(); return d.getFullYear() + ('0' + (d.getMonth() + 1)).slice(-2) + ('0' + d.getDate()).slice(-2); }
  // NNPallet_<fornecedor>_<AAAAMMDD>_<PO>.xlsx
  function buildName(supplier, po, date) {
    var s = part(supplier), p = part(po), problems = [];
    if (!s) problems.push('Indica o fornecedor.');
    if (!p) problems.push('Indica a PO.');
    return { ok: !problems.length, problems: problems, name: 'NNPallet_' + (s || 'FORNECEDOR') + '_' + ymd(date) + '_' + (p || 'PO') + '.xlsx' };
  }

  // fmt: { palletPrefix:'B', palletSep:'' | ' ' | '\u00a0', boxPrefix:'B', boxSep:'' | ' ' | '\u00a0' }
  // O prefixo gravado no Excel = texto + separador. Com separador vazio o Compass mostra "B251"; com espaço, "B 251".
  function applyFormat(rows, fmt) {
    fmt = fmt || {};
    var P = String(fmt.palletPrefix == null ? FIXED.palletPrefix : fmt.palletPrefix).trim(), ps = fmt.palletSep || '';
    var B = String(fmt.boxPrefix == null ? FIXED.boxPrefix : fmt.boxPrefix).trim(), bs = fmt.boxSep || '';
    // 'lead' = espaço normal no INÍCIO do número (texto " 251")
    // 'mid'  = espaço no MEIO: prefixo "B 2" + número "51" (o prefixo acaba num dígito, não há espaço nas pontas)
    function one(pre, sep, n) {
      var s = String(n);
      if (sep === 'lead') return [pre, ' ' + s];
      if (sep === 'mid' && s.length > 1) { var rest = s.slice(1); return [pre + ' ' + s.charAt(0), rest.charAt(0) === '0' ? rest : Number(rest)]; }
      return [pre + (sep === 'mid' ? ' ' : sep), n];
    }
    return rows.map(function (r) {
      var c = r.slice(), p = one(P, ps, r[1]), b = one(B, bs, r[3]);
      c[0] = p[0]; c[1] = p[1]; c[2] = b[0]; c[3] = b[1];
      return c;
    });
  }

  return { HEADERS: HEADERS, convert: convert, toBuffer: toBuffer, buildName: buildName, ymd: ymd, applyFormat: applyFormat };
});
