{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwlazreport
  ------------------------------------------------------------------
  LazReport（QF fork：C:\111\ccr\QF_Lazreport）的服务端封装 + 纯在线
  报表设计器的服务端接口。

  「纯在线」的意思是：
    * 设计器界面完全在浏览器里（src/client/lazreport/designer.*），
      拖拽、缩放、属性编辑、撤销重做、表达式编辑、预览都在前端完成；
    * 服务端只做三件事 —— 把 .lrf 读成 JSON、把 JSON 写成 .lrf、
      按 JSON 排版并渲染成 PNG/PDF。

  为什么不让浏览器直接改 .lrf 的 XML？
    .lrf 是 LazReport 自己的一套 XML（TLrXMLConfig），字段多、枚举用
    Delphi 名字（btMasterData / frsSolid / clRed）、还有二进制图片的
    编码与页面版本号。前端直接拼 XML 很容易写出一份"能打开但版面错"
    的文件。这里让真正的 TfrReport 对象做中转：
      .lrf -> TfrReport.LoadFromXMLFile -> JSON      (读)
      JSON -> TfrReport 对象树 -> SaveToXMLFile      (写)
    写出来的文件与 LazReport 设计器自己存的完全同构（Version 31）。

  一、坐标与单位
    页面宽高、对象 Left/Top/Width/Height、页边距、波段高度，全部是
    "点"（pt，1/72 英寸）：A4 竖版 = 595 x 842，左边距 36 = 12.7mm。
    浏览器按 96/72 换算成 CSS 像素再乘缩放倍数。

  二、波段与对象是按 Y 坐标归属的（不是树形父子关系）
    LazReport 排版时把每个对象按 y 落在 [band.y, band.y+band.dy] 里
    归到对应波段（lr_class TfrPage.TossObjects）。所以模型里对象的
    top 是页面绝对坐标；设计器移动波段时要连对象一起移，改波段高度
    时要把对象夹在波段范围内。

  三、数据绑定
    模板里的 [Orders."字段"] / 波段 Dataset="Orders" 是按"名字"在
    CurReport.Owner 下找 TDataSet 组件（lr_utils frGetDataSet）。这里
    为每个用到的数据集建一个 TfrDBDataSet（名字 = 模板里的名字），
    挂在报表同一个 Owner 下，数据由宿主注册的 TLWLazReportData 提供。

  四、必须真实控件集（不能用 nogui）+ 真实 widgetset
    LazReport 的 PDF 导出（fcl-pdf）与文字度量要真实画布；本 demo 不写死
    LCLWidgetType，按宿主平台默认的真实控件集构建（Windows win32 / Linux
    gtk2 / macOS cocoa），.lpr 里调 LWProxyUseRealWidgetSet(True)；
    所有排版/渲染在本单元的一把全局锁里串行（LazReport 的 CurReport /
    frVariables / 字体缓存都是进程级全局状态）。

  五、几个必须关掉/绕开的东西
    * ShowProgress := False，且 frProgressForm.Timer1.OnTimer := nil：
      否则无桌面会话里 CreateTimer 抛 EOutOfResources（坑 177）。
    * 空 memo 文本补一个空格：fcl-pdf 导出器直接取 ms[0]，空文本会
      EStringListError 中断整份导出（见 demos/gallery/uLazReportDemo）。
    * CWD 切到可写目录：LazReport 的 .fonts.cache 是相对路径，服务进程
      CWD 可能不可写（Windows 下会被切到 Fonts 目录），文字会全丢。
}
unit lwlazreport;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, TypInfo, DB, Graphics, fpjson, LR_Class, lwajax;

{ ------------------------------------------------------------------
  数据提供者：宿主（demo/业务系统）继承它，按名字给数据集。
  每次请求都重新建数据集，用完由本单元释放 —— fcl-db 的数据集不是
  线程安全的，跨请求复用会踩状态错乱。
  ------------------------------------------------------------------ }
type
  TLWLazReportData = class
  public
    { 有没有这个名字的数据集（决定设计器数据树里显不显示） }
    function HasDataSet(const AName: string): Boolean; virtual;
    { 建一个已打开的数据集；调用方负责释放。返回 nil = 没有该数据集 }
    function CreateDataSet(const AName: string): TDataSet; virtual; abstract;
    { 数据集的字段名（设计器数据树 / 表达式编辑器用） }
    procedure GetFields(const AName: string; AList: TStrings); virtual;
    { 可选：一次给全所有数据集名（不给就走 HasDataSet + 模板里出现的名字） }
    procedure GetDataSetNames(AList: TStrings); virtual;
  end;

  TLWLazReportDoc = class;

  { 一份报表文档：一个 TfrReport + 它的数据集桥接组件 }
  TLWLazReportDoc = class
  private
    FOwner: TComponent;
    FReport: TfrReport;
    FBridges: TStringList;      { 数据集名 -> TfrDBDataSet（对象挂在 Owner 上） }
    FDataSets: TList;           { 由本单元建的 TDataSet，析构时释放 }
    FWarnings: TStringList;
    function EnsureBridge(const AName: string): Boolean;
    { 扫出模板里用到数据集名（波段 + 交叉表），再问数据提供者补全，逐个建桥。
      Build 与 LoadFile 都要走一遍 —— 只 LoadFile 不建桥的话，主数据带会
      打印 0 行、SUM/COUNT 全为 0（排版不报错，只是空）。 }
    procedure CollectDataSets;
    function CreateView(APage: TfrPage; const AObj: TJSONObject;
      out AErr: string): TfrView;
    procedure ApplyCommon(V: TfrView; const J: TJSONObject);
    procedure ApplyKind(V: TfrView; const J: TJSONObject);
    function ObjToJSON(V: TfrView): TJSONObject;
    procedure FixForRender;
  public
    constructor Create;
    destructor Destroy; override;

    { 读 .lrf（也支持 QF fork 的 .frf 二进制，LoadFromFile 自动识别） }
    function LoadFile(const AFile: string; out AErr: string): Boolean;
    { 用前端发来的 JSON 模型重建整棵对象树 }
    function Build(const AModel: TJSONObject; out AErr: string): Boolean;
    { 导出 JSON 模型给浏览器 }
    function ToModel: TJSONObject;
    { 存 .lrf }
    function SaveToFile(const AFile: string; out AErr: string): Boolean;

    { 排版（准备数据、分页） }
    function Prepare(out AErr: string): Boolean;
    { 把第 APage 页（0 基）渲染成 PNG。AZoom 是百分比：100 = 1:1（96dpi） }
    function RenderPNG(APage, AZoom: Integer; const AOutFile: string;
      out AErr: string): Boolean;
    { 导出 PDF（字体子集内嵌） }
    function ExportPDF(const AOutFile: string; out AErr: string): Boolean;

    property Report: TfrReport read FReport;
    property Warnings: TStringList read FWarnings;
    function PageCount: Integer;
    function PageSize(APage: Integer; out AW, AH: Integer): Boolean;
  end;

  { 在线设计器的服务端。宿主在 Run 之前调一次 Create 即可，
    析构时端点仍在注册表里（进程生命周期，不用管）。 }
  TLWLazReportService = class
  private
    FReportsDir: string;
    FOutDir: string;
    procedure AddRoutes;
    procedure AjaxDesigner(A: TLWAjaxContext);
    procedure AjaxAsset(A: TLWAjaxContext);
    procedure AjaxFiles(A: TLWAjaxContext);
    procedure AjaxNew(A: TLWAjaxContext);
    procedure AjaxOpen(A: TLWAjaxContext);
    procedure AjaxSave(A: TLWAjaxContext);
    procedure AjaxPreview(A: TLWAjaxContext);
    procedure AjaxPDF(A: TLWAjaxContext);
    procedure AjaxData(A: TLWAjaxContext);
    function FullPath(const AName: string): string;
  public
    constructor Create(const AReportsDir: string = '');
    property ReportsDir: string read FReportsDir;
  end;

var
  { 宿主注册的数据提供者（nil = 没有数据，只能设计不能预览数据带） }
  LWLazReportData: TLWLazReportData = nil;
  { 报表文件目录（默认 <exe>\reports） }
  LWLazReportReportsDir: string = '';

function LWLazReportStart(const AReportsDir: string = ''): TLWLazReportService;

{ 颜色：'#RRGGBB' / '#RGB' / 'none' / 'clRed' <-> TColor }
function LWLazColorToHex(C: TColor): string;
function LWLazHexToColor(const S: string): TColor;
{ 枚举名（btMasterData / frsSolid / taCenter ...） <-> 值 }
function LWLazEnumName(ATypeInfo: PTypeInfo; AValue: Integer): string;

implementation

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Math, StrUtils, Variants, SyncObjs, Controls, Printers, BufDataset, base64, barcode,
  // LazReport：核心 + 各种 add-in（它们的 initialization 注册对象类）
  LR_DBSet, LR_Progr, LR_E_TXT, lr_e_fclpdf,
  LR_Barc, LR_Shape, LR_RRect, LR_ChBox, LR_CrossTab,
  // 框架：静态资源定位 + 下载令牌
  lwhttp, lwdownload;

const
  LR_DESIGNER_ASSETS = 'lazreport/';

  { 交叉表在运行时会在页面上创建一批"设计期内部对象"（单元格样式），
    它们不参与 .lrf 保存（TfrPages.SavetoXML 靠 DesignOptions 跳过）。
    我们是从对象树导 JSON，读不到 protected 的 DesignOptions，所以按
    类名跳过 —— 这两个类只可能由交叉表自己创建。 }
  LR_INTERNAL_CLASSES: array[0..1] of string =
    ('TlrCrossDesignView', 'TlrCrossDesignDataView');

var
  GLR: TCriticalSection = nil;
  GService: TLWLazReportService = nil;

{ ================= 小工具 ================= }

function JStr(O: TJSONObject; const N: string; const D: string = ''): string;
var
  v: TJSONData;
begin
  Result := D;
  if O = nil then Exit;
  v := O.Find(N);
  if v = nil then Exit;
  if v.JSONType in [jtString] then
    Result := v.AsString
  else if v.JSONType in [jtNull] then
    Result := D
  else
    Result := v.AsJSON;
end;

function JInt(O: TJSONObject; const N: string; D: Integer): Integer;
var
  v: TJSONData;
begin
  Result := D;
  if O = nil then Exit;
  v := O.Find(N);
  if v = nil then Exit;
  if v.JSONType in [jtNumber] then
    Result := v.AsInteger
  else if v.JSONType = jtString then
    Result := StrToIntDef(v.AsString, D);
end;

function JNum(O: TJSONObject; const N: string; D: Double): Double;
var
  v: TJSONData;
begin
  Result := D;
  if O = nil then Exit;
  v := O.Find(N);
  if v = nil then Exit;
  if v.JSONType in [jtNumber] then
    Result := v.AsFloat
  else if v.JSONType = jtString then
    Result := StrToFloatDef(v.AsString, D);
end;

function JBool(O: TJSONObject; const N: string; D: Boolean): Boolean;
var
  v: TJSONData;
begin
  Result := D;
  if O = nil then Exit;
  v := O.Find(N);
  if v = nil then Exit;
  if v.JSONType = jtBoolean then
    Result := v.AsBoolean
  else if v.JSONType = jtNumber then
    Result := v.AsInteger <> 0
  else if v.JSONType = jtString then
    Result := (v.AsString = '1') or SameText(v.AsString, 'true');
end;

function JObj(O: TJSONObject; const N: string): TJSONObject;
var
  v: TJSONData;
begin
  Result := nil;
  if O = nil then Exit;
  v := O.Find(N);
  if (v <> nil) and (v.JSONType = jtObject) then
    Result := TJSONObject(v);
end;

function JArr(O: TJSONObject; const N: string): TJSONArray;
var
  v: TJSONData;
begin
  Result := nil;
  if O = nil then Exit;
  v := O.Find(N);
  if (v <> nil) and (v.JSONType = jtArray) then
    Result := TJSONArray(v);
end;

procedure AddStr(A: TJSONArray; const S: string);
begin
  A.Add(S);
end;

function ArrHasStr(A: TJSONArray; const S: string): Boolean;
var
  i: Integer;
begin
  Result := False;
  if A = nil then Exit;
  for i := 0 to A.Count - 1 do
    if SameText(A.Items[i].AsString, S) then
      Exit(True);
end;

function JArrStrings(O: TJSONObject; const N: string): TStringList;
var
  a: TJSONArray;
  i: Integer;
begin
  Result := TStringList.Create;
  a := JArr(O, N);
  if a = nil then Exit;
  for i := 0 to a.Count - 1 do
  begin
    if a.Items[i].JSONType = jtString then
      Result.Add(a.Items[i].AsString)
    else
      Result.Add(a.Items[i].AsJSON);
  end;
end;

{ ================= 颜色 ================= }

function LWLazColorToHex(C: TColor): string;
var
  r, g, b: Byte;
begin
  if C = clNone then Exit('none');
  C := ColorToRGB(C);
  r := Red(C); g := Green(C); b := Blue(C);
  Result := Format('#%.2x%.2x%.2x', [r, g, b]);
end;

function ColorByName(const S: string): TColor;
var
  i: Integer;
  nm: string;
begin
  Result := clNone;
  nm := Trim(S);
  if nm = '' then Exit;
  { clXxx 名字：Graphics 单元导出的常量表没有直接查名接口，这里查
    TColor 的 published 常量不可行，用常见色表兜底 + 数字解析 }
  for i := 0 to 20 do
  begin
    case i of
      0: if SameText(nm, 'clBlack') then Exit(clBlack);
      1: if SameText(nm, 'clWhite') then Exit(clWhite);
      2: if SameText(nm, 'clRed') then Exit(clRed);
      3: if SameText(nm, 'clGreen') then Exit(clGreen);
      4: if SameText(nm, 'clBlue') then Exit(clBlue);
      5: if SameText(nm, 'clYellow') then Exit(clYellow);
      6: if SameText(nm, 'clAqua') then Exit(clAqua);
      7: if SameText(nm, 'clFuchsia') then Exit(clFuchsia);
      8: if SameText(nm, 'clGray') then Exit(clGray);
      9: if SameText(nm, 'clSilver') then Exit(clSilver);
      10: if SameText(nm, 'clLime') then Exit(clLime);
      11: if SameText(nm, 'clMaroon') then Exit(clMaroon);
      12: if SameText(nm, 'clOlive') then Exit(clOlive);
      13: if SameText(nm, 'clNavy') then Exit(clNavy);
      14: if SameText(nm, 'clPurple') then Exit(clPurple);
      15: if SameText(nm, 'clTeal') then Exit(clTeal);
      16: if SameText(nm, 'clNone') then Exit(clNone);
      17: if SameText(nm, 'clInfoBk') then Exit(clInfoBk);
      18: if SameText(nm, 'clWindow') then Exit(clWindow);
      19: if SameText(nm, 'clBtnFace') then Exit(clBtnFace);
      20: if SameText(nm, 'clBackground') then Exit(clBackground);
    end;
  end;
end;

function LWLazHexToColor(const S: string): TColor;
var
  t: string;
  r, g, b: Integer;
begin
  t := Trim(S);
  if (t = '') or SameText(t, 'none') or SameText(t, 'clNone') then
    Exit(clNone);
  if t[1] = '#' then
  begin
    Delete(t, 1, 1);
    if Length(t) = 3 then
      t := t[1] + t[1] + t[2] + t[2] + t[3] + t[3];
    if Length(t) >= 6 then
    begin
      r := StrToIntDef('$' + Copy(t, 1, 2), 0);
      g := StrToIntDef('$' + Copy(t, 3, 2), 0);
      b := StrToIntDef('$' + Copy(t, 5, 2), 0);
      Exit(RGBToColor(r, g, b));
    end;
  end;
  if t[1] = '$' then
  begin
    t := Copy(t, 2, MaxInt);
    if Length(t) <= 6 then
      Exit(TColor(StrToIntDef('$' + t, 0)));
  end;
  Result := ColorByName(t);
end;

{ 把 XML 里的 "clRed" 之类也认出来（读老文件时用过） }
function LWLazAnyColorToHex(const S: string): string;
begin
  Result := LWLazColorToHex(LWLazHexToColor(S));
end;

{ ================= 枚举 ================= }

function LWLazEnumName(ATypeInfo: PTypeInfo; AValue: Integer): string;
begin
  Result := GetEnumName(ATypeInfo, AValue);
end;

function EnumVal(ATypeInfo: PTypeInfo; const S: string; ADef: Integer): Integer;
var
  i: Integer;
  nm: string;
begin
  Result := ADef;
  if S = '' then Exit;
  i := GetEnumValue(ATypeInfo, S);
  if i >= 0 then Exit(i);
  { 容忍大小写差异与空格 }
  nm := Trim(S);
  i := GetEnumValue(ATypeInfo, nm);
  if i >= 0 then Exit(i);
  { 数字直接写也行 }
  Result := StrToIntDef(nm, ADef);
end;

{ ================= 布尔集合（Flags） ================= }

const
  { TfrView.Flags：注意同名位在不同对象上含义不同 }
  flStretchedC         = $01;
  flWordWrapC          = $02;
  flWordBreakC         = $04;
  flAutoSizeC          = $08;
  flHideDuplicatesC    = $10;
  flHideZerosC         = $80;
  { QF LazReport: frflShrinkFont —— 文字超出单元格时自动缩小字号
    （fr246 ScaleFontSize / Flags1 bit2 转过来的位，lr_class 里叫 frflShrinkFont） }
  flShrinkFontC        = $2000;
  flBandNewPageAfterC  = $02;
  flBandSubsetEmptyC   = $04;
  flBandPageBreakC     = $08;
  flBandFirstPageC     = $10;
  flBandLastPageC      = $20;
  flBandRepeatHeaderC  = $40;
  flBandChildNotVisC   = $100;
  flBandKeepChildC     = $200;

procedure SetBit(var W: Word; AMask: Word; AOn: Boolean);
begin
  if AOn then W := W or AMask else W := W and not AMask;
end;

function GetBit(W: Word; AMask: Word): Boolean;
begin
  Result := (W and AMask) <> 0;
end;

{ ================= 波段类型中文名 ================= }

type
  TLWBandInfo = record
    V: string;
    Caption: string;
  end;

const
  LWBandNames: array[0..22] of TLWBandInfo = (
    (V: 'btReportTitle';   Caption: '报表标题'),
    (V: 'btReportSummary'; Caption: '报表合计'),
    (V: 'btPageHeader';    Caption: '页眉'),
    (V: 'btPageFooter';    Caption: '页脚'),
    (V: 'btMasterHeader';  Caption: '主表头'),
    (V: 'btMasterData';    Caption: '主数据'),
    (V: 'btMasterFooter';  Caption: '主表尾'),
    (V: 'btDetailHeader';  Caption: '明细表头'),
    (V: 'btDetailData';    Caption: '明细数据'),
    (V: 'btDetailFooter';  Caption: '明细表尾'),
    (V: 'btSubDetailHeader'; Caption: '子明细表头'),
    (V: 'btSubDetailData';   Caption: '子明细数据'),
    (V: 'btSubDetailFooter'; Caption: '子明细表尾'),
    (V: 'btOverlay';       Caption: '覆盖层'),
    (V: 'btColumnHeader';  Caption: '栏表头'),
    (V: 'btColumnFooter';  Caption: '栏表尾'),
    (V: 'btGroupHeader';   Caption: '分组表头'),
    (V: 'btGroupFooter';   Caption: '分组表尾'),
    (V: 'btCrossHeader';   Caption: '交叉表头'),
    (V: 'btCrossData';     Caption: '交叉表数据'),
    (V: 'btCrossFooter';   Caption: '交叉表尾'),
    (V: 'btChild';         Caption: '子波段'),
    (V: 'btNone';          Caption: '无归属')
  );

{ ================= 图形类型 ================= }

function PictureTypeName(G: TGraphic): string;
var
  cn: string;
begin
  Result := '';
  if G = nil then Exit;
  { 按类判而不是按类名子串猜：TBitmap 的类名是 'TBitmap'，
    里面并没有 'bmp' 连续子串，按子串猜会把 BMP 当成 PNG。 }
  if G is TPortableNetworkGraphic then Exit('png');
  if G is TJPEGImage then Exit('jpg');
  if G is TBitmap then Exit('bmp');
  cn := LowerCase(G.ClassName);
  if Pos('gif', cn) > 0 then Exit('gif');
  Result := 'png';
end;

{ 前端只发 png/jpg/bmp；这里按扩展名建容器，再用数据头做兜底纠正。
  数据头认得出 'BM'（BMP）、PNG 签名、JPEG 的 FFD8，认不出就按扩展名。 }
function GraphicFromData(const AExt: string; M: TMemoryStream): TGraphic;
var
  b: array[0..7] of Byte;
begin
  Result := nil;
  if (M = nil) or (M.Size < 8) then Exit;
  M.Position := 0;
  M.ReadBuffer(b, 8);
  M.Position := 0;
  if (b[0] = $42) and (b[1] = $4D) then
    Exit(TBitmap.Create);
  if (b[0] = $89) and (b[1] = $50) and (b[2] = $4E) and (b[3] = $47) then
    Exit(TPortableNetworkGraphic.Create);
  if (b[0] = $FF) and (b[1] = $D8) then
    Exit(TJPEGImage.Create);
  if SameText(AExt, 'jpg') or SameText(AExt, 'jpeg') then
    Result := TJPEGImage.Create
  else if SameText(AExt, 'bmp') then
    Result := TBitmap.Create
  else
    Result := TPortableNetworkGraphic.Create;
end;

function StreamToBase64(S: TStream): string;
var
  m: TMemoryStream;
  raw: string;
begin
  Result := '';
  if S = nil then Exit;
  m := TMemoryStream.Create;
  try
    S.Position := 0;
    m.CopyFrom(S, S.Size);
    m.Position := 0;
    if m.Size > 0 then
    begin
      SetLength(raw, m.Size);
      m.ReadBuffer(raw[1], m.Size);
      Result := EncodeStringBase64(raw);
    end;
  finally
    m.Free;
  end;
end;

function Base64ToStream(const S: string): TMemoryStream;
var
  raw: string;
begin
  Result := TMemoryStream.Create;
  raw := DecodeStringBase64(S);
  if raw <> '' then
    Result.WriteBuffer(raw[1], Length(raw));
  Result.Position := 0;
end;

{ ================= TLWLazReportData ================= }

function TLWLazReportData.HasDataSet(const AName: string): Boolean;
var
  l: TStringList;
begin
  l := TStringList.Create;
  try
    GetDataSetNames(l);
    Result := l.IndexOf(AName) >= 0;
  finally
    l.Free;
  end;
end;

procedure TLWLazReportData.GetFields(const AName: string; AList: TStrings);
var
  ds: TDataSet;
  i: Integer;
begin
  AList.Clear;
  ds := CreateDataSet(AName);
  if ds = nil then Exit;
  try
    for i := 0 to ds.FieldDefs.Count - 1 do
      AList.Add(ds.FieldDefs[i].Name);
  finally
    ds.Free;
  end;
end;

procedure TLWLazReportData.GetDataSetNames(AList: TStrings);
begin
  { 默认不知道有哪些，交给模板里出现的名字（EnsureBridge 按需建） }
  AList.Clear;
end;

{ ================= TLWLazReportDoc ================= }

constructor TLWLazReportDoc.Create;
begin
  inherited Create;
  FOwner := TComponent.Create(nil);
  FOwner.Name := 'LWLazReportOwner';
  FBridges := TStringList.Create;
  FBridges.CaseSensitive := False;
  FBridges.Sorted := True;
  FDataSets := TList.Create;
  FWarnings := TStringList.Create;
  FReport := TfrReport.Create(FOwner);
  FReport.Name := 'LWLazReport';
  FReport.ShowProgress := False;
  { 无桌面会话里进度窗的 Timer 会抛 EOutOfResources（见单元头 五） }
  if Assigned(frProgressForm) then
    frProgressForm.Timer1.OnTimer := nil;
end;

destructor TLWLazReportDoc.Destroy;
begin
  FReport := nil;
  FDataSets.Free;       { 数据集不是 TComponent 的子组件（Owner 只读），单独释放 }
  FOwner.Free;          { Report / TfrDBDataSet 都是它的子组件，一起释放 }
  FBridges.Free;
  FWarnings.Free;
  inherited Destroy;
end;

function TLWLazReportDoc.EnsureBridge(const AName: string): Boolean;
var
  ds: TDataSet;
  br: TfrDBDataSet;
  nm: string;
begin
  Result := False;
  nm := Trim(AName);
  if nm = '' then Exit;
  { 纯数字是 LazReport 的"记录数虚拟数据集"（Dataset="10"），不建桥 }
  if nm[1] in ['1'..'9'] then Exit(True);
  if FBridges.IndexOf(nm) >= 0 then Exit(True);

  ds := nil;
  if Assigned(LWLazReportData) then
    ds := LWLazReportData.CreateDataSet(nm);
  if ds = nil then
  begin
    FWarnings.Add('数据集 "' + nm + '" 没有数据来源，预览时该波段为空');
    Exit;
  end;

  ds.Name := 'DS_' + nm;
  FDataSets.Add(ds);

  br := TfrDBDataSet.Create(FOwner);
  br.Name := nm;              { 关键：模板按这个名字找数据集 }
  br.DataSet := ds;
  FBridges.AddObject(nm, br);

  if FReport.Dataset = nil then
    FReport.Dataset := br;    { rtSimple 的 MasterData 兜底 }

  Result := True;
end;

procedure TLWLazReportDoc.CollectDataSets;
var
  names: TStringList;
  i, j, k: Integer;
  v: TfrView;
begin
  names := TStringList.Create;
  try
    { 模板里出现的名字在前，宿主的数据集名在后（保证模板用到的优先建桥） }
    names.Duplicates := dupIgnore;
    for i := 0 to FReport.Pages.Count - 1 do
      for j := 0 to FReport.Pages[i].Objects.Count - 1 do
      begin
        v := TfrView(FReport.Pages[i].Objects[j]);
        if v is TfrBandView then
        begin
          if (TfrBandView(v).Dataset <> '') and
             (names.IndexOf(TfrBandView(v).Dataset) < 0) then
            names.Add(TfrBandView(v).Dataset);
        end
        else if v is TlrCrossView then
        begin
          if (TlrCrossView(v).DataSet <> '') and
             (names.IndexOf(TlrCrossView(v).DataSet) < 0) then
            names.Add(TlrCrossView(v).DataSet);
        end;
      end;
    if Assigned(LWLazReportData) then
      LWLazReportData.GetDataSetNames(names);
    for k := 0 to names.Count - 1 do
      EnsureBridge(names[k]);
  finally
    names.Free;
  end;
end;

function IsInternalClass(const AC: string): Boolean;
var
  i: Integer;
begin
  for i := Low(LR_INTERNAL_CLASSES) to High(LR_INTERNAL_CLASSES) do
    if SameText(AC, LR_INTERNAL_CLASSES[i]) then Exit(True);
  Result := False;
end;

function TLWLazReportDoc.CreateView(APage: TfrPage; const AObj: TJSONObject;
  out AErr: string): TfrView;
var
  kind, cn: string;
begin
  Result := nil;
  AErr := '';
  kind := LowerCase(JStr(AObj, 'kind', 'memo'));
  cn := JStr(AObj, 'className', '');
  try
    if kind = 'band' then
      Result := TfrBandView.Create(APage)
    else if kind = 'memo' then
      Result := TfrMemoView.Create(APage)
    else if kind = 'picture' then
      Result := TfrPictureView.Create(APage)
    else if kind = 'line' then
      Result := TfrLineView.Create(APage)
    else if kind = 'subreport' then
      Result := TfrSubReportView.Create(APage)
    else if kind = 'shape' then
    begin
      Result := TfrShapeView.Create(APage);
      Result.Typ := gtAddIn;
    end
    else if kind = 'roundrect' then
    begin
      Result := TfrRoundRectView.Create(APage);
      Result.Typ := gtAddIn;
    end
    else if kind = 'checkbox' then
    begin
      Result := TfrCheckBoxView.Create(APage);
      Result.Typ := gtAddIn;
    end
    else if kind = 'barcode' then
    begin
      Result := TfrBarcodeView.Create(APage);
      Result.Typ := gtAddIn;
    end
    else if kind = 'cross' then
    begin
      Result := TlrCrossView.Create(APage);
      Result.Typ := gtAddIn;
    end
    else if cn <> '' then
      Result := frCreateObject(gtAddIn, cn, APage)   { 其它已注册的插入对象 }
    else
      AErr := '未知对象类型：' + kind;
  except
    on E: Exception do
    begin
      AErr := '创建对象失败（' + kind + '/' + cn + '）：' + E.Message;
      Result := nil;
    end;
  end;
end;

procedure TLWLazReportDoc.ApplyCommon(V: TfrView; const J: TJSONObject);
var
  a: TJSONArray;
  s: TStringList;
  i: Integer;
  fr: TfrFrameBorders;
begin
  V.Name := JStr(J, 'name', V.Name);
  V.Visible := JBool(J, 'visible', True);
  V.Left := JNum(J, 'left', V.Left);
  V.Top := JNum(J, 'top', V.Top);
  V.Width := JNum(J, 'width', V.Width);
  V.Height := JNum(J, 'height', V.Height);
  V.Tag := JStr(J, 'tag', '');
  V.URLInfo := JStr(J, 'urlinfo', '');
  V.Flags := Word(JInt(J, 'flags', V.Flags));
  V.FillColor := LWLazHexToColor(JStr(J, 'fillColor', LWLazColorToHex(V.FillColor)));
  V.FrameColor := LWLazHexToColor(JStr(J, 'frameColor', LWLazColorToHex(V.FrameColor)));
  V.FrameStyle := TfrFrameStyle(EnumVal(TypeInfo(TfrFrameStyle),
    JStr(J, 'frameStyle', 'frsSolid'), Ord(V.FrameStyle)));
  V.FrameWidth := JNum(J, 'frameWidth', V.FrameWidth);

  fr := [];
  a := JArr(J, 'frames');
  if a <> nil then
  begin
    if ArrHasStr(a, 'left') then Include(fr, frbLeft);
    if ArrHasStr(a, 'top') then Include(fr, frbTop);
    if ArrHasStr(a, 'right') then Include(fr, frbRight);
    if ArrHasStr(a, 'bottom') then Include(fr, frbBottom);
  end;
  V.Frames := fr;

  s := JArrStrings(J, 'restrictions');
  try
    V.Restrictions := [];
    for i := 0 to s.Count - 1 do
      case EnumVal(TypeInfo(TlrRestriction), s[i], -1) of
        0: V.Restrictions := V.Restrictions + [lrrDontModify];
        1: V.Restrictions := V.Restrictions + [lrrDontSize];
        2: V.Restrictions := V.Restrictions + [lrrDontMove];
        3: V.Restrictions := V.Restrictions + [lrrDontDelete];
      end;
  finally
    s.Free;
  end;

  { 几何属性之外的网格偏移（部分对象有） }
  if V is TfrMemoView then
  begin
    TfrMemoView(V).GapX := JInt(J, 'gapX', 0);
    TfrMemoView(V).GapY := JInt(J, 'gapY', 0);
  end;
end;

procedure TLWLazReportDoc.ApplyKind(V: TfrView; const J: TJSONObject);
var
  mv: TfrMemoView;
  bw: TfrBandView;
  pv: TfrPictureView;
  sv: TfrShapeView;
  cv: TfrCheckBoxView;
  bcv: TfrBarcodeView;
  xv: TlrCrossView;
  rv: TfrRoundRectView;
  sub: TfrSubReportView;
  f: TJSONObject;
  s: TStringList;
  st: TFontStyles;
  fl: Word;
  i: Integer;
  fs: string;
  m: TMemoryStream;
  g: TGraphic;
  ext: string;
begin
  { 波形段 }
  if V is TfrBandView then
  begin
    bw := TfrBandView(V);
    bw.BandType := TfrBandType(EnumVal(TypeInfo(TfrBandType),
      JStr(J, 'bandType', 'btMasterData'), Ord(bw.BandType)));
    bw.Dataset := JStr(J, 'dataset', '');
    bw.GroupCondition := JStr(J, 'groupCondition', '');
    bw.Child := JStr(J, 'child', '');
    bw.LinesPerPage := Word(JInt(J, 'linesPerPage', 0));

    fl := Word(JInt(J, 'flags', V.Flags));
    SetBit(fl, flBandNewPageAfterC, JBool(J, 'newPageAfter', False));
    SetBit(fl, flBandSubsetEmptyC, JBool(J, 'printIfSubsetEmpty', False));
    SetBit(fl, flBandPageBreakC, JBool(J, 'pageBreak', False));
    SetBit(fl, flBandFirstPageC, JBool(J, 'printOnFirstPage', False));
    SetBit(fl, flBandLastPageC, JBool(J, 'printOnLastPage', False));
    SetBit(fl, flBandRepeatHeaderC, JBool(J, 'repeatHeader', False));
    SetBit(fl, flBandChildNotVisC, JBool(J, 'printChildIfNotVisible', False));
    SetBit(fl, flStretchedC, JBool(J, 'stretched', False));
    V.Flags := fl;
  end;

  { 文本 / 圆角矩形（后者是 memo 后代） }
  if V is TfrMemoView then
  begin
    mv := TfrMemoView(V);
    mv.Memo.Text := JStr(J, 'text', mv.Memo.Text);
    if JStr(J, 'text', #1) = #1 then
      mv.Memo.Text := '';       { 显式 text:null 视为清空 }

    f := JObj(J, 'font');
    if f <> nil then
    begin
      mv.Font.Name := JStr(f, 'name', mv.Font.Name);
      mv.Font.Size := JInt(f, 'size', mv.Font.Size);
      mv.Font.Color := LWLazHexToColor(JStr(f, 'color', LWLazColorToHex(mv.Font.Color)));
      mv.Font.Charset := TFontCharset(JInt(f, 'charset', mv.Font.Charset));
      st := [];
      s := JArrStrings(f, 'style');
      try
        for i := 0 to s.Count - 1 do
        begin
          fs := LowerCase(s[i]);
          if (fs = 'bold') or (fs = 'fsbold') then Include(st, fsBold)
          else if (fs = 'italic') or (fs = 'fsitalic') then Include(st, fsItalic)
          else if (fs = 'underline') or (fs = 'fsunderline') then Include(st, fsUnderline)
          else if (fs = 'strikeout') or (fs = 'fsstrikeout') then Include(st, fsStrikeOut);
        end;
      finally
        s.Free;
      end;
      mv.Font.Style := st;
    end;

    mv.Alignment := TAlignment(EnumVal(TypeInfo(TAlignment),
      JStr(J, 'alignment', 'taLeftJustify'), Ord(mv.Alignment)));
    mv.Layout := TTextLayout(EnumVal(TypeInfo(TTextLayout),
      JStr(J, 'layout', 'tlTop'), Ord(mv.Layout)));
    mv.Angle := Byte(JInt(J, 'angle', mv.Angle));
    mv.Justify := JBool(J, 'justify', mv.Justify);
    mv.WordWrap := JBool(J, 'wordWrap', mv.WordWrap);
    mv.WordBreak := JBool(J, 'wordBreak', mv.WordBreak);
    mv.AutoSize := JBool(J, 'autoSize', mv.AutoSize);
    { 自动缩字：显式传 shrinkFont 就按它改，不传则保留 flags 里原有的位 }
    SetBit(mv.Flags, flShrinkFontC, JBool(J, 'shrinkFont', GetBit(mv.Flags, flShrinkFontC)));
    mv.HideDuplicates := JBool(J, 'hideDuplicates', mv.HideDuplicates);
    mv.HideZeroValues := JBool(J, 'hideZeros', mv.HideZeroValues);
    mv.ParagraphGap := JInt(J, 'paragraphGap', mv.ParagraphGap);
    mv.LineSpacing := JInt(J, 'lineSpacing', mv.LineSpacing);
    mv.BlankDispText := JStr(J, 'blankDispText', mv.BlankDispText);
    mv.DetailReport := JStr(J, 'detailReport', mv.DetailReport);
    mv.Cursor := TCursor(JInt(J, 'cursor', mv.Cursor));
    mv.Format := JInt(J, 'format', mv.Format);
    mv.FormatStr := JStr(J, 'formatStr', mv.FormatStr);

    mv.OnClick.Text := JStr(J, 'onClick', mv.OnClick.Text);
    mv.OnMouseEnter.Text := JStr(J, 'onMouseEnter', mv.OnMouseEnter.Text);
    mv.OnMouseLeave.Text := JStr(J, 'onMouseLeave', mv.OnMouseLeave.Text);

    f := JObj(J, 'highlight');
    if f <> nil then
    begin
      mv.HighlightStr := JStr(f, 'condition', '');
      mv.Highlight.FontStyle := Word(JInt(f, 'fontStyle', 0));
      mv.Highlight.FontColor := LWLazHexToColor(JStr(f, 'fontColor', 'none'));
      mv.Highlight.FillColor := LWLazHexToColor(JStr(f, 'fillColor', 'none'));
    end;

    if V is TfrRoundRectView then
    begin
      rv := TfrRoundRectView(V);
      rv.RoundRect := JBool(J, 'roundRect', True);
      rv.RoundRectCurve := JInt(J, 'roundRectCurve', 10);
      rv.ShadowWidth := JInt(J, 'shadowWidth', 0);
    end;
  end;

  if V is TfrPictureView then
  begin
    pv := TfrPictureView(V);
    pv.KeepAspect := JBool(J, 'keepAspect', True);
    pv.Centered := JBool(J, 'centered', False);
    pv.SharedName := JStr(J, 'sharedName', '');
    pv.DataField := JStr(J, 'dataField', '');
    f := JObj(J, 'picture');
    if (f <> nil) and (JStr(f, 'data', '') <> '') then
    begin
      ext := LowerCase(JStr(f, 'ext', 'png'));
      m := Base64ToStream(JStr(f, 'data', ''));
      try
        g := GraphicFromData(ext, m);
        if g <> nil then
        try
          g.LoadFromStream(m);
          pv.Picture.Assign(g);
        finally
          g.Free;
        end;
      except
        on E: Exception do
          FWarnings.Add('图片解码失败：' + E.Message);
      end;
      m.Free;
    end;
  end;

  if V is TfrShapeView then
    TfrShapeView(V).ShapeType := TfrShapeType(EnumVal(TypeInfo(TfrShapeType),
      JStr(J, 'shapeType', 'frstRectangle'), 0));

  if V is TfrCheckBoxView then
  begin
    cv := TfrCheckBoxView(V);
    cv.Checked := JBool(J, 'checked', False);
    cv.DataField := JStr(J, 'dataField', '');
  end;

  if V is TfrBarcodeView then
  begin
    bcv := TfrBarcodeView(V);
    bcv.BarType := TBarcodeType(EnumVal(TypeInfo(TBarcodeType),
      JStr(J, 'barType', 'bcCode128A'), Ord(bcv.BarType)));
    bcv.CheckSum := JBool(J, 'checkSum', False);
    bcv.ShowText := JBool(J, 'showText', True);
    bcv.Zoom := JNum(J, 'zoom', 1.0);
    bcv.Angle := JNum(J, 'angle', 0);
    if JStr(J, 'text', #1) <> #1 then
      bcv.Memo.Text := JStr(J, 'text', '');
  end;

  if V is TlrCrossView then
  begin
    xv := TlrCrossView(V);
    if JStr(J, 'dataset', '') <> '' then
      xv.DataSet := JStr(J, 'dataset', '');
    s := JArrStrings(J, 'cellFields');
    if s.Count > 0 then xv.CellFields.Text := s.Text;
    s.Free;
    s := JArrStrings(J, 'columnFields');
    if s.Count > 0 then xv.ColumnFields.Text := s.Text;
    s.Free;
    s := JArrStrings(J, 'rowFields');
    if s.Count > 0 then xv.RowFields.Text := s.Text;
    s.Free;
    xv.ShowColumnHeader := JBool(J, 'showColumnHeader', True);
    xv.ShowColumnTotal := JBool(J, 'showColumnTotal', True);
    xv.ShowCorner := JBool(J, 'showCorner', True);
    xv.ShowRowHeader := JBool(J, 'showRowHeader', True);
    xv.ShowRowTotal := JBool(J, 'showRowTotal', True);
    xv.ShowTitle := JBool(J, 'showTitle', True);
    xv.ShowGrandTotal := JBool(J, 'showGrandTotal', True);
    xv.ShowTotalCHCell := JBool(J, 'showTotalCHCell', True);
    xv.ShowTotalRHCell := JBool(J, 'showTotalRHCell', True);
  end;

  if V is TfrSubReportView then
  begin
    sub := TfrSubReportView(V);
    i := JInt(J, 'subPage', -1);
    if (i >= 0) and (i < FReport.Pages.Count) then
      sub.SubPage := FReport.Pages[i];
  end;
end;

function TLWLazReportDoc.Build(const AModel: TJSONObject; out AErr: string): Boolean;
var
  pages: TJSONArray;
  objs: TJSONArray;
  pj, oj, mj: TJSONObject;
  i, j: Integer;
  pg: TfrPage;
  v: TfrView;
  hasModel: Boolean;
begin
  Result := False;
  AErr := '';
  FWarnings.Clear;
  FBridges.Clear;

  hasModel := (AModel <> nil);
  if not hasModel then
  begin
    AErr := '模型为空';
    Exit;
  end;

  try
    FReport.Dataset := nil;
    FReport.Pages.Clear;

    FReport.Title := JStr(AModel, 'title', '');
    FReport.ReportAutor := JStr(AModel, 'author', '');
    FReport.Subject := JStr(AModel, 'subject', '');
    FReport.KeyWords := JStr(AModel, 'keywords', '');
    { 注释：ToModel 里一直有导出，但这里漏了回写，保存后重开会丢 }
    FReport.Comments.Text := JStr(AModel, 'comments', '');
    { 报表版本四段（原生"报表选项"对话框里有，且会写进 .lrf） }
    FReport.ReportVersionMajor := JStr(AModel, 'versionMajor', '');
    FReport.ReportVersionMinor := JStr(AModel, 'versionMinor', '');
    FReport.ReportVersionRelease := JStr(AModel, 'versionRelease', '');
    FReport.ReportVersionBuild := JStr(AModel, 'versionBuild', '');
    FReport.Script.Text := JStr(AModel, 'script', '');
    FReport.Variables.Text := JStr(AModel, 'variables', '');
    FReport.PrintToDefault := JBool(AModel, 'printToDefault', False);
    { 双遍排版：只有开了它，TfrReport 才会在第一遍结束记下总页数，
      [TOTALPAGES] 才是真值（否则恒为 0）。 }
    FReport.DoublePass := JBool(AModel, 'doublePass', False);

    pages := JArr(AModel, 'pages');
    if (pages = nil) or (pages.Count = 0) then
    begin
      AErr := '报表里没有任何页面';
      Exit;
    end;

    for i := 0 to pages.Count - 1 do
    begin
      if pages.Items[i].JSONType <> jtObject then Continue;
      pj := TJSONObject(pages.Items[i]);
      pg := FReport.Pages.Add('TfrPageReport');
      pg.Name := JStr(pj, 'name', 'Page' + IntToStr(i + 1));
      pg.Width := JInt(pj, 'width', 595);
      pg.Height := JInt(pj, 'height', 842);
      pg.pgSize := Word(JInt(pj, 'pgsize', 9));
      pg.Orientation := TPrinterOrientation(EnumVal(TypeInfo(TPrinterOrientation),
        JStr(pj, 'orientation', 'poPortrait'), Ord(pg.Orientation)));
      pg.UseMargins := JBool(pj, 'useMargins', True);
      pg.PrintToPrevPage := JBool(pj, 'printToPrevPage', False);
      pg.ColCount := JInt(pj, 'colCount', 0);
      pg.ColGap := JInt(pj, 'colGap', 0);
      pg.ColWidth := JInt(pj, 'colWidth', 0);
      pg.LayoutOrder := TLayoutOrder(EnumVal(TypeInfo(TLayoutOrder),
        JStr(pj, 'layoutOrder', 'loColumns'), 0));
      pg.WaterMarkText := JStr(pj, 'watermark', '');
      pg.Script.Text := JStr(pj, 'script', '');
      mj := JObj(pj, 'margins');
      if mj <> nil then
      begin
        pg.Margins.Left := JInt(mj, 'left', 36);
        pg.Margins.Top := JInt(mj, 'top', 36);
        pg.Margins.Right := JInt(mj, 'right', 36);
        pg.Margins.Bottom := JInt(mj, 'bottom', 36);
      end;

      objs := JArr(pj, 'objects');
      if objs <> nil then
        for j := 0 to objs.Count - 1 do
        begin
          if objs.Items[j].JSONType <> jtObject then Continue;
          oj := TJSONObject(objs.Items[j]);
          v := CreateView(pg, oj, AErr);
          if v = nil then
          begin
            if AErr = '' then AErr := '对象创建失败';
            Exit;
          end;
          try
            ApplyCommon(v, oj);
            ApplyKind(v, oj);
            if JStr(oj, 'name', '') = '' then
              v.Name := v.ClassName + IntToStr(v.ID);
          except
            on E: Exception do
            begin
              AErr := '应用对象属性失败（' + JStr(oj, 'name', '?') + '）：' +
                E.Message;
              Exit;
            end;
          end;
        end;
    end;

    { 数据集：先按模板里出现的名字，再问数据提供者有没有更多 }
    CollectDataSets;

    Result := True;
  except
    on E: Exception do
    begin
      AErr := E.ClassName + ': ' + E.Message;
      Result := False;
    end;
  end;
end;

function TLWLazReportDoc.LoadFile(const AFile: string; out AErr: string): Boolean;
begin
  Result := False;
  AErr := '';
  FWarnings.Clear;
  FBridges.Clear;
  if not FileExists(AFile) then
  begin
    AErr := '文件不存在：' + AFile;
    Exit;
  end;
  try
    FReport.Dataset := nil;
    FReport.Pages.Clear;
    FReport.LoadFromFile(AFile);
    Result := FReport.Pages.Count > 0;
    if not Result then
      AErr := '文件里没有页面：' + AFile
    else
      { 从 .lrf 直接打开时也必须建桥：否则主数据带打印 0 行、聚合全 0 }
      CollectDataSets;
  except
    on E: Exception do
      AErr := E.ClassName + ': ' + E.Message;
  end;
end;

function TLWLazReportDoc.SaveToFile(const AFile: string; out AErr: string): Boolean;
begin
  Result := False;
  AErr := '';
  try
    ForceDirectories(ExtractFileDir(AFile));
    FReport.SaveToFile(AFile);
    Result := FileExists(AFile);
    if not Result then
      AErr := '保存后文件不存在：' + AFile;
  except
    on E: Exception do
      AErr := E.ClassName + ': ' + E.Message;
  end;
end;

function TLWLazReportDoc.ObjToJSON(V: TfrView): TJSONObject;
var
  o: TJSONObject;
  a: TJSONArray;
  f: TJSONObject;
  mv: TfrMemoView;
  bw: TfrBandView;
  pv: TfrPictureView;
  cv: TfrCheckBoxView;
  bcv: TfrBarcodeView;
  xv: TlrCrossView;
  rv: TfrRoundRectView;
  m: TMemoryStream;
  st: TFontStyles;
  s: TStringList;
  kind: string;
  i: Integer;
begin
  o := TJSONObject.Create;
  kind := 'addin';
  if V is TfrBandView then kind := 'band'
  else if V is TfrRoundRectView then kind := 'roundrect'
  else if V is TfrMemoView then kind := 'memo'
  else if V is TfrPictureView then kind := 'picture'
  else if V is TfrLineView then kind := 'line'
  else if V is TfrSubReportView then kind := 'subreport'
  else if V is TfrShapeView then kind := 'shape'
  else if V is TfrCheckBoxView then kind := 'checkbox'
  else if V is TfrBarcodeView then kind := 'barcode'
  else if V is TlrCrossView then kind := 'cross';

  o.Add('kind', kind);
  o.Add('className', V.ClassName);
  o.Add('name', V.Name);
  o.Add('visible', V.Visible);
  o.Add('left', Trunc(V.Left));
  o.Add('top', Trunc(V.Top));
  o.Add('width', Trunc(V.Width));
  o.Add('height', Trunc(V.Height));
  o.Add('tag', V.Tag);
  o.Add('urlinfo', V.URLInfo);
  o.Add('flags', Integer(V.Flags));
  o.Add('streamMode', Ord(V.StreamMode));
  o.Add('fillColor', LWLazColorToHex(V.FillColor));
  o.Add('frameColor', LWLazColorToHex(V.FrameColor));
  o.Add('frameStyle', LWLazEnumName(TypeInfo(TfrFrameStyle), Ord(V.FrameStyle)));
  o.Add('frameWidth', V.FrameWidth);

  a := TJSONArray.Create;
  if frbLeft in V.Frames then a.Add('left');
  if frbTop in V.Frames then a.Add('top');
  if frbRight in V.Frames then a.Add('right');
  if frbBottom in V.Frames then a.Add('bottom');
  o.Add('frames', a);

  a := TJSONArray.Create;
  if lrrDontModify in V.Restrictions then a.Add('lrrDontModify');
  if lrrDontSize in V.Restrictions then a.Add('lrrDontSize');
  if lrrDontMove in V.Restrictions then a.Add('lrrDontMove');
  if lrrDontDelete in V.Restrictions then a.Add('lrrDontDelete');
  o.Add('restrictions', a);

  if V is TfrBandView then
  begin
    bw := TfrBandView(V);
    o.Add('bandType', LWLazEnumName(TypeInfo(TfrBandType), Ord(bw.BandType)));
    o.Add('dataset', bw.Dataset);
    o.Add('groupCondition', bw.GroupCondition);
    o.Add('child', bw.Child);
    o.Add('linesPerPage', bw.LinesPerPage);
    o.Add('newPageAfter', GetBit(V.Flags, flBandNewPageAfterC));
    o.Add('pageBreak', GetBit(V.Flags, flBandPageBreakC));
    o.Add('printIfSubsetEmpty', GetBit(V.Flags, flBandSubsetEmptyC));
    o.Add('printOnFirstPage', GetBit(V.Flags, flBandFirstPageC));
    o.Add('printOnLastPage', GetBit(V.Flags, flBandLastPageC));
    o.Add('repeatHeader', GetBit(V.Flags, flBandRepeatHeaderC));
    o.Add('printChildIfNotVisible', GetBit(V.Flags, flBandChildNotVisC));
    o.Add('stretched', GetBit(V.Flags, flStretchedC));
  end;

  if V is TfrMemoView then
  begin
    mv := TfrMemoView(V);
    o.Add('text', mv.Memo.Text);
    o.Add('gapX', mv.GapX);
    o.Add('gapY', mv.GapY);
    o.Add('alignment', LWLazEnumName(TypeInfo(TAlignment), Ord(mv.Alignment)));
    o.Add('layout', LWLazEnumName(TypeInfo(TTextLayout), Ord(mv.Layout)));
    o.Add('angle', Integer(mv.Angle));
    o.Add('justify', mv.Justify);
    o.Add('wordWrap', mv.WordWrap);
    o.Add('wordBreak', mv.WordBreak);
    o.Add('autoSize', mv.AutoSize);
    o.Add('shrinkFont', GetBit(V.Flags, flShrinkFontC));
    o.Add('hideDuplicates', mv.HideDuplicates);
    o.Add('hideZeros', mv.HideZeroValues);
    o.Add('paragraphGap', mv.ParagraphGap);
    o.Add('lineSpacing', mv.LineSpacing);
    o.Add('blankDispText', mv.BlankDispText);
    o.Add('detailReport', mv.DetailReport);
    o.Add('cursor', Integer(mv.Cursor));
    o.Add('format', mv.Format);
    o.Add('formatStr', mv.FormatStr);
    o.Add('onClick', mv.OnClick.Text);
    o.Add('onMouseEnter', mv.OnMouseEnter.Text);
    o.Add('onMouseLeave', mv.OnMouseLeave.Text);

    f := TJSONObject.Create;
    f.Add('name', mv.Font.Name);
    f.Add('size', mv.Font.Size);
    f.Add('color', LWLazColorToHex(mv.Font.Color));
    f.Add('charset', Integer(mv.Font.Charset));
    a := TJSONArray.Create;
    st := mv.Font.Style;
    if fsBold in st then a.Add('bold');
    if fsItalic in st then a.Add('italic');
    if fsUnderline in st then a.Add('underline');
    if fsStrikeOut in st then a.Add('strikeout');
    f.Add('style', a);
    o.Add('font', f);

    f := TJSONObject.Create;
    f.Add('condition', mv.HighlightStr);
    f.Add('fontStyle', Integer(mv.Highlight.FontStyle));
    f.Add('fontColor', LWLazColorToHex(mv.Highlight.FontColor));
    f.Add('fillColor', LWLazColorToHex(mv.Highlight.FillColor));
    o.Add('highlight', f);

    if V is TfrRoundRectView then
    begin
      rv := TfrRoundRectView(V);
      o.Add('roundRect', rv.RoundRect);
      o.Add('roundRectCurve', rv.RoundRectCurve);
      o.Add('shadowWidth', rv.ShadowWidth);
    end;
  end;

  if V is TfrPictureView then
  begin
    pv := TfrPictureView(V);
    o.Add('sharedName', pv.SharedName);
    o.Add('keepAspect', pv.KeepAspect);
    o.Add('centered', pv.Centered);
    o.Add('dataField', pv.DataField);
    if (pv.Picture.Graphic <> nil) and (not pv.Picture.Graphic.Empty) then
    begin
      m := TMemoryStream.Create;
      try
        pv.Picture.Graphic.SaveToStream(m);
        f := TJSONObject.Create;
        f.Add('ext', PictureTypeName(pv.Picture.Graphic));
        f.Add('data', StreamToBase64(m));
        o.Add('picture', f);
      finally
        m.Free;
      end;
    end;
  end;

  if V is TfrShapeView then
    o.Add('shapeType', LWLazEnumName(TypeInfo(TfrShapeType),
      Ord(TfrShapeView(V).ShapeType)));

  if V is TfrCheckBoxView then
  begin
    cv := TfrCheckBoxView(V);
    o.Add('checked', cv.Checked);
    o.Add('dataField', cv.DataField);
  end;

  if V is TfrBarcodeView then
  begin
    bcv := TfrBarcodeView(V);
    o.Add('barType', LWLazEnumName(TypeInfo(TBarcodeType), Ord(bcv.BarType)));
    o.Add('checkSum', bcv.CheckSum);
    o.Add('showText', bcv.ShowText);
    o.Add('zoom', bcv.Zoom);
    o.Add('angle', bcv.Angle);
    o.Add('text', bcv.Memo.Text);
  end;

  if V is TlrCrossView then
  begin
    xv := TlrCrossView(V);
    o.Add('dataset', xv.DataSet);
  end;

  if V is TlrCrossView then
  begin
    xv := TlrCrossView(V);
    a := TJSONArray.Create;
    s := TStringList.Create;
    try
      s.Assign(xv.CellFields);
      for i := 0 to s.Count - 1 do a.Add(s[i]);
    finally
      s.Free;
    end;
    o.Delete('cellFields');
    o.Add('cellFields', a);

    a := TJSONArray.Create;
    s := TStringList.Create;
    try
      s.Assign(xv.ColumnFields);
      for i := 0 to s.Count - 1 do a.Add(s[i]);
    finally
      s.Free;
    end;
    o.Add('columnFields', a);

    a := TJSONArray.Create;
    s := TStringList.Create;
    try
      s.Assign(xv.RowFields);
      for i := 0 to s.Count - 1 do a.Add(s[i]);
    finally
      s.Free;
    end;
    o.Add('rowFields', a);

    o.Add('showColumnHeader', xv.ShowColumnHeader);
    o.Add('showColumnTotal', xv.ShowColumnTotal);
    o.Add('showCorner', xv.ShowCorner);
    o.Add('showRowHeader', xv.ShowRowHeader);
    o.Add('showRowTotal', xv.ShowRowTotal);
    o.Add('showTitle', xv.ShowTitle);
    o.Add('showGrandTotal', xv.ShowGrandTotal);
    o.Add('showTotalCHCell', xv.ShowTotalCHCell);
    o.Add('showTotalRHCell', xv.ShowTotalRHCell);
  end;

  if V is TfrSubReportView then
    o.Add('subPage', TfrSubReportView(V).SubPage.PageIndex);

  Result := o;
end;

function TLWLazReportDoc.ToModel: TJSONObject;
var
  root, pj, mj: TJSONObject;
  pages, objs: TJSONArray;
  i, j: Integer;
  pg: TfrPage;
  v: TfrView;
begin
  root := TJSONObject.Create;
  root.Add('version', 31);
  root.Add('title', FReport.Title);
  root.Add('author', FReport.ReportAutor);
  root.Add('subject', FReport.Subject);
  root.Add('keywords', FReport.KeyWords);
  root.Add('comments', TrimRight(FReport.Comments.Text));
  root.Add('versionMajor', FReport.ReportVersionMajor);
  root.Add('versionMinor', FReport.ReportVersionMinor);
  root.Add('versionRelease', FReport.ReportVersionRelease);
  root.Add('versionBuild', FReport.ReportVersionBuild);
  { 只读展示用：原生报表选项里显示创建/最后修改日期 }
  root.Add('createDate', FormatDateTime('yyyy-mm-dd hh:nn:ss', FReport.ReportCreateDate));
  root.Add('lastChange', FormatDateTime('yyyy-mm-dd hh:nn:ss', FReport.ReportLastChange));
  root.Add('script', FReport.Script.Text);
  root.Add('variables', FReport.Variables.Text);
  root.Add('printToDefault', Boolean(FReport.PrintToDefault));
  root.Add('doublePass', Boolean(FReport.DoublePass));

  pages := TJSONArray.Create;
  for i := 0 to FReport.Pages.Count - 1 do
  begin
    pg := FReport.Pages[i];
    if not (pg is TfrPageReport) then Continue;
    pj := TJSONObject.Create;
    pj.Add('name', pg.Name);
    pj.Add('className', pg.ClassName);
    pj.Add('visible', pg.Visible);
    pj.Add('width', pg.Width);
    pj.Add('height', pg.Height);
    pj.Add('pgsize', Integer(pg.pgSize));
    pj.Add('orientation', LWLazEnumName(TypeInfo(TPrinterOrientation),
      Ord(pg.Orientation)));
    pj.Add('useMargins', pg.UseMargins);
    pj.Add('printToPrevPage', pg.PrintToPrevPage);
    pj.Add('colCount', pg.ColCount);
    pj.Add('colGap', pg.ColGap);
    pj.Add('colWidth', pg.ColWidth);
    pj.Add('layoutOrder', LWLazEnumName(TypeInfo(TLayoutOrder),
      Ord(pg.LayoutOrder)));
    pj.Add('watermark', pg.WaterMarkText);
    pj.Add('script', pg.Script.Text);

    mj := TJSONObject.Create;
    mj.Add('left', pg.Margins.Left);
    mj.Add('top', pg.Margins.Top);
    mj.Add('right', pg.Margins.Right);
    mj.Add('bottom', pg.Margins.Bottom);
    pj.Add('margins', mj);

    objs := TJSONArray.Create;
    for j := 0 to pg.Objects.Count - 1 do
    begin
      v := TfrView(pg.Objects[j]);
      if IsInternalClass(v.ClassName) then Continue;
      objs.Add(ObjToJSON(v));
    end;
    pj.Add('objects', objs);
    pages.Add(pj);
  end;
  root.Add('pages', pages);

  { 数据集 / 变量，供前端数据树与表达式编辑器使用（只读信息） }
  Result := root;
end;

procedure TLWLazReportDoc.FixForRender;
var
  i, j: Integer;
  o: TfrObject;
  mv: TfrMemoView;
  t: string;
begin
  { 空 memo 补空格：fcl-pdf 导出器直接取 ms[0]，空文本会 EStringListError }
  for i := 0 to FReport.Pages.Count - 1 do
    for j := 0 to FReport.Pages[i].Objects.Count - 1 do
    begin
      o := TfrObject(FReport.Pages[i].Objects[j]);
      if o is TfrMemoView then
      begin
        mv := TfrMemoView(o);
        t := mv.Memo.Text;
        if Trim(t) = '' then
          mv.Memo.Text := ' ';
      end;
    end;
end;

function TLWLazReportDoc.Prepare(out AErr: string): Boolean;
begin
  Result := False;
  AErr := '';
  try
    { 兜底：谁要是绕过 Build/LoadFile 直接塞了对象树进来，这里把数据集补上 }
    if FBridges.Count = 0 then CollectDataSets;
    FixForRender;
    Result := FReport.PrepareReport;
    if not Result then
      AErr := '排版失败：报表没有产生页面（检查波段是否覆盖了对象、数据集是否为空）';
  except
    on E: Exception do
      AErr := E.ClassName + ': ' + E.Message;
  end;
end;

function TLWLazReportDoc.PageCount: Integer;
begin
  Result := FReport.EMFPages.Count;
end;

function TLWLazReportDoc.PageSize(APage: Integer; out AW, AH: Integer): Boolean;
var
  pi: PfrPageInfo;
begin
  Result := False;
  AW := 0; AH := 0;
  if (APage < 0) or (APage >= FReport.EMFPages.Count) then Exit;
  pi := FReport.EMFPages[APage];
  AW := pi^.PrnInfo.PgW;
  AH := pi^.PrnInfo.PgH;
  Result := True;
end;

function TLWLazReportDoc.RenderPNG(APage, AZoom: Integer;
  const AOutFile: string; out AErr: string): Boolean;
var
  pi: PfrPageInfo;
  bmp: TBitmap;
  png: TPortableNetworkGraphic;
  w, h: Integer;
  z: Double;
  vis: Boolean;
begin
  Result := False;
  AErr := '';
  if (APage < 0) or (APage >= FReport.EMFPages.Count) then
  begin
    AErr := '页号越界：' + IntToStr(APage);
    Exit;
  end;
  z := AZoom / 100.0;
  if z <= 0 then z := 1;

  pi := FReport.EMFPages[APage];
  w := Round(pi^.PrnInfo.PgW * z);
  h := Round(pi^.PrnInfo.PgH * z);
  if (w <= 0) or (h <= 0) then
  begin
    AErr := '页面尺寸无效';
    Exit;
  end;

  bmp := TBitmap.Create;
  png := TPortableNetworkGraphic.Create;
  try
    try
      bmp.PixelFormat := pf24bit;
      bmp.SetSize(w, h);
      bmp.Canvas.Brush.Color := clWhite;
      bmp.Canvas.Brush.Style := bsSolid;
      bmp.Canvas.FillRect(0, 0, w, h);
      vis := pi^.Visible;
      pi^.Visible := True;
      try
        FReport.EMFPages.Draw(APage, bmp.Canvas, Rect(0, 0, w, h));
      finally
        pi^.Visible := vis;
      end;
      png.Assign(bmp);
      ForceDirectories(ExtractFileDir(AOutFile));
      png.SaveToFile(AOutFile);
      Result := FileExists(AOutFile);
      if not Result then
        AErr := 'PNG 写入失败：' + AOutFile;
    except
      on E: Exception do
        AErr := E.ClassName + ': ' + E.Message;
    end;
  finally
    png.Free;
    bmp.Free;
  end;
end;

function TLWLazReportDoc.ExportPDF(const AOutFile: string; out AErr: string): Boolean;
begin
  Result := False;
  AErr := '';
  try
    ForceDirectories(ExtractFileDir(AOutFile));
    Result := FReport.ExportTo(TlrPdfExportFilter, AOutFile);
    if not Result then
      AErr := 'PDF 导出失败（可能字体不可用）';
  except
    on E: Exception do
      AErr := E.ClassName + ': ' + E.Message;
  end;
end;

{ ================= 服务端路由 ================= }

const
  CTX_JSON = 'application/json; charset=utf-8';

var
  GAssetCache: TStringList = nil;   { 文件名 -> 内容（只读资源，进程内缓存） }

function ReadTextFile(const AFile: string; out AText: string): Boolean;
var
  fs: TFileStream;
  len: Int64;
begin
  Result := False;
  AText := '';
  if not FileExists(AFile) then Exit;
  fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyWrite);
  try
    len := fs.Size;
    SetLength(AText, len);
    if len > 0 then
      fs.ReadBuffer(AText[1], len);
    Result := True;
  finally
    fs.Free;
  end;
end;

function FindAsset(const AName: string): string;
var
  root: string;
begin
  Result := '';
  if (AName = '') or (Pos('..', AName) > 0) or (Pos('/', AName) > 0) or
     (Pos('\', AName) > 0) then Exit;
  root := '';
  try
    { 用 LWResolveRoot 而不是 LWDefaultRoot：后者要求"根目录下恰好一个
      ext-*"，仓库里同时有 ext-7.0.0 / ext-7.5.1 / ext-7.5.1-min 时会返回
      空串（demo 直接从 demos\<名字>\ 启动就踩这个）。LWResolveRoot 找不到
      根会退回 exe 目录，而 LWFindClientFile 从那个目录向上逐级找
      src\client，正好能命中仓库布局。 }
    root := LWResolveRoot('');
  except
    root := '';
  end;
  Result := LWFindClientFile(LR_DESIGNER_ASSETS + AName, root);
end;

{ 前置声明：ReplyFile 里要用它算版本指纹，实现写在下面 }
function LWLazFileSize(const AFile: string): Int64; forward;

procedure ReplyFile(A: TLWAjaxContext; const AName, AMime: string);
var
  p, txt, key: string;
  i: Integer;
begin
  if GAssetCache = nil then
    GAssetCache := TStringList.Create;

  p := FindAsset(AName);
  if p = '' then
  begin
    A.Text('资源不存在：' + AName, 404);
    A.ContentType := 'text/plain; charset=utf-8';
    Exit;
  end;

  { 缓存键带上文件字节数：改完 designer.js/css 重启都不用，下一次请求就会
    重新读盘（否则开发时改了样式页面永远是旧的那份，很费时间）。 }
  key := AName + '-' + IntToStr(LWLazFileSize(p));
  i := GAssetCache.IndexOfName(key);
  if i >= 0 then
  begin
    A.Text(GAssetCache.ValueFromIndex[i], 200);
    A.ContentType := AMime;
    Exit;
  end;

  if not ReadTextFile(p, txt) then
  begin
    A.Text('资源读取失败：' + AName, 500);
    Exit;
  end;

  if AName = 'designer.html' then
    { 页面里的 __VER__ 在服务端注入：改了 designer.js/css 以后浏览器不会
      继续吃旧缓存，又不用手工维护版本常量。用两个文件的字节数当指纹。 }
    txt := StringReplace(txt, '__VER__',
      IntToStr(LWLazFileSize(FindAsset('designer.js')) +
               LWLazFileSize(FindAsset('designer.css'))),
      [rfReplaceAll])
  else
    GAssetCache.Add(key + '=' + txt);

  A.Text(txt, 200);
  A.ContentType := AMime;
end;

function LWLazFileSize(const AFile: string): Int64;
var
  fs: TFileStream;
begin
  Result := 0;
  if not FileExists(AFile) then Exit;
  fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyWrite);
  try
    Result := fs.Size;
  finally
    fs.Free;
  end;
end;

function SafeReportName(const AName: string): string;
var
  s: string;
begin
  s := Trim(AName);
  s := ExtractFileName(s);
  s := StringReplace(s, '..', '', [rfReplaceAll]);
  Result := s;
end;

procedure TLWLazReportService.AddRoutes;
begin
  LWRegisterAjax('lazreport/designer', @AjaxDesigner);
  LWRegisterAjax('lazreport/asset', @AjaxAsset);
  LWRegisterAjax('lazreport/files', @AjaxFiles);
  LWRegisterAjax('lazreport/new', @AjaxNew);
  LWRegisterAjax('lazreport/open', @AjaxOpen);
  LWRegisterAjax('lazreport/save', @AjaxSave);
  LWRegisterAjax('lazreport/preview', @AjaxPreview);
  LWRegisterAjax('lazreport/pdf', @AjaxPDF);
  LWRegisterAjax('lazreport/data', @AjaxData);
end;

function TLWLazReportService.FullPath(const AName: string): string;
begin
  Result := FReportsDir + SafeReportName(AName);
end;

{ ---------- 端点：设计器页面与静态资源 ---------- }

procedure TLWLazReportService.AjaxDesigner(A: TLWAjaxContext);
begin
  ReplyFile(A, 'designer.html', 'text/html; charset=utf-8');
end;

procedure TLWLazReportService.AjaxAsset(A: TLWAjaxContext);
var
  f, mime: string;
begin
  f := A.Param('f', '');
  mime := 'text/plain; charset=utf-8';
  if LowerCase(ExtractFileExt(f)) = '.js' then mime := 'application/javascript; charset=utf-8'
  else if LowerCase(ExtractFileExt(f)) = '.css' then mime := 'text/css; charset=utf-8'
  else if LowerCase(ExtractFileExt(f)) = '.html' then mime := 'text/html; charset=utf-8';
  ReplyFile(A, f, mime);
end;

{ ---------- 端点：文件清单 ---------- }

procedure TLWLazReportService.AjaxFiles(A: TLWAjaxContext);
var
  sr: TSearchRec;
  arr: TJSONArray;
  o: TJSONObject;
  n: Integer;
begin
  arr := TJSONArray.Create;
  n := 0;
  if FindFirst(FReportsDir + '*.*', faAnyFile, sr) = 0 then
  try
    repeat
      if (sr.Attr and faDirectory) = 0 then
      begin
        if (LowerCase(ExtractFileExt(sr.Name)) = '.lrf') or
           (LowerCase(ExtractFileExt(sr.Name)) = '.frf') then
        begin
          o := TJSONObject.Create;
          o.Add('name', sr.Name);
          o.Add('size', Int64(sr.Size));
          o.Add('modified', DateTimeToStr(FileDateToDateTime(sr.Time)));
          o.Add('writable', LowerCase(ExtractFileExt(sr.Name)) = '.lrf');
          arr.Add(o);
          Inc(n);
        end;
      end;
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
  A.Json('{"ok":true,"dir":' + TJSONString.Create(FReportsDir).AsJSON +
    ',"count":' + IntToStr(n) + ',"files":' + arr.AsJSON + '}');
  arr.Free;
end;

{ ---------- 端点：新建报表（给设计器一份可用的骨架） ---------- }

procedure TLWLazReportService.AjaxNew(A: TLWAjaxContext);
var
  body: TJSONObject;
  doc: TLWLazReportDoc;
  model: TJSONObject;
  pg: TfrPage;
  band: TfrBandView;
  memo: TfrMemoView;
  err: string;
  title, ds, f1, f2, f3: string;
  names: TStringList;
begin
  body := A.JSONBody;
  try
    title := '新报表';
    ds := '';
    f1 := ''; f2 := ''; f3 := '';
    if body <> nil then
    begin
      title := JStr(body, 'title', title);
      ds := JStr(body, 'dataset', '');
      f1 := JStr(body, 'field1', '');
      f2 := JStr(body, 'field2', '');
      f3 := JStr(body, 'field3', '');
    end;
    if (ds = '') and Assigned(LWLazReportData) then
    begin
      { 没指定数据集就用第一个可用的，并取前三个字段做示例列 }
      names := TStringList.Create;
      try
        LWLazReportData.GetDataSetNames(names);
        if names.Count > 0 then
        begin
          ds := names[0];
          LWLazReportData.GetFields(ds, names);
          if names.Count > 0 then f1 := names[0];
          if names.Count > 1 then f2 := names[1];
          if names.Count > 2 then f3 := names[2];
        end;
      finally
        names.Free;
      end;
    end;

    doc := TLWLazReportDoc.Create;
    try
      doc.Report.Pages.Clear;
      pg := doc.Report.Pages.Add('TfrPageReport');
      pg.Name := 'Page1';
      pg.Width := 595;
      pg.Height := 842;
      pg.pgSize := 9;                    { Windows DMPAPER_A4 = 9 }
      pg.Orientation := poPortrait;
      pg.Margins.Left := 36;
      pg.Margins.Top := 36;
      pg.Margins.Right := 36;
      pg.Margins.Bottom := 36;

      { 报表标题 }
      band := TfrBandView.Create(pg);
      band.Name := 'ReportTitle1';
      band.BandType := btReportTitle;
      band.Top := 36;
      band.Height := 34;
      band.Width := 523;
      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoTitle';
      memo.Left := 36;
      memo.Top := 36;
      memo.Width := 523;
      memo.Height := 34;
      memo.Memo.Text := title;
      memo.Font.Name := 'SimHei';
      memo.Font.Size := 18;
      memo.Font.Style := [fsBold];
      memo.Alignment := taCenter;
      memo.Layout := tlCenter;

      { 页眉：列标题 }
      band := TfrBandView.Create(pg);
      band.Name := 'PageHeader1';
      band.BandType := btPageHeader;
      band.Top := 70;
      band.Height := 21;      { 70..91：与下面的主数据带留 1pt 空隙，见本单元头注释 }
      band.Width := 523;
      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoHead1';
      memo.Left := 36; memo.Top := 70; memo.Width := 200; memo.Height := 22;
      memo.Memo.Text := '项目';
      memo.Font.Name := 'SimHei'; memo.Font.Size := 10;
      memo.Frames := [frbBottom];
      memo.Layout := tlCenter;

      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoHead2';
      memo.Left := 236; memo.Top := 70; memo.Width := 160; memo.Height := 22;
      memo.Memo.Text := '数量';
      memo.Font.Name := 'SimHei'; memo.Font.Size := 10;
      memo.Alignment := taRightJustify;
      memo.Frames := [frbBottom];
      memo.Layout := tlCenter;

      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoHead3';
      memo.Left := 396; memo.Top := 70; memo.Width := 163; memo.Height := 22;
      memo.Memo.Text := '金额';
      memo.Font.Name := 'SimHei'; memo.Font.Size := 10;
      memo.Alignment := taRightJustify;
      memo.Frames := [frbBottom];
      memo.Layout := tlCenter;

      { 主数据带 }
      band := TfrBandView.Create(pg);
      band.Name := 'MasterData1';
      band.BandType := btMasterData;
      band.Top := 92;
      band.Height := 19;
      band.Width := 523;
      band.Dataset := ds;

      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoField1';
      memo.Left := 36; memo.Top := 92; memo.Width := 200; memo.Height := 20;
      if (ds <> '') and (f1 <> '') then
        memo.Memo.Text := '[' + ds + '."' + f1 + '"]';
      memo.Font.Name := 'SimHei'; memo.Font.Size := 10;
      memo.Layout := tlCenter;

      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoField2';
      memo.Left := 236; memo.Top := 92; memo.Width := 160; memo.Height := 20;
      if (ds <> '') and (f2 <> '') then
        memo.Memo.Text := '[' + ds + '."' + f2 + '"]';
      memo.Font.Name := 'SimHei'; memo.Font.Size := 10;
      memo.Alignment := taRightJustify;
      memo.Layout := tlCenter;

      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoField3';
      memo.Left := 396; memo.Top := 92; memo.Width := 163; memo.Height := 20;
      if (ds <> '') and (f3 <> '') then
        memo.Memo.Text := '[' + ds + '."' + f3 + '"]';
      memo.Font.Name := 'SimHei'; memo.Font.Size := 10;
      memo.Alignment := taRightJustify;
      memo.Layout := tlCenter;

      { 页脚 }
      band := TfrBandView.Create(pg);
      band.Name := 'PageFooter1';
      band.BandType := btPageFooter;
      band.Top := 770;
      band.Height := 20;
      band.Width := 523;
      memo := TfrMemoView.Create(pg);
      memo.Name := 'MemoPageNo';
      memo.Left := 36; memo.Top := 770; memo.Width := 523; memo.Height := 20;
      memo.Memo.Text := '第 [PAGE#] 页 / 共 [TOTALPAGES] 页';
      { [TOTALPAGES] 只有双遍排版才有值 }
      doc.Report.DoublePass := True;
      memo.Font.Name := 'SimHei'; memo.Font.Size := 9;
      memo.Alignment := taRightJustify;

      model := doc.ToModel;
    finally
      doc.Free;
    end;

    try
      A.Json('{"ok":true,"model":' + model.AsJSON + '}');
    finally
      model.Free;
    end;
  finally
    body.Free;
  end;
end;

{ ---------- 端点：打开 .lrf / .frf ---------- }

procedure TLWLazReportService.AjaxOpen(A: TLWAjaxContext);
var
  body: TJSONObject;
  doc: TLWLazReportDoc;
  model: TJSONObject;
  fn, err: string;
begin
  body := A.JSONBody;
  try
    fn := FullPath(JStr(body, 'file', ''));
  finally
    body.Free;
  end;
  if (fn = '') or (not FileExists(fn)) then
  begin
    A.Error('文件不存在：' + fn, 404);
    Exit;
  end;
  GLR.Enter;
  try
    doc := TLWLazReportDoc.Create;
    try
      if not doc.LoadFile(fn, err) then
      begin
        A.Error(err, 500);
        Exit;
      end;
      model := doc.ToModel;
    finally
      doc.Free;
    end;
  finally
    GLR.Leave;
  end;
  try
    A.Json('{"ok":true,"file":' + TJSONString.Create(ExtractFileName(fn)).AsJSON +
      ',"model":' + model.AsJSON + '}');
  finally
    model.Free;
  end;
end;

{ ---------- 端点：保存 .lrf ---------- }

procedure TLWLazReportService.AjaxSave(A: TLWAjaxContext);
var
  body: TJSONObject;
  model: TJSONObject;
  doc: TLWLazReportDoc;
  fn, name, err, old: string;
  ok: Boolean;
begin
  body := A.JSONBody;
  if body = nil then
  begin
    A.Error('请求体不是 JSON');
    Exit;
  end;
  try
    name := SafeReportName(JStr(body, 'file', ''));
    if name = '' then
    begin
      A.Error('缺少文件名');
      Exit;
    end;
    if LowerCase(ExtractFileExt(name)) <> '.lrf' then
      name := ChangeFileExt(name, '.lrf');
    model := JObj(body, 'model');
    if model = nil then
    begin
      A.Error('缺少 model');
      Exit;
    end;
    fn := FReportsDir + name;

    ok := False;
    err := '';
    GLR.Enter;
    old := GetCurrentDir;
    try
      try
        SetCurrentDir(ExtractFilePath(ExpandFileName(ParamStr(0))));
      except
      end;
      doc := TLWLazReportDoc.Create;
      try
        if doc.Build(model, err) then
          ok := doc.SaveToFile(fn, err);
      finally
        doc.Free;
      end;
      try
        SetCurrentDir(old);
      except
      end;
    finally
      GLR.Leave;
    end;

    if not ok then
    begin
      A.Error('保存失败：' + err, 500);
      Exit;
    end;
    A.Json('{"ok":true,"file":' + TJSONString.Create(name).AsJSON +
      ',"size":' + IntToStr(LWLazFileSize(fn)) + '}');
  finally
    body.Free;
  end;
end;

{ ---------- 端点：按模型排版并渲染 PNG ---------- }

procedure TLWLazReportService.AjaxPreview(A: TLWAjaxContext);
var
  body, model: TJSONObject;
  doc: TLWLazReportDoc;
  err, base, fn, url, tok: string;
  zoom, i, w, h, cnt: Integer;
  pages: TJSONArray;
  po: TJSONObject;
  old: string;
  ok: Boolean;
begin
  body := A.JSONBody;
  if body = nil then
  begin
    A.Error('请求体不是 JSON');
    Exit;
  end;
  ok := False;
  err := '';
  base := FormatDateTime('yyyymmdd_hhnnss', Now) + '_' +
    IntToHex(Random(MaxInt), 6);
  pages := TJSONArray.Create;
  cnt := 0;
  try
    model := JObj(body, 'model');
    if model = nil then
    begin
      A.Error('缺少 model');
      Exit;
    end;
    zoom := JInt(body, 'zoom', 130);
    if zoom < 40 then zoom := 40;
    if zoom > 400 then zoom := 400;

    GLR.Enter;
    old := GetCurrentDir;
    try
      try
        SetCurrentDir(ExtractFilePath(ExpandFileName(ParamStr(0))));
      except
      end;
      doc := TLWLazReportDoc.Create;
      try
        if not doc.Build(model, err) then
          ok := False
        else if not doc.Prepare(err) then
          ok := False
        else
        begin
          ok := True;
          cnt := doc.PageCount;
          for i := 0 to cnt - 1 do
          begin
            fn := FOutDir + base + '_' + IntToStr(i + 1) + '.png';
            if doc.RenderPNG(i, zoom, fn, err) then
            begin
              doc.PageSize(i, w, h);
              tok := LWDownloadRegister(fn, ExtractFileName(fn), 'image/png');
              url := '/lw/view?t=' + tok;
              po := TJSONObject.Create;
              po.Add('index', i);
              po.Add('w', w);
              po.Add('h', h);
              po.Add('img', fn);
              po.Add('url', url);
              pages.Add(po);
            end
            else
            begin
              ok := False;
              Break;
            end;
          end;
        end;

        if not ok then
        begin
          A.Json('{"ok":false,"err":' + TJSONString.Create(err).AsJSON +
            ',"warnings":' + TJSONArray.Create.AsJSON + '}');
          Exit;
        end;

        A.Json('{"ok":true,"pages":' + pages.AsJSON +
          ',"warnings":' + TJSONArray.Create.AsJSON + '}');
        pages := nil;   { 已交给响应串，别再释放 }
      finally
        doc.Free;
        try
          SetCurrentDir(old);
        except
        end;
      end;
    finally
      GLR.Leave;
    end;
  finally
    if pages <> nil then pages.Free;
    body.Free;
  end;
end;

{ ---------- 端点：导出 PDF ---------- }

procedure TLWLazReportService.AjaxPDF(A: TLWAjaxContext);
var
  body, model: TJSONObject;
  doc: TLWLazReportDoc;
  err, name, fn, tok: string;
  old: string;
  ok: Boolean;
begin
  body := A.JSONBody;
  if body = nil then
  begin
    A.Error('请求体不是 JSON');
    Exit;
  end;
  try
    model := JObj(body, 'model');
    if model = nil then
    begin
      A.Error('缺少 model');
      Exit;
    end;
    name := SafeReportName(JStr(body, 'name', 'report'));
    if name = '' then name := 'report';
    name := ChangeFileExt(name, '.pdf');

    ok := False;
    err := '';
    GLR.Enter;
    old := GetCurrentDir;
    try
      try
        SetCurrentDir(ExtractFilePath(ExpandFileName(ParamStr(0))));
      except
      end;
      doc := TLWLazReportDoc.Create;
      try
        if doc.Build(model, err) and doc.Prepare(err) then
        begin
          fn := FOutDir + FormatDateTime('yyyymmdd_hhnnss', Now) + '_' +
            IntToHex(Random(MaxInt), 6) + '.pdf';
          ok := doc.ExportPDF(fn, err);
        end;
      finally
        doc.Free;
      end;
      try
        SetCurrentDir(old);
      except
      end;
    finally
      GLR.Leave;
    end;

    if not ok then
    begin
      A.Error('导出失败：' + err, 500);
      Exit;
    end;
    tok := LWDownloadRegister(fn, name, 'application/pdf');
    A.Json('{"ok":true,"name":' + TJSONString.Create(name).AsJSON +
      ',"url":"/lw/download?t=' + tok + '"}');
  finally
    body.Free;
  end;
end;

{ ---------- 端点：数据字典 / 枚举 ---------- }

procedure TLWLazReportService.AjaxData(A: TLWAjaxContext);
var
  root, enums, o: TJSONObject;
  arr, a2: TJSONArray;
  dsn, flds: TStringList;
  i, j: Integer;
  et: PTypeInfo;
begin
  root := TJSONObject.Create;
  try
    root.Add('ok', True);

    { 数据集与字段 }
    arr := TJSONArray.Create;
    dsn := TStringList.Create;
    flds := TStringList.Create;
    try
      if Assigned(LWLazReportData) then
      begin
        LWLazReportData.GetDataSetNames(dsn);
        for i := 0 to dsn.Count - 1 do
        begin
          o := TJSONObject.Create;
          o.Add('name', dsn[i]);
          LWLazReportData.GetFields(dsn[i], flds);
          a2 := TJSONArray.Create;
          for j := 0 to flds.Count - 1 do a2.Add(flds[j]);
          o.Add('fields', a2);
          arr.Add(o);
        end;
      end;
    finally
      dsn.Free;
      flds.Free;
    end;
    root.Add('datasets', arr);

    { 内置变量 }
    a2 := TJSONArray.Create;
    a2.Add('PAGE#'); a2.Add('TOTALPAGES'); a2.Add('LINE#');
    a2.Add('LINETHROUGH#'); a2.Add('COLUMN#'); a2.Add('CURRENT#');
    a2.Add('DATE'); a2.Add('TIME');
    root.Add('builtinVars', a2);

    { 标准函数（lr_class TfrStdFunctionLibrary 里的清单） }
    arr := TJSONArray.Create;
    with TStringList.Create do
    try
      CommaText := 'SUM,COUNT,AVG,MIN,MAX,MINNUM,MAXNUM,DAYOF,MONTHOF,YEAROF,' +
        'STRTODATE,STRTOTIME,FORMATDATETIME,FORMATFLOAT,FORMATTEXT,' +
        'LENGTH,LOWERCASE,NAMECASE,TRIM,UPPERCASE,POS,COPY,STR,CRLF,' +
        'INT,ROUND,FRAC,MOD,IF,INPUT,MESSAGEBOX,NEWPAGE,NEWCOLUMN,STOPREPORT,SHOWBAND';
      for i := 0 to Count - 1 do
      begin
        o := TJSONObject.Create;
        o.Add('name', Strings[i]);
        o.Add('group', '');
        arr.Add(o);
      end;
    finally
      Free;
    end;
    root.Add('functions', arr);

    { 波段类型 }
    arr := TJSONArray.Create;
    for i := Low(LWBandNames) to High(LWBandNames) do
    begin
      o := TJSONObject.Create;
      o.Add('v', LWBandNames[i].V);
      o.Add('l', LWBandNames[i].Caption);
      arr.Add(o);
    end;
    root.Add('bandTypes', arr);

    { 枚举下拉 }
    enums := TJSONObject.Create;
    a2 := TJSONArray.Create;
    a2.Add(TJSONObject.Create(['v', 'taLeftJustify', 'l', '左']));
    a2.Add(TJSONObject.Create(['v', 'taCenter', 'l', '居中']));
    a2.Add(TJSONObject.Create(['v', 'taRightJustify', 'l', '右']));
    enums.Add('alignment', a2);
    a2 := TJSONArray.Create;
    a2.Add(TJSONObject.Create(['v', 'tlTop', 'l', '上']));
    a2.Add(TJSONObject.Create(['v', 'tlCenter', 'l', '居中']));
    a2.Add(TJSONObject.Create(['v', 'tlBottom', 'l', '下']));
    enums.Add('layout', a2);
    a2 := TJSONArray.Create;
    a2.Add(TJSONObject.Create(['v', 'frsSolid', 'l', '实线']));
    a2.Add(TJSONObject.Create(['v', 'frsDash', 'l', '虚线']));
    a2.Add(TJSONObject.Create(['v', 'frsDot', 'l', '点线']));
    a2.Add(TJSONObject.Create(['v', 'frsDashDot', 'l', '点划线']));
    a2.Add(TJSONObject.Create(['v', 'frsDashDotDot', 'l', '双点划线']));
    a2.Add(TJSONObject.Create(['v', 'frsDouble', 'l', '双线']));
    enums.Add('frameStyle', a2);
    a2 := TJSONArray.Create;
    a2.Add(TJSONObject.Create(['v', 'poPortrait', 'l', '纵向']));
    a2.Add(TJSONObject.Create(['v', 'poLandscape', 'l', '横向']));
    enums.Add('orientation', a2);
    a2 := TJSONArray.Create;
    a2.Add(TJSONObject.Create(['v', 'loColumns', 'l', '先列后行']));
    a2.Add(TJSONObject.Create(['v', 'loRows', 'l', '先行后列']));
    enums.Add('layoutOrder', a2);
    a2 := TJSONArray.Create;
    a2.Add(TJSONObject.Create(['v', 'frstRectangle', 'l', '矩形']));
    a2.Add(TJSONObject.Create(['v', 'frstRoundRect', 'l', '圆角矩形']));
    a2.Add(TJSONObject.Create(['v', 'frstEllipse', 'l', '椭圆']));
    a2.Add(TJSONObject.Create(['v', 'frstTriangle', 'l', '三角形']));
    a2.Add(TJSONObject.Create(['v', 'frstDiagonal1', 'l', '斜线＼']));
    a2.Add(TJSONObject.Create(['v', 'frstDiagonal2', 'l', '斜线／']));
    enums.Add('shapeType', a2);

    { 条码类型直接用 RTTI 枚举 }
    a2 := TJSONArray.Create;
    et := TypeInfo(TBarcodeType);
    i := 0;
    while GetEnumName(et, i) <> '' do
    begin
      o := TJSONObject.Create;
      o.Add('v', GetEnumName(et, i));
      o.Add('l', GetEnumName(et, i));
      a2.Add(o);
      Inc(i);
      if i > 200 then Break;
    end;
    enums.Add('barType', a2);

    root.Add('enums', enums);
    A.Json(root.AsJSON);
  finally
    root.Free;
  end;
end;

constructor TLWLazReportService.Create(const AReportsDir: string);
begin
  inherited Create;
  if AReportsDir <> '' then
    FReportsDir := IncludeTrailingPathDelimiter(AReportsDir)
  else if LWLazReportReportsDir <> '' then
    FReportsDir := IncludeTrailingPathDelimiter(LWLazReportReportsDir)
  else
    FReportsDir := IncludeTrailingPathDelimiter(
      ExtractFilePath(ExpandFileName(ParamStr(0))) + 'reports');
  FOutDir := IncludeTrailingPathDelimiter(
    ExtractFilePath(ExpandFileName(ParamStr(0))) + 'cache' + PathDelim + 'lazreport');
  ForceDirectories(FReportsDir);
  ForceDirectories(FOutDir);
  if GLR = nil then
    GLR := TCriticalSection.Create;
  AddRoutes;
end;

function LWLazReportStart(const AReportsDir: string): TLWLazReportService;
begin
  if GService = nil then
    GService := TLWLazReportService.Create(AReportsDir);
  Result := GService;
end;

initialization
  GLR := TCriticalSection.Create;
  GAssetCache := nil;

finalization
  GAssetCache.Free;
  GLR.Free;

end.
