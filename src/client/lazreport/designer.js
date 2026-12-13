/* lazarusWeb :: LazReport 在线设计器
   ==================================================================
   纯浏览器设计器：版面、对象、属性、撤销、剪贴板、表达式、预览全在前端；
   服务端（lwlazreport.pas）只负责 .lrf <-> JSON、排版渲染 PNG/PDF。

   坐标：模型里一律是"点"(pt, 1/72")。浏览器 CSS 像素 = pt * (96/72) * zoom。
   ================================================================== */
'use strict';

(function () {

/* ---------------- 常量 ---------------- */

const PXPT = 96 / 72;               // 1pt -> CSS px @100%
const API = '/lw/ajax/lazreport/';
const MIN_SIZE = 2;                 // 最小对象尺寸(pt)
const HANDLES = ['nw', 'n', 'ne', 'e', 'se', 's', 'sw', 'w'];

const KIND_LABEL = {
  band: '波段', memo: '文本', picture: '图片', line: '直线',
  shape: '形状', roundrect: '圆角矩形', checkbox: '复选框',
  barcode: '条码', cross: '交叉表', subreport: '子报表', addin: '对象'
};

/* 新建对象的默认尺寸与内容 */
const KIND_DEFAULT = {
  memo:      { w: 120, h: 20, text: '文本' },
  picture:   { w: 100, h: 80 },
  line:      { w: 120, h: 1 },
  shape:     { w: 90, h: 60, shapeType: 'frstRectangle' },
  roundrect: { w: 120, h: 40, text: '', roundRect: true, roundRectCurve: 8 },
  checkbox:  { w: 16, h: 16 },
  barcode:   { w: 140, h: 44, text: '123456', barType: 'bcCode128A', showText: true },
  cross:     { w: 320, h: 100 },
  subreport: { w: 120, h: 24 }
};

const BAND_PRESETS = [
  ['btReportTitle', '报表标题'], ['btReportSummary', '报表合计'],
  ['btPageHeader', '页眉'], ['btPageFooter', '页脚'],
  ['btMasterHeader', '主表头'], ['btMasterData', '主数据'],
  ['btMasterFooter', '主表尾'], ['btDetailHeader', '明细表头'],
  ['btDetailData', '明细数据'], ['btDetailFooter', '明细表尾'],
  ['btGroupHeader', '分组表头'], ['btGroupFooter', '分组表尾'],
  ['btColumnHeader', '栏表头'], ['btColumnFooter', '栏表尾'],
  ['btSubDetailHeader', '子明细表头'], ['btSubDetailData', '子明细数据'],
  ['btSubDetailFooter', '子明细表尾'], ['btCrossHeader', '交叉表头'],
  ['btCrossData', '交叉表数据'], ['btCrossFooter', '交叉表尾'],
  ['btChild', '子波段'], ['btOverlay', '覆盖层'], ['btNone', '无归属']
];

const OBJ_PRESETS = [
  ['memo', '文本'], ['picture', '图片'], ['line', '直线'],
  ['shape', '形状'], ['roundrect', '圆角矩形'], ['checkbox', '复选框'],
  ['barcode', '条码'], ['cross', '交叉表'], ['subreport', '子报表']
];

const FONT_LIST = [
  'SimHei', 'SimSun', 'Microsoft YaHei', 'KaiTi', 'FangSong', 'NSimSun',
  'Arial', 'Times New Roman', 'Courier New', 'Calibri', 'Segoe UI', 'Verdana', 'Consolas'
];

/* ---------------- 状态 ---------------- */

const S = {
  model: null,
  file: '',
  dirty: false,
  zoom: 1,
  grid: 8,
  showGrid: true,
  snap: true,
  page: 0,
  sel: [],
  meta: { datasets: [], enums: {}, bandTypes: [], functions: [], builtinVars: [] },
  lastPoint: { x: 40, y: 40 },
  insertKind: null,
  drag: null,
  clipboard: null,
  undo: [],
  redo: [],
  maxUndo: 80,
  uid: 1,
  editing: null
};

const $ = (sel, root) => (root || document).querySelector(sel);
const $$ = (sel, root) => Array.prototype.slice.call((root || document).querySelectorAll(sel));
const S_ = () => PXPT * S.zoom;          // pt -> px
const pt = px => px / S_();
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
const esc = s => String(s == null ? '' : s)
  .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
  .replace(/"/g, '&quot;');

/* 页面几何 */
const curPage = () => S.model.pages[S.page];
const pageObjects = () => curPage().objects || (curPage().objects = []);
const contentW = () => {
  const p = curPage();
  return p.width - (p.margins ? p.margins.left + p.margins.right : 0);
};

/* ---------------- 小工具 ---------------- */

function toast(msg, isErr) {
  const t = $('#toast');
  t.textContent = msg;
  t.className = isErr ? 'err' : '';
  clearTimeout(toast._t);
  toast._t = setTimeout(() => { t.className = 'hidden'; }, isErr ? 5200 : 2600);
}

function busy(on, text) {
  const b = $('#busy');
  if (on) {
    b.querySelector('span').textContent = text || '处理中…';
    b.classList.remove('hidden');
  } else {
    b.classList.add('hidden');
  }
}

async function api(name, body, method) {
  const opt = { method: method || (body ? 'POST' : 'GET'), headers: {} };
  if (body) {
    opt.headers['Content-Type'] = 'application/json; charset=utf-8';
    opt.body = JSON.stringify(body);
  }
  const r = await fetch(API + name, opt);
  const text = await r.text();
  let j;
  try { j = JSON.parse(text); } catch (e) { throw new Error('服务端返回的不是 JSON：' + text.slice(0, 200)); }
  if (!r.ok || j.ok === false) throw new Error(j.err || ('HTTP ' + r.status));
  return j;
}

/* 颜色：'#rrggbb' / 'none' */
function colorOf(v, def) {
  if (!v || v === 'none') return def || '#000000';
  return v;
}
function isNoneColor(v) { return !v || v === 'none'; }

function cssFrameStyle(v) {
  switch (v) {
    case 'frsDash': return 'dashed';
    case 'frsDot': return 'dotted';
    case 'frsDashDot': return 'dashed';
    case 'frsDashDotDot': return 'dashed';
    case 'frsDouble': return 'double';
    default: return 'solid';
  }
}

function framesCss(o) {
  const w = Math.max(1, Math.round((o.frameWidth || 1) * S_()));
  const st = cssFrameStyle(o.frameStyle);
  const c = o.frameColor || '#000000';
  let s = '';
  const f = o.frames || [];
  if (f.indexOf('top') >= 0) s += `border-top:${w}px ${st} ${c};`;
  if (f.indexOf('right') >= 0) s += `border-right:${w}px ${st} ${c};`;
  if (f.indexOf('bottom') >= 0) s += `border-bottom:${w}px ${st} ${c};`;
  if (f.indexOf('left') >= 0) s += `border-left:${w}px ${st} ${c};`;
  return s;
}

/* 对象唯一名 */
function uniqueName(prefix) {
  let n = 1;
  const all = new Set();
  S.model.pages.forEach(pg => (pg.objects || []).forEach(o => all.add((o.name || '').toLowerCase())));
  while (all.has((prefix + n).toLowerCase())) n++;
  return prefix + n;
}

/* 波段归属：按 Y 落在 [top, top+height) */
function bandAt(y) {
  const bands = pageObjects().filter(o => o.kind === 'band' && (o.visible !== false))
    .sort((a, b) => a.top - b.top);
  for (let i = 0; i < bands.length; i++) {
    const b = bands[i];
    if (y >= b.top && y <= b.top + Math.max(b.height, 4)) return b;
  }
  return null;
}

function bandsSorted() {
  return pageObjects().filter(o => o.kind === 'band').sort((a, b) => a.top - b.top);
}

/* 剪贴板/深拷贝 */
function clone(o) { return JSON.parse(JSON.stringify(o)); }

/* 送给服务端的模型：去掉前端私有字段 */
function cleanModel(model) {
  const m = model || S.model;
  return JSON.parse(JSON.stringify(m, (k, v) => (k.indexOf('__') === 0 ? undefined : v)));
}

/* ---------------- 撤销 ---------------- */

function snapshot() {
  S.undo.push(JSON.stringify(cleanModel()));
  if (S.undo.length > S.maxUndo) S.undo.shift();
  S.redo.length = 0;
  updateDirty(true);
}

function restore(json) {
  S.model = JSON.parse(json);
  S.model.pages.forEach(pg => (pg.objects || []).forEach(o => { o.__id = S.uid++; }));
  S.page = Math.min(S.page, S.model.pages.length - 1);
  S.sel = [];
  renderAll();
}

function undo() {
  if (!S.undo.length) return;
  S.redo.push(JSON.stringify(cleanModel()));
  restore(S.undo.pop());
  toast('已撤销');
}
function redo() {
  if (!S.redo.length) return;
  S.undo.push(JSON.stringify(cleanModel()));
  restore(S.redo.pop());
  toast('已重做');
}

function updateDirty(on) {
  if (on) S.dirty = true;
  $('#dirtyDot').classList.toggle('on', !!S.dirty);
}

/* ---------------- 渲染：页签/页面/波段/对象 ---------------- */

function renderAll() {
  if (!S.model) return;
  renderTabs();
  renderPage();
  renderGutter();
  renderInspector();
  renderTree();
  renderStatus();
  $('#zoomLabel').textContent = Math.round(S.zoom * 100) + '%';
  $('#chkGrid').checked = S.showGrid;
  $('#chkSnap').checked = S.snap;
  $('#fileLabel').textContent = S.file || '未命名.lrf';
}

function renderTabs() {
  const host = $('#pageTabs');
  host.innerHTML = '';
  S.model.pages.forEach((p, i) => {
    const d = document.createElement('div');
    d.className = 'tab' + (i === S.page ? ' on' : '');
    d.innerHTML = `<span>${esc(p.name || ('Page' + (i + 1)))}</span>` +
      (S.model.pages.length > 1 ? '<span class="x" title="删除页面">✕</span>' : '');
    d.addEventListener('mousedown', ev => {
      if (ev.target.classList.contains('x')) {
        ev.stopPropagation();
        removePageAt(i);
        return;
      }
      S.page = i; S.sel = []; renderAll();
    });
    d.addEventListener('contextmenu', ev => { ev.preventDefault(); tabContextMenu(ev, i); });
    d.addEventListener('dblclick', ev => { ev.preventDefault(); renamePageAt(i); });
    host.appendChild(d);
  });
  const add = document.createElement('button');
  add.className = 'addtab';
  add.textContent = '+ 页面';
  add.title = '新增页面（沿用当前页尺寸与边距）';
  add.addEventListener('click', () => addPage());
  host.appendChild(add);
}

/* overlay 是 #canvasWrap 的绝对定位子元素，而 #canvasWrap 是 flex 行：
   #bandGutter(92px) + #page + #overlay。overlay 用 inset:0 时原点是 wrap 左上角，
   比 #page 的内容原点往左多出一个 gutter 宽 —— 选择手柄、框选橡皮筋就整体左偏。
   这里每轮把 overlay 的盒子直接抄成 #page 的盒子，与 .obj 的坐标原点严格一致；
   注意不能把 overlay 移进 #page，renderPage 的 innerHTML='' 会把它一起删掉。 */
function syncOverlayBox() {
  const ov = $('#overlay'), el = $('#page');
  if (!ov || !el) return;
  ov.style.left = el.offsetLeft + 'px';
  ov.style.top = el.offsetTop + 'px';
  ov.style.width = el.offsetWidth + 'px';
  ov.style.height = el.offsetHeight + 'px';
}

function renderPage() {
  const pg = curPage();
  const sc = S_();
  const el = $('#page');
  el.style.width = (pg.width * sc) + 'px';
  el.style.height = (pg.height * sc) + 'px';
  syncOverlayBox();
  el.classList.toggle('grid', S.showGrid);
  el.style.backgroundSize = `${S.grid * sc}px ${S.grid * sc}px`;
  el.innerHTML = '';

  const m = pg.margins || { left: 36, top: 36, right: 36, bottom: 36 };
  const mdiv = document.createElement('div');
  mdiv.className = 'margins';
  mdiv.style.left = (m.left * sc) + 'px';
  mdiv.style.top = (m.top * sc) + 'px';
  mdiv.style.width = ((pg.width - m.left - m.right) * sc) + 'px';
  mdiv.style.height = ((pg.height - m.top - m.bottom) * sc) + 'px';
  el.appendChild(mdiv);

  const bands = bandsSorted();
  bands.forEach(b => {
    const strip = document.createElement('div');
    strip.className = 'bandStrip' + (S.sel.indexOf(b) >= 0 ? ' sel' : '');
    strip.style.left = (m.left * sc) + 'px';
    strip.style.width = ((pg.width - m.left - m.right) * sc) + 'px';
    strip.style.top = (b.top * sc) + 'px';
    strip.style.height = (Math.max(b.height, 2) * sc) + 'px';
    el.appendChild(strip);
  });

  pageObjects().forEach(o => {
    if (o.kind === 'band') return;
    el.appendChild(objectEl(o));
  });

  renderOverlay();
}

function objectEl(o) {
  const sc = S_();
  const d = document.createElement('div');
  d.className = 'obj' + (S.sel.indexOf(o) >= 0 ? ' sel' : '') +
    (o.visible === false ? ' hidden' : '') + ' k-' + o.kind;
  d.style.left = (o.left * sc) + 'px';
  d.style.top = (o.top * sc) + 'px';
  d.style.width = Math.max(1, o.width * sc) + 'px';
  d.style.height = Math.max(1, o.height * sc) + 'px';
  const fill = o.fillColor && o.fillColor !== 'none' ? o.fillColor : '';
  if (fill) d.style.background = fill;
  d.style.cssText += framesCss(o);
  d.dataset.oid = o.__id;

  switch (o.kind) {
    case 'memo':
    case 'roundrect': {
      const t = document.createElement('div');
      t.className = 'txt';
      const f = o.font || {};
      const span = document.createElement('span');
      span.textContent = o.text || '';
      span.style.fontFamily = (f.name || 'SimHei') + ', "Microsoft YaHei", sans-serif';
      span.style.fontSize = Math.max(1, (f.size || 10) * sc) + 'px';
      span.style.color = colorOf(f.color, '#000');
      span.style.fontWeight = (f.style || []).indexOf('bold') >= 0 ? '700' : '400';
      span.style.fontStyle = (f.style || []).indexOf('italic') >= 0 ? 'italic' : 'normal';
      if ((f.style || []).indexOf('underline') >= 0) span.style.textDecoration = 'underline';
      if ((f.style || []).indexOf('strikeout') >= 0) span.style.textDecoration = 'line-through';
      t.style.textAlign = o.alignment === 'taCenter' ? 'center'
        : (o.alignment === 'taRightJustify' ? 'right' : 'left');
      t.style.alignItems = o.layout === 'tlCenter' ? 'center'
        : (o.layout === 'tlBottom' ? 'flex-end' : 'flex-start');
      t.appendChild(span);
      d.appendChild(t);
      if (o.kind === 'roundrect') d.style.borderRadius = ((o.roundRectCurve || 8) * sc) + 'px';
      break;
    }
    case 'picture': {
      const p = o.picture;
      if (p && p.data) {
        const img = document.createElement('img');
        img.src = 'data:image/' + (p.ext === 'jpg' ? 'jpeg' : p.ext) + ';base64,' + p.data;
        img.style.width = '100%';
        img.style.height = '100%';
        img.style.objectFit = o.keepAspect ? 'contain' : 'fill';
        img.style.display = 'block';
        d.appendChild(img);
      } else {
        const ph = document.createElement('div');
        ph.className = 'ph';
        ph.textContent = '图片';
        d.appendChild(ph);
      }
      break;
    }
    case 'line': {
      const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
      svg.setAttribute('width', '100%');
      svg.setAttribute('height', '100%');
      svg.setAttribute('preserveAspectRatio', 'none');
      const ln = document.createElementNS('http://www.w3.org/2000/svg', 'line');
      ln.setAttribute('x1', '0'); ln.setAttribute('y1', '0');
      ln.setAttribute('x2', '100%'); ln.setAttribute('y2', '100%');
      ln.setAttribute('stroke', o.frameColor || '#000');
      ln.setAttribute('stroke-width', Math.max(1, (o.frameWidth || 1) * sc));
      svg.appendChild(ln);
      d.appendChild(svg);
      d.style.border = '0';
      break;
    }
    case 'shape': {
      const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
      svg.setAttribute('width', '100%');
      svg.setAttribute('height', '100%');
      svg.setAttribute('preserveAspectRatio', 'none');
      const col = o.frameColor || '#000';
      const bw = Math.max(1, (o.frameWidth || 1) * sc);
      let node;
      const t = o.shapeType || 'frstRectangle';
      if (t === 'frstEllipse') {
        node = document.createElementNS('http://www.w3.org/2000/svg', 'ellipse');
        node.setAttribute('cx', '50%'); node.setAttribute('cy', '50%');
        node.setAttribute('rx', '49%'); node.setAttribute('ry', '49%');
      } else if (t === 'frstTriangle') {
        node = document.createElementNS('http://www.w3.org/2000/svg', 'polygon');
        node.setAttribute('points', '50,0 100,100 0,100');
      } else if (t === 'frstDiagonal1' || t === 'frstDiagonal2') {
        node = document.createElementNS('http://www.w3.org/2000/svg', 'line');
        node.setAttribute('x1', '0'); node.setAttribute('y1', '0');
        node.setAttribute('x2', '100%');
        node.setAttribute('y2', '100%');
        if (t === 'frstDiagonal2') { node.setAttribute('x1', '100%'); node.setAttribute('x2', '0'); }
      } else {
        node = document.createElementNS('http://www.w3.org/2000/svg', 'rect');
        node.setAttribute('x', '0'); node.setAttribute('y', '0');
        node.setAttribute('width', '100%'); node.setAttribute('height', '100%');
        if (t === 'frstRoundRect') {
          node.setAttribute('rx', '8'); node.setAttribute('ry', '8');
        }
      }
      node.setAttribute('fill', fill || 'none');
      node.setAttribute('stroke', col);
      node.setAttribute('stroke-width', bw);
      svg.appendChild(node);
      d.appendChild(svg);
      d.style.border = '0';
      break;
    }
    case 'checkbox': {
      d.style.border = Math.max(1, (o.frameWidth || 1) * sc) + 'px solid ' + (o.frameColor || '#000');
      const c = document.createElement('div');
      c.className = 'txt';
      c.style.alignItems = 'center';
      c.style.justifyContent = 'center';
      c.style.fontSize = Math.max(8, o.height * sc * 0.9) + 'px';
      c.textContent = o.checked ? '✓' : '';
      d.appendChild(c);
      break;
    }
    case 'barcode': {
      const ph = document.createElement('div');
      ph.className = 'ph';
      ph.style.flexDirection = 'column';
      ph.style.background = '#fff';
      ph.innerHTML = '<div style="font-family:Consolas,monospace;letter-spacing:1px;font-size:10px;color:#333">▌▎▌▌▎▌ ▎▌▎▌▌</div>' +
        '<div style="color:#6b7785">条码 ' + esc(o.barType || '') + '</div>' +
        '<div style="color:#25303b;font-size:10px">' + esc(o.text || '') + '</div>';
      d.appendChild(ph);
      break;
    }
    case 'cross': {
      const ph = document.createElement('div');
      ph.className = 'ph';
      ph.style.flexDirection = 'column';
      ph.innerHTML = '<div style="font-weight:600;color:#4b5765">交叉表</div>' +
        '<div>' + esc(o.dataset || '未绑定数据集') + '</div>' +
        '<div style="font-size:9px">行:' + esc((o.rowFields || []).join(',')) +
        ' 列:' + esc((o.columnFields || []).join(',')) + '</div>';
      d.appendChild(ph);
      break;
    }
    case 'subreport': {
      const ph = document.createElement('div');
      ph.className = 'ph';
      ph.textContent = '子报表 → Page' + ((o.subPage || 0) + 1);
      d.appendChild(ph);
      break;
    }
  }

  if (o.angle) d.style.transform = 'rotate(' + (-o.angle) + 'deg)';
  return d;
}

function renderGutter() {
  const g = $('#bandGutter');
  const sc = S_();
  const h = curPage().height * sc;
  g.style.height = h + 'px';
  g.innerHTML = '';
  bandsSorted().forEach(b => {
    const l = document.createElement('div');
    l.className = 'bandLabel' + (S.sel.indexOf(b) >= 0 ? ' sel' : '');
    l.style.top = (b.top * sc) + 'px';
    l.style.height = Math.max(14, Math.max(b.height, 6) * sc) + 'px';
    l.innerHTML = '<b>' + esc(bandCaption(b.bandType)) + '</b>' +
      (b.dataset ? ' <span style="color:#9aa5b1">' + esc(b.dataset) + '</span>' : '');
    l.dataset.band = b.__id;
    const hd = document.createElement('div');
    hd.className = 'bandHandle';
    hd.dataset.bandHandle = b.__id;
    l.appendChild(hd);
    g.appendChild(l);
  });
}

function bandCaption(t) {
  const hit = BAND_PRESETS.find(x => x[0] === t);
  return hit ? hit[1] : (t || '波段');
}

function renderOverlay() {
  const ov = $('#overlay');
  if (!ov) return;
  const sc = S_();
  ov.innerHTML = '';
  const sel = S.sel;
  if (!sel.length) return;

  // 所有选中对象的框
  sel.forEach(o => {
    if (o.kind === 'band') {
      const r = document.createElement('div');
      r.className = 'selrect';
      const mg = (curPage().margins) || { left: 0, right: 0 };
      r.style.left = (mg.left * sc) + 'px';
      r.style.top = (o.top * sc) + 'px';
      r.style.width = (((curPage().width || 0) - mg.left - mg.right) * sc) + 'px';
      r.style.height = (Math.max(o.height, 2) * sc) + 'px';
      ov.appendChild(r);
      return;
    }
    const r = document.createElement('div');
    r.className = 'selrect';
    r.style.left = (o.left * sc) + 'px';
    r.style.top = (o.top * sc) + 'px';
    r.style.width = (o.width * sc) + 'px';
    r.style.height = (o.height * sc) + 'px';
    r.style.border = sel.length > 1 ? '1px dashed rgba(31,111,235,.55)' : 'none';
    r.style.background = 'transparent';
    ov.appendChild(r);
  });

  // 主选中的 8 个手柄
  const o = sel[sel.length - 1];
  if (!o || o.kind === 'band') return;
  const x = o.left * sc, y = o.top * sc, w = o.width * sc, h = o.height * sc;
  const pts = {
    nw: [x, y], n: [x + w / 2, y], ne: [x + w, y],
    e: [x + w, y + h / 2], se: [x + w, y + h], s: [x + w / 2, y + h],
    sw: [x, y + h], w: [x, y + h / 2]
  };
  HANDLES.forEach(k => {
    const d = document.createElement('div');
    d.className = 'handle ' + k;
    d.style.left = pts[k][0] + 'px';
    d.style.top = pts[k][1] + 'px';
    d.dataset.handle = k;
    ov.appendChild(d);
  });
}

function renderStatus() {
  const o = S.sel.length ? S.sel[S.sel.length - 1] : null;
  $('#stPos').textContent = `x: ${Math.round(S.lastPoint.x)}  y: ${Math.round(S.lastPoint.y)}`;
  $('#stSel').textContent = !o ? '未选中'
    : (S.sel.length > 1 ? ('已选 ' + S.sel.length + ' 个对象')
      : `${o.name || ''} · ${KIND_LABEL[o.kind] || o.kind} · ${Math.round(o.left)},${Math.round(o.top)} ` +
        `${Math.round(o.width)}×${Math.round(o.height)}`);
  $('#stPage').textContent = `第 ${S.page + 1}/${S.model.pages.length} 页 · ` +
    `${curPage().width}×${curPage().height}pt`;
}

/* ---------------- 指针交互 ---------------- */

function pagePoint(ev) {
  const r = $('#page').getBoundingClientRect();
  return { x: pt(ev.clientX - r.left), y: pt(ev.clientY - r.top) };
}

function snapVal(v) {
  if (!S.snap) return Math.round(v);
  return Math.round(v / S.grid) * S.grid;
}

function selectOnly(o) {
  S.sel = o ? [o] : [];
  renderPage(); renderGutter(); renderInspector(); renderTree(); renderStatus();
}

function toggleSelect(o) {
  const i = S.sel.indexOf(o);
  if (i >= 0) S.sel.splice(i, 1); else S.sel.push(o);
  renderPage(); renderGutter(); renderInspector(); renderTree(); renderStatus();
}

function onPointerDown(ev) {
  if (ev.button === 2) return;
  const t = ev.target;
  const sc = S_();

  if (S.editing) commitInline();

  // 波段标签 / 高度手柄
  const bl = t.closest ? t.closest('.bandLabel') : null;
  if (bl) {
    const b = findObj(+bl.dataset.band);
    if (!b) return;
    if (!ev.shiftKey) S.sel = [b]; else if (S.sel.indexOf(b) < 0) S.sel.push(b);
    const mode = t.dataset.bandHandle ? 'band-resize' : 'band-move';
    startDrag(ev, mode, b, null, pagePoint(ev));
    return;
  }

  // 缩放手柄
  const hd = t.closest ? t.closest('.handle') : null;
  if (hd) {
    const o = S.sel[S.sel.length - 1];
    if (!o) return;
    startDrag(ev, 'resize', o, hd.dataset.handle, pagePoint(ev));
    return;
  }

  // 对象
  const oe = t.closest ? t.closest('.obj') : null;
  if (oe) {
    const o = findObj(+oe.dataset.oid);
    if (!o) return;
    if (ev.shiftKey) {
      toggleSelect(o);
      if (S.sel.indexOf(o) < 0) return;
    } else if (S.sel.indexOf(o) < 0) {
      selectOnly(o);
    }
    if (ev.detail >= 2) { // 双击
      if (o.kind === 'memo' || o.kind === 'roundrect') startInline(o);
      else if (o.kind === 'band') openBandProps(o);
      else if (o.kind === 'picture') pickPicture(o);
      return;
    }
    startDrag(ev, 'move', o, null, pagePoint(ev));
    return;
  }

  // 插入模式：在页面上点击放置
  if (S.insertKind) {
    const p = pagePoint(ev);
    placeObject(S.insertKind, p.x, p.y);
    setInsertKind(null);
    return;
  }

  // 空白：框选
  const p = pagePoint(ev);
  if (!ev.shiftKey) { S.sel = []; renderPage(); renderGutter(); renderInspector(); renderTree(); renderStatus(); }
  S.drag = { mode: 'rubber', start: p, cur: p, additive: ev.shiftKey, base: S.sel.slice() };
  window.addEventListener('pointermove', onPointerMove);
  window.addEventListener('pointerup', onPointerUp);
  ev.preventDefault();
}

function findObj(id) {
  let hit = null;
  S.model.pages.forEach(pg => (pg.objects || []).forEach(o => { if (o.__id === id) hit = o; }));
  return hit;
}

function startDrag(ev, mode, o, handle, p) {
  const items = (mode === 'move' || mode === 'resize')
    ? (S.sel.indexOf(o) >= 0 ? S.sel.slice() : [o]).filter(x => x.kind !== 'band' || mode === 'move')
    : [o];
  S.drag = {
    mode, handle, start: p, moved: false,
    items: items.map(x => ({ o: x, left: x.left, top: x.top, width: x.width, height: x.height })),
    band: mode.indexOf('band') === 0 ? o : null,
    bandOrigins: null
  };
  if (mode === 'band-move') {
    // 波段移动要把下面的波段一起推走，保持版面不重叠
    const all = bandsSorted();
    const idx = all.indexOf(o);
    S.drag.bandOrigins = all.slice(idx).map(b => ({
      b, top: b.top,
      objs: pageObjects().filter(x => x.kind !== 'band' && x.top >= b.top - 0.01 && x.top <= b.top + b.height + 0.01)
        .map(x => ({ o: x, top: x.top }))
    }));
  }
  window.addEventListener('pointermove', onPointerMove);
  window.addEventListener('pointerup', onPointerUp);
  ev.preventDefault();
  ev.stopPropagation();
}

function onPointerMove(ev) {
  const d = S.drag;
  if (!d) return;
  const p = pagePoint(ev);
  S.lastPoint = p;
  const dx = p.x - d.start.x, dy = p.y - d.start.y;

  if (d.mode === 'rubber') {
    d.cur = p;
    drawRubber(d);
    return;
  }

  if (Math.abs(dx) > 0.4 || Math.abs(dy) > 0.4) {
    if (!d.moved) { snapshot(); d.moved = true; }
  }

  if (d.mode === 'move') {
    let sx = snapVal(dx), sy = snapVal(dy);
    d.items.forEach(it => {
      it.o.left = Math.round(it.left + sx);
      it.o.top = Math.round(it.top + sy);
    });
  } else if (d.mode === 'resize') {
    resizeBy(d, dx, dy);
  } else if (d.mode === 'band-move') {
    const sy = snapVal(dy);
    d.bandOrigins.forEach(g => {
      g.b.top = Math.round(g.top + sy);
      g.objs.forEach(x => { x.o.top = Math.round(x.top + sy); });
    });
  } else if (d.mode === 'band-resize') {
    const h = Math.max(4, Math.round(d.items[0].height + dy));
    d.band.height = h;
    d.items[0].height = h;
  }

  renderPage(); renderGutter(); renderStatus();
}

function resizeBy(d, dx, dy) {
  const it = d.items[0];
  const o = it.o;
  let l = it.left, t = it.top, w = it.width, h = it.height;
  const hd = d.handle;
  if (hd.indexOf('w') >= 0) { const nx = snapVal(l + dx); w += (l - nx); l = nx; }
  if (hd.indexOf('e') >= 0) { w = snapVal(l + w + dx) - l; }
  if (hd.indexOf('n') >= 0) { const ny = snapVal(t + dy); h += (t - ny); t = ny; }
  if (hd.indexOf('s') >= 0) { h = snapVal(t + h + dy) - t; }
  o.left = Math.round(l); o.top = Math.round(t);
  o.width = Math.max(MIN_SIZE, Math.round(w));
  o.height = Math.max(MIN_SIZE, Math.round(h));
}

function drawRubber(d) {
  const ov = $('#overlay');
  let r = ov.querySelector('.rubber');
  if (!r) { r = document.createElement('div'); r.className = 'rubber'; ov.appendChild(r); }
  const sc = S_();
  const x = Math.min(d.start.x, d.cur.x), y = Math.min(d.start.y, d.cur.y);
  const w = Math.abs(d.cur.x - d.start.x), h = Math.abs(d.cur.y - d.start.y);
  r.style.left = (x * sc) + 'px'; r.style.top = (y * sc) + 'px';
  r.style.width = (w * sc) + 'px'; r.style.height = (h * sc) + 'px';
  r.__rect = { x, y, w, h };
}

function onPointerUp(ev) {
  const d = S.drag;
  window.removeEventListener('pointermove', onPointerMove);
  window.removeEventListener('pointerup', onPointerUp);
  S.drag = null;
  if (!d) return;

  if (d.mode === 'rubber') {
    const r = $('#overlay .rubber');
    const rect = r ? r.__rect : null;
    if (r) r.remove();
    if (rect && (rect.w > 1 || rect.h > 1)) {
      const hit = pageObjects().filter(o => o.kind !== 'band' &&
        o.left < rect.x + rect.w && o.left + o.width > rect.x &&
        o.top < rect.y + rect.h && o.top + o.height > rect.y);
      S.sel = d.additive ? d.base.concat(hit.filter(h => d.base.indexOf(h) < 0)) : hit;
    }
    renderPage(); renderInspector(); renderTree(); renderStatus();
    return;
  }

  // 移动/缩放后：夹在页面内 + 自动扩展波段高度以包含对象
  if (d.moved) {
    normalizeAfterDrag(d);
    updateDirty(true);
  }
  renderAll();
}

function normalizeAfterDrag(d) {
  const pg = curPage();
  const m = pg.margins || { left: 0, top: 0, right: 0, bottom: 0 };
  if (d.mode === 'move' || d.mode === 'resize') {
    d.items.forEach(it => {
      const o = it.o;
      o.left = clamp(Math.round(o.left), 0, pg.width - 4);
      o.top = clamp(Math.round(o.top), 0, pg.height - 4);
      o.width = clamp(Math.round(o.width), MIN_SIZE, pg.width - o.left);
      o.height = clamp(Math.round(o.height), MIN_SIZE, pg.height - o.top);
    });
  }
  if (d.mode === 'move') growBandFor(d.items.map(x => x.o));
}

function growBandFor(objs) {
  objs.forEach(o => {
    if (o.kind === 'band') return;
    const b = bandAt(o.top + 1);
    if (!b) return;
    const need = o.top + o.height - b.top;
    if (need > b.height) b.height = Math.ceil(need);
  });
}

/* ---------------- 内联文本编辑 ---------------- */

function startInline(o) {
  if (S.editing) commitInline();
  const sc = S_();
  const pgEl = $('#page');
  const ta = document.createElement('textarea');
  ta.id = 'inlineEdit';
  ta.value = o.text || '';
  const f = o.font || {};
  ta.style.left = (o.left * sc) + 'px';
  ta.style.top = (o.top * sc) + 'px';
  ta.style.width = Math.max(40, o.width * sc) + 'px';
  ta.style.height = Math.max(18, o.height * sc) + 'px';
  ta.style.fontFamily = (f.name || 'SimHei') + ', sans-serif';
  ta.style.fontSize = Math.max(1, (f.size || 10) * sc) + 'px';
  ta.style.textAlign = o.alignment === 'taCenter' ? 'center'
    : (o.alignment === 'taRightJustify' ? 'right' : 'left');
  pgEl.appendChild(ta);
  S.editing = { o, ta };
  ta.focus();
  ta.select();
  ta.addEventListener('keydown', e => {
    if (e.key === 'Escape') { e.preventDefault(); cancelInline(); }
    else if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); commitInline(); }
    e.stopPropagation();
  });
  ta.addEventListener('blur', () => { if (S.editing) commitInline(); });
}

function commitInline() {
  const ed = S.editing;
  if (!ed) return;
  S.editing = null;
  if (ed.ta.value !== (ed.o.text || '')) {
    snapshot();
    ed.o.text = ed.ta.value;
    updateDirty(true);
  }
  ed.ta.remove();
  renderPage(); renderInspector();
}

function cancelInline() {
  const ed = S.editing;
  if (!ed) return;
  S.editing = null;
  ed.ta.remove();
}

/* ---------------- 新建/放置对象 ---------------- */

function setInsertKind(kind) {
  S.insertKind = kind;
  $$('#objPalette button').forEach(b => b.classList.toggle('active', b.dataset.kind === kind));
  $('#stHint').textContent = kind
    ? ('点击页面放置 ' + (KIND_LABEL[kind] || kind) + '，Esc 取消')
    : '单击选中 · 拖动移动 · 双击编辑文本 · Delete 删除';
}

function placeObject(kind, x, y) {
  snapshot();
  const pg = curPage();
  const def = KIND_DEFAULT[kind] || { w: 100, h: 20 };
  const o = {
    kind, className: classNameOf(kind),
    name: uniqueName(kind === 'memo' ? 'Memo' : (kind === 'roundrect' ? 'RoundRect'
      : kind === 'shape' ? 'Shape' : kind === 'line' ? 'Line' : kind.charAt(0).toUpperCase() + kind.slice(1))),
    visible: true, left: 0, top: 0, width: def.w, height: def.h,
    tag: '', urlinfo: '', flags: 3, streamMode: 0,
    fillColor: 'none', frameColor: '#000000', frameStyle: 'frsSolid', frameWidth: 1,
    frames: [], restrictions: []
  };
  Object.assign(o, JSON.parse(JSON.stringify(def)));
  o.width = def.w; o.height = def.h;

  if (kind === 'memo' || kind === 'roundrect') {
    o.text = def.text || '';
    o.font = { name: 'SimHei', size: 10, color: '#000000', charset: 1, style: [] };
    o.alignment = 'taLeftJustify'; o.layout = 'tlTop'; o.angle = 0;
    o.justify = false; o.wordWrap = true; o.wordBreak = false; o.autoSize = false;
    o.hideDuplicates = false; o.hideZeros = false; o.gapX = 0; o.gapY = 0;
    o.paragraphGap = 0; o.lineSpacing = 0; o.blankDispText = ''; o.detailReport = '';
    o.cursor = 0; o.format = 0; o.formatStr = '';
    o.onClick = ''; o.onMouseEnter = ''; o.onMouseLeave = '';
    o.highlight = { condition: '', fontStyle: 0, fontColor: 'none', fillColor: 'none' };
  }
  if (kind === 'picture') {
    o.keepAspect = true; o.centered = false; o.sharedName = ''; o.dataField = '';
  }
  if (kind === 'checkbox') { o.checked = false; o.dataField = ''; }
  if (kind === 'barcode') {
    o.barType = def.barType; o.checkSum = false; o.showText = true;
    o.zoom = 1; o.angle = 0; o.text = def.text || '';
  }
  if (kind === 'cross') {
    o.dataset = ''; o.cellFields = []; o.columnFields = []; o.rowFields = [];
    o.showColumnHeader = true; o.showColumnTotal = true; o.showCorner = true;
    o.showRowHeader = true; o.showRowTotal = true; o.showTitle = true;
    o.showGrandTotal = true; o.showTotalCHCell = true; o.showTotalRHCell = true;
  }
  if (kind === 'subreport') o.subPage = 0;

  // 放到鼠标位置，并夹在某个波段内（没有波段就自动建一个主数据带）
  o.left = Math.round(clamp(x, 0, pg.width - def.w));
  o.top = Math.round(clamp(y, 0, pg.height - def.h));
  let b = bandAt(o.top + 1);
  if (!b) b = insertBand('btMasterData', true);
  if (b) {
    o.top = Math.round(clamp(o.top, b.top, Math.max(b.top, b.top + b.height - MIN_SIZE)));
    const need = o.top + o.height - b.top;
    if (need > b.height) b.height = Math.ceil(need);
  }
  o.__id = S.uid++;
  pageObjects().push(o);
  S.sel = [o];
  updateDirty(true);
  renderAll();
}

function classNameOf(kind) {
  switch (kind) {
    case 'band': return 'TfrBandView';
    case 'memo': return 'TfrMemoView';
    case 'picture': return 'TfrPictureView';
    case 'line': return 'TfrLineView';
    case 'subreport': return 'TfrSubReportView';
    case 'shape': return 'TfrShapeView';
    case 'roundrect': return 'TfrRoundRectView';
    case 'checkbox': return 'TfrCheckBoxView';
    case 'barcode': return 'TfrBarcodeView';
    case 'cross': return 'TlrCrossView';
    default: return 'TfrMemoView';
  }
}

function insertBand(type, quiet) {
  if (!quiet) snapshot();
  const pg = curPage();
  const bands = bandsSorted();
  let top = (pg.margins ? pg.margins.top : 36);
  bands.forEach(b => { top = Math.max(top, b.top + Math.max(b.height, 4) + 2); });
  const b = {
    kind: 'band', className: 'TfrBandView',
    name: uniqueName('Band'), visible: true,
    left: 0, top: Math.round(top),
    width: contentW(), height: (type === 'btMasterData' || type === 'btDetailData') ? 20 : 18,
    tag: '', urlinfo: '', flags: 48, streamMode: 0,
    fillColor: 'none', frameColor: '#808080', frameStyle: 'frsSolid', frameWidth: 1,
    frames: [], restrictions: [],
    bandType: type, dataset: defaultDataset(), groupCondition: '', child: '',
    linesPerPage: 0, newPageAfter: false, pageBreak: false, printIfSubsetEmpty: false,
    printOnFirstPage: false, printOnLastPage: false, repeatHeader: false,
    printChildIfNotVisible: false, stretched: false,
    __id: S.uid++
  };
  pageObjects().push(b);
  if (!quiet) {
    S.sel = [b];
    updateDirty(true);
    renderAll();
  }
  return b;
}

function defaultDataset() {
  const ds = S.meta.datasets || [];
  if (!ds.length) return '';
  // 优先叫 Orders / 主表的那个；否则第一个
  const hit = ds.find(d => /order|master|main/i.test(d.name));
  return (hit || ds[0]).name;
}

/* ---------------- 剪贴板 / 删除 / 对齐 ---------------- */

function delSelection() {
  if (!S.sel.length) return;
  const del = S.sel.filter(o => o.kind !== 'band' || true);
  snapshot();
  const ids = new Set(del.map(o => o.__id));
  S.model.pages.forEach(pg => {
    pg.objects = (pg.objects || []).filter(o => !ids.has(o.__id));
  });
  S.sel = [];
  updateDirty(true);
  renderAll();
}

function copySelection(cut) {
  if (!S.sel.length) return;
  S.clipboard = S.sel.map(o => clone(o));
  if (cut) delSelection();
  toast('已复制 ' + S.clipboard.length + ' 个对象');
}

function pasteClipboard() {
  if (!S.clipboard || !S.clipboard.length) return;
  snapshot();
  const made = [];
  S.clipboard.forEach(src => {
    const o = clone(src);
    delete o.__id;
    o.left += 8; o.top += 8;
    o.name = uniqueName((o.kind === 'band' ? 'Band' : 'Obj'));
    o.__id = S.uid++;
    pageObjects().push(o);
    made.push(o);
  });
  S.sel = made;
  updateDirty(true);
  renderAll();
}

function alignSel(mode) {
  const items = S.sel.filter(o => o.kind !== 'band');
  if (items.length < 1) return;
  snapshot();
  const first = items[0];
  if (mode === 'same-width' || mode === 'same-height') {
    items.forEach(o => {
      if (mode === 'same-width') o.width = first.width;
      else o.height = first.height;
    });
  } else if (items.length > 1) {
    const L = Math.min.apply(null, items.map(o => o.left));
    const R = Math.max.apply(null, items.map(o => o.left + o.width));
    const T = Math.min.apply(null, items.map(o => o.top));
    const B = Math.max.apply(null, items.map(o => o.top + o.height));
    items.forEach(o => {
      if (mode === 'align-left') o.left = L;
      if (mode === 'align-right') o.left = R - o.width;
      if (mode === 'align-center') o.left = Math.round((L + R) / 2 - o.width / 2);
      if (mode === 'align-top') o.top = T;
      if (mode === 'align-bottom') o.top = B - o.height;
      if (mode === 'align-middle') o.top = Math.round((T + B) / 2 - o.height / 2);
    });
  }
  updateDirty(true);
  renderAll();
}

function zorder(toFront) {
  const items = S.sel.filter(o => o.kind !== "band");
  if (!items.length) return;
  const arr = pageObjects();
  snapshot();
  const keep = arr.filter(o => items.indexOf(o) < 0);
  const out = toFront ? keep.concat(items) : items.concat(keep);
  arr.length = 0;
  out.forEach(o => arr.push(o));
  updateDirty(true);
  renderPage(); renderTree();
}

/* 逐层上移/下移（原生只有置顶/置底，这里补两个更常用的） */
function stepZ(dir) {
  const items = S.sel.filter(o => o.kind !== "band");
  if (!items.length) return;
  const arr = pageObjects();
  snapshot();
  let moved = false;
  if (dir > 0) {
    for (let i = arr.length - 2; i >= 0; i--) {
      if (items.indexOf(arr[i]) >= 0 && items.indexOf(arr[i + 1]) < 0) {
        const t = arr[i]; arr[i] = arr[i + 1]; arr[i + 1] = t;
        moved = true;
      }
    }
  } else {
    for (let i = 1; i < arr.length; i++) {
      if (items.indexOf(arr[i]) >= 0 && items.indexOf(arr[i - 1]) < 0) {
        const t = arr[i]; arr[i] = arr[i - 1]; arr[i - 1] = t;
        moved = true;
      }
    }
  }
  if (!moved) return;
  updateDirty(true);
  renderPage(); renderTree();
}

/* ---------------- 对象检查器 ---------------- */

function selKind() {
  if (!S.sel.length) return null;
  const k = S.sel[S.sel.length - 1].kind;
  return S.sel.every(o => o.kind === k) ? k : 'mixed';
}

/* ---------------- 页面属性（未选中任何对象时显示） ----------------
   对齐桌面设计器 lr_desgn 的"页面属性"网格：
   Name / Width / Height / Orientation / UseMargins / Margins /
   PrintToPrevPage / ColCount / ColGap / ColWidth / LayoutOrder /
   WaterMarkText / Script / Visible / PageIndex。
   这些字段直接写在当前页对象上（curPage()），不走 setPropOnSel ——
   后者只认"选中的对象"。 */
function pageNum(prop, v, min, max, step) {
  return '<input class="num" type="number" data-ppage="' + prop + '"' +
    (min === null ? '' : ' min="' + min + '"') +
    (max === null ? '' : ' max="' + max + '"') +
    (step ? ' step="' + step + '"' : '') +
    ' value="' + (v === undefined || v === null ? '' : v) + '">';
}

function pageEnum(prop, v, list) {
  let out = '<select class="sel" data-ppage="' + prop + '">';
  (list || []).forEach(it => {
    out += '<option value="' + it.v + '"' +
      (String(it.v) === String(v) ? ' selected' : '') + '>' +
      (it.l || it.v) + '</option>';
  });
  return out + '</select>';
}

function pageChk(prop, on, label) {
  return '<label class="chk"><input type="checkbox" data-ppage="' + prop + '"' +
    (on ? ' checked' : '') + '> ' + (label || '') + '</label>';
}

function pageInspector() {
  const pg = curPage();
  const m = pg.margins || { left: 0, top: 0, right: 0, bottom: 0 };
  const en = (S.meta && S.meta.enums) || {};
  const ori = en.orientation || [{ v: 'poPortrait', l: '纵向' }, { v: 'poLandscape', l: '横向' }];
  const ord = en.layoutOrder || [{ v: 'loColumns', l: '按栏' }, { v: 'loRows', l: '按行' }];
  let h = '';

  h += grp('页面', [
    row('名称', '<input class="txt" data-ppage="name" value="' +
      String(pg.name || '').replace(/"/g, '&quot;') + '">'),
    row('宽度', pageNum('width', pg.width, 20, 10000, 1)),
    row('高度', pageNum('height', pg.height, 20, 10000, 1)),
    row('方向', pageEnum('orientation', pg.orientation, ori)),
    row('可见', pageChk('visible', pg.visible !== false, '参与输出')),
    row('纸张', pageNum('pgsize', pg.pgsize, 0, 200, 1)),
    row('页序', '<span class="muted">第 ' + (S.page + 1) + ' / ' + (S.model.pages || []).length + ' 页</span>')
  ].join(''));

  h += grp('页边距', [
    row('左', pageNum('margins.left', m.left, 0, 500, 1)),
    row('上', pageNum('margins.top', m.top, 0, 500, 1)),
    row('右', pageNum('margins.right', m.right, 0, 500, 1)),
    row('下', pageNum('margins.bottom', m.bottom, 0, 500, 1)),
    row('', pageChk('useMargins', pg.useMargins !== false, '应用页边距'))
  ].join(''));

  // 栏宽不是存的字段：LazReport 排版时按 (可用宽度 - (栏数-1)*栏间距) / 栏数
  // 现算（lr_class TfrPage.NewColumn 前那行），.lrf 里没有它，所以这里只读显示。
  const usable = (pg.width || 0) - (m.left || 0) - (m.right || 0);
  const cols = (pg.colCount || 0) > 1 ? pg.colCount : 1;
  const colW = Math.floor((usable - (cols - 1) * (pg.colGap || 0)) / cols);
  h += grp('分栏', [
    row('分栏数', pageNum('colCount', pg.colCount || 0, 0, 64, 1)),
    row('栏间距', pageNum('colGap', pg.colGap || 0, 0, 500, 1)),
    row('栏宽', '<span class="muted">' + colW + '（按栏数算出，不存盘）</span>'),
    row('栏序', pageEnum('layoutOrder', pg.layoutOrder, ord))
  ].join(''));

  h += grp('其它', [
    row('接前页', pageChk('printToPrevPage', !!pg.printToPrevPage, '打印到上一页')),
    row('水印', '<input class="txt" data-ppage="watermark" value="' +
      String(pg.watermark || '').replace(/"/g, '&quot;') + '">'),
    row('脚本', '<textarea class="area" data-ppage="script">' +
      String(pg.script || '') + '</textarea>')
  ].join(''));

  return h;
}

function bindPageInspector(host) {
  $$('[data-ppage]', host).forEach(el => {
    el.addEventListener('change', () => {
      const prop = el.dataset.ppage;
      let v;
      if (el.type === 'checkbox') {
        v = el.checked;
      } else if (el.type === 'number') {
        v = parseInt(el.value, 10);
        if (isNaN(v)) return;
        const mn = el.min === '' ? null : parseInt(el.min, 10);
        const mx = el.max === '' ? null : parseInt(el.max, 10);
        if (mn !== null && v < mn) v = mn;
        if (mx !== null && v > mx) v = mx;
        el.value = v;
      } else {
        v = el.value;
      }
      setPageProp(prop, v);
    });
  });
}

function setPageProp(prop, v) {
  const pg = curPage();
  if (prop.indexOf('.') > 0) {
    const a = prop.split('.');
    if (!pg[a[0]]) pg[a[0]] = {};
    pg[a[0]][a[1]] = v;
  } else {
    pg[prop] = v;
  }
  updateDirty(true);
  renderAll();
}

function renderInspector() {
  const host = $('#inspector');
  if (!S.sel.length) {
    // 没选对象时显示"页面属性"，与桌面设计器的属性网格对齐
    host.innerHTML = pageInspector();
    bindPageInspector(host);
    return;
  }
  const o = S.sel[S.sel.length - 1];
  const k = selKind();
  if (k === 'mixed') {
    host.innerHTML = '<div class="insp-empty">选中了不同类型的 ' + S.sel.length + ' 个对象<br>属性编辑请只选同类对象</div>';
    return;
  }

  let h = '';
  h += grp('对象', objGroup(o));
  if (o.kind !== 'band') h += grp('位置与大小', geomGroup(o));
  h += grp('边框与填充', frameGroup(o));
  if (o.kind === 'band') h += grp('波段', bandGroup(o));
  if (o.kind === 'memo' || o.kind === 'roundrect') {
    h += grp('文本与字体', textGroup(o));
    h += grp('格式', formatGroup(o));
    h += grp('高亮与事件', eventGroup(o));
  }
  if (o.kind === 'picture') h += grp('图片', pictureGroup(o));
  if (o.kind === 'shape') h += grp('形状', shapeGroup(o));
  if (o.kind === 'checkbox') h += grp('复选框', checkGroup(o));
  if (o.kind === 'barcode') h += grp('条码', barcodeGroup(o));
  if (o.kind === 'cross') h += grp('交叉表', crossGroup(o));
  if (o.kind === 'subreport') h += grp('子报表', subGroup(o));
  h += grp('其它', miscGroup(o));
  host.innerHTML = h;

  bindInspector(host);
  $$('#inspector .insp-group > h4').forEach(hd => {
    hd.addEventListener('click', () => hd.parentElement.classList.toggle('collapsed'));
  });
}

function grp(title, body) {
  return `<div class="insp-group"><h4>${esc(title)}</h4><div class="insp-body">${body}</div></div>`;
}
function row(label, inner) {
  return `<div class="row"><label title="${esc(label)}">${esc(label)}</label><div class="val">${inner}</div></div>`;
}
function numIn(path, v, min, max, step) {
  return `<input class="num" type="number" data-prop="${path}" value="${v == null ? '' : Math.round(v * 100) / 100}"` +
    (min != null ? ` min="${min}"` : '') + (max != null ? ` max="${max}"` : '') +
    ` step="${step || 1}">`;
}
function colorIn(path, v) {
  const none = isNoneColor(v);
  return `<input type="color" data-prop="${path}" value="${colorOf(v)}">` +
    `<button class="btnmini ${none ? 'on' : ''}" data-prop="${path}" data-set="none" title="透明">无</button>`;
}
function selIn(path, v, items, cls) {
  return `<select class="sel ${cls || ''}" data-prop="${path}">` +
    items.map(it => {
      // 两种来源：本地常量用 [值, 文字]，服务端 meta.enums 用 {v, l}
      const val = Array.isArray(it) ? it[0] : (it && it.v);
      const lbl = Array.isArray(it) ? it[1] : (it && it.l);
      return `<option value="${esc(val)}"${String(val) === String(v) ? ' selected' : ''}>${esc(lbl || val)}</option>`;
    }).join('') +
    '</select>';
}

function objGroup(o) {
  let h = row('名称', `<input class="txt" data-prop="name" value="${esc(o.name || '')}">`);
  h += row('类型', `<span class="muted">${esc(KIND_LABEL[o.kind] || o.kind)} · ${esc(o.className || '')}</span>`);
  h += row('可见', `<label class="chk"><input type="checkbox" data-prop="visible"${o.visible !== false ? ' checked' : ''}> 显示</label>`);
  return h;
}

function geomGroup(o) {
  let h = row('位置', `<div class="pair">${numIn('left', o.left)}${numIn('top', o.top)}</div>`);
  h += row('大小', `<div class="pair">${numIn('width', o.width, 2)}${numIn('height', o.height, 2)}</div>`);
  return h;
}

function frameGroup(o) {
  const f = o.frames || [];
  const chk = (k, lbl) => `<label class="chk"><input type="checkbox" data-frame="${k}"${f.indexOf(k) >= 0 ? ' checked' : ''}>${lbl}</label>`;
  let h = row('边框', `<div class="btns">${chk('left', '左')}${chk('top', '上')}${chk('right', '右')}${chk('bottom', '下')}</div>`);
  h += row('线型', selIn('frameStyle', o.frameStyle, (S.meta.enums.frameStyle || [
    ['frsSolid', '实线'], ['frsDash', '虚线'], ['frsDot', '点线'],
    ['frsDashDot', '点划线'], ['frsDashDotDot', '双点划线'], ['frsDouble', '双线']
  ])));
  h += row('线宽', numIn('frameWidth', o.frameWidth, 1, 10, 0.5));
  h += row('线色', colorIn('frameColor', o.frameColor));
  h += row('填充', colorIn('fillColor', o.fillColor));
  return h;
}

function bandGroup(o) {
  let h = row('波段类型', selIn('bandType', o.bandType, BAND_PRESETS));
  const dsItems = [['', '（无）']].concat((S.meta.datasets || []).map(d => [d.name, d.name]));
  h += row('数据集', selIn('dataset', o.dataset, dsItems));
  h += row('分组条件', `<div class="btns"><input class="txt" style="flex:1" data-prop="groupCondition" value="${esc(o.groupCondition || '')}" placeholder="如 [Orders.&quot;Region&quot;]">${exprBtn('groupCondition')}</div>`);
  h += row('子波段', `<input class="txt" data-prop="child" value="${esc(o.child || '')}">`);
  h += row('每页行数', numIn('linesPerPage', o.linesPerPage, 0, 999));
  h += row('选项', `<div class="btns">
    ${flagChk('newPageAfter', '后分页', o)}
    ${flagChk('pageBreak', '分栏中断', o)}
    ${flagChk('printIfSubsetEmpty', '空集也打印', o)}
    ${flagChk('printOnFirstPage', '仅首页', o)}
    ${flagChk('printOnLastPage', '仅末页', o)}
    ${flagChk('repeatHeader', '重复表头', o)}
    ${flagChk('printChildIfNotVisible', '子波段可见才打印', o)}
  </div>`);
  h += row('自动伸展', `<label class="chk"><input type="checkbox" data-prop="stretched"${o.stretched ? ' checked' : ''}> 随内容拉伸</label>`);
  return h;
}
function flagChk(prop, label, o) {
  return `<label class="chk"><input type="checkbox" data-prop="${prop}"${o[prop] ? ' checked' : ''}>${label}</label>`;
}

/* 检查器里表达式字段旁的 [ƒ…] 按钮 */
function exprBtn(path) {
  return '<button class="btnmini exprbtn" data-act-insp="expr" data-expr="' + esc(path) +
    '" title="表达式编辑器（字段 / 变量 / 函数）">ƒ…</button>';
}

function textGroup(o) {
  const f = o.font || {};
  const st = f.style || [];
  const styleBtn = (v, lbl) => `<button class="btnmini ${st.indexOf(v) >= 0 ? 'on' : ''}" data-fontstyle="${v}">${lbl}</button>`;
  let h = row('文本', `<div class="btns" style="justify-content:flex-end;margin-bottom:2px">${exprBtn('text')}</div>` +
    `<textarea class="area" data-prop="text">${esc(o.text || '')}</textarea>`);
  h += row('字体', `<input class="txt" data-prop="font.name" list="fontlist" value="${esc(f.name || 'SimHei')}">`);
  h += row('字号', numIn('font.size', f.size || 10, 1, 200, 0.5));
  h += row('样式', `<div class="btns">${styleBtn('bold', 'B')}${styleBtn('italic', 'I')}${styleBtn('underline', 'U')}${styleBtn('strikeout', 'S')}</div>`);
  h += row('字色', colorIn('font.color', f.color));
  h += row('对齐', selIn('alignment', o.alignment, (S.meta.enums.alignment || [
    ['taLeftJustify', '左'], ['taCenter', '居中'], ['taRightJustify', '右']
  ])));
  h += row('竖排', selIn('layout', o.layout, (S.meta.enums.layout || [
    ['tlTop', '上'], ['tlCenter', '居中'], ['tlBottom', '下']
  ])));
  h += row('旋转', numIn('angle', o.angle, 0, 359));
  h += row('换行', `<div class="btns">
    <label class="chk"><input type="checkbox" data-prop="wordWrap"${o.wordWrap ? ' checked' : ''}>自动换行</label>
    <label class="chk"><input type="checkbox" data-prop="wordBreak"${o.wordBreak ? ' checked' : ''}>断词</label>
    <label class="chk"><input type="checkbox" data-prop="autoSize"${o.autoSize ? ' checked' : ''}>自动高度</label>
  </div>`);
  h += row('缩字', `<div class="btns">
    <label class="chk" title="文字超出单元格时自动缩小字号（QF LazReport frflShrinkFont；预览与打印生效，设计画布按原字号显示，与桌面设计器一致）"><input type="checkbox" data-prop="shrinkFont"${o.shrinkFont ? ' checked' : ''}>自动缩小字号</label>
  </div>`);
  h += row('其它', `<div class="btns">
    <label class="chk"><input type="checkbox" data-prop="justify"${o.justify ? ' checked' : ''}>两端对齐</label>
    <label class="chk"><input type="checkbox" data-prop="hideDuplicates"${o.hideDuplicates ? ' checked' : ''}>重复隐藏</label>
    <label class="chk"><input type="checkbox" data-prop="hideZeros"${o.hideZeros ? ' checked' : ''}>零值隐藏</label>
  </div>`);
  h += row('段间距', numIn('paragraphGap', o.paragraphGap, 0, 99));
  h += row('行间距', numIn('lineSpacing', o.lineSpacing, -99, 99));
  h += row('空值文本', `<input class="txt" data-prop="blankDispText" value="${esc(o.blankDispText || '')}">`);
  return h;
}

function formatGroup(o) {
  const fmt = o.format || 0;
  const type = (fmt >> 24) & 15, style = (fmt >> 16) & 255, prec = (fmt >> 8) & 255;
  let h = row('类型', selIn('__fmttype', String(type), [
    ['0', '文本'], ['1', '数字'], ['2', '日期'], ['3', '时间'], ['4', '布尔']
  ]));
  if (type === 1) {
    h += row('样式', selIn('__fmtstyle', String(style), [
      ['0', '常规'], ['1', '固定小数'], ['2', '千分位'], ['3', '千分位+固定小数'], ['4', '自定义']
    ]));
    h += row('小数位', numIn('__fmtprec', prec, 0, 9));
  } else if (type === 2 || type === 3) {
    h += row('样式', selIn('__fmtstyle', String(style), [
      ['0', '短格式'], ['1', '长格式'], ['2', '月名格式'], ['3', '全月名'], ['4', '自定义']
    ]));
  } else if (type === 4) {
    h += row('样式', selIn('__fmtstyle', String(style), [
      ['0', '0;1'], ['1', 'No;Yes'], ['2', '_;x'], ['3', 'False;True']
    ]));
  }
  if (style === 4) {
    h += row('格式串', `<input class="txt" data-prop="formatStr" value="${esc(o.formatStr || '')}" placeholder="如 yyyy-mm-dd 或 0.00">`);
  }
  return h;
}

function eventGroup(o) {
  const hl = o.highlight || {};
  const fs = hl.fontStyle || 0;
  const btn = (bit, lbl) => `<button class="btnmini ${(fs & bit) ? 'on' : ''}" data-hlstyle="${bit}">${lbl}</button>`;
  let h = row('高亮条件', `<div class="btns"><input class="txt" style="flex:1" data-prop="highlight.condition" value="${esc(hl.condition || '')}" placeholder="如 [Orders.&quot;Amount&quot;]>1000">${exprBtn('highlight.condition')}</div>`);
  h += row('高亮样式', `<div class="btns">${btn(1, 'B')}${btn(2, 'I')}${btn(4, 'U')}${btn(8, 'S')}</div>`);
  h += row('高亮字色', colorIn('highlight.fontColor', hl.fontColor));
  h += row('高亮底色', colorIn('highlight.fillColor', hl.fillColor));
  h += row('明细报表', `<input class="txt" data-prop="detailReport" value="${esc(o.detailReport || '')}">`);
  h += row('点击脚本', `<textarea class="area" data-prop="onClick" style="height:40px">${esc(o.onClick || '')}</textarea>`);
  h += row('URL', `<input class="txt" data-prop="urlinfo" value="${esc(o.urlinfo || '')}">`);
  h += row('Tag', `<input class="txt" data-prop="tag" value="${esc(o.tag || '')}">`);
  return h;
}

function pictureGroup(o) {
  let h = row('图片', `<button class="btnmini" data-act-insp="pickpic">选择图片…</button>` +
    (o.picture && o.picture.data ? '<span class="muted" style="margin-left:6px">已嵌入</span>' : '<span class="muted" style="margin-left:6px">未选择</span>'));
  h += row('保持比例', `<label class="chk"><input type="checkbox" data-prop="keepAspect"${o.keepAspect ? ' checked' : ''}> 等比缩放</label>`);
  h += row('居中', `<label class="chk"><input type="checkbox" data-prop="centered"${o.centered ? ' checked' : ''}> 居中显示</label>`);
  h += row('共享名', `<input class="txt" data-prop="sharedName" value="${esc(o.sharedName || '')}">`);
  h += row('数据字段', `<input class="txt" data-prop="dataField" value="${esc(o.dataField || '')}" placeholder="图片类字段">`);
  return h;
}

function shapeGroup(o) {
  return row('形状', selIn('shapeType', o.shapeType, (S.meta.enums.shapeType || [
    ['frstRectangle', '矩形'], ['frstRoundRect', '圆角矩形'], ['frstEllipse', '椭圆'],
    ['frstTriangle', '三角形'], ['frstDiagonal1', '斜线＼'], ['frstDiagonal2', '斜线／']
  ])));
}

function checkGroup(o) {
  let h = row('勾选', `<label class="chk"><input type="checkbox" data-prop="checked"${o.checked ? ' checked' : ''}> 已选中</label>`);
  h += row('数据字段', `<input class="txt" data-prop="dataField" value="${esc(o.dataField || '')}">`);
  return h;
}

function barcodeGroup(o) {
  let h = row('条码类型', selIn('barType', o.barType, (S.meta.enums.barType || [['bcCode128A', 'Code128A']])));
  h += row('内容', `<textarea class="area" data-prop="text" style="height:36px">${esc(o.text || '')}</textarea>`);
  h += row('选项', `<div class="btns">
    <label class="chk"><input type="checkbox" data-prop="showText"${o.showText ? ' checked' : ''}>显示文字</label>
    <label class="chk"><input type="checkbox" data-prop="checkSum"${o.checkSum ? ' checked' : ''}>校验位</label>
  </div>`);
  h += row('缩放', numIn('zoom', o.zoom || 1, 0.3, 5, 0.1));
  h += row('旋转', numIn('angle', o.angle || 0, 0, 359));
  return h;
}

function crossGroup(o) {
  const dsItems = [['', '（无）']].concat((S.meta.datasets || []).map(d => [d.name, d.name]));
  const listIn = (path, arr) => `<input class="txt" data-prop-list="${path}" value="${esc((arr || []).join(','))}" placeholder="逗号分隔">`;
  let h = row('数据集', selIn('dataset', o.dataset, dsItems));
  h += row('行字段', listIn('rowFields', o.rowFields));
  h += row('列字段', listIn('columnFields', o.columnFields));
  h += row('值字段', listIn('cellFields', o.cellFields));
  h += row('显示', `<div class="btns">
    ${flagChk('showTitle', '标题', o)}${flagChk('showColumnHeader', '列头', o)}
    ${flagChk('showRowHeader', '行头', o)}${flagChk('showColumnTotal', '列合计', o)}
    ${flagChk('showRowTotal', '行合计', o)}${flagChk('showGrandTotal', '总计', o)}
    ${flagChk('showCorner', '角格', o)}
  </div>`);
  return h;
}

function subGroup(o) {
  const pages = S.model.pages.map((p, i) => [String(i), p.name || ('Page' + (i + 1))]);
  return row('链接页面', selIn('subPage', String(o.subPage || 0), pages));
}

function miscGroup(o) {
  const r = o.restrictions || [];
  const rc = (v, lbl) => `<label class="chk"><input type="checkbox" data-restrict="${v}"${r.indexOf(v) >= 0 ? ' checked' : ''}>${lbl}</label>`;
  return row('限制', `<div class="btns">${rc('lrrDontModify', '禁改')}${rc('lrrDontSize', '禁缩放')}${rc('lrrDontMove', '禁移动')}${rc('lrrDontDelete', '禁删')}</div>`);
}

/* 绑定检查器控件 */
function bindInspector(host) {
  // 数值/文本/下拉/复选
  $$('[data-prop]', host).forEach(el => {
    const ev = (el.tagName === 'SELECT' || el.type === 'checkbox' || el.type === 'color') ? 'change' : 'change';
    el.addEventListener(ev, () => {
      const path = el.dataset.prop;
      if (path.indexOf('__fmt') === 0) { applyFormatEdit(path, el); return; }
      if (el.dataset.set === 'none') { setPropOnSel(path, 'none'); return; }
      let v;
      if (el.type === 'checkbox') v = el.checked;
      else if (el.type === 'number') v = parseFloat(el.value) || 0;
      else v = el.value;
      setPropOnSel(path, v);
    });
  });
  $$('[data-frame]', host).forEach(el => {
    el.addEventListener('change', () => {
      S.sel.forEach(o => {
        const f = new Set(o.frames || []);
        if (el.checked) f.add(el.dataset.frame); else f.delete(el.dataset.frame);
        o.frames = Array.from(f);
      });
      afterPropChange(true);
    });
  });
  $$('[data-restrict]', host).forEach(el => {
    el.addEventListener('change', () => {
      S.sel.forEach(o => {
        const f = new Set(o.restrictions || []);
        if (el.checked) f.add(el.dataset.restrict); else f.delete(el.dataset.restrict);
        o.restrictions = Array.from(f);
      });
      afterPropChange(true);
    });
  });
  $$('[data-fontstyle]', host).forEach(el => {
    el.addEventListener('click', () => {
      const st = el.dataset.fontstyle;
      S.sel.forEach(o => {
        o.font = o.font || {};
        const a = new Set(o.font.style || []);
        if (a.has(st)) a.delete(st); else a.add(st);
        o.font.style = Array.from(a);
      });
      afterPropChange(true);
    });
  });
  $$('[data-hlstyle]', host).forEach(el => {
    el.addEventListener('click', () => {
      const bit = +el.dataset.hlstyle;
      S.sel.forEach(o => {
        o.highlight = o.highlight || { condition: '', fontStyle: 0, fontColor: 'none', fillColor: 'none' };
        o.highlight.fontStyle = (o.highlight.fontStyle || 0) ^ bit;
      });
      afterPropChange(true);
    });
  });
  $$('[data-prop-list]', host).forEach(el => {
    el.addEventListener('change', () => {
      const arr = el.value.split(',').map(s => s.trim()).filter(Boolean);
      setPropOnSel(el.dataset.propList, arr);
    });
  });
  $$('[data-act-insp]', host).forEach(el => {
    el.addEventListener('click', () => {
      const what = el.dataset.actInsp;
      if (what === 'pickpic') pickPicture(S.sel[S.sel.length - 1]);
      else if (what === 'expr') editExpressionFor(el.dataset.expr);
    });
  });
}

function setPropOnSel(path, v) {
  if (!S.sel.length) return;
  snapshot();
  S.sel.forEach(o => {
    const seg = path.split('.');
    if (seg.length === 1) o[seg[0]] = v;
    else {
      if (!o[seg[0]]) o[seg[0]] = {};
      o[seg[0]][seg[1]] = v;
    }
  });
  afterPropChange(path === 'text' || path === 'font.name' || path === 'font.size');
}

function afterPropChange(soft) {
  updateDirty(true);
  if (soft) { renderPage(); renderGutter(); renderStatus(); }
  else renderAll();
}

function applyFormatEdit(which, el) {
  const o = S.sel[S.sel.length - 1];
  let fmt = o.format || 0;
  let type = (fmt >> 24) & 15, style = (fmt >> 16) & 255, prec = (fmt >> 8) & 255;
  const decSep = 46;   // '.'
  if (which === '__fmttype') { type = +el.value; style = 0; prec = 2; }
  else if (which === '__fmtstyle') { style = +el.value; }
  else if (which === '__fmtprec') { prec = +el.value; }
  const v = (type << 24) | (style << 16) | (prec << 8) | decSep;
  snapshot();
  S.sel.forEach(x => { x.format = v; });
  afterPropChange(false);
}

/* ---------------- 对象树 ---------------- */

function renderTree() {
  const host = $('#tree');
  if (!S.model) return;
  const bands = bandsSorted();
  let h = '';
  bands.forEach(b => {
    const inBand = pageObjects().filter(o => o.kind !== 'band' && o.top >= b.top && o.top <= b.top + Math.max(b.height, 4));
    h += `<div class="node band ${S.sel.indexOf(b) >= 0 ? 'sel' : ''}" data-oid="${b.__id}">
      <span class="eye" data-vis="${b.__id}">${b.visible === false ? '○' : '●'}</span>
      ${esc(b.name)} <span class="muted">${esc(bandCaption(b.bandType))}</span></div>`;
    inBand.forEach(o => {
      h += `<div class="node obj ${S.sel.indexOf(o) >= 0 ? 'sel' : ''}" data-oid="${o.__id}">
        <span class="eye" data-vis="${o.__id}">${o.visible === false ? '○' : '●'}</span>
        ${esc(o.name)} <span class="muted">${esc(KIND_LABEL[o.kind] || '')}</span></div>`;
    });
  });
  const loose = pageObjects().filter(o => o.kind !== 'band' && !bandAt(o.top + 0.5));
  if (loose.length) {
    h += `<div class="node band muted">未归属</div>`;
    loose.forEach(o => {
      h += `<div class="node obj ${S.sel.indexOf(o) >= 0 ? 'sel' : ''}" data-oid="${o.__id}">
        ${esc(o.name)} <span class="muted">${esc(KIND_LABEL[o.kind] || '')}</span></div>`;
    });
  }
  host.innerHTML = h;

  $$('#tree .node[data-oid]').forEach(n => {
    n.addEventListener('mousedown', ev => {
      if (ev.target.dataset.vis) return;
      const o = findObj(+n.dataset.oid);
      if (o) selectOnly(o);
    });
    const eye = n.querySelector('[data-vis]');
    if (eye) eye.addEventListener('click', ev => {
      ev.stopPropagation();
      const o = findObj(+eye.dataset.vis);
      if (!o) return;
      snapshot();
      o.visible = o.visible === false;
      updateDirty(true);
      renderAll();
    });
  });
}

/* ---------------- 数据树 ---------------- */

function renderDataTree() {
  const host = $('#dataTree');
  let h = '';
  const ds = S.meta.datasets || [];
  if (!ds.length) {
    h = '<div class="node muted" style="padding:8px">宿主没有注册数据集</div>';
  }
  ds.forEach(d => {
    h += `<div class="node ds">▣ ${esc(d.name)}</div>`;
    (d.fields || []).forEach(f => {
      h += `<div class="node fld" data-ds="${esc(d.name)}" data-fld="${esc(f)}">${esc(f)}</div>`;
    });
  });
  h += '<div class="node ds" style="margin-top:6px">ƒ 内置变量</div>';
  (S.meta.builtinVars || []).forEach(v => {
    h += `<div class="node fld" data-var="${esc(v)}">[${esc(v)}]</div>`;
  });
  h += '<div class="node ds" style="margin-top:6px">ƒ 函数</div>';
  (S.meta.functions || []).forEach(f => {
    h += `<div class="node fld" data-fn="${esc(f.name)}">${esc(f.name)}()</div>`;
  });
  host.innerHTML = h;

  $$('#dataTree .fld').forEach(n => {
    n.addEventListener('dblclick', () => {
      let expr = '';
      if (n.dataset.ds) expr = `[${n.dataset.ds}."${n.dataset.fld}"]`;
      else if (n.dataset.var) expr = `[${n.dataset.var}]`;
      else if (n.dataset.fn) expr = n.dataset.fn + '()';
      insertIntoSelectedText(expr);
    });
  });
}

function insertIntoSelectedText(expr) {
  if (S.editing) {
    const ta = S.editing.ta;
    const p = ta.selectionStart || ta.value.length;
    ta.value = ta.value.slice(0, p) + expr + ta.value.slice(ta.selectionEnd || p);
    ta.focus();
    ta.selectionStart = ta.selectionEnd = p + expr.length;
    return;
  }
  const o = S.sel[S.sel.length - 1];
  if (o && (o.kind === 'memo' || o.kind === 'roundrect' || o.kind === 'barcode')) {
    snapshot();
    o.text = (o.text || '') + expr;
    updateDirty(true);
    renderPage(); renderInspector();
    return;
  }
  // 没选文本框：在鼠标位置新建一个
  const band = bandAt(S.lastPoint.y);
  const x = S.lastPoint.x, y = band ? Math.max(band.top, S.lastPoint.y) : S.lastPoint.y;
  placeObject('memo', x, y);
  const n = S.sel[0];
  if (n) { n.text = expr; renderPage(); renderInspector(); }
}

/* ---------------- 右键菜单 ---------------- */

let ctxEl = null;

function ctxOnDoc(ev) { if (ctxEl && !ctxEl.contains(ev.target)) closeContextMenu(); }
function ctxOnKey(ev) { if (ev.key === 'Escape') closeContextMenu(); }

function closeContextMenu() {
  if (ctxEl) { ctxEl.remove(); ctxEl = null; }
  document.removeEventListener('mousedown', ctxOnDoc, true);
  document.removeEventListener('keydown', ctxOnKey, true);
}

/* items: [{ label, hint, act, disabled } | { sep:true }] */
function showContextMenu(ev, items) {
  closeContextMenu();
  const m = document.createElement('div');
  m.id = 'ctxMenu';
  m.className = 'ctxmenu';
  items.forEach(it => {
    if (it.sep) {
      const d = document.createElement('div');
      d.className = 'ctxsep';
      m.appendChild(d);
      return;
    }
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'ctxitem' + (it.disabled ? ' dis' : '');
    b.innerHTML = '<span>' + esc(it.label) + '</span>' +
      (it.hint ? '<span class="k">' + esc(it.hint) + '</span>' : '');
    if (!it.disabled) b.addEventListener('click', () => { closeContextMenu(); it.act(); });
    m.appendChild(b);
  });
  document.body.appendChild(m);
  const r = m.getBoundingClientRect();
  m.style.left = Math.min(ev.clientX, Math.max(4, window.innerWidth - r.width - 6)) + 'px';
  m.style.top = Math.min(ev.clientY, Math.max(4, window.innerHeight - r.height - 6)) + 'px';
  ctxEl = m;
  document.addEventListener('mousedown', ctxOnDoc, true);
  document.addEventListener('keydown', ctxOnKey, true);
}

/* 把右键点到的对象设为当前选择（已在选择集里就保留多选） */
function ctxTarget(o) {
  if (S.sel.indexOf(o) < 0) {
    S.sel = [o];
    renderPage(); renderGutter(); renderInspector(); renderTree(); renderStatus();
  }
}

function objContextMenu(ev, o) {
  ctxTarget(o);
  const many = S.sel.length > 1;
  const items = [];
  if (o.kind === "memo" || o.kind === "roundrect")
    items.push({ label: "编辑文本…", hint: "Enter", act: () => startInline(o) });
  if (o.kind === "band")
    items.push({ label: "波段属性…", act: () => openBandProps(o) });
  if (o.kind === "picture")
    items.push({ label: "选择图片…", act: () => pickPicture(o) });
  if (items.length) items.push({ sep: true });
  items.push(
    { label: "剪切", hint: "Ctrl+X", act: () => copySelection(true) },
    { label: "复制", hint: "Ctrl+C", act: () => copySelection(false) },
    { label: "粘贴", hint: "Ctrl+V", disabled: !S.clipboard || !S.clipboard.length, act: pasteClipboard },
    { label: "删除", hint: "Del", act: delSelection },
    { sep: true },
    { label: "置顶", act: () => zorder(true) },
    { label: "上移一层", act: () => stepZ(1) },
    { label: "下移一层", act: () => stepZ(-1) },
    { label: "置底", act: () => zorder(false) }
  );
  if (many && o.kind !== "band") {
    items.push({ sep: true },
      { label: "左对齐", act: () => alignSel("align-left") },
      { label: "水平居中", act: () => alignSel("align-center") },
      { label: "右对齐", act: () => alignSel("align-right") },
      { label: "顶对齐", act: () => alignSel("align-top") },
      { label: "垂直居中", act: () => alignSel("align-middle") },
      { label: "底对齐", act: () => alignSel("align-bottom") },
      { label: "等宽", act: () => alignSel("same-width") },
      { label: "等高", act: () => alignSel("same-height") });
  }
  showContextMenu(ev, items);
}

function blankContextMenu(ev) {
  showContextMenu(ev, [
    { label: "粘贴", hint: "Ctrl+V", disabled: !S.clipboard || !S.clipboard.length, act: pasteClipboard },
    { sep: true },
    { label: "插入：报表标题带", act: () => insertBand("btReportTitle") },
    { label: "插入：页眉带", act: () => insertBand("btPageHeader") },
    { label: "插入：主数据带", act: () => insertBand("btMasterData") },
    { label: "插入：页脚带", act: () => insertBand("btPageFooter") },
    { label: "插入：报表合计带", act: () => insertBand("btReportSummary") },
    { sep: true },
    { label: "页面设置…", act: dlgPageSetup },
    { label: "报表选项…", hint: "Ctrl+E", act: dlgReportOptions },
    { label: "变量列表…", act: dlgVariables },
    { sep: true },
    { label: (S.showGrid ? "✓ " : "") + "显示网格", act: () => { S.showGrid = !S.showGrid; $("#chkGrid").checked = S.showGrid; renderPage(); } },
    { label: (S.snap ? "✓ " : "") + "对齐到网格", act: () => { S.snap = !S.snap; $("#chkSnap").checked = S.snap; } }
  ]);
}

function tabContextMenu(ev, i) {
  S.page = i; S.sel = []; renderAll();
  showContextMenu(ev, [
    { label: "重命名页面…", act: () => renamePageAt(i) },
    { label: "复制页面", act: () => clonePageAt(i) },
    { label: "新建页面", act: () => addPage(i) },
    { label: "删除页面", act: () => removePageAt(i) },
    { sep: true },
    { label: "页面设置…", act: dlgPageSetup },
    { label: "报表选项…", act: dlgReportOptions }
  ]);
}

/* ---------------- 页面增删改（语义对齐 lr_desgn AddPage/RemovePage） ---------------- */

function uniquePageName() {
  const used = {};
  (S.model.pages || []).forEach(p => { used[String(p.name || "")] = 1; });
  let n = (S.model.pages || []).length + 1;
  while (used["Page" + n]) n++;
  return "Page" + n;
}

function addPage(afterIndex) {
  snapshot();
  const p = curPage();
  const at = (afterIndex == null || afterIndex < 0) ? S.model.pages.length : afterIndex + 1;
  S.model.pages.splice(at, 0, {
    name: uniquePageName(), className: "TfrPageReport", visible: true,
    width: p.width, height: p.height, pgsize: p.pgsize, orientation: p.orientation,
    useMargins: p.useMargins !== false, printToPrevPage: false,
    colCount: 0, colGap: 0, colWidth: 0, layoutOrder: "loColumns", watermark: "", script: "",
    margins: Object.assign({}, p.margins), objects: []
  });
  S.page = at;
  S.sel = [];
  updateDirty(true);
  renderAll();
}

function clonePageAt(i) {
  const src = S.model.pages[i];
  if (!src) return;
  snapshot();
  const copy = JSON.parse(JSON.stringify(src));
  copy.name = uniquePageName();
  (copy.objects || []).forEach(o => { o.__id = S.uid++; });
  S.model.pages.splice(i + 1, 0, copy);
  S.page = i + 1;
  S.sel = [];
  updateDirty(true);
  renderAll();
}

async function renamePageAt(i) {
  const p = S.model.pages[i];
  if (!p) return;
  const name = await promptText("重命名页面", "页面名称", p.name || "");
  if (!name) return;
  snapshot();
  p.name = name;
  updateDirty(true);
  renderAll();
}

/* 只有一页时不删页而是清空（原生 RemovePage：Pages.Count = 1 时 Clear）；
   删页前把所有指向它的子报表对象一起删掉（原生 AdjustSubReports），
   其余子报表的页索引依次前移。 */
function removePageAt(i) {
  const pages = S.model.pages;
  if (!pages[i]) return;
  if (pages.length <= 1) {
    if (!confirm("只有一页，清空这一页上的所有对象？")) return;
    snapshot();
    pages[0].objects = [];
    S.sel = [];
    updateDirty(true);
    renderAll();
    return;
  }
  const refs = [];
  pages.forEach(pg => (pg.objects || []).forEach(o => {
    if (o.kind === "subreport" && o.subPage === i) refs.push(o);
  }));
  let msg = "删除页面 " + (pages[i].name || (i + 1)) + "？";
  if (refs.length) msg += "\n有 " + refs.length + " 个子报表指向此页，会一并删除（与桌面设计器一致）。";
  if (!confirm(msg)) return;

  snapshot();
  if (refs.length) {
    const ids = {};
    refs.forEach(o => { ids[o.__id] = 1; });
    pages.forEach(pg => { pg.objects = (pg.objects || []).filter(o => !ids[o.__id]); });
  }
  pages.splice(i, 1);
  pages.forEach(pg => (pg.objects || []).forEach(o => {
    if (o.kind === "subreport" && o.subPage > i) o.subPage -= 1;
  }));
  S.page = clamp(S.page, 0, pages.length - 1);
  S.sel = [];
  updateDirty(true);
  renderAll();
}

/* ---------------- 表达式编辑器（对齐 lr_expres：运算符条 + 字段/变量/函数候选） ---------------- */

function insertAtCaret(ta, text) {
  const a = ta.selectionStart == null ? ta.value.length : ta.selectionStart;
  const b = ta.selectionEnd == null ? a : ta.selectionEnd;
  ta.value = ta.value.slice(0, a) + text + ta.value.slice(b);
  ta.focus();
  ta.selectionStart = ta.selectionEnd = a + text.length;
}

function dlgExpression(opts) {
  opts = opts || {};
  const ops = ["+", "-", "*", "/", "=", "<>", ">", "<", ">=", "<=", "and", "or", "not", "mod"];
  let cand = "";
  (S.meta.datasets || []).forEach(d => {
    cand += '<div class="node ds">▣ ' + esc(d.name) + '</div>';
    (d.fields || []).forEach(f => {
      cand += "<div class=\"node fld\" data-ins='[" + esc(d.name) + ".\"" + esc(f) + "\"]'>" + esc(f) + "</div>";
    });
  });
  cand += '<div class="node ds">ƒ 内置变量</div>';
  (S.meta.builtinVars || []).forEach(v => {
    cand += '<div class="node fld" data-ins="[' + esc(v) + ']">[' + esc(v) + ']</div>';
  });
  cand += '<div class="node ds">ƒ 函数</div>';
  (S.meta.functions || []).forEach(f => {
    cand += '<div class="node fld" data-ins="' + esc(f.name) + '()">' + esc(f.name) + '()</div>';
  });

  const body = '<div class="exprwrap">' +
    '<div class="exprcand" id="exCand">' + cand + '</div>' +
    '<div class="exprmain">' +
      '<textarea class="area" id="exText" class="exprtext" spellcheck="false"></textarea>' +
      '<div class="btns" id="exOps">' +
        ops.map(o => '<button class="btnmini" data-op="' + esc(o) + '">' + esc(o) + '</button>').join('') +
      '</div>' +
      '<div class="muted" class="exprhint">双击左侧字段 / 变量 / 函数插入到光标处；[数据集.&quot;字段&quot;] 取字段值。</div>' +
    '</div></div>';

  modal(opts.title || "表达式", body, [
    { text: "取消", ghost: true },
    { text: "确定", primary: true, onClick: () => { if (opts.onOk) opts.onOk($("#exText").value); return true; } }
  ], "xwide");

  const ta = $("#exText");
  // data-ins 里为规避引号嵌套做了占位，这里还原成真正的双引号
  ta.value = String(opts.value || "");
  $$("#exCand .fld").forEach(n => {
    n.addEventListener("dblclick", () => insertAtCaret(ta, n.dataset.ins));
  });
  $$("#exOps [data-op]").forEach(b => {
    b.addEventListener("click", () => insertAtCaret(ta, " " + b.dataset.op + " "));
  });
  setTimeout(() => { ta.focus(); ta.selectionStart = ta.selectionEnd = ta.value.length; }, 30);
}

/* 检查器里表达式字段旁边的 […] 按钮 */
function editExpressionFor(path) {
  const o = S.sel[S.sel.length - 1];
  if (!o) return;
  const seg = path.split(".");
  const cur = seg.length === 1 ? o[seg[0]] : (o[seg[0]] || {})[seg[1]];
  dlgExpression({
    title: "表达式 — " + path,
    value: cur || "",
    onOk: v => setPropOnSel(path, v)
  });
}

/* ---------------- 报表选项（对齐 lr_desgn N8Click / TfrDocOptForm） ---------------- */

function dlgReportOptions() {
  const m = S.model;
  const val = k => (m[k] == null ? "" : String(m[k]));
  const chk = (k, label) => '<label class="chk"><input type="checkbox" id="ro_' + k + '"' +
    (m[k] ? " checked" : "") + "> " + esc(label) + "</label>";
  const body = '<div class="formgrid">' +
    "<label>标题</label><input class=\"txt\" id=\"ro_title\" value=\"" + esc(val("title")) + "\">" +
    "<label>主题</label><input class=\"txt\" id=\"ro_subject\" value=\"" + esc(val("subject")) + "\">" +
    "<label>关键字</label><input class=\"txt\" id=\"ro_keywords\" value=\"" + esc(val("keywords")) + "\">" +
    "<label>作者</label><input class=\"txt\" id=\"ro_author\" value=\"" + esc(val("author")) + "\">" +
    "<label>注释</label><textarea class=\"area\" id=\"ro_comments\" style=\"height:44px\">" + esc(val("comments")) + "</textarea>" +
    "<label>主版本</label><input class=\"txt\" id=\"ro_versionMajor\" value=\"" + esc(val("versionMajor")) + "\">" +
    "<label>次版本</label><input class=\"txt\" id=\"ro_versionMinor\" value=\"" + esc(val("versionMinor")) + "\">" +
    "<label>发布号</label><input class=\"txt\" id=\"ro_versionRelease\" value=\"" + esc(val("versionRelease")) + "\">" +
    "<label>构建号</label><input class=\"txt\" id=\"ro_versionBuild\" value=\"" + esc(val("versionBuild")) + "\">" +
    "<label>脚本</label><textarea class=\"area\" id=\"ro_script\" style=\"height:64px\">" + esc(val("script")) + "</textarea>" +
    "<label>选项</label><div class=\"btns\">" + chk("doublePass", "双遍排版（[TOTALPAGES] 需要）") + "</div>" +
    "<label></label><div class=\"btns\">" + chk("printToDefault", "使用默认打印机") + "</div>" +
    "<label>日期</label><span class=\"muted\">创建 " + esc(val("createDate") || "-") +
      " · 修改 " + esc(val("lastChange") || "-") + "</span>" +
    "</div>";

  modal("报表选项", body, [
    { text: "变量列表…", ghost: true, onClick: () => { setTimeout(dlgVariables, 0); return true; } },
    { text: "取消", ghost: true },
    {
      text: "确定", primary: true, onClick: () => {
        snapshot();
        ["title", "subject", "keywords", "author", "comments", "script",
          "versionMajor", "versionMinor", "versionRelease", "versionBuild"].forEach(k => {
          m[k] = $("#ro_" + k).value;
        });
        m.doublePass = $("#ro_doublePass").checked;
        m.printToDefault = $("#ro_printToDefault").checked;
        updateDirty(true);
        renderAll();
        return true;
      }
    }
  ]);
}

/* ---------------- 变量列表（对齐 lr_ev_ed：变量名 ↔ 值 两栏） ---------------- */

function parseVars(txt) {
  return String(txt || "").split(/\r?\n/).filter(l => l.trim().length).map(l => {
    const i = l.indexOf("=");
    return i < 0 ? { name: l.trim(), value: "" } : { name: l.slice(0, i).trim(), value: l.slice(i + 1) };
  });
}

function varsToText(list) {
  return list.filter(v => v.name).map(v => v.name + "=" + v.value).join("\r\n");
}

function dlgVariables() {
  const list = parseVars(S.model.variables);
  let cur = list.length ? 0 : -1;
  const body = '<div class="varwrap">' +
    '<div class="varl">' +
      '<div class="muted">变量名</div>' +
      '<select id="varList" class="varlist" size="12"></select>' +
      '<div class="btns"><button class="btnmini" id="varAdd">新增</button>' +
      '<button class="btnmini" id="varDel">删除</button></div>' +
    "</div>" +
    '<div class="varr">' +
      '<div class="muted">名称</div><input class="txt" id="varName">' +
      '<div class="muted">值（可为常量或表达式）</div>' +
      '<textarea class="area" id="varValue" class="varval"></textarea>' +
      '<div class="btns"><button class="btnmini" id="varExpr">表达式…</button>' +
      '<span class="muted" class="varcount" id="varCount"></span></div>' +
    "</div></div>";
  modal("变量列表", body, [
    { text: "取消", ghost: true },
    {
      text: "确定", primary: true, onClick: () => {
        commitVar();
        snapshot();
        S.model.variables = varsToText(list);
        updateDirty(true);
        renderInspector();
        return true;
      }
    }
  ], "wide");

  const sel = $("#varList");
  const draw = () => {
    sel.innerHTML = list.map((v, i) =>
      '<option value="' + i + '"' + (i === cur ? " selected" : "") + ">" + esc(v.name || "(未命名)") + "</option>").join("");
    $("#varCount").textContent = list.length + " 个变量";
    $("#varName").value = cur >= 0 ? list[cur].name : "";
    $("#varValue").value = cur >= 0 ? list[cur].value : "";
    $("#varName").disabled = $("#varValue").disabled = cur < 0;
  };
  function commitVar() {
    if (cur < 0) return;
    list[cur].name = $("#varName").value.trim();
    list[cur].value = $("#varValue").value;
    const opt = sel.options[cur];
    if (opt) opt.textContent = list[cur].name || "(未命名)";
  }
  sel.addEventListener("change", () => { commitVar(); cur = +sel.value; draw(); });
  $("#varName").addEventListener("input", () => { commitVar(); });
  $("#varValue").addEventListener("input", () => { commitVar(); });
  $("#varAdd").addEventListener("click", () => {
    commitVar();
    list.push({ name: "Var" + (list.length + 1), value: "" });
    cur = list.length - 1;
    draw();
    $("#varName").focus();
    $("#varName").select();
  });
  $("#varDel").addEventListener("click", () => {
    if (cur < 0) return;
    list.splice(cur, 1);
    cur = list.length ? Math.min(cur, list.length - 1) : -1;
    draw();
  });
  $("#varExpr").addEventListener("click", () => {
    if (cur < 0) return;
    dlgExpression({
      title: "变量 " + list[cur].name + " 的值",
      value: list[cur].value,
      onOk: v => { list[cur].value = v; $("#varValue").value = v; }
    });
  });
  draw();
}

/* ---------------- 预览打印 ---------------- */

function printPreview() {
  const st = previewState;
  if (!st || !st.pages || !st.pages.length) { toast("没有可打印的页面", true); return; }
  const urls = st.pages.map(p => p.url);
  let loaded = 0;
  const writeAndPrint = () => {
    let f = document.getElementById("printFrame");
    if (!f) {
      f = document.createElement("iframe");
      f.id = "printFrame";
      document.body.appendChild(f);
    }
    const d = f.contentDocument || f.contentWindow.document;
    d.open();
    d.write('<!doctype html><html><head><meta charset="utf-8"><style>' +
      "@page{margin:0}html,body{margin:0;padding:0}img{width:100%;display:block;page-break-after:always}" +
      "</style></head><body>" +
      urls.map(u => '<img src="' + u + '">').join("") + "</body></html>");
    d.close();
    setTimeout(() => {
      try { f.contentWindow.focus(); f.contentWindow.print(); }
      catch (e) { toast("打印失败：" + e.message, true); }
    }, 260);
  };
  urls.forEach(u => {
    const im = new Image();
    im.onload = im.onerror = () => { if (++loaded === urls.length) writeAndPrint(); };
    im.src = u;
  });
}

/* ---------------- 顶栏动作 ---------------- */

function doAction(act) {
  switch (act) {
    case 'new': return dlgNew();
    case 'open': return dlgOpen();
    case 'save': return save(false);
    case 'saveas': return dlgSaveAs();
    case 'preview': return doPreview();
    case 'pdf': return doPDF();
    case 'undo': return undo();
    case 'redo': return redo();
    case 'cut': return copySelection(true);
    case 'copy': return copySelection(false);
    case 'paste': return pasteClipboard();
    case 'del': return delSelection();
    case 'align-left': case 'align-center': case 'align-right':
    case 'align-top': case 'align-middle': case 'align-bottom':
    case 'same-width': case 'same-height':
      return alignSel(act);
    case 'front': return zorder(true);
    case 'back': return zorder(false);
    case 'zoom-in': return setZoom(S.zoom + 0.25);
    case 'zoom-out': return setZoom(S.zoom - 0.25);
    case 'reportopt': return dlgReportOptions();
    case 'vars': return dlgVariables();
    case 'more': {
      const b = document.querySelector('#topbar [data-act="more"]');
      const r = b ? b.getBoundingClientRect() : { left: 200, bottom: 40 };
      showContextMenu({ clientX: r.left, clientY: r.bottom + 2 }, [
        { label: '报表选项…', hint: 'Ctrl+E', act: dlgReportOptions },
        { label: '变量列表…', act: dlgVariables },
        { label: '页面设置…', act: dlgPageSetup },
        { sep: true },
        { label: '左对齐', act: () => alignSel('align-left') },
        { label: '水平居中', act: () => alignSel('align-center') },
        { label: '右对齐', act: () => alignSel('align-right') },
        { label: '顶对齐', act: () => alignSel('align-top') },
        { label: '垂直居中', act: () => alignSel('align-middle') },
        { label: '底对齐', act: () => alignSel('align-bottom') },
        { label: '等宽', act: () => alignSel('same-width') },
        { label: '等高', act: () => alignSel('same-height') },
        { label: '置顶', act: () => zorder(true) },
        { label: '置底', act: () => zorder(false) },
        { sep: true },
        { label: '新建页面', act: () => addPage() },
        { label: '复制当前页', act: () => clonePageAt(S.page) },
        { label: '重命名页面…', act: () => renamePageAt(S.page) },
        { label: '删除当前页', act: () => removePageAt(S.page) },
        { sep: true },
        { label: (S.showGrid ? '✓ ' : '') + '显示网格', act: () => { S.showGrid = !S.showGrid; $('#chkGrid').checked = S.showGrid; renderPage(); } },
        { label: (S.snap ? '✓ ' : '') + '对齐到网格', act: () => { S.snap = !S.snap; $('#chkSnap').checked = S.snap; } }
      ]);
      return;
    }
  }
}

function setZoom(z) {
  S.zoom = clamp(Math.round(z * 100) / 100, 0.25, 3);
  $('#zoomSel').value = String(Math.round(S.zoom * 100));
  renderAll();
}

/* ---------------- 文件：新建/打开/保存 ---------------- */

function dlgNew() {
  const ds = S.meta.datasets || [];
  const dsOpts = ds.map(d => `<option value="${esc(d.name)}">${esc(d.name)}</option>`).join('');
  const fldOpts = (name) => {
    const d = ds.find(x => x.name === name);
    return '<option value=""></option>' + ((d && d.fields) || []).map(f => `<option value="${esc(f)}">${esc(f)}</option>`).join('');
  };
  const body = `
    <div class="formgrid">
      <label>标题</label><input class="txt" id="nwTitle" value="新报表">
      <label>页面</label>
      <select class="sel" id="nwPaper">
        <option value="A4">A4 210×297mm</option>
        <option value="A4L">A4 横向 297×210mm</option>
        <option value="A3">A3 297×420mm</option>
        <option value="Letter">Letter 8.5×11in</option>
      </select>
      <label>数据集</label><select class="sel" id="nwDs">${dsOpts}</select>
      <label>第一列</label><select class="sel" id="nwF1">${fldOpts(ds.length ? ds[0].name : '')}</select>
      <label>第二列</label><select class="sel" id="nwF2">${fldOpts(ds.length ? ds[0].name : '')}</select>
      <label>第三列</label><select class="sel" id="nwF3">${fldOpts(ds.length ? ds[0].name : '')}</select>
    </div>
    <p class="muted" style="margin:10px 0 0;color:#6b7785;font-size:11px">
      新建的骨架含：报表标题、列头、主数据带（三列绑定所选字段）、页脚页码。</p>`;
  const m = modal('新建报表', body, [
    { text: '取消', ghost: true },
    {
      text: '创建', primary: true, onClick: async () => {
        const paper = $('#nwPaper').value;
        const dsName = $('#nwDs').value;
        const f = (id) => $('#' + id).value;
        const j = await api('new', {
          title: $('#nwTitle').value || '新报表',
          dataset: dsName, field1: f('nwF1'), field2: f('nwF2'), field3: f('nwF3')
        });
        S.model = j.model;
        S.model.pages.forEach(pg => (pg.objects || []).forEach(o => { o.__id = S.uid++; }));
        const p = S.model.pages[0];
        if (paper === 'A4L') { p.width = 842; p.height = 595; p.orientation = 'poLandscape'; }
        if (paper === 'A3') { p.width = 842; p.height = 1191; }
        if (paper === 'Letter') { p.width = 612; p.height = 792; p.pgsize = 1; }
        S.page = 0; S.sel = []; S.file = ''; S.undo = []; S.redo = [];
        S.dirty = false; updateDirty(false);
        renderAll();
        return true;
      }
    }
  ]);
  // 数据集联动字段下拉
  $('#nwDs').addEventListener('change', () => {
    $$('#nwF1,#nwF2,#nwF3').forEach(sel => { sel.innerHTML = fldOpts($('#nwDs').value); });
  });
}

async function dlgOpen() {
  let j;
  try { j = await api('files'); } catch (e) { toast(e.message, true); return; }
  const list = j.files || [];
  let h = '<div class="filelist" id="fl">';
  if (!list.length) h += '<div class="frow muted">目录里还没有 .lrf 文件 —— 先“新建”再保存</div>';
  list.forEach(f => {
    h += `<div class="frow" data-f="${esc(f.name)}">
      <span class="nm">${esc(f.name)}</span>
      <span class="tag ${f.writable ? '' : 'ro'}">${f.writable ? '可写' : '只读'}</span>
      <span class="mt">${esc(f.modified)} · ${(f.size / 1024).toFixed(1)}KB</span>
    </div>`;
  });
  h += '</div>';
  h += '<p class="muted" style="color:#6b7785;font-size:11px;margin:8px 0 0">目录：' + esc(j.dir || '') + '</p>';

  const m = modal('打开报表', h, [
    { text: '取消', ghost: true },
    {
      text: '打开', primary: true, onClick: async () => {
        const sel = $('#fl .frow.on');
        if (!sel) { toast('请选择文件', true); return false; }
        await openFile(sel.dataset.f);
        return true;
      }
    }
  ], 'wide');
  $$('#fl .frow').forEach(r => {
    r.addEventListener('click', () => { $$('#fl .frow').forEach(x => x.classList.remove('on'), r.classList.add('on')); });
    if (r.dataset.f) r.addEventListener('dblclick', async () => { await openFile(r.dataset.f); closeModal(); });
  });
}

async function openFile(name) {
  busy(true, '载入 ' + name);
  try {
    const j = await api('open', { file: name });
    S.model = j.model;
    S.model.pages.forEach(pg => (pg.objects || []).forEach(o => { o.__id = S.uid++; }));
    S.file = j.file; S.page = 0; S.sel = []; S.undo = []; S.redo = [];
    S.dirty = false; updateDirty(false);
    renderAll();
    toast('已打开 ' + j.file);
  } catch (e) {
    toast(e.message, true);
  } finally {
    busy(false);
  }
}

async function save(asNew) {
  if (!S.model) return;
  let name = S.file;
  if (!name || asNew) {
    name = await promptText('保存为', '文件名（.lrf）', name || 'report.lrf');
    if (!name) return;
  }
  busy(true, '保存 ' + name);
  try {
    const j = await api('save', { file: name, model: cleanModel() });
    S.file = j.file;
    S.dirty = false; updateDirty(false);
    renderAll();
    toast('已保存 ' + j.file + '（' + (j.size / 1024).toFixed(1) + 'KB）');
  } catch (e) {
    toast(e.message, true);
  } finally {
    busy(false);
  }
}

async function dlgSaveAs() { await save(true); }

/* ---------------- 预览 / PDF ---------------- */

let previewState = null;

async function doPreview() {
  busy(true, '服务端排版中…');
  try {
    const j = await api('preview', { model: cleanModel(), zoom: 140 });
    previewState = { pages: j.pages || [], index: 0, zoom: 100 };
    if (!previewState.pages.length) throw new Error('没有生成任何页面');
    showPreview();
  } catch (e) {
    toast(e.message, true);
  } finally {
    busy(false);
  }
}

function showPreview() {
  const st = previewState;
  const p = st.pages[st.index];
  const body = `
    <div class="previewNav" style="margin-bottom:8px">
      <button class="btnmini" id="pvPrev">◀ 上一页</button>
      <span class="info" id="pvInfo">第 ${st.index + 1}/${st.pages.length} 页</span>
      <button class="btnmini" id="pvNext">下一页 ▶</button>
      <span style="flex:1"></span>
      <button class="btnmini" id="pvFit">适应宽度</button>
      <button class="btnmini" id="pv100">原始大小</button>
      <button class="btnmini" id="pvPrint">打印…</button>
      <button class="btnmini" id="pvPdf">导出 PDF</button>
    </div>
    <div class="previewBody" id="pvBody">
      <div class="previewPage" id="pvPage"><img id="pvImg" src="${p.url}"></div>
    </div>`;
  modal('版面预览', body, [{ text: '关闭', ghost: true }], 'xwide');
  const bodyEl = $('#pvBody');
  const fit = () => {
    const w = bodyEl.clientWidth - 28;
    const img = $('#pvImg');
    img.style.width = Math.min(p.w, w) + 'px';
    img.style.height = 'auto';
  };
  setTimeout(fit, 30);
  $('#pvPrev').addEventListener('click', () => {
    if (st.index > 0) { st.index--; $('#pvImg').src = st.pages[st.index].url; $('#pvInfo').textContent = `第 ${st.index + 1}/${st.pages.length} 页`; fit(); }
  });
  $('#pvNext').addEventListener('click', () => {
    if (st.index < st.pages.length - 1) { st.index++; $('#pvImg').src = st.pages[st.index].url; $('#pvInfo').textContent = `第 ${st.index + 1}/${st.pages.length} 页`; fit(); }
  });
  $('#pvFit').addEventListener('click', fit);
  $('#pv100').addEventListener('click', () => { const img = $('#pvImg'); img.style.width = p.w + 'px'; img.style.height = 'auto'; });
  $('#pvPrint').addEventListener('click', printPreview);
  $('#pvPdf').addEventListener('click', () => { closeModal(); doPDF(); });
  window.addEventListener('resize', fit, { once: true });
}

async function doPDF() {
  busy(true, '导出 PDF…');
  try {
    const j = await api('pdf', { model: cleanModel(), name: (S.file || 'report.lrf').replace(/\.\w+$/, '') });
    toast('PDF 已生成：' + j.name);
    window.location.href = j.url;
  } catch (e) {
    toast(e.message, true);
  } finally {
    busy(false);
  }
}

/* ---------------- 波段属性 / 页面设置 ---------------- */

function openBandProps(o) {
  const dsItems = [['', '（无）']].concat((S.meta.datasets || []).map(d => [d.name, d.name]));
  const body = `<div class="formgrid">
    <label>类型</label><select class="sel" id="bpType">${BAND_PRESETS.map(x => `<option value="${x[0]}"${x[0] === o.bandType ? ' selected' : ''}>${x[1]}</option>`).join('')}</select>
    <label>数据集</label><select class="sel" id="bpDs">${dsItems.map(x => `<option value="${esc(x[0])}"${x[0] === (o.dataset || '') ? ' selected' : ''}>${esc(x[1])}</option>`).join('')}</select>
    <label>分组条件</label><input class="txt" id="bpCond" value="${esc(o.groupCondition || '')}">
    <label>子波段</label><input class="txt" id="bpChild" value="${esc(o.child || '')}">
    <label>每页行数</label><input class="num" id="bpLines" type="number" value="${o.linesPerPage || 0}">
    <label>高度</label><input class="num" id="bpHeight" type="number" value="${o.height}">
  </div>`;
  modal('波段属性 — ' + (o.name || ''), body, [
    { text: '取消', ghost: true },
    {
      text: '确定', primary: true, onClick: () => {
        snapshot();
        o.bandType = $('#bpType').value;
        o.dataset = $('#bpDs').value;
        o.groupCondition = $('#bpCond').value;
        o.child = $('#bpChild').value;
        o.linesPerPage = +$('#bpLines').value || 0;
        o.height = Math.max(4, +$('#bpHeight').value || o.height);
        updateDirty(true); renderAll();
        return true;
      }
    }
  ]);
}

function dlgPageSetup() {
  const p = curPage();
  const m = p.margins || { left: 36, top: 36, right: 36, bottom: 36 };
  const isLand = p.width > p.height;
  const body = `<div class="formgrid">
    <label>页面尺寸</label>
    <select class="sel" id="psPaper">
      <option value="9">A4 210×297mm</option>
      <option value="8">A3 297×420mm</option>
      <option value="11">A5 148×210mm</option>
      <option value="1">Letter 8.5×11in</option>
      <option value="5">Legal 8.5×14in</option>
      <option value="0">自定义</option>
    </select>
    <label>方向</label>
    <select class="sel" id="psOri">
      <option value="poPortrait"${isLand ? '' : ' selected'}>纵向</option>
      <option value="poLandscape"${isLand ? ' selected' : ''}>横向</option>
    </select>
    <label>宽度(pt)</label><input class="num" id="psW" type="number" value="${p.width}">
    <label>高度(pt)</label><input class="num" id="psH" type="number" value="${p.height}">
    <div class="formsec">页边距 (pt)</div>
    <label>左</label><input class="num" id="psML" type="number" value="${m.left}">
    <label>上</label><input class="num" id="psMT" type="number" value="${m.top}">
    <label>右</label><input class="num" id="psMR" type="number" value="${m.right}">
    <label>下</label><input class="num" id="psMB" type="number" value="${m.bottom}">
    <div class="formsec">多栏 / 其它</div>
    <label>栏数</label><input class="num" id="psCols" type="number" value="${p.colCount || 0}">
    <label>栏距(pt)</label><input class="num" id="psGap" type="number" value="${p.colGap || 0}">
    <label>排列</label><select class="sel" id="psOrder">
      <option value="loColumns"${p.layoutOrder === 'loRows' ? '' : ' selected'}>先列后行</option>
      <option value="loRows"${p.layoutOrder === 'loRows' ? ' selected' : ''}>先行后列</option>
    </select>
    <label>水印</label><input class="txt" id="psWM" value="${esc(p.watermark || '')}">
    <label>选项</label><div class="btns">
      <label class="chk"><input type="checkbox" id="psPrev"${p.printToPrevPage ? ' checked' : ''}> 打印到上一页</label>
      <label class="chk"><input type="checkbox" id="psMargins"${p.useMargins === false ? '' : ' checked'}> 应用页边距</label>
    </div>
  </div>`;
  modal('页面设置', body, [
    { text: '取消', ghost: true },
    {
      text: '确定', primary: true, onClick: () => {
        snapshot();
        p.width = Math.max(100, +$('#psW').value || p.width);
        p.height = Math.max(100, +$('#psH').value || p.height);
        p.pgsize = +$('#psPaper').value || 0;
        p.orientation = $('#psOri').value;
        if ((p.orientation === 'poLandscape') !== (p.width > p.height)) {
          const t = p.width; p.width = p.height; p.height = t;
        }
        p.margins = { left: +$('#psML').value || 0, top: +$('#psMT').value || 0, right: +$('#psMR').value || 0, bottom: +$('#psMB').value || 0 };
        p.colCount = +$('#psCols').value || 0;
        p.colGap = +$('#psGap').value || 0;
        p.layoutOrder = $('#psOrder').value;
        p.watermark = $('#psWM').value;
        p.printToPrevPage = $('#psPrev').checked;
        p.useMargins = $('#psMargins').checked;
        updateDirty(true); renderAll();
        return true;
      }
    }
  ]);
  const applyPaper = () => {
    const v = $('#psPaper').value;
    const map = { 9: [595, 842], 8: [842, 1191], 11: [420, 595], 1: [612, 792], 5: [612, 1008] };
    if (map[v]) {
      const land = $('#psOri').value === 'poLandscape';
      $('#psW').value = land ? map[v][1] : map[v][0];
      $('#psH').value = land ? map[v][0] : map[v][1];
    }
  };
  $('#psPaper').addEventListener('change', applyPaper);
  $('#psOri').addEventListener('change', applyPaper);
}

/* ---------------- 通用模态 ---------------- */

let modalCleanup = null;

function modal(title, bodyHtml, buttons, cls) {
  const host = $('#modalHost');
  host.classList.remove('hidden');
  host.innerHTML = `<div class="modal ${cls || ''}">
    <h3>${esc(title)}</h3>
    <div class="mbody">${bodyHtml}</div>
    <div class="mfoot"></div>
  </div>`;
  const foot = $('.mfoot', host);
  (buttons || []).forEach(b => {
    const el = document.createElement('button');
    el.className = 'btn' + (b.primary ? ' primary' : '') + (b.ghost ? ' ghost' : '');
    el.textContent = b.text;
    el.addEventListener('click', async () => {
      if (b.onClick) {
        try {
          const ok = await b.onClick();
          if (ok === false) return;
        } catch (e) { toast(e.message, true); return; }
      }
      closeModal();
    });
    foot.appendChild(el);
  });
  host.onmousedown = ev => { if (ev.target === host) closeModal(); };
  document.addEventListener('keydown', escClose, true);
  return host;
}

function escClose(ev) {
  if (ev.key === 'Escape' && !$('#modalHost').classList.contains('hidden')) {
    ev.stopPropagation();
    closeModal();
  }
}

function closeModal() {
  const host = $('#modalHost');
  host.classList.add('hidden');
  host.innerHTML = '';
  host.onmousedown = null;
  document.removeEventListener('keydown', escClose, true);
  previewState = null;
}

function promptText(title, label, value) {
  return new Promise(resolve => {
    let settled = false;
    modal(title, `<div class="formgrid"><label>${esc(label)}</label>
      <input class="txt" id="pmVal" value="${esc(value || '')}"></div>`, [
      { text: '取消', ghost: true, onClick: () => { settled = true; resolve(''); return true; } },
      {
        text: '确定', primary: true, onClick: () => {
          settled = true; resolve($('#pmVal').value.trim()); return true;
        }
      }
    ]);
    setTimeout(() => { const el = $('#pmVal'); if (el) { el.focus(); el.select(); } }, 30);
    $('#pmVal').addEventListener('keydown', ev => {
      if (ev.key === 'Enter') { settled = true; resolve(ev.target.value.trim()); closeModal(); }
    });
    const host = $('#modalHost');
    const old = host.onmousedown;
    host.onmousedown = ev => {
      if (ev.target === host) { if (!settled) resolve(''); old && old(ev); }
    };
  });
}

/* 图片选择 */
function pickPicture(o) {
  if (!o) return;
  const inp = document.createElement('input');
  inp.type = 'file';
  inp.accept = 'image/png,image/jpeg,image/bmp,image/gif';
  inp.addEventListener('change', () => {
    const f = inp.files && inp.files[0];
    if (!f) return;
    const r = new FileReader();
    r.onload = () => {
      const dataUrl = String(r.result || '');
      const comma = dataUrl.indexOf(',');
      const b64 = dataUrl.slice(comma + 1);
      let ext = 'png';
      if (/jpe?g/i.test(f.type)) ext = 'jpg';
      else if (/bmp/i.test(f.type)) ext = 'bmp';
      else if (/gif/i.test(f.type)) ext = 'gif';
      snapshot();
      o.picture = { ext, data: b64 };
      o.keepAspect = o.keepAspect !== false;
      // 按图片原始比例调整高度
      const img = new Image();
      img.onload = () => {
        if (img.width > 0) {
          o.height = Math.max(8, Math.round(o.width * img.height / img.width));
          updateDirty(true); renderAll();
        }
      };
      img.src = dataUrl;
      updateDirty(true); renderPage(); renderInspector();
    };
    r.readAsDataURL(f);
  });
  inp.click();
}

/* ---------------- 键盘 ---------------- */

function onKey(ev) {
  if (S.editing) return;
  if (!$('#modalHost').classList.contains('hidden')) return;
  const tag = (ev.target.tagName || '').toLowerCase();
  if (tag === 'input' || tag === 'textarea' || tag === 'select') {
    if (ev.key === 'Escape') ev.target.blur();
    return;
  }
  const mod = ev.ctrlKey || ev.metaKey;
  if (mod && ev.key.toLowerCase() === 'z') { ev.preventDefault(); ev.shiftKey ? redo() : undo(); return; }
  if (mod && ev.key.toLowerCase() === 'y') { ev.preventDefault(); redo(); return; }
  if (mod && ev.key.toLowerCase() === 'c') { ev.preventDefault(); copySelection(false); return; }
  if (mod && ev.key.toLowerCase() === 'x') { ev.preventDefault(); copySelection(true); return; }
  if (mod && ev.key.toLowerCase() === 'v') { ev.preventDefault(); pasteClipboard(); return; }
  if (mod && ev.key.toLowerCase() === 'a') {
    ev.preventDefault(); S.sel = pageObjects().filter(o => o.kind !== 'band'); renderAll(); return;
  }
  if (mod && ev.key.toLowerCase() === 's') { ev.preventDefault(); save(false); return; }
  if (mod && ev.key.toLowerCase() === 'o') { ev.preventDefault(); dlgOpen(); return; }
  if (mod && ev.key.toLowerCase() === 'n') { ev.preventDefault(); dlgNew(); return; }
  if (mod && ev.key.toLowerCase() === 'e') { ev.preventDefault(); dlgReportOptions(); return; }
  if (ev.key === 'F5') { ev.preventDefault(); doPreview(); return; }
  if (ev.key === 'Delete' || ev.key === 'Backspace') { ev.preventDefault(); delSelection(); return; }
  if (ev.key === 'Escape') { setInsertKind(null); if (S.sel.length) { S.sel = []; renderAll(); } return; }
  if (ev.key === 'Enter') {
    const o = S.sel[S.sel.length - 1];
    if (o && (o.kind === 'memo' || o.kind === 'roundrect')) { ev.preventDefault(); startInline(o); }
    else if (o && o.kind === 'band') { ev.preventDefault(); openBandProps(o); }
    return;
  }
  if (ev.key.indexOf('Arrow') === 0 && S.sel.length) {
    ev.preventDefault();
    const d = ev.shiftKey ? 10 : 1;
    const dx = ev.key === 'ArrowLeft' ? -d : ev.key === 'ArrowRight' ? d : 0;
    const dy = ev.key === 'ArrowUp' ? -d : ev.key === 'ArrowDown' ? d : 0;
    snapshot();
    S.sel.forEach(o => {
      if (o.kind === 'band') {
        o.top += dy;
        pageObjects().forEach(x => { if (x.kind !== 'band' && x.top >= o.top && x.top <= o.top + o.height) x.top += dy; });
      } else {
        o.left = clamp(o.left + dx, 0, curPage().width - o.width);
        o.top = clamp(o.top + dy, 0, curPage().height - o.height);
      }
    });
    growBandFor(S.sel.filter(o => o.kind !== 'band'));
    updateDirty(true);
    renderPage(); renderGutter(); renderStatus(); renderInspector();
    return;
  }
  // 方向键微调已处理；其它按键忽略
}

/* ---------------- 初始化 ---------------- */

function buildPalettes() {
  const bp = $('#bandPalette');
  bp.innerHTML = BAND_PRESETS.map(x =>
    `<button data-band="${x[0]}" title="插入${x[1]}波段">${x[1]}</button>`).join('');
  $$('#bandPalette button').forEach(b => {
    b.addEventListener('click', () => { insertBand(b.dataset.band); });
  });

  const op = $('#objPalette');
  op.innerHTML = OBJ_PRESETS.map(x =>
    `<button data-kind="${x[0]}">${x[1]}</button>`).join('');
  $$('#objPalette button').forEach(b => {
    b.addEventListener('click', () => {
      setInsertKind(S.insertKind === b.dataset.kind ? null : b.dataset.kind);
    });
  });
}

function bindChrome() {
  $$('#topbar [data-act]').forEach(b => b.addEventListener('click', () => doAction(b.dataset.act)));
  $('#zoomSel').addEventListener('change', () => setZoom(+$('#zoomSel').value / 100));
  $('#chkGrid').addEventListener('change', () => {
    S.showGrid = $('#chkGrid').checked; renderPage();
  });
  $('#chkSnap').addEventListener('change', () => { S.snap = $('#chkSnap').checked; });

  const scroll = $('#scroll');
  scroll.addEventListener('mousedown', onPointerDown);
  scroll.addEventListener('contextmenu', ev => {
    ev.preventDefault();
    const objEl = ev.target.closest ? ev.target.closest('#page .obj') : null;
    if (objEl && objEl.dataset.oid) {
      const o = findObj(+objEl.dataset.oid);
      if (o) { objContextMenu(ev, o); return; }
    }
    const strip = ev.target.closest ? ev.target.closest('.bandStrip') : null;
    if (strip) {
      const b = bandAt(pagePoint(ev).y);
      if (b) { objContextMenu(ev, b); return; }
    }
    blankContextMenu(ev);
  });
  scroll.addEventListener('mousemove', ev => {
    const p = pagePoint(ev);
    if (p.x >= 0 && p.y >= 0) {
      S.lastPoint = p;
      $('#stPos').textContent = `x: ${Math.round(p.x)}  y: ${Math.round(p.y)}`;
    }
  });
  scroll.addEventListener('wheel', ev => {
    if (ev.ctrlKey) {
      ev.preventDefault();
      setZoom(S.zoom + (ev.deltaY < 0 ? 0.1 : -0.1));
    }
  }, { passive: false });

  document.addEventListener('keydown', onKey);

  window.addEventListener('beforeunload', ev => {
    if (S.dirty) { ev.preventDefault(); ev.returnValue = ''; }
  });
}

async function loadMeta() {
  try {
    S.meta = await api('data');
  } catch (e) {
    toast('读取数据字典失败：' + e.message, true);
  }
  renderDataTree();
}

async function boot() {
  buildPalettes();
  bindChrome();
  await loadMeta();

  const qs = new URLSearchParams(location.search);
  const file = qs.get('file');
  try {
    if (file) {
      await openFile(file);
    } else if (qs.get('new') === '1') {
      await dlgNew();
      return;
    } else {
      const j = await api('files');
      if (j.files && j.files.length) await openFile(j.files[0].name);
      else { await dlgNew(); return; }
    }
  } catch (e) {
    toast(e.message, true);
    const j = await api('new', {}).catch(() => null);
    if (j) {
      S.model = j.model;
      S.model.pages.forEach(pg => (pg.objects || []).forEach(o => { o.__id = S.uid++; }));
      renderAll();
    }
  }
  renderDataTree();
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', boot);
} else {
  boot();
}

/* 供调试 */
window.LWDesigner = { state: S, api, renderAll, cleanModel };

})();
