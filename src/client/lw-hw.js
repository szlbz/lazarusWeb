/*!
 * lazarusWeb :: lw-hw.js —— 浏览器本地硬件通道
 * SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176
 * ------------------------------------------------------------------
 * 配合 src/core/lwhardware.pas（TLWHardware 控件）。浏览器侧只管三件事：
 *
 *   1. 能力探测：secure / hid / serial / usb / camera 有没有、为什么没有；
 *   2. 通道实现：T0 键盘模拟、T1 WebHID、T2 WebSerial、T4 WebUSB，
 *      设备型号未知也不写厂商代码 —— 报文怎么发、怎么读、字段在第几字节
 *      全由 profile（JSON）声明，这里只有解释器；
 *   3. 抓包学习：录一段真实报文，生成 profile 草稿。
 *
 * 上行：所有结果（含错误）都走标准事件通道 ev=OnData，val 是 JSON 串：
 *   { kind, device, state, raw, fields, error, ts }
 * 服务端 lwhardware 的值回写器把它拆成 Fields / Data / Raw / LastError，
 * 然后触发 OnData。没有自建轮询/WebSocket 协议，增量协调照旧。
 *
 * 硬性约束（写在代码里，也在界面上显示）：
 *   · WebHID / WebSerial / WebUSB 只在**安全上下文**（https 或 localhost）
 *     且 Chromium 系浏览器里有；别的浏览器不报错，只是这些层不可用，
 *     T0 键盘模拟与 TLWCamera 照常工作 —— 这就是"不指定浏览器"的落地方式；
 *   · requestDevice 必须由**用户手势**触发，所以连接按钮由本文件渲染，
 *     服务端 RunJS 里调 open() 会被浏览器拒绝（SecurityError）。
 */
(function (W, D) {
    'use strict';

    var VER = '1.1.0';
    var HOOK = '__lwHW';          /* 渲染层注入的桥：fireById / sid / renderer */
    var M = {};                   /* id -> state */
    var KB = null;                /* 全局键盘缓冲（同一时刻只有一组监听） */
    var SCAN_TIMER = null;
    var BR = {};                  /* 本地桥探测缓存：base -> {ok,devices,err,at} */

    /* ---------------- 基础工具 ---------------- */

    function logw(a, b) {
        try { if (W.console && console.warn) console.warn('[lw-hw]', a, b || ''); } catch (e) { }
    }

    function esc(s) {
        return String(s == null ? '' : s)
            .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
    }

    function parseJSON(s) {
        if (!s) return null;
        try { return JSON.parse(s); } catch (e) { return null; }
    }

    function hex2(n) {
        var h = (n | 0).toString(16);
        return h.length < 2 ? '0' + h : h;
    }

    function hexOf(buf, len) {
        if (!buf) return '';
        var n = (len == null) ? buf.length : Math.min(len, buf.length), out = [];
        for (var i = 0; i < n; i++) out.push(hex2(buf[i]));
        return out.join(' ');
    }

    function bytesOf(hex) {
        var s = String(hex || '').replace(/[^0-9a-fA-F]/g, ''), n = s.length >> 1, out = [];
        for (var i = 0; i < n; i++) out.push(parseInt(s.substr(i * 2, 2), 16));
        return out;
    }

    /* 字节 -> 文本。encoding 默认 latin1（等于按字节取 ASCII）；
       profile 里写 "gbk" 时用 TextDecoder（Chromium/Firefox 都带，
       Safari 老版本不支持 gbk，失败就退回 latin1，不抛异常） */
    function txtOf(bytes, off, len, encoding) {
        var a = [], i, end;
        off = off | 0;
        end = (len == null) ? bytes.length : Math.min(bytes.length, off + (len | 0));
        for (i = off; i < end; i++) a.push(bytes[i]);
        var raw = '';
        for (i = 0; i < a.length; i++) raw += String.fromCharCode(a[i]);
        if (encoding && encoding !== 'latin1' && encoding !== 'ascii' && W.TextDecoder) {
            try {
                var u = new Uint8Array(a.length);
                for (i = 0; i < a.length; i++) u[i] = a[i];
                return new W.TextDecoder(encoding).decode(u);
            } catch (e) { }
        }
        return raw;
    }

    function trimBoth(s, chars) {
        if (!chars) return s;
        var i = 0, j = s.length - 1;
        while (i <= j && chars.indexOf(s.charAt(i)) >= 0) i++;
        while (j >= i && chars.indexOf(s.charAt(j)) >= 0) j--;
        return s.substring(i, j + 1);
    }

    function nowISO() {
        try { return new Date().toISOString(); } catch (e) { return ''; }
    }

    function browserName() {
        var ua = navigator.userAgent || '';
        if (/Edg\//.test(ua)) return 'Edge';
        if (/OPR\//.test(ua)) return 'Opera';
        if (/QQBrowser\//.test(ua)) return 'QQ 浏览器';
        if (/360SE|360EE/.test(ua)) return '360 浏览器';
        if (/Firefox\//.test(ua)) return 'Firefox';
        if (/Chrome\//.test(ua)) return 'Chrome';
        if (/Safari\//.test(ua)) return 'Safari';
        return '未知';
    }

    /* ---------------- 能力探测 ---------------- */

    function probe() {
        var secure = (W.isSecureContext === true);
        var hid = !!navigator.hid, ser = !!navigator.serial, usb = !!navigator.usb;
        var cam = !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia);
        var need = '需要 https（或 localhost）+ Chromium 系浏览器';
        var tiers = [
            { id: 'T0', name: '键盘模拟', ok: true, why: '任何浏览器都可用，http 也行' },
            { id: 'T1', name: 'WebHID', ok: hid && secure, why: hid ? (secure ? '' : '当前不是安全上下文（' + location.protocol + '//' + location.host + '）') : need },
            { id: 'T2', name: 'WebSerial', ok: ser && secure, why: ser ? (secure ? '' : '当前不是安全上下文') : need },
            { id: 'T4', name: 'WebUSB', ok: usb && secure, why: usb ? (secure ? '' : '当前不是安全上下文') : need },
            { id: 'T3', name: '摄像头取景', ok: !!cam, why: cam ? '' : '此浏览器不支持 getUserMedia（TLWCamera 仍有系统相机兜底）' },
            { id: 'T5', name: '本地硬件桥', ok: !!(BR[defaultBridge()] && BR[defaultBridge()].ok),
              why: (function () {
                  var b = BR[defaultBridge()];
                  if (!b) return '检测中…（需先在本机启动 hwbridge.exe）';
                  return b.ok ? (b.base.replace(/^https?:\/\//, '') + ' · ' + b.devices.length + ' 个设备') : b.err;
              })() }
        ];
        return {
            version: VER,
            secure: secure,
            origin: location.protocol + '//' + location.host,
            browser: browserName(),
            ua: navigator.userAgent || '',
            hid: hid, serial: ser, usb: usb, camera: cam, keyboard: true,
            tiers: tiers
        };
    }

    /* ---------------- 上行（结果与错误） ---------------- */

    function payloadOf(st, state, extra) {
        var p = {
            kind: st.kind,
            device: st.device || '',
            state: state,
            raw: st.raw || '',
            fields: st.fields || {},
            error: st.error || '',
            ts: nowISO()
        };
        if (extra) for (var k in extra) if (extra.hasOwnProperty(k)) p[k] = extra[k];
        return p;
    }

    function emit(st, state) {
        var p = payloadOf(st, state);
        st.count = (st.count || 0) + 1;
        st.last = p;
        var hook = W[HOOK];
        if (hook && hook.fireById) {
            try { hook.fireById(st.id, 'OnData', { val: JSON.stringify(p) }); }
            catch (e) { logw('fire failed', e); }
        }
        if (typeof st.onData === 'function') {
            try { st.onData(p); } catch (e2) { logw('onData failed', e2); }
        }
        /* 按钮文案跟着连接状态走：同一页面挂多个通道时，
           两个按钮都写"连接设备"分不清谁连上了 */
        if (state === 'connected' || state === 'closed' || state === 'error') syncToggle(st);
    }

    function syncToggle(st) {
        var tg = st.bar && st.bar.querySelector('[data-hw-act=toggle]');
        if (!tg) return;
        tg.textContent = st.open ? '断开' : (st.cap || '连接设备');
    }

    function emitError(st, msg) {
        st.error = String(msg || '未知错误');
        setStatus(st, st.error, true);
        emit(st, 'error');
    }

    function readableError(e, tier) {
        var n = (e && e.name) || '', m = (e && e.message) || String(e || '');
        if (n === 'TypeError') return '访问本机桥失败（' + m + '）：三种常见原因 —— 桥没启动/端口不对；'
            + 'https 页面被浏览器拦了回环请求（Firefox/Safari 较严格）；跨域被挡（检查 allowOrigins）';
        if (n === 'AbortError') return '超时：桥没有在预期时间内应答（' + m + '）';
        if (n === 'SecurityError') return '浏览器拒绝：' + (tier || '该 API') + ' 需要 https 且由点击触发（' + m + '）';
        if (n === 'NotAllowedError') return '用户取消或权限被拒：' + m;
        if (n === 'NotFoundError') return '没有匹配的设备：' + m;
        if (n === 'NetworkError') return '设备被占用或驱动异常（有的读卡器被厂商服务独占）：' + m;
        if (n === 'InvalidStateError') return '设备状态异常，请拔插后重试：' + m;
        return m || n || '未知错误';
    }

    /* ---------------- 界面（一个按钮行，随控件节点渲染） ---------------- */

    function setStatus(st, txt, bad) {
        st.status = txt;
        if (!st.bar) return;
        var el = st.bar.querySelector('.lw-hw-st');
        if (!el) return;
        el.textContent = txt;
        el.style.color = bad ? 'var(--lw-danger, #c0392b)' : 'var(--lw-fg3b, #5b6b7b)';
    }

    /* 能力面板：把探测结果画进页面上任一 [data-lw-probe] 元素。
       演示程序用它，业务页面也可以自己放一个 —— 比让服务端猜浏览器能力可靠。 */
    function renderProbe(el) {
        var p = probe(), rows = [];
        for (var i = 0; i < p.tiers.length; i++) {
            var t = p.tiers[i];
            rows.push('<tr data-lw-tier="' + esc(t.id) + '"><td style="padding:2px 10px 2px 0;white-space:nowrap">' + esc(t.id) + '</td>' +
                '<td style="padding:2px 10px 2px 0;white-space:nowrap">' + esc(t.name) + '</td>' +
                '<td style="padding:2px 10px 2px 0;white-space:nowrap;color:' +
                (t.ok ? 'var(--lw-ok,#2e7d32)' : 'var(--lw-danger,#c0392b)') + '">' +
                (t.ok ? '可用' : '不可用') + '</td>' +
                '<td style="padding:2px 0;color:var(--lw-fg3b,#5b6b7b)">' + esc(t.why || '') + '</td></tr>');
        }
        el.innerHTML = '<div style="font-size:12px;line-height:1.7">' +
            '<div>浏览器 <b>' + esc(p.browser) + '</b> · 来源 ' + esc(p.origin) +
            ' · 安全上下文 ' + (p.secure ? '是' : '<b>否</b>') + '</div>' +
            '<div style="color:var(--lw-fg3b,#5b6b7b)">HID / Serial / USB 三条都要求 https（或 localhost）' +
            '且 Chromium 系；键盘模拟与摄像头不受安全上下文限制。</div>' +
            '<table style="border-collapse:collapse;margin-top:4px">' + rows.join('') + '</table></div>';
        /* T5 是异步探测：先按缓存画一行"检测中"，探测回来再就地改这一行 */
        probeBridge(defaultBridge(), false).then(function (b) {
            var row = el.querySelector('[data-lw-tier=T5]');
            if (!row) return;
            var td = row.querySelectorAll('td');
            if (td.length < 4) return;
            td[2].textContent = b.ok ? '可用' : '不可用';
            td[2].style.color = b.ok ? 'var(--lw-ok,#2e7d32)' : 'var(--lw-danger,#c0392b)';
            td[3].textContent = b.ok
                ? (b.base.replace(/^https?:\/\//, '') + ' · ' + b.devices.length + ' 个设备')
                : (b.err || '');
        });
    }

    function markup(node) {
        /* 由渲染层调用：返回控件节点的内部标记。连接/录制按钮放在这里，
           不是画面装饰 —— requestDevice 必须落在用户手势里，服务端 RunJS
           触发的调用会被浏览器直接拒绝。 */
        var prof = (typeof node.prof === 'string') ? node.prof : '';
        var kind = node.hwkind || 'auto';
        return '<div class="lw-hw-bar" data-hw-id="' + esc(node.id) + '"' +
            ' data-hw-kind="' + esc(kind) + '"' +
            ' data-hw-auto="' + (node.autostart === false ? '0' : '1') + '"' +
            ' data-hw-prof="' + esc(prof) + '"' +
            ' data-hw-cap="' + esc(node.caption || '') + '"' +
            ' style="display:flex;align-items:center;gap:6px;height:100%;font-size:12px;overflow:hidden">' +
            '<button type="button" class="lw-btn lw-hw-btn" data-hw-act="toggle" ' +
            'style="flex:0 0 auto;height:22px;padding:0 8px;font-size:12px">连接设备</button>' +
            '<button type="button" class="lw-btn lw-hw-btn" data-hw-act="run" ' +
            'style="flex:0 0 auto;height:22px;padding:0 8px;font-size:12px;display:none">读取一次</button>' +
            '<button type="button" class="lw-btn lw-hw-btn" data-hw-act="learn" ' +
            'style="flex:0 0 auto;height:22px;padding:0 8px;font-size:12px;display:none">录制</button>' +
            '<span class="lw-hw-st" style="flex:1 1 auto;overflow:hidden;text-overflow:ellipsis;' +
            'white-space:nowrap;color:var(--lw-fg3b,#5b6b7b)"></span></div>';
    }

    /* ---------------- profile 解释器 ---------------- */

    function profOf(st) {
        if (st.profile) return st.profile;
        return null;
    }

    function effectiveKind(st) {
        if (st.kind && st.kind !== 'auto') return st.kind;
        var p = profOf(st);
        return (p && p.kind) ? String(p.kind) : 'keyboard';
    }

    /* 从一段字节/文本里按 profile.fields 抠字段。
       字段声明：
         { "name":"cardNo", "source":"text", "regex":"^(\\w+)$", "group":1 }
         { "name":"name",   "offset":4, "len":8, "encoding":"gbk", "trim":" 0" } */
    function decodeProfile(profile, bytes, text) {
        var out = {}, fields = (profile && profile.fields) || [];
        for (var i = 0; i < fields.length; i++) {
            var f = fields[i] || {};
            if (!f.name) continue;
            var v = '';
            if (f.source === 'text' || (f.regex && text)) {
                v = String(text == null ? '' : text);
                if (f.regex) {
                    try {
                        var re = new RegExp(f.regex, 'i');
                        var m = re.exec(v);
                        if (m) v = (m[f.group || 1] != null) ? m[f.group || 1] : m[0];
                        else v = '';
                    } catch (e) { v = ''; }
                }
            } else {
                v = txtOf(bytes || [], f.offset || 0, (f.len == null ? null : f.len), f.encoding);
            }
            out[f.name] = trimBoth(v, f.trim || '');
        }
        if (profile && profile.fields) return out;
        /* 没有 fields 声明：把整段文本作为 cardNo，业务至少拿得到东西 */
        if (text) out.cardNo = String(text);
        return out;
    }

    function armRead(st, step) {
        st.expect = {
            until: step.until ? bytesOf(step.until)[0] : null,
            minBytes: step.minBytes || 0,
            timeoutMs: step.timeoutMs || 800
        };
        st.buf = [];
        if (st.expectTimer) { clearTimeout(st.expectTimer); st.expectTimer = null; }
        st.expectTimer = setTimeout(function () {
            st.expectTimer = null;
            if (!st.buf.length) {
                st.expect = null;
                setStatus(st, '已连接（' + st.device + '），等待设备上报', false);
                return;
            }
            finishFrame(st);
        }, st.expect.timeoutMs);
    }

    /* 把累积的字节当一帧解析并上报 */
    function finishFrame(st, textOverride) {
        var profile = profOf(st) || {};
        var bytes = st.buf || [];
        var text = (textOverride != null) ? textOverride : txtOf(bytes, 0, null, 'latin1');
        st.raw = bytes.length ? hexOf(bytes) : '';
        st.fields = decodeProfile(profile, bytes, text);
        st.expect = null;
        st.buf = [];
        if (st.expectTimer) { clearTimeout(st.expectTimer); st.expectTimer = null; }
        if (st.learning) {
            st.learn.push({ t: Date.now(), dir: 'in', hex: st.raw, text: text });
            setStatus(st, '录制中：已录 ' + st.learn.length + ' 帧', false);
            return;
        }
        emit(st, 'frame');
        setStatus(st, '已连接（' + st.device + '）· 收到 ' + (st.count || 1) + ' 帧', false);
    }

    function feedBytes(st, bytes) {
        if (!bytes || !bytes.length) return;
        st.buf = (st.buf || []).concat(bytes);
        var ex = st.expect;
        if (st.learning) {
            /* 学习模式：不按 profile 切帧，按 idle 超时整段收 */
            if (st.learnTimer) clearTimeout(st.learnTimer);
            st.learnTimer = setTimeout(function () { finishFrame(st); }, 60);
            return;
        }
        if (!ex) {
            /* 无 expectation（被动上报型设备）：短去抖后整段当一帧 */
            if (st.idleTimer) clearTimeout(st.idleTimer);
            st.idleTimer = setTimeout(function () { finishFrame(st); }, (profOf(st) && profOf(st).coalesceMs) || 80);
            return;
        }
        var done = false;
        if (ex.until != null) {
            for (var i = 0; i < st.buf.length; i++) if (st.buf[i] === ex.until) { done = true; break; }
        }
        if (!done && ex.minBytes && st.buf.length >= ex.minBytes && ex.until == null) done = true;
        if (done) finishFrame(st);
    }

    function writeHex(st, hex, reportId) {
        var bytes = bytesOf(hex);
        if (st.kind === 'hid' && st.dev && st.dev.sendReport) {
            return st.dev.sendReport(reportId || 0, new Uint8Array(bytes));
        }
        if (st.kind === 'serial' && st.writer) {
            return st.writer.write(new Uint8Array(bytes));
        }
        if (st.kind === 'usb' && st.dev) {
            /* WebUSB 的报文端点由 profile 声明，缺省 OUT 端点 1 */
            var p = profOf(st) || {};
            return st.dev.transferOut(p.outEndpoint || 1, new Uint8Array(bytes));
        }
        return Promise.resolve();
    }

    function runSteps(st) {
        var p = profOf(st) || {};
        var steps = p.steps || [];
        var i = 0;
        function next() {
            if (i >= steps.length || !st.open) return;
            var s = steps[i++] || {};
            if (s.op === 'write') {
                Promise.resolve(writeHex(st, s.hex, s.reportId)).then(next, function (e) {
                    setStatus(st, '写入失败：' + readableError(e), true);
                });
            } else if (s.op === 'sleep') {
                setTimeout(next, s.ms || 50);
            } else if (s.op === 'read') {
                armRead(st, s);
                setStatus(st, '已连接（' + st.device + '），等待应答…', false);
            } else {
                next();
            }
        }
        next();
    }

    /* ---------------- T1 WebHID ---------------- */

    function hidMatch(list, filters) {
        if (!list || !list.length) return null;
        if (!filters || !filters.length) return list[0];
        for (var i = 0; i < list.length; i++) {
            for (var j = 0; j < filters.length; j++) {
                var f = filters[j] || {};
                var ok = true;
                if (f.vendorId != null && list[i].vendorId !== f.vendorId) ok = false;
                if (f.productId != null && list[i].productId !== f.productId) ok = false;
                if (f.usagePage != null && list[i].collections && list[i].collections.length) {
                    var hit = false;
                    for (var c = 0; c < list[i].collections.length; c++)
                        if (list[i].collections[c].usagePage === f.usagePage) hit = true;
                    if (!hit) ok = false;
                }
                if (ok) return list[i];
            }
        }
        return null;
    }

    function openHID(st) {
        if (!navigator.hid) return Promise.reject(new Error('此浏览器没有 WebHID（需 Chromium 系 + https）'));
        if (!W.isSecureContext) return Promise.reject(new Error('WebHID 需要安全上下文：请用 https 或 localhost 打开'));
        var filters = (profOf(st) && profOf(st).filters) || [];
        return navigator.hid.getDevices().then(function (granted) {
            var dev = st.dev || hidMatch(granted, filters);
            if (dev) return dev;
            return navigator.hid.requestDevice({ filters: filters }).then(function (list) {
                if (!list || !list.length) throw new Error('未选择设备');
                return list[0];
            });
        }).then(function (dev) {
            st.dev = dev;
            st.device = (dev.productName || 'HID 设备') + ' (' + hex2(dev.vendorId >> 8) + hex2(dev.vendorId & 255) +
                ':' + hex2(dev.productId >> 8) + hex2(dev.productId & 255) + ')';
            st.open = true;
            if (dev.opened) return null;
            return dev.open();
        }).then(function () {
            st.onReport = function (e) {
                if (!st.open) return;
                var data = new Uint8Array(e.data.buffer);
                feedBytes(st, Array.prototype.slice.call(data, 0, e.data.byteLength));
            };
            st.dev.addEventListener('inputreport', st.onReport);
            /* 拔出设备：HID 的 disconnect 事件在 navigator.hid 上（不是 device） */
            st.onGone = function (ev) {
                if (!st.open) return;
                if (ev && ev.device && st.dev && ev.device !== st.dev) return;
                st.open = false;
                emitError(st, '设备已断开：' + st.device);
                close(st.id, true);
            };
            if (navigator.hid.addEventListener) navigator.hid.addEventListener('disconnect', st.onGone);
            setStatus(st, '已连接（' + st.device + '）', false);
            emit(st, 'connected');
            runSteps(st);
        });
    }

    /* ---------------- T2 WebSerial ---------------- */

    function serialOpts(p) {
        return {
            baudRate: (p && p.baud) || 9600,
            dataBits: (p && p.dataBits) || 8,
            stopBits: (p && p.stopBits) || 1,
            parity: (p && p.parity) || 'none',
            flowControl: (p && p.flowControl) || 'none',
            bufferSize: 255
        };
    }

    function openSerial(st) {
        if (!navigator.serial) return Promise.reject(new Error('此浏览器没有 WebSerial（需 Chromium 系 + https）'));
        if (!W.isSecureContext) return Promise.reject(new Error('WebSerial 需要安全上下文：请用 https 或 localhost 打开'));
        var p = profOf(st) || {};
        var filters = p.filters || [];
        var portP;
        if (st.port) portP = Promise.resolve(st.port);
        else portP = navigator.serial.requestPort({ filters: filters }).then(function (port) {
            if (!port) throw new Error('未选择串口');
            return port;
        });
        return portP.then(function (port) {
            st.port = port;
            st.device = '串口 ' + ((port.getInfo && port.getInfo().usbVendorId) ?
                hex2(port.getInfo().usbVendorId >> 8) + hex2(port.getInfo().usbVendorId & 255) : '') +
                ' @' + serialOpts(p).baudRate;
            st.open = true;
            return port.open(serialOpts(p));
        }).then(function () {
            st.writer = st.port.writable.getWriter();
            st.reader = st.port.readable.getReader();
            st.onSerialRead = function () {
                st.reader.read().then(function (r) {
                    if (!st.open) return;
                    if (r.done) return;
                    feedBytes(st, Array.prototype.slice.call(r.value));
                    st.onSerialRead();
                }).catch(function (e) { if (st.open) setStatus(st, '串口读失败：' + readableError(e), true); });
            };
            setStatus(st, '已连接（' + st.device + '）', false);
            emit(st, 'connected');
            st.onSerialRead();
            runSteps(st);
        });
    }

    /* ---------------- T4 WebUSB（兜底，需 WinUSB 重绑定） ---------------- */

    function openUSB(st) {
        if (!navigator.usb) return Promise.reject(new Error('此浏览器没有 WebUSB（需 Chromium 系 + https）'));
        if (!W.isSecureContext) return Promise.reject(new Error('WebUSB 需要安全上下文：请用 https 或 localhost 打开'));
        var p = profOf(st) || {};
        return navigator.usb.requestDevice({ filters: p.filters || [] }).then(function (dev) {
            if (!dev) throw new Error('未选择设备');
            st.dev = dev;
            st.device = (dev.productName || 'USB 设备') + ' (' + hex2(dev.vendorId >> 8) + hex2(dev.vendorId & 255) +
                ':' + hex2(dev.productId >> 8) + hex2(dev.productId & 255) + ')';
            return dev.open();
        }).then(function () {
            var dev = st.dev;
            st.open = true;
            return (dev.configuration ? Promise.resolve() : dev.selectConfiguration(1)).then(function () {
                var iface = dev.configuration.interfaces[(profOf(st) || {}).interface || 0];
                return dev.claimInterface(iface.interfaceNumber).then(function () {
                    st.iface = iface;
                    st.onUsbPoll = function () {
                        dev.transferIn((profOf(st) || {}).inEndpoint || 1, 64).then(function (r) {
                            if (!st.open) return;
                            if (r && r.data && r.data.byteLength) feedBytes(st, Array.prototype.slice.call(new Uint8Array(r.data.buffer)));
                            st.onUsbPoll();
                        }).catch(function (e) { if (st.open) setStatus(st, 'USB 读取中断：' + readableError(e), true); });
                    };
                    setStatus(st, '已连接（' + st.device + '）', false);
                    emit(st, 'connected');
                    st.onUsbPoll();
                    runSteps(st);
                });
            });
        });
    }

    /* ---------------- T5 本地硬件桥（客户机上的 hwbridge.exe） ----------------
       页面 -> http://127.0.0.1:8737 -> 桥 -> 厂商 DLL。
       浏览器拿不到的能力都在这条路上：二代证 SAM 解密、OCR、厂商 SDK。
       探测失败（桥没启动）只把 T5 标成不可用，绝不报错，其余通道照常。

       与浏览器策略相关的注意点（Chrome 142 起变了，见下面的 lnaState）：
         · "公网页面 -> 回环地址"不再靠 PNA 预检头放行，而是**权限门控**：
           要 loopback-network 权限，浏览器弹一次提示、用户允许，请求才发得出去；
         · 页面自己就在 127.0.0.1 / localhost 时两端口同级，不触发检查；
         · http 页面（非安全上下文）权限一律拒绝，连提示都没有 —— 这是"突然
           全挂"最常见的根因，错误信息必须说清，而不是留一句"连不上桥"；
         · Firefox/Safari 对 https 页面里的 http 子资源更保守，可能直接拦掉，
           表现是 fetch 抛 TypeError —— 这里给一句人话，而不是白屏。 */

    function defaultBridge() {
        var m = D.querySelector('meta[name="lw-bridge"]');
        var b = (m && m.getAttribute('content')) || W.__lwBridgeBase || 'http://127.0.0.1:8737';
        return String(b).replace(/\/+$/, '');
    }

    function bridgeBaseOf(st) {
        var p = profOf(st) || {};
        var b = String(p.bridge || '');
        return (b ? b : defaultBridge()).replace(/\/+$/, '');
    }

    function fetchJSON(url, opt, timeoutMs) {
        var ctl = (typeof AbortController !== 'undefined') ? new AbortController() : null;
        var t = null, o = opt || {};
        if (ctl) {
            o.signal = ctl.signal;
            t = setTimeout(function () { try { ctl.abort(); } catch (e) { } }, timeoutMs || 2000);
        }
        return fetch(url, o).then(function (r) {
            return r.text().then(function (txt) {
                var j = null;
                try { j = JSON.parse(txt); } catch (e) { j = null; }
                if (t) clearTimeout(t);
                return { status: r.status, json: j, text: txt };
            });
        }, function (e) {
            if (t) clearTimeout(t);
            throw e;
        });
    }

    /* ---------- LNA：Chromium 的本地网络访问权限（Chrome 142 起默认强制） ----------
       只拦"较公开地址空间跨进较私密地址空间"：public -> loopback 要权限；
       页面自己在 127.0.0.1/localhost 时同级，不查。权限名 145+ 是
       loopback-network，145 之前是 local-network-access（旧名仍在，作别名）。
       PNA 的 Access-Control-Request/Allow-Private-Network 从未真正强制、已废弃；
       桥继续发 Allow 头无害，但能否发请求只看权限，不看桥的响应头。 */
    var LNA_NAMES = ['loopback-network', 'local-network-access'];

    function pageIsLoopback() {
        var h = String(location.hostname || '').toLowerCase();
        return (h === '127.0.0.1' || h === 'localhost' || h === '::1' || h === '[::1]');
    }

    /* 'same-space' 同级不检查 | 'granted' 已允许 | 'prompt' 待授权
       'denied' 已拒绝 | 'insecure' http 页面（权限一律拒绝）| 'na' 浏览器没这个权限 */
    function lnaState() {
        if (pageIsLoopback()) return Promise.resolve('same-space');
        if (W.isSecureContext !== true) return Promise.resolve('insecure');
        var P = navigator.permissions;
        if (!P || !P.query) return Promise.resolve('na');
        return lnaQuery(P, 0);
    }

    function lnaQuery(P, i) {
        if (i >= LNA_NAMES.length) return Promise.resolve('na');
        var q = null;
        try { q = P.query({ name: LNA_NAMES[i] }); } catch (e) { q = null; }
        if (!q || typeof q.then !== 'function') return lnaQuery(P, i + 1);
        return q.then(function (s) {
            var v = (s && s.state) || 'prompt';
            return (v === 'granted' || v === 'denied') ? v : 'prompt';
        }, function () { return lnaQuery(P, i + 1); });
    }

    /* 不管页面自己落在哪个地址空间，直接问权限态 —— 用于"请求已经失败"之后
       回头定性：是权限被拒，还是桥没启动。 */
    function lnaAsk() {
        var P = navigator.permissions;
        if (!P || !P.query) return Promise.resolve('na');
        return lnaQuery(P, 0);
    }

    function lnaText(k) {
        if (k === 'prompt')
            return '待授权：点「读取一次」并在提示里允许访问本机设备（仅第一次）';
        if (k === 'insecure')
            return '当前页面不是安全上下文：Chrome 对 http 页面一律拒绝回环权限，' +
                   '连提示都不给。改用 https 或 localhost 打开本页';
        if (k === 'denied')
            return '浏览器已拒绝本页访问回环地址：在站点设置里把「回环网络 / 本地网络」' +
                   '改为允许后刷新';
        return '';
    }

    /* 探测桥。顺序很关键：先问权限，再决定要不要真的发请求 ——
       权限还是 prompt 时在页面加载阶段直接 fetch 会被判失败，还会平白弹一次窗，
       所以那种情况只回报"待授权"，真正打请求留给"读取一次"那个点击手势。 */
    function probeBridge(base, force) {
        var c = BR[base];
        if (!force && c && (Date.now() - (c.at || 0)) < 5000) return Promise.resolve(c);
        return lnaState().then(function (perm) {
            if (perm === 'insecure' || perm === 'denied' || perm === 'prompt') {
                c = {
                    ok: false, base: base, at: Date.now(), devices: [], perm: perm,
                    pending: (perm === 'prompt'), err: lnaText(perm)
                };
                BR[base] = c;
                return c;
            }
            return pingBridge(base, perm);
        });
    }

    function pingBridge(base, perm) {
        return fetchJSON(base + '/ping', { mode: 'cors', cache: 'no-store' }, 1500).then(function (r) {
            var ok = !!(r.json && r.json.ok);
            var c = {
                ok: ok, base: base, at: Date.now(), perm: perm || 'na',
                devices: (r.json && r.json.devices) || [],
                err: ok ? '' : ('桥返回 HTTP ' + r.status)
            };
            BR[base] = c;
            return c;
        })['catch'](function (e) {
            /* 走到这里通常是没启动桥，但也可能是"浏览器把人拦了"：
               页面同级（loopback）却仍被拒，说明有策略或地址空间覆盖在起作用，
               这时问一次权限就能定性，别让用户去翻桥的日志 */
            return lnaAsk().then(function (now) {
                var c = {
                    ok: false, base: base, at: Date.now(), devices: [], perm: now,
                    err: (now === 'denied')
                        ? lnaText('denied')
                        : ('连不上桥 ' + base + '（' + readableError(e, '本地桥') +
                           '）。先在本机启动 hwbridge.exe')
                };
                BR[base] = c;
                return c;
            });
        });
    }

    /* profile.fields 里带 from 就是改名（idNo -> cardNo），不带则同名透传；
       没声明 fields 时把桥返回的字段整份带上来 */
    function mapFields(profile, obj) {
        var out = {}, list = (profile && profile.fields) || [], src = obj || {}, k, i, f, v;
        if (!list.length) {
            for (k in src) if (src.hasOwnProperty(k)) out[k] = String(src[k] == null ? '' : src[k]);
            return out;
        }
        for (i = 0; i < list.length; i++) {
            f = list[i] || {};
            if (!f.name) continue;
            v = src[f.from || f.name];
            out[f.name] = (v == null) ? '' : String(v);
        }
        return out;
    }

    /* ---------------- T0 键盘模拟（任何浏览器都能用） ---------------- */

    function kbProfileOf(st) {
        var p = profOf(st) || {};
        return {
            suffix: (p.suffix == null) ? '\r' : String(p.suffix),
            minLen: p.minLen || 6,
            maxGapMs: p.maxGapMs || 150,
            pattern: p.pattern || ''
        };
    }

    function kbMatch(cfg, text) {
        if (!text || text.length < cfg.minLen) return false;
        if (!cfg.pattern) return true;
        try { return new RegExp(cfg.pattern, 'i').test(text); } catch (e) { return true; }
    }

    function kbHasTarget() {
        for (var k in M) if (M.hasOwnProperty(k) && M[k].open && effectiveKind(M[k]) === 'keyboard') return true;
        return false;
    }

    function kbFlush() {
        if (!KB || !KB.buf.length) return;
        var text = KB.buf.join('');
        KB.buf = [];
        for (var id in M) {
            if (!M.hasOwnProperty(id)) continue;
            var st = M[id];
            if (!st.open || effectiveKind(st) !== 'keyboard') continue;
            var cfg = kbProfileOf(st);
            if (!kbMatch(cfg, text)) continue;
            /* 同一段文本 400ms 内不重复上报（有的读卡器会连发两遍） */
            if (st.lastText === text && (Date.now() - (st.lastAt || 0)) < 400) continue;
            st.lastText = text;
            st.lastAt = Date.now();
            st.raw = '';
            st.fields = decodeProfile(profOf(st) || {}, [], text);
            if (st.learning) {
                st.learn.push({ t: Date.now(), dir: 'text', text: text });
                setStatus(st, '录制中：已录 ' + st.learn.length + ' 条', false);
                continue;
            }
            st.error = '';
            emit(st, 'frame');
            setStatus(st, '监听中 · 收到 ' + (st.count || 1) + ' 条（' + text.length + ' 字符）', false);
        }
    }

    function kbStart() {
        if (KB) return;
        KB = { buf: [], last: 0 };
        D.addEventListener('keydown', function (e) {
            if (!kbHasTarget()) return;
            var k = e.key;
            if (k === 'Enter' || k === 'Tab') { kbFlush(); return; }
            if (k && k.length === 1) {
                var gap = Date.now() - (KB.last || 0);
                KB.last = Date.now();
                if (gap > 600) KB.buf = [];
                KB.buf.push(k);
                if (KB.buf.length > 4096) KB.buf = KB.buf.slice(-4096);
            }
        }, true);
    }

    /* ---------------- 打开/关闭/学习 ---------------- */

    function open(id, kindOverride) {
        var st = M[id];
        if (!st) return Promise.reject(new Error('控件未挂载：' + id));
        if (kindOverride) st.kind = kindOverride;
        var k = effectiveKind(st);
        st.error = '';
        st.count = 0;
        setStatus(st, '正在连接…', false);
        if (k === 'keyboard') {
            st.open = true;
            /* 键盘模拟没有可枚举的物理设备，但事件里的 device 不能留空 ——
               服务端拿空串会打成 "已连接："，看不出是哪条通道 */
            st.device = '键盘模拟（T0）';
            kbStart();
            setStatus(st, '监听中 · 请刷卡（键盘模拟）', false);
            emit(st, 'connected');
            return Promise.resolve();
        }
        if (k === 'local') return openLocal(st);
        if (k !== 'hid' && k !== 'serial' && k !== 'usb') {
            emitError(st, '未知通道：' + k);
            return Promise.reject(new Error('未知通道：' + k));
        }
        var p = (k === 'hid') ? openHID(st) : (k === 'serial' ? openSerial(st) : openUSB(st));
        return p['catch'](function (e) {
            st.open = false;
            emitError(st, readableError(e, k === 'hid' ? 'WebHID' : (k === 'serial' ? 'WebSerial' : 'WebUSB')));
            throw e;
        });
    }

    /* T5 的"连接"就是探测一次桥：拿到设备清单就算就绪。后续每次"读取"
       是一次 POST /exec，请求/应答型，不像 HID/串口那样有持续管道 */
    function openLocal(st) {
        var base = bridgeBaseOf(st);
        st.bridge = base;
        setStatus(st, '连接本地桥…', false);
        return probeBridge(base, true).then(function (b) {
            if (b.pending) {
                /* 首次使用：权限还停在 prompt。这不是错误（页面加载阶段也不该弹窗），
                   把原因挂在状态行上，等用户点「读取一次」时由手势触发授权 */
                st.open = false;
                setStatus(st, b.err, false);
                return;
            }
            if (!b.ok) {
                st.open = false;
                emitError(st, b.err);
                return;
            }
            st.open = true;
            var dev = String((profOf(st) || {}).device || '');
            st.device = base.replace(/^https?:\/\//, '') + (dev ? ' · ' + dev : '');
            setStatus(st, '桥已就绪 · ' + b.devices.length + ' 个设备' +
                (dev ? '，当前 ' + dev : '（profile 未指定 device）'), false);
            emit(st, 'connected');
        });
    }

    function runLocal(st) {
        var p = profOf(st) || {};
        var base = bridgeBaseOf(st);
        var dev = String(p.device || '');
        if (!dev) {
            emitError(st, 'profile 里没有 device 字段（例如 idcard-mock）');
            return;
        }
        st.bridge = base;
        st.device = base.replace(/^https?:\/\//, '') + ' · ' + dev;
        /* 这里是从点击事件进来的，有用户手势 —— 正是可以触发 LNA 授权提示的时机。
           先排除"怎么点都不会成功"的两种情形，免得用户以为是桥坏了 */
        return lnaState().then(function (perm) {
            if (perm === 'insecure' || perm === 'denied') {
                emitError(st, lnaText(perm));
                return;
            }
            setStatus(st, perm === 'prompt' ? '等待浏览器授权…' : '正在读…（' + dev + '）', false);
            return doExec(st, p, base, dev, perm);
        });
    }

    function doExec(st, p, base, dev, perm) {
        return fetchJSON(base + '/exec', {
            method: 'POST', mode: 'cors', cache: 'no-store',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ device: dev, arg: p.arg || {} })
        }, p.timeoutMs || 15000).then(function (r) {
            var j = r.json;
            if (!j) {
                emitError(st, '桥返回的不是 JSON（HTTP ' + r.status + '）：' + r.text.slice(0, 120));
                return;
            }
            if (!j.ok) {
                emitError(st, j.err || ('桥返回失败（HTTP ' + r.status + '）'));
                return;
            }
            st.raw = j.raw || '';
            st.fields = mapFields(p, j.fields || {});
            st.error = '';
            var n = 0, k;
            for (k in st.fields) if (st.fields.hasOwnProperty(k)) n++;
            setStatus(st, '读到 ' + n + ' 个字段 · ' + (j.ms || 0) + ' ms', false);
            emit(st, 'frame');
        })['catch'](function (e) {
            /* 失败可能是"用户点了拒绝"：权限已从 prompt 变 denied，
               这时给出可照做的处置，比一句"连不上桥"有用得多 */
            return lnaState().then(function (now) {
                emitError(st, (now === 'denied') ? lnaText('denied') : readableError(e, '本地桥'));
            }, function () {
                emitError(st, readableError(e, '本地桥'));
            });
        });
    }

    function close(id, silent) {
        var st = M[id];
        if (!st) return;
        st.open = false;
        try {
            if (st.dev && st.onReport) st.dev.removeEventListener('inputreport', st.onReport);
            if (st.onGone && navigator.hid && navigator.hid.removeEventListener)
                navigator.hid.removeEventListener('disconnect', st.onGone);
            if (st.reader) st.reader.cancel();
            if (st.port && st.port.close) st.port.close().catch(function () { });
        } catch (e) { logw('close failed', e); }
        st.reader = null; st.writer = null;
        st.expect = null; st.buf = [];
        if (st.idleTimer) { clearTimeout(st.idleTimer); st.idleTimer = null; }
        if (st.expectTimer) { clearTimeout(st.expectTimer); st.expectTimer = null; }
        if (!silent) {
            setStatus(st, '已断开', false);
            st.device = '';
            emit(st, 'closed');
        }
    }

    function learnOn(st, on) {
        st.learning = !!on;
        st.learn = st.learning ? [] : (st.learn || []);
        setStatus(st, st.learning ? '录制中：请操作一次设备' : '录制结束', false);
        var b = st.bar && st.bar.querySelector('[data-hw-act=learn]');
        if (b) b.textContent = st.learning ? '停止录制' : '录制';
    }

    function draftOf(st) {
        var frames = st.learn || [];
        var kind = effectiveKind(st);
        var p = profOf(st) || {};
        var first = null, i;
        for (i = 0; i < frames.length; i++) if (frames[i].hex) { first = frames[i]; break; }
        var draft = {
            id: (p.id || 'learned') + '-' + Date.now().toString(36),
            label: '录制生成（' + kind + '）',
            kind: kind,
            filters: (p.filters && p.filters.length) ? p.filters : [],
            steps: [{ op: 'read', timeoutMs: 1000 }],
            fields: []
        };
        if (kind === 'keyboard') {
            draft.suffix = '\r';
            draft.minLen = 6;
            var sample = '';
            for (i = 0; i < frames.length; i++) if (frames[i].text) { sample = frames[i].text; break; }
            draft.pattern = sample ? ('^.{' + Math.max(6, sample.length - 1) + ',' + (sample.length + 1) + '}$') : '^\\S{6,64}$';
            draft.fields = [{ name: 'cardNo', source: 'text' }];
        } else if (first && first.hex) {
            var bytes = bytesOf(first.hex);
            var len = Math.max(1, bytes.length - 4);
            draft.fields = [{ name: 'field1', offset: 4, len: Math.min(len, 16), ascii: true, trim: ' 0' }];
        }
        return {
            draft: JSON.stringify(draft),
            frames: frames.map(function (f) { return f.hex || ('TEXT:' + f.text); }).join('\n'),
            count: frames.length
        };
    }

    /* ---------------- 挂载/卸载（由 MutationObserver 驱动） ---------------- */

    function mount(el) {
        var id = parseInt(el.getAttribute('data-hw-id'), 10);
        if (!id || M[id]) return;
        var st = {
            id: id,
            el: el,
            bar: el,
            kind: el.getAttribute('data-hw-kind') || 'auto',
            kindRaw: el.getAttribute('data-hw-kind') || 'auto',
            profRaw: el.getAttribute('data-hw-prof') || '',
            profile: parseJSON(el.getAttribute('data-hw-prof') || ''),
            auto: el.getAttribute('data-hw-auto') !== '0',
            open: false,
            learning: false,
            learn: [],
            count: 0,
            fields: {},
            device: '',
            error: '',
            raw: '',
            cap: el.getAttribute('data-hw-cap') || ''
        };
        M[id] = st;
        var cap = el.getAttribute('data-hw-cap') || '';
        var tg = el.querySelector('[data-hw-act=toggle]');
        if (tg && cap) tg.textContent = cap;
        var lb = el.querySelector('[data-hw-act=learn]');
        var k = effectiveKind(st);
        /* 录制按钮只对 HID/Serial/USB 显示：键盘通道每次按键都会被记，
           "录一段再解析"对它没有意义 */
        if (lb) lb.style.display = (k === 'keyboard') ? 'none' : '';
        if (k === 'local') {
            /* 本地桥是请求/应答型：没有"持续监听"这回事，所以换掉按钮语义 ——
               主按钮变成"读取一次"，toggle 藏起来 */
            var rb = el.querySelector('[data-hw-act=run]');
            if (tg) tg.style.display = 'none';
            if (rb) rb.style.display = '';
            setStatus(st, '本地桥：点"读取一次"（先确认 hwbridge.exe 在跑）', false);
            if (st.auto) openLocal(st);
            return;
        }
        var pr = probe();
        if (!pr.secure && (k === 'hid' || k === 'serial' || k === 'usb')) {
            setStatus(st, '通道 ' + k + ' 需要 https 或 localhost（当前 ' + pr.origin + '）', true);
        } else if (k === 'hid' && !pr.hid) {
            setStatus(st, '此浏览器无 WebHID，可用键盘模拟通道', true);
        } else if (k === 'serial' && !pr.serial) {
            setStatus(st, '此浏览器无 WebSerial，可用键盘模拟通道', true);
        } else {
            setStatus(st, '未连接', false);
        }
        /* autostart：只"接已授权的设备"，不弹授权框（浏览器要求用户手势） */
        if (st.auto) {
            if (k === 'keyboard') open(id);
            else if (k === 'hid' && navigator.hid && W.isSecureContext) {
                navigator.hid.getDevices().then(function (list) {
                    if (!list || !list.length) return;
                    var f = (st.profile && st.profile.filters) || [];
                    if (hidMatch(list, f)) open(id)['catch'](function () { });
                })['catch'](function () { });
            } else if (k === 'serial' && navigator.serial && W.isSecureContext) {
                navigator.serial.getPorts().then(function (ports) {
                    if (!ports || !ports.length) return;
                    st.port = ports[0];
                    open(id)['catch'](function () { });
                })['catch'](function () { });
            }
        }
    }

    /* 点击委托到 document：增量协调会在每次补丁里换掉节点元素
       （Ext 的 absolute 重排、Alpine 的 x-for 都会），逐个 addEventListener
       迟早绑在已脱离文档的旧节点上 —— 表现就是"按钮越点越没反应"。
       委托只认 data-hw-act + 最近的 data-hw-id，节点换多少次都无所谓。 */
    function onDocClick(e) {
        var t = e.target, act = null, host = null;
        while (t && t.nodeType === 1) {
            if (!act) act = t.getAttribute('data-hw-act');
            if (t.getAttribute('data-hw-id')) { host = t; break; }
            t = t.parentNode;
        }
        if (!act || !host) return;
        var st = M[parseInt(host.getAttribute('data-hw-id'), 10)];
        if (!st) return;
        if (act === 'toggle') {
            e.preventDefault();
            if (st.open) { close(st.id); return; }
            try {
                var p = open(st.id);
                if (p && p['catch']) p['catch'](function () { });
            } catch (err) { emitError(st, String(err)); }
            return;
        }
        if (act === 'run') {
            e.preventDefault();
            runLocal(st);
            return;
        }
        if (act === 'learn') {
            e.preventDefault();
            if (!st.open) { setStatus(st, '请先连接设备再录制', true); return; }
            if (!st.learning) { learnOn(st, true); return; }
            learnOn(st, false);
            var d = draftOf(st);
            st.fields = { draft: d.draft, frames: d.frames, frames_count: String(d.count) };
            st.raw = '';
            st.error = '';
            emit(st, 'learn');
            setStatus(st, '录制完成：' + d.count + ' 帧，草稿已发回服务端', false);
        }
    }

    function unmount(id) {
        var st = M[id];
        if (!st) return;
        close(id, true);
        delete M[id];
    }

    /* 服务端改了通道/profile/标题：渲染层的补丁只认内建 kind 的字段，
       第三方控件（kind=hardware）的 data-hw-* 属性是创建时烘进 HTML 的，
       补丁轮没人碰它 —— 现象就是"服务端已经切到 T5，页面还停在键盘模拟"，
       点按钮走的还是旧通道。所以渲染层把新节点转过来，这里改属性并重挂。 */
    function refresh(node) {
        if (!node || !node.id) return;
        var el = D.querySelector('[data-hw-id="' + node.id + '"]');
        if (!el) return;
        var k = String(node.hwkind || el.getAttribute('data-hw-kind') || 'auto');
        var p = (node.prof == null) ? (el.getAttribute('data-hw-prof') || '') : String(node.prof);
        var cap = (node.caption == null) ? (el.getAttribute('data-hw-cap') || '') : String(node.caption);
        var auto = (node.autostart === false) ? '0' : '1';
        if (el.getAttribute('data-hw-kind') === k &&
            el.getAttribute('data-hw-prof') === p &&
            el.getAttribute('data-hw-cap') === cap &&
            el.getAttribute('data-hw-auto') === auto) return;
        unmount(node.id);
        el.setAttribute('data-hw-kind', k);
        el.setAttribute('data-hw-prof', p);
        el.setAttribute('data-hw-cap', cap);
        el.setAttribute('data-hw-auto', auto);
        mount(el);
    }

    function scan() {
        var els = D.querySelectorAll('[data-hw-id]'), seen = {}, i, id;
        for (i = 0; i < els.length; i++) {
            id = parseInt(els[i].getAttribute('data-hw-id'), 10);
            if (!id) continue;
            seen[id] = true;
            if (!M[id]) { mount(els[i]); continue; }
            var st = M[id];
            var pr = els[i].getAttribute('data-hw-prof') || '';
            var kd = els[i].getAttribute('data-hw-kind') || 'auto';
            if (st.profRaw !== pr || st.kindRaw !== kd) {
                /* 服务端改了 Kind / Profile：先断旧通道再按新配置重挂 ——
                   直接换参数会让已打开的 HID 会话与新解释器打架 */
                unmount(id);
                mount(els[i]);
                continue;
            }
            if (st.el !== els[i]) { st.el = els[i]; st.bar = els[i]; }
        }
        for (id in M) if (M.hasOwnProperty(id) && !seen[id]) unmount(parseInt(id, 10));
        /* 能力面板：渲染一次就够（结果只跟浏览器/来源有关） */
        var probes = D.querySelectorAll('[data-lw-probe]');
        for (i = 0; i < probes.length; i++) {
            if (probes[i].getAttribute('data-lw-probe-done') === '1') continue;
            probes[i].setAttribute('data-lw-probe-done', '1');
            try { renderProbe(probes[i]); } catch (e) { logw('probe render failed', e); }
        }
    }

    function scheduleScan() {
        if (SCAN_TIMER) return;
        SCAN_TIMER = setTimeout(function () { SCAN_TIMER = null; try { scan(); } catch (e) { logw('scan failed', e); } }, 80);
    }

    function boot() {
        var root = D.body || D.documentElement;
        D.addEventListener('click', onDocClick, true);
        if (W.MutationObserver && root) {
            new W.MutationObserver(scheduleScan).observe(root, { childList: true, subtree: true });
        }
        scan();
        /* 顺带探一次本地桥：能力面板里的 T5 行要等这个结果才有结论 */
        probeBridge(defaultBridge(), true);
        /* 回退轮询：MutationObserver 在某些自绘滚动容器里会漏（Ext 的
           absolute 布局重排），3 秒兜一次，代价可忽略 */
        setInterval(scheduleScan, 3000);
    }

    if (D.readyState === 'loading') D.addEventListener('DOMContentLoaded', boot);
    else boot();

    W.LWHW = {
        version: VER,
        probe: probe,
        markup: markup,
        probeInto: renderProbe,
        mount: mount,
        refresh: refresh,
        forget: unmount,
        scan: scan,
        open: open,
        close: function (id) { close(id); },
        learn: function (id, on) { if (M[id]) learnOn(M[id], on); },
        draft: function (id) { return M[id] ? draftOf(M[id]) : null; },
        status: function () {
            var out = [];
            for (var id in M) if (M.hasOwnProperty(id)) {
                out.push({ id: M[id].id, kind: effectiveKind(M[id]), device: M[id].device, open: !!M[id].open, status: M[id].status || '' });
            }
            return out;
        },
        /* 纯函数出口：给 node 单测用，不碰设备 */
        util: {
            hexOf: hexOf, bytesOf: bytesOf, txtOf: txtOf, trimBoth: trimBoth,
            decodeProfile: decodeProfile, kbMatch: kbMatch, parseJSON: parseJSON
        }
    };
})(window, document);
