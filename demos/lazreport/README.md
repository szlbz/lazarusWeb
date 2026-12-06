# 演示 —— LazReport 在线报表设计器（纯浏览器设计 + 服务端排版渲染）

把 **LazReport（QF fork：`C:\111\ccr\QF_Lazreport`）** 做成一个在线报表设计器：

- **设计器界面完全跑在浏览器里**（`src/client/lazreport/designer.html|css|js`），
  拖拽、缩放、框选、属性编辑、撤销重做、对象树、数据树、预览、导出都在前端；
- **服务端只做三件事** —— 把 `.lrf` 读成 JSON、把 JSON 写成 `.lrf`、
  按 JSON 排版并渲染成 PNG / PDF（`src/core/lwlazreport.pas`）。

产物是标准 `.lrf`（Version 31），与 QF_LazReport 自带的桌面设计器
`lr_desgn` 存出来的文件完全同构，两边可以互相打开。

## 运行

```
build.bat lazreport
demos\lazreport\lazreportdemo.exe --port=8120
```

浏览器打开 `http://127.0.0.1:8120/`，页面里就是设计器（整屏 iframe）。

> **两个硬要求，缺一不可**（与 fastreport demo 同源，见 `docs/NOTES.md`）
> 1. 编译期：必须 `--ws=win32`。LazReport 排版要 GDI 量字，PDF 导出走
>    fcl-pdf 也要真画布；nogui 控件集连 `printersdlgs.ppu` 都没有。
>    `.lpi` 里同时依赖 `Printer4Lazarus`。
> 2. 运行期：`.lpr` 里必须 `LWProxyUseRealWidgetSet(True)`。否则 HTTP 工作
>    线程跑在无头 widgetset 上，`CreateCompatibleDC` 返回假句柄，字宽算成 0，
>    页面上只剩空白。
>
> 报表链路本身由 `lwlazreport` 内部一把全局锁串行 —— `CurReport` /
> `frVariables` / 字体缓存都是进程级全局状态，并行排版一定互相踩。

## 目录

| 文件 | 作用 |
|---|---|
| `lazreportdemo.lpr` | 注册端点 + 挂数据提供者 + `TLWApp.Run` |
| `uLazReportDemo.pas/.lfm` | 宿主窗体：一条顶栏 + 铺满窗口的 `TLWHTMLFrame`（iframe） |
| `uLazReportDemoData.pas` | 数据提供者：`Orders`（10 行）/ `Items`（14 行） |
| `reports/orders.lrf` | 中文表格式报表：标题 + 页眉 + 主数据 + 汇总 + 页码 |
| `reports/items.lrf` | 换一个数据集的最小示例 |

## 数据是怎么接上的

宿主只需要继承 `TLWLazReportData`：

```pascal
function TLazReportDemoData.CreateDataSet(const AName: string): TDataSet;
begin
  if SameText(AName, 'Orders') then Result := BuildOrders else Result := nil;
end;

procedure TLazReportDemoData.GetDataSetNames(AList: TStrings);
begin
  AList.Add('Orders');
  AList.Add('Items');
end;
```

然后 `LWLazReportData := TLazReportDemoData.Create;`。
桥接、按名字查找（模板里的 `Dataset="Orders"`）、用完释放，全部由
`lwlazreport` 负责。`GetFields` 有默认实现（读 `FieldDefs`），除非需要
别名/显示名，一般不用覆盖。

## 服务端九个端点

| 端点 | 作用 |
|---|---|
| `/lw/ajax/lazreport/designer` | 设计器页面（`designer.html`，`__VER__` 在服务端注入指纹） |
| `/lw/ajax/lazreport/asset?f=` | 前端 css/js |
| `/lw/ajax/lazreport/files` | `reports\*.lrf` 清单 |
| `/lw/ajax/lazreport/new` | 生成一份骨架（标题/页眉/主数据/页脚，按宿主第一个数据集取前三个字段） |
| `/lw/ajax/lazreport/open` | `.lrf` → JSON 模型（`.frf` 二进制也能读） |
| `/lw/ajax/lazreport/save` | JSON 模型 → `.lrf` |
| `/lw/ajax/lazreport/preview` | 排版 + 逐页渲染 PNG，返回令牌 URL 列表 |
| `/lw/ajax/lazreport/pdf` | 排版 + 导出 PDF，返回下载令牌 URL |
| `/lw/ajax/lazreport/data` | 数据集/字段/内置变量/函数/枚举（设计器左侧数据树与下拉框用） |

## 设计器里能做什么

- **波段**：23 类（报表标题/报表合计/页眉/页脚/主表头/主数据/主表尾/明细三件套/
  分组表头表尾/栏表头表尾/子明细三件套/交叉表三件套/子波段/覆盖层/无归属），
  拖动波段条改顺序、拖下边改高度，移动时连带推动下面的波段与对象。
- **对象**：文本、图片、直线、形状、圆角矩形、复选框、条码、交叉表、子报表。
- **属性检查器**：几何、边框四边独立、填充/边框色、字体（名/号/粗斜下删除线/
  颜色/字符集）、对齐/排版/旋转/两端对齐/自动换行/自动折行/自动大小/自动缩字/
  重复隐藏/
  零值隐藏/行距/段间距、数值与日期格式（`Format` 位布局 + `FormatStr`）、
  表达式文本、高亮条件、事件（OnClick/OnMouseEnter/OnMouseLeave）、
  图片（内嵌 base64 / 保持比例 / 居中 / 共享名）、条码（类型/校验/显示文本/
  缩放/角度）、交叉表（数据集/行/列/单元格字段与显示开关）、子报表页链接。
- **编辑**：内联改文本（双击）、撤销重做、剪切复制粘贴、多选、对齐（左/中/右/
  顶/中/底/等宽/等高）、层序（顶/底）、缩放、网格与吸附、键盘微调、快捷键。
- **文件**：新建、打开、保存、另存为、预览（逐页 PNG）、导出 PDF。
- **自动缩字**（QF LazReport 的 `frflShrinkFont`，`Flags` 位 `$2000`）：检查器「缩字 →
  自动缩小字号」勾选后，文字超出单元格时逐级减 1 号字（下限 5pt）并重新换行。与桌面版
  语义一致：**单行**（未勾自动换行）时引擎本来就会缩字，不需要这个开关；只有**多行自动
  换行**才依赖该标志。设计画布按原字号显示，效果看预览 / PDF / 打印。

## 三个必须知道的坑（都已在代码里处理）

1. **波段的上界是闭区间**。`TfrPage.TossObjects` 用
   `t.y >= band.top and t.y <= band.top + band.height` 把对象分给波段，
   所以相邻两段之间要留 **至少 1pt 空隙**；严丝合缝时，下一段第一行的对象
   会被上一段抢走 —— 预览少一行，而设计器里看着是对的。
2. **`[TOTALPAGES]` 需要双遍排版**。只有 `TfrReport.DoublePass = True`，
   第一遍结束才会记下总页数；否则恒为 `0`（页脚显示"共 0 页"）。
3. **`LoadFile` 也要建数据集桥接**。只走 `LoadFile` 不建桥，主数据带会打印
   0 行、`SUM`/`COUNT` 全为 0，且排版不报任何错（就是静悄悄地空）。

## 表达式速查（LazReport 语法，不是 Pascal）

```
[Orders."Customer"]                  字段
[PAGE#] [TOTALPAGES] [LINE#] [DATE]  内置变量
[SUM(Orders."Amount",MasterData1)]   聚合：字段 + 波段
[COUNT(MasterData1)]                 计数：第一参数是"波段名"（不是字段！）
[FORMATFLOAT("#,###.00",Orders."Amount")]
[IF(Orders."Amount">1000,'大额','普通')]
```

数值/日期格式走 `Format` 位布局 `(类型 << 24) | (样式 << 16) | (小数位 << 8) | 小数点`：
`1<<24 | 1<<16 | 2<<8 | ord('.')` = 两位小数；`2<<24 | 4<<16` + `FormatStr='yyyy-mm-dd'` = 自定义日期。

## 与桌面设计器的关系

- 读写的是同一套 `.lrf`；桌面设计器里做的报表可以直接拖进 `reports\` 打开。
- 命令对照（桌面 `lr_desgn` → 在线版）：

| 桌面设计器 | 在线版 |
|---|---|
| File → New / Open / Save / Save as | 顶栏 新建 / 打开 / 保存 / 另存为 |
| File → Report options… | 顶栏 `⋮ 更多` → 报表选项…（Ctrl+E） |
| File → Variables list… | `⋮ 更多` → 变量列表…（两栏：变量名 ↔ 值） |
| File → Page options… | 页面设置…（右键空白处 / `⋮ 更多`） |
| File → Preview | 顶栏 预览（F5），预览窗内可 打印… / 导出 PDF |
| Edit → Cut / Copy / Paste / Delete / Select all | 顶栏 + 右键菜单 + Ctrl 快捷键 |
| Edit → Add page / Remove page | 页签 `+ 页面`、页签右键菜单 |
| Edit → Bring to front / Send to back | 右键菜单 置顶/置底，另有 上移一层/下移一层 |
| 对象上右键（无） | 对象右键：编辑 / 剪贴 / 层序 / 对齐 |
| 表达式编辑器（`lr_expres`） | 检查器表达式字段旁的 `ƒ…` 按钮 |

- 页面语义与桌面版一致：**只有一页时"删除页"= 清空该页**；
  删页前会把指向它的子报表对象一并删除，其余子报表的页索引依次前移。
- 页边距在 `.lrf` 里是 **pt**（1/72 英寸）。页面设置对话框按 pt 显示，
  桌面版按 mm 显示 —— 换算关系 `mm = pt * 25.4 / 72`。
- 顶栏只放高频命令；对齐/层序等低频命令在 `⋮ 更多` 与对象右键菜单里。
