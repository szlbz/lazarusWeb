/*
 * lazarusWeb :: lw.js  —— 浏览器端运行时（Ext JS classic 7.x）
 * SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
 * ------------------------------------------------------------------
 * 职责：
 *   1. 向服务端要一棵组件树（JSON）；
 *   2. 把这棵树"翻译"成 Ext JS 组件；
 *   3. 用户操作时把 {id, ev, val} 发回服务端，服务端执行真实的 Pascal 事件方法；
 *   4. 拿回新的树，做增量协调（reconcile），不刷新页面、不重建已有控件。
 *
 * 与服务端的约定见 src/core/lwwriter.pas。
 */
var LW = (function () {
    'use strict';

    /* ---------------- 多语言（PO/gettext 模式的浏览器端） ----------------
       window.__LW_LANG 由服务端外壳注入：{code:'en', t:{'中文原文':'English'}}
       字典键就是中文原文，所以调用处直接写 lwT('保存')；译文在
       languages\en\lwclient.po 里维护，与 lw-alpine.js 共用同一份。 */
    function lwT(s) {
        var d = window.__LW_LANG;
        if (!d || !d.t || d.code === 'zh') return s;
        var v = d.t[s];
        /* 拼接用的片段在 PO 里存的是去掉首尾空格的键（"共 " -> "共"），
           所以精确匹配不到时再按 trim 后的文本查一次 */
        if (v === undefined) v = d.t[String(s).replace(/^\s+|\s+$/g, '')];
        return (v === undefined || v === null || v === '') ? s : v;
    }
    window.lwT = window.lwT || lwT;

    /* API 基路径：本页面所在目录。直接访问为 '/'；经 lwroute 代理时为
       /p/<插件名>/ —— 所有 /lw/... 调用都挂在它下面，代理剥前缀后
       原样到达本进程。假设页面 URL 以 '/' 结尾（lwhttp 对无尾斜杠的
       代理路径补 301）。 */
    var BASE = location.pathname.replace(/[^\/]*$/, '') || '/';

    var S = {
        sid: null,
        ext: '7.0.0',
        forms: {},     /* formId -> Ext.window.Window */
        comps: {},     /* nodeId -> Ext component */
        nodes: {},     /* nodeId -> 最新节点 JSON */
        busy: 0,
        pollAlive: false,
        ws: null,      /* WebSocket（连接成功后接管事件通道） */
        wsCb: null,    /* 当前在途事件的回调（WS 是请求/响应一一对应） */
        wsTimer: null, /* WS 响应超时定时器（超时走 HTTP 兜底） */
        wsConnecting: false, /* 重连防抖：同一时刻只允许一个连接过程 */
        /* ---- 多页签共享会话 ---- */
        tab: null,     /* 本标签页的随机标识，随事件上送（对话框定向用） */
        primary: false,/* 是否由本页签创建了这个会话 */
        multiTab: false,/* 本页签是"挂"到已有会话上的 */
        after: -1,     /* 推送游标：已经处理到的指令序号 */
        inflight: 0,   /* 在途事件数（判断"对话框是不是我引起的"） */
        /* 事件幂等（审计）：页面实例标识 + 本页内单调递增的事件序号。
           pg 每次加载新生成（刷新也换），服务端按 pg 建去重窗口；eseq 随
           WS→HTTP 重试沿用同一值，服务端见到重复/过期序号直接回当前状态 */
        pg: 'p' + Math.random().toString(36).slice(2, 10) + Date.now().toString(36),
        eseq: 0
    };

    /* 当前活动窗体与激活返回栈（OnActivate/OnDeactivate 用） */
    var LW_ACTIVE_FORM = -1;
    var LW_FORM_PREV = [];

    /* ---------------- 工具 ---------------- */

    function log() {
        if (window.console && console.log) {
            console.log.apply(console, ['[lw]'].concat([].slice.call(arguments)));
        }
    }

    function esc(s) {
        return Ext.util.Format.htmlEncode(s == null ? '' : String(s));
    }

    /* LCL Caption 的加速键语义（&X 显示成带下划线的 X，Alt+X 触发；
       && 是字面 &；孤立的 & 原样显示）。与 lw-alpine.js 的 accHtml 同一算法：
       输入「已经 esc 过」的文本，返回 HTML。accText = esc + accHtml。 */
    function accHtml(es) {
        if (!es || es.indexOf('&amp;') < 0) return es || '';
        var out = '', i = 0;
        while (i < es.length) {
            if (es.charAt(i) === '&' && es.substr(i, 5) === '&amp;') {
                if (es.substr(i + 5, 5) === '&amp;') {
                    out += '&amp;'; i += 10; continue;
                }
                var ch = es.charAt(i + 5);
                if (ch && ch !== '&' && ch !== '<' && ch !== '"') {
                    out += '<u>' + ch + '</u>'; i += 6; continue;
                }
                out += '&amp;'; i += 5; continue;
            }
            out += es.charAt(i); i++;
        }
        return out;
    }
    /* on === 0 表示服务端说这个控件的 ShowAccelChar=False：
       Caption 里的 & 是字面量，和 LCL 一样原样显示 */
    function accText(s, on) { return on === 0 ? esc(s) : accHtml(esc(s)); }
    /* 带换行的文本（TLabel/TStaticText 的 Caption 可含 LineEnding）：
       LCL DrawText 对 Caption 里的 CR/LF 是真的换行，与 WordWrap 无关；
       HTML 里裸换行会被折叠成空格，必须在 esc 之后补成 <br>。
       只给 label/static 的渲染点用 —— 按钮/页签/菜单等单行 Caption 不做。 */
    function brText(s, on) {
        var es = esc(s).replace(/\r\n|\r|\n/g, '<br>');
        return on === 0 ? es : accHtml(es);
    }

    /* Alt+字母 触发加速键：找可见的可交互元素（按钮 / 复选框 label /
       页签 / 菜单项）里带 <u>k</u> 的那个并点击。 */
    var ACCEL_HOSTS = '.x-btn, button, label, .x-tab, .x-menu-item, ' +
        '.lw-tab, .lw-menu-item, .lw-menu-top';
    document.addEventListener('keydown', function (e) {
        if (!e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
        var k = (e.key || '').toLowerCase();
        if (!k || k.length !== 1) return;
        var els = document.querySelectorAll(ACCEL_HOSTS);
        for (var i = 0; i < els.length; i++) {
            var el = els[i];
            if (el.disabled || (el.getAttribute && el.getAttribute('aria-disabled') === 'true')) continue;
            if (!(el.offsetWidth || el.offsetHeight)) continue;
            var us = el.querySelectorAll('u');
            for (var j = 0; j < us.length; j++) {
                if ((us[j].textContent || '').trim().toLowerCase() === k) {
                    e.preventDefault();
                    el.click();
                    return;
                }
            }
        }
    });

    function px(n) { return (n || 0) + 'px'; }

    function isContainer(node) {
        return ['form', 'panel', 'groupbox', 'scrollbox', 'tabsheet', 'frame', 'tabs', 'toolbar'].indexOf(node.kind) >= 0;
    }

    function api(path, data, cb, opts) {
        opts = opts || {};
        Ext.Ajax.request({
            url: path,
            method: data ? 'POST' : 'GET',
            params: (!data && opts.params) ? opts.params : undefined,
            jsonData: data || undefined,
            timeout: opts.timeout || 60000,
            headers: { 'Content-Type': 'application/json' },
            success: function (resp) {
                var d = null;
                try { d = Ext.decode(resp.responseText, true); } catch (e) { d = null; }
                if (!d) { if (cb) cb(null, 'bad json'); return; }
                if (cb) cb(d, null);
            },
            failure: function (resp, opts2) {
                if (cb) cb(null, 'http ' + (resp ? resp.status : '?'));
            }
        });
    }

    function showSplash(txt) {
        var el = document.getElementById('lw-splash');
        if (!el) return;
        el.style.display = '';
        if (txt) el.innerHTML = '<div class="lw-splash-box">' + esc(txt) + '</div>';
    }

    function hideSplash() {
        var el = document.getElementById('lw-splash');
        if (el) el.style.display = 'none';
    }

    function setBusy(on) {
        if (on) S.busy++; else S.busy = Math.max(0, S.busy - 1);
        var el = document.getElementById('lw-busy');
        if (el) el.style.display = S.busy > 0 ? 'block' : 'none';
    }

    /* ---------------- 文件上传 ---------------- */

    /* 'Text|*.txt;*.csv|All|*.*' 或 '*.csv' -> input.accept 用的小写扩展名列表 */
    function filterToAccept(f) {
        var out = [], parts = String(f).split('|');
        parts.forEach(function (p) {
            p.split(';').forEach(function (m) {
                m = Ext.String.trim(m);
                if (m.indexOf('*.') === 0) {
                    var e = m.substring(1).toLowerCase();
                    if (out.indexOf(e) < 0) out.push(e);
                }
            });
        });
        return out.join(',');
    }

    function pickFile(node, btn) {
        var inp = document.createElement('input');
        inp.type = 'file';
        if (node.multiple) inp.multiple = true;
        /* TLWCamera：固定只要图片，capture 唤起系统相机（桌面浏览器忽略） */
        var acc = (node.kind === 'camera') ? 'image/*' : filterToAccept(node.filter);
        if (acc) inp.accept = acc;
        if (node.kind === 'camera' && node.capture) inp.setAttribute('capture', node.capture);
        inp.style.position = 'fixed';
        inp.style.left = '-9999px';
        document.body.appendChild(inp);

        function cleanup() {
            try { document.body.removeChild(inp); } catch (e) { }
        }

        inp.onchange = function () {
            var files = inp.files;
            if (!files || !files.length) { cleanup(); return; }
            uploadFiles(node, btn, files, cleanup);
        };
        inp.click();
    }

    /* 桌面端（鼠标/触控板 + 安全上下文）用网页摄像头取景；手机/平板仍走
       capture 唤起系统相机；失败一次后降级为选文件（见 openWebcam 注释）。 */
    function canUseWebcam(node) {
        return !!(node && node.kind === 'camera' && !node._camFail &&
            window.isSecureContext && navigator.mediaDevices &&
            navigator.mediaDevices.getUserMedia && window.matchMedia &&
            window.matchMedia('(hover: hover) and (pointer: fine)').matches);
    }

    function openWebcam(node, btn) {
        navigator.mediaDevices.getUserMedia({
            audio: false,
            video: {
                facingMode: node.capture === 'user' ? 'user' : 'environment',
                width: { ideal: 1280 }, height: { ideal: 720 }
            }
        }).then(function (stream) {
            var wrap = document.createElement('div');
            wrap.style.cssText = 'position:fixed;left:0;top:0;right:0;bottom:0;z-index:99999;' +
                'background:rgba(0,0,0,.62);display:flex;align-items:center;justify-content:center;';
            var box = document.createElement('div');
            box.style.cssText = 'background:#fff;border-radius:10px;padding:12px;' +
                'box-shadow:0 12px 40px rgba(0,0,0,.4);max-width:94vw;';
            var vid = document.createElement('video');
            vid.autoplay = true; vid.playsInline = true; vid.muted = true;
            vid.srcObject = stream;
            vid.style.cssText = 'display:block;max-width:86vw;max-height:64vh;' +
                'border-radius:6px;background:#000;' +
                (node.capture === 'user' ? 'transform:scaleX(-1);' : '');
            var bar = document.createElement('div');
            bar.style.cssText = 'display:flex;gap:10px;justify-content:flex-end;margin-top:10px;';
            var bFile = document.createElement('button');
            bFile.type = 'button'; bFile.className = 'lw-btn'; bFile.textContent = lwT('选择图片');
            var bCancel = document.createElement('button');
            bCancel.type = 'button'; bCancel.className = 'lw-btn'; bCancel.textContent = lwT('取消');
            var bShot = document.createElement('button');
            bShot.type = 'button'; bShot.className = 'lw-btn lw-cam'; bShot.textContent = lwT('拍摄');
            bar.appendChild(bFile); bar.appendChild(bCancel); bar.appendChild(bShot);
            box.appendChild(vid); box.appendChild(bar); wrap.appendChild(box);
            document.body.appendChild(wrap);

            function stop() {
                try { stream.getTracks().forEach(function (t) { t.stop(); }); } catch (e) { }
                try { document.body.removeChild(wrap); } catch (e) { }
            }
            bCancel.onclick = stop;
            wrap.onclick = function (e) { if (e.target === wrap) stop(); };
            bFile.onclick = function () { stop(); pickFile(node, btn); };
            bShot.onclick = function () {
                var w = vid.videoWidth, h = vid.videoHeight;
                if (!w || !h) { Ext.Msg.alert(lwT('画面还没准备好'), lwT('摄像头刚打开，稍等一下再拍。')); return; }
                var scale = Math.min(1, 1600 / Math.max(w, h));
                var cv = document.createElement('canvas');
                cv.width = Math.round(w * scale);
                cv.height = Math.round(h * scale);
                cv.getContext('2d').drawImage(vid, 0, 0, cv.width, cv.height);
                stop();
                cv.toBlob(function (blob) {
                    if (!blob) return;
                    var file = new File([blob], 'photo-' + Date.now() + '.jpg',
                        { type: 'image/jpeg' });
                    uploadFiles(node, btn, [file], null);
                }, 'image/jpeg', 0.9);
            };
        }).catch(function (err) {
            node._camFail = true;
            var why = (err && err.name === 'NotFoundError')
                ? lwT('这台电脑上没有检测到摄像头')
                : (err && err.name === 'NotAllowedError')
                    ? lwT('浏览器拒绝了摄像头权限（可点地址栏左侧的摄像头图标重新允许）')
                    : lwT('当前页面不能调用摄像头（网页需为 HTTPS 或 localhost）');
            Ext.Msg.alert(lwT('无法打开摄像头'), why + lwT('。已改为「选择图片文件」，再点一次拍照按钮即可。'));
        });
    }

    function uploadFiles(node, btn, files, done) {
        var fd = new FormData(), i;
        for (i = 0; i < files.length; i++) fd.append('f' + i, files[i], files[i].name);

        var base = node.caption || (node.kind === 'camera' ? lwT('拍照…') : lwT('上传文件…'));
        var busyWord = (node.kind === 'camera') ? lwT('保存中 ') : lwT('上传中 ');
        var xhr = new XMLHttpRequest();
        xhr.open('POST', BASE + 'lw/api/upload?sid=' + encodeURIComponent(S.sid || '') +
            '&id=' + node.id, true);

        xhr.upload.onprogress = function (e) {
            if (e.lengthComputable && btn.setText) {
                btn.setText(busyWord + Math.round(e.loaded * 100 / e.total) + '%');
            }
        };
        function finish() {
            setBusy(false);
            try { btn.setText(base); } catch (e) { }
            if (done) done();
        }
        xhr.onload = function () {
            var d = null;
            try { d = Ext.decode(xhr.responseText, true); } catch (e) { d = null; }
            finish();
            if (d && d.ok) {
                applyPayload(d);
            } else {
                Ext.Msg.alert(lwT('上传失败'), esc((d && d.err) || ('HTTP ' + xhr.status)));
            }
        };
        xhr.onerror = function () {
            finish();
            Ext.Msg.alert(lwT('上传失败'), lwT('网络错误'));
        };
        setBusy(true);
        xhr.send(fd);
    }

    /* ---------------- 事件回传 ---------------- */

    function collectVal(cmp, node) {
        if (!cmp) return '';
        try {
            if (node.kind === 'checkbox' || node.kind === 'radio' || node.kind === 'dbcheckbox') return cmp.getValue() ? '1' : '0';
            /* 日期/时间选择器统一回传 ISO 串，服务端按 ScanDateTime 解析 */
            if (node.kind === 'dateedit') {
                var dv = cmp.getValue();
                return dv ? Ext.Date.format(dv, 'Y-m-d') : '';
            }
            if (node.kind === 'timeedit') {
                var tv = cmp.getValue();
                return tv ? Ext.Date.format(tv, 'H:i:s') : '';
            }
            /* TDateTimePicker（DateTimeCtrls）：按 dtkind 回传对应精度的 ISO 串 */
            if (node.kind === 'datetimeedit') {
                var dv2 = cmp.getValue();
                if (!dv2) return '';
                if (node.dtkind === 'time') return Ext.Date.format(dv2, 'H:i:s');
                if (node.dtkind === 'datetime') return Ext.Date.format(dv2, 'Y-m-d H:i:s');
                return Ext.Date.format(dv2, 'Y-m-d');
            }
            if (cmp.getValue) {
                var v = cmp.getValue();
                return v == null ? '' : String(v);
            }
        } catch (e) { }
        return '';
    }

    /* 会承载"用户输入值"的控件类型（与服务端 LWIsSnapField 对应） */
    var FIELD_KINDS = ['edit', 'maskedit', 'memo', 'spin', 'floatspin', 'combo',
        'checkbox', 'radio', 'dbedit', 'dbmemo', 'dbcheckbox', 'dbcombo',
        'dblookup', 'dateedit', 'timeedit', 'datetimeedit'];

    function owningWin(c) {
        if (!c) return null;
        if (c.isWindow) return c;
        try { return c.up('window'); } catch (e) { return null; }
    }

    /* 绑定"元素级"事件（click/dblclick/contextmenu…）。
       控件可能在未渲染时创建（懒加载的页签 / 折叠面板），getEl() 为空
       —— 直接绑会静默失败，必须挂到 afterrender，等渲染好再绑。 */
    function onEl(cmp, ev, fn) {
        try {
            var el = cmp.getEl ? cmp.getEl() : null;
            if (el) { el.on(ev, fn); return; }
        } catch (e) { }
        try {
            cmp.on('afterrender', function () {
                try { cmp.getEl().on(ev, fn); } catch (e2) { }
            });
        } catch (e3) { }
    }

    /* 同一窗体里所有输入控件的当前值：{控件 id: 值}。
       服务端派发事件前会先写回这些值，这样 OnClick 里读 Edit.Text
       拿到的是用户刚输入的，而不是构建窗体时的初始值。 */
    function formVals(node) {
        var win = owningWin(S.comps[node.id]);
        if (!win) return null;
        var out = {}, any = false;
        Object.keys(S.comps).forEach(function (id) {
            var c = S.comps[id], n = S.nodes[id];
            if (!c || !n || FIELD_KINDS.indexOf(n.kind) < 0) return;
            if (owningWin(c) !== win) return;
            out[id] = collectVal(c, n);
            any = true;
        });
        return any ? out : null;
    }

    function applyEventResp(resp, err) {
        if (err) { log('event failed', err); return; }
        if (resp && resp.ok) applyPayload(resp);
        else if (resp && resp.err) log('event err', resp.err);
    }

    /* HTTP 兜底发送：WS 半死/超时/发送失败时，保证这次点击至少送达一次。
       （服务端 WS 空闲保活修复前，连接 100ms 一断，事件落进死连接
       就静默消失 —— 用户看到的就是"点了没反应"。） */
    function sendEventHttp(payload) {
        setBusy(true);
        S.inflight++;
        /* 超时必须大于服务端的模态等待上限（LW_MODAL_TIMEOUT_MS = 180s）：
           点开对话框的那个事件会一直挂到用户应答为止，60s 就 abort 的话
           服务端稍后写响应时对端已断（EWriteError/streams.inc:631），
           而且对话框的应答还会落在一条已经废弃的请求上 */
        api(BASE + 'lw/api/event', payload, function (resp, err) {
            S.inflight--;
            setBusy(false);
            applyEventResp(resp, err);
        }, { timeout: 200000 });
    }

    function fire(node, ev, extra) {
        if (!S.sid) return;
        var payload = { sid: S.sid, id: node.id, ev: ev, tab: S.tab,
            pg: S.pg, eseq: ++S.eseq };
        if (extra) Ext.apply(payload, extra);
        /* 带上窗体值快照：没挂 OnChange 的编辑框（登录窗体的用户名/密码
           就是）平时不回传值，服务端只有初始 Text —— 点"登录"会拿旧密码
           去校验，输错也能进主页。 */
        if (!payload.vals) {
            var snap = formVals(node);
            if (snap) payload.vals = snap;
        }
        /* WebSocket 已连接：事件走 WS 帧（与 POST /lw/api/event 的 body
           同构），响应从同一连接回来。同一时刻只允许一个在途事件，
           有未决回调就退回 HTTP。
           注意：WS 现在只负责"事件请求/响应"，服务端推送一律走长轮询，
           所以这个页签同时开着 WS 和一条 poll 是正常状态。 */
        if (S.ws && S.ws.readyState === 1 && !S.wsCb) {
            setBusy(true);
            S.inflight++;
            var cbSelf = function (resp, err) {
                if (S.wsTimer) { clearTimeout(S.wsTimer); S.wsTimer = null; }
                S.inflight--;
                setBusy(false);
                if (err) {
                    /* 连接死了不算失败：换 HTTP 重发一次 */
                    sendEventHttp(payload);
                    return;
                }
                applyEventResp(resp, null);
            };
            S.wsCb = cbSelf;
            /* 响应兜底：只在**连接真的断了**（readyState 不是 OPEN）时
               撤回调 + 断连 + 转 HTTP 重发；连接还开着就继续等。
               事件可能正挂在服务端对话框上（服务端最长等 180s），
               早期写的是"5 秒没回音就重发"，于是：①同一个事件被执行
               两次（对话框弹两遍/计数加两次）；②关掉的旧连接上服务端
               稍后写响应必然失败，IDE 里就是那个 EWriteError 异常框。 */
            var waited = 0;
            var tick = function () {
                if (S.wsCb !== cbSelf) return;
                if (S.ws && S.ws.readyState === 1 && waited < 190000) {
                    waited += 5000;
                    S.wsTimer = Ext.defer(tick, 5000);
                    return;
                }
                S.wsCb = null;
                S.inflight--;
                setBusy(false);
                try { if (S.ws) S.ws.close(); } catch (e0) { }
                sendEventHttp(payload);
            };
            S.wsTimer = Ext.defer(tick, 5000);
            try { S.ws.send(JSON.stringify(payload)); }
            catch (e) {
                if (S.wsTimer) { clearTimeout(S.wsTimer); S.wsTimer = null; }
                S.wsCb = null; S.inflight--; setBusy(false);
                sendEventHttp(payload);
            }
            return;
        }
        sendEventHttp(payload);
    }

    /* 硬件通道桥：与 alpine 同一份契约（lw-hw.js 认 fireById / sid） */
    window['__lwHW'] = {
        fireById: function (id, ev, extra) {
            var n = S.nodes && S.nodes[id];
            if (n) fire(n, ev, extra);
        },
        sid: function () { return S.sid || ''; },
        renderer: 'ext'
    };

    function fireChange(node, cmp) {
        fire(node, 'OnChange', { val: collectVal(cmp, node) });
    }

    /* ---------------- 样式 ---------------- */

    function styleOf(node) {
        var f = node.font || {}, st = {};
        if (f.size) st.fontSize = Math.round(f.size * 4 / 3) + 'px';
        if (f.name && f.name !== 'default') st.fontFamily = f.name;
        if (f.style) {
            if (f.style.indexOf('b') >= 0) st.fontWeight = 'bold';
            if (f.style.indexOf('i') >= 0) st.fontStyle = 'italic';
            if (f.style.indexOf('u') >= 0) st.textDecoration = 'underline';
        }
        if (node.fg) st.color = node.fg;
        return st;
    }

    function fieldStyleOf(node) {
        var f = node.font || {}, st = [];
        if (f.size) st.push('font-size:' + Math.round(f.size * 4 / 3) + 'px');
        if (f.name && f.name !== 'default') st.push('font-family:' + f.name);
        if (node.fg) st.push('color:' + node.fg);
        return st.join(';');
    }

    function applyStyle(cmp, node) {
        if (!cmp || !cmp.getEl) return;
        var st = styleOf(node);
        try {
            if (cmp.getEl()) {
                cmp.getEl().setStyle(st);
                /* Ext 按钮的文字在 .x-btn-inner 里，scale（small/medium）类把
                   font-size 写死在内层，外层 el 的字体进不去 —— 结果按钮文字
                   永远 11px，跟 Label/Memo（13px 起）对不上。内层一起设。 */
                var inner = cmp.getEl().down('.x-btn-inner');
                if (inner) inner.setStyle(st);
            }
        } catch (e) { }
    }

    /* ---------------- LCL Hint -> 浏览器提示 ----------------
       TControl.Hint 在浏览器端走 Ext QuickTips（元素上的 data-qtip 委托）：
       外观统一、延迟/停留时长可控，不依赖 Ext 组件是否支持 tooltip 配置
       （自定义控件、TShape/TBevel、仪表盘的 el 都只有 DOM）。
       注意：QuickTips 不 init 就完全不出提示 —— 见 start() 里的初始化。 */
    var hintTips = false;

    function initHintTips() {
        if (hintTips) return;
        hintTips = true;
        try {
            /* animate, { dismissDelay } —— 默认 5 秒对中文提示偏短，给 12 秒 */
            Ext.tip.QuickTipManager.init(true, { dismissDelay: 12000 });
        } catch (e) { log('quicktips init failed', e); }
    }

    function applyHint(cmp, node) {
        if (!cmp) return;
        var put = function () {
            var el = null;
            try { el = cmp.getEl(); } catch (e) { }
            if (!el || !el.dom) return;
            var h = node.hint ? String(node.hint) : '';
            if (h) {
                /* QuickTip 把 data-qtip 的内容当 HTML 插进提示体，先转义 */
                el.dom.setAttribute('data-qtip', esc(h).replace(/\r?\n/g, '<br>'));
            } else {
                el.dom.removeAttribute('data-qtip');
            }
        };
        if (cmp.rendered) { put(); return; }
        if (!cmp.__lwHintBound) {
            cmp.__lwHintBound = true;
            try {
                cmp.on('afterrender', function () {
                    applyHint(cmp, cmp.__lwNode || node);
                });
            } catch (e) { }
        }
    }

    /* ---------------- 组件工厂 ---------------- */

    function baseCfg(node) {
        var cfg = {
            x: node.x, y: node.y, width: node.w, height: node.h,
            hidden: node.visible === false,
            disabled: node.enabled === false
        };
        /* Hint 不在这里塞 cfg.tooltip：统一由 applyHint 写 data-qtip，
           否则部分控件（自绘/无 el 的）会漏，重复设置还可能被覆盖 */
        return cfg;
    }

    /* ---------------- 仪表盘（TLWGauge）----------------
       纯 SVG，不依赖 Ext charts 包：外圈刻度 + 数值弧 + 指针 + 数值。
       服务端只给 value/min/max/unit/warn/danger，画法全在浏览器。 */
    function gaugeSig(n) {
        return [n.value, n.min, n.max, n.unit, n.warn, n.danger, n.w, n.h].join('|');
    }

    function gaugeSvg(n) {
        var w = n.w || 220, h = n.h || 140;
        var min = (n.min == null ? 0 : n.min);
        var max = (n.max == null ? 100 : n.max);
        if (max <= min) max = min + 1;
        var v = n.value == null ? min : n.value;
        if (v < min) v = min;
        if (v > max) v = max;
        var f = (v - min) / (max - min);

        var cx = w / 2, cy = h * 0.8;
        var r = Math.max(20, Math.min(w * 0.44, h * 0.6));
        var col = '#188038';
        if (n.danger && f >= n.danger) col = '#d93025';
        else if (n.warn && f >= n.warn) col = '#f29900';

        function pt(frac, rad) {
            var a = Math.PI + Math.PI * frac;
            return [cx + rad * Math.cos(a), cy + rad * Math.sin(a)];
        }
        function arc(f0, f1, rad) {
            var a = pt(f0, rad), b = pt(f1, rad);
            /* large-arc 恒为 0：本仪表弧角最大 180°（f1-f0 ≤ 1），只有
               "大弧"标志为 0 才按给定半径画。曾写成 (f1-f0)>0.5?1:0，
               值一过半程 SVG 就按大弧另选圆心 —— 值弧整条鼓到底弧外面
               （56%/91% 错位），100% 时弦恰为直径两圆心重合又跟底弧完全
               重合，看起来"满格没画上"。 */
            return 'M ' + a[0].toFixed(1) + ' ' + a[1].toFixed(1) +
                ' A ' + rad.toFixed(1) + ' ' + rad.toFixed(1) + ' 0 0 1 ' +
                b[0].toFixed(1) + ' ' + b[1].toFixed(1);
        }

        var parts = [];
        parts.push('<svg width="' + w + '" height="' + h + '" viewBox="0 0 ' + w + ' ' + h +
            '" xmlns="http://www.w3.org/2000/svg">');
        /* 底图轨道与值弧同半径同粗细（r / 10）：进度弧直接压在灰轨道上，
           起点终点都和轨道重合 —— 用户预期就是"进度条叠在灰底上"。
           （曾画成内圈 r-10 / 7 的平行弧，和灰底之间留缝，被当成错位 bug） */
        parts.push('<path d="' + arc(0, 1, r) + '" fill="none" stroke="#e3e8ee" stroke-width="10" stroke-linecap="round"/>');
        if (f > 0.001)
            parts.push('<path d="' + arc(0, f, r) + '" fill="none" stroke="' + col + '" stroke-width="10" stroke-linecap="round"/>');
        /* 刻度（在值弧内侧） */
        for (var i = 0; i <= 10; i++) {
            var a1 = pt(i / 10, r - 21), a2 = pt(i / 10, r - 15);
            parts.push('<line x1="' + a1[0].toFixed(1) + '" y1="' + a1[1].toFixed(1) +
                '" x2="' + a2[0].toFixed(1) + '" y2="' + a2[1].toFixed(1) +
                '" stroke="#c3ced9" stroke-width="1"/>');
        }
        var tip = pt(f, r * 0.72);
        parts.push('<line x1="' + cx + '" y1="' + cy + '" x2="' + tip[0].toFixed(1) +
            '" y2="' + tip[1].toFixed(1) + '" stroke="' + col + '" stroke-width="3" stroke-linecap="round"/>');
        parts.push('<circle cx="' + cx + '" cy="' + cy + '" r="5" fill="' + col + '"/>');
        var fs = Math.max(13, Math.min(w / 6, h / 4.2));
        var txt = (Math.round(v * 100) / 100) + (n.unit || '');
        parts.push('<text x="' + cx + '" y="' + (cy - 12) + '" text-anchor="middle" ' +
            'font-size="' + fs.toFixed(0) + '" font-weight="bold" fill="' + col + '">' +
            esc(txt) + '</text>');
        if (n.caption)
            parts.push('<text x="' + cx + '" y="14" text-anchor="middle" font-size="12" fill="#5b6b7b">' +
                esc(n.caption) + '</text>');
        parts.push('</svg>');
        return parts.join('');
    }

    /* ---------------- 取色器（TLWColorPicker）---------------- */
    function applyColor(cmp, n) {
        try {
            cmp.update('<div class="lw-swatch" style="background:' +
                esc(n.value || '#ffffff') + '"></div>');
        } catch (e) { }
    }

    function openColorPicker(cmp, node) {
        if (typeof Ext.picker === 'undefined') { log('colorpicker unavailable'); return; }
        var cur = String(node.value || '#ffffff').replace('#', '');
        var win = Ext.create('Ext.window.Window', {
            title: lwT('选择颜色'),
            width: 210, height: 216,
            layout: 'fit',
            modal: false,
            resizable: false,
            closeAction: 'destroy',
            items: [{
                xtype: 'colorpicker',
                listeners: {
                    select: function (p, sel) {
                        var hex = '#' + String(sel).toUpperCase();
                        node.value = hex;
                        applyColor(cmp, node);
                        /* 值跟着事件走（服务端 LWApplyValue 写回 Color 属性）*/
                        fire(node, 'OnColorChange', { val: hex });
                        try { win.close(); } catch (e) { }
                    }
                }
            }]
        });
        /* Ext 7.5 的 Ext.picker.Color.select() 对调色板（40 个标准色）里
           不存在的颜色会空引用崩溃（selectedEl 为 null 还 addCls）。
           所以初始值绝不能放进构造配置——渲染期就会调 select，show() 当场
           抛异常：定位代码不执行 → 面板甩到视口左上角；异常再穿透事件链
           → 之后点什么都不响应。当前颜色只在弹出后 try/catch 预选，
           不在标准色里就放弃（只是色板无高亮格，选色无损）。 */
        /* 贴着取色块弹出。showAt 一步到位（show 完了再 setPosition 中间
           有空窗且多一轮布局）；坐标夹在视口范围内，别让面板半个身子出屏 */
        try {
            var b = cmp.getEl().getBox();
            var vw = Ext.Element.getViewportWidth(), vh = Ext.Element.getViewportHeight();
            var x = Math.min(Math.max(8, b.x), Math.max(8, vw - 226));
            var y = Math.min(Math.max(8, b.y + b.height + 4), Math.max(8, vh - 240));
            win.showAt(x, y);
        } catch (e) {
            win.show();
        }
        try {
            var pk = win.down('colorpicker');
            if (pk && cur) {
                try { pk.select(cur, true); } catch (eSel) { }
            }
        } catch (ePk) { }
        return win;
    }

    /* innerHTML 插进去的 <script> 不会自动执行（浏览器规定），
       TLWHTMLFrame 里想跑脚本（比如演示 AJAX 端点）就得自己重新 eval。
       内容视为可信（服务端业务代码写死的），与 Ext 的 html 配置同一信任级别。 */
    function execHtmlScripts(el) {
        if (!el) return;
        var list = [];
        try { list = el.querySelectorAll('script'); } catch (e) { return; }
        for (var i = 0; i < list.length; i++) {
            try {
                (0, eval)(list[i].textContent || list[i].innerHTML || '');
            } catch (e2) {
                log('htmlframe script error', e2);
            }
        }
    }

    /* ---------------- 会话级遮罩（uniScreenMask 对应物）---------------- */
    var maskEl = null;
    function setScreenMask(show, text) {
        if (!show) {
            if (maskEl && maskEl.parentNode) {
                try { maskEl.parentNode.removeChild(maskEl); } catch (e) { }
            }
            maskEl = null;
            return;
        }
        if (!maskEl) {
            maskEl = document.createElement('div');
            maskEl.className = 'lw-mask';
            maskEl.innerHTML = '<div class="lw-mask-box">' +
                '<div class="lw-mask-spin"></div>' +
                '<div class="lw-mask-text"></div></div>';
            document.body.appendChild(maskEl);
        }
        maskEl.querySelector('.lw-mask-text').textContent = text || '';
    }

    function createNode(node, ct) {
        var cmp = null;
        try {
            cmp = build(node, ct);
        } catch (e) {
            log('create failed', node.kind, node.name, e);
            cmp = Ext.create('Ext.Component', {
                x: node.x, y: node.y, width: node.w, height: node.h,
                autoEl: { tag: 'div', html: '<div class="lw-unknown">' + esc(node.cls || node.kind) + '</div>' }
            });
            if (ct) ct.add(cmp);
        }
        if (!cmp) return null;
        if (node.id) { S.comps[node.id] = cmp; S.nodes[node.id] = node; }
        cmp.__lwNode = node;
        applyStyle(cmp, node);
        applyHint(cmp, node);
        bindEvents(cmp, node);
        return cmp;
    }

    function addTo(cmp, ct) {
        if (!ct || !cmp) return cmp;
        ct.add(cmp);
        cmp.__lwParent = ct;
        return cmp;
    }

    function build(node, ct) {
        var cfg = baseCfg(node), k = node.kind, c;

        switch (k) {
            case 'form':
                return buildForm(node);

            case 'label':
            case 'static':
                cfg.autoEl = {
                    tag: 'div',
                    html: brText(node.text != null ? node.text : node.caption, node.acc),
                    style: 'white-space:' + (node.wordwrap ? 'normal' : 'nowrap') + ';overflow:hidden;'
                };
                /* LCL TAlignment 序数：0=左 1=右 2=中（坑 156：之前按
                   1=中 2=右 映射，taCenter 的标签全被渲染成右对齐） */
                if (node.textalign === 2) cfg.autoEl.style += 'text-align:center;';
                else if (node.textalign === 1) cfg.autoEl.style += 'text-align:right;';
                /* TBoundLabel 的高度交给文字自己：LCL 给的 24px 盒子里文字只
                   占上半部分，固定高度会在标签和编辑框之间白留一条（看起来
                   "间距偏大"）。auto 高度下盒子贴着文字走，间距就是 LabelSpacing。 */
                if (node.boundfor) delete cfg.height;
                /* TLabel.AutoSize：单行标签盒子缩到文字宽，文字贴 Left，
                   Alignment(taCenter) 因此不起作用。nogui 服务端量不准 CJK
                   字宽，宽高都不下发，绝对定位的 el 按内容自适应；
                   带换行的保留服务端宽度、高度自适应。 */
                if (node.autosize && !node.wordwrap) { delete cfg.width; delete cfg.height; }
                else if (node.autosize) delete cfg.height;
                c = addTo(Ext.create('Ext.Component', cfg), ct);
                /* TLabeledEdit 的 TBoundLabel：服务端按编辑框边界给了初值，
                   但 lpLeft/lpRight 依赖标签真实宽度（nogui 服务端量 CJK
                   会偏），渲染后按 DOM 实测宽度精修一次。
                   labelpos: lpAbove=0 lpBelow=1 lpLeft=2 lpRight=3 */
                if (node.boundfor) {
                    var fixTries = 0;
                    var fixBound = function () {
                        Ext.defer(function () {
                            try {
                                if (!c.rendered || !c.getEl()) return retryFix();
                                var ed = null, comps = Ext.ComponentQuery.query('component');
                                for (var i2 = 0; i2 < comps.length; i2++) {
                                    var n2 = comps[i2].__lwNode;
                                    if (n2 && n2.name === node.boundfor &&
                                        comps[i2].rendered && comps[i2].getEl()) { ed = comps[i2]; break; }
                                }
                                if (!ed) return retryFix();
                                /* reconcile 会换掉 __lwNode（新对象），坐标/间距
                                   一律读最新的那份，别用创建时的闭包变量 */
                                var nd = c.__lwNode || node;
                                var ee = ed.getEl(), le = c.getEl();
                                /* 页签没激活 / 窗口还没显示时盒子全是 0，这时候
                                   定位会把标签挪到面板外（刷新后"标签不见了"就是这个
                                   —— 等它可见再来一次，别拿 0 当坐标） */
                                if ((!ee.getWidth() && !ee.getHeight()) || !le.getHeight()) return retryFix();
                                var sp = (nd.labelspacing != null && nd.labelspacing >= 0) ? nd.labelspacing : 4;
                                /* Ext 的 getXY/getBox 是页面坐标，setPosition 要的是
                                   父容器局部坐标 —— 直接把页面坐标喂给 setPosition，
                                   父容器原点不在 (0,0) 时标签会整体平移（跑到编辑框
                                   下面去）。用"目标页面位置 - 当前页面位置"的差量
                                   加到当前局部坐标上，跟原点/滚动都无关。 */
                                var ep = ee.getXY(), lp = le.getXY();
                                var lbw = le.getWidth(), lbh = le.getHeight();
                                var ox = 0, oy = 0;
                                if (nd.labelpos === 0) { oy = -lbh - sp; }
                                else if (nd.labelpos === 1) { oy = ee.getHeight() + sp; }
                                else if (nd.labelpos === 2) { ox = -lbw - sp; oy = (ee.getHeight() - lbh) / 2; }
                                else if (nd.labelpos === 3) { ox = ee.getWidth() + sp; oy = (ee.getHeight() - lbh) / 2; }
                                var cur = c.getPosition(true);
                                var nx = cur[0] + (ep[0] + ox - lp[0]);
                                var ny = cur[1] + (ep[1] + oy - lp[1]);
                                c.setPosition(nx, ny);
                                /* 回写到节点：reconcile 的 runLayout 按 node.x/y 重排，
                                   不写回的话下一次事件又用 LCL 的 24px 盒坐标摆回去 */
                                nd.x = nx; nd.y = ny;
                            } catch (e) { }
                        }, fixTries ? 150 : 30);
                    };
                    var retryFix = function () { if (++fixTries <= 4) fixBound(); };
                    /* 同 checkbox：addTo 可能已渲染完，afterrender 不再来 */
                    if (c.rendered) fixBound();
                    else c.on('afterrender', function () { fixTries = 0; fixBound(); });
                    /* 页签切回来 / 窗口显示后再精修一次（隐藏期间量不到盒子） */
                    c.on('show', function () { fixTries = 0; fixBound(); });
                    c.__lwFixBound = fixBound;
                }
                return c;

            case 'button':
            case 'bitbtn':
            case 'speedbutton':
                /* caption 走 esc+加速键解析（&O -> <u>O</u>），顺带堵住 HTML 注入 */
                cfg.text = accText(node.caption || '', node.acc);
                cfg.scale = 'small';
                /* TToggleBox（node.down = Checked）：可保持按下的普通按钮 */
                if (k !== 'speedbutton' && node.down != null) {
                    cfg.enableToggle = true;
                    cfg.allowDepress = node.allowup !== false;
                    cfg.pressed = !!node.down;
                }
                if (k === 'bitbtn' && node.glyph) {
                    /* TBitBtn.Glyph 位图（PNG data URI）：有 Glyph 时优先画它，
                       不再叠加 Kind 内置符号。numGlyphs>1 是多态横向拼接图，
                       只显示第一格（正常态）；尺寸与 glayout 由服务端下发。 */
                    cfg.icon = node.glyph;
                    cfg.iconAlign = node.glayout === 1 ? 'right'
                        : (node.glayout === 2 ? 'top' : (node.glayout === 3 ? 'bottom' : 'left'));
                    c = Ext.create('Ext.button.Button', cfg);
                    addTo(c, ct);
                    lwFixBtnGlyph(c, node);
                    return c;
                }
                if (k === 'bitbtn' && node.btnkind > 0) {
                    /* TBitBtn.Kind -> 浏览器端图标按钮（见 lw.css 的 lw-bic-*） */
                    var BICONS = { 1: 'ok', 2: 'cancel', 3: 'help', 4: 'yes', 5: 'no',
                        6: 'close', 7: 'abort', 8: 'retry', 9: 'ignore',
                        10: 'all', 11: 'notoall', 12: 'yestoall' };
                    var bn = BICONS[node.btnkind];
                    if (bn) cfg.iconCls = 'lw-bic-' + bn;
                }
                if (k === 'speedbutton' && node.groupindex > 0) {
                    /* 互斥组（TSpeedButton.GroupIndex）：可保持按下 */
                    cfg.enableToggle = true;
                    cfg.allowDepress = false;
                    cfg.pressed = !!node.down;
                }
                return addTo(Ext.create('Ext.button.Button', cfg), ct);

            case 'toolbutton':
                if (node.sep) return addTo(Ext.create('Ext.toolbar.Separator', {}), ct);
                cfg.text = accText(node.caption || '', node.acc);
                cfg.scale = 'small';
                /* nogui 下 TToolButton 的 Width/Height 是 LCL 默认值（约 11px），
                   不会按 Caption 自算 —— 照搬会把"动作 1"截成"动"或者压成扁条。
                   浏览器端按文字自动排宽高，忽略服务端宽度和高度。 */
                delete cfg.width;
                delete cfg.height;
                delete cfg.x;
                delete cfg.y;
                return addTo(Ext.create('Ext.button.Button', cfg), ct);

            case 'fileupload':
            case 'camera':
                cfg.text = accText(node.caption || (node.kind === 'camera' ? lwT('拍照…') : lwT('上传文件…')), node.acc);
                cfg.scale = 'small';
                c = Ext.create('Ext.button.Button', cfg);
                addTo(c, ct);
                c.on('click', function () {
                    if (node.kind === 'camera' && canUseWebcam(node)) openWebcam(node, c);
                    else pickFile(node, c);
                });
                return c;

            case 'edit':
            case 'maskedit':
            case 'dbedit':
                /* TMaskEdit 的 editmask 暂不在浏览器端执行掩码校验
                   （见审计报告：已知限制），按普通编辑框渲染 */
                cfg.fieldStyle = fieldStyleOf(node);
                cfg.value = node.text || '';
                cfg.readOnly = !!node.readonly;
                cfg.maxLength = node.maxlength || undefined;
                if (node.password) cfg.inputType = 'password';
                return addTo(Ext.create('Ext.form.field.Text', cfg), ct);

            case 'editbtn':
                /* TCustomEditButton 族（TFileNameEdit/TDirectoryEdit…）：
                   单行编辑框 + "…"按钮，按钮点击回传 OnButtonClick */
                cfg.fieldStyle = fieldStyleOf(node);
                cfg.value = node.text || '';
                cfg.readOnly = !!node.readonly;
                cfg.triggers = {
                    pick: {
                        weight: 1,
                        cls: Ext.baseCSSPrefix + 'form-search-trigger',
                        handler: function () { fire(node, 'OnButtonClick'); }
                    }
                };
                return addTo(Ext.create('Ext.form.field.Text', cfg), ct);

            case 'memo':
            case 'dbmemo':
                cfg.fieldStyle = fieldStyleOf(node);
                cfg.value = (node.text || '').replace(/\r\n/g, '\n');
                cfg.readOnly = !!node.readonly;
                return addTo(Ext.create('Ext.form.field.TextArea', cfg), ct);

            case 'spin':
                cfg.value = node.value || 0;
                cfg.minValue = node.min != null ? node.min : undefined;
                cfg.maxValue = node.max != null ? node.max : undefined;
                cfg.hideTrigger = false;
                return addTo(Ext.create('Ext.form.field.Number', cfg), ct);

            case 'floatspin':
                cfg.value = node.value || 0;
                cfg.decimalPrecision = node.decimals || 2;
                cfg.minValue = node.min != null ? node.min : undefined;
                cfg.maxValue = node.max != null ? node.max : undefined;
                return addTo(Ext.create('Ext.form.field.Number', cfg), ct);

            case 'dateedit':
                /* TDateEdit -> Ext datefield。value 用服务端下发的 ISO 串，
                   显示格式统一 Y-m-d，与服务端 ScanDateTime 的解析格式一致 */
                cfg.format = 'Y-m-d';
                cfg.value = node.iso || '';
                cfg.readOnly = !!node.readonly;
                cfg.editable = !node.readonly;
                return addTo(Ext.create('Ext.form.field.Date', cfg), ct);

            case 'timeedit':
                /* TTimeEdit -> Ext timefield，格式统一 H:i:s */
                cfg.format = 'H:i:s';
                cfg.value = node.iso || '';
                cfg.readOnly = !!node.readonly;
                cfg.editable = !node.readonly;
                return addTo(Ext.create('Ext.form.field.Time', cfg), ct);

            case 'datetimeedit':
                /* TDateTimePicker（DateTimeCtrls）。dtkind 决定是纯日期、
                   纯时间还是日期+时间：date/time 与上面两个 kind 同构；
                   datetime 用 datefield 带时间格式（格式串里带 H:i:s，
                   手输时间也认，日期仍走日历面板） */
                if (node.dtkind === 'time') {
                    cfg.format = 'H:i:s';
                    cfg.value = node.iso || '';
                    cfg.readOnly = !!node.readonly;
                    cfg.editable = !node.readonly;
                    return addTo(Ext.create('Ext.form.field.Time', cfg), ct);
                }
                cfg.format = (node.dtkind === 'datetime') ? 'Y-m-d H:i:s' : 'Y-m-d';
                cfg.value = node.iso || '';
                cfg.readOnly = !!node.readonly;
                cfg.editable = !node.readonly;
                return addTo(Ext.create('Ext.form.field.Date', cfg), ct);

            case 'chart':
                /* TLWChart（uniChart 对应物）：ext 的 charts 包渲染 */
                return addTo(buildChart(node, cfg), ct);

            case 'gauge': {
                /* TLWGauge：纯 SVG，不吃 charts 包 */
                var g = Ext.create('Ext.Component', cfg);
                g.update(gaugeSvg(node));
                g.__lwGaugeSig = gaugeSig(node);
                return addTo(g, ct);
            }

            case 'color': {
                /* TLWColorPicker：色块 + 点开调色板。
                   懒加载页签里创建时 el 还没渲染，用 onEl 挂 afterrender */
                var cp = Ext.create('Ext.Component', cfg);
                applyColor(cp, node);
                onEl(cp, 'click', function () {
                    openColorPicker(cp, S.nodes[node.id] || node);
                });
                try {
                    cp.on('afterrender', function () {
                        try { cp.getEl().setStyle('cursor', 'pointer'); } catch (e2) { }
                    });
                } catch (e) { }
                return addTo(cp, ct);
            }

            case 'checkbox':
            case 'dbcheckbox':
                cfg.boxLabel = accText(node.caption || '', node.acc);
                /* LCL 三态：State=cbGrayed(2)。Ext 复选框原生不支持第三态，
                   用 DOM 的 indeterminate 补上（渲染后打补丁） */
                cfg.checked = !!node.checked;
                cfg.inputValue = '1';
                c = addTo(Ext.create('Ext.form.field.Checkbox', cfg), ct);
                if (node.state === 2) {
                    c.__lwGrayed = true;
                    var setInd = function () {
                        try {
                            if (c.inputEl) c.inputEl.dom.indeterminate = true;
                            else window.__lwIndErr = 'no inputEl';
                        } catch (e) { window.__lwIndErr = String(e); }
                    };
                    /* addTo 里 ct.add() 可能已经把组件渲染完（afterrender 已
                       触发），此时 on('afterrender') 永远不会再跑 —— 先判
                       rendered，已渲染就立即打 + 延迟补 */
                    if (c.rendered) {
                        setInd();
                        Ext.defer(setInd, 50);
                        Ext.defer(setInd, 300);
                    } else {
                        c.on('afterrender', function () {
                            setInd();
                            Ext.defer(setInd, 50);
                            Ext.defer(setInd, 300);
                        });
                    }
                }
                return c;

            case 'radio':
                cfg.boxLabel = accText(node.caption || '', node.acc);
                cfg.checked = !!node.checked;
                cfg.name = 'lwradio_' + (node.group || 'g');
                cfg.inputValue = String(node.id);
                return addTo(Ext.create('Ext.form.field.Radio', cfg), ct);

            case 'combo':
            case 'dbcombo':
                cfg.fieldStyle = fieldStyleOf(node);
                cfg.store = Ext.create('Ext.data.Store', {
                    fields: ['text'],
                    data: (node.items || []).map(function (t) { return { text: t }; })
                });
                cfg.queryMode = 'local';
                cfg.displayField = 'text';
                cfg.valueField = 'text';
                cfg.editable = node.editable !== false;
                cfg.value = node.text || (node.items && node.index >= 0 ? node.items[node.index] : '');
                c = addTo(Ext.create('Ext.form.field.ComboBox', cfg), ct);
                if ((node.ev || []).indexOf('OnDropDown') >= 0) {
                    c.on('expand', function () { fire(node, 'OnDropDown'); });
                }
                return c;

            case 'listbox':
                return addTo(buildList(node, cfg), ct);

            case 'dblistbox':
                /* 数据感知列表框：选中行 = 改字段，所以要把选中回传成"第几项" */
                c = buildList(node, cfg);
                addTo(c, ct);
                if ((node.ev || []).indexOf('OnChange') >= 0) {
                    c.on('select', function (sm, rec, idx) {
                        fire(node, 'OnChange', { val: String(idx) });
                    });
                }
                return c;

            case 'dbradiogroup': {
                /* 单选组：Values[i] 才是写进字段的值，Items[i] 只是显示文字 */
                var rcfg = Ext.apply({}, cfg);
                delete rcfg.items; delete rcfg.values; delete rcfg.value; delete rcfg.field;
                rcfg.title = accText(node.caption, node.acc);
                rcfg.layout = 'anchor';
                rcfg.defaults = { anchor: '100%' };
                c = addTo(Ext.create('Ext.form.FieldSet', rcfg), ct);
                (function () {
                    var items = node.items || [], values = node.values || [];
                    items.forEach(function (t, i) {
                        var v = String(values[i] == null ? i : values[i]);
                        var r = Ext.create('Ext.form.field.Radio', {
                            boxLabel: accText(t),
                            name: 'lwrg_' + node.id,
                            inputValue: v,
                            checked: v === String(node.value)
                        });
                        r.on('change', function () {
                            if (r.getValue()) fire(node, 'OnChange', { val: v });
                        });
                        c.add(r);
                    });
                })();
                return c;
            }

            case 'radiogroup': {
                /* 普通单选组：val 是"第几项"（与 dbradiogroup 的 Value 语义不同） */
                var rg = Ext.apply({}, cfg);
                delete rg.items; delete rg.values; delete rg.value; delete rg.field;
                rg.title = accText(node.caption, node.acc);
                rg.layout = 'anchor';
                rg.defaults = { anchor: '100%' };
                c = addTo(Ext.create('Ext.form.FieldSet', rg), ct);
                (node.items || []).forEach(function (t, i) {
                    var r = Ext.create('Ext.form.field.Radio', {
                        boxLabel: accText(t),
                        name: 'lwrg_' + node.id,
                        inputValue: String(i),
                        checked: i === (node.index || -1)
                    });
                    r.on('change', function () {
                        if (r.getValue()) fire(node, 'OnClick', { val: String(i) });
                    });
                    c.add(r);
                });
                return c;
            }

            case 'checkgroup': {
                var cg = Ext.apply({}, cfg);
                delete cg.items; delete cg.values; delete cg.value; delete cg.field;
                cg.title = accText(node.caption, node.acc);
                cg.layout = 'anchor';
                cg.defaults = { anchor: '100%' };
                c = addTo(Ext.create('Ext.form.FieldSet', cg), ct);
                var cks = node.checked || [];
                (node.items || []).forEach(function (t, i) {
                    var k = Ext.create('Ext.form.field.Checkbox', {
                        boxLabel: accText(t),
                        checked: !!cks[i]
                    });
                    k.on('change', function (cb, nv) {
                        fire(node, 'OnItemClick', { idx: i, val: nv ? '1' : '0' });
                    });
                    c.add(k);
                });
                return c;
            }

            case 'checklistbox': {
                var clb = Ext.apply({}, cfg);
                delete clb.items;
                clb.layout = 'fit';
                clb.bodyStyle = 'padding:4px;';
                var wrap = addTo(Ext.create('Ext.panel.Panel', clb), ct);
                var ckl = node.checked || [];
                var boxes = [];
                (node.items || []).forEach(function (t, i) {
                    var b = Ext.create('Ext.form.field.Checkbox', {
                        /* 同上：条目文字是列表内容不是 Caption，& 原样 */
                        boxLabel: esc(t),
                        checked: !!ckl[i],
                        margin: '2 6'
                    });
                    b.on('change', function (cb, nv) {
                        fire(node, 'OnClickCheck', {
                            val: String(i),
                            checked: boxes.map(function (x) { return !!x.checked; })
                        });
                        fire(node, 'OnClick', { val: String(i) });
                        if ((node.ev || []).indexOf('OnItemClick') >= 0)
                            fire(node, 'OnItemClick', { val: String(i), row: i });
                    });
                    wrap.add(b);
                    boxes.push(b);
                });
                wrap.__lwBoxes = boxes;
                return wrap;
            }

            case 'valeditor': {
                /* 键值对编辑器：两列网格，值列可编辑，编辑完成回发 OnValidate */
                var ve = Ext.apply({}, cfg);
                delete ve.items;
                ve.layout = 'fit';
                var vkeys = node.keys || [], vvals = node.values || [];
                var vdata = vkeys.map(function (k, i) {
                    return { lwRow: i, key: k, value: vvals[i] == null ? '' : String(vvals[i]) };
                });
                ve.store = Ext.create('Ext.data.Store', {
                    fields: ['lwRow', 'key', 'value'],
                    data: vdata
                });
                var titles = String(node.titles || '键,值').split(',');
                ve.columns = [
                    { text: esc(titles[0] || 'Key'), dataIndex: 'key', width: 110,
                      menuDisabled: true, sortable: false },
                    { text: esc(titles[1] || 'Value'), dataIndex: 'value', flex: 1,
                      menuDisabled: true, sortable: false,
                      editor: { xtype: 'textfield' } }
                ];
                ve.plugins = [Ext.create('Ext.grid.plugin.CellEditing', { clicksToEdit: 1 })];
                var vgrid = Ext.create('Ext.grid.Panel', ve);
                vgrid.__lwSig = JSON.stringify(vdata);
                vgrid.on('edit', function (ed, ctx) {
                    fire(node, 'OnValidate', {
                        row: ctx.rowIdx,
                        key: ctx.record.get('key'),
                        val: ctx.value == null ? '' : String(ctx.value)
                    });
                });
                vgrid.on('selectionchange', function (sm) {
                    var sels = sm.getSelection();
                    if (sels.length) {
                        var ri = sels[0].get('lwRow');
                        if (vgrid.__lwSel !== ri) {
                            vgrid.__lwSel = ri;
                            fire(node, 'OnClick', { val: String(ri), row: ri });
                        }
                    }
                });
                if ((node.selrow || -1) >= 0) {
                    vgrid.on('afterrender', function () {
                        try { vgrid.getSelectionModel().select(node.selrow); } catch (e) { }
                    });
                }
                return addTo(vgrid, ct);
            }

            case 'dblookuplist':
                /* 外键列表：显示 ListField，回传 KeyField */
                c = buildList(node, cfg);
                addTo(c, ct);
                if ((node.ev || []).indexOf('OnChange') >= 0) {
                    c.on('select', function (sm, rec, idx) {
                        var keys = node.keys || [];
                        fire(node, 'OnChange', { val: String(keys[idx] == null ? '' : keys[idx]) });
                    });
                }
                return c;

            case 'dblookup':
                /* 外键下拉：显示 ListField，回传 KeyField */
                cfg.fieldStyle = fieldStyleOf(node);
                cfg.store = Ext.create('Ext.data.Store', {
                    fields: ['text', 'key'],
                    data: (node.items || []).map(function (t, i) {
                        var k = (node.keys || [])[i];
                        return { text: t, key: k == null ? '' : String(k) };
                    })
                });
                cfg.queryMode = 'local';
                cfg.displayField = 'text';
                cfg.valueField = 'key';
                cfg.editable = false;
                cfg.value = node.key != null ? String(node.key) : '';
                return addTo(Ext.create('Ext.form.field.ComboBox', cfg), ct);

            case 'dbgrid':
                return addTo(buildDBGrid(node, cfg), ct);

            case 'grid':
            case 'drawgrid':
            case 'listview':
                return addTo(buildGrid(node, cfg), ct);

            case 'tree':
                return addTo(buildTree(node, cfg), ct);

            case 'progress':
                cfg.value = (node.max ? (node.pos || 0) / node.max : 0);
                cfg.text = (node.pos || 0) + ' / ' + (node.max || 100);
                return addTo(Ext.create('Ext.ProgressBar', cfg), ct);

            case 'trackbar':
                try {
                    cfg.value = node.pos || 0;
                    cfg.minValue = node.min || 0;
                    cfg.maxValue = node.max || 100;
                    /* 竖直滑条（Orientation=trVertical）：不下发/不消费的话
                       40x150 的竖条会被渲染成一条横滑条挤在小格里 */
                    if (node.orientation === 1) cfg.vertical = true;
                    return addTo(Ext.create('Ext.slider.Single', cfg), ct);
                } catch (e) {
                    cfg.autoEl = { tag: 'div', html: esc('slider ' + (node.pos || 0)) };
                    return addTo(Ext.create('Ext.Component', cfg), ct);
                }

            case 'image':
            case 'dbimage':
                cfg.src = node.src || Ext.BLANK_IMAGE_URL;
                return addTo(Ext.create('Ext.Img', cfg), ct);

            case 'captcha': {
                /* 图形验证码（TLWCaptcha）：服务端 /lw/api/captcha 现画的 PNG。
                   点一下换一张 —— 只改 URL 的 &r=<时间戳>，服务端见到 r
                   就重新生成答案，不需要一次事件往返 */
                cfg.src = node.src || Ext.BLANK_IMAGE_URL;
                c = addTo(Ext.create('Ext.Img', cfg), ct);
                try {
                    c.getEl().setStyle('cursor', 'pointer');
                    c.getEl().on('click', function () {
                        var s = String((c.getSrc && c.getSrc()) || c.src || '');
                        var i = s.indexOf('&r=');
                        if (i >= 0) s = s.slice(0, i);
                        c.setSrc(s + '&r=' + Date.now());
                    });
                } catch (e) { }
                return c;
            }

            case 'htmlframe':
                /* TLWHTMLFrame（uniHTMLFrame 对应物）：面板里渲染一段任意 HTML。
                   内容是业务代码给的，视作可信内容原样交给 ext 的 html 配置 */
                cfg.layout = 'fit';
                cfg.border = true;
                cfg.html = node.html || '';
                cfg.autoScroll = true;
                c = addTo(Ext.create('Ext.panel.Panel', cfg), ct);
                c.__lwHtmlSig = node.html || '';
                execHtmlScripts(c.getEl() && (c.getEl().dom || c.getEl()));
                return c;

            case 'pdfframe':
                /* TLWPDFFrame（uniPDFFrame 对应物）：iframe + 浏览器自带
                   PDF 查看器，不引第三方库。src 由服务端签发令牌下发 */
                return addTo(buildPDFFrame(node, cfg), ct);

            case 'panel':
            case 'scrollbox':
            case 'frame':
                cfg.layout = 'absolute';
                /* bevel(bvRaised/bvLowered) 也给边框，caption 非缺省时居中显示，
                   scrollbox 恒可滚（LCL ScrollBox 语义，见 lw-alpine.js 同分支） */
                cfg.border = (node.border === 'single' || !!node.bevel);
                cfg.header = false;
                cfg.bodyStyle = node.bg ? 'background:' + node.bg : '';
                if (node.autoscroll || node.kind === 'scrollbox') cfg.autoScroll = true;
                if (node.caption && node.caption !== node.name)
                    cfg.html = '<div class="lw-panel-cap">' +
                        accText(node.caption, node.acc) + '</div>';
                c = Ext.create('Ext.panel.Panel', cfg);
                addTo(c, ct);
                syncChildren(c, node);
                return c;

            case 'groupbox':
                cfg.title = accText(node.caption, node.acc);
                cfg.layout = 'absolute';
                cfg.bodyPadding = 0;
                cfg.collapsible = false;
                c = Ext.create('Ext.form.FieldSet', cfg);
                addTo(c, ct);
                syncChildren(c, node);
                return c;

            case 'tabs':
                return addTo(buildTabs(node, cfg), ct);

            case 'tabctl':
                /* TTabControl：页签是字符串列表，全部子控件共用一块客户区
                   （与 TPageControl 的"每页一套"不同）—— 单卡片 tabpanel */
                return addTo(buildTabCtl(node, cfg), ct);

            case 'tabsheet':
                return addTo(buildTabSheet(node, cfg), ct);

            case 'toolbar':
                cfg.layout = { type: 'hbox', align: 'middle' };
                cfg.border = false;
                c = Ext.create('Ext.toolbar.Toolbar', cfg);
                addTo(c, ct);
                syncChildren(c, node);
                return c;

            case 'dbnav':
                return addTo(buildDBNav(node, cfg), ct);

            case 'statusbar':
                cfg.autoEl = { tag: 'div', html: esc((node.panels || []).join('   |   ')) };
                return addTo(Ext.create('Ext.Component', cfg), ct);

            /* 装饰/布局类控件：没有交互，只要把"线/块"画对位置就行 */
            case 'bevel':
                /* 宽高写进内联样式：bevel 没有内容，自然尺寸 0。依赖
                   cfg.width 在渲染期落地有时机竞态（懒加载页签里容器
                   未渲染时创建，尺寸配置可能不落地 → 只剩 2px 边框），
                   内联样式与创建/渲染顺序完全无关。 */
                cfg.autoEl = {
                    tag: 'div',
                    cls: 'lw-bevel',
                    style: 'width:' + (node.w || 10) + 'px;height:' + (node.h || 10) + 'px;'
                };
                return addTo(Ext.create('Ext.Component', cfg), ct);

            case 'shape':
                /* shapestyle: 0 矩形 1 正方形 2 圆角矩形 3 圆角正方形 4 椭圆 5 圆 */
                var srad = { 2: '10px', 3: '10px', 4: '50%', 5: '50%' }[node.shapestyle];
                cfg.autoEl = {
                    tag: 'div',
                    style: 'width:' + (node.w || 10) + 'px;height:' + (node.h || 10) + 'px;' +
                        'background:' + (node.bg || '#ffffff') +
                        ';border:1px solid rgba(0,0,0,.35);' +
                        (srad ? 'border-radius:' + srad + ';' : '')
                };
                return addTo(Ext.create('Ext.Component', cfg), ct);

            case 'splitter':
                cfg.autoEl = { tag: 'div', cls: 'lw-splitter' };
                return addTo(Ext.create('Ext.Component', cfg), ct);

            case 'updown':
                /* TUpDown 是"配着别的编辑框用"的小控件，单独渲染成一个
                   上下箭头的数字框，位置和尺寸与设计期一致 */
                cfg.value = (node.value != null ? node.value : 0);
                if (node.min != null) cfg.minValue = node.min;
                if (node.max != null) cfg.maxValue = node.max;
                cfg.hideTrigger = false;
                cfg.width = node.w || 18;
                return addTo(Ext.create('Ext.form.field.Number', cfg), ct);

            case 'hardware':
                /* TLWHardware：文案/按钮由 lw-hw.js 生成，这里只给一个容器 */
                cfg.autoEl = {
                    tag: 'div',
                    html: (window.LWHW && window.LWHW.markup)
                        ? window.LWHW.markup(node)
                        : '<div style="display:none"></div>'
                };
                return addTo(Ext.create('Ext.Component', cfg), ct);

            default:
                cfg.autoEl = {
                    tag: 'div',
                    html: '<div class="lw-unknown" title="' + esc(node.cls || '') + '">' +
                        esc(node.cls || node.kind) + '</div>'
                };
                return addTo(Ext.create('Ext.Component', cfg), ct);
        }
    }

    function buildList(node, cfg) {
        cfg.hideHeaders = true;
        /* 坑 85：LCL TListBox/TCheckListBox 默认 bsSingle 有边框；
           服务端下发 border（BorderStyleToStr），缺省按有边框处理 */
        cfg.border = (node.border !== 'none');
        /* 单选且点了已选行不取消（LCL TListBox.ItemIndex 语义） */
        cfg.selModel = { mode: 'SINGLE', toggleOnClick: false };
        cfg.columns = [{ dataIndex: 'text', flex: 1 }];
        cfg.store = Ext.create('Ext.data.Store', {
            fields: ['text'],
            data: (node.items || []).map(function (t) { return { text: t }; })
        });
        var g = Ext.create('Ext.grid.Panel', cfg);
        if (node.index >= 0) {
            g.on('afterrender', function () {
                try { g.getSelectionModel().select(node.index); } catch (e) { }
            });
        }
        return g;
    }

    function buildGrid(node, cfg) {
        var cols = node.cols || [];
        var widths = node.colwidths || [];
        var columns = [], i;
        for (i = 0; i < cols.length; i++) {
            var w = widths[i] && widths[i] > 0 ? widths[i] : null;
            columns.push({
                text: esc(cols[i]),
                dataIndex: 'c' + i,
                flex: w ? undefined : 1,
                width: w || undefined,
                editor: (node.readonly ? undefined : 'textfield')
            });
        }
        var data = (node.rows || []).map(function (row, ri) {
            var o = { lwRow: ri };
            for (var j = 0; j < row.length; j++) o['c' + j] = row[j];
            return o;
        });
        cfg.columns = columns;
        cfg.columnLines = true;
        cfg.border = true;
        cfg.store = Ext.create('Ext.data.Store', {
            fields: [{ name: 'lwRow', type: 'int' }].concat(cols.map(function (_, idx) { return 'c' + idx; })),
            data: data
        });
        if (!node.readonly) {
            cfg.plugins = [Ext.create('Ext.grid.plugin.CellEditing', { clicksToEdit: 1 })];
        }
        var grid = Ext.create('Ext.grid.Panel', cfg);
        grid.on('edit', function (editor, ctx) {
            var rec = ctx.record, field = ctx.column.dataIndex;
            var col = parseInt(field.substring(1), 10);
            var val = rec.get(field);
            fire(node, 'OnEditingDone', { val: val == null ? '' : String(val), row: rec.get('lwRow'), col: col });
        });
        return grid;
    }

    /* ---------------- 图表（TLWChart，ext charts 包） ---------------- */

    function chartSig(n) {
        return JSON.stringify([n.charttype, n.title, n.categories, n.series]);
    }

    function chartStoreOf(n) {
        var cats = n.categories || [], series = n.series || [];
        var fields = ['cat'].concat(series.map(function (_, i) { return 's' + i; }));
        var data = cats.map(function (c, i) {
            var o = { cat: c };
            series.forEach(function (s, j) {
                o['s' + j] = parseFloat((s.values || [])[i]) || 0;
            });
            return o;
        });
        return Ext.create('Ext.data.JsonStore', { fields: fields, data: data });
    }

    function makeCartesianChart(n) {
        var series = n.series || [];
        var sers = series.map(function (s, i) {
            return {
                type: n.charttype === 'bar' ? 'bar' : 'line',
                xField: 'cat',
                yField: 's' + i,
                title: s.name || ('S' + (i + 1)),
                smooth: n.charttype === 'bar' ? 0 : 3
            };
        });
        return Ext.create('Ext.chart.CartesianChart', {
            store: chartStoreOf(n),
            axes: [
                { type: 'numeric', position: 'left',
                  fields: series.map(function (_, i) { return 's' + i; }),
                  grid: true, minimum: 0 },
                { type: 'category', position: 'bottom', fields: 'cat' }
            ],
            series: sers,
            legend: series.length > 1 ? { dock: 'bottom' } : null
        });
    }

    function makePieChart(n) {
        /* 饼图取第一个系列的数值，Categories 是扇区标签 */
        var s = (n.series && n.series[0]) || { values: [] };
        var cats = n.categories || [];
        var data = cats.map(function (c, i) {
            return { cat: c, v: parseFloat((s.values || [])[i]) || 0 };
        });
        return Ext.create('Ext.chart.PolarChart', {
            store: Ext.create('Ext.data.JsonStore', { fields: ['cat', 'v'], data: data }),
            series: [{
                type: 'pie',
                angleField: 'v',
                label: { field: 'cat', calloutLine: true },
                highlight: true
            }],
            legend: { dock: 'right' }
        });
    }

    function buildChart(node, cfg) {
        cfg.layout = 'fit';
        cfg.border = true;
        var p = Ext.create('Ext.panel.Panel', cfg);
        p.__lwChartSig = chartSig(node);
        if (typeof Ext.chart === 'undefined') {
            /* 当前 ext 目录里没有 charts 包（服务端按文件是否存在决定注入） */
            p.update('<div class="lw-unknown">' + lwT('chart：当前 Ext 目录未提供 charts 包') + '</div>');
            return p;
        }
        try {
            p.add(node.charttype === 'pie' ? makePieChart(node) : makeCartesianChart(node));
        } catch (e) {
            log('chart build failed', e);
            p.update('<div class="lw-unknown">' + lwT('chart 构建失败') + '</div>');
        }
        return p;
    }

    /* DBNavigator（TDBNavigator / TLWDBNavigator）：
       服务端只下发按钮清单与各自的 Enabled，图标浏览器端自己画
       （nogui 服务端没有位图资源可用）。点击 -> OnClick + val=按钮名，
       服务端转成 BtnClick()，删除按钮会触发服务端的确认对话框。 */
    var LW_NAV_GLYPH = {
        first: '|◀', prior: '◀', next: '▶', last: '▶|',
        insert: '＋', delete: '✖', edit: '✎', post: '✓',
        cancel: '↶', refresh: '↻'
    };
    var LW_NAV_TIP = {
        first: lwT('第一条'), prior: lwT('上一条'), next: lwT('下一条'), last: lwT('最后一条'),
        insert: lwT('插入'), delete: lwT('删除'), edit: lwT('编辑'), post: lwT('保存'),
        cancel: lwT('取消'), refresh: lwT('刷新')
    };

    function buildDBNav(node, cfg) {
        cfg.layout = { type: 'hbox', align: 'middle', padding: '0 2' };
        cfg.border = false;
        var bar = Ext.create('Ext.toolbar.Toolbar', cfg);
        (node.buttons || []).forEach(function (b) {
            var btn = Ext.create('Ext.button.Button', {
                text: LW_NAV_GLYPH[b.id] || b.id,
                scale: 'small',
                tooltip: LW_NAV_TIP[b.id] || b.id,
                disabled: b.en === false
            });
            btn.__lwBtnId = b.id;
            btn.on('click', function () { fire(node, 'OnClick', { val: b.id }); });
            bar.add(btn);
        });
        return bar;
    }

    /* DBGrid：数据在服务端的数据集里，浏览器只负责显示，
       并把"点了哪一行 / 点了哪一列表头"回传。
       行点击 -> OnCellClick（服务端先定位数据集游标，再调事件）
       表头点击 -> OnTitleClick（业务代码里做排序） */
    /* 分页/汇总工具条文案（TLWDBGrid 的 PageSize / Summary* 驱动） */
    function pagerText(n) {
        var total = (n.total != null ? n.total : (n.count || 0));
        if ((n.pages || 0) > 1)
            return lwT('第 ') + (n.page || 1) + ' / ' + n.pages + lwT(' 页 · 共 ') + total + lwT(' 条');
        return lwT('共 ') + total + lwT(' 条');
    }

    function summaryText(sm) {
        var names = { sum: lwT('合计'), avg: lwT('平均'), count: lwT('计数') };
        return (names[sm.type] || '') + ' ' + (sm.field || '') + ' = ' +
            (sm.value == null ? '' : sm.value);
    }

    function buildDBGrid(node, cfg) {
        cfg.columns = dbColumns(node);
        cfg.columnLines = true;
        cfg.border = true;
        /* 两级表头：Ext 的分组表头原生居中，叶子表头却跟随列对齐（左），
           两行不统一。挂 lw-hg-grid 让 CSS 把两级表头文字都居中
           （只动表头，数据单元格仍按各自 align） */
        if ((node.hg || []).length)
            cfg.cls = (cfg.cls ? cfg.cls + ' ' : '') + 'lw-hg-grid';
        cfg.selType = 'rowmodel';
        cfg.multiSelect = false;
        cfg.viewConfig = { stripeRows: true, markDirty: !node.readonly };
        if (node.tree) {
            /* 树形网格：Ext 端用 tree.Panel + TreeStore。首列必须是顶层的
               treecolumn（画展开箭头/缩进），其余列仍按多级表头分组。 */
            cfg.columns = dbColumnsTree(node);
            cfg.store = buildGridTreeStore(node);
            cfg.viewConfig = { stripeRows: true, markDirty: !node.readonly, useArrows: true };
            /* Ext 的树默认显示根节点（Root）、用文件夹图标 + 虚线连接；
               与服务端"根就是第一层数据"的模型对齐：隐藏根、用三角箭头、
               关闭展开动画（动画会让补丁刷新时节点位置跳动） */
            cfg.rootVisible = false;
            cfg.animate = false;
            cfg.singleExpand = false;
            if (!node.readonly) {
                cfg.plugins = [Ext.create('Ext.grid.plugin.CellEditing', { clicksToEdit: 1 })];
                cfg.columns = dbEditColumnsTree(node);
            }
        } else {
            cfg.store = buildGridStore(node);
        }
        if (!node.readonly && !node.tree) {
            /* 服务端开了 dgEditing：挂 CellEditing，可编辑列（cedit=1）
               挂文本编辑器，编辑完成后回发 OnSetFieldValue 让服务端
               写进数据集。列编辑器统一 textfield，类型校验交给字段本身。
               编辑器在 dbEditColumns 里挂 —— 补丁路径 reconfigure 必须带同样的
               树形分支已在上面用 dbEditColumnsTree 配好，不能再覆盖。 */
            cfg.plugins = [Ext.create('Ext.grid.plugin.CellEditing', { clicksToEdit: 1 })];
            cfg.columns = dbEditColumns(node);
        }
        /* 顶部过滤条（TLWDBGrid.ShowFilter）：回车提交 OnFilter，
           服务端做显示层过滤并回到第 1 页 */
        if (node.showfilter) {
            cfg.tbar = {
                border: false,
                items: [lwT('过滤:'), {
                    xtype: 'textfield',
                    flex: 1,
                    emptyText: lwT('输入关键字后回车…'),
                    value: node.filtertext || '',
                    listeners: {
                        specialkey: function (f, e) {
                            if (e.getKey() === e.ENTER) {
                                e.stopEvent();
                                fire(node, 'OnFilter', { val: f.getValue() });
                            }
                        }
                    }
                }]
            };
        }
        /* 底部分页条 + 汇总（TLWDBGrid.PageSize / SummaryType）：
           翻页回发 OnPageChange（页号），服务端下发对应页的行 */
        if ((node.pages || 0) > 1 || node.summary) {
            var bar = [];
            if ((node.pages || 0) > 1) {
                /* 闭包里的 node 是构建时的快照，翻页后 page 已过期 ——
                   每次点击都从 S.nodes 取最新节点，否则"下一页"永远算成 2 */
                function liveNode() { return S.nodes[node.id] || node; }
                function pageTo(p) {
                    var cur = liveNode();
                    p = Math.min(Math.max(1, p), cur.pages || 1);
                    if (p === (cur.page || 1)) return;
                    fire(cur, 'OnPageChange', { val: String(p) });
                }
                bar.push(
                    { text: '⏮', scale: 'small', tooltip: lwT('首页'), handler: function () { pageTo(1); } },
                    { text: '◀', scale: 'small', tooltip: lwT('上一页'), handler: function () { pageTo((liveNode().page || 1) - 1); } },
                    { xtype: 'tbtext', itemId: 'lwpg', text: pagerText(node) },
                    { text: '▶', scale: 'small', tooltip: lwT('下一页'), handler: function () { pageTo((liveNode().page || 1) + 1); } },
                    { text: '⏭', scale: 'small', tooltip: lwT('末页'), handler: function () { pageTo(liveNode().pages || 1); } }
                );
            }
            if (node.summary) {
                bar.push('-', { xtype: 'tbtext', itemId: 'lwsum', text: summaryText(node.summary) });
            }
            cfg.bbar = { border: false, items: bar };
        }
        var grid = Ext.create(node.tree ? 'Ext.tree.Panel' : 'Ext.grid.Panel', cfg);
        if (node.tree) grid.__lwTree = true;
        grid.__lwSig = dbSig(node);
        grid.__lwColSig = dbColSig(node);

        grid.on('itemclick', function (v, rec, item, idx, e) {
            var col = 0;
            try {
                var td = e && e.target ? e.target : null;
                while (td && td.tagName !== 'TD') td = td.parentNode;
                if (td) col = td.cellIndex;
            } catch (x) { }
            /* 布尔列（cedit=4）：点一格就切换并回发，和桌面端 TDBGrid
               里的勾选框同一手感，不进编辑态（列上没挂编辑器） */
            if (!node.readonly && ((node.cedit || [])[col] === 4)) {
                var nv = !rec.get('c' + col);
                rec.set('c' + col, nv);
                try { grid.getView().refreshNode(idx); } catch (x) { }
                fire(node, 'OnSetFieldValue', { val: nv ? '1' : '0', row: rec.get('lwRow'), col: col });
                return;
            }
            fire(node, 'OnCellClick', { row: rec.get('lwRow'), col: col });
        });
        grid.on('headerclick', function (ct, column) {
            /* 两级表头的上层（分组列）没有 dataIndex：一块跨列标题没有
               唯一的列可排序，硬发事件只会让业务代码收到一个假的 col=0 */
            if (!column || column.dataIndex == null) return;
            var col = 0;
            try { col = parseInt(String(column.dataIndex).substring(1), 10) || 0; } catch (x) { }
            fire(node, 'OnTitleClick', { col: col });
        });
        if (!node.readonly) {
            grid.on('edit', function (editor, ctx) {
                var rec = ctx.record;
                var col = parseInt(String(ctx.column.dataIndex).substring(1), 10) || 0;
                var v = ctx.value == null ? '' : ctx.value;
                /* 日期编辑器的 ctx.value 是 Date 对象：格式化成 ISO 串再回发，
                   服务端 LWISOToDateTime 只认 'yyyy-mm-dd' */
                if (v instanceof Date) v = Ext.Date.format(v, 'Y-m-d');
                v = String(v);
                fire(node, 'OnSetFieldValue', { val: v, row: rec.get('lwRow'), col: col });
            });
        }
        grid.on('afterrender', function () { selectDBRow(grid, node); });
        return grid;
    }

    /* 平铺列（不含分组）：可见列一个一个对应 dataIndex c<i> */
    function dbFlatCols(n) {
        var cols = n.cols || [], widths = n.colwidths || [], out = [];
        for (var i = 0; i < cols.length; i++) {
            var w = widths[i] > 0 ? widths[i] : null;
            out.push({
                text: esc(cols[i]),
                dataIndex: 'c' + i,
                flex: w ? undefined : 1,
                width: w || undefined,
                menuDisabled: true,
                sortable: false
            });
        }
        return out;
    }

    /* 两级表头（TLWDBGrid.HeaderGroups 下发的 hg = [{t,a,n}]）：
       Ext 原生支持列嵌套 —— 一个带 columns 的"分组列"就是跨列表头。
       hg 的 a/n 用的是"可见列下标"，和 dataIndex 的 c<i> 同一套编号，
       所以分组只改表头的画法，数据字段一个都不用动。 */
    function dbGroupCols(flat, n) {
        var hg = n.hg || [], i, j;
        if (!hg.length) return flat;
        var owner = [], nc = flat.length;
        for (i = 0; i < nc; i++) owner[i] = -1;
        for (i = 0; i < hg.length; i++) {
            var a = hg[i].a | 0, cnt = hg[i].n | 0, ok = cnt > 0 && a >= 0 && a + cnt <= nc;
            /* 与前面的分组重叠：丢弃后写的那个，别把同一列塞进两个分组 */
            for (j = a; ok && j < a + cnt; j++) if (owner[j] !== -1) ok = false;
            if (ok) for (j = a; j < a + cnt; j++) owner[j] = i;
        }
        var out = [];
        i = 0;
        while (i < nc) {
            if (owner[i] >= 0) {
                var g = hg[owner[i]], ga = g.a | 0, gn = g.n | 0;
                out.push({
                    text: esc(g.t),
                    menuDisabled: true,
                    sortable: false,
                    columns: flat.slice(ga, ga + gn)
                });
                i = ga + gn;
            } else {
                out.push(flat[i]);
                i++;
            }
        }
        return out;
    }

    /* 多级表头（TLWDBGrid.MultiTitle 下发的 htree = [{t,a,n,c}]）：
       Ext 的 columns 本身支持嵌套，按树递归还原即可。叶节点 t.a 是
       "可见列下标"，与 flat 数组同一套编号。
       offset 用于树形网格：首列被单独提出来当 treecolumn，剩下列在
       新数组里的下标整体左移一位，分组结构也要跟着重排。 */
    function mtColsOffset(flat, tree, offset) {
        var out = [], i, t, kids;
        for (i = 0; i < tree.length; i++) {
            t = tree[i];
            if (t.c && t.c.length) {
                kids = mtColsOffset(flat, t.c, offset);
                if (kids.length) {
                    out.push({
                        text: esc(t.t),
                        menuDisabled: true,
                        sortable: false,
                        columns: kids
                    });
                }
            } else if (typeof t.a === 'number') {
                var k = t.a - offset;
                if (flat[k]) out.push(flat[k]);
            }
        }
        return out;
    }

    function mtCols(flat, tree) {
        return mtColsOffset(flat, tree, 0);
    }

    function dbColumns(n) {
        var flat = dbFlatCols(n);
        if (n.htree && n.htree.length) return mtCols(flat, n.htree);
        return dbGroupCols(flat, n);
    }

    /* 行数据 -> store 记录。布尔列（cedit=4）必须转成真正的 boolean：
       服务端发的是 '1'/'0' 字符串，而 '0' 在 JS 里是真值，直接喂给
       勾选框渲染器会把全表都画成选中 */
    function gridRowObj(n, row, ri) {
        var eds = n.cedit || [];
        var o = { lwRow: ri };
        for (var j = 0; j < row.length; j++) {
            var v = row[j];
            if (eds[j] === 4) v = (v === true || String(v) === '1');
            o['c' + j] = v;
        }
        return o;
    }

    /* 行数据 + 列定义的指纹；服务端在编辑态下不发 rows，指纹保持不变 */
    function dbSig(n) {
        return JSON.stringify(n.rows || null) + '#' + JSON.stringify(n.cols || null) +
            '#' + JSON.stringify(n.hg || null) +
            '#' + JSON.stringify(n.htree || null) +
            '#' + JSON.stringify(n.hrows || null) +
            '#' + JSON.stringify(n.lv || null) +
            '#' + JSON.stringify(n.hc || null) +
            '#' + JSON.stringify(n.pid || null);
    }

    /* 列定义指纹（补丁路径判断"列没变"用；dbSig 里 rows 文本可能含 '#'，
       不能用 split 取列部分） */
    function dbColSig(n) {
        return JSON.stringify(n.cols || null) + '|' + JSON.stringify(n.hg || null) +
            '|' + JSON.stringify(n.htree || null);
    }

    /* 坑79：行数据直接灌进现有 store。reconfigure 会复用列实例但销毁
       编辑器字段，Ext 配置系统的 reap 随后把 column.editor 清成 null
       —— CellEditing 从此起不来，表现为"网格只能编辑一个单元格"。 */
    function fillGridRows(store, n) {
        store.loadData((n.rows || []).map(function (row, ri) {
            return gridRowObj(n, row, ri);
        }));
    }

    /* 可编辑网格的列：dbColumns + 按列挂编辑器（cedit：0=只读 1=文本
       2=PickList 下拉 3=日期选择，plist 按同下标带选项）。
       坑79：必须首建和补丁共用 —— 编辑回发后的树补丁走 reconfigure 重建
       列，若这里不带 editor，第一次编辑完成后 CellEditing 就再也起不来
       （只能改一个单元格）。 */
    function dbEditColsFlat(n) {
        var cols = dbFlatCols(n);
        if (!n.readonly) {
            var eds = n.cedit || [];
            var pls = n.plist || [];
            for (var i = 0; i < cols.length; i++) {
                if (eds[i] === 0) continue;
                if (eds[i] === 2) {
                    cols[i].editor = Ext.create('Ext.form.field.ComboBox', {
                        editable: false,
                        queryMode: 'local',
                        store: pls[i] || []
                    });
                } else if (eds[i] === 3) {
                    cols[i].editor = { xtype: 'datefield', format: 'Y-m-d',
                                       altFormats: 'Y-m-d|Ymd|YmdHis' };
                } else if (eds[i] === 4) {
                    /* 布尔列：画一个勾选框，点击由 buildDBGrid 的 itemclick
                       切换（不挂编辑器 —— 勾选框不需要进编辑态） */
                    cols[i].align = 'center';
                    cols[i].renderer = function (v) {
                        return '<span class="lw-xchk' + (v ? ' lw-xchk-on' : '') + '"></span>';
                    };
                } else {
                    cols[i].editor = { xtype: 'textfield' };
                }
            }
        }
        return cols;
    }

    function dbEditColumns(n) {
        var cols = dbEditColsFlat(n);
        /* 多级表头编辑列同样要还原层级（mtCols），否则 dgEditing 一开
           表头就退回平铺 —— 树形网格 / MultiTitle 都受影响 */
        if (n.htree && n.htree.length) return mtCols(cols, n.htree);
        return dbGroupCols(cols, n);
    }

    /* 树形网格的列：首列必须是顶层的 treecolumn。
       Ext 的 TreePanel 会把树列强制放在最前；若它原本在分组里（如
       '组织架构|名称'），分组会被拆开，只剩其余列。所以这里主动把
       首列提出来，其余列按 htree 分组时下标整体左移一位 —— 结果与
       Ext 自己的行为一致，但表头结构可预期。
       （Alpine 端不做这个处理：它的表头来自服务端 hrows，树列在组里
       也能正常显示缩进。） */
    function dbColumnsTree(n) {
        var flat = dbFlatCols(n);
        flat[0].xtype = 'treecolumn';
        if (!flat[0].width) flat[0].flex = 1;
        if (n.htree && n.htree.length)
            return [flat[0]].concat(mtColsOffset(flat.slice(1), n.htree, 1));
        return flat;
    }

    function dbEditColumnsTree(n) {
        var cols = dbEditColsFlat(n);
        cols[0].xtype = 'treecolumn';
        if (!cols[0].width) cols[0].flex = 1;
        if (n.htree && n.htree.length)
            return [cols[0]].concat(mtColsOffset(cols.slice(1), n.htree, 1));
        return cols;
    }

    function selectDBRow(grid, node) {
        try {
            var sm = grid.getSelectionModel();
            var store = grid.getStore();
            var idx = (node.recno || 0) - 1;
            if (grid.__lwTree) {
                /* 树形：recno 是"匹配行序号"，store 的扁平下标受展开状态
                   影响，只能按 lwRow 找节点 */
                var found = null;
                store.getRootNode().cascadeBy(function (nd) {
                    if (!found && nd.get('lwRow') === idx) found = nd;
                });
                if (found) {
                    try { grid.ensureVisible(found); } catch (x1) { }
                    sm.select(found);
                } else {
                    sm.deselectAll(true);
                }
                return;
            }
            if (idx >= 0 && idx < store.getCount()) {
                sm.select(idx, false, true);
                try { grid.getView().scrollRowIntoView(idx); } catch (x) { }
            } else {
                sm.deselectAll(true);
            }
        } catch (e) { }
    }

    function buildTree(node, cfg) {
        function conv(list, counter) {
            return (list || []).map(function (n) {
                var me = counter.n++;
                return {
                    /* 服务端给了 id（VirtualTreeView 路径）就用它；
                       TTreeView 没有 id，用深度优先序号兼容旧协议 */
                    id: (n.id != null ? String(n.id) : String(me)),
                    text: esc(n.text),
                    expanded: !!n.expanded,
                    leaf: !(n.children && n.children.length),
                    children: conv(n.children, counter)
                };
            });
        }
        cfg.rootVisible = false;
        /* 坑 86：LCL TTreeView 默认 bsSingle 有边框，别写死 false；
           服务端下发 border，缺省按有边框处理 */
        cfg.border = (node.border !== 'none');
        cfg.store = Ext.create('Ext.data.TreeStore', {
            root: { expanded: true, children: conv(node.nodes, { n: 0 }) }
        });
        cfg.columns = [{ xtype: 'treecolumn', text: '', dataIndex: 'text', flex: 1 }];
        return Ext.create('Ext.tree.Panel', cfg);
    }

    /* TLWPDFFrame：一个填满面板的 iframe。url 为空时显示占位提示；
       服务端换文件后 url 变化，patchNode 里直接换 src 触发浏览器重新加载 */
    function buildPDFFrame(node, cfg) {
        var has = !!node.url;
        cfg.layout = 'fit';
        cfg.border = true;
        if (has) {
            cfg.items = [Ext.create('Ext.Component', {
                autoEl: { tag: 'iframe', src: node.url, frameborder: 0,
                          style: 'width:100%;height:100%;border:0;' }
            })];
        } else {
            cfg.html = '<div class="lw-unknown">' + lwT('PDF：尚未指定文件') + '</div>';
        }
        var p = Ext.create('Ext.panel.Panel', cfg);
        p.__lwUrlSig = node.url || '';
        return p;
    }

    /* Ext.tab.Panel 的两个连体坑（Ext 7.0.0，ext-all.js initComponent）：
          a.layout = Ext.apply({type:'card', ..., activeItem: c}, a.layout)
       这里 c 是 activeTab 这个"索引数字"。构造时 items 还是空的，拿不到组件，
       于是 card 布局的 activeItem 就永久留着那个数字（实测 tabpanel 的
       layout.activeItem === 10）。之后任何一次 setActiveTab 都在
          if (b && b.fireEvent('beforedeactivate', b, a))
       上抛 TypeError（数字没有 fireEvent）；而 setActiveTab 内部是
          Ext.suspendLayouts(); ...; Ext.resumeLayouts(true)
       异常一跳就少了一次 resume，全局 Ext.Component.layoutSuspendCount 卡在 1
       —— 此后所有 updateLayout 只排队不 flush，整页只剩窗口标题（gallery
       Ext 端白屏就是这么来的，与渲染/构建无关）。
       两处一起躲：① 显式把 layout.activeItem 清成 undefined，让它走 undefined
       分支；② 前后快照 layoutSuspendCount，无论怎么跳出都把计数还回去。 */
    function lwSetActiveTab(tabs, want) {
        var C = (Ext.Component || null);
        var mark = C && typeof C.layoutSuspendCount === 'number' ? C.layoutSuspendCount : 0;
        try {
            if (tabs.layout) tabs.layout.activeItem = undefined;
            var card = tabs.items ? tabs.items.getAt(want) : null;
            if (card) tabs.setActiveTab(card);
        } finally {
            try {
                for (var i = 0; C && C.layoutSuspendCount > mark && i < 64; i++) {
                    Ext.resumeLayouts(true);
                }
            } catch (e2) { }
        }
    }

    function buildTabs(node, cfg) {
        cfg.layout = 'card';
        cfg.activeTab = node.active || 0;
        cfg.border = false;
        /* TPageControl.TabPosition = tpBottom：页签条放底部 */
        if (node.tabpos === 1) cfg.tabBar = { dock: 'bottom' };
        cfg.items = [];
        var tabs = Ext.create('Ext.tab.Panel', cfg);
        syncChildren(tabs, node);
        /* activeTab 必须在子项挂好之后再显式激活一次：
           Ext.tab.Panel.initComponent 里是 `activeTab = getComponent(activeTab)`，
           构造时 items 还是空的 -> 解析成 undefined，整条标签栏没有任何一页是
           active 态（gallery 默认页"标准控件"不选中，正是这个问题）。
           此时 tabchange 还没绑，不会误回传服务端。 */
        try {
            var want = typeof node.active === 'number' ? node.active : 0;
            if (want >= 0 && want < tabs.items.getCount()) lwSetActiveTab(tabs, want);
        } catch (e) { }
        /* TPageControl.OnChange：服务端业务经常挂在页签切换上
           （gallery 的 pcMainChange 就靠它回显），之前一直没绑。
           索引按控件 id 建表查——直接 indexOf(children) 在补丁轮次后
           会失配（children 每次都是新对象），结果永远回 0。
           无条件回发：服务端 LWApplyValue 先把 ActivePage 切过去，没挂
           handler 时 RTTI 调用是空操作；不回发则服务端停在第 0 页，
           下次整树重下/重连会把页签弹回第一页（同 alpine 层）。 */
        var tabIndex = {};
        (node.children || []).forEach(function (ch, i) { tabIndex[ch.id] = i; });
        tabs.on('tabchange', function (tp, newCard) {
            /* 服务端改 ActivePage 引发的同步不回调，否则两边乒乓 */
            if (tabs.__lwSilentTab) return;
            if (!newCard || !newCard.__lwNode) return;
            var idx = tabIndex[newCard.__lwNode.id];
            fire(node, 'OnChange', { val: String(idx == null ? 0 : idx) });
        });
        /* Crisp 主题下，标签条如果在宿主还没完成布局时测量会得到 0 高，
           表现为标签文字被拦腰裁掉。渲染后强制再排一次。 */
        tabs.on('afterrender', function () {
            Ext.defer(function () {
                try { tabs.getTabBar().updateLayout(); } catch (e) { }
                try { tabs.updateLayout(); } catch (e) { }
            }, 30);
        });
        return tabs;
    }

    /* TTabControl：Tabs 字符串列表 + 公共客户区。
       每个 tabitem 建一张卡（之前只建一张卡、页签条上只有一项，点了
       永远切不动）；子控件挂在初始活动卡上，切页签时把子控件集搬进
       新卡（syncChildren 按 __lwParent 判断会销毁重建），保持"公共
       客户区"语义。tabchange 无条件回传 OnChange —— 服务端
       LWApplyValue 先同步 TabIndex，没挂 handler 时 RTTI 调用是空操作 */
    function buildTabCtl(node, cfg) {
        var items = node.tabitems || [];
        var tcfg = {
            x: cfg.x, y: cfg.y, width: cfg.width, height: cfg.height,
            hidden: cfg.hidden, disabled: cfg.disabled,
            activeTab: node.tabindex || 0, border: false,
            items: items.map(function (t) {
                return { title: accText(t), layout: 'absolute', border: false, bodyPadding: 0 };
            })
        };
        if (!tcfg.items.length) {
            tcfg.items = [{ title: '', layout: 'absolute', border: false, bodyPadding: 0 }];
        }
        var tc = Ext.create('Ext.tab.Panel', tcfg);
        function activeCard() {
            return tc.items.getAt(tc.getActiveTab() ? tc.items.indexOf(tc.getActiveTab()) : 0);
        }
        syncChildren(activeCard(), node);
        tc.on('tabchange', function (p, nc) {
            var i = tc.items.indexOf(nc);
            node.tabindex = i;
            syncChildren(nc, node);
            fire(node, 'OnChange', { val: String(i) });
        });
        return tc;
    }

    function buildTabSheet(node, cfg) {
        cfg.title = accText(node.caption, node.acc);
        cfg.layout = 'absolute';
        cfg.border = false;
        cfg.closable = false;
        /* LCL 里 TTabSheet.Visible 恒为 False（显隐由 PageControl 的活动页决定），
           不能拿它当 hidden 用，否则两个页签全被藏掉、标签条量出 0 高 */
        cfg.hidden = false;
        var p = Ext.create('Ext.panel.Panel', cfg);
        syncChildren(p, node);
        return p;
    }

    /* ---------------- 窗体 ---------------- */

    /* 菜单项 -> Ext.menu.Menu / Toolbar 的 items 数组。
       主菜单与右键菜单（node.popup）共用同一套结构，事件也走同一个 id。 */
    function menuItems(list) {
        var out = [];
        (list || []).forEach(function (m) {
            if (m.sep) { out.push('-'); return; }
            var it = {
                text: accText(m.caption),
                disabled: m.enabled === false,
                checked: m.checked || undefined,
                handler: function () { fire(m, 'OnClick'); }
            };
            if (m.shortcut) it.text += '<span class="lw-mn">' + esc(m.shortcut) + '</span>';
            if (m.items && m.items.length) it.menu = menuItems(m.items);
            out.push(it);
        });
        return out;
    }

    function buildMenu(list) {
        if (!list || !list.length) return null;
        function items(arr) { return menuItems(arr); }
        return Ext.create('Ext.toolbar.Toolbar', {
            dock: 'top',
            border: false,
            items: list.map(function (m) {
                if (!m.items || !m.items.length) {
                    return {
                        text: accText(m.caption), disabled: m.enabled === false,
                        handler: function () { fire(m, 'OnClick'); }
                    };
                }
                return { text: accText(m.caption), menu: items(m.items) };
            })
        });
    }

    /* ---------------- 状态栏 ----------------

       LCL 的 TStatusBar 是"分格栏"：每格有宽度、对齐、边框，最后一格延到
       右边缘，高度由 Height 决定。服务端把结构发在 f.sb 里（文本仍在
       f.status）。缺 f.sb 的老服务端按 24px + 文本自适应兜底。 */

    function statusH(f) {
        if (f.sb && f.sb.h > 0) return f.sb.h;
        return 24;
    }

    function statusItems(f) {
        if (!f.sb) {
            if (!(f.status && f.status.length)) return null;
            return f.status.map(function (t) { return { xtype: 'tbtext', text: esc(t) }; });
        }
        var texts = f.status || [];
        var mk = function (html, align, border, last, w) {
            var style = 'padding:0 10px;overflow:hidden;white-space:nowrap;' +
                'text-overflow:ellipsis;text-align:' + align + ';' +
                (border ? 'border-right:1px solid #c8ccd4;' : '');
            /* Toolbar 默认给每个 item 加外边距，会把分格挤开（400 的格子
               实际占 408），状态栏必须是无缝的，这里显式清零 */
            var it = { xtype: 'component', html: html, style: style, margin: 0 };
            if (last) it.flex = 1;
            else if (w > 0) it.width = w;
            return it;
        };
        if (f.sb.simple)
            return [mk(esc(f.sb.simpletext || ''), 'left', false, true, 0)];
        var panels = f.sb.panels || [];
        var n = Math.max(panels.length, texts.length);
        var out = [];
        for (var i = 0; i < n; i++) {
            var p = panels[i] || {};
            out.push(mk(esc(texts[i] == null ? '' : String(texts[i])),
                p.al === 1 ? 'right' : (p.al === 2 ? 'center' : 'left'),
                p.bev !== 0 && i !== n - 1, i === n - 1, parseInt(p.w, 10) || 0));
        }
        return n ? out : [{ xtype: 'component', flex: 1, html: '' }];
    }

    /* ---------------- 窗体模板（与 Alpine 端同机制）----------------
       统一只请求同名 <窗体名>.html，文件头 lw-tpl-mode:window|flat 决定
       浮窗背景装饰层还是整页平面。两种模式控件都保持设计期绝对坐标（Ext
       本来就是 absolute 布局），模板只作背景层 pointer-events:none。
       旧 .flat.html 仍兼容（存在即平面优先）。模板 no-store，404 也缓存。 */
    var tplCache = {};

    function lwFetchTpl(name, suffix, cb) {
        var key = name + '|' + suffix;
        if (key in tplCache) { cb(tplCache[key]); return; }
        var xhr = new XMLHttpRequest();
        xhr.open('GET', BASE + 'lw/tpl/' + encodeURIComponent(name) + suffix, true);
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== 4) return;
            var t = (xhr.status >= 200 && xhr.status < 300) ? xhr.responseText : null;
            tplCache[key] = t;
            cb(t);
        };
        try { xhr.send(); } catch (e) { tplCache[key] = null; cb(null); }
    }

    function lwProbeTpl(name, cb) {
        lwFetchTpl(name, '.flat.html', function (legacy) {
            if (legacy) { cb('flat', legacy); return; }
            lwFetchTpl(name, '.html', function (tpl) {
                if (!tpl) { cb('none', null); return; }
                if (/lw-tpl-mode\s*:\s*flat/i.test(tpl)) cb('flat', tpl);
                else cb('window', tpl);
            });
        });
    }

    /* 模板串 -> 可插进 body 的装饰层 HTML：收拢所有 <style>，主体取
       <body> 内容（flat 是完整 HTML5 文档，window 是片段）。 */
    function lwTplBackdropHtml(tpl) {
        if (!tpl) return '';
        var styles = '', re = /<style[^>]*>([\s\S]*?)<\/style>/gi, m;
        while ((m = re.exec(tpl))) styles += m[1] + '\n';
        var bodyHtml;
        var bm = /<body[^>]*>([\s\S]*?)<\/body>/i.exec(tpl);
        if (bm) bodyHtml = bm[1];
        else bodyHtml = tpl.replace(/<style[^>]*>[\s\S]*?<\/style>/gi, '')
            .replace(/<!--[\s\S]*?-->/g, '');
        return (styles ? '<style>' + styles + '</style>' : '') + bodyHtml;
    }

    function lwAddBackdrop(win, tpl) {
        var html = lwTplBackdropHtml(tpl);
        if (!html) return;
        var host = document.createElement('div');
        host.className = 'lw-tpl-backdrop';
        host.innerHTML = html;
        try {
            win.body.dom.insertBefore(host, win.body.dom.firstChild);
        } catch (e) { try { win.body.appendChild(host); } catch (e2) { } }
    }

    /* 平面模式：标题栏/边框/拖动/缩放全去掉，铺满视口，客户区自身滚动。
       Ext 的 absolute 布局天然保持控件设计期坐标，不动一个控件。 */
    function lwMakeFlat(win, tpl) {
        win.__lwFlat = true;
        try {
            if (win.header) win.header.hide();
            try { win.setResizable(false); } catch (e1) { }
            try { win.setDraggable(false); } catch (e2) { }
            try { win.setBorder(false); } catch (e3) { }
            win.setPosition(0, 0);
            var vw = Ext.Element.getViewportWidth(), vh = Ext.Element.getViewportHeight();
            win.setSize(vw, vh);
            win.body.setStyle({ background: '#fff', overflow: 'auto' });
            win.addCls('lw-ext-flat-form');
            /* 视口变化继续铺满（防拖出边距）；__lwFlatResize 防重入 */
            win.on('resize', function () {
                if (!win.__lwFlat || win.__lwFlatResize) return;
                win.__lwFlatResize = true;
                try {
                    win.setPosition(0, 0);
                    win.setSize(Ext.Element.getViewportWidth(),
                                Ext.Element.getViewportHeight());
                } catch (e4) { }
                win.__lwFlatResize = false;
            });
        } catch (e) { log('flat form apply failed', e); }
        lwAddBackdrop(win, tpl);
    }

    /* TBitBtn.Glyph：Ext 按钮的 icon 元素默认 16x16；按服务端下发的实际
       像素尺寸改宽高，多态图（NumGlyphs>1）用背景图只露第一格。 */
    function lwFixBtnGlyph(btn, node) {
        var fix = function () {
            try {
                var iel = btn.el && btn.el.dom ? btn.el.dom.querySelector('.x-btn-icon-el') : null;
                if (!iel) return;
                var num = node.glyphnum > 0 ? node.glyphnum : 1;
                var total = node.glyphw > 0 ? node.glyphw : 16;
                var gw = Math.max(1, Math.round(total / num));
                var gh = node.glyphh > 0 ? node.glyphh : 16;
                iel.style.width = gw + 'px';
                iel.style.height = gh + 'px';
                if (num > 1) {
                    iel.src = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
                    iel.style.background = 'url("' + node.glyph + '") no-repeat 0 0';
                    iel.style.backgroundSize = (gw * num) + 'px ' + gh + 'px';
                }
            } catch (e) { }
        };
        if (btn.rendered) fix(); else btn.on('afterrender', fix);
    }

    function extEvHas(id, name) {
        var n = S.nodes && S.nodes[id];
        return !!(n && n.ev && n.ev.indexOf(name) >= 0);
    }

    function extFormActivate(id) {
        if (LW_ACTIVE_FORM === id) return;
        var prev = LW_ACTIVE_FORM;
        LW_ACTIVE_FORM = id;
        if (prev !== -1 && S.forms[prev]) {
            LW_FORM_PREV.push(prev);
            if (extEvHas(prev, 'OnDeactivate')) fire(S.nodes[prev], 'OnDeactivate');
        }
        if (extEvHas(id, 'OnActivate')) fire(S.nodes[id], 'OnActivate');
    }

    function extFormShown(f, win) {
        if (!win.__lwShown) {
            win.__lwShown = true;
            if (extEvHas(f.id, 'OnShow')) fire(S.nodes[f.id] || f, 'OnShow');
        }
        extFormActivate(f.id);
    }

    /* 窗体从服务端下发列表消失 / 被关闭时触发 OnDeactivate + OnHide */
    function extFormHide(id) {
        var w = S.forms[id];
        if (!w || !w.__lwShown) return;
        if (String(LW_ACTIVE_FORM) === String(id)) {
            if (extEvHas(id, 'OnDeactivate')) fire(S.nodes[id], 'OnDeactivate');
            LW_ACTIVE_FORM = -1;
            var next = -1;
            while (LW_FORM_PREV.length) {
                var cand = LW_FORM_PREV.pop();
                if (String(cand) !== String(id) && S.forms[cand]) { next = cand; break; }
            }
            if (next !== -1) {
                LW_ACTIVE_FORM = next;
                if (extEvHas(next, 'OnActivate')) fire(S.nodes[next], 'OnActivate');
            }
        }
        if (extEvHas(id, 'OnHide')) fire(S.nodes[id], 'OnHide');
    }

    function buildForm(f) {
        var win = S.forms[f.id];
        if (win) return win;

        /* 主窗体（非模态）在视口里居中，模态对话框沿用设计坐标 */
        var fx = f.x, fy = f.y;
        if (!f.modal) {
            try {
                fx = Math.max(8, Math.floor((Ext.Element.getViewportWidth() - f.w) / 2));
                fy = Math.max(8, Math.floor((Ext.Element.getViewportHeight() - f.h) / 3));
            } catch (e) { }
        }

        var cfg = {
            title: esc(f.caption || f.name),
            x: fx, y: fy, width: f.w, height: f.h,
            layout: 'absolute',
            bodyStyle: 'background:' + (f.bg || '#f0f0f0') + ';overflow:auto;',
            resizable: !!f.resizable,
            draggable: true,
            maximizable: true,
            minimizable: false,
            closable: !!f.modal,
            modal: !!f.modal,
            closeAction: 'hide',
            shadow: true,
            constrain: false,
            glyph: false,
            listeners: {
                close: function () { fire(f.id, 'OnClose'); return false; }
            }
        };
        if (!f.modal) cfg.closable = false;

        win = Ext.create('Ext.window.Window', cfg);
        win.__lwForm = f;
        S.forms[f.id] = win;
        S.comps[f.id] = win;
        S.nodes[f.id] = f;
        try {
            win.el.dom.addEventListener('mousedown', function () { extFormActivate(f.id); }, true);
        } catch (e) { }

        var menu = buildMenu(f.menu);
        if (menu) win.addDocked(menu);

        /* 状态栏：不要 dock 到窗口底部 —— dock 会把 body 压矮，
           而 LCL 的坐标是相对整个客户区（含状态栏区域）的，
           铺在底部就与 LCL 坐标一致了。

           高度/分格宽度来自 LFM 的 TStatusBar（f.sb）：以前写死 24px、
           每格按文本自适应，空文本的 Panels（multi 就是两格空文本）会
           缩成两个贴着左边的小方块，与桌面端差很远。 */
        var sbH = statusH(f);
        var sbItems = statusItems(f);
        if (sbItems) {
            var sb = Ext.create('Ext.toolbar.Toolbar', {
                x: 0, y: Math.max(0, (f.ch || f.h || 0) - sbH),
                width: f.w || 300, height: sbH,
                border: false, padding: 0,
                items: sbItems
            });
            win.add(sb);
            win.__lwStatus = sb;
            win.on('resize', function () {
                try {
                    sb.setWidth(win.body.getWidth());
                    sb.setPosition(0, Math.max(0, win.body.getHeight() - sbH));
                } catch (e) { }
            });
        }

        /* 先 show 再立刻用 CSS visibility 隐藏（同一同步块内浏览器不会绘制
           中间态）：模板（平面模式）异步 fetch 后才套用，若直接显示浮窗再
           改成整页，用户会看到标题栏窗体闪一下再消失（空窗体最明显）。
           注意必须用 visibility 而不是 win.setVisible(false)/hidden ——
           Ext 7 默认 hideMode='display'，display:none 会让 win.body 量不到
           尺寸，紧跟其后的高度补偿 dh 会把窗口高度翻倍、syncChildren 在
           0 尺寸 body 上布局。visibility 不改变布局，下面的测量照常。 */
        win.show();
        win.el.setStyle('visibility', 'hidden');
        var fname = f.name || String(f.id);
        lwProbeTpl(fname, function (mode, tpl) {
            if (!S.forms[f.id] || win.destroyed) return;   /* 等待期间已关 */
            if (mode === 'flat') lwMakeFlat(win, tpl);
            else if (tpl) lwAddBackdrop(win, tpl);
            win.el.setStyle('visibility', '');
            extFormShown(f, win);
        });
        /* Ext 的 height 含标题栏，LCL 的 ClientHeight 不含；
           把差值补回去，让窗口 body 的坐标空间与 LCL 客户区一致 */
        try {
            var dh = (f.ch || f.h || 0) - win.body.getHeight();
            if (dh) win.setHeight(win.getHeight() + dh);
        } catch (e) { }
        syncChildren(win, f);
        return win;
    }

    /* ---------------- 子节点同步 ---------------- */

    function syncChildren(ct, node) {
        var list = node.children || [];
        var keep = {};
        list.forEach(function (n) {
            keep[n.id] = true;
            var c = S.comps[n.id];
            if (c && c.__lwParent === ct) {
                patchNode(c, n);
            } else {
                if (c) destroyNode(n.id);
                createNode(n, ct);
            }
        });
        /* 销毁已经不在树里的旧子节点 */
        var old = ct.__lwKids || [];
        old.forEach(function (id) { if (!keep[id]) destroyNode(id); });
        ct.__lwKids = list.map(function (n) { return n.id; });

        runLayout(ct, list);
        if (!ct.__lwLayoutBound) {
            ct.__lwLayoutBound = true;
            ct.on('resize', function () { runLayout(ct, ct.__lwKidsNodes || list); });
            ct.__lwKidsNodes = list;
        } else {
            ct.__lwKidsNodes = list;
        }
    }

    /* 容器量不出尺寸（未渲染 / 0×0 / 隐藏页签）时的延迟重试。
       次数上限 6，递增间隔，避免未激活页签里无限空转。 */
    function scheduleRetry(ct, list) {
        var tries = (ct.__lwLayoutTries || 0);
        if (tries >= 6) return;
        ct.__lwLayoutTries = tries + 1;
        Ext.defer(function () {
            try { runLayout(ct, ct.__lwKidsNodes || list); } catch (e2) { }
        }, 60 * (tries + 1));
    }

    /* 服务端已经算好坐标；这里只处理 align 拉伸（窗口尺寸与设计期不一致时） */
    function runLayout(ct, list) {
        /* Ext toolbar 是 hbox 流式布局，自己会排子项，
           服务端坐标（TToolButton 没有 x）套上来只会互相踩 */
        try { if (ct instanceof Ext.toolbar.Toolbar) return; } catch (e0) { }
        /* 取尺寸要"先判存在再取"，不能用 try/catch 把错误当"没尺寸"吞掉：
           ct.body 还没建出来时 body 会退化成 ct 本身（Ext.Component 没有
           getWidth），以前这里 TypeError 被 catch 直接 return，绝对定位的
           子项就永远停在 (0,0)。 */
        var body = ct.body || ct;
        var w = 0, h = 0;
        if (!body || typeof body.getWidth !== 'function' || !body.dom) {
            scheduleRetry(ct, list);
            return;
        }
        try {
            w = body.getWidth();
            h = body.getHeight();
        } catch (e) {
            scheduleRetry(ct, list);
            return;
        }
        /* 容器还没显示（窗口 hide 着、页签没激活）时量出来是 0×0。此时
           直接 return 会让绝对定位的 Ext.Component（TLabel 之类）永远停在
           (0,0)——刷新后"标签不见了"就是这么来的。等布局出来了再来一次。 */
        if (!w || !h) {
            scheduleRetry(ct, list);
            return;
        }
        ct.__lwLayoutTries = 0;
        /* 与 LCL 的 align 语义一致：先按逆 z 序让 top/bottom/left/right
           依次吃掉自己那一条，alClient 拿剩下的矩形。
           之前的"预扫 + 处理趟"写法有双重扣减：预扫把 left 自身的宽度
           加进了 xLeft，处理趟再用 xLeft 给 left 定位，每个左对齐控件
           都右移一个自身宽度、client 宽度算成负数 —— gallery 数据感知
           页的 TDBGrid 跑到页签中间、右面板整个被挤出可见区；bottom
           同理上移一个自身高度（事件日志面板压住页签内容）。
           VCL/LCL 里 alClient 永远最后分配，因此逆序单趟即可。 */
        var curTop = 0, curBottom = h, curLeft = 0, curRight = w, i, n, c;
        var x, y, wd, ht;
        /* 第一趟（逆 z 序，与 LCL 一致）：top/bottom/left/right 依次占边 */
        for (i = list.length - 1; i >= 0; i--) {
            n = list[i];
            if (n.align === 'client' || n.align === 'none') continue;
            c = S.comps[n.id];
            if (!c || c.__lwParent !== ct) continue;
            x = n.x || 0; y = n.y || 0; wd = n.w || 0; ht = n.h || 0;
            switch (n.align) {
                case 'top': x = curLeft; wd = curRight - curLeft; y = curTop; curTop += ht; break;
                case 'bottom': curBottom -= ht; x = curLeft; wd = curRight - curLeft; y = curBottom; break;
                case 'left': x = curLeft; curLeft += wd; y = curTop; ht = curBottom - curTop; break;
                case 'right': curRight -= wd; x = curRight; y = curTop; ht = curBottom - curTop; break;
                default: continue;
            }
            try {
                c.setPosition(x, y);
                if (c.setSize) c.setSize(Math.max(0, wd), Math.max(0, ht));
            } catch (e) { }
        }
        /* 第二趟：alClient 拿剩余矩形（LCL 里 client 永远最后分配） */
        for (i = 0; i < list.length; i++) {
            n = list[i];
            if (n.align !== 'client') continue;
            c = S.comps[n.id];
            if (!c || c.__lwParent !== ct) continue;
            try {
                c.setPosition(curLeft, curTop);
                if (c.setSize) c.setSize(Math.max(0, curRight - curLeft), Math.max(0, curBottom - curTop));
            } catch (e) { }
        }
        /* 第三趟：绝对定位（align=none）的子项。Ext 的 absolute 布局对
           Ext.Component（TLabel 之类）不生成 layout item，x/y 配置不落地，
           全部堆在 (0,0) —— 数据感知页右面板的 5 个标签叠成一团。
           服务端坐标是唯一可靠的，这里统一摆正；只设位置不设尺寸，
           标签用自然宽度（nogui 下服务端量出的标签宽会截断 CJK 文字）。 */
        for (i = 0; i < list.length; i++) {
            n = list[i];
            if (n.align && n.align !== 'none') continue;
            c = S.comps[n.id];
            if (!c || c.__lwParent !== ct) continue;
            try {
                if (c.setPosition) c.setPosition(n.x || 0, n.y || 0);
            } catch (e) { }
        }
        try { if (ct.updateLayout) ct.updateLayout(); } catch (e) { }
    }

    function patchNode(cmp, n) {
        var prev = cmp.__lwNode || {};
        cmp.__lwNode = n;
        S.nodes[n.id] = n;

        try {
            if (cmp.setDisabled) cmp.setDisabled(n.enabled === false);
            /* tabsheet 的显隐由标签页容器的 activeTab 管理，服务端的
               TTabSheet.Visible 恒为 False，不能拿来 setVisible(False) */
            if (cmp.setVisible && n.kind !== 'tabsheet') cmp.setVisible(n.visible !== false);
        } catch (e) { }

        /* 提示文本（服务端可能中途改 Hint） */
        try { applyHint(cmp, n); } catch (e) { }

        /* TPageControl.ActivePage 被服务端代码改了：跟着切页签。
           置 __lwSilentTab 防止 tabchange 又把 OnChange 回传（乒乓）。 */
        try {
            if (n.kind === 'tabs' && cmp.setActiveTab && prev.active !== undefined &&
                typeof n.active === 'number' && prev.active !== n.active) {
                cmp.__lwSilentTab = true;
                try { lwSetActiveTab(cmp, n.active); } finally { cmp.__lwSilentTab = false; }
            }
        } catch (e) { }

        /* 文本/标题 */
        try {
            if (n.kind === 'label' || n.kind === 'static' || n.kind === 'statusbar') {
                if ((prev.text !== n.text || prev.caption !== n.caption) && cmp.getEl()) {
                    /* label/static 的 Caption 可含 LineEnding（要 <br>）；
                       状态栏是单行面板，保持 accText 不折行 */
                    var t = (n.kind === 'statusbar')
                        ? accText(n.text != null ? n.text : n.caption, n.acc)
                        : brText(n.text != null ? n.text : n.caption, n.acc);
                    cmp.getEl().update(t);
                }
            } else if (cmp.setText && (n.kind === 'button' || n.kind === 'bitbtn' || n.kind === 'speedbutton' || n.kind === 'toolbutton')) {
                if (prev.caption !== n.caption) cmp.setText(accText(n.caption || ''));
                /* TSpeedButton 按下态跟随服务端（点击后服务端把 Down 置位） */
                if (n.kind === 'speedbutton' && cmp.setPressed && prev.down !== undefined && prev.down !== n.down) {
                    try { cmp.setPressed(!!n.down); } catch (e2) { }
                }
            } else if (cmp.setText && (n.kind === 'fileupload' || n.kind === 'camera')) {
                /* 上传中按钮文字是进度，结束后由 uploadFiles 还原；
                   服务端改 Caption 时这里跟过去 */
                if (prev.caption !== n.caption && prev.caption !== undefined) cmp.setText(accText(n.caption || ''));
            } else if (cmp.setTitle && (n.kind === 'groupbox' || n.kind === 'tabsheet')) {
                if (prev.caption !== n.caption) cmp.setTitle(accText(n.caption, n.acc));
            }
        } catch (e) { }

        /* 绑定标签：reconcile 换了 __lwNode 并会按 node.x/y 重摆，重新贴一次编辑框 */
        try { if (n.boundfor && cmp.__lwFixBound) cmp.__lwFixBound(); } catch (e) { }

        /* 值（不要覆盖正在编辑的输入框） */
        try {
            if (n.kind === 'edit' || n.kind === 'maskedit' || n.kind === 'memo' ||
                n.kind === 'dbedit' || n.kind === 'dbmemo') {
                var focused = cmp.hasFocus && cmp.hasFocus();
                if (!focused && prev.text !== n.text) {
                    cmp.setValue((n.text || '').replace(/\r\n/g, '\n'));
                }
            } else if (n.kind === 'checkbox' || n.kind === 'radio' || n.kind === 'dbcheckbox') {
                if (prev.checked !== n.checked) cmp.setValue(!!n.checked);
            } else if (n.kind === 'spin' || n.kind === 'floatspin' || n.kind === 'updown') {
                if (prev.value !== n.value && !(cmp.hasFocus && cmp.hasFocus())) cmp.setValue(n.value);
            } else if (n.kind === 'combo') {
                if (prev.text !== n.text && !(cmp.hasFocus && cmp.hasFocus())) cmp.setValue(n.text || '');
                if (JSON.stringify(prev.items) !== JSON.stringify(n.items) && cmp.getStore) {
                    cmp.getStore().loadData((n.items || []).map(function (t) { return { text: t }; }));
                }
            } else if (n.kind === 'dblookup') {
                /* 服务端把"当前键"写在 key 上；键变了才改，避免打断用户选择 */
                if (prev.key !== n.key && !(cmp.hasFocus && cmp.hasFocus())) {
                    try { cmp.setValue(n.key != null ? String(n.key) : ''); } catch (e) { }
                }
                if (JSON.stringify(prev.items) !== JSON.stringify(n.items) && cmp.getStore) {
                    cmp.getStore().loadData((n.items || []).map(function (t, i) {
                        var k = (n.keys || [])[i];
                        return { text: t, key: k == null ? '' : String(k) };
                    }));
                }
            } else if (n.kind === 'progress') {
                cmp.updateValue((n.max ? (n.pos || 0) / n.max : 0));
                cmp.updateText((n.pos || 0) + ' / ' + (n.max || 100));
            } else if (n.kind === 'dbradiogroup') {
                if (prev.value !== n.value && cmp.items && cmp.items.each) {
                    cmp.items.each(function (r) {
                        if (r.setValue) r.setValue(String(r.inputValue) === String(n.value));
                    });
                }
            } else if (n.kind === 'radiogroup' && cmp.items && cmp.items.each) {
                if (prev.index !== n.index) {
                    cmp.items.each(function (r) {
                        if (r.setValue) r.setValue(parseInt(r.inputValue, 10) === n.index);
                    });
                }
            } else if (n.kind === 'checkgroup' && cmp.items && cmp.items.each) {
                var cgsig = JSON.stringify(n.checked || []);
                if (cmp.__lwSig !== cgsig) {
                    cmp.__lwSig = cgsig;
                    var cgi = 0;
                    cmp.items.each(function (k) {
                        if (k.setValue) {
                            var want = !!((n.checked || [])[cgi]);
                            if (k.getValue() !== want) {
                                k.suspendEvents(false);
                                k.setValue(want);
                                k.resumeEvents();
                            }
                        }
                        cgi++;
                    });
                }
            } else if (n.kind === 'checklistbox' && cmp.__lwBoxes) {
                var clsig = JSON.stringify(n.items) + '#' + JSON.stringify(n.checked || []);
                if (cmp.__lwSig !== clsig) {
                    cmp.__lwSig = clsig;
                    if (JSON.stringify(prev.items) !== JSON.stringify(n.items)) {
                        /* 条目变了：整体重建 */
                        cmp.removeAll();
                        cmp.__lwBoxes = [];
                        (n.items || []).forEach(function (t, i) {
                            var b = Ext.create('Ext.form.field.Checkbox', {
                                /* TCheckListBox 的条目是 owner-draw 文本，
                                   LCL 不解析 &（同 TListBox/TComboBox），原样画 */
                                boxLabel: esc(t),
                                checked: !!((n.checked || [])[i]),
                                margin: '2 6'
                            });
                            b.on('change', function (cb, nv) {
                                fire(n, 'OnClickCheck', {
                                    val: String(i),
                                    checked: cmp.__lwBoxes.map(function (x) { return !!x.checked; })
                                });
                                fire(n, 'OnClick', { val: String(i) });
                            });
                            cmp.add(b);
                            cmp.__lwBoxes.push(b);
                        });
                    } else {
                        cmp.__lwBoxes.forEach(function (b, i) {
                            var want = !!((n.checked || [])[i]);
                            if (b.getValue() !== want) {
                                b.suspendEvents(false);
                                b.setValue(want);
                                b.resumeEvents();
                            }
                        });
                    }
                }
            } else if (n.kind === 'valeditor' && cmp.getStore) {
                var vesig = JSON.stringify(n.keys) + '#' + JSON.stringify(n.values);
                if (cmp.__lwSig !== vesig) {
                    cmp.__lwSig = vesig;
                    cmp.getStore().loadData((n.keys || []).map(function (k, i) {
                        return { lwRow: i, key: k,
                                 value: (n.values || [])[i] == null ? '' : String((n.values || [])[i]) };
                    }));
                }
                if ((n.selrow || -1) >= 0 && cmp.__lwSel !== n.selrow) {
                    try { cmp.getSelectionModel().select(n.selrow); } catch (e) { }
                }
            } else if (n.kind === 'shape' || n.kind === 'bevel') {
                /* shape/bevel 的宽高/填充全在内联样式里（创建期 Ext 布局
                   对无内容 Component 的尺寸落地有时机竞态），每次同步
                   对账一次，签名没变不动 DOM */
                if (cmp.getEl && cmp.getEl()) {
                    var spx = 'width:' + (n.w || 10) + 'px;height:' + (n.h || 10) + 'px;';
                    if (n.kind === 'shape') {
                        var srd = { 2: '10px', 3: '10px', 4: '50%', 5: '50%' }[n.shapestyle];
                        spx += 'background:' + (n.bg || '#ffffff') +
                            ';border:1px solid rgba(0,0,0,.35);' +
                            (srd ? 'border-radius:' + srd + ';' : '');
                    }
                    if (cmp.__lwShapeSig !== spx) {
                        cmp.__lwShapeSig = spx;
                        try { cmp.getEl().applyStyles(spx); } catch (e) { }
                    }
                }
            } else if (n.kind === 'image' || n.kind === 'dbimage' || n.kind === 'captcha') {
                if (prev.src !== n.src && n.src) cmp.setSrc(n.src);
            } else if (n.kind === 'htmlframe') {
                /* HTML 内容变了才替换，避免打掉 iframe / 选中状态 */
                var hs = n.html || '';
                if (cmp.__lwHtmlSig !== hs) {
                    cmp.__lwHtmlSig = hs;
                    try {
                        cmp.update(hs);
                        execHtmlScripts(cmp.getEl() && (cmp.getEl().dom || cmp.getEl()));
                    } catch (e) { }
                }
            } else if (n.kind === 'pdfframe') {
                /* 服务端换文件/换令牌后 url 变化：换 src 或整体重建 */
                var us = n.url || '';
                if (cmp.__lwUrlSig !== us) {
                    cmp.__lwUrlSig = us;
                    try {
                        var old = cmp.items && cmp.items.items && cmp.items.items[0];
                        if (us) {
                            if (old && old.getEl && old.getEl() && old.getEl().dom) {
                                old.getEl().dom.src = us;
                            } else {
                                cmp.removeAll();
                                cmp.add(Ext.create('Ext.Component', {
                                    autoEl: { tag: 'iframe', src: us, frameborder: 0,
                                              style: 'width:100%;height:100%;border:0;' }
                                }));
                                cmp.updateLayout();
                            }
                        } else {
                            cmp.removeAll();
                            cmp.update('<div class="lw-unknown">' + lwT('PDF：尚未指定文件') + '</div>');
                        }
                    } catch (e) { }
                }
            } else if (n.kind === 'dateedit' || n.kind === 'timeedit' ||
                       n.kind === 'datetimeedit') {
                /* 服务端 Date/Time 变了才改，避免打断正在选择的面板 */
                var iso = n.iso || '';
                if (prev.iso !== iso && !(cmp.hasFocus && cmp.hasFocus())) {
                    try { cmp.setValue(iso); } catch (e) { }
                }
            }
        } catch (e) { }

        /* 表格内容整表替换（简单可靠） */
        try {
            if (n.kind === 'dbgrid' && cmp.getStore) {
                /* 编辑态下服务端不发 rows，这里就保持上次的数据不动，
                   只把选中行跟过去 */
                if (n.rows) {
                    var dsig = dbSig(n);
                    if (cmp.__lwSig !== dsig) {
                        /* 坑79：列没变只灌行数据（reconfigure 会销毁编辑器
                           字段，reap 再把 column.editor 清 null）；列变了
                           才 reconfigure，新列由 dbEditColumns 重建自带 editor */
                        var csig = dbColSig(n);
                        var st = (csig === cmp.__lwColSig) && cmp.getStore();
                        cmp.__lwSig = dsig;
                        cmp.__lwColSig = csig;
                        if (cmp.__lwTree) {
                            /* 树形：展开状态按 key 保留，store 必须整棵重建
                               （扁平 loadData 会丢掉 children 结构） */
                            var openState = captureTreeOpen(cmp);
                            if (st) {
                                cmp.setStore(buildGridTreeStore(n));
                            } else {
                                cmp.reconfigure(buildGridTreeStore(n), dbEditColumnsTree(n));
                            }
                            applyTreeOpen(cmp, openState);
                        } else if (st) fillGridRows(st, n);
                        else cmp.reconfigure(buildGridStore(n), dbEditColumns(n));
                        /* 两级表头出现/消失时同步表头居中类（hg 变化必走这里） */
                        if ((n.hg || []).length) cmp.addCls('lw-hg-grid');
                        else cmp.removeCls('lw-hg-grid');
                    }
                }
                selectDBRow(cmp, n);
                /* 分页/汇总文案跟过去（TLWDBGrid 的 page/pages/total/summary）*/
                try {
                    var pg = cmp.down('#lwpg');
                    if (pg) pg.setText(pagerText(n));
                    var sm2 = cmp.down('#lwsum');
                    if (sm2 && n.summary) sm2.setText(summaryText(n.summary));
                } catch (x2) { }
            } else if (n.kind === 'gauge') {
                var gs = gaugeSig(n);
                if (cmp.__lwGaugeSig !== gs) {
                    cmp.__lwGaugeSig = gs;
                    cmp.update(gaugeSvg(n));
                }
            } else if (n.kind === 'color') {
                if (prev.value !== n.value) {
                    cmp.__lwNode = n;
                    applyColor(cmp, n);
                }
            } else if (n.kind === 'chart') {
                /* 类型/数据变了整体重建图表（图表增量重配太脆弱）*/
                var cs = chartSig(n);
                if (cmp.__lwChartSig !== cs) {
                    cmp.__lwChartSig = cs;
                    try {
                        cmp.removeAll();
                        if (typeof Ext.chart !== 'undefined') {
                            cmp.add(n.charttype === 'pie' ? makePieChart(n) : makeCartesianChart(n));
                            cmp.updateLayout();
                        }
                    } catch (e) { }
                }
            } else if ((n.kind === 'grid' || n.kind === 'drawgrid') && cmp.getStore) {
                var sig = JSON.stringify(n.rows) + '#' + JSON.stringify(n.cols);
                if (cmp.__lwSig !== sig) {
                    cmp.__lwSig = sig;
                    cmp.reconfigure && cmp.reconfigure(buildGridStore(n), buildGridColumns(n));
                }
            } else if (n.kind === 'listbox' && cmp.getStore) {
                var sig2 = JSON.stringify(n.items);
                if (cmp.__lwSig !== sig2) {
                    cmp.__lwSig = sig2;
                    cmp.getStore().loadData((n.items || []).map(function (t) { return { text: t }; }));
                }
            } else if (n.kind === 'dblookuplist' && cmp.getStore) {
                var sig4 = JSON.stringify(n.items) + '#' + JSON.stringify(n.keys) + '#' + n.key;
                if (cmp.__lwSig !== sig4) {
                    cmp.__lwSig = sig4;
                    cmp.getStore().loadData((n.items || []).map(function (t) { return { text: t }; }));
                }
                var ki = (n.keys || []).map(String).indexOf(String(n.key));
                try {
                    if (ki >= 0) cmp.getSelectionModel().select(ki);
                    else cmp.getSelectionModel().deselectAll();
                } catch (e) { }
            } else if (n.kind === 'dblistbox' && cmp.getStore) {
                var sig3 = JSON.stringify(n.items) + '#' + n.index;
                if (cmp.__lwSig !== sig3) {
                    cmp.__lwSig = sig3;
                    cmp.getStore().loadData((n.items || []).map(function (t) { return { text: t }; }));
                }
                if (n.index >= 0) {
                    try { cmp.getSelectionModel().select(n.index); } catch (e) { }
                } else {
                    try { cmp.getSelectionModel().deselectAll(); } catch (e) { }
                }
            } else if (n.kind === 'dbnav') {
                /* 导航按钮的 Enabled 由服务端按数据集状态算好下发 */
                var navBtns = (cmp.items && cmp.items.items) || [];
                (n.buttons || []).forEach(function (nb) {
                    for (var j = 0; j < navBtns.length; j++) {
                        if (navBtns[j].__lwBtnId === nb.id) {
                            navBtns[j].setDisabled(nb.en === false);
                            break;
                        }
                    }
                });
            }
        } catch (e) { }

        if (isContainer(n)) syncChildren(cmp, n);

        /* 第三方控件（LWRegisterControlKind 注册的 kind，如 hardware）在
           创建时把属性烘进 HTML，上面的分支全是内建 kind，不会更新它 ——
           服务端换了通道，页面还按旧通道工作。这里只转发节点，由控件自己
           决定怎么重挂。 */
        try {
            if (n.kind === 'hardware' && window.LWHW && window.LWHW.refresh) window.LWHW.refresh(n);
        } catch (e) { }
    }

    function buildGridColumns(n) {
        var cols = n.cols || [], widths = n.colwidths || [], out = [];
        for (var i = 0; i < cols.length; i++) {
            var w = widths[i] > 0 ? widths[i] : null;
            out.push({ text: esc(cols[i]), dataIndex: 'c' + i, flex: w ? undefined : 1, width: w || undefined });
        }
        return out;
    }

    function buildGridStore(n) {
        var data = (n.rows || []).map(function (row, ri) { return gridRowObj(n, row, ri); });
        return Ext.create('Ext.data.Store', {
            fields: [{ name: 'lwRow', type: 'int' }].concat((n.cols || []).map(function (_, i) { return 'c' + i; })),
            data: data
        });
    }

    /* ---- 树形网格（TLWDBGrid.TreeKeyField）----
       服务端发扁平 rows + keys/lv/hc/pid，这里还原成嵌套节点交给
       Ext.data.TreeStore。叶子判定用服务端的 hc（本页里有没有子行），
       不靠 children 是否为空 —— 子节点被过滤掉时父节点仍应有展开箭头。 */
    function buildGridTreeStore(n) {
        var rows = n.rows || [], keys = n.keys || [], pid = n.pid || [], hc = n.hc || [];
        var objs = [], i;
        for (i = 0; i < rows.length; i++) {
            var o = gridRowObj(n, rows[i], i);
            o.tkey = keys[i] != null ? String(keys[i]) : ('r' + i);
            o.leaf = (hc[i] !== 1);
            o.expanded = !(n.tree && n.tree.exp === false);
            o.children = [];
            objs[i] = o;
        }
        var roots = [];
        for (i = 0; i < rows.length; i++) {
            var p = pid[i];
            if (typeof p === 'number' && p >= 0 && p < objs.length && p !== i)
                objs[p].children.push(objs[i]);
            else
                roots.push(objs[i]);
        }
        return Ext.create('Ext.data.TreeStore', {
            fields: [{ name: 'lwRow', type: 'int' }]
                .concat((n.cols || []).map(function (_, i2) { return 'c' + i2; }))
                .concat(['tkey']),
            root: { id: '__lwroot', expanded: true, children: roots }
        });
    }

    /* 重建 store 前记下展开状态（按 key），重建后按 key 还原：
       数据刷新不应该把用户展开的节点全收回去 */
    function captureTreeOpen(grid) {
        var open = {};
        try {
            grid.getStore().getRootNode().cascadeBy(function (nd) {
                var k = nd.get('tkey');
                if (k) open[k] = nd.isExpanded();
            });
        } catch (e) { }
        return open;
    }

    function applyTreeOpen(grid, open) {
        if (!open) return;
        try {
            grid.getStore().getRootNode().cascadeBy(function (nd) {
                var k = nd.get('tkey');
                if (k && Object.prototype.hasOwnProperty.call(open, k))
                    nd.set('expanded', open[k]);
            });
        } catch (e) { }
    }

    function destroyNode(id) {
        var c = S.comps[id];
        if (!c) return;
        delete S.comps[id];
        delete S.nodes[id];
        try {
            if (c.__lwParent && c.__lwParent.remove) c.__lwParent.remove(c, true);
            else c.destroy();
        } catch (e) { }
    }

    /* ---------------- 事件绑定 ---------------- */

    function bindEvents(cmp, node) {
        var ev = node.ev || [];
        function has(n) { return ev.indexOf(n) >= 0; }

        var isField = FIELD_KINDS.indexOf(node.kind) >= 0;

        if (has('OnClick')) {
            if (node.kind === 'tree' || node.kind === 'listview') {
                /* 树/ListView 的点击在下面用 itemclick 单独绑 */
            } else if (node.kind === 'button' || node.kind === 'bitbtn' || node.kind === 'speedbutton' || node.kind === 'toolbutton') {
                cmp.on('click', function () { fire(node, 'OnClick'); });
            } else if (node.kind === 'fileupload' || node.kind === 'camera') {
                /* 上传/相机按钮的点击已经绑成"选文件/拍照"，不再额外回传
                   OnClick，业务逻辑写在 OnUpload / OnCapture 里 */
            } else if (node.kind === 'label' || node.kind === 'static' || node.kind === 'panel' || node.kind === 'image') {
                onEl(cmp, 'click', function () { fire(node, 'OnClick'); });
            } else {
                try { cmp.on('click', function () { fire(node, 'OnClick'); }); } catch (e) { }
            }
        }

        if (has('OnDblClick')) {
            onEl(cmp, 'dblclick', function () { fire(node, 'OnDblClick'); });
        }

        if (has('OnChange') && isField) {
            cmp.on('change', function () { fireChange(node, cmp); });
            if (node.kind === 'combo' || node.kind === 'dblookup') cmp.on('select', function () { fireChange(node, cmp); });
        }

        if (has('OnEnter')) {
            try {
                if (isField) cmp.on('focus', function () { fire(node, 'OnEnter'); });
            } catch (e) { }
        }
        if (has('OnExit')) {
            try {
                if (isField) cmp.on('blur', function () { fire(node, 'OnExit'); });
            } catch (e) { }
        }

        if (node.kind === 'listbox' && has('OnSelect')) {
            cmp.on('select', function (grid, rec) { fire(node, 'OnSelect', { val: String(rec.get('text')) }); });
        }

        /* TTreeView / VirtualTreeView 的 OnClick / OnChange：
           itemclick 回传节点 id，服务端 LWApplyGridPos 按 id（或 TTreeView 的序号）
           选中节点；OnChange(Sender; Node) 是两参事件，row 传节点扁平序号 */
        if (node.kind === 'tree' && (has('OnClick') || has('OnChange'))) {
            cmp.on('itemclick', function (dv, rec) {
                var id = rec && rec.get ? rec.get('id') : null;
                var sval = id != null ? String(id) : '';
                if (has('OnChange')) {
                    var ri = parseInt(sval, 10);
                    fire(node, 'OnChange', { val: sval, row: isNaN(ri) ? -1 : ri });
                }
                if (has('OnClick')) fire(node, 'OnClick', { val: sval });
            });
        }

        /* TListView：行点击回传 OnClick（val=项序号）与 OnChange（两参事件，
           row=项序号，服务端按 TListView.Items[row] 取 Item） */
        if (node.kind === 'listview') {
            cmp.on('itemclick', function (dv, rec) {
                var idx = rec && rec.get ? rec.get('lwRow') : -1;
                if (idx == null || idx < 0) {
                    try { idx = dv.getStore().indexOf(rec); } catch (e0) { idx = -1; }
                }
                if (idx < 0) return;
                if (has('OnClick')) fire(node, 'OnClick', { val: String(idx) });
                if (has('OnChange')) fire(node, 'OnChange', { val: String(idx), row: idx });
            });
        }

        /* TListBox 的 OnClick：网格没有通用 click 事件，挂 itemclick
           （点行 = 用户点了列表项），服务端 StdLbClick 这些处理器才有得跑 */
        if ((node.kind === 'listbox' || node.kind === 'dblistbox') && has('OnClick')) {
            cmp.on('itemclick', function (dv, rec) {
                fire(node, 'OnClick', { val: rec && rec.get ? String(rec.get('text')) : '' });
            });
        }

        /* TUpDown：上下箭头一点，Number field 的 value 就变了 ——
           当成 OnClick 回传新位置，服务端 LWApplyValue 写 Position
           并联动 Associate 编辑框（nogui 没有消息链，联动在服务端做） */
        if (node.kind === 'updown' && has('OnClick')) {
            cmp.on('change', function (f, v) {
                fire(node, 'OnClick', { val: String(v == null ? 0 : v) });
            });
        }

        /* 右键菜单（服务端 TControl.PopupMenu）：菜单项的 id 与主菜单一致，
           点中直接 fire(m, 'OnClick')，服务端 RWInvokeEvent 调到 OnClick */
        if (node.popup && node.popup.length) {
            onEl(cmp, 'contextmenu', function (e) {
                e.preventDefault();
                var cur = S.nodes[node.id] || node;
                var menu = Ext.create('Ext.menu.Menu', { items: menuItems(cur.popup || []) });
                menu.showAt(e.getXY());
            });
        }
    }

    /* ---------------- 载荷应用 ---------------- */

    function applyPayload(p) {
        if (!p || !p.forms) return;
        var winsBefore = document.querySelectorAll('.x-window').length;
        S.sid = p.sid || S.sid;
        var seen = {};
        p.forms.forEach(function (f) {
            seen[f.id] = true;
            var win = S.forms[f.id];
            if (!win) { buildForm(f); return; }
            var prevF = win.__lwForm || {};
            win.__lwForm = f;
            try {
                if (win.title !== f.caption) win.setTitle(esc(f.caption || f.name));
            } catch (e) { }
            /* 状态栏文本/分格（服务端改 Panels[i].Text 后跟着变）。
               分格是 component 而不是 tbtext，改文本靠整体重灌 items ——
               宽度/对齐也跟着新结构走，不会留下旧格子 */
            if (win.__lwStatus &&
                (JSON.stringify(prevF.status || []) !== JSON.stringify(f.status || []) ||
                 JSON.stringify(prevF.sb || null) !== JSON.stringify(f.sb || null))) {
                try {
                    win.__lwStatus.removeAll();
                    win.__lwStatus.add(statusItems(f) || []);
                } catch (e) { }
            }
            syncChildren(win, f);
        });
        Object.keys(S.forms).forEach(function (id) {
            if (!seen[id]) {
                var w = S.forms[id];
                try { extFormHide(id); } catch (eH) { }
                delete S.forms[id];
                delete S.comps[id];
                try { w.close(); w.destroy(); } catch (e) { }
            }
        });
        /* 全部窗体关闭且无登录窗体可回（点主窗体菜单"退出"）：
           给个明确的结束提示，别留一张白纸（坑 35 的无登录版） */
        if (winsBefore > 0 && document.querySelectorAll('.x-window').length === 0 &&
            !document.getElementById('lw-end')) {
            var end = document.createElement('div');
            end.id = 'lw-end';
            end.innerHTML =
                '<div class="lw-end-box"><div class="lw-end-t">' + lwT('会话已结束') + '</div>' +
                '<div class="lw-end-s">' + lwT('窗体已全部关闭。服务端仍在运行时，刷新本页可重新进入。') + '</div></div>';
            document.body.appendChild(end);
        }
        hideSplash();
    }

    /* 主动拉一次完整树（重发对话框被应答后用：那次事件的响应已经没了） */
    function refreshTree() {
        if (!S.sid) return;
        api(BASE + 'lw/api/tree', null, function (resp, err) {
            if (!err && resp) { try { applyPayload(resp); } catch (e) { log('refresh failed', e); } }
        }, { params: { sid: S.sid }, timeout: 20000 });
    }

    /* ---------------- 服务端对话框 ----------------
       ShowMessage / MessageDlg / InputQuery / Application.MessageBox /
       QuestionDlg / TOpenDialog.Execute 全都在服务端挂起等待，
       这里负责把描述渲染成模态窗口，用户一操作就把结果 POST 回去。 */

    var DLG_TITLE = {
        info: lwT('提示'), warning: lwT('警告'), error: lwT('错误'), question: lwT('确认'),
        none: lwT('消息'), input: lwT('输入'), openfile: lwT('打开文件'), savefile: lwT('保存文件')
    };

    var DLG_ICON = {
        info: { cls: 'lw-dlg-i-info', glyph: 'i' },
        warning: { cls: 'lw-dlg-i-warn', glyph: '!' },
        error: { cls: 'lw-dlg-i-err', glyph: '✕' },
        question: { cls: 'lw-dlg-i-ques', glyph: '?' }
    };

    function dlgPost(id, r, text, cb) {
        api(BASE + 'lw/api/dlg', { sid: S.sid, id: id, r: r, text: text == null ? '' : String(text) },
            cb || function () { });
    }

    function showServerDialog(cmd) {
        var kind = cmd.kind || 'none';
        var inp = cmd.input || null;
        var escId = cmd.escape != null ? cmd.escape : 2;
        var answered = false;
        var win = null;
        var field = null;
        var pickLabel = null;
        var fileInput = null;
        var bodyItems = [];
        var btnCfg = [];

        function currentText() {
            try { return field ? field.getValue() : ''; } catch (e) { return ''; }
        }

        /* 把答案送回服务端（服务端的那个线程正挂在这儿等） */
        function answer(r, text) {
            if (answered) return;
            answered = true;
            dlgPost(cmd.id, r, text, function () {
                /* 刷新后重发的对话框（cmd.__lwResend）：原来那次事件的响应
                   已经被刷新丢掉，业务代码执行完的新状态没人送过来 ——
                   主动拉一次树补上，否则界面上看不到对话框之后的副作用 */
                if (cmd.__lwResend) refreshTree();
            });
            try { win.close(); } catch (e) { }
        }

        /* 已经由别的途径（文件上传接口）把答案交回服务端了，这里只负责关窗 */
        function answerSilently() {
            answered = true;
            try { win.close(); } catch (e) { }
        }

        var textHtml = esc(cmd.text || '').replace(/\n/g, '<br>');

        bodyItems.push({
            xtype: 'component',
            border: false,
            html: textHtml,
            cls: 'lw-dlg-msg'
        });

        if (kind === 'input') {
            field = {
                xtype: 'textfield',
                emptyText: '',
                value: inp && inp.value != null ? inp.value : '',
                inputType: (inp && inp.mask) ? 'password' : 'text',
                selectOnFocus: true,
                listeners: {
                    specialkey: function (f, e) {
                        if (e.getKey() === e.ENTER) {
                            e.stopEvent();
                            answer(defaultId(), currentText());
                        }
                    }
                }
            };
            bodyItems.push(field);
        } else if (kind === 'savefile') {
            field = {
                xtype: 'textfield',
                fieldLabel: lwT('文件名'),
                labelWidth: 60,
                value: inp && inp.value ? inp.value : 'untitled.txt',
                selectOnFocus: true,
                listeners: {
                    specialkey: function (f, e) {
                        if (e.getKey() === e.ENTER) {
                            e.stopEvent();
                            answer(defaultId(), currentText());
                        }
                    }
                }
            };
            bodyItems.push(field);
        } else if (kind === 'openfile') {
            fileInput = document.createElement('input');
            fileInput.type = 'file';
            if (inp && inp.multi) fileInput.multiple = true;
            var accept = inp && inp.filter ? filterToAccept(inp.filter) : '';
            if (accept) fileInput.accept = accept;
            fileInput.style.display = 'none';
            document.body.appendChild(fileInput);

            pickLabel = {
                xtype: 'component',
                border: false,
                cls: 'lw-dlg-file',
                html: '<span class="lw-dlg-file-tip">' + lwT('尚未选择文件') + '</span>'
            };
            bodyItems.push(pickLabel);

            fileInput.onchange = function () {
                if (!fileInput.files || !fileInput.files.length) return;
                var fd = new FormData();
                for (var i = 0; i < fileInput.files.length; i++)
                    fd.append('file' + i, fileInput.files[i]);
                var xhr = new XMLHttpRequest();
                xhr.open('POST', BASE + 'lw/api/dlgfile?sid=' + encodeURIComponent(S.sid) +
                    '&id=' + cmd.id, true);
                xhr.onload = function () {
                    if (xhr.status === 200) {
                        answerSilently();
                    } else {
                        answered = false;
                        Ext.Msg.alert(lwT('上传失败'), lwT('服务端返回 HTTP ') + xhr.status);
                    }
                };
                xhr.onerror = function () {
                    answered = false;
                    Ext.Msg.alert(lwT('上传失败'), lwT('网络错误，文件没有传到服务端'));
                };
                xhr.upload.onprogress = function (e) {
                    if (e.lengthComputable && pickLabel) {
                        var p = Math.round(e.loaded * 100 / e.total);
                        try {
                            pickLabel.update('<span class="lw-dlg-file-tip">' + lwT('正在上传… ') + p + '%</span>');
                        } catch (err) { }
                    }
                };
                xhr.send(fd);
            };
        }

        function defaultId() {
            var btns = cmd.buttons || [];
            for (var i = 0; i < btns.length; i++)
                if (btns[i]['default']) return btns[i].id;
            return btns.length ? btns[0].id : 1;
        }

        (cmd.buttons || []).forEach(function (b) {
            if (kind === 'openfile') {
                /* 选文件：第一个按钮换成"浏览…"，点了才打开文件选择框 */
                btnCfg.push({
                    text: b['default'] ? accText(b.text || lwT('选择文件…')) : accText(b.text),
                    cls: b['default'] ? 'lw-dlg-default' : '',
                    handler: function () {
                        if (b['default']) fileInput.click();
                        else answer(b.id, '');
                    }
                });
                return;
            }
            btnCfg.push({
                text: accText(b.text),
                cls: b['default'] ? 'lw-dlg-default' : '',
                handler: function () { answer(b.id, currentText()); }
            });
        });

        if (!btnCfg.length) btnCfg.push({ text: 'OK', handler: function () { answer(1, currentText()); } });

        var icon = DLG_ICON[kind];
        var cfg = {
            title: esc(cmd.caption || DLG_TITLE[kind] || lwT('消息')),
            width: 430,
            modal: true,
            closable: true,
            resizable: false,
            closeAction: 'destroy',
            bodyPadding: 18,
            cls: 'lw-dlg-win',
            layout: { type: 'vbox', align: 'stretch' },
            items: bodyItems,
            buttons: btnCfg,
            listeners: {
                close: function () {
                    if (!answered) {
                        answered = true;
                        /* 点右上角关闭 == 按取消键 */
                        dlgPost(cmd.id, escId, '');
                    }
                    if (fileInput && fileInput.parentNode)
                        fileInput.parentNode.removeChild(fileInput);
                    return true;
                }
            }
        };
        if (icon) {
            cfg.title = '<span class="lw-dlg-title-icon ' + icon.cls + '">' + icon.glyph +
                '</span>' + cfg.title;
        }

        win = Ext.create('Ext.window.Window', cfg);
        win.show();
        if (field) {
            try { win.down('textfield').focus(); } catch (e) { }
        }
        return win;
    }

    /* ---------------- 长轮询：接收模态窗体/服务端推送 ---------------- */

    function handleCmd(cmd, tree, resend) {
        if (!cmd) return;
        if (cmd.type === 'modal' && cmd.form) {
            buildForm(cmd.form);
            if (tree) applyPayload(tree);
            Ext.defer(function () {
                var w = S.forms[cmd.form.id];
                if (w) try { w.toFront(); } catch (e) { }
            }, 50);
        } else if (cmd.type === 'show') {
            /* 业务代码 Form.Show：服务端已把窗体加进清单，这里整体协调一次 */
            if (tree) applyPayload(tree);
        } else if (cmd.type === 'refresh') {
            /* 服务端 TTimer 回调后推来的刷新：树随指令一起到，重同步控件状态 */
            if (tree) applyPayload(tree);
        } else if (cmd.type === 'closeform') {
            var w = S.forms[cmd.id];
            if (w) {
                try { extFormHide(cmd.id); } catch (eH) { }
                delete S.forms[cmd.id];
                try { w.close(); w.destroy(); } catch (e) { }
            }
        } else if (cmd.type === 'js') {
            /* TLWForm.RunJS：服务端推一段 JS 在浏览器执行（对标 uniGUI
               UniSession.AddJS）。代码来自服务端业务代码，与组件树同一
               信任层级；失败只记日志，不让一条坏指令拖垮会话 */
            try { (new Function(cmd.code))(); } catch (e) { log('runjs failed', e); }
        } else if (cmd.type === 'dialog') {
            /* ShowMessage / MessageDlg / InputQuery / 文件对话框：
               服务端线程挂起等我们的答复（POST /lw/api/dlg）。
               多页签共享一个会话时，同一条对话框指令每个页签都会收到，
               只让"引起它的那个页签"弹窗：
                 cmd.to = 页签标识   -> 就是发起事件的页签
                 cmd.to 为空         -> 后台线程发起，由主页签兜底
               resend（attach 响应里重发的挂起对话框）不做过滤：能收到它
               的只有发起页签自己刷新后的那一页，旧页签已经不在了 */
            if (!resend) {
                if (S.multiTab && cmd.to && cmd.to !== S.tab) return;
                if (!cmd.to && S.multiTab && !S.primary) return;
            } else {
                cmd.__lwResend = true;
            }
            showServerDialog(cmd);
        } else if (cmd.type === 'mask') {
            /* 会话级遮罩（LWShowScreenMask / LWHideScreenMask） */
            setScreenMask(cmd.show !== false, cmd.text || '');
        } else if (cmd.type === 'msg') {
            Ext.Msg.alert('lazarusWeb', esc(cmd.text || ''));
        } else if (cmd.type === 'toast') {
            /* 轻提示（TLWForm.ShowToast / 登录失败提示）：右上角弹几秒消失，
               不阻塞、不需要用户点确定 */
            Ext.toast({
                html: esc(cmd.text || ''),
                title: cmd.title ? esc(cmd.title) : '',
                width: 280,
                align: 't',
                closable: true
            });
        } else if (cmd.type === 'download') {
            /* 服务端已经把文件登记成一次性令牌，这里只需要让浏览器去取。
               用 <a download> 而不是 location.href：不打断当前页面，
               也不会把 POST 事件的响应流搞乱 */
            var a = document.createElement('a');
            a.href = cmd.url;
            if (cmd.name) a.download = cmd.name;
            a.style.display = 'none';
            document.body.appendChild(a);
            a.click();
            Ext.defer(function () {
                try { document.body.removeChild(a); } catch (e) { }
            }, 100);
        }
    }

    function startPoll() {
        if (!S.sid) { Ext.defer(startPoll, 500); return; }
        /* 长轮询是唯一的推送通道（WebSocket 只管事件请求/响应）。
           带着 after 游标：服务端只回"序号比它新"的第一条，
           所以几个页签共用一个会话时各取各的，谁也不会吃掉别人的指令。 */
        api(BASE + 'lw/api/poll', null, function (resp, err) {
            if (!err && resp) {
                if (resp.gone) {
                    /* 会话被清理（超时/服务重启）：丢掉旧 sid 重新来过 */
                    forgetSid();
                    S.sid = null;
                    S.after = -1;
                    S.pollAlive = false;
                    try { if (S.ws) S.ws.close(); } catch (e) { }
                    S.ws = null;
                    showSplash(lwT('会话已过期，正在重新连接…'));
                    Ext.defer(boot, 800);
                    return;
                }
                if (resp.cmd) handleCmd(resp.cmd, resp.tree);
                if (typeof resp.seq === 'number' && resp.seq > S.after) S.after = resp.seq;
            }
            Ext.defer(startPoll, err ? 1500 : 30);
        }, { params: { sid: S.sid, t: 20000, after: S.after }, timeout: 35000 });
    }

    /* ---------------- WebSocket（优先通道） ---------------- */

    function wsConnect() {
        if (!window.WebSocket || !S.sid) return;
        if (S.wsConnecting) return;   /* 重连防抖：别越积越多 */
        S.wsConnecting = true;
        try {
            var proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
            var ws = new WebSocket(proto + '//' + location.host + BASE + 'lw/ws?sid=' + encodeURIComponent(S.sid));
            var settled = false;
            ws.onopen = function () {
                settled = true;
                S.wsConnecting = false;
                log('websocket connected');
                S.ws = ws;
            };
            ws.onmessage = function (m) {
                var d = null;
                try { d = Ext.decode(m.data, true); } catch (e) { d = null; }
                if (!d) return;
                /* 服务端直推指令（dialog/show/modal/download…，tree 随帧附带） */
                if (d.type) {
                    if (d.ok === undefined || d.ok) handleCmd(d, d.tree);
                    return;
                }
                /* 事件响应 */
                var cb = S.wsCb;
                S.wsCb = null;
                setBusy(false);
                if (cb) cb(d, null);
            };
            ws.onclose = function () {
                S.wsConnecting = false;
                if (S.ws === ws) {
                    S.ws = null;
                    var cb = S.wsCb;
                    S.wsCb = null;
                    if (cb) cb(null, 'ws closed');   /* fire 里会转 HTTP 重发 */
                }
                /* 断线：长轮询兜底 + 定期重试 WS */
                if (S.sid && S.wsWanted) {
                    if (!S.pollAlive) { S.pollAlive = true; startPoll(); }
                    Ext.defer(function () { if (S.wsWanted && !S.ws && !S.wsConnecting) wsConnect(); }, 2000);
                }
            };
            ws.onerror = function () { };
        } catch (e) {
            S.wsConnecting = false;
            log('websocket unavailable', e);
        }
    }

    /* ---------------- 启动 ---------------- */

    var booting = false;

    /* ---- 会话归属：一个页签一个会话（sessionStorage） ----
       sid 存 sessionStorage：关掉这个标签页它就没了，下次打开必须重新登录
       （"关标签页即退出"，与桌面程序"关窗口 = 退出"一致）；刷新还在同一个
       页签里，所以刷新不掉登录。放 cookie 是"浏览器级"共享 —— 关页签不掉、
       放 localStorage 更糟（关浏览器都不掉）。
       多个页签各自独立会话；要跨页签/跨重启保持，页面里设
       localStorage['lw.persist']='1'（"记住我"）。与 lw-alpine.js 同语义。 */
    var SID_KEY = 'lw.sid';         /* sessionStorage 一份；"记住我"额外存 localStorage */
    var PERSIST_KEY = 'lw.persist';

    /* ---- "关过窗口"的墓碑 ----
       浏览器"启动时恢复上次打开的网页"会把 sessionStorage 连同 sid 一起还原，
       于是"关浏览器再打开"又直接进主页面。pagehide 时留个时间戳：刷新（几十
       毫秒后就来）不算关过，隔了 3 秒以上才回来的页签不认旧 sid。 */
    var BYE_KEY = 'lw.bye';
    var BYE_GRACE_MS = 3000;

    /* 墓碑双写到 localStorage（按页签 ID 分开）：浏览器"恢复上次会话"
       时 sessionStorage 可能被**在 pagehide 写入之前**就快照下来 —— 实测
       （2026-11-17，dbaware 用户复现）这种时候墓碑丢了、旧 sid 又被挂回，
       关浏览器再开还是跳过登录。localStorage 不随页签快照走，按 S.tab
       分开存，多个页签互不干扰；"记住我"仍按 persisted() 单独放行。 */
    function byeLsKey() { return BYE_KEY + ':' + (S.tab || 'x'); }

    try {
        window.addEventListener('pagehide', function (ev) {
            if (ev && ev.persisted) return;
            var t = String(Date.now());
            try { sessionStorage.setItem(BYE_KEY, t); } catch (e) { }
            try { localStorage.setItem(byeLsKey(), t); } catch (e) { }
            /* 审计：页签离开通知服务端摘除挂接（多页签判定才能回落）。
               sendBeacon 在卸载阶段仍能发出 POST；服务端按 pg 识别，
               刷新前旧页迟到的信标会被忽略（新页 attach 已更新 pg） */
            try {
                if (S.sid && S.tab && navigator.sendBeacon) {
                    navigator.sendBeacon(BASE + 'lw/api/detach?sid=' +
                        encodeURIComponent(S.sid) + '&tab=' +
                        encodeURIComponent(S.tab) + '&pg=' +
                        encodeURIComponent(S.pg), '');
                }
            } catch (e2) { }
        });
    } catch (e) { }

    function tabWasClosed() {
        var t = 0;
        try {
            t = parseInt(sessionStorage.getItem(BYE_KEY) || '0', 10) || 0;
            sessionStorage.removeItem(BYE_KEY);
        } catch (e) { }
        /* localStorage 那份是双写的另一半：即使页签快照不带墓碑也能判出
           "中间关过窗口"。取两份里较新的时刻，读完即删。 */
        try {
            var lt = parseInt(localStorage.getItem(byeLsKey()) || '0', 10) || 0;
            if (lt > t) t = lt;
            localStorage.removeItem(byeLsKey());
        } catch (e) { }
        if (!t) return false;
        /* 用 performance.timeOrigin（本次导航开始的时刻）而不是 Date.now()：
           差的只是"上次卸载 -> 这次导航开始"的空档，页面本身加载多久不算进来，
           所以服务器慢、页面重也不至于把刷新误判成"关过窗口" */
        var navStart = (window.performance && performance.timeOrigin)
            ? performance.timeOrigin : Date.now();
        return (navStart - t) > BYE_GRACE_MS;
    }

    function persisted() {
        try { return localStorage.getItem(PERSIST_KEY) === '1'; } catch (e) { return false; }
    }

    /* 清掉老版本遗留的会话 cookie：留着会让"关页签即退出"失效 */
    function dropLegacySidCookie() {
        try {
            var name = 'lw_sid_' + (location.port ||
                (location.protocol === 'https:' ? '443' : '80'));
            document.cookie = name + '=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT; SameSite=Lax';
        } catch (e) { }
    }

    function rememberSid(sid) {
        if (!sid) return;
        try { sessionStorage.setItem(SID_KEY, sid); } catch (e) { }
        try { if (persisted()) localStorage.setItem(SID_KEY, sid); } catch (e) { }
    }

    function forgetSid() {
        try { sessionStorage.removeItem(SID_KEY); } catch (e) { }
        try { localStorage.removeItem(SID_KEY); } catch (e) { }
    }

    function savedSid() {
        /* 墓碑先吃掉，别留到下次 */
        var closed = tabWasClosed();
        /* ?fresh=1 强制开新会话（调试/多人共用一个浏览器时用） */
        if (/[?&]fresh=1/.test(location.search)) return '';
        try {
            var sid = sessionStorage.getItem(SID_KEY);
            if (sid && closed) {   /* 被浏览器还原的旧页签：这份 sid 作废 */
                sessionStorage.removeItem(SID_KEY);
                sid = '';
            }
            if (sid) return sid;
        } catch (e) { }
        if (!persisted()) return '';
        try { return localStorage.getItem(SID_KEY) || ''; } catch (e) { return ''; }
    }

    function newTabId() {
        return 't' + Math.random().toString(36).slice(2, 10) + Date.now().toString(36);
    }

    /* 会话就绪后的收尾：起长轮询 + 连 WebSocket */
    function startChannels() {
        /* ?nopoll=1 用于截图/调试：不建立长轮询，页面可以正常"加载完成" */
        if (/[?&]nopoll=1/.test(location.search)) return;
        if (!S.pollAlive) { S.pollAlive = true; startPoll(); }
        /* WebSocket 只传事件：连上后事件走 WS 帧，长轮询继续负责推送 */
        S.wsWanted = true;
        wsConnect();
    }

    function newSession(cfg) {
        api(BASE + 'lw/api/session', { form: cfg.form || '', tab: S.tab || '', pg: S.pg }, function (resp, err) {
            booting = false;
            if (err || !resp || !resp.ok) {
                showSplash(lwT('无法创建会话：') + (err || (resp && resp.err) || lwT('未知错误')));
                return;
            }
            S.sid = resp.sid;
            S.primary = true;
            S.multiTab = false;
            S.after = (typeof resp.seq === 'number') ? resp.seq : -1;
            rememberSid(resp.sid);
            applyPayload(resp);
            startChannels();
        });
    }

    function attachSession(sid, cfg) {
        api(BASE + 'lw/api/attach', null, function (resp, err) {
            booting = false;
            if (err || !resp || !resp.ok) {
                /* 会话过期 / 服务重启：清掉旧 sid，老老实实新建 */
                forgetSid();
                newSession(cfg);
                return;
            }
            if (resp.forms && resp.forms.length === 0) {
                /* 会话还活着但窗体已全部关闭（点过"退出"后刷新本页）：
                   这条会话已经结束，空载荷渲染出来就是一张白纸 ——
                   清掉旧 sid，开新会话重新进入 */
                forgetSid();
                newSession(cfg);
                return;
            }
            S.sid = resp.sid;
            S.primary = false;
            S.multiTab = true;
            S.after = (typeof resp.seq === 'number') ? resp.seq : -1;
            rememberSid(resp.sid);
            applyPayload(resp);
            /* 挂起中的对话框（页签刷新前的模态弹窗）：attach 响应带回重发。
               resend=true 绕过页签归属过滤 —— 旧页签已经死了，这页就是它。 */
            if (resp.cmd) { try { handleCmd(resp.cmd, null, true); } catch (e) { log('resend cmd failed', e); } }
            log('attached to session', resp.sid);
            startChannels();
        }, { params: { sid: sid, tab: S.tab || '', pg: S.pg }, timeout: 20000 });
    }

    function boot() {
        if (booting) return;
        booting = true;
        var cfg = window.LW_CFG || {};
        dropLegacySidCookie();
        /* 页签标识存 sessionStorage：刷新后还是同一个"页签"（挂起对话框
           的 cmd.to 才能对上），新开标签页自然是新标识 */
        if (!S.tab) {
            try { S.tab = sessionStorage.getItem('lw.tab') || ''; } catch (e) { }
            if (!S.tab) S.tab = newTabId();
            try { sessionStorage.setItem('lw.tab', S.tab); } catch (e) { }
        }
        var sid = savedSid();
        if (sid) { attachSession(sid, cfg); return; }
        newSession(cfg);
    }

    return {
        start: function (cfg) {
            window.LW_CFG = cfg || {};
            Ext.onReady(function () {
                initHintTips();
                showSplash(lwT('正在创建服务端会话…'));
                boot();
            });
        },
        reload: function () { boot(); },
        sid: function () { return S.sid; }
    };
})();
