# 演示 —— FastReport 报表导出 PDF（TfrxReport + .fr3 模板 + TLWPDFFrame）

把商业报表引擎 **FastReport VCL 2024.1.1（FPC 版）** 接进 lazarusWeb：
选模板 → 服务端排版 → 导出 PDF → 浏览器里直接预览 / 下载。
业务侧只碰 `lwfastreport` 的三个方法，不用管 FastReport 的线程、编码、
画布这些坑。

## 运行

```
build.bat fastreport                 :: 或 build.bat 全量
demos\fastreport\fastreport.exe --port=8118
```

浏览器打开 `http://127.0.0.1:8118/`，点"生成 PDF"。

- 首次运行如果没有 `tpl\demo.fr3`，会用代码生成一份演示模板（之后可以
  直接拿 FastReport 设计器打开改）；
- 生成的 PDF 落在 `uploads\report_<时间戳>.pdf`，每次换文件名。

> **两个硬要求，缺一不可**
> 1. 编译期：必须 `--ws=win32`（nogui 控件集没有 `Canvas.Handle`，
>    导出直接 `Canvas does not allow drawing`）。`build.bat fastreport`
>    已经带上，手写命令别漏。
> 2. 运行期：`.lpr` 里必须 `LWProxyUseRealWidgetSet(True)`。框架默认把
>    HTTP 工作线程路由到无头 widgetset，那里 `CreateCompatibleDC` 返回
>    假句柄 `HDC(1000)` → `GetFontData` 失败 → `GetMemory(0)` AV，
>    页面上只剩一句 "Access violation"。详见 `docs/NOTES.md` 坑 213。

## 界面

| 区域 | 控件 | 说明 |
|---|---|---|
| 顶部 | `TComboBox` + `TButton`×2 + `TLabel` | 选 `.fr3` 模板 / 生成 PDF / 下载 |
| 中部 | `TLWPDFFrame` | iframe + 浏览器自带 PDF 查看器（令牌 URL，不暴露路径） |
| 底部 | `TMemo` | 生成日志（模板目录、页数、失败原因原文） |

## 服务端三步

```pascal
fr := TLWFastReport.Create;
fr.LoadTemplate('tpl\demo.fr3');            // 1. 载入模板
fr.SetVariable('Buyer', '深圳市海川贸易有限公司');
fr.BindDataSet('Orders', data);             // 2. 把内存数据挂成模板里的 Orders
fr.RenderPDF('uploads\report.pdf');         // 3. 排版 + 导出
```

`FR_DATASET = 'Orders'` 必须和 `.fr3` 里 `DataSetName` 一字不差。

## 模板里的约定

演示模板（`uFRSample.BuildDemoTemplate`）画出来是这样：

```
        销售订单明细表              <- TfrxReportTitle
客户：深圳市海川贸易有限公司        <- [Buyer]
┌──┬──────────┬────┬─────┬──────┐
│序号│产品名称   │数量│单价 │金额  │  <- TfrxPageHeader（列标题 + 边框）
├──┼──────────┼────┼─────┼──────┤
│ 1│笔记本电脑 │  3 │5299 │15897 │  <- TfrxMasterData（明细带，DataSource）
│… │…         │    │     │      │
├──┴──────────┼────┼─────┼──────┤
│        合计  │    │     │54441 │  <- TfrxReportSummary（SUM 汇总）
└─────────────┴────┴─────┴──────┘
2026-12-02                    第 1 页 / 共 1 页   <- TfrxPageFooter（[Date]/[Page#]）
```

写自己的 `.fr3` 时注意：

| 事项 | 说明 |
|---|---|
| 列标题别用 `TfrxHeader` | 它在明细带上面对 `DataSet` 有要求，容易报"未连接至表首 Header1"；用 `TfrxPageHeader` |
| 边距单位是 **mm**，对象坐标是 **px** | `Page.LeftMargin := 10` 是 10 毫米，但 memo 的 `Left` 是像素（`MM()` 助手 = `* fr01cm`） |
| 汇总 memo 也要 `DataSetName` | 否则 `[SUM(<Orders."Amount">)]` 报"未知的变量或数据库字段"；绑定后 `DataField` 为空时要回填 `Text` |
| 中文字体用 `SimHei` | 宋体（`simsun.ttc` 是字体集合）在部分环境画不出字 |

## 为什么每次请求都新建报表对象

`MakePDF` 里 `TLWFastReport.Create` + `TBufDataset.Create` 都是**每次请求
新建**（`finally` 释放）：

- `TfrxReport` 带脚本引擎、字体缓存、临时文件这些状态，跨线程复用容易踩
  AV；Web 事件跑在 HTTP 工作线程里，一次渲染建一个最省心；
- `TBufDataset` 不是线程安全的，在主线程建好再丢给工作线程读会状态错乱。

真要压榨性能就按线程池做复用，别跨线程共用同一个实例。
多会话并发由 `lwfastreport` 内部那把全局锁串行（FastReport 的
`DatasetList` / 字体缓存都是进程级全局状态）。

## 相关文件

| 文件 | 内容 |
|---|---|
| `src/core/lwfastreport.pas` | 框架侧封装：`LoadTemplate`/`BindDataSet`/`SetVariable`/`RenderPDF`，以及编码、无头、绑定的全部说明 |
| `demos/fastreport/uFRSample.pas` | 演示数据（6 行订单）+ 代码生成演示模板 |
| `demos/fastreport/uFastReportMain.pas` | 窗体逻辑：选模板、生成、预览、下载 |
| `docs/NOTES.md` 坑 213 | 假 DC 那个 AV 的完整排查过程 |

## 依赖

FastReport 源码路径写在 `fastreport.lpi` 的 `OtherUnitFiles` 里：

```
C:\111\ccr\FastReport VCL 2024.1.1 Enterprise - FPC\Sources\FastReport\FPC\Sources
…\FPC\Sources\ExportPack
…\Sources\FastCore\FPC\Sources
…\Sources\FastGraphics\FPC\Sources
…\Sources\FastScript\FPC\Sources
…\Sources\FastLocalization\FPC\Sources
…\Sources\FastLocalization\FPC\Sources\Chinese
C:\111\lazarus\components\printers\win32        { WinUtilPrn，TfrxPrinter 要用 }
```

按单元搜索路径直接编译（`-Fu`），**不装 `LibLazarus/FPC/fr*.lpk` 包**：
那套包在本机 FPC 3.3.1 上会拿旧 ppu 报版本不匹配，直接引单元不踩这个。
