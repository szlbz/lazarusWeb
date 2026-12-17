# 演示：日期时间控件 + 服务端 `TTimer`

这个窗体证明两件事：

1. `TDateEdit` 与 `TDateTimePicker`（`Kind` = `dtkDate` / `dtkTime` / `dtkDateTime`）
   在浏览器里用原生 `date` / `time` / `datetime-local` 输入框收发，服务端照桌面写法
   读 `Date` / `Time` / `DateTime`；值统一走 ISO 串（`yyyy-mm-dd`、`hh:nn:ss`、
   `yyyy-mm-dd hh:nn:ss`），不吃本地化格式。
2. 标准 LCL `TTimer` 在 nogui 服务里能直接跑：`OnTimer` 每秒在服务端执行一次，
   回调结束自动推一条 `refresh` 指令让浏览器重画 —— 页面不需要写任何轮询代码。

## 运行

```
build.bat                 :: 或单独: build.bat datetimer
demos\datetimer\datetimer.exe --port=8121
```

Linux / macOS：`./build.sh datetimer` 后 `demos/datetimer/datetimer --port=8121`。

浏览器打开 `http://127.0.0.1:8121/`（默认 Alpine 渲染层；`/?client=ext` 切 Ext 层）。

> 工程名 `datetimer`，`.lpi` 里 `LCLWidgetType=nogui`、依赖 `DateTimeCtrls` 包，
> `datetimer.lpr` 的 uses 必须带 `lwdatetime`（登记 `datetimeedit` 的 kind 与写回）。
> 改 `.lfm` 后 lazbuild 必须 `-B`（`build.bat` / `build.sh` 已默认带）。

## 界面上的控件

| 控件 | LCL 类 | kind | 浏览器里 | 服务端值 |
|---|---|---|---|---|
| `deDate` | `TDateEdit` | `dateedit` | `<input type="date">` | `deDate.Date` |
| `dtpDate` | `TDateTimePicker`（`Kind=dtkDate`） | `datetimeedit` + `dtkind=date` | `<input type="date">` | `dtpDate.Date` |
| `dtpTime` | `TDateTimePicker`（`Kind=dtkTime`） | `datetimeedit` + `dtkind=time` | `<input type="time" step="1">` | `dtpTime.Time` |
| `dtpDateTime` | `TDateTimePicker`（`Kind=dtkDateTime`） | `datetimeedit` + `dtkind=datetime` | `<input type="datetime-local" step="1">` | `dtpDateTime.DateTime` |
| `tmClock` | `TTimer`（标准 LCL 类） | — | 两个 Label 每秒刷新 | 回调里改 `lblClock` / `lblTicks` |
| `btnToggle` / `btnReset` | `TButton` | — | 暂停/继续时钟、计数清零 | `tmClock.Enabled`、`FTicks` |

四个输入框各自有 `OnChange`：回写后同时更新对应的只读 Label 并追加一行到 `mmoLog`。

## 机制的三个关键点

### 1. `TDateEdit` 与 `TDateTimePicker` 的差别只在"登记"

`TDateEdit`（`TCustomEditButton` 后代）由 `lwwriter.KindOf` 直接认成 `dateedit`；
`TDateTimePicker` 来自 `DateTimeCtrls` 包，核心 `lwwriter` 不依赖它，由 `lwdatetime`
在初始化时登记：kind = `datetimeedit`，回调 `DTPProps` 额外下发 `dtkind`，回调
`DTPWrite` 把浏览器回传的 ISO 串写回 `Date` / `Time` / `DateTime`。所以 `uses`
`lwdatetime` 不是可选项。

浏览器端两个渲染层（`lw-alpine.js`、`lw.js`）对 `datetimeedit` 按 `dtkind` 分派到
三种原生输入框；`datetime-local` 需要 `yyyy-mm-ddThh:mm:ss`，状态里只做了空格 ↔ `T`
的互换，其余值原样回传。

### 2. `TTimer` 为什么以前不能跑

nogui widgetset 的 `CreateTimer` 恒返回 `0`，`TCustomTimer.UpdateTimer` 拿不到句柄
就抛 `EOutOfResources: No timers available`（`docs/NOTES.md` 坑 48）。而且 FPC 的
`TReader` 流式加载 LFM 时先按窗体发布字段的声明类型解析组件类（`FindInFieldTable`），
把 `TTimer` 类名做别名指向子类是绕不过去的（坑 218.2）。

### 3. 现在的接法：`lwtimer` 提供线程层，`lwws.TLWWidgetSet` 转调

- `lwtimer`：`LWCreateTimer(Interval, TimerProc)` 为每个启用的定时器起一条后台线程，
  `TimerProc` 就是 `TCustomTimer.Timer` 方法（`TMethod(...).Data` 即 `TTimer` 实例）。
  线程沿 `Owner` 链找到所属窗体和会话，在"会话 `LockExec` + `LWLCLEnter` +
  `LWCurrentSession := 会话`"里回调，因此 `OnTimer` 里可以直接改
  `Label.Caption` / `ProgressBar.Position` / 数据表；回调结束
  `SessionPushCommand('{"type":"refresh"}')`。
- `lwws.TLWWidgetSet`（框架最终装进全局 `WidgetSet` 的 nogui 补丁类）：覆盖
  `CreateTimer` / `DestroyTimer` 转调 `lwtimer`。于是设计期摆的、代码里
  `TTimer.Create` 的、LCL 内部自建的定时器全部可用。
- `/lw/api/poll` 的 `CmdCarriesTree` 同时认 `modal` 与 `refresh`，`refresh` 指令的
  响应带最新组件树；前端 `lw-alpine.js` / `lw.js` 的 `handleCmd` 新增
  `cmd.type === 'refresh'` → `applyPayload(tree)`。

业务写法与桌面完全一致：

```pascal
procedure TDateTimeForm.FormCreate(Sender: TObject);
begin
  tmClock.Interval := 1000;
  tmClock.Enabled := True;
end;

procedure TDateTimeForm.tmClockTimer(Sender: TObject);
begin
  Inc(FTicks);
  lblClock.Caption := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
  lblTicks.Caption := IntToStr(FTicks);
end;
```

## 注意事项

- `OnTimer` 在后台线程执行，期间持有本会话的执行锁与 LCL 闸门：回调应尽快返回，
  不要在里头弹模态框或做长阻塞（会挡住同会话的请求和其它定时器）。
- 定时器要挂在窗体上（`Owner` 链上有 `TCustomForm`）且该窗体已加入会话，才会触发
  并推送刷新；窗体还没进会话时本轮跳过。不在任何窗体下的定时器（如 `Application`
  内建提示定时器）仍按间隔触发，但只套 LCL 闸门，不锁会话、不推刷新。
- 回调里直接 `tmClock.Enabled := False` 是安全的（`DestroyTimer` 不等线程退出）。
- 新增的 `lwtimer.pas` 已加入 `lwserver` 包；`lwapp` 的 `implementation` 已 `uses`
  它，业务工程不需要自己引入。

## 实测记录（2026-12-17）

- 无头 Edge 走 CDP 打开 `http://127.0.0.1:8121/`（Alpine）与 `/?client=ext`（Ext）：
  两个渲染层的 `服务端时钟` / `触发次数` 每秒自动变化（未做任何客户端轮询）；
- Alpine 层逐项修改四个输入：`TDateEdit` → 2032-02-03、`TDateTimePicker(date)` →
  2032-02-03、`TDateTimePicker(time)` → 09:08:07、`TDateTimePicker(datetime)` →
  2032-02-03 04:05:06，对应只读 Label 与 `mmoLog` 同步更新；
- `curl` 直连 `/lw/api/event` 复核 `deDate` / `dtpDateTime` 的 ISO 写回；
  `/lw/api/poll?after=N` 连续取到 `{"cmd":{"type":"refresh"},"tree":{...}}` 且
  `lblClock` / `lblTicks` 逐拍递增。
- 坑位细节见 `docs/NOTES.md` 坑 218。
