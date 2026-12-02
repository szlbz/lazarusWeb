{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: uFastReportMain
  ------------------------------------------------------------------
  FastReport 报表 demo：选模板 -> 生成 PDF -> 浏览器里预览 -> 下载。

  服务端三步都做完，浏览器只负责显示：
    1) TLWFastReport.LoadTemplate   载入 tpl\*.fr3
    2) TLWFastReport.BindDataSet    把内存数据挂成模板里的 Orders
    3) TLWFastReport.RenderPDF      排版 + 导出 PDF 到 uploads\

  预览走 TLWPDFFrame：它把本地文件换成一个只能看、不能猜的令牌 URL，
  iframe 用浏览器自带的 PDF 查看器显示（不引第三方库）。
  每次生成都换一个新文件名 —— iframe 只有 URL 变了才会真的重载。
}
unit uFastReportMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, StdCtrls, ExtCtrls,
  DB, BufDataset,
  lwform, lwweb, lwfastreport, uFRSample;

type
  TFastReportForm = class(TLWForm)
    pnlTop: TPanel;
    lblTpl: TLabel;
    cboTpl: TComboBox;
    btnMake: TButton;
    btnDown: TButton;
    lblInfo: TLabel;
    pnlLog: TPanel;
    mmoLog: TMemo;
    pfPdf: TLWPDFFrame;
    procedure FormCreate(Sender: TObject);
    procedure btnMakeClick(Sender: TObject);
    procedure btnDownClick(Sender: TObject);
  private
    FPDFFile: string;
    function AppDir: string;
    function TemplateDir: string;
    function SelectedTemplate: string;
    procedure ScanTemplates;
    procedure Log(const S: string);
    function MakePDF(out AFile, AError: string; out APages: Integer): Boolean;
  public
    destructor Destroy; override;
  end;

implementation

{$R *.lfm}

function TFastReportForm.AppDir: string;
begin
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
end;

function TFastReportForm.TemplateDir: string;
begin
  Result := AppDir + 'tpl';
end;

destructor TFastReportForm.Destroy;
begin
  inherited Destroy;
end;

procedure TFastReportForm.Log(const S: string);
begin
  mmoLog.Lines.Add(FormatDateTime('hh:nn:ss', Now) + '  ' + S);
end;

procedure TFastReportForm.ScanTemplates;
var
  sr: TSearchRec;
begin
  cboTpl.Items.Clear;
  if FindFirst(TemplateDir + PathDelim + '*.fr3', faAnyFile, sr) = 0 then
  try
    repeat
      if (sr.Attr and faDirectory) = 0 then
        cboTpl.Items.Add(ChangeFileExt(sr.Name, ''));
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
  if cboTpl.Items.Count > 0 then
    cboTpl.ItemIndex := 0;
end;

function TFastReportForm.SelectedTemplate: string;
begin
  Result := '';
  if cboTpl.ItemIndex >= 0 then
    Result := TemplateDir + PathDelim + cboTpl.Items[cboTpl.ItemIndex] + '.fr3';
end;

procedure TFastReportForm.FormCreate(Sender: TObject);
var
  err: string;
  tpl: string;
begin
  FPDFFile := '';

  { 模板目录不存在 / 是空的，就用代码生成一份演示模板（生成后可以直接用
    FastReport 设计器打开改） }
  tpl := TemplateDir + PathDelim + 'demo.fr3';
  if not EnsureDemoTemplate(tpl, err) then
    Log('生成默认模板失败：' + err);

  ScanTemplates;
  if cboTpl.Items.Count = 0 then
  begin
    lblInfo.Caption := '没找到任何 .fr3 模板（目录：' + TemplateDir + '）';
    btnMake.Enabled := False;
    Exit;
  end;

  btnDown.Enabled := False;
  lblInfo.Caption := Format('就绪：%d 个模板 · 数据集 %s · ' +
    '导出引擎 FastReport VCL 2024.1.1', [cboTpl.Items.Count, FR_DATASET]);
  Log('模板目录：' + TemplateDir);
end;

{ 排版 + 导出。失败时把 LastError 原样带出去，页面上直接看得到原因。

  前提：.lpr 里已经调过 LWProxyUseRealWidgetSet(True) —— 否则本过程里的
  导出会撞"假画布"（GetFontData 拿到 GDI_ERROR -> AV），页面上只剩一句
  "Access violation"。原因见 fastreport.lpr 与 docs/NOTES.md 坑 213。

  每次生成都新建一个 TLWFastReport（= 一个 TfrxReport）：
  FastReport 的报表对象带着脚本引擎、字体缓存这些线程相关状态，
  而 Web 事件是跑在 worker 线程里的，一个实例跨线程复用容易踩到
  "Access violation"。一份模板 + 一次渲染建一个最省心；
  真要压榨性能就按线程池做复用，别跨线程共用。 }
function TFastReportForm.MakePDF(out AFile, AError: string;
  out APages: Integer): Boolean;
var
  fn: string;
  fr: TLWFastReport;
  data: TBufDataset;
begin
  Result := False;
  AFile := '';
  AError := '';
  APages := 0;

  fn := SelectedTemplate;
  if Trim(fn) = '' then
  begin
    AError := '请先选一个模板';
    Exit;
  end;

  { 数据在本次请求的线程里建：fcl-db 的数据集不是线程安全的，
    在主线程建好再丢给 worker 线程读，容易踩到状态错乱 }
  data := TBufDataset.Create(nil);
  data.Name := 'OrderData';
  BuildDemoData(data);

  fr := TLWFastReport.Create;
  try
    if not fr.LoadTemplate(fn) then
    begin
      AError := fr.LastError;
      Exit;
    end;

    { 模板里的 [Buyer] 之类变量走这里；数据集走 BindDataSet }
    fr.SetVariable('Buyer', '深圳市海川贸易有限公司');

    if not fr.BindDataSet(FR_DATASET, data) then
    begin
      AError := fr.LastError;
      Exit;
    end;

    { 每次换文件名：iframe 只有 URL 变了才会真的重载 }
    fn := AppDir + 'uploads' + PathDelim + 'report_' +
      FormatDateTime('yyyymmdd_hhnnss_zzz', Now) + '.pdf';
    ForceDirectories(ExtractFileDir(fn));

    if not fr.RenderPDF(fn) then
    begin
      AError := fr.LastError;
      Exit;
    end;

    AFile := fn;
    APages := fr.PageCount;
    Result := True;
  finally
    fr.Free;
    data.Free;
  end;
end;

procedure TFastReportForm.btnMakeClick(Sender: TObject);
var
  fn, err: string;
  pages: Integer;
begin
  if Trim(SelectedTemplate) = '' then
  begin
    ShowMessage('请先选一个模板');
    Exit;
  end;

  Log('生成 PDF：' + ExtractFileName(SelectedTemplate));
  if not MakePDF(fn, err, pages) then
  begin
    FPDFFile := '';
    pfPdf.PDFFile := '';
    btnDown.Enabled := False;
    lblInfo.Caption := '生成失败：' + err;
    Log('失败：' + err);
    ShowToast(err, '生成失败');
    Exit;
  end;

  FPDFFile := fn;
  pfPdf.PDFFile := fn;      { 换文件 -> 换令牌 -> iframe 重载 }
  btnDown.Enabled := True;
  lblInfo.Caption := Format('已生成 %d 页 · %s', [pages, ExtractFileName(fn)]);
  Log(Format('完成：%d 页，%s', [pages, ExtractFileName(fn)]));
end;

procedure TFastReportForm.btnDownClick(Sender: TObject);
begin
  if (FPDFFile = '') or (not FileExists(FPDFFile)) then
  begin
    ShowMessage('请先点"生成 PDF"');
    Exit;
  end;
  { 路径不进 URL：SendFile 先换成一次性令牌 }
  SendFile(FPDFFile, cboTpl.Items[cboTpl.ItemIndex] + '.pdf');
  Log('下载 -> ' + cboTpl.Items[cboTpl.ItemIndex] + '.pdf');
end;

end.
