# LCL 控件支持度矩阵

> 由 `tools\build_audit.bat` 自动生成（`lwaudit`），2026-11-09 20:52 于 Lazarus nogui widgetset 下实测。
> 每个控件都是**真的创建 + 挂到窗体 + 序列化一次**，不是静态推断。
>
> 时效提示：本表是 2026-11-09 快照，晚于该日期的能力变化（坑 95 TStringGrid 就地编辑、
> 坑 96 TDrawGrid 表头行高、坑 97 五类控件回写）未反映在下表状态列里；能力现状以
> `docs/lazarusWeb控件属性映射表.md` 与 `docs/NOTES.md` 为准。
> 2026-12-17 增补：`TDateEdit` / `TDateTimePicker` / `TTimer` 与 lazarusWeb 扩展控件
> `TLWHardware` 的状态已按现状标注在对应行（转换器报告直接读取本表）。

## 汇总

| 指标 | 数量 | 占比 |
|---|---:|---:|
| 参与审计的可视控件 | 66 | 100% |
| **完整支持**（浏览器渲染成真实控件） | 49 | 74.2% |
| 已映射 kind 但 lw.js 暂无渲染器 | 1 | 1.5% |
| 仅占位（浏览器画一个带类名的框） | 14 | 21.2% |
| nogui 下创建失败 | 1 | 1.5% |
| 序列化失败 | 1 | 1.5% |
| 非可视组件（无需渲染，可直接用） | 16 | — |

## Buttons

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TBitBtn` | bitbtn | ok |  |
| `TSpeedButton` | speedbutton | ok |  |

## CheckLst

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TCheckListBox` | checklistbox | ok |  |

## ColorBox

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TColorBox` | unknown | placeholder |  |
| `TColorListBox` | unknown | placeholder |  |

## ComboEx

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TComboBoxEx` | unknown | placeholder |  |

## ComCtrls

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TPageControl` | tabs | ok |  |
| `TTabSheet` | tabsheet | ok | 需要在 TPageControl 里 |
| `TToolBar` | toolbar | ok |  |
| `TToolButton` | toolbutton | ok | 需要在 TToolBar 里 |
| `TStatusBar` | statusbar | ok | 高度/分格宽/对齐/Bevel/SimpleText 按 LFM 画（form.sb），最后一格延到右边缘 |
| `TProgressBar` | progress | ok |  |
| `TTrackBar` | trackbar | ok |  |
| `TUpDown` | updown | ok |  |
| `TTreeView` | tree | ok | nogui 选中变化会启用内部 ChangeTimer 炸 nogui —— dispatch 已摘定时器再选中；OnSelectionChanged 延迟通知在 nogui 下不触发 |
| `TListView` | listview | ok |  |
| `THeaderControl` | unknown | placeholder |  |

## DBCtrls

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TDBEdit` | dbedit | ok |  |
| `TDBMemo` | dbmemo | ok |  |
| `TDBCheckBox` | dbcheckbox | ok |  |
| `TDBComboBox` | dbcombo | ok |  |
| `TDBListBox` | dblistbox | ok |  |
| `TDBText` | label | ok |  |
| `TDBImage` | dbimage | ok |  |
| `TDBNavigator` | — | create-failed | FPImageException: Failed to get raw image description from bitmap |
| `TDBLookupComboBox` | dblookup | ok |  |
| `TDBLookupListBox` | dblookuplist | ok |  |
| `TDBRadioGroup` | dbradiogroup | ok |  |

## DBGrids

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TDBGrid` | dbgrid | ok |  |
| `TLWDBGrid` | dbgrid | ok | 扩展：`HeaderGroups` 两级表头、`PageSize` 分页、`ShowFilter`、`SummaryType/SummaryField` |

## EditBtn

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TEditButton` | unknown | placeholder |  |
| `TFileNameEdit` | unknown | placeholder |  |
| `TDirectoryEdit` | unknown | placeholder |  |
| `TDateEdit` | dateedit | ok | 已支持：lwwriter 出 kind=dateedit（text + iso），浏览器渲染日期输入，lwdispatch 回写 Date |
| `TTimeEdit` | timeedit | ok | 已支持：lw.js `case 'timeedit'`（`src/client/lw.js:964`，Ext timefield，H:i:s） |
| `TCalcEdit` | unknown | placeholder |  |

## DateTimeCtrls（第三方控件）

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TDateTimePicker` | datetimeedit | ok | 已支持：`lwdatetime` 登记（`dtkind`=date/time/datetime + iso 下发、ISO 串回写）；工程需带 DateTimeCtrls 依赖并 uses `lwdatetime`（转换器命中自动补） |

## lazarusWeb 扩展控件

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TLWHardware` | hardware | ok | 已支持：`lwhardware` 登记 kind=hardware 与回写，浏览器端 `lw-hw.js` 负责设备交互；工程需 uses `lwhardware`（转换器命中自动补） |

## ExtCtrls

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TPanel` | panel | ok |  |
| `TImage` | image | ok |  |
| `TBevel` | bevel | ok |  |
| `TShape` | shape | ok |  |
| `TPaintBox` | unknown | placeholder |  |
| `TNotebook` | unknown | placeholder |  |
| `TSplitter` | splitter | ok | 可拖动调整位置（坑 186）：回传位移→服务端 SetSplitterPosition 按 Align 重排邻居 |
| `TRadioGroup` | radiogroup | ok |  |
| `TCheckGroup` | checkgroup | ok |  |
| `TLabeledEdit` | edit | ok |  |
| `TFlowPanel` | unknown | placeholder |  |
| `TScrollBar` | unknown | placeholder |  |

## FileCtrl

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TFileListBox` | unknown | placeholder |  |
| `TFilterComboBox` | unknown | placeholder |  |

## Grids

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TStringGrid` | grid | ok |  |
| `TDrawGrid` | drawgrid | ok |  |

## MaskEdit

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TMaskEdit` | maskedit | ok |  |

## Spin

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TSpinEdit` | spin | ok |  |
| `TFloatSpinEdit` | floatspin | ok |  |

## StdCtrls

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TLabel` | label | ok |  |
| `TStaticText` | static | ok |  |
| `TButton` | button | ok |  |
| `TEdit` | edit | ok |  |
| `TMemo` | memo | ok |  |
| `TCheckBox` | checkbox | ok |  |
| `TRadioButton` | radio | ok |  |
| `TListBox` | listbox | ok |  |
| `TComboBox` | combo | ok |  |
| `TGroupBox` | groupbox | ok |  |
| `TScrollBox` | scrollbox | ok |  |

## ValEdit

| 控件 | kind | 状态 | 说明 |
|---|---|---|---|
| `TValueListEditor` | valeditor | ok |  |

## 非可视组件

这些组件服务端能正常创建和使用（定时器、对话框、数据源、菜单…），
浏览器端不需要对应的 DOM 元素，所以不参与渲染覆盖率统计。

| 组件 | 单元 | 状态 | 说明 |
|---|---|---|---|
| `TMainMenu` | Menus | 可用 |  |
| `TPopupMenu` | Menus | 可用 |  |
| `TMenuItem` | Menus | 可用 |  |
| `TOpenDialog` | Dialogs | 可用 |  |
| `TSaveDialog` | Dialogs | 可用 |  |
| `TColorDialog` | Dialogs | 可用 |  |
| `TFontDialog` | Dialogs | 可用 |  |
| `TFindDialog` | Dialogs | 可用 |  |
| `TReplaceDialog` | Dialogs | 可用 |  |
| `TOpenPictureDialog` | ExtDlgs | 可用 |  |
| `TTimer` | ExtCtrls | 可用 | 已支持：`lwtimer` 经 `lwws` 的 `TLWWidgetSet.CreateTimer/DestroyTimer` 在 nogui 下实现，标准 `TTimer` 可直接启用；回调在会话执行锁内触发并推 refresh（转换器命中自动补 uses `lwtimer`） |
| `TImageList` | ExtCtrls | 可用 |  |
| `TTrayIcon` | ExtCtrls | 可用 |  |
| `TActionList` | ActnList | 可用 |  |
| `TDataSource` | DB | 可用 |  |
| `TStringField` | DB | 可用 |  |

## 状态含义

- **ok** —— lwwriter 有对应 kind，lw.js 渲染成真实 Ext 组件，双向事件可用。
- **kind-only** —— lwwriter 已经给出 kind，但 lw.js 还没有对应渲染分支，
  浏览器上仍然落到占位框。补一个 case 就能升级成 ok。
- **placeholder** —— 控件在服务端是活的（属性、事件都能跑），但 lw.js 没有渲染器，
  浏览器上只显示一个写着类名的灰框。想用就得在 lwwriter 加 kind + 在 lw.js 加渲染分支。
- **create-failed** —— nogui widgetset 下构造就抛异常，连服务端都用不了；
  这种控件只能换成功能相近的已支持控件。
- **render-failed** —— 创建成功，但序列化时读某个属性出错（多半是依赖画布/句柄）。

