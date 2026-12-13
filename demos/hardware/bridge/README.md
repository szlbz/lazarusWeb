# 本地硬件桥 hwbridge —— 浏览器拿不到的本机能力

有些设备**没法**用浏览器标准 API 接：二代证要 SAM 解密、证件要 OCR、厂商 SDK
是回调式的一次性会话。这些能力只存在于客户机的 DLL 里，网页碰不到。

本地硬件桥就是客户机上的一个小进程，把这条路补上：

```
页面  --HTTP 127.0.0.1:8737-->  hwbridge  --LoadLibrary / CreateProcess-->  厂商 SDK
```

浏览器不认识设备，但认识 HTTP；桥不认识页面，但认识 DLL。分工到此为止。

## 一、为什么不用"服务端直连设备"

服务端跑在机房或 Session 0，看不到客户机的 USB 设备；就算装在同一台机器上，
读身份证也要用户插卡那一刻的本地状态。**设备在客户端，能力就必须在客户端。**
框架里对应的通道是 `TLWHardware` 的 **T5（`hwLocal`）**：控件只管下发
"桥在哪、读哪个设备"，实际调用由浏览器打到本机桥。

## 二、跑起来（三步）

```bat
:: 1) 启动桥（首次运行会在 exe 同目录生成 hwbridge.json）
demos\hardware\bridge\hwbridge.exe

:: 2) 启动演示页（默认端口 8117）
demos\hardware\hardwaredemo.exe --port=8117

:: 3) 浏览器打开 http://127.0.0.1:8117 ，通道选"本地硬件桥（T5）"，点"读取一次"
```

自检（不启服务、验证设备层通不通）：

```bat
hwbridge.exe --selftest
```

参数：`--port=N` 改端口、`--config=path` 指定配置、`--quiet` 关请求日志。

## 三、安全边界（不是可选项）

| 措施 | 原因 |
|---|---|
| 只绑 `127.0.0.1` | 桥等于本机特权接口（能读证、能调 DLL），绝不能出现在网卡上 |
| `allowOrigins` 白名单 | **本机任何网页都能访问 127.0.0.1 的端口**；不设白名单等于任何站点都能读证 |
| 不带凭据（`credentials:'omit'`） | 桥不需要 cookie，少一个被借用的面 |
| `enabled:false` 默认关闭示例设备 | 示例里的路径指向不存在的文件，别让它们被误触发 |

`allowOrigins` 里写 `*` 只用于临时调试，上线必须换成你的站点 Origin。
页面调不通时先看桥的控制台日志：拒绝的请求会打成一行
`拒绝 POST /exec origin=http://... （不在 allowOrigins）`；也可以 `curl` 诊断端点：

```bat
curl --noproxy "*" -H "Origin: http://127.0.0.1:8117" http://127.0.0.1:8737/_dbg
```

## 四、配置 hwbridge.json

```json
{
  "port": 8737,
  "allowOrigins": ["http://127.0.0.1:8117", "http://localhost:8117"],
  "devices": [
    { "id": "idcard-mock", "label": "身份证读卡器（模拟）", "backend": "mock",
      "enabled": true, "delayMs": 700,
      "fields": { "name": "张三", "idNo": "110101199001011234" } },

    { "id": "idcard-cmd", "label": "身份证读卡器（命令行包装）", "backend": "cmd",
      "enabled": false, "run": "C:\\vendor\\readcard.exe",
      "args": ["--json"], "timeoutMs": 8000 },

    { "id": "idcard-dll", "label": "身份证读卡器（DLL 包装）", "backend": "dll",
      "enabled": false, "run": "C:\\vendor\\lwhw_idcard.dll", "timeoutMs": 10000 }
  ]
}
```

改完重启桥生效（不做热加载：配置文件半写状态比停 3 秒危险得多）。

### 三种后端

| backend | 干什么 | 约定 |
|---|---|---|
| `mock` | 内置模拟，无硬件也能跑通全链路、做演示与自检 | `delayMs` 模拟耗时；`fields` 原样返回 |
| `cmd` | 调任意命令行程序（厂商自带工具、你自己的 exe） | 请求 JSON 写 stdin 后关闭；stdout 输出字段 JSON |
| `dll` | 调包装 DLL（SAM 解密、OCR 这类只能进进程内做的） | 见下节的固定 ABI |

`cmd` 的 stdout 可以是 `{"fields":{...}}`，也可以直接是 `{"name":"...","idNo":"..."}`；
返回 `{"ok":false,"err":"..."}` 按失败上报。stderr 单独收集，退出码非 0 也按失败上报。

### `dll` 的固定 ABI

包装层只需导出一个函数（`cdecl`）：

```c
int lwhw_read(const char* req, char* out, int outLen);
/* req : UTF-8 JSON，{"device":"idcard","arg":{...}}
   out : 由包装层填 UTF-8 JSON，{"ok":true,"fields":{"name":"...","idNo":"..."}}
   返回 : 写入字节数，<=0 视为失败 */
```

**为什么只定一个函数、一种调用约定**：让配置去描述"任意 DLL 任意函数签名"
永远配不对，配错的结果不是报错而是进程崩溃。包装层本来就必须存在（SAM 会话
流程按厂商 SDK 走），把复杂度压进包装层，桥这边就只剩一个契约。

## 五、HTTP 接口

全部 UTF-8 JSON，全部带 CORS 头（回显具体 Origin），`OPTIONS` 走预检。

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/ping` | `{ok, app, ver, port, devices[], allowOrigins}` |
| GET | `/devices` | 设备清单（含 `enabled`） |
| POST | `/exec` | body `{device, arg}` → `{ok, device, backend, ms, fields, raw}` |
| GET | `/_dbg` | 诊断：回显收到的请求头（排 CORS 白名单用） |

状态码约定：设备层失败也返回 200（`ok:false` + `err` 文案，页面直接展示）；
调用方错误才用 4xx —— `400` 请求体不对、`404` 设备不存在、`409` 设备已禁用、
`403` origin 不在白名单。

## 六、和框架的对接

页面侧由 `src/client/lw-hw.js` 的 T5 通道实现，控件侧就是普通的 `TLWHardware`：

```pascal
uses lwhardware;
{ Kind := hwLocal; Profile := 'bridge-generic'（profile 里带 bridge 与 device）}
procedure TForm1.hwData(Sender: TObject);
var s: string;
begin
  if TLWHardware(Sender).State <> 'frame' then Exit;
  s := TLWHardware(Sender).Field('name');     { profile.fields 里的键名 }
  { 号码请按业务脱敏后再显示/落库，演示程序也是这么做的 }
end;
```

profile 形如：

```json
{ "id": "bridge-generic", "kind": "local",
  "bridge": "http://127.0.0.1:8737", "device": "idcard-mock",
  "fields": [ { "name": "name" }, { "name": "cardNo", "from": "idNo" } ] }
```

`fields` 里带 `from` 是改名（桥给的 `idNo` → 业务用的 `cardNo`），不带则同名透传；
不写 `fields` 就把桥返回的字段整份带上来。

## 七、已知限制

- **https 页面对 `http://127.0.0.1` 的请求**在 Chromium 里要**权限**，不是靠响应头：
  Chrome 142 起默认强制 Local Network Access，"公网页面 → 回环地址"必须由用户
  授予 `loopback-network`（145 前叫 `local-network-access`），首次弹提示、允许后
  正常。**旧的 PNA 预检头（`Access-Control-Allow-Private-Network`）已废弃、从未真正
  强制**；桥仍然发这个头（对老客户端无害），但新代码不要依赖它。
  · 页面本身就开在 `127.0.0.1` / `localhost` 时，两端口同级，不触发检查；
  · `http://` 页面（非安全上下文）权限**一律拒绝，连提示都没有** —— 这是"突然全挂"
    最常见的根因；
  · `lw-hw.js` 在权限为 `prompt` 时只显示"待授权"、不预先打请求，等用户点
    "读取一次"再由手势触发授权；
  · 自管终端可用企业策略 `LocalNetworkAccessAllowedForUrls` 预授权（只管顶级文档）；
  · 服务端唯一要保证的是：所有响应（含 4xx/5xx）都带 `Access-Control-Allow-Origin`
    与 `Vary: Origin`，否则权限失败和 CORS 失败在控制台里长得一模一样。
- **Firefox / Safari 更保守**，可能直接拦 https 页面里的 http 子资源，表现为
  `fetch` 抛 `TypeError`；同机用 `localhost` 访问可规避。拦掉时页面会显示原因，不会白屏。
- 桥与页面必须**同一台机器**（`127.0.0.1` 是页面所在机器的回环）。
  页面在远端服务器上也要如此 —— 这不影响，桥本来就装在客户机上。
- 一次 `/exec` 是同步请求：读卡慢的设备把 `timeoutMs` 调大，别指望排队机制。
  多台设备并发是安全的（每个 `/exec` 独立）。
- 桥不做"谁登录了"的判断：授权在页面/服务端做，桥只认 Origin 白名单。
