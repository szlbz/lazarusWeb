{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwwriter
  ------------------------------------------------------------------
  LCL 控件树 -> JSON 组件树。

  这是整个框架的"翻译层"：把设计期拖出来的 TButton/TEdit/TStringGrid…
  连同坐标、字体、颜色、Tab 顺序、已挂接的事件名，翻译成浏览器端
  Ext JS 可以直接消费的结构。浏览器端只认这些 kind：

    form panel groupbox scrollbox frame label static
    button bitbtn speedbutton edit editbtn maskedit memo spin floatspin
    checkbox radio combo listbox grid drawgrid tree listview
    tabs tabctl tabsheet toolbar toolbutton statusbar progress trackbar image
    splitter
    dbgrid dbedit dbmemo dbcheckbox dbcombo     <- 数据感知控件
    htmlframe pdfframe                          <- 富内容显示（uniHTML/uniPDF）
    chart                                       <- 图表（uniChart，ext charts 包）
    dateedit timeedit datetimeedit              <- 日期/时间选择器（TDateEdit 族 /
                                                   DateTimeCtrls 的 TDateTimePicker）
    unknown

  任何未识别的控件都会退化成 'unknown'（渲染成一个带类名的占位框），
  而不是直接消失 —— 迁移时能立刻看出哪些控件还没适配。
}
unit lwwriter;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Variants, Graphics, Controls, Forms, StdCtrls, ExtCtrls, ComCtrls,
  Grids, Menus, Buttons, MaskEdit, Spin, CheckLst, ValEdit, TypInfo, LCLProc, fpjson,
  IntfGraphics, FPImage,
  EditBtn, GroupedEdit, DB, DBCtrls, DBGrids, lwbase, lwform, lwfileupload, lwdbnav, lwweb,
  lwchart, lwdbgrid, lwui, lwrlog, lwsidemenu, lwcaptcha, lwcamera, lwlang, lwdbtree,
  lwtreecols
  {$IFDEF LW_VIRTUALTREEVIEW}
  , lwvirtualtree, laz.virtualtrees
  {$ENDIF}
  ;

type
  { 审计 #6：会话级图片编码缓存回调。Writer 编码前先按"组件 + 内容指纹"查
    缓存，命中直接复用 data URI；未命中编码后回填。nil = 不缓存（兼容）。 }
  TLWImageCacheGet = function(AComp: TComponent; const AFingerprint: string;
    out AURI: string): Boolean of object;
  TLWImageCachePut = procedure(AComp: TComponent; const AFingerprint,
    AURI: string) of object;

  TLWWriter = class
  private
    FIds: TLWIdFunc;
    FImgCacheGet: TLWImageCacheGet;
    FImgCachePut: TLWImageCachePut;
    function NodeId(C: TComponent): Integer;
    function CaptionOf(C: TControl): string;
    { 控件的 ShowAccelChar 被显式关掉了吗（关掉时 Caption 里的 & 是字面量）}
    function AccelOff(C: TControl): Boolean;
    function WriteEvents(C: TComponent; AForceClick: Boolean): TJSONArray;
    function WriteChildren(WC: TWinControl): TJSONArray;
    function WriteMenuItems(MI: TMenuItem): TJSONArray;
    { 左侧折叠菜单（TLWSideMenu）：菜单树 + 单项图标（PNG data URI）}
    function WriteSideItems(MI: TMenuItem): TJSONArray;
    function WriteSideMenu(SM: TLWSideMenu): TJSONObject;
    function ImageFingerprint(B: TBitmap): string;
    function ImageURI(AComp: TComponent; AGraphic: TGraphic): string;
    function BitmapDataURI(AComp: TComponent; B: TBitmap): string;
    { ACropW>0 时只导出左侧 ACropW 像素（多态图取第一格） }
    function GlyphURI(AComp: TComponent; B: TBitmap; ACropW: Integer = 0): string;
    function FindSideMenu(AForm: TCustomForm): TLWSideMenu;
    function StatusPanels(SB: TStatusBar): TJSONArray;
    function StatusInfo(SB: TStatusBar; AForm: TCustomForm): TJSONObject;
    { 两级表头分组（TLWDBGrid.HeaderGroups）序列化为 t/a/n 三项的对象数组 }
    function HeaderGroupsJson(G: TLWDBGrid; AVisibleCols: Integer): TJSONArray;
    { 多级表头（TLWDBGrid.MultiTitle）：按 Caption 的 '|' 分层，
      生成 hrows（行矩阵，Alpine 用）与 htree（嵌套树，Ext 用） }
    procedure MultiTitleJson(G: TLWDBGrid; AVisibleCols: Integer;
      out ARows, ATree: TJSONArray);
    procedure WriteKindProps(C: TControl; const AKind: string; O: TJSONObject);
    procedure WriteKindPropsBody(C: TControl; const AKind: string; O: TJSONObject);
    function MakeBase(C: TControl; const AKind: string): TJSONObject;
    procedure WriteImage(C: TImage; O: TJSONObject);
    procedure WritePicture(AComp: TComponent; pic: TPicture;
      AStretch, ACenter: Boolean; O: TJSONObject);
    procedure WriteGrid(G: TStringGrid; O: TJSONObject);
    procedure WriteDrawGrid(G: TDrawGrid; O: TJSONObject);
    procedure WriteDBGrid(G: TDBGrid; O: TJSONObject);
    function DBCellsRow(G: TDBGrid; const AEtv: array of Byte;
      const AFilter: string; out AVisible: Boolean): TJSONArray;
    procedure WriteLookupCombo(L: TDBLookupComboBox; O: TJSONObject);
    procedure WriteLookupList(L: TDBLookupListBox; O: TJSONObject);
    procedure WriteLookupItems(AListSource: TDataSource;
      const AKeyField, AListField: string; O: TJSONObject);
    procedure WriteDBField(C: TControl; O: TJSONObject);
    procedure WriteTree(T: TTreeView; O: TJSONObject);
    procedure WriteListView(L: TListView; O: TJSONObject);
    function TreeNodeJson(T: TTreeView; N: TTreeNode;
      ADbTree: TLWDBTreeView; var ABudget: Integer;
      var ATruncated: Boolean): TJSONObject;
  public
    constructor Create(AIds: TLWIdFunc;
      AImgCacheGet: TLWImageCacheGet = nil;
      AImgCachePut: TLWImageCachePut = nil);
    destructor Destroy; override;
    function WriteForm(AForm: TCustomForm; AIsModal: Boolean): TJSONObject;
    function WriteControl(C: TControl): TJSONObject;
  end;

{ 临时剖析：按 kind 打印耗时（LW_KIND_PROF=1 时才有数据）}
procedure LWKindProfReport;

{ ---------------- 第三方控件绑定（运行期登记） ----------------

  KindOf 是一条编译期写死的 if 链，第三方控件没法"在外面写代码"接进来。
  这里开一张运行期登记表：业务工程在 TLWApp.Run 之前登记一次，就能让
  某个第三方类按指定 kind 下发，核心包不必为此引入第三方包依赖。

  AProps 为 nil 时只做 kind 映射——前提是该 kind 的浏览器渲染器只依赖
  基类属性（如 'label'）；有专属字段要下发时由回调自己往节点里写。

  匹配规则：沿 C 的类继承链从最派生往祖先走，第一个登记过的类胜出。
  所以 TMyChart 与 TChart 同时登记时，TMyChart 命中它自己那条。

  ⚠️ 登记必须发生在第一批请求之前（Run 之前）。表是只增链表，
     运行期读不加锁、节点永不释放，登记后有并发请求也不会读到半截数据。 }

type
  TLWKindPropsProc = procedure(C: TControl; O: TJSONObject);

procedure LWRegisterControlKind(AClass: TClass; const AKind: string;
  AProps: TLWKindPropsProc = nil);
{ 按登记表查 C 命中哪个 kind；未登记返回空串 }
function LWRegisteredKind(C: TControl): string;

{ 通用属性桥：按属性名把 published 属性读进 JSON 节点。
  字段名 = 属性名小写（前端按小写取值），取值规则：
    字符串 -> string；整数/浮点 -> number；布尔 -> bool；
    枚举 -> 名字串（TColor 特判成 #rrggbb）；TStrings -> 字符串数组；
    其余对象类属性（TFont/TPicture…）跳过，避免把整棵对象图拖进载荷。
  读不到的属性静默跳过：第三方控件的 published 表随版本变，不能因此失败。 }
procedure LWBindPublishedProps(C: TControl; O: TJSONObject;
  const AProps: array of string);

{ 审计 #8：htmlframe 内容可选消毒钩子。nil（默认）= 原样下发，保持兼容；
  业务/安全要求时赋一个函数指针即在服务端过滤 HTML。 }
var
  LWHTMLFrameSanitize: function(const AHTML: string): string = nil;

implementation

type
  { TCustomEditButton.ButtonCaption / ButtonWidth 在 LCL 里是 protected，
    跨单元读不到；用派生类重声明为 public（不改 LCL 源码） }
  TCustomEditButtonAccess = class(TCustomEditButton)
  public
    property ButtonCaption;
    property ButtonWidth;
  end;

{ ---- 多级表头（TLWDBGrid.MultiTitle）----
  EhLib 的 UseMultiTitle 用列标题里的 '|' 分层（'基本信息|姓名'），
  相邻同前缀的列自动合并。这里用同一套写法建树：
    hrows = [[{t,cs,rs,a}...]...]  每行一组单元格（Alpine 按行拼 <tr>）
    htree = [{t,a,n,c:[...]}]      嵌套结构（Ext 直接做 columns 嵌套） }

type
  TLWStringArray = array of string;

  TLWMTNode = class
  public
    Text: string;
    Leaf: Boolean;
    ColStart: Integer;
    ColCount: Integer;
    Children: TList;
    constructor Create(const AText: string);
    destructor Destroy; override;
    function AddChild(const AText: string): TLWMTNode;
    function LastChild: TLWMTNode;
  end;

constructor TLWMTNode.Create(const AText: string);
begin
  inherited Create;
  Text := AText;
  Children := TList.Create;
  ColStart := -1;
  ColCount := 0;
end;

destructor TLWMTNode.Destroy;
var
  i: Integer;
begin
  for i := 0 to Children.Count - 1 do
    TLWMTNode(Children[i]).Free;
  Children.Free;
  inherited Destroy;
end;

function TLWMTNode.AddChild(const AText: string): TLWMTNode;
begin
  Result := TLWMTNode.Create(AText);
  Children.Add(Result);
end;

function TLWMTNode.LastChild: TLWMTNode;
begin
  if Children.Count = 0 then Result := nil
  else Result := TLWMTNode(Children[Children.Count - 1]);
end;

function SplitMTitle(const S: string; out AParts: TLWStringArray): Integer;
var
  p, start, n: Integer;
begin
  SetLength(AParts, 0);
  n := 0;
  start := 1;
  for p := 1 to Length(S) + 1 do
    if (p > Length(S)) or (S[p] = '|') then
    begin
      if Trim(Copy(S, start, p - start)) <> '' then
      begin
        SetLength(AParts, n + 1);
        AParts[n] := Trim(Copy(S, start, p - start));
        Inc(n);
      end;
      start := p + 1;
    end;
  Result := n;
end;

function LastMTitlePart(const S: string): string;
var
  parts: TLWStringArray;
begin
  if SplitMTitle(S, parts) = 0 then Result := Trim(S)
  else Result := parts[High(parts)];
end;

function MTCountLeaves(N: TLWMTNode): Integer;
var
  i: Integer;
begin
  if N = nil then Exit(0);
  if N.Leaf then Exit(1);
  Result := 0;
  for i := 0 to N.Children.Count - 1 do
    Inc(Result, MTCountLeaves(TLWMTNode(N.Children[i])));
end;

procedure LayoutMTNode(N: TLWMTNode; ALevel, ADepth: Integer;
  var ACol: Integer; const ARows: array of TJSONArray);
var
  i, start: Integer;
  o: TJSONObject;
begin
  if N = nil then Exit;
  start := ACol;
  if N.Leaf then
  begin
    N.ColStart := ACol;
    N.ColCount := 1;
    o := TJSONObject.Create;
    o.Add('t', LWLangText(N.Text));
    o.Add('a', ACol);
    o.Add('cs', 1);
    o.Add('rs', ADepth - ALevel);
    ARows[ALevel].Add(o);
    Inc(ACol);
    Exit;
  end;
  N.ColCount := MTCountLeaves(N);
  if (N.Text <> '') and (N.ColCount > 0) and (ALevel < ADepth) then
  begin
    o := TJSONObject.Create;
    o.Add('t', LWLangText(N.Text));
    o.Add('cs', N.ColCount);
    o.Add('rs', 1);
    ARows[ALevel].Add(o);
  end;
  for i := 0 to N.Children.Count - 1 do
    LayoutMTNode(TLWMTNode(N.Children[i]), ALevel + 1, ADepth, ACol, ARows);
  N.ColStart := start;
end;

function MTNodeJson(N: TLWMTNode): TJSONObject;
var
  i: Integer;
  arr: TJSONArray;
begin
  Result := TJSONObject.Create;
  Result.Add('t', LWLangText(N.Text));
  Result.Add('a', N.ColStart);
  Result.Add('n', N.ColCount);
  if not N.Leaf then
  begin
    arr := TJSONArray.Create;
    for i := 0 to N.Children.Count - 1 do
      arr.Add(MTNodeJson(TLWMTNode(N.Children[i])));
    Result.Add('c', arr);
  end;
end;

{ ---- 临时剖析：按 kind 累计 WriteKindProps 的耗时（LW_KIND_PROF=1 打开）---- }
var
  GKindProfOn: Boolean = False;
  GKindProfInit: Boolean = False;
  GKindT0: Int64 = 0;
  GWalkT0: Int64 = 0;
  GKindNames: array of string;
  GKindCnt: array of Integer;
  GKindUS: array of Int64;

procedure KindProfAdd(const AKind: string; AUS: Int64);
var
  i: Integer;
begin
  if not GKindProfOn then Exit;
  for i := 0 to High(GKindNames) do
    if GKindNames[i] = AKind then
    begin
      Inc(GKindCnt[i]);
      Inc(GKindUS[i], AUS);
      Exit;
    end;
  i := Length(GKindNames);
  SetLength(GKindNames, i + 1);
  SetLength(GKindCnt, i + 1);
  SetLength(GKindUS, i + 1);
  GKindNames[i] := AKind;
  GKindCnt[i] := 1;
  GKindUS[i] := AUS;
end;

procedure KindProfStart;
begin
  if not GKindProfInit then
  begin
    GKindProfInit := True;
    GKindProfOn := GetEnvironmentVariable('LW_KIND_PROF') <> '';
  end;
  if not GKindProfOn then Exit;
  GKindT0 := LWNowUS;
end;

procedure KindProfStop(const AKind: string);
begin
  if not GKindProfOn then Exit;
  KindProfAdd(AKind, LWNowUS - GKindT0);
end;

procedure LWKindProfReport;
var
  i, j: Integer;
  s: string;
  n: string;
  c: Integer;
  u: Int64;
begin
  if High(GKindNames) < 0 then Exit;
  for i := 0 to High(GKindNames) - 1 do
    for j := 0 to High(GKindNames) - 1 - i do
      if GKindUS[j] < GKindUS[j + 1] then
      begin
        n := GKindNames[j]; GKindNames[j] := GKindNames[j + 1]; GKindNames[j + 1] := n;
        c := GKindCnt[j]; GKindCnt[j] := GKindCnt[j + 1]; GKindCnt[j + 1] := c;
        u := GKindUS[j]; GKindUS[j] := GKindUS[j + 1]; GKindUS[j + 1] := u;
      end;
  s := '';
  for i := 0 to High(GKindNames) do
    s := s + GKindNames[i] + '=' + IntToStr(GKindCnt[i]) + '/' + IntToStr(GKindUS[i]) + 'us ';
  WriteLn(StdErr, '[kindprof] ' + s);
end;


{ 控件内部自己造出来的辅助控件（如 TStringGrid 的 TStringCellEditor），
  它们不出现在对象检视器里，也不应该发到浏览器 }
function IsInternalControl(C: TControl): Boolean;
begin
  Result :=
    C.ClassNameIs('TStringCellEditor') or
    C.ClassNameIs('TMemoCellEditor') or
    C.ClassNameIs('TGridEdit') or
    C.ClassNameIs('TListHotTrackEntry') or
    C.ClassNameIs('THeaderControl') or
    { TDBNavigator 内部生成的按钮：navigator 自己以 buttons 数组下发 }
    C.ClassNameIs('TDBNavButton') or
    C.ClassNameIs('TDBNavFocusableButton') or
    { DateTimeCtrls 的 TDateTimePicker 内部自带的下拉箭头按钮与上下箭头：
      控件本体按 datetimeedit 下发，这两个内部件不能发（否则浏览器里多出
      一个带类名的占位框） }
    C.ClassNameIs('TDTSpeedButton') or
    C.ClassNameIs('TDTUpDown') or
    { TRadioGroup / TCheckGroup 内部生成的单选/复选按钮：
      组控件自己以 items/checked 数组下发，不发这些子控件 }
    ((C.Parent <> nil) and
     ((C.Parent is TCustomRadioGroup) or (C.Parent is TCustomCheckGroup) or
      { TCustomEditButton 族内部生成的编辑器与"…"按钮：控件本体以
        editbtn 下发，这些子控件不能发（否则多了两个无名杂散节点） }
      (C.Parent is TCustomAbstractGroupedEdit)));
  { TTabControl 内部用 TCustomNotebook + TTabSheet 实现：内部页签控件
    全部以 Owner=TTabControl 挂在设计器控件之外，tabctl 自己用
    tabitems 下发页签文字，这些内部件不能发 }
  if (C.Owner <> nil) and (C.Owner is TTabControl) then Exit(True);
  Result := Result or C.ClassNameIs('TNoteBookStringsTabControl');
end;

{ ---------------- 第三方控件登记表（只增链表，节点不释放） ---------------- }

type
  PLWKindEntry = ^TLWKindEntry;
  TLWKindEntry = record
    Cls: TClass;
    Kind: string;
    Props: TLWKindPropsProc;
    Next: PLWKindEntry;
  end;

var
  GLwKindHead: PLWKindEntry = nil;

procedure LWRegisterControlKind(AClass: TClass; const AKind: string;
  AProps: TLWKindPropsProc);
var
  e: PLWKindEntry;
begin
  if (AClass = nil) or (AKind = '') then Exit;
  New(e);
  e^.Cls := AClass;
  e^.Kind := AKind;
  e^.Props := AProps;
  { 头插。登记只在 Run 之前发生（单线程），读者要么看到空表，
    要么看到一条字段已写完的完整节点；节点永不释放，所以无需加锁 }
  e^.Next := GLwKindHead;
  GLwKindHead := e;
end;

{ 沿类继承链从最派生往祖先找，第一个命中即返回 —— 派生类自动优先 }
function LwFindKindEntry(C: TControl): PLWKindEntry;
var
  p: TClass;
  e: PLWKindEntry;
begin
  Result := nil;
  if (C = nil) or (GLwKindHead = nil) then Exit;
  p := C.ClassType;
  while p <> nil do
  begin
    e := GLwKindHead;
    while e <> nil do
    begin
      if e^.Cls = p then Exit(e);
      e := e^.Next;
    end;
    p := p.ClassParent;
  end;
end;

function LWRegisteredKind(C: TControl): string;
var
  e: PLWKindEntry;
begin
  e := LwFindKindEntry(C);
  if e <> nil then Result := e^.Kind else Result := '';
end;

procedure LWBindPublishedProps(C: TControl; O: TJSONObject;
  const AProps: array of string);
var
  i, j: Integer;
  pi: PPropInfo;
  pt: PTypeInfo;
  obj: TObject;
  ts: TStrings;
  arr: TJSONArray;
  key: string;
begin
  if (C = nil) or (O = nil) then Exit;
  for i := Low(AProps) to High(AProps) do
  begin
    pi := GetPropInfo(C, AProps[i]);
    if pi = nil then Continue;
    pt := pi^.PropType;
    key := LowerCase(pi^.Name);
    try
      case pt^.Kind of
        tkSString, tkAString, tkUString, tkWString, tkLString:
          O.Add(key, GetStrProp(C, pi));
        tkBool:
          O.Add(key, GetOrdProp(C, pi) <> 0);
        tkInteger:
          O.Add(key, GetOrdProp(C, pi));
        tkInt64, tkQWord:
          O.Add(key, GetInt64Prop(C, pi));
        tkFloat:
          O.Add(key, GetFloatProp(C, pi));
        tkEnumeration:
          { TColor 是枚举的别名，直接发名字前端认不出颜色 }
          if pt = TypeInfo(TColor) then
            O.Add(key, ColorToCSS(TColor(GetOrdProp(C, pi))))
          else
            O.Add(key, GetEnumName(pt, GetOrdProp(C, pi)));
        tkClass:
          begin
            obj := GetObjectProp(C, pi);
            if obj is TStrings then
            begin
              ts := TStrings(obj);
              arr := TJSONArray.Create;
              for j := 0 to ts.Count - 1 do
                arr.Add(ts[j]);
              O.Add(key, arr);
            end;
          end;
      else
        { tkSet / tkMethod / 其它对象类属性：不下发 }
      end;
    except
      on E: Exception do
        LWLogFmt('[bind] 属性 %s 读取失败（%s）: %s',
          [pi^.Name, C.ClassName, E.Message]);
    end;
  end;
end;

function KindOf(C: TControl): string;
var
  e: PLWKindEntry;
begin
  { 第三方登记优先：登记过的类直接用自己的 kind，不进下面这条长链，
    也就不受"派生类必须排在祖先之前"的顺序约束 }
  e := LwFindKindEntry(C);
  if e <> nil then Exit(e^.Kind);
  { DB 感知控件必须排在同族的普通控件之前判断：
    TDBEdit/TDBMemo/TDBCheckBox/TDBComboBox 都不是 TEdit/TMemo/TCheckBox/TComboBox，
    但保持这个顺序可以避免以后换实现时踩坑 }
  if C is TDBGrid then Result := 'dbgrid'
  else if C is TDBNavigator then Result := 'dbnav'
  { TLWCamera 是 TLWFileUpload 的后代：必须排在它前面，
    否则相机会被当成普通上传按钮（丢 capture，移动端点开是文件管理器） }
  else if C is TLWCamera then Result := 'camera'
  else if C is TLWFileUpload then Result := 'fileupload'
  else if C is TDBEdit then Result := 'dbedit'
  else if C is TDBMemo then Result := 'dbmemo'
  else if C is TDBCheckBox then Result := 'dbcheckbox'
  else if C is TDBComboBox then Result := 'dbcombo'
  { TDBText 就是"显示字段值的标签"，直接复用 label 渲染 }
  else if C is TDBText then Result := 'label'
  else if C is TDBListBox then Result := 'dblistbox'
  else if C is TDBLookupListBox then Result := 'dblookuplist'
  else if C is TDBLookupComboBox then Result := 'dblookup'
  else if C is TDBRadioGroup then Result := 'dbradiogroup'
  else if C is TDBImage then Result := 'dbimage'
  { 顺序敏感：TRadioGroup/TCheckGroup 会落进 groupbox、TCheckListBox 会
    落进 listbox、TValueListEditor 会落进 grid —— 必须先判。
    TLWHTMLFrame/TLWPDFFrame/TLWChart 是 TCustomPanel 后代，也必须先判；
    TDateEdit 族是 TCustomEditButton（TCustomEdit）后代，也要先判 }
  { TLWCaptcha 是 TGraphicControl 后代：必须排在所有标准控件判断之前，
    否则会落到 unknown 占位框 }
  else if C is TLWCaptcha then Result := 'captcha'
  else if C is TLWHTMLFrame then Result := 'htmlframe'
  else if C is TLWPDFFrame then Result := 'pdfframe'
  else if C is TLWChart then Result := 'chart'
  else if C is TLWGauge then Result := 'gauge'
  else if C is TLWColorPicker then Result := 'color'
  else if C is TTimeEdit then Result := 'timeedit'
  else if C is TDateEdit then Result := 'dateedit'
  { TCustomEditButton 的其余后代（TFileNameEdit / TDirectoryEdit /
    TCalcEdit…）：带"…按钮"的单行编辑框。不识别时它们退化成 unknown
    占位框，还会把内部的 TEdit/TSpeedButton 泄漏成两个杂散节点 }
  else if C is TCustomEditButton then Result := 'editbtn'
  else if C is TValueListEditor then Result := 'valeditor'
  else if C is TRadioGroup then Result := 'radiogroup'
  else if C is TCheckGroup then Result := 'checkgroup'
  else if C is TCheckListBox then Result := 'checklistbox'
  else if C is TPageControl then Result := 'tabs'
  else if C is TTabSheet then Result := 'tabsheet'
  { TTabControl（不是 TPageControl）：Tabs 字符串列表 + 一块公共客户区，
    没有 TTabSheet 子对象。单独成 kind，浏览器端用单卡片 tabpanel 渲染 }
  else if C is TTabControl then Result := 'tabctl'
  else if C is TStringGrid then Result := 'grid'
  else if C is TDrawGrid then Result := 'drawgrid'
  else if C is TTreeView then Result := 'tree'
  {$IFDEF LW_VIRTUALTREEVIEW}
  else if C is TBaseVirtualTree then Result := 'tree'
  {$ENDIF}
  else if C is TListView then Result := 'listview'
  else if C is TToolBar then Result := 'toolbar'
  else if C is TToolButton then Result := 'toolbutton'
  else if C is TStatusBar then Result := 'statusbar'
  else if C is TProgressBar then Result := 'progress'
  else if C is TTrackBar then Result := 'trackbar'
  else if C is TUpDown then Result := 'updown'
  else if C is TMemo then Result := 'memo'
  else if C is TMaskEdit then Result := 'maskedit'
  else if C is TSpinEdit then Result := 'spin'
  else if C is TFloatSpinEdit then Result := 'floatspin'
  else if C is TEdit then Result := 'edit'
  else if C is TCustomEdit then Result := 'edit'   { TLabeledEdit / TFileNameEdit / TDateEdit … }
  else if C is TComboBox then Result := 'combo'
  else if C is TListBox then Result := 'listbox'
  { TToggleBox 是 TCustomCheckBox 后代而非 TButton —— 不识别会落 unknown。
    语义是"可保持按下"的按钮：按 button 渲染，Checked 作 down 下发 }
  else if C is TToggleBox then Result := 'button'
  else if C is TCheckBox then Result := 'checkbox'
  else if C is TRadioButton then Result := 'radio'
  else if C is TGroupBox then Result := 'groupbox'
  else if C is TScrollBox then Result := 'scrollbox'
  else if C is TPanel then Result := 'panel'
  else if C is TImage then Result := 'image'
  { TLabeledEdit 的标签是 TBoundLabel（TLabel 后代）。不识别时会渲染成
    (0,0) 处的 unknown 占位框、'姓名' 之类文字整个丢失 }
  else if C is TBoundLabel then Result := 'label'
  else if C is TLabel then Result := 'label'
  else if C is TStaticText then Result := 'static'
  else if C is TBitBtn then Result := 'bitbtn'
  { TCustomButton 覆盖 TToggleBox / TColorButton —— 它们不是 TButton/
    TBitBtn/TSpeedButton，之前落 unknown。按普通按钮渲染，TToggleBox
    另发 down（Checked）恢复"可保持按下"的语义 }
  else if C is TCustomButton then Result := 'button'
  else if C is TButton then Result := 'button'
  else if C is TSpeedButton then Result := 'speedbutton'
  else if C is TSplitter then Result := 'splitter'
  else if C is TBevel then Result := 'bevel'
  else if C is TShape then Result := 'shape'
  else if C is TFrame then Result := 'frame'
  else if C is TCustomForm then Result := 'form'
  else Result := 'unknown';
end;

constructor TLWWriter.Create(AIds: TLWIdFunc;
  AImgCacheGet: TLWImageCacheGet; AImgCachePut: TLWImageCachePut);
begin
  inherited Create;
  FIds := AIds;
  FImgCacheGet := AImgCacheGet;
  FImgCachePut := AImgCachePut;
end;

destructor TLWWriter.Destroy;
begin
  inherited Destroy;
end;

function TLWWriter.NodeId(C: TComponent): Integer;
begin
  if not Assigned(FIds) then Exit(0);
  Result := FIds(C);
end;

function TLWWriter.CaptionOf(C: TControl): string;
var
  s: string;
begin
  Result := '';
  if IsPublishedProp(C, 'Caption') then
    s := GetStrProp(C, 'Caption')
  else
    Exit;
  { Caption 只是"设计期占位标题"的容器才吞掉：TPanel/TScrollBox/TFrame 在 lfm
    里常见的 Caption 就是控件名，渲染出来会在面板顶上多出一行莫名其妙的名字。
    这条**只对容器成立**。早先不分控件类型一律吞 `Caption = Name`，于是新建
    窗体上默认的 Button1 / CheckBox1 / RadioButton1 / Label1（LCL 建出来时
    Caption 就等于控件名）在浏览器里全是空白 —— 客户端的 panel/scrollbox/
    frame 分支本来就有同样的 name 过滤，服务端这里对齐即可（坑 173）。 }
  if (C is TPanel) or (C is TScrollBox) or (C is TFrame) then
  begin
    if s = C.Name then Exit;
    if SameText(s, 'pnl' + C.Name) then Exit;
  end;
  { 多语言：界面文本在"输出这一刻"查 PO（msgid 就是中文原文），
    所以同一个进程里中英文会话可以并存，也不需要改任何业务代码 }
  Result := LWLangText(s);
end;

{ LCL 里「& 是加速键」这件事是分控件决定的：TLabel/TStaticText/TPanel/
  TButton/TCheckBox/TSpeedButton… 都有 published 的 ShowAccelChar，默认 True；
  显式设成 False 时 Caption 里的 & 就是字面量（"A && B" 原样显示）。
  浏览器端默认按加速键解析，只有这里返回 True 才下发 acc=0 让它照字面画。 }
function TLWWriter.AccelOff(C: TControl): Boolean;
var
  pi: PPropInfo;
begin
  Result := False;
  if C = nil then Exit;
  pi := GetPropInfo(C, 'ShowAccelChar');
  if pi <> nil then
    Result := GetOrdProp(C, pi) = 0;
end;

function TLWWriter.WriteEvents(C: TComponent; AForceClick: Boolean): TJSONArray;
var
  PL: PPropList;
  n, i: Integer;
  M: TMethod;
  evT0: Int64;
begin
  Result := TJSONArray.Create;
  if C = nil then Exit;
  if GKindProfOn then
    evT0 := LWNowUS;
  n := GetPropList(C, PL);
  if n > 0 then
  begin
    try
      for i := 0 to n - 1 do
        if PL^[i]^.PropType^.Kind = tkMethod then
        begin
          M := GetMethodProp(C, PL^[i]);
          if Assigned(M.Code) and IsLWClickEvent(PL^[i]^.Name) then
            JArrAddStr(Result, PL^[i]^.Name);
        end;
    finally
      FreeMem(PL);
    end;
  end;
  if AForceClick and (not JArrHasStr(Result, 'OnClick')) then
    JArrAddStr(Result, 'OnClick');
  if GKindProfOn then
    KindProfAdd('~events', LWNowUS - evT0);
end;

{ C 所在的根窗体（沿 Parent 走到顶；nogui 下 Owner 一般也是窗体）。
  取不到返回 nil —— 调用方必须容错。 }
function RootFormOf(C: TControl): TCustomForm;
var
  p: TWinControl;
begin
  Result := nil;
  p := C.Parent;
  while p <> nil do
  begin
    if p is TCustomForm then
      Exit(TCustomForm(p));
    p := p.Parent;
  end;
  if (C.Owner <> nil) and (C.Owner is TCustomForm) then
    Result := TCustomForm(C.Owner);
end;

function TLWWriter.MakeBase(C: TControl; const AKind: string): TJSONObject;
var
  o: TJSONObject;
  force: Boolean;
  fm: TCustomForm;
  dx, dy: Integer;
begin
  o := TJSONObject.Create;
  o.Add('id', NodeId(C));
  o.Add('kind', AKind);
  o.Add('name', C.Name);
  o.Add('cls', C.ClassName);
  o.Add('x', C.Left);
  o.Add('y', C.Top);
  o.Add('w', C.Width);
  o.Add('h', C.Height);
  { TGroupBox 的客户区不是"控件左上角那一块"：LCL 把它定义成框线以内
    （lcl/interfaces/win32/win32proc.pp 的 GetLCLClientBoundsOffset：
    Top = TMHeight+3、Left = 2、Right = -2、Bottom = -2）。于是——
      · 框线不在控件顶边，而在标题带的中线上（Windows 的 BS_GROUPBOX 就这么画）；
      · 标题文字压在框线上，框线在文字处断开；
      · 子控件坐标从客户区原点算起，比控件左上角低 TMHeight+3。
    浏览器端没有字体度量可用，这组内缩只能服务端算好下发：
    ClientWidth/ClientHeight 就是 LCL 算出来的客户区（LFM 里也带着），相减即得。
    标题带下沿固定占 2px 边框（win32 的 Bottom = -2），其余全归顶部。
    客户区没算出来（0 或荒唐值，运行期临时建的 GroupBox 可能这样）时
    回落到 win32 常量 2/22。 }
  if C is TGroupBox then
  begin
    dx := C.Width - TGroupBox(C).ClientWidth;
    dy := C.Height - TGroupBox(C).ClientHeight;
    if (dx < 0) or (dx > 16) then dx := 2;
    { 12 是下限：真实的 GroupBox 标题带 = TMHeight+5，最小也有 17；
       比这更小说明 ClientHeight 没算出来（运行期临时建的控件），按常量走 }
    if (dy < 12) or (dy > 64) then dy := 22;
    o.Add('cl', dx div 2);
    o.Add('ct', dy - 2);
    o.Add('cr', dx - dx div 2);
    o.Add('cb', 2);
  end;
  { AutoSize 标签的宽高要按窗体自己的 PPI 比例折算（坑 155）。
    LCL 加载 LFM 的 PPI 缩放对 AutoSize=True 的 TLabel 不生效
    （ShouldAutoAdjustLayout 返回 False，与状态栏高度同类，见
    StatusInfo 的注释），而 nogui 的 AutoSize 重算又量不准 —— 尺寸就
    留在 144PPI 设计值上，旁边的容器/兄弟控件却是折算后的 96PPI 值：
    移动模板演示里 pnlInfo 下发 515x64，其内的 lblInfo 却是 748x76，
    内联宽直接溢出容器一半以上（文字被顶出面板、裁出窗外）。
    这里按 DesignTimePPI -> PixelsPerInch 折算，与其它已缩放控件对齐。
    只折 AutoSize 标签：非 AutoSize 控件 LCL 已折过，再折会双倍缩。
    浏览器端对 AutoSize 且不换行的标签本来就不使用 w/h，折算无副作用。 }
  if (C is TLabel) and TLabel(C).AutoSize then
  begin
    fm := RootFormOf(C);
    if (fm <> nil) and (fm.DesignTimePPI > 0) and (fm.PixelsPerInch > 0) and
       (fm.DesignTimePPI <> fm.PixelsPerInch) then
    begin
      o.Integers['w'] := Round(C.Width * fm.PixelsPerInch / fm.DesignTimePPI);
      o.Integers['h'] := Round(C.Height * fm.PixelsPerInch / fm.DesignTimePPI);
    end;
  end;
  o.Add('align', AlignToStr(C.Align));
  o.Add('caption', CaptionOf(C));
  { LCL 的加速键解析是"控件级"的：只有 ShowAccelChar=True（Label/StaticText/
    按钮族/复选/单选/GroupBox/页签/菜单的默认值）才把 &X 画成下划线 X；
    TPanel 默认是 False（extctrls.pp TCustomPanel.ShowAccelChar = False），
    面板标题里的 & 就是字面量。这里只在"关掉"时才下发 acc:0，
    其余情况省掉这个字段（默认值 = 解析），payload 不会变胖。 }
  if AccelOff(C) then o.Add('acc', 0);
  o.Add('enabled', C.Enabled);
  o.Add('visible', C.Visible);
  { Hint 有值就下发，由浏览器端显示（Ext QuickTips）。
    不按 TControl.ShowHint 过滤：nogui 下它的默认值/继承跟 GUI 不一致
    （绝大多数控件读出来是 False），按它过滤会把全部提示都关掉。
    全局开关还是尊重的：Application.ShowHint=False 就一个提示都不出。 }
  if (not Assigned(Application)) or Application.ShowHint then
    o.Add('hint', LWLangText(C.Hint))
  else
    o.Add('hint', '');
  o.Add('fg', ColorToCSS(C.Font.Color));
  { TShape 的填充色在 Brush.Color 里，TControl.Color 对它是无效属性
    （设计期摆的圆角矩形如果只读 Color，浏览器端拿到的就是空串 → 白底
    白边框那块"看不见"）。装饰性控件统一按 Brush 取色。 }
  if C is TShape then
    o.Add('bg', ColorToCSS(TShape(C).Brush.Color))
  else
    o.Add('bg', ColorToCSS(C.Color));
  o.Add('font', FontToJSON(C.Font));
  if C is TWinControl then
  begin
    o.Add('tab', TWinControl(C).TabOrder);
    o.Add('tabstop', TWinControl(C).TabStop);
  end;
  { 按钮即使是"模态结果按钮"也必须回传点击，交给服务端处理 ModalResult }
  force := False;
  if (C is TCustomButton) then
    force := TCustomButton(C).ModalResult <> mrNone;
  o.Add('ev', WriteEvents(C, force));
  { 右键菜单：TControl.PopupMenu 挂哪个就写哪个。菜单项照旧用
    WriteMenuItems（和主菜单同一套结构与事件），浏览器端 contextmenu 弹出来 }
  if TControl(C).PopupMenu <> nil then
    o.Add('popup', WriteMenuItems(TControl(C).PopupMenu.Items));
  Result := o;
end;

{ 图片内容指纹：宽高 + 扫描行 FNV-1a 64 位哈希。图片没变时指纹一致，
  命中会话缓存跳过 PNG 重编码 + Base64；业务换了图片则指纹变化自动失效。
  非 TBitmap 图元（PNG 对象、图标等）不做指纹，直接走未缓存路径。 }
function TLWWriter.ImageFingerprint(B: TBitmap): string;
var
  x, y, stride, h: Integer;
  p: PByte;
  hash: QWord;
begin
  Result := '';
  if (B = nil) or B.Empty then Exit;
  try
    stride := B.RawImage.Description.BytesPerLine;
    h := B.RawImage.Description.Height;
    p := B.RawImage.Data;
    if (p = nil) or (stride <= 0) or (h <= 0) then Exit;
    hash := QWord(14695981039346656037);
    for y := 0 to h - 1 do
    begin
      p := B.RawImage.Data + PtrInt(y) * stride;
      for x := 0 to stride - 1 do
      begin
        hash := hash xor p[x];
        hash := hash * QWord(1099511628211);
      end;
    end;
    Result := IntToStr(B.Width) + 'x' + IntToStr(B.Height) + ':' +
      IntToHex(hash, 16);
  except
    Result := '';
  end;
end;

{ 图元 -> PNG data URI。有缓存回调且图元是 TBitmap 时先查后填：
  同一张图只在首次编码一次，后续每轮 BuildPayload 直接复用。 }
function TLWWriter.ImageURI(AComp: TComponent; AGraphic: TGraphic): string;
var
  fp: string;
  canCache: Boolean;
  png: TPortableNetworkGraphic;
  ms: TMemoryStream;
begin
  Result := '';
  if AGraphic = nil then Exit;
  fp := '';
  canCache := Assigned(FImgCacheGet) and Assigned(FImgCachePut) and
    (AComp <> nil) and (AGraphic is TBitmap) and
    (not TBitmap(AGraphic).Empty);
  if canCache then
  begin
    fp := ImageFingerprint(TBitmap(AGraphic));
    if (fp <> '') and FImgCacheGet(AComp, fp, Result) then Exit;
  end;
  ms := TMemoryStream.Create;
  png := TPortableNetworkGraphic.Create;
  try
    try
      png.Assign(AGraphic);
      png.SaveToStream(ms);
      ms.Position := 0;
      Result := 'data:image/png;base64,' + Base64FromStream(ms);
    except
      { nogui 下某些图元无法导出，忽略即可，前端显示占位 }
      Result := '';
    end;
  finally
    png.Free;
    ms.Free;
  end;
  if canCache and (fp <> '') and (Result <> '') then
    FImgCachePut(AComp, fp, Result);
end;

procedure TLWWriter.WritePicture(AComp: TComponent; pic: TPicture;
  AStretch, ACenter: Boolean; O: TJSONObject);
var
  uri: string;
begin
  O.Add('src', '');
  O.Add('stretch', AStretch);
  O.Add('center', ACenter);
  if (pic = nil) or (pic.Graphic = nil) then Exit;
  uri := ImageURI(AComp, pic.Graphic);
  if uri <> '' then
  begin
    O.Delete('src');
    O.Add('src', uri);
  end;
end;

procedure TLWWriter.WriteImage(C: TImage; O: TJSONObject);
begin
  WritePicture(C, C.Picture, C.Stretch, C.Center, O);
end;

procedure TLWWriter.WriteGrid(G: TStringGrid; O: TJSONObject);
var
  cols, rows, cw: TJSONArray;
  row: TJSONArray;
  c, r, rmax, rh: Integer;
  s: string;
begin
  cols := TJSONArray.Create;
  for c := 0 to G.ColCount - 1 do
  begin
    if (G.FixedRows > 0) and (G.RowCount > 0) then
      JArrAddStr(cols, LWLangText(G.Cells[c, 0]))
    else
      JArrAddStr(cols, 'Col' + IntToStr(c));
  end;
  O.Add('cols', cols);

  cw := TJSONArray.Create;
  for c := 0 to G.ColCount - 1 do
    cw.Add(G.ColWidths[c]);
  O.Add('colwidths', cw);

  rows := TJSONArray.Create;
  rmax := G.RowCount - 1;
  if rmax > LW_MAX_GRID_ROWS then rmax := LW_MAX_GRID_ROWS;
  for r := G.FixedRows to rmax do
  begin
    row := TJSONArray.Create;
    for c := 0 to G.ColCount - 1 do
      JArrAddStr(row, G.Cells[c, r]);
    rows.Add(row);
  end;
  O.Add('rows', rows);
  O.Add('fixedcols', G.FixedCols);
  O.Add('fixedrows', G.FixedRows);
  O.Add('readonly', G.Options * [goEditing] = []);
  { nogui 下 Canvas.TextHeight 拿到的是虚拟值，不可靠；
    优先用窗体里真正设过的行高，再退回到一个稳妥的默认值 }
  rh := G.DefaultRowHeight;
  if (G.RowCount > 0) and (G.RowHeights[0] > 0) then
    rh := G.RowHeights[0];
  if rh < 16 then
    rh := 22;
  O.Add('rowheight', rh);
  O.Add('truncated', G.RowCount - 1 > LW_MAX_GRID_ROWS);
end;

{ TDrawGrid 没有字符串 Cells（自绘网格），但行列结构与列宽必须发给
  浏览器端 —— 之前没有这个分支，gallery 的 TDrawGrid 渲染成空白格。
  内容按空字符串下发（前端画 5x5 空格子，固定行/列样式照常）。 }
{ TDrawGrid 没有 Cells/Objects 字符串存储（那是 TCustomStringGrid 的）。
  自绘标记文本放在 lwui 的 TLWDrawCellStore 仓库里（LWSetDrawCellText
  写入、以网格为 Owner 挂靠），writer 从仓库读取。 }
function LWDrawGridCellText(G: TDrawGrid; c, r: Integer): string;
begin
  Result := LWGetDrawCellText(G, c, r);
end;

procedure TLWWriter.WriteDrawGrid(G: TDrawGrid; O: TJSONObject);
var
  cols, rows, cw: TJSONArray;
  row: TJSONArray;
  c, r, rmax, rh: Integer;
begin
  { 表头列名取固定行第 0 行的 Cells（TDrawGrid 没有独立 HeaderText，
    惯例：FixedRows>=1 时第 0 行就是列标题；FixedRows=0 则列名为空 } ;
  cols := TJSONArray.Create;
  for c := 0 to G.ColCount - 1 do
    if G.FixedRows > 0 then
      JArrAddStr(cols, LWLangText(LWDrawGridCellText(G, c, 0)))
    else
      JArrAddStr(cols, '');
  O.Add('cols', cols);

  cw := TJSONArray.Create;
  for c := 0 to G.ColCount - 1 do
    cw.Add(G.ColWidths[c]);
  O.Add('colwidths', cw);

  { 自 2026-11-13 起下发真实单元格文本：DrawGrid 单元格可以放自绘标记
    （@bar(72) / @chip(文本,颜色) / @spark(v1,v2…) / @stars(4.5)），
    浏览器端 $lwDrawCell 把标记渲染成进度条/徽章/迷你图/星级；
    nogui 是无头 widgetset（假 DC），LCL 级 OnDrawCell 画不出像素，
    自绘只能在浏览器端做 —— 这是框架唯一可行路径 }
  rows := TJSONArray.Create;
  rmax := G.RowCount - 1;
  if rmax > LW_MAX_GRID_ROWS then rmax := LW_MAX_GRID_ROWS;
  for r := G.FixedRows to rmax do
  begin
    row := TJSONArray.Create;
    for c := 0 to G.ColCount - 1 do
      JArrAddStr(row, LWDrawGridCellText(G, c, r));
    rows.Add(row);
  end;
  O.Add('rows', rows);
  O.Add('fixedcols', G.FixedCols);
  O.Add('fixedrows', G.FixedRows);
  O.Add('readonly', True);
  rh := G.DefaultRowHeight;
  if rh < 16 then
    rh := 22;
  O.Add('rowheight', rh);
  O.Add('truncated', False);
end;

{ TLWDBGrid 的匹配书签表：每次序列化前先清空 }
procedure lwgMatchesInit(lwg: TLWDBGrid);
begin
  if lwg <> nil then lwg.MatchClear;
end;

procedure lwgMatchesAdd(lwg: TLWDBGrid; bm: TBookmark);
begin
  if lwg <> nil then lwg.MatchAdd(bm);
end;

{ UTF8 串的"显示单位数"：CJK 等全宽字符算 2，其余算 1
  （网页端 13px 字号下半角约 7-8px、全角约 14px，估列宽够用） }
function lwWideUnits(const S: string): Integer;
var
  ws: WideString;
  i: Integer;
begin
  Result := 0;
  ws := UTF8Decode(S);
  for i := 1 to Length(ws) do
  begin
    if Ord(ws[i]) > $7F then
      Inc(Result, 2)
    else
      Inc(Result, 1);
  end;
end;

{ nogui 下窗体句柄没建，TColumn.Width 走无句柄 Canvas 的字体度量
  （CalcColumnFieldWidth / Scale96ToFont），退化成 6px 这类个位数 ——
  gallery 数据感知页的 TDBGrid 列全被挤成一条细线。真实列宽至少
  30px 上下，小于 24 视为退化，按"标题 / 字段显示宽度"估一个
  网页像素宽（CJK 双宽），兜底 40、封顶 400。 }
function lwDbColWidth(col: TColumn): Integer;
var
  s: string;
  units: Integer;
begin
  Result := col.Width;
  if Result >= 24 then Exit;

  s := col.Title.Caption;
  if s = '' then
  begin
    if col.Field <> nil then
      s := col.Field.DisplayLabel;
    if s = '' then
      s := col.FieldName;
  end;
  units := lwWideUnits(s);
  if (col.Field <> nil) and (col.Field.DisplayWidth > units) then
    units := col.Field.DisplayWidth;
  Result := units * 8 + 20;
  if Result < 40 then Result := 40;
  if Result > 400 then Result := 400;
end;

{ 把"当前记录"按可见列取成一行单元格文本。
  AFilter 非空时顺带判断这行是否命中（命中/未命中写进 AVisible）；
  AFilter 为空时 AVisible 恒真，调用方可以据此跳过不需要下发的行。 }
function TLWWriter.DBCellsRow(G: TDBGrid; const AEtv: array of Byte;
  const AFilter: string; out AVisible: Boolean): TJSONArray;
var
  i: Integer;
  col: TColumn;
  f: TField;
  cell: string;
  res: TJSONArray;
begin
  { 审计 #2：逐格读 DisplayText / 取字段值都可能抛异常（getter 异常）。
    先建临时数组、成功才交给 Result；异常时释放半成品，避免 row 泄漏
    （调用方拿不到 Result，原本只能漏掉整行 JSON 对象树）。 }
  AVisible := (AFilter = '');
  res := TJSONArray.Create;
  try
    for i := 0 to G.Columns.Count - 1 do
    begin
      col := TColumn(G.Columns[i]);
      if not col.Visible then Continue;
      f := col.Field;
      if f = nil then
      begin
        JArrAddStr(res, '');
        Continue;
      end;
      case AEtv[i] of
        3:
          begin
            { 日期列：固定发 ISO 'yyyy-mm-dd'，前端 date 输入直接吃；
              显示层也统一成这个无歧义格式 }
            if f.IsNull then
              cell := ''
            else
              cell := FormatDateTime('yyyy-mm-dd', f.AsDateTime);
          end;
        4:
          begin
            { 布尔列：发 '1'/'0' 作为勾选框状态。不走 DisplayText ——
              那可能是 True/False，也可能被业务改成"是/否"，前端没法当
              布尔值用 }
            if (not f.IsNull) and f.AsBoolean then
              cell := '1'
            else
              cell := '0';
          end;
      else
        cell := f.DisplayText;
      end;
      JArrAddStr(res, cell);
      if (not AVisible) and (Pos(AFilter, LowerCase(cell)) > 0) then
        AVisible := True;
    end;
    Result := res;
  except
    res.Free;
    raise;
  end;
end;

{ 两级表头分组：把 TLWDBGrid.HeaderGroups 的文本行折成前端结构。
  每行格式 "标题|起-止"（起/止 = 可见列下标，0 起、含止；只写一个数字
  等于该列独自成组）。写坏的行直接丢弃 —— 宁可少画一层表头，
  也不能把分组盖到错误的列上。全部无效时返回 nil（前端当没有分组）。 }
function TLWWriter.HeaderGroupsJson(G: TLWDBGrid; AVisibleCols: Integer): TJSONArray;
var
  i, p, q, a, b, tmp: Integer;
  s, cap, rng, sa, sb: string;
  o: TJSONObject;
begin
  Result := nil;
  if (G = nil) or (AVisibleCols <= 0) or (G.HeaderGroups.Count = 0) then Exit;
  for i := 0 to G.HeaderGroups.Count - 1 do
  begin
    s := Trim(G.HeaderGroups[i]);
    if s = '' then Continue;
    p := LastDelimiter('|', s);
    if p <= 1 then Continue;
    cap := Trim(Copy(s, 1, p - 1));
    rng := Trim(Copy(s, p + 1, Length(s)));
    if cap = '' then Continue;
    q := Pos('-', rng);
    if q > 0 then
    begin
      sa := Trim(Copy(rng, 1, q - 1));
      sb := Trim(Copy(rng, q + 1, Length(rng)));
    end
    else
    begin
      sa := rng;
      sb := rng;
    end;
    if (not TryStrToInt(sa, a)) or (not TryStrToInt(sb, b)) then Continue;
    if a > b then
    begin
      tmp := a; a := b; b := tmp;
    end;
    if (a < 0) or (a >= AVisibleCols) then Continue;
    if b >= AVisibleCols then b := AVisibleCols - 1;
    if Result = nil then Result := TJSONArray.Create;
    o := TJSONObject.Create;
    o.Add('t', cap);
    o.Add('a', a);
    o.Add('n', b - a + 1);
    Result.Add(o);
  end;
end;

procedure TLWWriter.MultiTitleJson(G: TLWDBGrid; AVisibleCols: Integer;
  out ARows, ATree: TJSONArray);
var
  root: TLWMTNode;
  i, j, vis, depth, colIdx: Integer;
  col: TColumn;
  cap: string;
  parts: TLWStringArray;
  node, child: TLWMTNode;
  rows: array of TJSONArray;
begin
  ARows := nil;
  ATree := nil;
  if (G = nil) or (AVisibleCols <= 0) then Exit;
  root := TLWMTNode.Create('');
  try
    depth := 1;
    vis := 0;
    for i := 0 to G.Columns.Count - 1 do
    begin
      col := TColumn(G.Columns[i]);
      if not col.Visible then Continue;
      cap := col.Title.Caption;
      if cap = '' then
      begin
        if col.Field <> nil then cap := col.Field.DisplayLabel
        else cap := col.FieldName;
      end;
      if SplitMTitle(cap, parts) = 0 then
      begin
        SetLength(parts, 1);
        parts[0] := cap;
      end;
      if Length(parts) > depth then depth := Length(parts);
      node := root;
      for j := 0 to High(parts) - 1 do
      begin
        child := node.LastChild;
        if (child <> nil) and (not child.Leaf) and
           (child.Text = parts[j]) then
          node := child
        else
          node := node.AddChild(parts[j]);
      end;
      child := node.AddChild(parts[High(parts)]);
      child.Leaf := True;
      child.ColStart := vis;
      Inc(vis);
    end;
    if vis = 0 then Exit;

    SetLength(rows, depth);
    for i := 0 to depth - 1 do
      rows[i] := TJSONArray.Create;
    colIdx := 0;
    for i := 0 to root.Children.Count - 1 do
      LayoutMTNode(TLWMTNode(root.Children[i]), 0, depth, colIdx, rows);

    ARows := TJSONArray.Create;
    for i := 0 to depth - 1 do
      ARows.Add(rows[i]);
    rows := nil;

    ATree := TJSONArray.Create;
    for i := 0 to root.Children.Count - 1 do
      ATree.Add(MTNodeJson(TLWMTNode(root.Children[i])));
  finally
    root.Free;
  end;
end;

procedure TLWWriter.WriteDBGrid(G: TDBGrid; O: TJSONObject);
var
  ds: TDataSet;
  cols, fields, cw, cedit, plist, rows, row: TJSONArray;
  i, cnt, rh: Integer;
  k: Integer;
  bm: TBookmark;
  col: TColumn;
  f: TField;
  st: string;
  cell: string;
  items: TJSONArray;
  { 每列的编辑器类型（下标与 G.Columns 一致，含隐藏列占位）：
    1=text 2=PickList 下拉 3=日期选择 4=复选框（布尔列） }
  etv: array of Byte;
  { TLWDBGrid 扩展（分页/过滤/汇总）；普通 TDBGrid 时为 nil，行为完全不变 }
  lwg: TLWDBGrid;
  ft: string;
  filtered, pageStart, pageEnd, curMatch, matchIdx: Integer;
  sumVal: Double;
  sumCnt: Integer;
  sumObj: TJSONObject;
  pages: Integer;
  sumField: TField;
  visible: Boolean;
  hg: TJSONArray;
  hrows, htree: TJSONArray;
  cap: string;
  { 树形网格（TLWDBGrid.TreeKeyField）}
  treeMode: Boolean;
  keyF, parF: TField;
  tkeys, tpids: TStringList;
  thas: array of Boolean;
  tlevel: array of Integer;
  tparent: array of Integer;
  idxMap: TStringList;
  keysJson, lvJson, hcJson, pidJson: TJSONArray;
  treeObj: TJSONObject;
  n, j, lvl, cur, guard: Integer;
  pkey: string;
begin
  lwg := nil;
  if G is TLWDBGrid then lwg := TLWDBGrid(G);
  ft := '';
  if lwg <> nil then
  begin
    ft := LowerCase(Trim(lwg.FilterText));
    O.Add('showfilter', lwg.ShowFilter);
    O.Add('pagesize', lwg.PageSize);
    O.Add('filtertext', lwg.FilterText);
    O.Add('page', lwg.CurrentPage);
  end;

  cols := TJSONArray.Create;
  fields := TJSONArray.Create;
  cw := TJSONArray.Create;
  cedit := TJSONArray.Create;
  plist := TJSONArray.Create;
  SetLength(etv, G.Columns.Count);
  for i := 0 to G.Columns.Count - 1 do
  begin
    col := TColumn(G.Columns[i]);
    if not col.Visible then Continue;
    if col.Title.Caption <> '' then
      cap := col.Title.Caption
    else if col.Field <> nil then
      cap := col.Field.DisplayLabel
    else
      cap := col.FieldName;
    { 多级表头：cols 里只放叶子文本，层级交给 hrows/htree }
    if (lwg <> nil) and lwg.MultiTitle then
      cap := LastMTitlePart(cap);
    JArrAddStr(cols, LWLangText(cap));
    JArrAddStr(fields, col.FieldName);
    cw.Add(lwDbColWidth(col));
    { 单元格可编辑：整表开了 dgEditing，且这一列没有单独只读
      （列只读 / 字段只读，如自增主键）。前端据此决定挂不挂编辑器。
      编辑器类型：1=文本（默认）；2=下拉（TColumn.PickList 非空，
      plist 按同下标带选项列表）；3=日期选择（日期/时间戳字段，
      浏览器渲染成 date 输入，回传 ISO 'yyyy-mm-dd'）；4=复选框
      （布尔字段，单元格常驻勾选框，点一下即写回 '1'/'0'）。
      旧前端把任何非 0 当文本编辑器，新属性不影响旧版渲染。 }
    if (col.Field <> nil) and (not col.ReadOnly) and (not col.Field.ReadOnly) then
    begin
      { 布尔列优先判定：这类字段不需要 PickList / 日期编辑器，
        LCL 桌面端 TDBGrid 也是直接画一个勾选框 }
      if col.Field is TBooleanField then
      begin
        etv[i] := 4;
        cedit.Add(4);
        plist.Add(TJSONArray.Create);
      end
      else if col.PickList.Count > 0 then
      begin
        etv[i] := 2;
        cedit.Add(2);
        items := TJSONArray.Create;
        for k := 0 to col.PickList.Count - 1 do
          items.Add(col.PickList[k]);
        plist.Add(items);
      end
      else if (col.Field is TDateField) or (col.Field.ClassType = TDateTimeField) then
      begin
        etv[i] := 3;
        cedit.Add(3);
        plist.Add(TJSONArray.Create);
      end
      else
      begin
        etv[i] := 1;
        cedit.Add(1);
        plist.Add(TJSONArray.Create);
      end;
    end
    else
    begin
      etv[i] := 0;
      cedit.Add(0);
      plist.Add(TJSONArray.Create);
    end;
  end;
  O.Add('cols', cols);
  { 表头：MultiTitle 优先（任意层级）；否则沿用两级 HeaderGroups。
    普通网格一个字节不多。 }
  if lwg <> nil then
  begin
    if lwg.MultiTitle then
    begin
      MultiTitleJson(lwg, cols.Count, hrows, htree);
      if hrows <> nil then O.Add('hrows', hrows);
      if htree <> nil then O.Add('htree', htree);
    end
    else
    begin
      hg := HeaderGroupsJson(lwg, cols.Count);
      if hg <> nil then O.Add('hg', hg);
    end;
  end;
  O.Add('fields', fields);
  O.Add('colwidths', cw);
  O.Add('cedit', cedit);
  O.Add('plist', plist);
  O.Add('readonly', not (dgEditing in G.Options));

  rh := G.DefaultRowHeight;
  if rh < 16 then
    rh := 22;
  O.Add('rowheight', rh);

  ds := nil;
  if G.DataSource <> nil then
    ds := G.DataSource.DataSet;
  if (ds = nil) or (not ds.Active) then
  begin
    O.Add('rows', TJSONArray.Create);
    O.Add('recno', 0);
    O.Add('count', 0);
    O.Add('state', 'closed');
    if lwg <> nil then
    begin
      O.Add('total', 0);
      O.Add('pages', 1);
      lwg.MatchClear;
    end
    else
      O.Add('truncated', False);
    Exit;
  end;

  try
    O.Add('recno', ds.RecNo);
  except
    O.Add('recno', 0);
  end;

  case ds.State of
    dsEdit: st := 'edit';
    dsInsert: st := 'insert';
    dsSetKey: st := 'setkey';
  else
    st := 'browse';
  end;
  O.Add('state', st);

  { 实测：TDataSet 处于 dsEdit/dsInsert 时移动游标会自动 Post。
    这里只是想"看一眼"数据，绝不能顺手把用户改了一半的记录提交掉，
    所以编辑态下干脆不输出行，浏览器沿用上一次拿到的数据 }
  if ds.State <> dsBrowse then
  begin
    { 审计 #10：编辑/插入态不输出行，但要补空 rows + stale 标记，
      否则前端会沿用上一次的行数据（看起来像没变化） }
    O.Add('rows', TJSONArray.Create);
    O.Add('stale', True);
    Exit;
  end;

  { 树形网格：EhLib 的 DBGridEh 靠 MemTableEh.TreeList 在首列画树，
    这里用 key/parent 两列在序列化时算层级（运行时不需要 EhLib）。
    分页会切断父子关系，树形模式下强制单页。 }
  treeMode := False;
  keyF := nil;
  parF := nil;
  tkeys := nil;
  tpids := nil;
  if (lwg <> nil) and lwg.IsTreeGrid then
  begin
    keyF := ds.FindField(lwg.TreeKeyField);
    if keyF <> nil then
    begin
      treeMode := True;
      parF := ds.FindField(lwg.TreeParentField);
      tkeys := TStringList.Create;
      tpids := TStringList.Create;
      tkeys.CaseSensitive := False;
      tpids.CaseSensitive := False;
    end;
  end;
  try

  sumField := nil;
  if (lwg <> nil) and (lwg.SummaryType <> gsNone) and (lwg.SummaryField <> '') then
    sumField := ds.FindField(lwg.SummaryField);

  { 遍历：先做显示层过滤（可见列的"包含匹配"），把匹配行收进书签表；
    分页时只下发当前页那一小段。整段在 DisableControls 里走 }
  rows := TJSONArray.Create;
  cnt := 0;
  filtered := 0;
  curMatch := -1;
  matchIdx := -1;
  sumVal := 0;
  sumCnt := 0;
  pageStart := 0;
  pageEnd := MaxInt;
  if (lwg <> nil) and (lwg.PageSize > 0) then
  begin
    pageStart := (lwg.CurrentPage - 1) * lwg.PageSize;
    pageEnd := pageStart + lwg.PageSize;
  end;
  { 树形网格不分页：只发一页会让父节点落在页外，层级算不出来 }
  if treeMode then
  begin
    pageStart := 0;
    pageEnd := MaxInt;
  end;
  lwgMatchesInit(lwg);

  bm := ds.GetBookmark;
  ds.DisableControls;
  if GKindProfOn then
    GWalkT0 := LWNowUS;
  try
    try
      ds.First;
      while (not ds.Eof) and (cnt < LW_MAX_GRID_ROWS) do
      begin
        row := nil;
        if ft = '' then
          visible := True
        else
          { 有过滤时绕不开：得先拿到每格的文本才能判断这行命中不命中 }
          row := DBCellsRow(G, etv, ft, visible);

        if visible then
        begin
          { 树形：先记 key/parent，层级等全部行收齐后再算
            （父行可能排在子行后面，不能在遍历中就地定层级） }
          if treeMode then
          begin
            tkeys.Add(keyF.AsString);
            if parF <> nil then
              tpids.Add(parF.AsString)
            else
              tpids.Add('');
          end;
          Inc(filtered);
          Inc(matchIdx);
          { 只有 TLWDBGrid 才需要匹配行书签。原来是先建书签再判空 ——
            普通 TDBGrid 每行白造一个书签，且没有任何人释放它 }
          if lwg <> nil then
            lwgMatchesAdd(lwg, ds.GetBookmark);
          { 当前记录在匹配序列里的位置（recno 按页内行号发）}
          try
            if curMatch < 0 then
              if ds.CompareBookmarks(bm, ds.Bookmark) = 0 then
                curMatch := matchIdx;
          except
          end;
          if sumField <> nil then
          begin
            sumVal := sumVal + sumField.AsFloat;
            Inc(sumCnt);
          end;
          if (matchIdx >= pageStart) and (matchIdx < pageEnd) then
          begin
            { 到这里才真正读字段：1000 行的表只发 50 行，
              另外 950 行的 DisplayText 原来全是白算的 }
            if row = nil then
              row := DBCellsRow(G, etv, '', visible);
            rows.Add(row);
            row := nil;          { 交给 rows 拥有 }
            Inc(cnt);
          end;
        end;

        if row <> nil then
          row.Free;              { 不在本页 / 被过滤掉 }
        ds.Next;
      end;
    except
      { 遍历中途出错就返回已取到的部分，不影响其它控件序列化。
        审计 #2：正在构造中的当前行也是半成品，必须一并释放。 }
      if row <> nil then
      begin
        row.Free;
        row := nil;
      end;
    end;
  finally
    if GKindProfOn then
      KindProfAdd('~walk', LWNowUS - GWalkT0);
    if bm <> nil then
    begin
      try
        ds.GotoBookmark(bm);
      except
      end;
      ds.FreeBookmark(bm);
    end;
    ds.EnableControls;
  end;
  O.Add('rows', rows);
  O.Add('count', cnt);
  O.Add('truncated', filtered >= LW_MAX_GRID_ROWS);

  { ---- 树形网格：算层级 / 有无子节点，随行数组一起下发 ----
    只发扁平的行数组，层级放 keys/lv/hc 三个平行数组里：
    行结构（cell 文本矩阵）保持不变，旧前端不认识 tree 就按平表渲染。 }
  if treeMode and (tkeys.Count > 0) then
  begin
    n := tkeys.Count;
    SetLength(thas, n);
    SetLength(tlevel, n);
    SetLength(tparent, n);
    FillChar(thas[0], n * SizeOf(Boolean), 0);

    idxMap := TStringList.Create;
    try
      idxMap.Sorted := True;
      idxMap.CaseSensitive := False;
      idxMap.Duplicates := dupIgnore;
      { key -> 行下标（存 i+1，0 留给"没找到"）}
      for i := 0 to n - 1 do
        if (tkeys[i] <> '') and (idxMap.IndexOf(tkeys[i]) < 0) then
          idxMap.AddObject(tkeys[i], TObject(PtrInt(i + 1)));

      { 有子节点：父键能对上本表某一行，父行才画展开箭头 }
      for i := 0 to n - 1 do
      begin
        pkey := tpids[i];
        if pkey = '' then Continue;
        j := idxMap.IndexOf(pkey);
        if j < 0 then Continue;
        j := PtrInt(idxMap.Objects[j]) - 1;
        if (j >= 0) and (j <> i) then
          thas[j] := True;
      end;

      { 层级：沿父链上溯。找不到父 / 自引用 / 成环 / 超过行数都当根 }
      for i := 0 to n - 1 do
      begin
        lvl := 0;
        cur := i;
        guard := 0;
        tparent[i] := -1;
        while (guard < n) and (tpids[cur] <> '') do
        begin
          j := idxMap.IndexOf(tpids[cur]);
          if j < 0 then Break;
          j := PtrInt(idxMap.Objects[j]) - 1;
          if j = cur then Break;
          if guard = 0 then tparent[i] := j;
          Inc(lvl);
          cur := j;
          Inc(guard);
        end;
        tlevel[i] := lvl;
      end;
    finally
      idxMap.Free;
    end;

    treeObj := TJSONObject.Create;
    treeObj.Add('k', lwg.TreeKeyField);
    treeObj.Add('p', lwg.TreeParentField);
    treeObj.Add('ind', lwg.TreeIndent);
    treeObj.Add('exp', lwg.TreeDefaultExpanded);
    O.Add('tree', treeObj);

    keysJson := TJSONArray.Create;
    lvJson := TJSONArray.Create;
    hcJson := TJSONArray.Create;
    pidJson := TJSONArray.Create;
    for i := 0 to n - 1 do
    begin
      keysJson.Add(tkeys[i]);
      lvJson.Add(tlevel[i]);
      if thas[i] then hcJson.Add(1) else hcJson.Add(0);
      { 父行下标（-1 = 根）：前端折叠时 O(1) 找父，不依赖行的排列顺序 }
      pidJson.Add(tparent[i]);
    end;
    O.Add('keys', keysJson);
    O.Add('lv', lvJson);
    O.Add('hc', hcJson);
    O.Add('pid', pidJson);
  end;

  if lwg = nil then Exit;

  { ---- TLWDBGrid 专属：页信息 / recno 映射 / 汇总 ---- }
  pages := lwg.PageOf(filtered);
  { 树形网格只发一页：分页条这里恒为 1，前端不会出现翻页按钮 }
  if treeMode then pages := 1;
  if lwg.CurrentPage > pages then lwg.CurrentPage := pages;
  if lwg.CurrentPage < 1 then lwg.CurrentPage := 1;
  O.Delete('page');
  O.Add('page', lwg.CurrentPage);
  O.Add('pages', pages);
  O.Add('total', filtered);
  { 浏览器端的"选中行"是页内行号：当前记录不在本页时发 0（取消选中）}
  if treeMode then
  begin
    { 树形不分页，行号就是匹配序号（过滤后仍是同一套编号）}
    O.Delete('recno');
    if curMatch >= 0 then
      O.Add('recno', curMatch + 1)
    else
      O.Add('recno', 0);
  end
  else if (lwg.PageSize > 0) then
  begin
    pageStart := (lwg.CurrentPage - 1) * lwg.PageSize;
    if (curMatch >= pageStart) and (curMatch < pageStart + lwg.PageSize) then
      matchIdx := curMatch - pageStart + 1
    else
      matchIdx := 0;
    O.Delete('recno');
    O.Add('recno', matchIdx);
  end
  else
  begin
    { 审计 #4：未分页 + 显示层过滤时，浏览器端行号是"过滤后的匹配序号"，
      不能直接发数据集物理 RecNo（两者在过滤生效时对不上会选错行）。
      统一用 curMatch：匹配序列中的 0 起下标 + 1；当前记录不在本次
      已发行范围内（被截断/被过滤）则发 0 表示不选中。 }
    O.Delete('recno');
    if curMatch >= 0 then
      O.Add('recno', curMatch + 1)
    else
      O.Add('recno', 0);
  end;

    if (lwg.SummaryType <> gsNone) and (lwg.SummaryField <> '') then
    begin
      sumObj := TJSONObject.Create;
      sumObj.Add('field', lwg.SummaryField);
      case lwg.SummaryType of
        gsSum: sumObj.Add('type', 'sum');
        gsAvg: sumObj.Add('type', 'avg');
        gsCount: sumObj.Add('type', 'count');
      else
        sumObj.Add('type', 'none');
      end;
      if lwg.SummaryType = gsCount then
        sumObj.Add('value', Format('%.0f', [Double(sumCnt)]))
      else if (lwg.SummaryType = gsAvg) and (sumCnt > 0) then
        sumObj.Add('value', Format('%.2f', [sumVal / sumCnt]))
      else
        sumObj.Add('value', Format('%.2f', [sumVal]));
      O.Add('summary', sumObj);
    end;
  finally
    tkeys.Free;
    tpids.Free;
  end;
end;

{ 取 DB 控件的绑定字段，非 DB 控件返回 nil }
function LWDBControlField(C: TControl): TField;
begin
  Result := nil;
  if C is TDBEdit then
    Result := TDBEdit(C).Field
  else if C is TDBMemo then
    Result := TDBMemo(C).Field
  else if C is TDBCheckBox then
    Result := TDBCheckBox(C).Field
  else if C is TDBComboBox then
    Result := TDBComboBox(C).Field
  else if C is TDBText then
    Result := TDBText(C).Field
  else if C is TDBListBox then
    Result := TDBListBox(C).Field
  else if C is TDBLookupListBox then
    Result := TDBLookupListBox(C).Field
  else if C is TDBRadioGroup then
    Result := TDBRadioGroup(C).Field
  else if C is TDBImage then
    Result := TDBImage(C).Field
  else if C is TDBLookupComboBox then
    Result := TDBLookupComboBox(C).Field;
end;

{ 下拉型 lookup：Value 是 KeyField，显示的是 ListField，
  所以要把两份列表都发给浏览器（text 用来显示，key 用来回写）。 }
procedure TLWWriter.WriteLookupItems(AListSource: TDataSource;
  const AKeyField, AListField: string; O: TJSONObject);
var
  ds: TDataSet;
  bm: TBookmark;
  items, keys: TJSONArray;
  kf, lf: TField;
  cnt: Integer;
  trunc: Boolean;
begin
  items := TJSONArray.Create;
  keys := TJSONArray.Create;
  trunc := False;
  ds := nil;
  if AListSource <> nil then
    ds := AListSource.DataSet;
  if (ds <> nil) and ds.Active then
  begin
    kf := ds.FindField(AKeyField);
    lf := ds.FindField(AListField);
    bm := ds.GetBookmark;
    ds.DisableControls;
    try
      try
        ds.First;
        cnt := 0;
        while not ds.Eof do
        begin
          { 审计 #7：Lookup 列表与网格统一行数上限，超出置 truncated 并截断，
            避免百万行字典表把每轮 payload 撑爆 }
          if cnt >= LW_MAX_GRID_ROWS then
          begin
            trunc := True;
            Break;
          end;
          if kf <> nil then
            keys.Add(kf.AsString)
          else
            keys.Add('');
          if lf <> nil then
            JArrAddStr(items, lf.DisplayText)
          else
            JArrAddStr(items, '');
          Inc(cnt);
          ds.Next;
        end;
      except
      end;
    finally
      if bm <> nil then
      begin
        try
          ds.GotoBookmark(bm);
        except
        end;
        ds.FreeBookmark(bm);
      end;
      ds.EnableControls;
    end;
  end;
  O.Add('items', items);
  O.Add('keys', keys);
  O.Add('truncated', trunc);
end;

{ 当前选中的键：优先用绑定字段的值。
  TDBLookupComboBox.KeyValue 依赖 DataLink 的缓存，数据集重新打开后可能还没刷上
  （实测保存后取到空串），而 DataField 本身就是外键字段，直接读它最可靠。 }
function LookupKeyOf(AListSource: TDataSource; AKeyField: string;
  AField: TField; AKeyValue: Variant): string;
begin
  if (AField <> nil) and (AField.DataSet <> nil) and AField.DataSet.Active then
    Result := AField.AsString
  else
    Result := VarToStr(AKeyValue);
end;

procedure TLWWriter.WriteLookupCombo(L: TDBLookupComboBox; O: TJSONObject);
begin
  O.Add('key', LookupKeyOf(L.ListSource, L.KeyField, L.Field, L.KeyValue));
  WriteLookupItems(L.ListSource, L.KeyField, L.ListField, O);
end;

procedure TLWWriter.WriteLookupList(L: TDBLookupListBox; O: TJSONObject);
var
  key: string;
  d: TJSONData;
  arr: TJSONArray;
  i, idx: Integer;
begin
  key := LookupKeyOf(L.ListSource, L.KeyField, L.Field, L.KeyValue);
  O.Add('key', key);
  WriteLookupItems(L.ListSource, L.KeyField, L.ListField, O);
  { ItemIndex 同样可能滞后，按 key 在 keys 里的位置算一个可靠值 }
  idx := -1;
  d := O.Find('keys');
  if d is TJSONArray then
  begin
    arr := TJSONArray(d);
    for i := 0 to arr.Count - 1 do
      if arr.Strings[i] = key then
      begin
        idx := i;
        Break;
      end;
  end;
  O.Add('index', idx);
end;

procedure TLWWriter.WriteDBField(C: TControl; O: TJSONObject);
var
  f: TField;
  txt, fname: string;
  ro: Boolean;
begin
  f := LWDBControlField(C);
  fname := '';
  txt := '';
  ro := True;
  if f <> nil then
  begin
    fname := f.FieldName;
    { TMemoField/BlobField 的 DisplayText 是 "(MEMO)" 这种占位串，
      真正要显示的内容得走 AsString }
    if (f is TBlobField) and not (f is TMemoField) then
      txt := ''
    else if f is TMemoField then
      txt := f.AsString
    else
      txt := f.DisplayText;
    ro := f.ReadOnly or (f.DataSet = nil) or (f.DataSet.State = dsInactive);
    if C is TDBEdit then
      ro := ro or TDBEdit(C).ReadOnly
    else if C is TDBMemo then
      ro := ro or TDBMemo(C).ReadOnly;
  end;
  O.Add('field', fname);
  O.Add('text', txt);
  O.Add('readonly', ro);
end;

function TLWWriter.StatusPanels(SB: TStatusBar): TJSONArray;
var
  i: Integer;
begin
  Result := TJSONArray.Create;
  for i := 0 to SB.Panels.Count - 1 do
    JArrAddStr(Result, SB.Panels[i].Text);
end;

{ 状态栏的"长相"（分格宽度/对齐/边框、高度、SimpleText）。

  以前只发 Panels[i].Text（status 数组），浏览器端只能猜样式：高度写死
  24px、每格宽度按内容自适应 —— 于是 LFM 里 `Height=34 / Panels 各 600、
  450` 的状态栏到了网页上变成一条 24px 的空条，里面只有两个贴着左边的
  小方块（空文本 + 1px 分隔线 = 21px），和桌面端差得远。这里把布局参数
  一起发过去，前端按 LCL 的规则画。

  文本仍走 status 数组（保持兼容 + 补丁只比这两个键），这里只发结构。 }
function TLWWriter.StatusInfo(SB: TStatusBar; AForm: TCustomForm): TJSONObject;
var
  i: Integer;
  arr: TJSONArray;
  p: TStatusPanel;
  po: TJSONObject;
  h: Integer;
begin
  Result := TJSONObject.Create;
  { 高度要按窗体自己的 DPI 比例折一下。

    LCL 加载 LFM 时会按 DesignTimePPI / 当前 PPI 缩放窗体和子控件（multi
    的设计尺寸 1230x840 @144PPI 在 96PPI 下变成 820x560，Panels 600/450
    也变成 400/300）。但 TStatusBar 是 AutoSize 控件，ShouldAutoAdjust 对它
    返回 False，Height 就留在设计值上（34）—— 与其它已经缩放的坐标不在
    同一把尺子上，照它画会把底部内容切掉。这里按同一比例折算，和子控件
    对齐（面板宽度不用折：LCL 已经替我们折过了）。 }
  h := SB.Height;
  if (AForm <> nil) and (AForm.DesignTimePPI > 0) and (AForm.PixelsPerInch > 0) and
     (AForm.DesignTimePPI <> AForm.PixelsPerInch) then
    h := Round(h * AForm.PixelsPerInch / AForm.DesignTimePPI);
  if h < 8 then h := SB.Height;
  Result.Add('h', h);
  Result.Add('simple', SB.SimplePanel);
  Result.Add('simpletext', SB.SimpleText);
  Result.Add('sizegrip', SB.SizeGrip and SB.SizeGripEnabled);
  arr := TJSONArray.Create;
  for i := 0 to SB.Panels.Count - 1 do
  begin
    p := SB.Panels[i];
    po := TJSONObject.Create;
    po.Add('w', p.Width);
    po.Add('al', Ord(p.Alignment));   { 0 左 / 1 右 / 2 居中 }
    po.Add('bev', Ord(p.Bevel));      { 0 无 / 1 下凹 / 2 上凸 }
    arr.Add(po);
  end;
  Result.Add('panels', arr);
end;

function TLWWriter.TreeNodeJson(T: TTreeView; N: TTreeNode;
  ADbTree: TLWDBTreeView; var ABudget: Integer;
  var ATruncated: Boolean): TJSONObject;
var
  o: TJSONObject;
  arr, cols: TJSONArray;
  ch: TTreeNode;
  i, cnt: Integer;
begin
  o := TJSONObject.Create;
  Dec(ABudget);   { 本节点占一个预算；调用方保证进入时 ABudget > 0 }
  o.Add('text', N.Text);
  { 多列 TreeView：各列文本一起下发，前端 multi 布局取 cols[1..] 画后面的列
    （第 0 列直接用 text）。两种来源：
      · TLWDBTreeView  —— 控件自己按 TextFields 缓存（数据感知）
      · 原生 TTreeView —— lwtreecols 的登记表（业务代码手填）
    单列时完全不输出 cols，保持原有 JSON 体积与行为不变。 }
  cnt := 0;
  if (ADbTree <> nil) and (ADbTree.ColumnCount > 1) then
    cnt := ADbTree.ColumnCount
  else if (ADbTree = nil) and (LWTreeColumnCount(T) > 1) then
    cnt := LWTreeColumnCount(T);
  if cnt > 1 then
  begin
    cols := TJSONArray.Create;
    for i := 0 to cnt - 1 do
      if ADbTree <> nil then
        JArrAddStr(cols, ADbTree.CellText(N, i))
      else
        JArrAddStr(cols, LWTreeCellText(T, N, i));
    o.Add('cols', cols);
  end;
  o.Add('expanded', N.Expanded);
  o.Add('selected', N.Selected);
  o.Add('level', N.Level);
  arr := TJSONArray.Create;
  ch := N.GetFirstChild;
  while ch <> nil do
  begin
    { 审计 #7：树节点总量预算制（与网格共用 LW_MAX_GRID_ROWS），
      预算耗尽即停并标 truncated，避免深/宽树递归无限扩张 }
    if ABudget <= 0 then
    begin
      ATruncated := True;
      Break;
    end;
    arr.Add(TreeNodeJson(T, ch, ADbTree, ABudget, ATruncated));
    ch := ch.GetNextSibling;
  end;
  o.Add('children', arr);
  Result := o;
end;

procedure TLWWriter.WriteTree(T: TTreeView; O: TJSONObject);
var
  arr, cols: TJSONArray;
  n: TTreeNode;
  i, cnt, budget: Integer;
  dbTree: TLWDBTreeView;
  trunc: Boolean;
begin
  { 多列 TreeView：先下发列标题（vcols），前端据此渲染表头与多列行。
     原生 TTreeView 没有列属性，列标题由 lwtreecols 的登记表提供；
     两者都没有时输出保持原样（单列）。 }
  dbTree := nil;
  cnt := 0;
  if T is TLWDBTreeView then
  begin
    dbTree := TLWDBTreeView(T);
    if dbTree.ColumnCount > 1 then
      cnt := dbTree.ColumnCount;
  end
  else
    cnt := LWTreeColumnCount(T);
  if cnt > 1 then
  begin
    cols := TJSONArray.Create;
    for i := 0 to cnt - 1 do
      if dbTree <> nil then
        JArrAddStr(cols, dbTree.ColumnTitle(i))
      else
        JArrAddStr(cols, LWTreeColumnTitle(T, i));
    O.Add('vcols', cols);
  end;

  arr := TJSONArray.Create;
  budget := LW_MAX_GRID_ROWS;
  trunc := False;
  n := T.Items.GetFirstNode;
  while n <> nil do
  begin
    if budget <= 0 then
    begin
      trunc := True;
      Break;
    end;
    arr.Add(TreeNodeJson(T, n, dbTree, budget, trunc));
    n := n.GetNextSibling;
  end;
  O.Add('nodes', arr);
  O.Add('truncated', trunc);
  O.Add('rowselect', T.RowSelect);
  { LCL TTreeView 默认 bsSingle 有边框；不下发前端无从得知（坑 86） }
  O.Add('border', BorderStyleToStr(T.BorderStyle));
end;

procedure TLWWriter.WriteListView(L: TListView; O: TJSONObject);
var
  cols, rows, row: TJSONArray;
  i, j, n: Integer;
  it: TListItem;
begin
  cols := TJSONArray.Create;
  for i := 0 to L.Columns.Count - 1 do
    JArrAddStr(cols, L.Columns[i].Caption);
  O.Add('cols', cols);

  rows := TJSONArray.Create;
  { 审计 #7：ListView 行数上限与网格一致；超出部分不发并标 truncated }
  n := L.Items.Count;
  if n > LW_MAX_GRID_ROWS then n := LW_MAX_GRID_ROWS;
  for i := 0 to n - 1 do
  begin
    it := L.Items[i];
    row := TJSONArray.Create;
    JArrAddStr(row, it.Caption);
    for j := 0 to it.SubItems.Count - 1 do
      JArrAddStr(row, it.SubItems[j]);
    rows.Add(row);
  end;
  O.Add('rows', rows);
  O.Add('truncated', L.Items.Count > LW_MAX_GRID_ROWS);
  O.Add('viewstyle', Ord(L.ViewStyle));
end;

procedure TLWWriter.WriteKindProps(C: TControl; const AKind: string; O: TJSONObject);
begin
  KindProfStart;
  try
    WriteKindPropsBody(C, AKind, O);
  finally
    KindProfStop(AKind);
  end;
end;

procedure TLWWriter.WriteKindPropsBody(C: TControl; const AKind: string; O: TJSONObject);
var
  items, vals: TJSONArray;
  bts: TJSONArray;
  b: TJSONObject;
  bt: TDBNavButtonType;
  a: TControl;
  le: TCustomLabeledEdit;
  lx, ly, sp: Integer;
  lw, lh: Integer;
  fm: TCustomForm;
  i, j: Integer;
  pvComp: TComponent;
  ke: PLWKindEntry;
  s, uri: string;
  gw: Integer;
begin
  { 第三方登记的回调优先：命中且带回调时，节点字段完全由业务侧写，
    不再走下面的内建分支（内建分支里的类型强转会不成立） }
  ke := LwFindKindEntry(C);
  if (ke <> nil) and Assigned(ke^.Props) then
  begin
    ke^.Props(C, O);
    Exit;
  end;
  { TStaticText 与 TLabel 在浏览器端都渲染成一块文字（前端 kind 分别是
    static / label），共用这里输出的 text。之前这里只判 'label'，
    'static' 节点因此没有 text 字段，前端 x-text 绑到空串、控件整个看不见
    （lfm 里 Caption 有值；Ext 层因为拿 caption 兜底才没暴露这个问题）。 }
  if (AKind = 'label') or (AKind = 'static') then
  begin
    { TDBText 的 Caption 由 LCL 的 DataChange 填，但 nogui 下这个赋值链
      并不总能落到 Caption 上（实测一直为空）。直接读绑定字段的 DisplayText，
      语义也更准：标签显示的就是字段当前值。 }
    if C is TDBText then
    begin
      if TDBText(C).Field <> nil then
        O.Add('text', TDBText(C).Field.DisplayText)
      else
        O.Add('text', '');
    end
    else
      O.Add('text', CaptionOf(C));
    if C is TLabel then
    begin
      O.Add('wordwrap', TLabel(C).WordWrap);
      O.Add('textalign', Ord(TLabel(C).Alignment));
      O.Add('layout', Ord(TLabel(C).Layout));
      { AutoSize=True 时 LCL 把盒子缩到文字宽，Alignment（taCenter）因此
        不起作用、文字贴着 Left。nogui 虚拟显示器量不准 CJK 字宽，直接把
        设计期宽度（约等于整窗宽）下发、浏览器再对盒子做 text-align:center，
        标题就会被推到窗中央（About 对话框标题跑中间就是这个）。
        把 AutoSize 下发，浏览器端让 DOM 自适应宽度，与真实 LCL 一致。 }
      O.Add('autosize', TLabel(C).AutoSize);
    end
    else if C is TStaticText then
    begin
      { TStaticText 不是 TLabel：没有 WordWrap / Layout，Alignment 与
        TLabel.Alignment 同为 TAlignment（LCL 序数：0=左/1=右/2=中），
        BorderStyle 是 TStaticBorderStyle（sbsNone/sbsSingle/sbsSunken = 0/1/2），
        Transparent 缺省 True（不画底色）。这三个都决定外观，必须下发，
        否则 sbsSunken 的静态文本在浏览器里会少一圈边框。 }
      O.Add('wordwrap', False);
      O.Add('textalign', Ord(TStaticText(C).Alignment));
      O.Add('staticborder', Ord(TStaticText(C).BorderStyle));
      O.Add('transparent', TStaticText(C).Transparent);
    end;
    { TBoundLabel（TLabeledEdit 的标签）：nogui 下 LCL 的锚点没机会解析，
      位置是 (0,0)。按 LCL 的 DoPositionLabel 语义（枚举 lpAbove/lpBelow/
      lpLeft/lpRight = 0/1/2/3，间距默认 3）+ 宿主编辑框的最终边界重摆；
      浏览器端渲染后还会按标签真实宽高精修一次 }
    if C is TBoundLabel then
    begin
      if (C.Owner is TCustomLabeledEdit) then
      begin
        le := TCustomLabeledEdit(C.Owner);
        sp := le.LabelSpacing;
        if sp <= 0 then sp := 3;
        O.Add('boundfor', le.Name);
        O.Add('labelpos', Ord(le.LabelPosition));
        { 浏览器端按这个间距贴编辑框；LCL 的 LabelSpacing 默认 3 }
        O.Add('labelspacing', sp);
        { 坑 176：TBoundLabel 的运行期宽高没参与 LFM 的 PPI 折算
          （AutoSize 标签同源，坑 155）—— 144PPI 设计的窗体里标签
          Height 还是原始 27，而编辑框的 Top 已被折成 96 系的值。
          直接拿 C.Height/C.Width 摆位是两套坐标混算：lpAbove 时
          标签和输入框之间多出 (27-18)=9px 的缝。这里先按宿主窗体的
          DesignTimePPI -> PixelsPerInch 折到同一坐标系再算。
          编辑框自己（AutoSize 的 TEdit 后代）的 Height 也没折，但
          浏览器渲染后以真实矩形为准精修，这里只求初值不离谱。 }
        lw := C.Width;
        lh := C.Height;
        fm := RootFormOf(C);
        if (fm <> nil) and (fm.DesignTimePPI > 0) and (fm.PixelsPerInch > 0) and
          (fm.DesignTimePPI <> fm.PixelsPerInch) then
        begin
          lw := Round(lw * fm.PixelsPerInch / fm.DesignTimePPI);
          lh := Round(lh * fm.PixelsPerInch / fm.DesignTimePPI);
        end;
        case le.LabelPosition of
          lpAbove: begin lx := le.Left; ly := le.Top - lh - sp; end;
          lpBelow: begin lx := le.Left; ly := le.Top + le.Height + sp; end;
          lpLeft:  begin lx := le.Left - lw - sp;
                         ly := le.Top + (le.Height - lh) div 2; end;
          lpRight: begin lx := le.Left + le.Width + sp;
                         ly := le.Top + (le.Height - lh) div 2; end;
        else begin lx := C.Left; ly := C.Top; end;
        end;
        O.Elements['x'] := TJSONIntegerNumber.Create(lx);
        O.Elements['y'] := TJSONIntegerNumber.Create(ly);
      end;
    end;
  end
  else if AKind = 'edit' then
  begin
    { 用 TCustomEdit 而非 TEdit：TLabeledEdit / TEdit 的派生类都会落到
      'edit' 这个 kind，硬转 TEdit 在 TLabeledEdit 上会越界读字段而崩。
      Text/ReadOnly/PasswordChar/MaxLength/Alignment 都定义在 TCustomEdit。 }
    O.Add('text', TCustomEdit(C).Text);
    O.Add('readonly', TCustomEdit(C).ReadOnly);
    O.Add('password', TCustomEdit(C).PasswordChar <> #0);
    O.Add('maxlength', TCustomEdit(C).MaxLength);
    O.Add('alignment', Ord(TCustomEdit(C).Alignment));
  end
  else if AKind = 'maskedit' then
  begin
    O.Add('text', TMaskEdit(C).Text);
    O.Add('readonly', TMaskEdit(C).ReadOnly);
    O.Add('editmask', TMaskEdit(C).EditMask);
  end
  else if AKind = 'memo' then
  begin
    O.Add('text', TMemo(C).Lines.Text);
    O.Add('readonly', TMemo(C).ReadOnly);
    O.Add('scrollbars', Ord(TMemo(C).ScrollBars));
    O.Add('wordwrap', TMemo(C).WordWrap);
  end
  else if AKind = 'spin' then
  begin
    O.Add('value', TSpinEdit(C).Value);
    O.Add('min', TSpinEdit(C).MinValue);
    O.Add('max', TSpinEdit(C).MaxValue);
  end
  else if AKind = 'floatspin' then
  begin
    O.Add('value', TFloatSpinEdit(C).Value);
    O.Add('min', TFloatSpinEdit(C).MinValue);
    O.Add('max', TFloatSpinEdit(C).MaxValue);
    O.Add('decimals', TFloatSpinEdit(C).DecimalPlaces);
  end
  else if AKind = 'checkbox' then
  begin
    O.Add('checked', TCheckBox(C).Checked);
    O.Add('allowgrayed', TCheckBox(C).AllowGrayed);
    O.Add('state', Ord(TCheckBox(C).State));
  end
  else if AKind = 'radio' then
  begin
    O.Add('checked', TRadioButton(C).Checked);
    if C.Parent <> nil then
      O.Add('group', C.Parent.Name)
    else
      O.Add('group', '');
  end
  else if (AKind = 'combo') then
  begin
    items := TJSONArray.Create;
    for i := 0 to TComboBox(C).Items.Count - 1 do
      JArrAddStr(items, TComboBox(C).Items[i]);
    O.Add('items', items);
    O.Add('index', TComboBox(C).ItemIndex);
    O.Add('text', TComboBox(C).Text);
    O.Add('editable', TComboBox(C).Style <> csDropDownList);
    O.Add('sorted', TComboBox(C).Sorted);
  end
  else if AKind = 'listbox' then
  begin
    items := TJSONArray.Create;
    for i := 0 to TListBox(C).Items.Count - 1 do
      JArrAddStr(items, TListBox(C).Items[i]);
    O.Add('items', items);
    O.Add('index', TListBox(C).ItemIndex);
    O.Add('multiselect', TListBox(C).MultiSelect);
    O.Add('sorted', TListBox(C).Sorted);
    { LCL TListBox 默认 bsSingle：浏览器端要画出边框（坑 85） }
    O.Add('border', BorderStyleToStr(TListBox(C).BorderStyle));
  end
  else if AKind = 'dbgrid' then
    WriteDBGrid(TDBGrid(C), O)
  else if AKind = 'dbnav' then
  begin
    { TDBNavigator（原生类型；nogui 下实例是 lwdbnav 的子类）：
      按 LCL 的按钮顺序下发可见按钮与各自 Enabled。Enabled 由 LCL 的
      DataChanged / EditingChanged 随数据集状态维护，这里只读。 }
    bts := TJSONArray.Create;
    for bt := Low(TDBNavButtonType) to High(TDBNavButtonType) do
      if bt in TDBNavigator(C).VisibleButtons then
      begin
        b := TJSONObject.Create;
        b.Add('id', LWNavBtnToId(bt));
        b.Add('en', LWNavBtnEnabled(TDBNavigator(C), bt));
        bts.Add(b);
      end;
    O.Add('buttons', bts);
  end
  else if AKind = 'dbedit' then
  begin
    WriteDBField(C, O);
    O.Add('password', TDBEdit(C).PasswordChar <> #0);
    O.Add('alignment', Ord(TDBEdit(C).Alignment));
  end
  else if AKind = 'dbmemo' then
  begin
    WriteDBField(C, O);
    O.Add('scrollbars', Ord(TDBMemo(C).ScrollBars));
    O.Add('wordwrap', TDBMemo(C).WordWrap);
  end
  else if AKind = 'dbcheckbox' then
  begin
    WriteDBField(C, O);
    if LWDBControlField(C) <> nil then
      O.Add('checked', LWDBControlField(C).AsBoolean)
    else
      O.Add('checked', TDBCheckBox(C).Checked);
  end
  else if AKind = 'dbcombo' then
  begin
    WriteDBField(C, O);
    items := TJSONArray.Create;
    for i := 0 to TDBComboBox(C).Items.Count - 1 do
      JArrAddStr(items, TDBComboBox(C).Items[i]);
    O.Add('items', items);
  end
  else if AKind = 'dblistbox' then
  begin
    WriteDBField(C, O);
    items := TJSONArray.Create;
    for i := 0 to TDBListBox(C).Items.Count - 1 do
      JArrAddStr(items, TDBListBox(C).Items[i]);
    O.Add('items', items);
    O.Add('index', TDBListBox(C).ItemIndex);
    O.Add('border', BorderStyleToStr(TDBListBox(C).BorderStyle));
  end
  else if AKind = 'dbimage' then
  begin
    WriteDBField(C, O);
    WritePicture(C, TDBImage(C).Picture, TDBImage(C).Stretch, TDBImage(C).Center, O);
  end
  else if AKind = 'dblookuplist' then
  begin
    WriteDBField(C, O);
    WriteLookupList(TDBLookupListBox(C), O);
  end
  else if AKind = 'dbradiogroup' then
  begin
    WriteDBField(C, O);
    items := TJSONArray.Create;
    for i := 0 to TDBRadioGroup(C).Items.Count - 1 do
      JArrAddStr(items, TDBRadioGroup(C).Items[i]);
    O.Add('items', items);
    vals := TJSONArray.Create;
    for i := 0 to TDBRadioGroup(C).Values.Count - 1 do
      JArrAddStr(vals, TDBRadioGroup(C).Values[i]);
    O.Add('values', vals);
    O.Add('value', TDBRadioGroup(C).Value);
  end
  else if AKind = 'radiogroup' then
  begin
    items := TJSONArray.Create;
    for i := 0 to TRadioGroup(C).Items.Count - 1 do
      JArrAddStr(items, LWLangText(TRadioGroup(C).Items[i]));
    O.Add('items', items);
    O.Add('index', TRadioGroup(C).ItemIndex);
    O.Add('cols', TRadioGroup(C).Columns);
  end
  else if AKind = 'checkgroup' then
  begin
    items := TJSONArray.Create;
    vals := TJSONArray.Create;
    for i := 0 to TCheckGroup(C).Items.Count - 1 do
    begin
      JArrAddStr(items, LWLangText(TCheckGroup(C).Items[i]));
      vals.Add(TCheckGroup(C).Checked[i]);
    end;
    O.Add('items', items);
    O.Add('checked', vals);
    O.Add('cols', TCheckGroup(C).Columns);
  end
  else if AKind = 'checklistbox' then
  begin
    items := TJSONArray.Create;
    vals := TJSONArray.Create;
    for i := 0 to TCheckListBox(C).Items.Count - 1 do
    begin
      JArrAddStr(items, LWLangText(TCheckListBox(C).Items[i]));
      vals.Add(TCheckListBox(C).Checked[i]);
    end;
    O.Add('items', items);
    O.Add('checked', vals);
    O.Add('index', TCheckListBox(C).ItemIndex);
    O.Add('border', BorderStyleToStr(TCheckListBox(C).BorderStyle));
  end
  else if AKind = 'valeditor' then
  begin
    { 键值对编辑器。注意 LCL 的怪癖：Keys[i]=Cells[0,i] 是网格行号
      （0 = 标题行），而 Strings.Count 是数据行数（不含标题行）。
      所以数据行是网格行 1..Strings.Count。 }
    items := TJSONArray.Create;
    vals := TJSONArray.Create;
    for i := 1 to TValueListEditor(C).Strings.Count do
    begin
      JArrAddStr(items, TValueListEditor(C).Keys[i]);
      JArrAddStr(vals, TValueListEditor(C).Values[TValueListEditor(C).Keys[i]]);
    end;
    O.Add('keys', items);
    O.Add('values', vals);
    O.Add('titles', TValueListEditor(C).TitleCaptions.CommaText);
    try
      O.Add('selrow', TValueListEditor(C).Row - 1);
    except
      O.Add('selrow', -1);
    end;
  end
  else if AKind = 'dblookup' then
  begin
    WriteDBField(C, O);
    WriteLookupCombo(TDBLookupComboBox(C), O);
  end
  else if AKind = 'grid' then
    WriteGrid(TStringGrid(C), O)
  else if AKind = 'drawgrid' then
    WriteDrawGrid(TDrawGrid(C), O)
  else if AKind = 'tree' then
  begin
    if C is TTreeView then
      WriteTree(TTreeView(C), O)
    {$IFDEF LW_VIRTUALTREEVIEW}
    else if C is TBaseVirtualTree then
    begin
      O.Add('nodes', LWVirtualTreeNodesJson(TBaseVirtualTree(C)));
      { 前端据此把节点路径 id 回传，服务端按路径找回虚拟节点 }
      O.Add('vtree', True);
      O.Add('vcols', LWVirtualTreeColumnsJson(TBaseVirtualTree(C)));
    end;
    {$ENDIF}
  end
  else if AKind = 'listview' then
    WriteListView(TListView(C), O)
  else if AKind = 'bitbtn' then
  begin
    { Kind 映射成浏览器端的图标按钮（bkCustom=0 不加图标）；
      nogui 下读 Kind 若抛异常（位图资源缺失）就按 bkCustom 处理 }
    try
      O.Add('btnkind', Ord(TBitBtn(C).Kind));
    except
      O.Add('btnkind', 0);
    end;
    { Glyph 位图（LFM 的 Glyph.Data 或运行期赋的图）-> PNG data URI。
      有 Glyph 时 LCL 优先画它而不是 Kind 内置图标；NumGlyphs>1 是多态图
      （横向拼接），浏览器端只显示第一格（正常态）。 }
    if not TBitBtn(C).Glyph.Empty then
    begin
      { 多态图（NumGlyphs>1，横向拼接各态）由服务端裁好第一格再下发：
        浏览器端只收到正常态这一幅，不依赖前端裁剪，也不会把整幅拼图
        （含第二格文字/图案）当成图标显示 }
      if (TBitBtn(C).NumGlyphs > 1) and
        (TBitBtn(C).Glyph.Width >= TBitBtn(C).NumGlyphs) then
      begin
        gw := TBitBtn(C).Glyph.Width div TBitBtn(C).NumGlyphs;
        uri := GlyphURI(C, TBitBtn(C).Glyph, gw);
      end
      else
      begin
        gw := TBitBtn(C).Glyph.Width;
        uri := GlyphURI(C, TBitBtn(C).Glyph, 0);
      end;
      if uri <> '' then
      begin
        O.Add('glyph', uri);
        O.Add('glyphw', gw);
        O.Add('glyphh', TBitBtn(C).Glyph.Height);
        O.Add('glyphnum', 1);
        O.Add('glayout', Ord(TBitBtn(C).Layout));
        O.Add('gspacing', TBitBtn(C).Spacing);
      end;
    end;
  end
  else if AKind = 'speedbutton' then
  begin
    { 按下态 + 组号：浏览器端据此恢复"可保持按下"的观感 }
    O.Add('down', TSpeedButton(C).Down);
    O.Add('groupindex', TSpeedButton(C).GroupIndex);
  end
  else if AKind = 'progress' then
  begin
    O.Add('pos', TProgressBar(C).Position);
    O.Add('min', TProgressBar(C).Min);
    O.Add('max', TProgressBar(C).Max);
    O.Add('orientation', Ord(TProgressBar(C).Orientation));
  end
  else if AKind = 'trackbar' then
  begin
    O.Add('pos', TTrackBar(C).Position);
    O.Add('min', TTrackBar(C).Min);
    O.Add('max', TTrackBar(C).Max);
    O.Add('frequency', TTrackBar(C).Frequency);
    { 竖直滑条（Orientation=trVertical）：不下发的话浏览器端渲染成横的 }
    O.Add('orientation', Ord(TTrackBar(C).Orientation));
  end
  else if AKind = 'updown' then
  begin
    O.Add('value', TUpDown(C).Position);
    O.Add('min', Integer(TUpDown(C).Min));
    O.Add('max', Integer(TUpDown(C).Max));
    { 步进量（坑 152）：浏览器端箭头按 Increment 步进，缺省 1 }
    O.Add('inc', TUpDown(C).Increment);
    { TUpDown 挂了 Associate 之后，LCL 会在 Associate 的 ChangeBounds 里
      用 UpdateAlignButtonPos 自己挪位置。lfm 里的 DesignTimePPI（IDE 保存
      窗体时按显示器 DPI 写成 144）和服务端 nogui 的 96 PPI 不一致时，
      AutoAdjustLayout 的缩放过程中会触发这个回调，回调按"缩放了一半"的
      边界算位置，之后自身再被缩放一次 → 坐标彻底跑偏（gallery 里 TUpDown
      飘到 trackbar 上方就是这样）。这里直接按 Associate 的最终边界推导，
      与 PPI 缩放无关，浏览器端稳定贴着编辑框。 }
    if (C is TUpDown) and (TUpDown(C).Associate <> nil) then
    begin
      a := TUpDown(C).Associate;
      case TUpDown(C).AlignButton of
        udLeft:
          begin
            O.Elements['x'] := TJSONIntegerNumber.Create(a.Left - C.Width);
            O.Elements['y'] := TJSONIntegerNumber.Create(a.Top);
          end;
        udTop:
          begin
            O.Elements['x'] := TJSONIntegerNumber.Create(a.Left);
            O.Elements['y'] := TJSONIntegerNumber.Create(a.Top - C.Height);
          end;
        udBottom:
          begin
            O.Elements['x'] := TJSONIntegerNumber.Create(a.Left);
            O.Elements['y'] := TJSONIntegerNumber.Create(a.Top + a.Height);
          end;
      else
        { udRight：编辑框右缘 }
        O.Elements['x'] := TJSONIntegerNumber.Create(a.Left + a.Width);
        O.Elements['y'] := TJSONIntegerNumber.Create(a.Top);
      end;
      O.Elements['h'] := TJSONIntegerNumber.Create(a.Height);
    end;
  end
  else if AKind = 'shape' then
  begin
    { 形状类型：浏览器端按它决定圆角/椭圆，否则圆角矩形会被画成直角块 }
    O.Add('shapestyle', Ord(TShape(C).Shape));
  end
  else if AKind = 'image' then
    WriteImage(TImage(C), O)
  else if AKind = 'captcha' then
  begin
    { 图形验证码：src 就是浏览器要拉的那张 PNG 的地址。
      令牌 = 哪一张图，版本 = 第几次换图 —— 版本号不变时补丁不会重设
      src，浏览器不会白拉一张新图（用户已经看清的码不会中途失效）。 }
    O.Add('src', '/lw/api/captcha?k=' + TLWCaptcha(C).Token +
      '&v=' + IntToStr(TLWCaptcha(C).Version) +
      '&n=' + IntToStr(TLWCaptcha(C).CaptchaLength) +
      '&w=' + IntToStr(C.Width) + '&h=' + IntToStr(C.Height));
    O.Add('captchalen', TLWCaptcha(C).CaptchaLength);
  end
  else if AKind = 'panel' then
  begin
    O.Add('bevel', Ord(TPanel(C).BevelOuter));
    O.Add('border', BorderStyleToStr(TPanel(C).BorderStyle));
    if C is TScrollBox then
      O.Add('autoscroll', TScrollBox(C).AutoScroll);
  end
  else if AKind = 'scrollbox' then
  begin
    { TScrollBox 是 TScrollingWinControl 系（不是 TPanel），因此不会进上面
      那个 panel 分支：以前这个 kind 一条属性都不发，浏览器端只能靠
      k='scrollbox' 硬编码滚动 —— 默认的 bsSingle 边框一直缺失（坑 121）。
      TScrollBox 的 LCL 默认值：BorderStyle=bsSingle、AutoScroll=True。 }
    O.Add('border', BorderStyleToStr(TScrollBox(C).BorderStyle));
    O.Add('autoscroll', TScrollBox(C).AutoScroll);
  end
  else if AKind = 'tabs' then
  begin
    if TPageControl(C).ActivePage <> nil then
      O.Add('active', TPageControl(C).ActivePage.PageIndex)
    else
      O.Add('active', 0);
    O.Add('tabpos', Ord(TPageControl(C).TabPosition));
  end
  else if AKind = 'statusbar' then
  begin
    items := TJSONArray.Create;
    for i := 0 to TStatusBar(C).Panels.Count - 1 do
      JArrAddStr(items, TStatusBar(C).Panels[i].Text);
    O.Add('panels', items);
    O.Add('sizegrip', TStatusBar(C).SizeGrip);
  end
  else if AKind = 'tabctl' then
  begin
    { TTabControl：页签是 Tabs 字符串列表，内容是一块公共客户区 }
    items := TJSONArray.Create;
    for i := 0 to TTabControl(C).Tabs.Count - 1 do
      JArrAddStr(items, TTabControl(C).Tabs[i]);
    O.Add('tabitems', items);
    O.Add('tabindex', TTabControl(C).TabIndex);
  end
  else if AKind = 'editbtn' then
  begin
    { TCustomEditButton 族（TFileNameEdit 等）：本体是单行编辑框 + 按钮 }
    O.Add('text', TCustomEditButton(C).Text);
    O.Add('readonly', TCustomEditButton(C).ReadOnly);
    { 按钮文字/宽度按 LCL 的实际值下发（ButtonCaption='ok' 就显示 ok）；
      仅默认情况（空文字 / 宽度未设）不下发，客户端回退 "…" + 26px }
    if TCustomEditButtonAccess(C).ButtonCaption <> '' then
      O.Add('btncap', TCustomEditButtonAccess(C).ButtonCaption);
    if TCustomEditButtonAccess(C).ButtonWidth > 0 then
      O.Add('btnw', TCustomEditButtonAccess(C).ButtonWidth);
  end
  else if AKind = 'button' then
  begin
    { TToggleBox（TCustomButton 系）：Checked 就是按下态 }
    if C is TToggleBox then
    begin
      O.Add('down', TToggleBox(C).Checked);
      O.Add('allowup', True);
    end;
  end
  else if AKind = 'toolbutton' then
  begin
    O.Add('style', Ord(TToolButton(C).Style));
    { 分隔符两种都要算上：tbsDivider 与 tbsSeparator（gallery 的工具条
      用的是 tbsSeparator，只认 Divider 时它被渲染成空按钮） }
    O.Add('sep', TToolButton(C).Style in [tbsDivider, tbsSeparator]);
  end
  else if AKind = 'fileupload' then
  begin
    O.Add('filter', TLWFileUpload(C).Filter);
    O.Add('multiple', TLWFileUpload(C).Multiple);
    O.Add('maxsize', TLWFileUpload(C).MaxSizeKB);
    O.Add('lastfile', ExtractFileName(TLWFileUpload(C).LastFileName));
    items := TJSONArray.Create;
    for i := 0 to TLWFileUpload(C).UploadedFiles.Count - 1 do
      JArrAddStr(items, TLWFileUpload(C).UploadedFiles[i]);
    O.Add('files', items);
  end
  else if AKind = 'camera' then
  begin
    { 相机按钮：filter/multiple 不用（系统相机只交回一张图，前端固定
      accept=image/*）；capture 决定唤起前置还是后置摄像头 }
    O.Add('capture', LWCameraFacingAttr(TLWCamera(C).Facing));
    { 预览目标：PreviewImage 里填的控件名 -> 节点 id（0 = 不回显）。
      下发 id 而不是名字：模板模式有 data-lw-ph 可查，无模板模式没有，
      前端统一按 id 从元素表里取更可靠 }
    i := 0;
    if (TLWCamera(C).PreviewImage <> '') and (C.Owner <> nil) then
    begin
      pvComp := C.Owner.FindComponent(TLWCamera(C).PreviewImage);
      if pvComp is TControl then
        i := NodeId(TControl(pvComp));
    end;
    O.Add('preview', i);
    O.Add('maxsize', TLWCamera(C).MaxSizeKB);
    O.Add('lastfile', ExtractFileName(TLWCamera(C).LastFileName));
    items := TJSONArray.Create;
    for i := 0 to TLWCamera(C).UploadedFiles.Count - 1 do
      JArrAddStr(items, TLWCamera(C).UploadedFiles[i]);
    O.Add('files', items);
  end
  else if AKind = 'htmlframe' then
  begin
    { 面板里渲染一段任意 HTML（uniHTMLFrame 对应物）。
      HTML 内容是业务代码给的，视作可信内容原样下发；
      前端把换行统一成 \n，ext 的 html 配置按标记解析。
      bevel/border 与 panel 同语义：LCL 的 BevelOuter 默认 bvRaised，
      浏览器端据此画 1px 边（BevelOuter=bvNone + BorderStyle=bsNone
      才是真正无边框） }
    s := TLWHTMLFrame(C).HTML.Text;
    if Assigned(LWHTMLFrameSanitize) then
      s := LWHTMLFrameSanitize(s);
    O.Add('html', s);
    O.Add('bevel', Ord(TCustomPanel(C).BevelOuter));
    O.Add('border', BorderStyleToStr(TCustomPanel(C).BorderStyle));
  end
  else if AKind = 'pdfframe' then
  begin
    { iframe 的 src：/lw/view?t=<令牌> 或外部 URL，没有文件就是空串。
      ViewURL 每次调用都 Touch 续期查看令牌 }
    O.Add('url', TLWPDFFrame(C).ViewURL);
    O.Add('file', ExtractFileName(TLWPDFFrame(C).PDFFile));
    O.Add('bevel', Ord(TCustomPanel(C).BevelOuter));
    O.Add('border', BorderStyleToStr(TCustomPanel(C).BorderStyle));
  end
  else if AKind = 'gauge' then
  begin
    { TLWGauge：盘面参数。数值/阈值改变后下一次协调自然重画 }
    O.Add('value', TLWGauge(C).Value);
    O.Add('min', TLWGauge(C).Min);
    O.Add('max', TLWGauge(C).Max);
    O.Add('unit', TLWGauge(C).UnitText);
    O.Add('warn', TLWGauge(C).WarnAt);
    O.Add('danger', TLWGauge(C).DangerAt);
  end
  else if AKind = 'color' then
  begin
    { TLWColorPicker：当前颜色（#rrggbb），色块由浏览器画 }
    O.Add('value', ColorToCSS(TControl(C).Color));
  end
  else if AKind = 'chart' then
  begin
    { TLWChart（uniChart 对应物）：类型 + X 轴标签 + 系列数组。
      数值逐行解析（Values 每行一个点），解析失败按 0 处理。
      bevel/border 与 htmlframe/pdfframe 同语义（宿主 TCustomPanel，
      BevelOuter 默认 bvRaised → 浏览器端画 1px 边） }
    case TLWChart(C).ChartType of
      ctBar: O.Add('charttype', 'bar');
      ctPie: O.Add('charttype', 'pie');
    else
      O.Add('charttype', 'line');
    end;
    O.Add('title', LWLangText(TLWChart(C).Title));
    items := TJSONArray.Create;
    for i := 0 to TLWChart(C).Categories.Count - 1 do
      JArrAddStr(items, TLWChart(C).Categories[i]);
    O.Add('categories', items);
    items := TJSONArray.Create;
    for i := 0 to TLWChart(C).Series.Count - 1 do
    begin
      b := TJSONObject.Create;
      b.Add('name', TLWSeriesItem(TLWChart(C).Series.Items[i]).Name);
      vals := TJSONArray.Create;
      for j := 0 to TLWSeriesItem(TLWChart(C).Series.Items[i]).Values.Count - 1 do
        vals.Add(StrToFloatDef(Trim(TLWSeriesItem(TLWChart(C).Series.Items[i]).Values[j]), 0, LWInvariantFormatSettings));
      b.Add('values', vals);
      items.Add(b);
    end;
    O.Add('series', items);
    O.Add('bevel', Ord(TCustomPanel(C).BevelOuter));
    O.Add('border', BorderStyleToStr(TCustomPanel(C).BorderStyle));
  end
  else if (AKind = 'dateedit') or (AKind = 'timeedit') then
  begin
    { TDateEdit/TTimeEdit：text 是设计期显示串，iso 是统一格式
      （yyyy-mm-dd / hh:nn:ss），前端按 ISO 解析，免掉服务端/浏览器
      本地化格式的对不上 }
    { 注意：本机 Lazarus 的 TCustomEditButton 继承 TCustomAbstractGroupedEdit
      （TCustomPanel 系），不是 TCustomEdit，因此必须按 TCustomEditButton 转 }
    O.Add('text', (C as TCustomEditButton).Text);
    O.Add('readonly', (C as TCustomEditButton).ReadOnly);
    { Date/Time 可能是脏值（DB 里塞过垃圾日期时 Date=天文数字），直接
      FormatDateTime 会抛 EConvertError —— 坑 107 复测时 deDate 就是这样。
      降级成空 iso（前端显示 text），不要让整个控件降级。 }
    try
      if AKind = 'dateedit' then
        O.Add('iso', FormatDateTime('yyyy-mm-dd', TDateEdit(C).Date))
      else
        O.Add('iso', FormatDateTime('hh:nn:ss', TTimeEdit(C).Time));
    except
      O.Add('iso', '');
    end;
  end
  else if AKind = 'unknown' then
    O.Add('unsupported', True);
end;

function TLWWriter.WriteChildren(WC: TWinControl): TJSONArray;
var
  arr: TJSONArray;
  i: Integer;
  c: TControl;
  snap: array of TControl;
begin
  arr := TJSONArray.Create;
  { 审计 #1：先拍 Controls 快照再序列化——序列化期间业务回调可能动态
    增删控件，直接按活列表遍历会漏项/越界。
    Controls[] 的顺序就是 z 顺序，后加的盖在前面，直接沿用 }
  SetLength(snap, WC.ControlCount);
  for i := 0 to High(snap) do
    snap[i] := WC.Controls[i];
  for i := 0 to High(snap) do
  begin
    c := snap[i];
    if c = nil then Continue;
    if c is TCustomForm then Continue;
    { TStringGrid / TListView 之类的控件会在内部造一个不可见的单元格编辑器，
      它不是设计师放的控件，不能序列化出去 }
    if IsInternalControl(c) then Continue;
    arr.Add(WriteControl(c));
  end;
  Result := arr;
end;

function TLWWriter.WriteControl(C: TControl): TJSONObject;
var
  kind: string;
  o: TJSONObject;
begin
  o := nil;
  kind := '';
  try
    kind := KindOf(C);
    o := MakeBase(C, kind);
    WriteKindProps(C, kind, o);
    if C is TWinControl then
      o.Add('children', WriteChildren(TWinControl(C)))
    else
      o.Add('children', TJSONArray.Create);
    Result := o;
  except
    on E: Exception do
    begin
      { 坑 107：单控件序列化失败不炸整个 payload —— 降级成带 err 的占位节点。
        前端只少一块内容，其余控件照常下发；请求本身不 500。
        （半途丢弃的 o 直接释放重建，不带半截数据。） }
      o.Free;
      if kind = '' then
        kind := 'unknown';
      Result := MakeBase(C, kind);
      Result.Add('err', E.ClassName + ': ' + E.Message);
      LWLogFmt('[writer] 控件 %s (%s) 序列化失败，已降级: %s',
        [C.Name, C.ClassName, E.Message]);
    end;
  end;
end;

function TLWWriter.WriteMenuItems(MI: TMenuItem): TJSONArray;
var
  arr: TJSONArray;
  i: Integer;
  it: TMenuItem;
  o: TJSONObject;
begin
  arr := TJSONArray.Create;
  for i := 0 to MI.Count - 1 do
  begin
    it := MI.Items[i];
    if not it.Visible then Continue;
    o := TJSONObject.Create;
    o.Add('id', NodeId(it));
    { 原样下发（保留 & 助记符；分隔线是单独的 '-'）。TMenuItem 的 Caption
      里 &X 由浏览器端 accText/accHtml 画成带下划线的 X，&& 转义成字面 &。 }
    o.Add('caption', LWLangText(it.Caption));
    o.Add('enabled', it.Enabled);
    o.Add('checked', it.Checked);
    o.Add('sep', it.Caption = '-');
    { ShortCutToText(0) 在部分 LCL 版本里会返回 'Unknown'，无快捷键就不要写 }
    if it.ShortCut <> 0 then
      o.Add('shortcut', ShortCutToText(it.ShortCut));
    o.Add('ev', WriteEvents(it, it.Count = 0));
    if it.Count > 0 then
      o.Add('items', WriteMenuItems(it))
    else
      o.Add('items', TJSONArray.Create);
    arr.Add(o);
  end;
  Result := arr;
end;

function TLWWriter.BitmapDataURI(AComp: TComponent; B: TBitmap): string;
begin
  Result := '';
  if (B = nil) or B.Empty then Exit;
  Result := ImageURI(AComp, B);
end;

{ TBitBtn.Glyph -> 透明底 PNG data URI。
  已带 alpha 的位图（PNG 来源）原样保留；否则按 LCL 的 tmAuto 规则把
  透明色键抠透明：TransparentColor 为 clDefault/clNone 时取左下角像素
  （TBitmap.RequestTransparentColor 同规则），命中的像素 alpha 置 0。
  输出走会话图片缓存（指纹加 ':g'，与 ImageURI 的不透明版本区分）。 }
function TLWWriter.GlyphURI(AComp: TComponent; B: TBitmap; ACropW: Integer): string;
var
  baseFp, fp: string;
  canCache: Boolean;
  ii, clip: TLazIntfImage;
  png: TPortableNetworkGraphic;
  ms: TMemoryStream;
  x, y: Integer;
  tc: TColor;
  key, c: TFPColor;
  hasAlpha: Boolean;
begin
  Result := '';
  if (B = nil) or B.Empty then Exit;
  canCache := Assigned(FImgCacheGet) and Assigned(FImgCachePut) and (AComp <> nil);
  baseFp := '';
  fp := '';
  if canCache then
  begin
    baseFp := ImageFingerprint(B);
    if baseFp <> '' then
    begin
      fp := baseFp + ':g';
      if FImgCacheGet(AComp, fp, Result) then Exit;
    end;
  end;
  try
    ii := B.CreateIntfImage;
    if ii = nil then Exit;
    try
      hasAlpha := False;
      for y := 0 to ii.Height - 1 do
      begin
        for x := 0 to ii.Width - 1 do
          if ii.Colors[x, y].Alpha < $FFFF then
          begin
            hasAlpha := True;
            Break;
          end;
        if hasAlpha then Break;
      end;
      if (not hasAlpha) and (ii.Width > 0) and (ii.Height > 0) then
      begin
        tc := B.TransparentColor;
        if (tc = clNone) or (tc = clDefault) then
          key := ii.Colors[0, ii.Height - 1]
        else
          key := TColorToFPColor(tc);
        for y := 0 to ii.Height - 1 do
          for x := 0 to ii.Width - 1 do
          begin
            c := ii.Colors[x, y];
            if (c.Red = key.Red) and (c.Green = key.Green) and (c.Blue = key.Blue) then
            begin
              c.Alpha := 0;
              { 透明像素交替给两种 RGB：LCL 的 PNG 写出器发现"所有透明像素
                同色"时会压成 RGB+tRNS（透明键），有些浏览器/图形环境不认
                tRNS 就画成不透明色块；故意错开两种颜色迫使它写出带真正
                alpha 通道的 RGBA PNG，透明才到处都生效 }
              if ((x + y) and 1) <> 0 then
              begin
                c.Red := 0;
                c.Green := 0;
                c.Blue := 0;
              end;
              ii.Colors[x, y] := c;
            end;
          end;
      end;
      { 多态图只导出第一格（正常态）：裁掉右侧其它态，浏览器端按单幅渲染 }
      clip := nil;
      if (ACropW > 0) and (ACropW < ii.Width) then
      begin
        clip := TLazIntfImage.CreateCompatible(ii, ACropW, ii.Height);
        clip.CopyPixels(ii, 0, 0);
      end;
      png := TPortableNetworkGraphic.Create;
      ms := TMemoryStream.Create;
      try
        if clip <> nil then
          png.LoadFromIntfImage(clip)
        else
          png.LoadFromIntfImage(ii);
        png.SaveToStream(ms);
        ms.Position := 0;
        Result := 'data:image/png;base64,' + Base64FromStream(ms);
      finally
        png.Free;
        ms.Free;
        clip.Free;
      end;
    finally
      ii.Free;
    end;
  except
    Result := '';
  end;
  if canCache and (fp <> '') and (Result <> '') then
    FImgCachePut(AComp, fp, Result);
end;

function TLWWriter.WriteSideItems(MI: TMenuItem): TJSONArray;
var
  arr: TJSONArray;
  i: Integer;
  it: TMenuItem;
  o: TJSONObject;
  uri: string;
begin
  arr := TJSONArray.Create;
  for i := 0 to MI.Count - 1 do
  begin
    it := MI.Items[i];
    if not it.Visible then Continue;
    o := TJSONObject.Create;
    o.Add('id', NodeId(it));
    { 原样下发（保留 & 助记符；分隔线是单独的 '-'）。TMenuItem 的 Caption
      里 &X 由浏览器端 accText/accHtml 画成带下划线的 X，&& 转义成字面 &。 }
    o.Add('caption', LWLangText(it.Caption));
    o.Add('enabled', it.Enabled);
    o.Add('checked', it.Checked);
    o.Add('sep', it.Caption = '-');
    o.Add('tag', it.Tag);
    if it.ShortCut <> 0 then
      o.Add('shortcut', ShortCutToText(it.ShortCut));
    { 图标：IDE 菜单编辑器给单项设的 Bitmap -> PNG data URI 内联。
      注意 nogui 下 TImageList 不可用，只用 Bitmap（HasBitmap 走 ImageList
      的情况在这里会抛异常，兜住当没图标）}
    uri := '';
    try
      if it.HasBitmap then
        uri := BitmapDataURI(it, it.Bitmap);
    except
      uri := '';
    end;
    o.Add('icon', uri);
    o.Add('ev', WriteEvents(it, it.Count = 0));
    o.Add('items', WriteSideItems(it));
    arr.Add(o);
  end;
  Result := arr;
end;

function TLWWriter.WriteSideMenu(SM: TLWSideMenu): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('name', SM.Name);
  Result.Add('width', SM.SideWidth);
  Result.Add('itemheight', SM.ItemHeight);
  Result.Add('header', LWLangText(SM.HeaderCaption));
  Result.Add('firstopen', SM.FirstGroupOpen);
  Result.Add('items', WriteSideItems(SM.Items));
end;

function TLWWriter.FindSideMenu(AForm: TCustomForm): TLWSideMenu;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to AForm.ComponentCount - 1 do
    if AForm.Components[i] is TLWSideMenu then
      Exit(TLWSideMenu(AForm.Components[i]));
end;

function TLWWriter.WriteForm(AForm: TCustomForm; AIsModal: Boolean): TJSONObject;
var
  o: TJSONObject;
  i: Integer;
  c: TControl;
  arr: TJSONArray;
  sb: TStatusBar;
  bs: string;
  snap: array of TControl;
begin
  o := TJSONObject.Create;
  o.Add('id', NodeId(AForm));
  o.Add('kind', 'form');
  o.Add('name', AForm.Name);
  o.Add('cls', AForm.ClassName);
  o.Add('caption', LWLangText(AForm.Caption));
  o.Add('x', AForm.Left);
  o.Add('y', AForm.Top);
  o.Add('w', AForm.Width);
  o.Add('h', AForm.Height);
  { nogui 下窗体句柄未创建，LCL 的 ClientWidth/ClientHeight 读出来是
    构造默认值 320x240（GetClientRect 走 GetDefaults 兜底），不是 LFM
    设计尺寸 —— 实测 gallery 的 1020x680 序列化成 320x240，浏览器端
    按它补高度把窗口缩到 277px。句柄没建时用 Width/Height（LCL 对
    窗体约定 Width==ClientWidth，见 LCL FAQ；有句柄时 Client* 才准）。 }
  if AForm.HandleAllocated then
  begin
    o.Add('cw', AForm.ClientWidth);
    o.Add('ch', AForm.ClientHeight);
  end
  else
  begin
    o.Add('cw', AForm.Width);
    o.Add('ch', AForm.Height);
  end;
  o.Add('modal', AIsModal);
  o.Add('modalresult', AForm.ModalResult);
  { 登录字段挑战-响应：前端据此把 edUser/edPass/edCode 换成 SHA256(令牌|值)。
    走 TLWForm 的虚方法而不是判断 TLWLoginForm，避免 writer 反向依赖
    lwlogin（lwwriter -> lwlogin -> lwapp -> lwhttp 会成环）。 }
  if (AForm is TLWForm) and TLWForm(AForm).SecureLoginActive then
    o.Add('securelogin', True);
  o.Add('fg', ColorToCSS(AForm.Font.Color));
  o.Add('bg', ColorToCSS(AForm.Color));
  { 浏览器端配色：auto / light / dark（Alpine 渲染层认这个键；
    Ext 渲染层忽略）。前端只把它当"没选过时的默认值" }
  if AForm is TLWForm then
  begin
    o.Add('theme', LWThemeToStr(TLWForm(AForm).LWTheme));
    { 平面模式由服务端窗体属性声明，优先于模板里的 lw-tpl-mode 标记。
      仅 True 时输出：False/旧窗体不发这个键，浏览器端继续走模板标记回退，
      老应用无需任何改动。 }
    if TLWForm(AForm).FlatMode then
      o.Add('flat', True);
  end;
  o.Add('font', FontToJSON(AForm.Font));

  case AForm.BorderStyle of
    bsNone: bs := 'none';
    bsSingle: bs := 'single';
    bsDialog: bs := 'dialog';
    bsToolWindow: bs := 'toolwindow';
    bsSizeToolWin: bs := 'sizetoolwin';
  else
    bs := 'sizeable';
  end;
  o.Add('border', bs);
  o.Add('resizable', AForm.BorderStyle in [bsSizeable, bsSizeToolWin]);

  { 主菜单：LCL 的 TMainMenu 是非可视组件，单独序列化成菜单栏 }
  if AForm.Menu <> nil then
    o.Add('menu', WriteMenuItems(AForm.Menu.Items))
  else
    o.Add('menu', TJSONArray.Create);

  { 左侧折叠菜单（TLWSideMenu）：同样是非可视组件，单独序列化成侧栏。
    没有该组件的窗体不写这个键，前端按 f.sidemenu 存在与否决定要不要让位 }
  if FindSideMenu(AForm) <> nil then
    o.Add('sidemenu', WriteSideMenu(FindSideMenu(AForm)));

  { 状态栏单独处理，避免在绝对定位里错位 }
  sb := nil;
  for i := 0 to AForm.ControlCount - 1 do
  begin
    c := AForm.Controls[i];
    if c is TStatusBar then
    begin
      sb := TStatusBar(c);
      Break;
    end;
  end;
  if sb <> nil then
  begin
    o.Add('status', StatusPanels(sb));
    o.Add('sb', StatusInfo(sb, AForm));
  end
  else
    o.Add('status', TJSONArray.Create);

  arr := TJSONArray.Create;
  { 审计 #1：同 WriteChildren，先拍快照再遍历 }
  SetLength(snap, AForm.ControlCount);
  for i := 0 to High(snap) do
    snap[i] := AForm.Controls[i];
  for i := 0 to High(snap) do
  begin
    c := snap[i];
    if c = nil then Continue;
    if c is TStatusBar then Continue;
    if IsInternalControl(c) then Continue;
    arr.Add(WriteControl(c));
  end;
  o.Add('children', arr);
  { 窗体级事件（OnShow/OnHide/OnActivate/OnDeactivate/OnClick…）：前端按 ev
    列表判断要不要回传，之前窗体 JSON 没写 ev，$lwHas(formid,'OnShow')
    永远为假，窗体事件全部不会触发 }
  o.Add('ev', WriteEvents(AForm, False));
  Result := o;
end;

end.
