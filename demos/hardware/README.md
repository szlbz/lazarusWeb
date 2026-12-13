# 演示 —— 浏览器本地硬件接入（TLWHardware：读卡器 / 高拍仪 / 串口）

客户机上的读卡器、高拍仪、串口设备怎么被网页用起来？浏览器的安全沙箱不允许
网页随便打开任意设备，只能走标准 API。本演示把这件事拆成**能力分层 + 声明式
设备描述**，设备型号未知也不写厂商代码。

```
build.bat hardware
demos\hardware\hardwaredemo.exe --port=8117
```

## 一、五条通道，按能力降级

| 层 | 通道 | 前提 | 说明 |
|---|---|---|---|
| T0 | 键盘模拟 | 任何浏览器，http 也行 | 大多数磁条/IC 卡读卡器在模拟按键，页面监听按键流即可 |
| T1 | WebHID | **https 或 localhost** + Chromium 系 | 读 HID 原始报文（带 reportId 之外的全部字节） |
| T2 | WebSerial | 同上 | 串口字节流，波特率/校验位在 profile 里配 |
| T4 | WebUSB | 同上，且设备需 WinUSB 重绑定 | 兜底，WinUSB 绑定会增加运维成本，不作为主路线 |
| T3 | 摄像头 | 安全上下文可页面内取景 | **直接用 `TLWCamera`**，它已经做了"取景/系统相机/选文件"三档回退 |
| T5 | 本地硬件桥 | 客户机跑 `bridge\hwbridge.exe` | 浏览器拿不到的能力走这条路：二代证 SAM 解密、OCR、厂商回调式 SDK。见 `bridge/README.md` |

"不能指定浏览器"的落地方式就是这张表：Firefox/Safari 下 T1/T2/T4 不可用，
**不报错**，页面上明确显示哪层不可用、为什么，T0 与 T3 照常工作。
能力探测由浏览器完成（`window.isSecureContext` + `navigator.hid/serial/usb`），
服务端不猜。

## 二、局域网 http 想用 HID/串口，必须解决安全上下文

`http://192.168.1.36:8117` 下 `navigator.hid` 直接是 `undefined`。三条路：

1. **自带证书**（推荐）：
   ```
   cert-ca\make-lan-cert.bat
   hardwaredemo.exe --port=8117 ^
     --ssl-cert cert-ca\deploy-cert\server.crt ^
     --ssl-key  cert-ca\deploy-cert\server.key
   ```
   生成的 CA 要装进客户机"受信任的根证书"（脚本/组策略批量导入）。
   仅在浏览器警告页点"继续访问"**不算**安全上下文。
2. Chrome/Edge 企业策略 `OverrideSecurityRestrictionsOnInsecureOrigin`，
   或启动参数 `--unsafely-treat-insecure-origin-as-secure`——免证书，但要统一管控浏览器。
3. 同机 `localhost` 部署，天然安全上下文。

三条都做不到时只剩 T0 和 `TLWCamera`，页面会照实显示。

## 三、界面

- **当前环境**：浏览器名、来源、是否安全上下文、T0~T3 可用性及原因（由 `lw-hw.js` 填）。
- **设备通道**：选通道 + 选 profile → 点"连接主通道" → 浏览器弹授权框（HID/串口）
  或直接进入监听（键盘）。读到数据后卡号/姓名显示在下方，同时进日志。
- **主/副双通道**：一个窗体里挂了两个 `TLWHardware`（`hwMain` / `hwSecond`），
  `AutoStart` 分别为主通道自动、副通道手动。两边各自持有设备句柄、报文缓冲与
  学习状态，日志用 `②` 前缀区分——同页面同时接读卡器与扫码枪互不串台。
  按钮文案会随状态变成"断开"，避免两个"连接设备"分不清谁连上了。
- **录制**：HID/串口连上后点"录制"，操作一次设备，再点"停止录制"。
  抓到的帧与**自动生成的 profile 草稿**会回传到服务端并填进右侧编辑器。
- **Profile 管理**：左侧列表载入 JSON，右侧编辑，`保存 / 删除 / 刷新`。
  文件落在 `<exe目录>\hwprofiles\*.json`；首次运行自动生成三个通用模板。
- **本地硬件桥（T5）**：通道选"本地硬件桥"，点"读取一次" → 浏览器 POST 到
  `127.0.0.1:8737/exec` → 桥调厂商 DLL → 姓名/证件号显示在左侧面板
  （**号码已脱敏**：18 位纯数字按身份证处理，标签与日志一律前 6 后 4，
  其它长度的卡号原样显示）。桥没启动时提示原因，不影响其他通道。
- **换通道即时生效**：下拉框一改，服务端就把新 `Kind/Profile` 下发；渲染层
  补丁会把新节点转给 `LWHW.refresh` 重挂控件 —— 不必刷新页面（坑 216.2）。
- **高拍仪 / 摄像头**：`TLWCamera` 拍照 → 服务端落盘 → 浏览器本地预览。

## 四、profile 格式

一个 profile 就是一段 JSON，浏览器端的解释器只认这几样：

```json
{ "id": "hid-generic", "label": "USB HID 读卡器（通用）", "kind": "hid",
  "filters": [ { "vendorId": 65535, "productId": 1 } ],
  "steps": [ { "op": "write", "hex": "02 00", "reportId": 0 },
             { "op": "read",  "timeoutMs": 800, "until": "0D", "minBytes": 4 } ],
  "fields": [ { "name": "cardNo", "offset": 4, "len": 10, "ascii": true, "trim": " 0" } ] }
```

- `kind`：`keyboard` / `hid` / `serial` / `usb`（不写就按控件 Kind 走）。
- `filters`：传给 `requestDevice`；留空数组 = 列出全部设备让用户选。
  抓不到设备时先看这里——`vendorId` 写错的典型表现就是"授权框里空的"。
- `steps`：打开后按顺序执行。`write` 发字节、`sleep` 等、`read` 等应答
  （`until` 是结束字节，`minBytes` 是最短长度，超时按 `timeoutMs`）。
  被动上报型设备可以不写 `steps`，来一帧解析一帧。
- `fields`：从报文里抠字段。`offset/len` 按**字节**计（HID 的 `event.data`
  不含 reportId，所以偏移从数据首字节算起）；`encoding` 可选 `gbk`；
  `trim` 是首尾要去掉的字符集。键盘通道用 `source: "text"`，
  还可以给 `regex` + `group` 直接抽。
- 键盘通道另有 `suffix`（结束符，默认 `\r`）、`minLen`、`maxGapMs`、
  `pattern`（正则，匹配不上就不上报，避免把误触键当卡号）。

## 五、控件用法

```pascal
uses lwhardware;

{ 拖一个 TLWHardware 到窗体（不占界面），或代码建： }
hw := TLWHardware.Create(Self);
hw.Parent := pnlTop;
hw.Kind := hwHID;
hw.Profile := 'hid-generic';

procedure TForm1.hwData(Sender: TObject);
begin
  if TLWHardware(Sender).State = 'frame' then
    edCard.Text := TLWHardware(Sender).Field('cardNo');
end;
```

`State` 取值：`connected` / `frame` / `error` / `closed` / `learn`。
`Field('cardNo')` 取 profile 里声明的字段；`Raw` 是十六进制原始报文，
`Device` 是 `VID:PID` 或串口名，`LastError` 是可读的失败原因。

**多实例**：同一窗体可以放任意多个 `TLWHardware`，每个都有自己的节点 id、
通道、profile 与回调，浏览器端按 id 分别维护状态。键盘模拟通道是**页面级**
监听，一段按键流会分发给所有处于连接状态、且 profile 能匹配上的实例
（同一张卡刷一次，两个通道都收到——这正好是要"同一份数据进两个业务流"时的行为）。

**为什么不额外加 `/lw/ajax/hw` 端点**：设备数据是控件状态的一部分，
走标准事件路径（`POST /lw/api/event` 或 WS 帧）就能顺带拿到会话、串行化、
增量补丁与异常处理——专用端点要自己重做这些，收益为零。前端调用的是渲染层
暴露的 `__lwHW.fireById(id, 'OnData', {val: ...})`，Alpine 与 Ext 两套渲染层都已接。

## 六、该知道的限制

- **连接必须由用户手势触发**：`requestDevice` 在服务端 `RunJS` 里调用会被浏览器
  拒绝（`SecurityError`）。所以"连接/录制"按钮是 `lw-hw.js` 渲染的，
  不是服务端控件。
- **设备可能被厂商服务独占**：装了厂商驱动/后台服务的读卡器，浏览器再抢会得到
  `NetworkError`。要么停厂商服务，要么走键盘模拟通道。
- **二代证 SAM 解密、自动裁边/去阴影/OCR** 这类能力在厂商 DLL 里，浏览器拿不到。
  这类设备只能走"本地硬件桥"（客户机装一个小进程），不在本演示范围内。
- WebUSB 需要先用 Zadig 之类把设备绑到 WinUSB，绑完厂商工具多半就不能用了，
  只作兜底。

## 七、相关文件

| 文件 | 作用 |
|---|---|
| `src/core/lwhardware.pas` | `TLWHardware` 控件、profile 仓库（读写/校验/删除） |
| `src/client/lw-hw.js` | 能力探测、四条 Web API 通道 + T5 本地桥、profile 解释器、抓包学习 |
| `bridge/hwbridge.lpr` | 本地硬件桥：只绑 127.0.0.1，Origin 白名单，mock/cmd/dll 三种后端 |
| `bridge/uhwbridge.pas` | 桥的设备层：配置读写、子进程调用、包装 DLL 的固定 ABI |
| `demos/hardware/uHardwareMain.pas` | 本演示 |
| `docs/NOTES.md` 坑 214–217 | 接入踩过的坑：渲染层与事件委托；桥的编码与 CORS；白屏与增量补丁；Chrome LNA 权限 |
