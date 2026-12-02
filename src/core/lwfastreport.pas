{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwfastreport
  ------------------------------------------------------------------
  FastReport VCL 2024.1.1（FPC 版，C:\111\ccr\FastReport VCL 2024.1.1
  Enterprise - FPC）的服务端封装：载入 .fr3 模板 -> 绑数据集 -> 排版 ->
  导出 PDF。lwreport 是自己实现的轻量报表（HTML/CSV/XLSX），这里是把
  真正的 FastReport 引擎接进来 —— 能用 .fr3 模板、能用设计器画版面、
  能用它的全部导出过滤器。

  一、必须用 win32 控件集构建
     FastReport 的 PDF 导出靠 GDI 度量文字（frxGraphicUtils 里
     GetTextExtentExPoint(Canvas.Handle, ...)）。nogui 控件集的 TCanvas
     没有 Handle，导出直接抛 "Canvas does not allow drawing"；
     排版（PrepareReport）本身在 nogui 下是好的，坏的只有导出。
     所以本单元的宿主程序要 lazbuild --ws=win32 构建（仍然是控制台程序，
     加 --nogui 运行参数就不弹服务端面板）。
     误用 nogui 构建时，LastError 里会给一句明确的提示，不会只留一句
     "Canvas does not allow drawing"。

  二、无头运行要关掉三处"桌面才有的东西"
     1) Report.ShowProgress := False
        否则报表进度对象 TfrxProgress（一个真窗体）会在 nogui/服务工作
        线程里被创建，创建窗体就崩（frBaseForm -> TCustomForm.CreateNew）。
     2) EngineOptions.NewSilentMode := simReThrow
        FastReport 的默认错误处理是弹 MessageBox；服务端没有桌面，
        弹窗那头会 AV（崩在 dialogs.TPromptDialog）。改成重抛异常，
        由本单元接住放进 LastError。
     3) 导出过滤器 ShowProgress := False / ShowDialog := False
        同上，避免任何模态交互。

  三、文本编码：FastReport 按系统代码页解释字符串
     FPC 版的 memo 文本是 TWideStrings，但赋值走的是 AnsiString ->
     WideString 的系统码页转换；fcl-db 的字段值、源码里的 UTF-8 字面量
     直接给进去会变成乱码（"探针" 变 "æŽ¢é’ˆ"）。
     所以对外接口一律收 UTF-8，内部统一 UTF8ToSys 再交给引擎，
     见 LWFRText。

  四、模板先载入、数据集后建，必须回填
     .fr3 里记的是 DataSetName="Orders" 这样的符号名。LoadFromFile 的
     那一刻报表还不知道这个数据集，band 和 memo 的 DataSet 都被解析成
     nil，之后即使建好了数据集也不会自动回填：
       * band 没有 DataSet -> 明细带 0 行（只剩标题和合计）；
       * memo 没有 DataSet -> [Orders."字段"] 被当成普通表达式解析 ->
         "Identifier expected"。
     BindDataSet 正是干这件事：建桥接组件、登记进 Report.DataSets、
     再把整棵对象树里 DataSetName 命中的 band/memo 接上。

  五、进程级全局状态
     FastReport 有全局的 DatasetList / 字体缓存 / 文字测量器（frxDrawText），
     多会话共进程时必须串行。本单元内部用一把锁把"排版 + 导出"串起来，
     RenderPDF 把整条流水线放进同一个临界区。

  六、宿主程序还要打开 LWProxyUseRealWidgetSet
     "用 win32 构建"只是编译期的事。运行期 lazarusWeb 的 lwproxyws 会把
     HTTP 工作线程路由到无头实现（假字体、假 DC：CreateCompatibleDC 返回
     HDC(1000)），导出时的 GetFontData / GetTextExtentExPoint 在那里只能
     拿到空数据 —— 现象就是 PDF 只有 500 多字节、页面上剩一句
     "Access violation"（GetMemory(0)）。所以宿主 .lpr 要写：

       LWProxyUseRealWidgetSet(True);   { 见 demos\fastreport\fastreport.lpr }

     代价是失去无头路由的线程隔离；报表这条链路由本单元的锁串行，
     单机多会话没问题，要更高并发请多进程部署（详见 docs/NOTES.md 坑 213）。
}
unit lwfastreport;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DB, SyncObjs, LazUTF8,
  frxClass, frxDBSet, frxExportPDF;

const
  { 无头环境里既能被 FreeType 又能被 GDI 解析到的中文字体。
    模板里如果用 宋体（simsun.ttc 字体集合）在部分环境会画不出字。 }
  LWFR_FONT_CJK = 'SimHei';

{ UTF-8 -> 系统代码页。所有交给 FastReport 的文本都要过这一道 }
function LWFRText(const S: string): string;

type
  { 一份 FastReport 报表的服务端实例：一个实例 = 一份模板 + 一套数据集 }
  TLWFastReport = class
  private
    FReport: TfrxReport;
    FTemplate: string;
    FLastError: string;
    FPageCount: Integer;
    function DoPrepare: Boolean;
    function DoExportPDF(const AFile: string): Boolean;
    { 递归把 DataSetName 命中的 band / memo 接到 ADS 上 }
    procedure BindObjects(C: TfrxComponent; const AName: string;
      ADS: TfrxDataSet);
    function AcquireBridge(const AName: string; AData: TDataSet): TfrxDBDataset;
  public
    constructor Create;
    destructor Destroy; override;

    { 载入 .fr3 模板。失败时 LastError 带回原因 }
    function LoadTemplate(const AFile: string): Boolean;

    { 把 AData 以 AName 这个符号名挂到报表上（模板里 DataSetName 写的那个）。
      可以调多次，一个报表多张表就是多次调用。 }
    function BindDataSet(const AName: string; AData: TDataSet): Boolean;

    { 报表变量：模板里写 [Buyer] 就用 SetVariable('Buyer', '某某公司') }
    procedure SetVariable(const AName, AValue: string);

    { 排版。成功时 PageCount 是页数 }
    function Prepare: Boolean;

    { 导出 PDF（字体子集内嵌，浏览器自带查看器可开） }
    function ExportPDF(const AFile: string): Boolean;

    { 排版 + 导出，整条流水线在一个临界区里跑 —— 多会话共进程时用这个 }
    function RenderPDF(const AFile: string): Boolean;

    property TemplateFile: string read FTemplate;
    property LastError: string read FLastError;
    property PageCount: Integer read FPageCount;
    property Report: TfrxReport read FReport;
  end;

implementation

var
  GFR: TCriticalSection = nil;

function LWFRText(const S: string): string;
begin
  { 纯 ASCII 不用转（模板里的字段表达式、数字格都走这条路，少一次拷贝） }
  if IsPureAscii(S) then
    Result := S
  else
    Result := UTF8ToSys(S);
end;

function IsCanvasFailure(const AMsg: string): Boolean;
begin
  Result := (Pos('Canvas does not allow', AMsg) > 0) or
    (Pos('画布', AMsg) > 0);
end;

{ ---------------- TLWFastReport ---------------- }

constructor TLWFastReport.Create;
begin
  inherited Create;
  if GFR = nil then
    GFR := TCriticalSection.Create;
  FReport := TfrxReport.Create(nil);
  FReport.ShowProgress := False;
  FReport.EngineOptions.NewSilentMode := simReThrow;
  { Web 服务端的请求跑在 worker 线程里：FastReport 在"非线程安全"模式下
    每一步都调 Application.ProcessMessages 转消息循环，LCL 会直接抛
    "CheckSynchronize called from non-main thread"。打开线程安全模式，
    这些 ProcessMessages 全被跳过（进度改由 OnProgress 事件通知，我们不接）。 }
  FReport.EngineOptions.EnableThreadSafe := True;
end;

destructor TLWFastReport.Destroy;
begin
  FReport.Free;
  inherited Destroy;
end;

function TLWFastReport.LoadTemplate(const AFile: string): Boolean;
begin
  Result := False;
  FLastError := '';
  FTemplate := AFile;
  if not FileExists(AFile) then
  begin
    FLastError := '模板文件不存在：' + AFile;
    Exit;
  end;
  try
    { LoadFromFile 内部先 Clear，上次绑的桥接组件会被一起释放；
      重新绑一遍即可（BindDataSet 会按名字复用模板自带的组件） }
    FReport.LoadFromFile(AFile, True);
    Result := FReport.PagesCount > 0;
    if not Result then
      FLastError := '模板里没有任何页面';
  except
    on E: Exception do
      FLastError := E.ClassName + ': ' + E.Message;
  end;
end;

function TLWFastReport.AcquireBridge(const AName: string;
  AData: TDataSet): TfrxDBDataset;
var
  c: TComponent;
begin
  Result := nil;
  { 模板里自带的数据集组件（设计器里拖进去的）优先复用，避免重名 }
  c := FReport.FindComponent(AName);
  if c is TfrxDBDataset then
    Result := TfrxDBDataset(c)
  else if c <> nil then
  begin
    FLastError := '报表里已有同名组件但不是数据集：' + AName;
    Exit;
  end;

  if Result = nil then
  begin
    Result := TfrxDBDataset.Create(FReport);
    Result.Name := AName;
    { UserName 才是报表里引用的符号名。设计期由 IDE 自动填成组件名，
      代码里必须显式给，否则表达式里认不出这个名字。 }
    Result.UserName := AName;
  end;

  Result.DataSet := AData;
  { 设计期由 IDE 调 DataSets.Add；代码建报表要自己登记，
    引擎装配 SUM(<Orders."字段">) 这类表达式的上下文就是从这里来的 }
  if FReport.DataSets.Find(Result) = nil then
    FReport.DataSets.Add(Result);
end;

procedure TLWFastReport.BindObjects(C: TfrxComponent; const AName: string;
  ADS: TfrxDataSet);
var
  i: Integer;
  o: TfrxComponent;
  keep: string;
begin
  for i := 0 to C.Objects.Count - 1 do
  begin
    o := TfrxComponent(C.Objects[i]);
    if o is TfrxDataBand then
      with TfrxDataBand(o) do
        if SameText(DataSetName, AName) then
          DataSet := ADS;

    if o is TfrxCustomMemoView then
      with TfrxCustomMemoView(o) do
        if SameText(DataSetName, AName) then
        begin
          { 接上数据集会按 DataField 重写 Text；没有 DataField 的（汇总带上的
            SUM 之类）要把原表达式写回去，否则聚合表达式就丢了 }
          keep := Text;
          DataSet := ADS;
          if DataField = '' then
            Text := keep;
        end;

    BindObjects(o, AName, ADS);
  end;
end;

function TLWFastReport.BindDataSet(const AName: string;
  AData: TDataSet): Boolean;
var
  i: Integer;
  ds: TfrxDBDataset;
begin
  Result := False;
  FLastError := '';
  if AData = nil then
  begin
    FLastError := '数据集为空';
    Exit;
  end;
  if not AData.Active then
    AData.Open;

  try
    ds := AcquireBridge(AName, AData);
    if ds = nil then
      Exit;

    { 必须每个页面都走一遍：Rep.Pages[0] 不一定是 ReportPage ——
      报表里还有一个自动建的 TfrxDataPage（放数据集的"数据页"） }
    for i := 0 to FReport.Objects.Count - 1 do
      if TObject(FReport.Objects[i]) is TfrxPage then
        BindObjects(TfrxPage(FReport.Objects[i]), AName, ds);

    Result := True;
  except
    on E: Exception do
      FLastError := E.ClassName + ': ' + E.Message;
  end;
end;

procedure TLWFastReport.SetVariable(const AName, AValue: string);
begin
  FReport.Variables[AName] := LWFRText(AValue);
end;

function TLWFastReport.DoPrepare: Boolean;
begin
  Result := False;
  FReport.ShowProgress := False;
  FReport.EngineOptions.NewSilentMode := simReThrow;
  FReport.EngineOptions.EnableThreadSafe := True;
  try
    FReport.PrepareReport;
    FPageCount := FReport.PreviewPages.Count;
    Result := FPageCount > 0;
    if not Result then
      FLastError := '报表没有产生任何页面（模板版面或数据集有问题）';
  except
    on E: Exception do
      FLastError := E.ClassName + ': ' + E.Message;
  end;
end;

function TLWFastReport.DoExportPDF(const AFile: string): Boolean;
var
  exp: TfrxPDFExport;
begin
  Result := False;
  exp := TfrxPDFExport.Create(nil);
  try
    exp.FileName := LWFRText(AFile);
    exp.ShowDialog := False;
    exp.ShowProgress := False;
    exp.EmbeddedFonts := True;
    try
      Result := FReport.Export(exp);
      if not Result then
        FLastError := 'PDF 导出失败';
    except
      on E: Exception do
      begin
        FLastError := E.ClassName + ': ' + E.Message;
        { nogui 构建下最典型的失败：没有画布就没法度量文字。
          这里把原因翻译成人话，不然只剩一句 "Canvas does not allow drawing" }
        if IsCanvasFailure(FLastError) then
          FLastError := FLastError + LineEnding +
            '（FastReport 的 PDF 导出需要真实画布：宿主程序请用 --ws=win32 构建，' +
            'nogui 控件集下只能排版不能导出）';
      end;
    end;
  finally
    exp.Free;
  end;
end;

function TLWFastReport.Prepare: Boolean;
begin
  GFR.Enter;
  try
    Result := DoPrepare;
  finally
    GFR.Leave;
  end;
end;

function TLWFastReport.ExportPDF(const AFile: string): Boolean;
begin
  GFR.Enter;
  try
    FLastError := '';
    Result := DoExportPDF(AFile);
  finally
    GFR.Leave;
  end;
end;

function TLWFastReport.RenderPDF(const AFile: string): Boolean;
begin
  Result := False;
  GFR.Enter;
  try
    FLastError := '';
    if not DoPrepare then
      Exit;
    Result := DoExportPDF(AFile);
  finally
    GFR.Leave;
  end;
end;

initialization
  { TfrxDBDataset 不在 frxClass 的 RegisterClasses 列表里（Delphi 版由设计期
    包注册）。报表内部会把挂在 report 上的组件一起流式化，不注册就报
    "不明的类别 TfrxDBDataset"。 }
  RegisterClass(TfrxDBDataset);
end.
