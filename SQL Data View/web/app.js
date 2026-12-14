'use strict';
// SQL Data View - istemci. Sunucu yalnizca SELECT calistirir; buradan serbest SQL gonderilmez.

const $ = (id) => document.getElementById(id);
const LARGE_TABLE_ROWS = 200000;

const state = {
  connections: [],      // kayitli baglantilar (sifresiz)
  databases: [],
  tables: [],           // [{schema,name,type,rows}]
  activeKey: null,      // "schema.name" anahtari
  data: null,           // {columns, rows, rowCount, elapsedMs}
  prevRows: null,       // canli modda degisen hucreleri isaretlemek icin
  sort: { col: -1, dir: 1 },
  page: 0,
  loading: false,
  liveTimer: null,
};

// ---------------------------------------------------------------- API
async function api(path, body) {
  const opt = { method: body === undefined ? 'GET' : 'POST', headers: { 'X-SDV': '1' } };
  if (body !== undefined) {
    opt.headers['Content-Type'] = 'application/json';
    opt.body = JSON.stringify(body);
  }
  let res;
  try {
    res = await fetch(path, opt);
  } catch (e) {
    throw new Error('Sunucuya ulaşılamadı. start.bat penceresi açık mı?');
  }
  const txt = await res.text();
  let json;
  try { json = JSON.parse(txt); } catch { throw new Error('Geçersiz yanıt: ' + txt.slice(0, 200)); }
  if (!res.ok || json.error) throw new Error(json.error || ('HTTP ' + res.status));
  return json;
}

// Sunucunun {columns, rows} biciminden nesne dizisine
function toObjects(r) {
  return r.rows.map((row) => Object.fromEntries(r.columns.map((c, i) => [c.name, row[i]])));
}

// ---------------------------------------------------------------- Baglanti formu
function formConn(includePassword = true) {
  const c = {
    name: $('fName').value.trim(),
    server: $('fServer').value.trim(),
    auth: $('fAuth').value,
    user: $('fUser').value.trim(),
    connectTimeout: Number($('fConnTimeout').value) || 15,
    queryTimeout: Number($('fQueryTimeout').value) || 120,
  };
  if (includePassword && $('fPassword').value) c.password = $('fPassword').value;
  return c;
}

function savedConn() {
  const name = $('fName').value.trim().toLowerCase();
  return state.connections.find((c) => (c.name || '').toLowerCase() === name) || null;
}

function fillForm(c) {
  c = c || {};
  $('fName').value = c.name || '';
  $('fServer').value = c.server || '';
  $('fAuth').value = c.auth || 'windows';
  $('fUser').value = c.user || '';
  $('fPassword').value = '';
  $('fPassword').placeholder = c.hasPassword ? '•••••• (kayıtlı)' : '';
  $('fConnTimeout').value = c.connectTimeout || 15;
  $('fQueryTimeout').value = c.queryTimeout || 120;
  updateAuthFields();
}

function updateAuthFields() {
  $('sqlAuthFields').style.display = $('fAuth').value === 'sql' ? '' : 'none';
}

function renderSaved(selectName) {
  const sel = $('savedSelect');
  sel.innerHTML = '';
  const o0 = new Option(state.connections.length ? '— kayıtlı bağlantı seçin —' : '— kayıtlı bağlantı yok —', '');
  sel.add(o0);
  for (const c of state.connections) sel.add(new Option(c.name, c.name));
  sel.value = selectName || '';
}

function setMsg(text, kind) {
  const m = $('connMsg');
  m.textContent = text || '';
  m.className = 'msg ' + (kind || '');
}

function setStatus(text, kind) {
  const s = $('status');
  s.textContent = text;
  s.className = 'status ' + (kind || '');
}

async function loadConnections() {
  const r = await api('/api/connections');
  state.connections = r.connections || [];
  renderSaved(r.last);
  const last = state.connections.find((c) => c.name === r.last);
  if (last) {
    fillForm(last);
    connectAndLoad(true);
  } else {
    fillForm({ server: '.\\WINCC', auth: 'windows' });
  }
}

async function saveConnection(extra) {
  const base = savedConn();
  const body = Object.assign({}, formConn(true), {
    database: $('dbSelect').value || (base && base.database) || '',
    selected: (base && base.selected) || {},
  }, extra || {});
  if (!body.name) throw new Error('Bağlantı adı girin.');
  const r = await api('/api/connections', body);
  state.connections = r.connections || [];
  renderSaved(body.name);
  const now = savedConn();
  $('fPassword').value = '';
  $('fPassword').placeholder = now && now.hasPassword ? '•••••• (kayıtlı)' : '';
}

// Secili tablolar: { "<veritabani>": ["schema.name", ...] }
function selectedSet() {
  const c = savedConn();
  const db = $('dbSelect').value;
  const list = (c && c.selected && c.selected[db]) || state.unsavedSelected?.[db] || [];
  return new Set(list);
}

async function persistSelection(set) {
  const db = $('dbSelect').value;
  const c = savedConn();
  if (!c) {
    state.unsavedSelected = state.unsavedSelected || {};
    state.unsavedSelected[db] = [...set];
    setMsg('Seçimler bağlantıyı kaydettiğinizde saklanır.', '');
    return;
  }
  const selected = Object.assign({}, c.selected || {});
  selected[db] = [...set];
  // Yalnizca secim ve veritabani guncellenir; formdaki kaydedilmemis degisiklikler yazilmaz.
  const body = Object.assign({}, c, { selected, database: db });
  delete body.hasPassword;
  const r = await api('/api/connections', body);
  state.connections = r.connections || [];
}

// ---------------------------------------------------------------- Veritabani / tablolar
async function connectAndLoad(silent) {
  stopLive();
  if (!silent) setMsg('Bağlanılıyor…');
  try {
    const t = toObjects(await api('/api/test', { conn: formConn() }))[0];
    setStatus(`${t.server} · ${t.login} · SQL ${t.version}`, 'ok');
    if (!silent) setMsg('Bağlantı başarılı: ' + t.server + ' (' + t.edition + ')', 'ok');
    await loadDatabases();
  } catch (e) {
    setStatus('Bağlantı hatası', 'err');
    setMsg(e.message, 'err');
  }
}

async function loadDatabases() {
  const r = toObjects(await api('/api/databases', { conn: formConn() }));
  state.databases = r;
  renderDatabases();
  const c = savedConn();
  const want = c && c.database;
  if (want && r.some((d) => d.name === want)) $('dbSelect').value = want;
  else {
    // WinCC proje veritabanlari "CC_" ile baslar; ilkini oner
    const cc = r.find((d) => /^CC_/i.test(d.name));
    if (cc) $('dbSelect').value = cc.name;
  }
  await loadTables();
}

function renderDatabases() {
  const sel = $('dbSelect');
  const cur = sel.value;
  const showSys = $('showSystemDb').checked;
  sel.innerHTML = '';
  sel.add(new Option('— veritabanı seçin —', ''));
  for (const d of state.databases) {
    if (!showSys && d.database_id <= 4) continue;
    sel.add(new Option(d.name, d.name));
  }
  if ([...sel.options].some((o) => o.value === cur)) sel.value = cur;
}

async function loadTables() {
  const db = $('dbSelect').value;
  state.tables = [];
  state.activeKey = null;
  clearData();
  if (!db) { renderTables(); renderTabs(); return; }
  try {
    state.tables = toObjects(await api('/api/tables', { conn: formConn(), database: db }));
  } catch (e) {
    setMsg(e.message, 'err');
  }
  const sel = selectedSet();
  const first = state.tables.find((t) => sel.has(key(t)));
  state.activeKey = first ? key(first) : null;
  renderTables();
  renderTabs();
}

const key = (t) => t.schema + '.' + t.name;
const findTable = (k) => state.tables.find((t) => key(t) === k);

function renderTables() {
  const ul = $('tableList');
  const f = $('tableFilter').value.trim().toLowerCase();
  const onlySel = $('onlySelected').checked;
  const sel = selectedSet();
  ul.innerHTML = '';
  let shown = 0;
  for (const t of state.tables) {
    const k = key(t);
    if (f && !k.toLowerCase().includes(f)) continue;
    if (onlySel && !sel.has(k)) continue;
    shown++;
    const li = document.createElement('li');
    if (k === state.activeKey) li.className = 'active';
    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = sel.has(k);
    cb.title = 'Seç / kaldır';
    cb.addEventListener('click', (ev) => { ev.stopPropagation(); toggleSelected(k, cb.checked); });
    const name = document.createElement('span');
    name.className = 'tname';
    name.title = k;
    name.innerHTML = `<span class="schema">${esc(t.schema)}.</span>${esc(t.name)}`;
    const meta = document.createElement('span');
    meta.className = 'tmeta';
    meta.textContent = t.type === 'view' ? 'view' : (t.rows != null ? fmtNum(t.rows) + ' satır' : '');
    li.append(cb, name, meta);
    li.addEventListener('click', () => {
      if (!sel.has(k)) { cb.checked = true; toggleSelected(k, true); }
      setActive(k);
    });
    ul.appendChild(li);
  }
  $('tableCount').textContent = state.tables.length ? `(${shown}/${state.tables.length}, ${sel.size} seçili)` : '';
}

async function toggleSelected(k, on) {
  const set = selectedSet();
  if (on) set.add(k); else set.delete(k);
  try { await persistSelection(set); } catch (e) { setMsg(e.message, 'err'); }
  if (on && !state.activeKey) state.activeKey = k;
  if (!on && state.activeKey === k) {
    state.activeKey = [...selectedSet()][0] || null;
    clearData();
  }
  renderTables();
  renderTabs();
}

function setActive(k) {
  if (state.activeKey !== k) {
    stopLive();
    state.activeKey = k;
    clearData();
  }
  renderTables();
  renderTabs();
}

function renderTabs() {
  const tabs = $('tabs');
  const sel = [...selectedSet()].filter((k) => findTable(k));
  tabs.innerHTML = '';
  if (!sel.length) {
    tabs.innerHTML = '<span class="muted">Soldan tablo seçin (kutucuk). Seçimler bağlantıyla birlikte kaydedilir.</span>';
  }
  for (const k of sel) {
    const b = document.createElement('button');
    b.className = 'tab' + (k === state.activeKey ? ' active' : '');
    b.textContent = k;
    b.addEventListener('click', () => setActive(k));
    tabs.appendChild(b);
  }
  $('btnRead').disabled = !state.activeKey;
}

// ---------------------------------------------------------------- Veri okuma
async function readTable(fromLive) {
  const k = state.activeKey;
  const t = k && findTable(k);
  if (!t || state.loading) return;
  if (!fromLive && t.rows > LARGE_TABLE_ROWS &&
      !confirm(`${k} tablosunda yaklaşık ${fmtNum(t.rows)} satır var. Tamamı okunsun mu? (Bu biraz sürebilir.)`)) return;

  state.loading = true;
  $('btnRead').disabled = true;
  if (!fromLive) $('info').textContent = `${k} okunuyor…`;
  const t0 = performance.now();
  try {
    const r = await api('/api/read', { conn: formConn(), database: $('dbSelect').value, schema: t.schema, table: t.name });
    if (state.activeKey !== k) return; // bu sirada baska tablo secildi
    const sameShape = fromLive && state.data && state.data.columns.length === r.columns.length;
    state.prevRows = sameShape ? state.data.rows : null;
    if (!fromLive) { state.sort = { col: -1, dir: 1 }; state.page = 0; }
    state.data = r;
    state.lastRead = new Date();
    state.totalMs = Math.round(performance.now() - t0);
    renderData();
  } catch (e) {
    $('info').innerHTML = `<span class="err">${esc(e.message)}</span>`;
    if (fromLive) $('info').innerHTML += ' <span class="muted">(canlı yenileme devam ediyor)</span>';
  } finally {
    state.loading = false;
    $('btnRead').disabled = !state.activeKey;
  }
}

function clearData() {
  state.data = null;
  state.prevRows = null;
  $('gridwrap').innerHTML = '<div class="empty">Henüz veri yok. “Tablo oku”ya basın.</div>';
  $('pager').innerHTML = '';
  $('info').textContent = '';
  $('btnCsv').disabled = true;
}

// Filtre + siralama uygulanmis satir indeksleri
function viewIndexes() {
  const d = state.data;
  let idx = d.rows.map((_, i) => i);
  const f = $('dataFilter').value.trim().toLowerCase();
  if (f) {
    idx = idx.filter((i) => d.rows[i].some((v) => v != null && String(v).toLowerCase().includes(f)));
  }
  const { col, dir } = state.sort;
  if (col >= 0) {
    const cmp = new Intl.Collator('tr', { numeric: true }).compare;
    idx.sort((a, b) => {
      const x = d.rows[a][col], y = d.rows[b][col];
      if (x == null && y == null) return 0;
      if (x == null) return -dir;
      if (y == null) return dir;
      if (typeof x === 'number' && typeof y === 'number') return (x - y) * dir;
      return cmp(String(x), String(y)) * dir;
    });
  }
  return idx;
}

const NUM_TYPES = /^(int|bigint|smallint|tinyint|decimal|numeric|float|real|money|smallmoney|bit)$/i;

function renderData() {
  const d = state.data;
  if (!d) return;
  const idx = viewIndexes();
  const size = Number($('pageSize').value);
  const pages = size ? Math.max(1, Math.ceil(idx.length / size)) : 1;
  if (state.page >= pages) state.page = pages - 1;
  const start = size ? state.page * size : 0;
  const slice = size ? idx.slice(start, start + size) : idx;
  const prev = state.prevRows;
  const numCol = d.columns.map((c) => NUM_TYPES.test(c.type));

  const parts = ['<table class="grid"><thead><tr><th class="rn">#</th>'];
  d.columns.forEach((c, i) => {
    const cls = state.sort.col === i ? (state.sort.dir > 0 ? 'sorted-asc' : 'sorted-desc') : '';
    parts.push(`<th data-col="${i}" class="${cls}" title="Sıralamak için tıklayın">${esc(c.name)}<span class="ctype">${esc(c.type)}</span></th>`);
  });
  parts.push('</tr></thead><tbody>');
  for (const ri of slice) {
    const row = d.rows[ri];
    const p = prev && prev[ri];
    parts.push(`<tr><td class="rn">${ri + 1}</td>`);
    for (let ci = 0; ci < row.length; ci++) {
      const v = row[ci];
      let cls = numCol[ci] ? 'num' : '';
      if (p && p[ci] !== v) cls += ' changed';
      if (v == null) parts.push(`<td class="null ${cls}">NULL</td>`);
      else {
        const s = typeof v === 'boolean' ? (v ? '1' : '0') : String(v);
        parts.push(`<td class="${cls}" title="${s.length > 60 ? esc(s) : ''}">${esc(s)}</td>`);
      }
    }
    parts.push('</tr>');
  }
  parts.push('</tbody></table>');

  const wrap = $('gridwrap');
  const scroll = [wrap.scrollTop, wrap.scrollLeft];
  wrap.innerHTML = d.rows.length ? parts.join('') : '<div class="empty">Tablo boş (0 satır).</div>';
  [wrap.scrollTop, wrap.scrollLeft] = scroll;
  wrap.querySelectorAll('th[data-col]').forEach((th) => th.addEventListener('click', () => {
    const c = Number(th.dataset.col);
    state.sort = state.sort.col === c ? { col: c, dir: -state.sort.dir } : { col: c, dir: 1 };
    renderData();
  }));

  const filtered = idx.length !== d.rows.length ? ` · filtre: ${fmtNum(idx.length)} eşleşme` : '';
  const live = state.liveTimer ? ' · <span class="live-dot">● canlı</span>' : '';
  $('info').innerHTML = `<b>${esc(state.activeKey)}</b> · ${fmtNum(d.rowCount)} satır, ${d.columns.length} sütun${filtered}` +
    ` · SQL ${d.elapsedMs} ms, toplam ${state.totalMs} ms · son okuma ${state.lastRead.toLocaleTimeString('tr-TR')}${live}`;

  const pg = $('pager');
  pg.innerHTML = '';
  if (size && pages > 1) {
    const mk = (label, p, dis) => {
      const b = document.createElement('button');
      b.textContent = label; b.disabled = dis;
      b.addEventListener('click', () => { state.page = p; renderData(); $('gridwrap').scrollTop = 0; });
      return b;
    };
    pg.append(
      mk('«', 0, state.page === 0), mk('‹', state.page - 1, state.page === 0),
      Object.assign(document.createElement('span'), { textContent: `Sayfa ${state.page + 1} / ${pages} (${fmtNum(start + 1)}–${fmtNum(Math.min(start + size, idx.length))})` }),
      mk('›', state.page + 1, state.page >= pages - 1), mk('»', pages - 1, state.page >= pages - 1),
    );
  }
  $('btnCsv').disabled = false;
}

// ---------------------------------------------------------------- Canli yenileme
function startLive() {
  stopLive(true);
  const sec = Math.max(1, Number($('liveSeconds').value) || 5);
  state.liveTimer = setInterval(() => readTable(true), sec * 1000);
  readTable(true);
}
function stopLive(keepCheckbox) {
  if (state.liveTimer) clearInterval(state.liveTimer);
  state.liveTimer = null;
  if (!keepCheckbox) $('liveToggle').checked = false;
}

// ---------------------------------------------------------------- CSV
function downloadCsv() {
  const d = state.data;
  if (!d) return;
  const q = (v) => {
    if (v == null) return '';
    const s = String(v);
    return /[";\n\r]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s;
  };
  const lines = [d.columns.map((c) => q(c.name)).join(';')];
  for (const i of viewIndexes()) lines.push(d.rows[i].map(q).join(';'));
  const blob = new Blob(['﻿' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  const ts = new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-');
  a.download = `${$('dbSelect').value}_${state.activeKey}_${ts}.csv`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

// ---------------------------------------------------------------- Yardimcilar
function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}
function fmtNum(n) { return Number(n).toLocaleString('tr-TR'); }

// ---------------------------------------------------------------- Olaylar
$('fAuth').addEventListener('change', updateAuthFields);
$('savedSelect').addEventListener('change', () => {
  const c = state.connections.find((x) => x.name === $('savedSelect').value);
  if (!c) return;
  fillForm(c);
  setMsg('');
  connectAndLoad(false);
});
$('btnNew').addEventListener('click', () => {
  stopLive();
  renderSaved('');
  fillForm({ server: '.\\WINCC', auth: 'windows' });
  state.databases = []; renderDatabases(); loadTables();
  setStatus('Bağlı değil'); setMsg('');
  $('fName').focus();
});
$('btnDelete').addEventListener('click', async () => {
  const name = $('savedSelect').value;
  if (!name) return setMsg('Silmek için kayıtlı bir bağlantı seçin.', 'err');
  if (!confirm(`"${name}" bağlantısı silinsin mi?`)) return;
  try {
    const r = await api('/api/connections/delete', { name });
    state.connections = r.connections || [];
    renderSaved('');
    setMsg('Silindi.', 'ok');
  } catch (e) { setMsg(e.message, 'err'); }
});
$('btnTest').addEventListener('click', () => connectAndLoad(false));
$('btnSave').addEventListener('click', async () => {
  try {
    const sel = state.unsavedSelected;
    await saveConnection(sel ? { selected: sel } : null);
    state.unsavedSelected = null;
    setMsg('Kaydedildi.', 'ok');
  } catch (e) { setMsg(e.message, 'err'); }
});
$('btnDbRefresh').addEventListener('click', () => loadDatabases().catch((e) => setMsg(e.message, 'err')));
$('showSystemDb').addEventListener('change', renderDatabases);
$('dbSelect').addEventListener('change', async () => {
  stopLive();
  await loadTables();
  const c = savedConn();
  if (c) persistSelection(selectedSet()).catch(() => {});
});
$('tableFilter').addEventListener('input', renderTables);
$('onlySelected').addEventListener('change', renderTables);
$('btnRead').addEventListener('click', () => readTable(false));
$('liveToggle').addEventListener('change', () => {
  if ($('liveToggle').checked) {
    if (!state.activeKey) { $('liveToggle').checked = false; return; }
    startLive();
  } else {
    stopLive();
    if (state.data) renderData();
  }
});
$('liveSeconds').addEventListener('change', () => { if (state.liveTimer) startLive(); });
$('dataFilter').addEventListener('input', () => { state.page = 0; if (state.data) renderData(); });
$('pageSize').addEventListener('change', () => { state.page = 0; if (state.data) renderData(); });
$('btnCsv').addEventListener('click', downloadCsv);

loadConnections().catch((e) => { setMsg(e.message, 'err'); fillForm({ server: '.\\WINCC', auth: 'windows' }); });
