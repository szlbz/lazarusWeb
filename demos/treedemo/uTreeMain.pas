{
  lazarusWeb :: TreeView / VirtualTreeView 多列与增删改演示
  ------------------------------------------------------------------
  一个窗体、六个页签，六棵树都来自 exe 同目录的 treeview_demo.db
  （首次运行自动建表并灌示例数据；每张表空着才灌种子）：

    数据感知（框架控件，DataSource + DataLink）
    · TreeView 页签        TLWDBTreeView         ← tv_nodes（单列）
    · VirtualTreeView 页签 TLWDBVirtualTreeView  ← vst_nodes（单列）
    · 多列页签             TLWDBVirtualTreeView  ← vst_nodes（名称/ID/备注）
    · TreeView 多列页签    TLWDBTreeView         ← tv_nodes（名称/ID/备注）

    原生控件（不绑数据集，自己查库建节点）
    · TreeView（原生多列） TTreeView             ← plain_tv（名称/ID/子节点数/备注）
    · VST（原生多列）      TLazVirtualStringTree ← plain_vst（同上 4 列）

  前四页：控件暴露 DataSource / KeyField / ParentField / TextField，
  数据集 Post / Delete / Refresh 之后由 DataLink 自动重建节点，
  并按主键恢复选中（RefreshTree 内部记住旧 key）。
  多列呈现：VST 用 TextFields + Header.Columns；TLWDBTreeView 用
  TextFields + ColumnTitles（lwwriter 下发 vcols / cols，前端表格状渲染）。

  后两页演示"同一套前端多列，原生控件怎么接"：
    · TTreeView 只有一个 Text、没有列属性 → 列标题与每格文本用
      lwtreecols 的 LWTreeSetColumns / LWTreeSetCellText 登记，
      lwwriter 序列化时读登记表下发 vcols / cols；
    · TLazVirtualStringTree 本来就有 Header.Columns，单元格文本来自
      OnGetText，节点记录只存行号 —— 框架按 TBaseVirtualTree 泛化序列化，
      一行代码都不用加。
  这两页的"子节点数"列不是库字段、是建树时现算的，用来说明
  单元格文本可以完全自由，不限于数据库列。

  六个页签的 CRUD 操作完全一致：

    新增子节点 → 浏览器输入框问名称，新行挂到“当前选中行”下面，
                 建好自动选中它，可以接着往下加
    改名…      → 浏览器输入框（预填当前名称）
    改备注…    → 浏览器输入框（预填当前备注）
    删除选中   → 删掉该行，并清掉它留下的孤儿子孙

  为什么改/增用浏览器输入框而不是编辑框：
    nogui 下 TEdit 的文本存在 widget 里，非活动 TTabSheet 上的 TEdit
    （服务端 Handle 没建）跨请求存不住 —— 点“保存”时读到的永远是空串，
    会把库里的名字写空。InputQuery 在 lwdlg 里被接到浏览器，值随对话框
    答复直接回传到事件里，不经过控件的 Text，稳。

  工程定义了 LW_VIRTUALTREEVIEW，lwwriter / lwdispatch 会在编译时
  加入 VirtualTreeView 支持；其它 demo 不受影响。

  构建注意：VirtualTreeView 需要真实 widgetset（位图资源 / 窗口度量 / Canvas），
  treedemo.lpi 不固定 widgetset，按宿主平台默认值构建（Windows=win32 /
  Linux=gtk2 / macOS=cocoa）；treedemo.lpr 里另开了 LWProxyUseRealWidgetSet(True)
  让 HTTP 工作线程也用真实 widgetset。不要加 --ws=nogui（第三方包没有 nogui 的
  include 分支）：
    build.bat / build.sh   或   lazbuild -B treedemo.lpi
}
unit uTreeMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ComCtrls, ExtCtrls,
  DB, sqldb, sqlite3conn, Dialogs, lwform, lwdlg, lwdbtree, lwdbvst,
  laz.virtualtrees, lwtreecols;

type

  { 第 5 / 6 页手工建树用的一行（就是 plain_tv / plain_vst 的一条记录） }
  TPlainRow = class
  public
    Id: Int64;
    ParentId: Int64;
    Name: string;
    Note: string;
  end;

  { 原生 VirtualTreeView 的节点数据：只存行号，文本走 OnGetText。
    不把 string 放进节点记录 —— VST 不会终结化记录里的托管类型。 }
  TPlainVstRec = record
    Row: Integer;
  end;

  { TTreeDemoForm }

  TTreeDemoForm = class(TLWForm)
    FVst: TLWDBVirtualTreeView;
    FVstMulti: TLWDBVirtualTreeView;
    pcMain: TPageControl;
    tsTree: TTabSheet;
    tsVirtual: TTabSheet;
    tsVstMulti: TTabSheet;
    { 第 1 页 }
    lblTreeTip: TLabel;
    btnTreeAdd: TButton;
    btnTreeDelete: TButton;
    btnTreeReload: TButton;
    lblTvCur: TLabel;
    btnTreeRename: TButton;
    btnTreeNote: TButton;
    tvDb: TLWDBTreeView;
    mmoTv: TLabel;
    { 第 2 页 }
    lblVstTip: TLabel;
    btnVstAdd: TButton;
    btnVstDelete: TButton;
    btnVstReload: TButton;
    lblVstCur: TLabel;
    btnVstRename: TButton;
    btnVstNote: TButton;
    mmoVst: TLabel;
    { 第 3 页 }
    lblVstMultiTip: TLabel;
    btnVstMultiAdd: TButton;
    btnVstMultiDelete: TButton;
    btnVstMultiReload: TButton;
    lblMultiCur: TLabel;
    btnMultiRename: TButton;
    btnMultiNote: TButton;
    lblVstMultiDetail: TLabel;
    { 第 4 页 }
    tsTreeMulti: TTabSheet;
    lblTreeMultiTip: TLabel;
    btnTreeMultiAdd: TButton;
    btnTreeMultiDelete: TButton;
    btnTreeMultiReload: TButton;
    lblTreeMultiCur: TLabel;
    btnTreeMultiRename: TButton;
    btnTreeMultiNote: TButton;
    lblTreeMultiDetail: TLabel;
    tvMulti: TLWDBTreeView;
    { 第 5 页：原生 TTreeView 多列 }
    tsTreePlain: TTabSheet;
    lblTreePlainTip: TLabel;
    btnPlainAdd: TButton;
    btnPlainDelete: TButton;
    btnPlainReload: TButton;
    btnPlainRename: TButton;
    btnPlainNote: TButton;
    lblPlainCur: TLabel;
    lblPlainDetail: TLabel;
    tvPlain: TTreeView;
    { 第 6 页：原生 TLazVirtualStringTree 多列 }
    tsVstPlain: TTabSheet;
    lblVstPlainTip: TLabel;
    btnVPAdd: TButton;
    btnVPDelete: TButton;
    btnVPReload: TButton;
    btnVPRename: TButton;
    btnVPNote: TButton;
    lblVPCur: TLabel;
    lblVPDetail: TLabel;
    vstPlain: TLazVirtualStringTree;
    procedure FormCreate(Sender: TObject);
    procedure tvDbClick(Sender: TObject);
    procedure vstDbClick(Sender: TObject);
    procedure vstMultiClick(Sender: TObject);
    procedure btnTreeReloadClick(Sender: TObject);
    procedure btnVstReloadClick(Sender: TObject);
    procedure btnVstMultiReloadClick(Sender: TObject);
    procedure btnTreeAddClick(Sender: TObject);
    procedure btnVstAddClick(Sender: TObject);
    procedure btnVstMultiAddClick(Sender: TObject);
    procedure btnTreeDeleteClick(Sender: TObject);
    procedure btnVstDeleteClick(Sender: TObject);
    procedure btnVstMultiDeleteClick(Sender: TObject);
    procedure btnTreeRenameClick(Sender: TObject);
    procedure btnVstRenameClick(Sender: TObject);
    procedure btnMultiRenameClick(Sender: TObject);
    procedure btnTreeNoteClick(Sender: TObject);
    procedure btnVstNoteClick(Sender: TObject);
    procedure btnMultiNoteClick(Sender: TObject);
    { 第 4 页（TreeView 多列）}
    procedure tvMultiClick(Sender: TObject);
    procedure btnTreeMultiReloadClick(Sender: TObject);
    procedure btnTreeMultiAddClick(Sender: TObject);
    procedure btnTreeMultiDeleteClick(Sender: TObject);
    procedure btnTreeMultiRenameClick(Sender: TObject);
    procedure btnTreeMultiNoteClick(Sender: TObject);
    { 第 5 页（原生 TTreeView 多列）}
    procedure tvPlainClick(Sender: TObject);
    procedure btnPlainReloadClick(Sender: TObject);
    procedure btnPlainAddClick(Sender: TObject);
    procedure btnPlainDeleteClick(Sender: TObject);
    procedure btnPlainRenameClick(Sender: TObject);
    procedure btnPlainNoteClick(Sender: TObject);
    { 第 6 页（原生 VirtualTreeView 多列）}
    procedure vstPlainClick(Sender: TObject);
    procedure vstPlainGetText(Sender: TBaseVirtualTree; Node: PVirtualNode;
      Column: TColumnIndex; TextType: TVSTTextType; var CellText: string);
    procedure btnVPReloadClick(Sender: TObject);
    procedure btnVPAddClick(Sender: TObject);
    procedure btnVPDeleteClick(Sender: TObject);
    procedure btnVPRenameClick(Sender: TObject);
    procedure btnVPNoteClick(Sender: TObject);
  private
    FConn: TSQLite3Connection;
    FTrans: TSQLTransaction;
    FtQry: TSQLQuery;
    FtDs: TDataSource;
    FvQry: TSQLQuery;
    FvDs: TDataSource;
    { 第 5 / 6 页的行缓存（TPlainRow 列表）：控件不绑数据集，
      节点上只放行号/对象指针，文本自己算 }
    FPlainTvRows: TList;
    FPlainVstRows: TList;
    //FVst: TLWDBVirtualTreeView;
    //FVstMulti: TLWDBVirtualTreeView;
    procedure SetupData;
    procedure SetupDatasets;
    procedure ReloadData;
    { 浏览器输入框：取消返回 False，值放在 AValue（已 Trim）。
      注意参数必须是 var 而不是 out —— out 会让 FPC 在入口处终结化
      AValue，调用方传进来的默认值先被清空，对话框就变成空白预填。 }
    function AskText(const ACaption, APrompt, ADefault: string;
      var AValue: string): Boolean;
    procedure AddNode(const ATable: string; AQuery: TSQLQuery;
      const AParentKey, AName: string);
    procedure DeleteNode(const ATable: string; AQuery: TSQLQuery; const AId: string);
    procedure CleanOrphans(const ATable: string);
    { 只更新一列（'name' 或 'note'）：独立查询写库，再让数据集与树刷新 }
    procedure UpdateField(const ATable, AId, AField, AValue: string);
    procedure RefreshTable(const ATable: string);
    function FetchNote(const ATable, AId: string): string;
    procedure ShowTreeInfo;
    procedure ShowVstInfo;
    procedure ShowMultiInfo;
    procedure ShowTreeMultiInfo;
    { ---- 第 5 / 6 页：非数据感知控件，手工查库建节点 ---- }
    procedure LoadPlainRows(const ATable: string; ARows: TList);
    function PlainChildCount(ARows: TList; AId: Int64): Integer;
    procedure FillPlainTree;
    procedure BuildPlainTreeChildren(AParent: TTreeNode; AParentId: Int64);
    procedure FillPlainVst;
    procedure BuildPlainVstChildren(AParent: PVirtualNode; AParentId: Int64);
    function PlainNodeKey(N: TTreeNode): string;
    { 第 6 页当前选中行：没有选中返回 nil；ANode 回传节点（取单元格文本用） }
    function CurrentPlainVstRow(out ANode: PVirtualNode): TPlainRow;
    function SelectPlainNode(const AKey: string): Boolean;
    function SelectPlainVst(const AKey: string): Boolean;
    procedure ShowPlainTreeInfo;
    procedure ShowPlainVstInfo;
    { 手写 SQL 版的增删（没有 DataSource，用不上 AddNode/DeleteNode） }
    procedure PlainAdd(const ATable, AParentKey, AName: string);
    procedure PlainDelete(const ATable, AId: string);
  public
    destructor Destroy; override;
  end;

const
  TV_SQL = 'SELECT id, parent_id, name, note FROM tv_nodes ORDER BY id';
  VST_SQL = 'SELECT id, parent_id, name, note FROM vst_nodes ORDER BY id';

implementation

{$R *.lfm}

{ 清空并释放行缓存 }
procedure FreeRowList(ARows: TList);
begin
  if ARows = nil then Exit;
  while ARows.Count > 0 do
  begin
    TPlainRow(ARows[0]).Free;
    ARows.Delete(0);
  end;
end;

destructor TTreeDemoForm.Destroy;
begin
  FreeRowList(FPlainTvRows);
  FreeRowList(FPlainVstRows);
  FPlainTvRows.Free;
  FPlainVstRows.Free;
  { 登记表按树对象存放，树被销毁时会自动注销；这里显式清一次，
    避免窗体反复创建/销毁时残留 }
  LWTreeClearColumns(tvPlain);
  if FConn <> nil then FConn.Close;
  inherited Destroy;
end;

procedure TTreeDemoForm.FormCreate(Sender: TObject);
begin
  SetupData;
  SetupDatasets;

  //FVst := TLWDBVirtualTreeView.Create(Self);
  //FVst.Parent := tsVirtual;
  //FVst.Left := 8;
  //FVst.Top := 110;
  //FVst.Width := 460;
  //FVst.Height := 480;
  FVst.Header.Columns.Add.Text := '名称';
  FVst.Header.Columns[0].Width := 420;
  FVst.KeyField := 'id';
  FVst.ParentField := 'parent_id';
  FVst.TextField := 'name';
  FVst.AutoExpand := True;
  FVst.DataSource := FvDs;
  FVst.OnClick := @vstDbClick;

  { 第三页：同一份 vst_nodes 数据的多列 VirtualTreeView。
    列的顺序与 TextFields 一一对应：名称 / ID / 备注。 }
  //FVstMulti := TLWDBVirtualTreeView.Create(Self);
  //FVstMulti.Parent := tsVstMulti;
  //FVstMulti.Left := 8;
  //FVstMulti.Top := 110;
  //FVstMulti.Width := 940;
  //FVstMulti.Height := 330;
  FVstMulti.Header.Columns.Add.Text := '名称';
  FVstMulti.Header.Columns[0].Width := 400;
  FVstMulti.Header.Columns.Add.Text := 'ID';
  FVstMulti.Header.Columns[1].Width := 100;
  FVstMulti.Header.Columns.Add.Text := '备注';
  FVstMulti.Header.Columns[2].Width := 400;
  FVstMulti.KeyField := 'id';
  FVstMulti.ParentField := 'parent_id';
  FVstMulti.TextFields := 'name;id;note';
  FVstMulti.AutoExpand := True;
  FVstMulti.DataSource := FvDs;
  FVstMulti.OnClick := @vstMultiClick;

  tvDb.KeyField := 'id';
  tvDb.ParentField := 'parent_id';
  tvDb.TextField := 'name';
  tvDb.DataSource := FtDs;

  { 第四页：同一份 tv_nodes 的 TreeView 多列呈现（名称 / ID / 备注）。
    TextFields 多于一项时，lwwriter.WriteTree 会下发 vcols（列标题）与每个
    节点的 cols，浏览器端按表格状多列渲染 —— 与第 3 页的 VST 多列同一套前端。
    列文本由控件在 RefreshTree 时按主键缓存，序列化不查库。 }
  tvMulti.KeyField := 'id';
  tvMulti.ParentField := 'parent_id';
  tvMulti.TextField := 'name';
  tvMulti.TextFields := 'name;id;note';
  tvMulti.ColumnTitles := '名称;ID;备注';
  tvMulti.DataSource := FtDs;
  tvMulti.OnClick := @tvMultiClick;

  { 第 5 页：原生 TTreeView。它只有一个 Text，没有列属性，
    多列靠 lwtreecols 登记（列标题 + 每格文本），节点手工建、不绑数据集。 }
  FPlainTvRows := TList.Create;
  tvPlain.ReadOnly := True;
  tvPlain.RowSelect := True;
  tvPlain.OnClick := @tvPlainClick;

  { 第 6 页：原生 TLazVirtualStringTree。列来自 Header.Columns，单元格文本
    来自 OnGetText，节点数据只存行号 —— 与 TLWDBVirtualTreeView 完全无关。 }
  FPlainVstRows := TList.Create;
  vstPlain.NodeDataSize := SizeOf(TPlainVstRec);
  vstPlain.DefaultNodeHeight := 22;
  vstPlain.Header.Options := vstPlain.Header.Options + [hoVisible];
  vstPlain.Header.Columns.Clear;
  vstPlain.Header.Columns.Add.Text := '名称';
  vstPlain.Header.Columns[0].Width := 380;
  vstPlain.Header.Columns.Add.Text := 'ID';
  vstPlain.Header.Columns[1].Width := 90;
  vstPlain.Header.Columns.Add.Text := '子节点数';
  vstPlain.Header.Columns[2].Width := 110;
  vstPlain.Header.Columns.Add.Text := '备注';
  vstPlain.Header.Columns[3].Width := 380;
  vstPlain.OnGetText := @vstPlainGetText;
  vstPlain.OnClick := @vstPlainClick;

  ReloadData;
  lblTreeTip.Caption := 'TLWDBTreeView ← tv_nodes（电子产品数据）';
  lblVstTip.Caption := 'TLWDBVirtualTreeView ← vst_nodes（部门人员数据）';
  lblVstMultiTip.Caption :=
    'TLWDBVirtualTreeView ← vst_nodes（名称 / ID / 备注）：选中一行后可改、可增、可删';
  lblTreeMultiTip.Caption :=
    'TLWDBTreeView ← tv_nodes（名称 / ID / 备注）：与第 1 页同一份数据，多列呈现';
end;

procedure TTreeDemoForm.SetupData;

  { 每张表各自判断：已有数据就不动，空表才灌种子。
    不能只看 tv_nodes —— 老库升级上来时后两张表还是空的。 }
  procedure Seed(const ATable: string; const ARows: array of string);
  var
    i, cnt: Integer;
    q: TSQLQuery;
  begin
    q := TSQLQuery.Create(nil);
    try
      q.Database := FConn;
      q.Transaction := FTrans;
      q.SQL.Text := 'SELECT COUNT(*) AS n FROM ' + ATable;
      q.Open;
      cnt := q.FieldByName('n').AsInteger;
      q.Close;
    finally
      q.Free;
    end;
    if cnt > 0 then Exit;
    for i := 0 to High(ARows) do
      FConn.ExecuteDirect('INSERT INTO ' + ATable +
        '(id,parent_id,name,note) VALUES(' + ARows[i] + ')');
    FTrans.CommitRetaining;
  end;

begin
  FTrans := TSQLTransaction.Create(Self);
  FConn := TSQLite3Connection.Create(Self);
  FConn.DatabaseName := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) +
    'treeview_demo.db';
  FConn.Transaction := FTrans;
  FTrans.Database := FConn;
  FConn.Params.Add('journal_mode=WAL');
  FConn.Open;
  FConn.ExecuteDirect('PRAGMA busy_timeout=10000');

  { 四张独立表：前两页给数据感知控件（tv_nodes / vst_nodes），
    后两页给原生控件（plain_tv / plain_vst），互不干扰。
    字符串列一律 VARCHAR(n)，sqlite3conn 会把 TEXT 映射成 ftMemo。 }
  FConn.ExecuteDirect('CREATE TABLE IF NOT EXISTS tv_nodes(' +
    'id INTEGER PRIMARY KEY, parent_id INTEGER, name VARCHAR(80), note VARCHAR(120))');
  FConn.ExecuteDirect('CREATE TABLE IF NOT EXISTS vst_nodes(' +
    'id INTEGER PRIMARY KEY, parent_id INTEGER, name VARCHAR(80), note VARCHAR(120))');
  FConn.ExecuteDirect('CREATE TABLE IF NOT EXISTS plain_tv(' +
    'id INTEGER PRIMARY KEY, parent_id INTEGER, name VARCHAR(80), note VARCHAR(120))');
  FConn.ExecuteDirect('CREATE TABLE IF NOT EXISTS plain_vst(' +
    'id INTEGER PRIMARY KEY, parent_id INTEGER, name VARCHAR(80), note VARCHAR(120))');
  FTrans.CommitRetaining;

  Seed('tv_nodes', [
    '1,NULL,' + QuotedStr('电子配件') + ',' + QuotedStr('根节点'),
    '2,1,' + QuotedStr('USB-C 数据线 ¥29') + ',' + QuotedStr('Type-C 接口 / 1m'),
    '3,1,' + QuotedStr('无线鼠标 ¥89') + ',' + QuotedStr('2.4G 无线'),
    '4,1,' + QuotedStr('机械键盘 ¥399') + ',' + QuotedStr('87 键 / 青轴'),
    '5,NULL,' + QuotedStr('办公用品') + ',' + QuotedStr('根节点'),
    '6,5,' + QuotedStr('A4 复印纸 ¥25') + ',' + QuotedStr('500 张 / 包'),
    '7,5,' + QuotedStr('中性笔 ¥5') + ',' + QuotedStr('0.5mm 黑色')]);

  Seed('vst_nodes', [
    '101,NULL,' + QuotedStr('技术部') + ',' + QuotedStr('根节点'),
    '102,101,' + QuotedStr('开发工程师') + ',' + QuotedStr('后端 / Pascal'),
    '103,101,' + QuotedStr('测试工程师') + ',' + QuotedStr('自动化测试'),
    '104,NULL,' + QuotedStr('市场部') + ',' + QuotedStr('根节点'),
    '105,104,' + QuotedStr('销售经理') + ',' + QuotedStr('华东区'),
    '106,104,' + QuotedStr('市场专员') + ',' + QuotedStr('品牌推广')]);

  { 第 5 页：组织架构（原生 TTreeView） }
  Seed('plain_tv', [
    '1,NULL,' + QuotedStr('研发中心') + ',' + QuotedStr('根节点'),
    '2,1,' + QuotedStr('前端组') + ',' + QuotedStr('Web / 小程序'),
    '3,1,' + QuotedStr('后端组') + ',' + QuotedStr('服务端 / 数据库'),
    '4,1,' + QuotedStr('测试组') + ',' + QuotedStr('自动化 + 手工'),
    '5,NULL,' + QuotedStr('运营中心') + ',' + QuotedStr('根节点'),
    '6,5,' + QuotedStr('内容运营') + ',' + QuotedStr('公众号 / 视频'),
    '7,5,' + QuotedStr('用户支持') + ',' + QuotedStr('工单 / 答疑')]);

  { 第 6 页：产品线（原生 VirtualTreeView） }
  Seed('plain_vst', [
    '11,NULL,' + QuotedStr('智能硬件') + ',' + QuotedStr('根节点'),
    '12,11,' + QuotedStr('网关') + ',' + QuotedStr('边缘设备'),
    '13,11,' + QuotedStr('传感器') + ',' + QuotedStr('温湿度 / 门磁'),
    '14,NULL,' + QuotedStr('软件服务') + ',' + QuotedStr('根节点'),
    '15,14,' + QuotedStr('SaaS 平台') + ',' + QuotedStr('多租户'),
    '16,14,' + QuotedStr('移动 App') + ',' + QuotedStr('iOS / Android')]);
  FTrans.CommitRetaining;
end;

procedure TTreeDemoForm.SetupDatasets;
begin
  FtQry := TSQLQuery.Create(Self);
  FtQry.Database := FConn;
  FtQry.Transaction := FTrans;
  FtQry.SQL.Text := TV_SQL;
  FtQry.Options := FtQry.Options + [sqoAutoApplyUpdates];
  FtDs := TDataSource.Create(Self);
  FtDs.DataSet := FtQry;

  FvQry := TSQLQuery.Create(Self);
  FvQry.Database := FConn;
  FvQry.Transaction := FTrans;
  FvQry.SQL.Text := VST_SQL;
  FvQry.Options := FvQry.Options + [sqoAutoApplyUpdates];
  FvDs := TDataSource.Create(Self);
  FvDs.DataSet := FvQry;
end;

procedure TTreeDemoForm.ReloadData;
begin
  FtQry.Close;
  FtQry.Open;
  FvQry.Close;
  FvQry.Open;
  { DataLink 会在数据集状态变化时收到通知；这里再显式刷一次，
    保证首次打开时两棵树一定拿到数据 }
  tvDb.RefreshTree;
  if tvMulti <> nil then
    tvMulti.RefreshTree;
  if FVst <> nil then
    FVst.RefreshTree;
  if FVstMulti <> nil then
    FVstMulti.RefreshTree;
  { 第 5 / 6 页不绑数据集：每次重载自己查库、自己建节点 }
  FillPlainTree;
  FillPlainVst;
  ShowTreeInfo;
  ShowVstInfo;
  ShowMultiInfo;
  ShowTreeMultiInfo;
  ShowPlainTreeInfo;
  ShowPlainVstInfo;
  if lblTvCur.Caption = '当前行：（未选中）' then
    lblTvCur.Caption := '当前行：（未选中）· 点左边的树选一行';
end;

{ 浏览器输入框：lwdlg 把 LCL 的 InputQuery 接到前端，
  值随对话框答复直接回到这里，不经过任何控件的 Text。 }
function TTreeDemoForm.AskText(const ACaption, APrompt, ADefault: string;
  var AValue: string): Boolean;
begin
  AValue := ADefault;
  Result := InputQuery(ACaption, APrompt, AValue);
  if Result then
    AValue := Trim(AValue);
end;

procedure TTreeDemoForm.AddNode(const ATable: string; AQuery: TSQLQuery;
  const AParentKey, AName: string);
var
  nid, pid: Integer;
  nodeName: string;
begin
  { 用数据集 Append/Post 新增，DataLink 收到 deUpdateRecord 后自动重建树。
    不直接 ExecuteDirect，否则绑定数据集感知不到变化。
    AParentKey = 当前选中行的主键：有值就挂到该行下面，空值则作为根节点。 }
  pid := StrToIntDef(AParentKey, 0);

  with TSQLQuery.Create(nil) do
    try
      Database := FConn;
      Transaction := FTrans;
      SQL.Text := 'SELECT COALESCE(MAX(id),0)+1 AS nid FROM ' + ATable;
      Open;
      nid := FieldByName('nid').AsInteger;
      Close;
    finally
      Free;
    end;

  nodeName := Trim(AName);
  if nodeName = '' then
  begin
    if AQuery = FtQry then
      nodeName := '电子产品 ' + IntToStr(nid)
    else
      nodeName := '部门成员 ' + IntToStr(nid);
  end;

  AQuery.Append;
  AQuery.FieldByName('id').AsInteger := nid;
  if pid > 0 then
    AQuery.FieldByName('parent_id').AsInteger := pid
  else
    AQuery.FieldByName('parent_id').Clear;
  AQuery.FieldByName('name').AsString := nodeName;
  AQuery.FieldByName('note').AsString := '由新增按钮写入';
  AQuery.Post;
  FTrans.CommitRetaining;
  { sqoAutoApplyUpdates + CommitRetaining 下 DataLink 的 deUpdateRecord
    不一定到达；这里显式重建一次，外部代码直接 Post 时仍由 DataLink 自动刷 }
  AQuery.Refresh;
  RefreshTable(ATable);
  { 新节点直接选中：用户可以立刻在它下面继续加，或者改/删，
    否则重建后选中态丢失，“新增”按钮看起来像没反应 }
  if AQuery = FtQry then
  begin
    tvDb.SelectKey(IntToStr(nid));
    if tvMulti <> nil then
      tvMulti.SelectKey(IntToStr(nid));
    ShowTreeInfo;
    ShowTreeMultiInfo;
    mmoTv.Caption := mmoTv.Caption + ' ｜ 已新增 id=' + IntToStr(nid) +
      '（挂在 id=' + IntToStr(pid) + ' 下）';
  end
  else
  begin
    if FVst <> nil then
      FVst.SelectKey(IntToStr(nid));
    if FVstMulti <> nil then
      FVstMulti.SelectKey(IntToStr(nid));
    ShowVstInfo;
    ShowMultiInfo;
    mmoVst.Caption := '已新增 id=' + IntToStr(nid) + '（挂在 id=' + IntToStr(pid) + ' 下）';
    lblVstMultiDetail.Caption := mmoVst.Caption;
  end;
end;

{ 清掉 parent 已不存在的孤儿行（父节点被删后，它的整棵子树都成了孤儿）。
  一条 DELETE 只清一层（子查询按语句开始时的快照求值），所以循环到没有孤儿为止。 }
procedure TTreeDemoForm.CleanOrphans(const ATable: string);
var
  q: TSQLQuery;
  n, i: Integer;
begin
  q := TSQLQuery.Create(nil);
  try
    q.Database := FConn;
    q.Transaction := FTrans;
    q.SQL.Text := 'SELECT COUNT(*) AS n FROM ' + ATable +
      ' WHERE parent_id IS NOT NULL AND parent_id NOT IN (SELECT id FROM ' + ATable + ')';
    for i := 1 to 32 do
    begin
      q.Open;
      n := q.FieldByName('n').AsInteger;
      q.Close;
      if n = 0 then Break;
      FConn.ExecuteDirect('DELETE FROM ' + ATable +
        ' WHERE parent_id IS NOT NULL AND parent_id NOT IN (SELECT id FROM ' + ATable + ')');
      FTrans.CommitRetaining;
    end;
  finally
    q.Free;
  end;
end;

procedure TTreeDemoForm.DeleteNode(const ATable: string; AQuery: TSQLQuery;
  const AId: string);
begin
  if AId = '' then Exit;
  { 选中行用 DataSet.Delete（演示 DataLink 跟随数据集变化），
    随后把它留下的孤儿子孙一并清掉，不留看不见的残行 }
  if AQuery.Locate('id', StrToInt64Def(AId, 0), []) then
  begin
    AQuery.Delete;
    FTrans.CommitRetaining;
    CleanOrphans(ATable);
    AQuery.Refresh;
    RefreshTable(ATable);
  end;
end;

procedure TTreeDemoForm.UpdateField(const ATable, AId, AField, AValue: string);
var
  q: TSQLQuery;
begin
  if AId = '' then Exit;
  q := TSQLQuery.Create(nil);
  try
    q.Database := FConn;
    q.Transaction := FTrans;
    q.SQL.Text := 'UPDATE ' + ATable + ' SET ' + AField + '=:v WHERE id=:id';
    q.ParamByName('v').AsString := AValue;
    q.ParamByName('id').AsString := AId;
    q.ExecSQL;
    FTrans.CommitRetaining;
  finally
    q.Free;
  end;
  RefreshTable(ATable);
end;

{ 刷库 + 刷树：RefreshTree 内部按主键恢复选中，所以改完仍是同一行 }
procedure TTreeDemoForm.RefreshTable(const ATable: string);
begin
  if ATable = 'tv_nodes' then
  begin
    FtQry.Refresh;
    tvDb.RefreshTree;
    if tvMulti <> nil then
      tvMulti.RefreshTree;
    ShowTreeInfo;
    ShowTreeMultiInfo;
  end
  else if ATable = 'plain_tv' then
  begin
    FillPlainTree;
    ShowPlainTreeInfo;
  end
  else if ATable = 'plain_vst' then
  begin
    FillPlainVst;
    ShowPlainVstInfo;
  end
  else
  begin
    FvQry.Refresh;
    if FVst <> nil then
      FVst.RefreshTree;
    if FVstMulti <> nil then
      FVstMulti.RefreshTree;
    ShowVstInfo;
    ShowMultiInfo;
  end;
end;

{ 独立查询读备注：不要 Locate 绑定数据集，否则 DataLink 会在事件处理中
  重入刷新、把选中节点清掉 }
function TTreeDemoForm.FetchNote(const ATable, AId: string): string;
var
  q: TSQLQuery;
begin
  Result := '';
  if AId = '' then Exit;
  q := TSQLQuery.Create(nil);
  try
    q.Database := FConn;
    q.Transaction := FTrans;
    q.SQL.Text := 'SELECT note FROM ' + ATable + ' WHERE id=:id';
    q.ParamByName('id').AsString := AId;
    q.Open;
    if not q.IsEmpty then
      Result := q.FieldByName('note').AsString
    else
      Result := '（未找到）';
    q.Close;
  finally
    q.Free;
  end;
end;

procedure TTreeDemoForm.ShowTreeInfo;
var
  key, note, nodeName: string;
begin
  key := tvDb.NodeKey(tvDb.Selected);
  if key = '' then
  begin
    lblTvCur.Caption := '当前行：（未选中）· 点左边的树选一行';
    Exit;
  end;
  nodeName := tvDb.Selected.Text;
  note := FetchNote('tv_nodes', key);
  { 详情用 TLabel.Caption 显示：nogui 下数据集刷新可能重建 TMemo 的
    Lines 对象，写完马上变空；Caption 存在 LCL 对象自身，稳定可靠。 }
  lblTvCur.Caption := '当前行：id=' + key + ' ｜ 名称：' + nodeName +
    ' ｜ 备注：' + note;
  mmoTv.Caption := '控件：TLWDBTreeView（DataSource → tv_nodes）' + sLineBreak +
    'id：' + key + sLineBreak +
    '名称：' + nodeName + sLineBreak +
    '备注：' + note + sLineBreak + sLineBreak +
    '选中一行后：改名…/改备注… 会弹出浏览器输入框；' + sLineBreak +
    '新增子节点会挂到这一行下面并自动选中新行；' + sLineBreak +
    '删除选中会连同它的下级节点一起删掉。';
end;

procedure TTreeDemoForm.ShowVstInfo;
var
  key, note: string;
begin
  if FVst = nil then Exit;
  key := FVst.SelectedKey;
  if key = '' then
  begin
    lblVstCur.Caption := '当前行：（未选中）· 点左边的树选一行';
    Exit;
  end;
  note := FetchNote('vst_nodes', key);
  lblVstCur.Caption := '当前行：id=' + key + ' ｜ 名称：' + FVst.SelectedText +
    ' ｜ 备注：' + note;
  mmoVst.Caption := '控件：TLWDBVirtualTreeView（DataSource → vst_nodes）' + sLineBreak +
    'id：' + key + sLineBreak +
    '名称：' + FVst.SelectedText + sLineBreak +
    '备注：' + note + sLineBreak + sLineBreak +
    '选中一行后：改名…/改备注… 会弹出浏览器输入框；' + sLineBreak +
    '新增子节点会挂到这一行下面并自动选中新行；' + sLineBreak +
    '删除选中会连同它的下级节点一起删掉。';
end;

{ 多列页：第 0 列是名称、第 1 列是 ID、第 2 列是备注，直接取单元格，
  不再额外查库（库已被 Refresh 过，单元格就是最新值） }
procedure TTreeDemoForm.ShowMultiInfo;
var
  key, note: string;
begin
  if FVstMulti = nil then Exit;
  key := FVstMulti.SelectedKey;
  if key = '' then
  begin
    lblMultiCur.Caption := '当前行：（未选中）· 点上面的多列树选一行';
    Exit;
  end;
  note := FVstMulti.SelectedCell(2);
  lblMultiCur.Caption := '当前行：id=' + key + ' ｜ 名称：' + FVstMulti.SelectedCell(0) +
    ' ｜ 备注：' + note;
  lblVstMultiDetail.Caption := '控件：TLWDBVirtualTreeView（TextFields=name;id;note）' +
    sLineBreak +
    'id：' + key + sLineBreak +
    '名称：' + FVstMulti.SelectedCell(0) + sLineBreak +
    '备注：' + note + sLineBreak + sLineBreak +
    '选中一行后：改名…/改备注… 会弹出浏览器输入框；' + sLineBreak +
    '新增子节点会挂到这一行下面并自动选中新行；' + sLineBreak +
    '删除选中会连同它的下级节点一起删掉。';
end;

{ 第 4 页：多列 TreeView。列文本来自控件的多列缓存（RefreshTree 时按主键填），
  序列化与界面读的都是同一份，不额外查库。第 0 列 = 节点 Text，第 2 列 = 备注。 }
procedure TTreeDemoForm.ShowTreeMultiInfo;
var
  key: string;
  n: TTreeNode;
begin
  if tvMulti = nil then Exit;
  n := tvMulti.Selected;
  key := tvMulti.NodeKey(n);
  if key = '' then
  begin
    lblTreeMultiCur.Caption := '当前行：（未选中）· 点上面的多列树选一行';
    Exit;
  end;
  lblTreeMultiCur.Caption := '当前行：id=' + key +
    ' ｜ 名称：' + tvMulti.CellText(n, 0) +
    ' ｜ 备注：' + tvMulti.CellText(n, 2);
  lblTreeMultiDetail.Caption := '控件：TLWDBTreeView（TextFields=name;id;note）' +
    sLineBreak +
    'id：' + key + sLineBreak +
    '名称：' + tvMulti.CellText(n, 0) + sLineBreak +
    '备注：' + tvMulti.CellText(n, 2) + sLineBreak + sLineBreak +
    '选中一行后：改名…/改备注… 会弹出浏览器输入框；' + sLineBreak +
    '新增子节点会挂到这一行下面并自动选中新行；' + sLineBreak +
    '删除选中会连同它的下级节点一起删掉。';
end;

procedure TTreeDemoForm.tvDbClick(Sender: TObject);
begin
  ShowTreeInfo;
end;

procedure TTreeDemoForm.vstDbClick(Sender: TObject);
begin
  ShowVstInfo;
end;

procedure TTreeDemoForm.vstMultiClick(Sender: TObject);
begin
  ShowMultiInfo;
end;

procedure TTreeDemoForm.btnTreeReloadClick(Sender: TObject);
begin
  ReloadData;
end;

procedure TTreeDemoForm.btnVstReloadClick(Sender: TObject);
begin
  ReloadData;
end;

procedure TTreeDemoForm.btnVstMultiReloadClick(Sender: TObject);
begin
  ReloadData;
end;

procedure TTreeDemoForm.btnTreeAddClick(Sender: TObject);
var
  key, vName: string;
begin
  key := tvDb.NodeKey(tvDb.Selected);
  vName := '新节点';
  if not AskText('新增子节点', '新节点名称（会挂到当前行下面）：', vName, vName) then
  begin
    mmoTv.Caption := '已取消新增。';
    Exit;
  end;
  AddNode('tv_nodes', FtQry, key, vName);
end;

procedure TTreeDemoForm.btnVstAddClick(Sender: TObject);
var
  key, vName: string;
begin
  if FVst = nil then Exit;
  key := FVst.SelectedKey;
  vName := '新节点';
  if not AskText('新增子节点', '新节点名称（会挂到当前行下面）：', vName, vName) then
  begin
    mmoVst.Caption := '已取消新增。';
    Exit;
  end;
  AddNode('vst_nodes', FvQry, key, vName);
end;

procedure TTreeDemoForm.btnVstMultiAddClick(Sender: TObject);
var
  key, vName: string;
begin
  if FVstMulti = nil then Exit;
  key := FVstMulti.SelectedKey;
  vName := '新节点';
  if not AskText('新增子节点', '新节点名称（会挂到当前行下面）：', vName, vName) then
  begin
    lblVstMultiDetail.Caption := '已取消新增。';
    Exit;
  end;
  AddNode('vst_nodes', FvQry, key, vName);
end;

procedure TTreeDemoForm.btnTreeDeleteClick(Sender: TObject);
var
  key: string;
begin
  key := tvDb.NodeKey(tvDb.Selected);
  if key = '' then
  begin
    mmoTv.Caption := '请先点选一行，再点“删除选中”。';
    Exit;
  end;
  DeleteNode('tv_nodes', FtQry, key);
  mmoTv.Caption := '已删除 id=' + key + '（连同它的下级节点）';
end;

procedure TTreeDemoForm.btnVstDeleteClick(Sender: TObject);
var
  key: string;
begin
  if FVst = nil then Exit;
  key := FVst.SelectedKey;
  if key = '' then
  begin
    mmoVst.Caption := '请先点选一行，再点“删除选中”。';
    Exit;
  end;
  DeleteNode('vst_nodes', FvQry, key);
  mmoVst.Caption := '已删除 id=' + key + '（连同它的下级节点）';
end;

procedure TTreeDemoForm.btnVstMultiDeleteClick(Sender: TObject);
var
  key: string;
begin
  if FVstMulti = nil then Exit;
  key := FVstMulti.SelectedKey;
  if key = '' then
  begin
    lblVstMultiDetail.Caption := '请先点选一行，再点“删除选中”。';
    Exit;
  end;
  DeleteNode('vst_nodes', FvQry, key);
  lblVstMultiDetail.Caption := '已删除 id=' + key + '（连同它的下级节点）';
end;

procedure TTreeDemoForm.btnTreeRenameClick(Sender: TObject);
var
  key, v: string;
begin
  key := tvDb.NodeKey(tvDb.Selected);
  if key = '' then
  begin
    mmoTv.Caption := '请先点选一行，再点“改名…”。';
    Exit;
  end;
  v := tvDb.Selected.Text;
  if not AskText('改名', 'id=' + key + ' 的新名称：', v, v) then
  begin
    mmoTv.Caption := '已取消改名。';
    Exit;
  end;
  if v = '' then
  begin
    mmoTv.Caption := '名称不能为空，未修改。';
    Exit;
  end;
  UpdateField('tv_nodes', key, 'name', v);
  tvDb.SelectKey(key);
  ShowTreeInfo;
  mmoTv.Caption := mmoTv.Caption + sLineBreak + sLineBreak + '已改名：id=' + key + ' → ' + v;
end;

procedure TTreeDemoForm.btnVstRenameClick(Sender: TObject);
var
  key, v: string;
begin
  if FVst = nil then Exit;
  key := FVst.SelectedKey;
  if key = '' then
  begin
    mmoVst.Caption := '请先点选一行，再点“改名…”。';
    Exit;
  end;
  v := FVst.SelectedText;
  if not AskText('改名', 'id=' + key + ' 的新名称：', v, v) then
  begin
    mmoVst.Caption := '已取消改名。';
    Exit;
  end;
  if v = '' then
  begin
    mmoVst.Caption := '名称不能为空，未修改。';
    Exit;
  end;
  UpdateField('vst_nodes', key, 'name', v);
  if FVst <> nil then
    FVst.SelectKey(key);
  if FVstMulti <> nil then
    FVstMulti.SelectKey(key);
  ShowVstInfo;
  mmoVst.Caption := mmoVst.Caption + sLineBreak + sLineBreak + '已改名：id=' + key + ' → ' + v;
end;

procedure TTreeDemoForm.btnMultiRenameClick(Sender: TObject);
var
  key, v: string;
begin
  if FVstMulti = nil then Exit;
  key := FVstMulti.SelectedKey;
  if key = '' then
  begin
    lblVstMultiDetail.Caption := '请先点选一行，再点“改名…”。';
    Exit;
  end;
  v := FVstMulti.SelectedCell(0);
  if not AskText('改名', 'id=' + key + ' 的新名称：', v, v) then
  begin
    lblVstMultiDetail.Caption := '已取消改名。';
    Exit;
  end;
  if v = '' then
  begin
    lblVstMultiDetail.Caption := '名称不能为空，未修改。';
    Exit;
  end;
  UpdateField('vst_nodes', key, 'name', v);
  if FVst <> nil then
    FVst.SelectKey(key);
  if FVstMulti <> nil then
    FVstMulti.SelectKey(key);
  ShowMultiInfo;
  lblVstMultiDetail.Caption := lblVstMultiDetail.Caption + sLineBreak + sLineBreak +
    '已改名：id=' + key + ' → ' + v;
end;

procedure TTreeDemoForm.btnTreeNoteClick(Sender: TObject);
var
  key, v: string;
begin
  key := tvDb.NodeKey(tvDb.Selected);
  if key = '' then
  begin
    mmoTv.Caption := '请先点选一行，再点“改备注…”。';
    Exit;
  end;
  v := FetchNote('tv_nodes', key);
  if not AskText('改备注', 'id=' + key + ' 的新备注（可留空）：', v, v) then
  begin
    mmoTv.Caption := '已取消改备注。';
    Exit;
  end;
  UpdateField('tv_nodes', key, 'note', v);
  tvDb.SelectKey(key);
  ShowTreeInfo;
  mmoTv.Caption := mmoTv.Caption + sLineBreak + sLineBreak + '已改备注：id=' + key;
end;

procedure TTreeDemoForm.btnVstNoteClick(Sender: TObject);
var
  key, v: string;
begin
  if FVst = nil then Exit;
  key := FVst.SelectedKey;
  if key = '' then
  begin
    mmoVst.Caption := '请先点选一行，再点“改备注…”。';
    Exit;
  end;
  v := FetchNote('vst_nodes', key);
  if not AskText('改备注', 'id=' + key + ' 的新备注（可留空）：', v, v) then
  begin
    mmoVst.Caption := '已取消改备注。';
    Exit;
  end;
  UpdateField('vst_nodes', key, 'note', v);
  if FVst <> nil then
    FVst.SelectKey(key);
  if FVstMulti <> nil then
    FVstMulti.SelectKey(key);
  ShowVstInfo;
  mmoVst.Caption := mmoVst.Caption + sLineBreak + sLineBreak + '已改备注：id=' + key;
end;

procedure TTreeDemoForm.btnMultiNoteClick(Sender: TObject);
var
  key, v: string;
begin
  if FVstMulti = nil then Exit;
  key := FVstMulti.SelectedKey;
  if key = '' then
  begin
    lblVstMultiDetail.Caption := '请先点选一行，再点“改备注…”。';
    Exit;
  end;
  v := FVstMulti.SelectedCell(2);
  if not AskText('改备注', 'id=' + key + ' 的新备注（可留空）：', v, v) then
  begin
    lblVstMultiDetail.Caption := '已取消改备注。';
    Exit;
  end;
  UpdateField('vst_nodes', key, 'note', v);
  if FVst <> nil then
    FVst.SelectKey(key);
  if FVstMulti <> nil then
    FVstMulti.SelectKey(key);
  ShowMultiInfo;
  lblVstMultiDetail.Caption := lblVstMultiDetail.Caption + sLineBreak + sLineBreak +
    '已改备注：id=' + key;
end;

{ ---------------- 第 4 页：TreeView（多列） ----------------
  与第 1 页同一份 tv_nodes、同一个数据集，只是控件换成
  TextFields=name;id;note 的多列 TreeView。 }

procedure TTreeDemoForm.tvMultiClick(Sender: TObject);
begin
  ShowTreeMultiInfo;
end;

procedure TTreeDemoForm.btnTreeMultiReloadClick(Sender: TObject);
begin
  ReloadData;
end;

procedure TTreeDemoForm.btnTreeMultiAddClick(Sender: TObject);
var
  key, vName: string;
begin
  key := tvMulti.NodeKey(tvMulti.Selected);
  vName := '新节点';
  if not AskText('新增子节点', '新节点名称（会挂到当前行下面）：', vName, vName) then
  begin
    lblTreeMultiDetail.Caption := '已取消新增。';
    Exit;
  end;
  AddNode('tv_nodes', FtQry, key, vName);
end;

procedure TTreeDemoForm.btnTreeMultiDeleteClick(Sender: TObject);
var
  key: string;
begin
  key := tvMulti.NodeKey(tvMulti.Selected);
  if key = '' then
  begin
    lblTreeMultiDetail.Caption := '请先点选一行，再点“删除选中”。';
    Exit;
  end;
  DeleteNode('tv_nodes', FtQry, key);
  lblTreeMultiDetail.Caption := '已删除 id=' + key + '（连同它的下级节点）';
end;

procedure TTreeDemoForm.btnTreeMultiRenameClick(Sender: TObject);
var
  key, v: string;
begin
  key := tvMulti.NodeKey(tvMulti.Selected);
  if key = '' then
  begin
    lblTreeMultiDetail.Caption := '请先点选一行，再点“改名…”。';
    Exit;
  end;
  v := tvMulti.CellText(tvMulti.Selected, 0);
  if not AskText('改名', 'id=' + key + ' 的新名称：', v, v) then
  begin
    lblTreeMultiDetail.Caption := '已取消改名。';
    Exit;
  end;
  if v = '' then
  begin
    lblTreeMultiDetail.Caption := '名称不能为空，未修改。';
    Exit;
  end;
  UpdateField('tv_nodes', key, 'name', v);
  if tvMulti <> nil then
    tvMulti.SelectKey(key);
  ShowTreeMultiInfo;
  lblTreeMultiDetail.Caption := lblTreeMultiDetail.Caption + sLineBreak + sLineBreak +
    '已改名：id=' + key + ' → ' + v;
end;

procedure TTreeDemoForm.btnTreeMultiNoteClick(Sender: TObject);
var
  key, v: string;
begin
  key := tvMulti.NodeKey(tvMulti.Selected);
  if key = '' then
  begin
    lblTreeMultiDetail.Caption := '请先点选一行，再点“改备注…”。';
    Exit;
  end;
  v := tvMulti.CellText(tvMulti.Selected, 2);
  if not AskText('改备注', 'id=' + key + ' 的新备注（可留空）：', v, v) then
  begin
    lblTreeMultiDetail.Caption := '已取消改备注。';
    Exit;
  end;
  UpdateField('tv_nodes', key, 'note', v);
  if tvMulti <> nil then
    tvMulti.SelectKey(key);
  ShowTreeMultiInfo;
  lblTreeMultiDetail.Caption := lblTreeMultiDetail.Caption + sLineBreak + sLineBreak +
    '已改备注：id=' + key;
end;

{ ==================== 第 5 / 6 页：原生控件（不绑数据集） ====================
  这两页完全不经过 DataSource / DataLink：自己 SELECT 全表到 TPlainRow 列表，
  再按 parent_id 递归建节点。多列的表达方式也各按控件本来的路子走：
    · 第 5 页 TTreeView 只有一个 Text，没有列属性 —— 列标题与每格文本
      用 lwtreecols（LWTreeSetColumns / LWTreeSetCellText）登记，
      lwwriter 序列化时下发 vcols / cols；
    · 第 6 页 TLazVirtualStringTree 的列来自 Header.Columns，单元格文本
      来自 OnGetText，节点数据只存行号，框架原样序列化（无需任何登记）。 }

procedure TTreeDemoForm.LoadPlainRows(const ATable: string; ARows: TList);
var
  q: TSQLQuery;
  row: TPlainRow;
begin
  if ARows = nil then Exit;
  FreeRowList(ARows);
  q := TSQLQuery.Create(nil);
  try
    q.Database := FConn;
    q.Transaction := FTrans;
    q.SQL.Text := 'SELECT id, parent_id, name, note FROM ' + ATable + ' ORDER BY id';
    q.Open;
    while not q.EOF do
    begin
      row := TPlainRow.Create;
      row.Id := q.FieldByName('id').AsLargeInt;
      if q.FieldByName('parent_id').IsNull then
        row.ParentId := 0
      else
        row.ParentId := q.FieldByName('parent_id').AsLargeInt;
      row.Name := q.FieldByName('name').AsString;
      row.Note := q.FieldByName('note').AsString;
      ARows.Add(row);
      q.Next;
    end;
    q.Close;
  finally
    q.Free;
  end;
end;

function TTreeDemoForm.PlainChildCount(ARows: TList; AId: Int64): Integer;
var
  i: Integer;
begin
  Result := 0;
  if ARows = nil then Exit;
  for i := 0 to ARows.Count - 1 do
    if TPlainRow(ARows[i]).ParentId = AId then
      Inc(Result);
end;

procedure TTreeDemoForm.BuildPlainTreeChildren(AParent: TTreeNode;
  AParentId: Int64);
var
  i: Integer;
  row: TPlainRow;
  n: TTreeNode;
begin
  for i := 0 to FPlainTvRows.Count - 1 do
  begin
    row := TPlainRow(FPlainTvRows[i]);
    if row.ParentId <> AParentId then Continue;
    n := tvPlain.Items.AddChild(AParent, row.Name);
    { 节点对象自己只放行数据，方便点击时反查 id }
    n.Data := row;
    { 第 0 列也登记一份：前端渲染第 0 列用的是 text，但让它与其它列一致，
      服务端 JSON 里 cols[0] 不会是空串（便于其它客户端统一按 cols 取值）。
      1..3 列交给登记表；“子节点数”不是库字段，是这里现算的 ——
      说明单元格文本完全自由。 }
    LWTreeSetCellText(tvPlain, n, 0, row.Name);
    LWTreeSetCellText(tvPlain, n, 1, IntToStr(row.Id));
    LWTreeSetCellText(tvPlain, n, 2, IntToStr(PlainChildCount(FPlainTvRows, row.Id)));
    LWTreeSetCellText(tvPlain, n, 3, row.Note);
    n.Expanded := True;
    BuildPlainTreeChildren(n, row.Id);
  end;
end;

procedure TTreeDemoForm.FillPlainTree;
begin
  if tvPlain = nil then Exit;
  LoadPlainRows('plain_tv', FPlainTvRows);
  tvPlain.Items.BeginUpdate;
  try
    tvPlain.Items.Clear;
    { 重建节点后旧的“节点指针 → 文本”全部失效，所以先重置列：
      LWTreeSetColumns 会顺带清空上一轮的单元格文本 }
    LWTreeSetColumns(tvPlain, ['名称', 'ID', '子节点数', '备注']);
    BuildPlainTreeChildren(nil, 0);
  finally
    tvPlain.Items.EndUpdate;
  end;
end;

procedure TTreeDemoForm.BuildPlainVstChildren(AParent: PVirtualNode;
  AParentId: Int64);
var
  i: Integer;
  row: TPlainRow;
  n: PVirtualNode;
  d: ^TPlainVstRec;
begin
  for i := 0 to FPlainVstRows.Count - 1 do
  begin
    row := TPlainRow(FPlainVstRows[i]);
    if row.ParentId <> AParentId then Continue;
    n := vstPlain.AddChild(AParent);
    { AddChild 内部已经初始化过节点（OnInitNode 走完），NodeData 可直接取；
      这里只存行号，单元格文本在 OnGetText 里按列现取。
      （InitNode 在 VST 里是 protected，外部不能调，也不需要调） }
    d := vstPlain.GetNodeData(n);
    if d <> nil then
      d^.Row := i;
    vstPlain.Expanded[n] := True;
    BuildPlainVstChildren(n, row.Id);
  end;
end;

procedure TTreeDemoForm.FillPlainVst;
begin
  if vstPlain = nil then Exit;
  LoadPlainRows('plain_vst', FPlainVstRows);
  vstPlain.BeginUpdate;
  try
    vstPlain.Clear;
    BuildPlainVstChildren(nil, 0);
  finally
    vstPlain.EndUpdate;
  end;
end;

function TTreeDemoForm.PlainNodeKey(N: TTreeNode): string;
begin
  if (N <> nil) and (N.Data <> nil) then
    Result := IntToStr(TPlainRow(N.Data).Id)
  else
    Result := '';
end;

function TTreeDemoForm.SelectPlainNode(const AKey: string): Boolean;
var
  n: TTreeNode;
  p: TTreeNode;
begin
  Result := False;
  if (tvPlain = nil) or (AKey = '') then Exit;
  n := tvPlain.Items.GetFirstNode;
  while n <> nil do
  begin
    if PlainNodeKey(n) = AKey then
    begin
      { 先把祖先展开，否则选中了也看不见 }
      p := n.Parent;
      while p <> nil do
      begin
        p.Expanded := True;
        p := p.Parent;
      end;
      tvPlain.Selected := n;
      n.MakeVisible;
      Exit(True);
    end;
    n := n.GetNext;
  end;
end;

function TTreeDemoForm.CurrentPlainVstRow(out ANode: PVirtualNode): TPlainRow;
var
  n: PVirtualNode;
  d: ^TPlainVstRec;
begin
  Result := nil;
  ANode := nil;
  if vstPlain = nil then Exit;
  n := vstPlain.FocusedNode;
  if n = nil then
    n := vstPlain.GetFirstSelected;
  if n = nil then Exit;
  d := vstPlain.GetNodeData(n);
  if (d = nil) or (d^.Row < 0) or (d^.Row >= FPlainVstRows.Count) then Exit;
  ANode := n;
  Result := TPlainRow(FPlainVstRows[d^.Row]);
end;

function TTreeDemoForm.SelectPlainVst(const AKey: string): Boolean;
var
  n: PVirtualNode;
  d: ^TPlainVstRec;
begin
  Result := False;
  if (vstPlain = nil) or (AKey = '') then Exit;
  n := vstPlain.GetFirst;
  while n <> nil do
  begin
    d := vstPlain.GetNodeData(n);
    if (d <> nil) and (d^.Row >= 0) and (d^.Row < FPlainVstRows.Count)
      and (IntToStr(TPlainRow(FPlainVstRows[d^.Row]).Id) = AKey) then
    begin
      vstPlain.ClearSelection;
      vstPlain.Selected[n] := True;
      vstPlain.FocusedNode := n;
      Exit(True);
    end;
    n := vstPlain.GetNext(n);
  end;
end;

procedure TTreeDemoForm.ShowPlainTreeInfo;
var
  n: TTreeNode;
  key: string;
begin
  if tvPlain = nil then Exit;
  n := tvPlain.Selected;
  key := PlainNodeKey(n);
  if key = '' then
  begin
    lblPlainCur.Caption := '当前行：（未选中）· 点上面的多列树选一行';
    Exit;
  end;
  lblPlainCur.Caption := '当前行：id=' + key + ' ｜ 名称：' + n.Text +
    ' ｜ 子节点数：' + LWTreeCellText(tvPlain, n, 2) +
    ' ｜ 备注：' + LWTreeCellText(tvPlain, n, 3);
  lblPlainDetail.Caption :=
    '控件：TTreeView（原生，没有列属性、没有 DataSource）' + sLineBreak +
    '列标题：' + IntToStr(LWTreeColumnCount(tvPlain)) + ' 列，登记在 lwtreecols 里' +
    sLineBreak +
    'id：' + key + sLineBreak +
    '名称（node.Text）：' + n.Text + sLineBreak +
    '第 1 列（登记）：' + LWTreeCellText(tvPlain, n, 1) + sLineBreak +
    '第 2 列（登记，现算）：' + LWTreeCellText(tvPlain, n, 2) + ' 个子节点' + sLineBreak +
    '第 3 列（登记）：' + LWTreeCellText(tvPlain, n, 3) + sLineBreak + sLineBreak +
    '选中一行后：改名…/改备注… 弹浏览器输入框直接写库；' + sLineBreak +
    '新增子节点会挂到这一行下面并自动选中新行；删除选中连同下级一起删。';
end;

procedure TTreeDemoForm.ShowPlainVstInfo;
var
  n: PVirtualNode;
  d: ^TPlainVstRec;
  key, nm, kids, note: string;
begin
  if vstPlain = nil then Exit;
  n := vstPlain.FocusedNode;
  if n = nil then
    n := vstPlain.GetFirstSelected;
  if n = nil then
  begin
    lblVPCur.Caption := '当前行：（未选中）· 点上面的多列树选一行';
    Exit;
  end;
  d := vstPlain.GetNodeData(n);
  if (d = nil) or (d^.Row < 0) or (d^.Row >= FPlainVstRows.Count) then Exit;
  key := IntToStr(TPlainRow(FPlainVstRows[d^.Row]).Id);
  nm := vstPlain.Text[n, 0];
  kids := vstPlain.Text[n, 2];
  note := vstPlain.Text[n, 3];
  lblVPCur.Caption := '当前行：id=' + key + ' ｜ 名称：' + nm +
    ' ｜ 子节点数：' + kids + ' ｜ 备注：' + note;
  lblVPDetail.Caption :=
    '控件：TLazVirtualStringTree（原生，不绑 DataSource）' + sLineBreak +
    '列标题：' + IntToStr(vstPlain.Header.Columns.Count) + ' 列，来自 Header.Columns' +
    sLineBreak +
    '单元格文本：来自 OnGetText（按列号分支，数据取自节点记录里的行号）' + sLineBreak +
    'id：' + key + sLineBreak +
    '名称：' + nm + sLineBreak +
    '子节点数：' + kids + sLineBreak +
    '备注：' + note + sLineBreak + sLineBreak +
    '选中一行后：改名…/改备注… 弹浏览器输入框直接写库；' + sLineBreak +
    '新增子节点会挂到这一行下面并自动选中新行；删除选中连同下级一起删。';
end;

procedure TTreeDemoForm.PlainAdd(const ATable, AParentKey, AName: string);
var
  q: TSQLQuery;
  nid: Integer;
  vName: string;
  pid: Int64;
begin
  vName := Trim(AName);
  if vName = '' then
    vName := '新节点';
  pid := StrToInt64Def(AParentKey, 0);
  q := TSQLQuery.Create(nil);
  try
    q.Database := FConn;
    q.Transaction := FTrans;
    q.SQL.Text := 'SELECT COALESCE(MAX(id),0)+1 AS nid FROM ' + ATable;
    q.Open;
    nid := q.FieldByName('nid').AsInteger;
    q.Close;
    q.SQL.Text := 'INSERT INTO ' + ATable +
      '(id,parent_id,name,note) VALUES(:id,:pid,:name,:note)';
    q.ParamByName('id').AsInteger := nid;
    if pid > 0 then
      q.ParamByName('pid').AsLargeInt := pid
    else
      q.ParamByName('pid').Clear;
    q.ParamByName('name').AsString := vName;
    q.ParamByName('note').AsString := '由“新增子节点”写入';
    q.ExecSQL;
    FTrans.CommitRetaining;
  finally
    q.Free;
  end;
  RefreshTable(ATable);
  if ATable = 'plain_tv' then
  begin
    SelectPlainNode(IntToStr(nid));
    ShowPlainTreeInfo;
    lblPlainDetail.Caption := lblPlainDetail.Caption + sLineBreak + sLineBreak +
      '已新增 id=' + IntToStr(nid) + '（挂在 id=' + IntToStr(pid) + ' 下）';
  end
  else
  begin
    SelectPlainVst(IntToStr(nid));
    ShowPlainVstInfo;
    lblVPDetail.Caption := lblVPDetail.Caption + sLineBreak + sLineBreak +
      '已新增 id=' + IntToStr(nid) + '（挂在 id=' + IntToStr(pid) + ' 下）';
  end;
end;

procedure TTreeDemoForm.PlainDelete(const ATable, AId: string);
var
  q: TSQLQuery;
begin
  if AId = '' then Exit;
  q := TSQLQuery.Create(nil);
  try
    q.Database := FConn;
    q.Transaction := FTrans;
    q.SQL.Text := 'DELETE FROM ' + ATable + ' WHERE id=:id';
    q.ParamByName('id').AsLargeInt := StrToInt64Def(AId, 0);
    q.ExecSQL;
    FTrans.CommitRetaining;
  finally
    q.Free;
  end;
  { 父行没了，它的整棵子树都成孤儿 —— 与另外几页一致，一并清掉 }
  CleanOrphans(ATable);
  RefreshTable(ATable);
end;

{ ---------------- 第 5 页事件 ---------------- }

procedure TTreeDemoForm.tvPlainClick(Sender: TObject);
begin
  ShowPlainTreeInfo;
end;

procedure TTreeDemoForm.btnPlainReloadClick(Sender: TObject);
begin
  FillPlainTree;
  ShowPlainTreeInfo;
end;

procedure TTreeDemoForm.btnPlainAddClick(Sender: TObject);
var
  key, vName: string;
begin
  key := PlainNodeKey(tvPlain.Selected);
  vName := '新节点';
  if not AskText('新增子节点', '新节点名称（会挂到当前行下面）：', vName, vName) then
  begin
    lblPlainDetail.Caption := '已取消新增。';
    Exit;
  end;
  PlainAdd('plain_tv', key, vName);
end;

procedure TTreeDemoForm.btnPlainDeleteClick(Sender: TObject);
var
  key: string;
begin
  key := PlainNodeKey(tvPlain.Selected);
  if key = '' then
  begin
    lblPlainDetail.Caption := '请先点选一行，再点“删除选中”。';
    Exit;
  end;
  PlainDelete('plain_tv', key);
  ShowPlainTreeInfo;
  lblPlainDetail.Caption := lblPlainDetail.Caption + sLineBreak + sLineBreak +
    '已删除 id=' + key + '（连同它的下级节点）';
end;

procedure TTreeDemoForm.btnPlainRenameClick(Sender: TObject);
var
  key, v: string;
begin
  key := PlainNodeKey(tvPlain.Selected);
  if key = '' then
  begin
    lblPlainDetail.Caption := '请先点选一行，再点“改名…”。';
    Exit;
  end;
  v := tvPlain.Selected.Text;
  if not AskText('改名', 'id=' + key + ' 的新名称：', v, v) then
  begin
    lblPlainDetail.Caption := '已取消改名。';
    Exit;
  end;
  if v = '' then
  begin
    lblPlainDetail.Caption := '名称不能为空，未修改。';
    Exit;
  end;
  UpdateField('plain_tv', key, 'name', v);
  SelectPlainNode(key);
  ShowPlainTreeInfo;
  lblPlainDetail.Caption := lblPlainDetail.Caption + sLineBreak + sLineBreak +
    '已改名：id=' + key + ' → ' + v;
end;

procedure TTreeDemoForm.btnPlainNoteClick(Sender: TObject);
var
  key, v: string;
begin
  key := PlainNodeKey(tvPlain.Selected);
  if key = '' then
  begin
    lblPlainDetail.Caption := '请先点选一行，再点“改备注…”。';
    Exit;
  end;
  v := LWTreeCellText(tvPlain, tvPlain.Selected, 3);
  if not AskText('改备注', 'id=' + key + ' 的新备注（可留空）：', v, v) then
  begin
    lblPlainDetail.Caption := '已取消改备注。';
    Exit;
  end;
  UpdateField('plain_tv', key, 'note', v);
  SelectPlainNode(key);
  ShowPlainTreeInfo;
  lblPlainDetail.Caption := lblPlainDetail.Caption + sLineBreak + sLineBreak +
    '已改备注：id=' + key;
end;

{ ---------------- 第 6 页事件 ---------------- }

procedure TTreeDemoForm.vstPlainGetText(Sender: TBaseVirtualTree;
  Node: PVirtualNode; Column: TColumnIndex; TextType: TVSTTextType;
  var CellText: string);
var
  d: ^TPlainVstRec;
  row: TPlainRow;
begin
  CellText := '';
  if Node = nil then Exit;
  d := Sender.GetNodeData(Node);
  if (d = nil) or (d^.Row < 0) or (d^.Row >= FPlainVstRows.Count) then Exit;
  row := TPlainRow(FPlainVstRows[d^.Row]);
  case Column of
    0: CellText := row.Name;
    1: CellText := IntToStr(row.Id);
    2: CellText := IntToStr(PlainChildCount(FPlainVstRows, row.Id));
    3: CellText := row.Note;
  end;
end;

procedure TTreeDemoForm.vstPlainClick(Sender: TObject);
begin
  ShowPlainVstInfo;
end;

procedure TTreeDemoForm.btnVPReloadClick(Sender: TObject);
begin
  FillPlainVst;
  ShowPlainVstInfo;
end;

procedure TTreeDemoForm.btnVPAddClick(Sender: TObject);
var
  key, vName: string;
  n: PVirtualNode;
  row: TPlainRow;
begin
  row := CurrentPlainVstRow(n);
  if row <> nil then
    key := IntToStr(row.Id)
  else
    key := '';
  vName := '新节点';
  if not AskText('新增子节点', '新节点名称（会挂到当前行下面）：', vName, vName) then
  begin
    lblVPDetail.Caption := '已取消新增。';
    Exit;
  end;
  PlainAdd('plain_vst', key, vName);
end;

procedure TTreeDemoForm.btnVPDeleteClick(Sender: TObject);
var
  key: string;
  n: PVirtualNode;
  row: TPlainRow;
begin
  row := CurrentPlainVstRow(n);
  key := '';
  if row <> nil then
    key := IntToStr(row.Id);
  if key = '' then
  begin
    lblVPDetail.Caption := '请先点选一行，再点“删除选中”。';
    Exit;
  end;
  PlainDelete('plain_vst', key);
  ShowPlainVstInfo;
  lblVPDetail.Caption := lblVPDetail.Caption + sLineBreak + sLineBreak +
    '已删除 id=' + key + '（连同它的下级节点）';
end;

procedure TTreeDemoForm.btnVPRenameClick(Sender: TObject);
var
  key, v: string;
  n: PVirtualNode;
  row: TPlainRow;
begin
  row := CurrentPlainVstRow(n);
  key := '';
  v := '';
  if row <> nil then
  begin
    key := IntToStr(row.Id);
    v := vstPlain.Text[n, 0];
  end;
  if key = '' then
  begin
    lblVPDetail.Caption := '请先点选一行，再点“改名…”。';
    Exit;
  end;
  if not AskText('改名', 'id=' + key + ' 的新名称：', v, v) then
  begin
    lblVPDetail.Caption := '已取消改名。';
    Exit;
  end;
  if v = '' then
  begin
    lblVPDetail.Caption := '名称不能为空，未修改。';
    Exit;
  end;
  UpdateField('plain_vst', key, 'name', v);
  SelectPlainVst(key);
  ShowPlainVstInfo;
  lblVPDetail.Caption := lblVPDetail.Caption + sLineBreak + sLineBreak +
    '已改名：id=' + key + ' → ' + v;
end;

procedure TTreeDemoForm.btnVPNoteClick(Sender: TObject);
var
  key, v: string;
  n: PVirtualNode;
  row: TPlainRow;
begin
  row := CurrentPlainVstRow(n);
  key := '';
  v := '';
  if row <> nil then
  begin
    key := IntToStr(row.Id);
    v := vstPlain.Text[n, 3];
  end;
  if key = '' then
  begin
    lblVPDetail.Caption := '请先点选一行，再点“改备注…”。';
    Exit;
  end;
  if not AskText('改备注', 'id=' + key + ' 的新备注（可留空）：', v, v) then
  begin
    lblVPDetail.Caption := '已取消改备注。';
    Exit;
  end;
  UpdateField('plain_vst', key, 'note', v);
  SelectPlainVst(key);
  ShowPlainVstInfo;
  lblVPDetail.Caption := lblVPDetail.Caption + sLineBreak + sLineBreak +
    '已改备注：id=' + key;
end;

end.
