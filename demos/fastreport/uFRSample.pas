{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: uFRSample（fastreport demo 的示例数据与模板）
  ------------------------------------------------------------------
  两件事：

  1) 造一份示例数据（TBufDataset）。真实项目把这里换成 TSQLQuery /
     TZQuery 即可，报表侧一行都不用动 —— 模板只认"符号名 + 字段名"。

  2) 用代码生成一份 .fr3 模板。为什么要代码生成而不是手写 XML：
     .fr3 是 FastReport 自己的序列化格式，属性名、单位、band 关联都有讲究
     （页面尺寸是毫米、对象坐标是像素；列标题要用 PageHeader 而不是
      Header 带，否则引擎会报"未连接至表首"）。让引擎自己写出来最稳，
     生成后可以直接用 FastReport 设计器打开再改。
     已经存在就不覆盖 —— 用户改过的模板不会被冲掉。
}
unit uFRSample;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DB, BufDataset, Graphics, Printers,
  frxClass, lwfastreport;

const
  { 模板里引用的数据集符号名：band 的 DataSetName、memo 的 DataSetName、
    SUM(<Orders."Amount">) 里用的都是这个名字 }
  FR_DATASET = 'Orders';

{ 建字段 + 填 6 行示例数据 }
procedure BuildDemoData(AData: TBufDataset);

{ 用代码画一份 A4 竖版报表：标题 / 列标题 / 明细 / 合计 / 页脚 }
procedure BuildDemoTemplate(AReport: TfrxReport);

{ 模板不存在就用 BuildDemoTemplate 生成一份并写盘 }
function EnsureDemoTemplate(const AFile: string; out AError: string): Boolean;

implementation

const
  { 示例订单：名称 / 单价 / 数量 }
  SampleNames: array[0..5] of string = (
    '笔记本电脑', '激光打印机', '办公桌', '人体工学椅', 'A4 复印纸（箱）', '无线鼠标');
  SamplePrices: array[0..5] of Double = (5299, 1899, 1280, 899, 168, 129);

procedure BuildDemoData(AData: TBufDataset);
var
  i: Integer;
  qty: Integer;
begin
  AData.Close;
  AData.FieldDefs.Clear;
  AData.FieldDefs.Add('Product', ftString, 60);
  AData.FieldDefs.Add('Qty', ftInteger);
  AData.FieldDefs.Add('Price', ftCurrency);
  AData.FieldDefs.Add('Amount', ftCurrency);
  AData.CreateDataSet;
  for i := 0 to High(SampleNames) do
  begin
    qty := (i + 1) * 3;
    AData.Append;
    { 文本字段按系统码页存：FastReport 的表达式/排版按 AnsiString 取字段值，
      直接塞 UTF-8 会印成乱码。明细行同理，换成数据库时用 fcl-db 的
      UTF8 字段也没问题 —— 走的还是这一层转换。 }
    AData.FieldByName('Product').AsString := LWFRText(SampleNames[i]);
    AData.FieldByName('Qty').AsInteger := qty;
    AData.FieldByName('Price').AsCurrency := SamplePrices[i];
    AData.FieldByName('Amount').AsCurrency := SamplePrices[i] * qty;
    AData.Post;
  end;
end;

{ 页面尺寸/页边距是毫米，对象坐标是像素（1mm = fr01cm） }
function MM(V: Double): Double;
begin
  Result := V * fr01cm;
end;

procedure BuildDemoTemplate(AReport: TfrxReport);
var
  Page: TfrxReportPage;
  Title: TfrxReportTitle;
  Head: TfrxPageHeader;
  Master: TfrxMasterData;
  Sum: TfrxReportSummary;
  Foot: TfrxPageFooter;

  { 造一个带边框的格子。边框是报表的"线"，所以普通文字格都要画 }
  function Cell(AParent: TfrxComponent; X, Y, W, H: Double; const AText: string;
    ASize: Integer; AAlign: TfrxHAlign; ABorder: Boolean = True): TfrxMemoView;
  begin
    Result := TfrxMemoView.Create(AParent);
    Result.CreateUniqueName;
    Result.SetBounds(MM(X), MM(Y), MM(W), MM(H));
    Result.Font.Name := LWFR_FONT_CJK;
    Result.Font.Size := ASize;
    Result.HAlign := AAlign;
    Result.VAlign := vaCenter;
    Result.GapX := MM(1.5);
    if ABorder then
    begin
      Result.Frame.Color := clBlack;
      Result.Frame.Typ := [ftLeft, ftTop, ftRight, ftBottom];
    end;
    Result.Text := LWFRText(AText);
  end;

  { 数据字段格：除了 Text 里的表达式，还要给 DataSetName + DataField ——
    表达式是按 memo 自己的数据链接解析字段的 }
  function FieldCell(AParent: TfrxComponent; X, Y, W, H: Double;
    const AField: string; AAlign: TfrxHAlign): TfrxMemoView;
  begin
    Result := Cell(AParent, X, Y, W, H, '', 10, AAlign);
    Result.DataSetName := FR_DATASET;
    Result.DataField := AField;
    Result.Text := LWFRText('[' + FR_DATASET + '."' + AField + '"]');
  end;

begin
  Page := TfrxReportPage.Create(AReport);
  Page.CreateUniqueName;
  Page.Parent := AReport;
  Page.PaperSize := 9;                     { DMPAPER_A4 }
  Page.Orientation := poPortrait;
  Page.LeftMargin := 15;
  Page.TopMargin := 12;
  Page.RightMargin := 15;
  Page.BottomMargin := 12;

  { 标题带：整份报表只印一次 }
  Title := TfrxReportTitle.Create(Page);
  Title.CreateUniqueName;
  Title.Parent := Page;
  Title.Height := MM(16);
  with Cell(Title, 0, 2, 180, 10, '销售订单明细表', 16, haCenter, False) do
    Font.Style := [fsBold];
  Cell(Title, 0, 12, 180, 5, '客户：深圳市海川贸易有限公司', 9, haLeft, False);

  { 列标题用 PageHeader：每页都会重复，而且不像 Header 带那样必须挂到
    某个数据带上（挂错了引擎直接报"未连接至表首"） }
  Head := TfrxPageHeader.Create(Page);
  Head.CreateUniqueName;
  Head.Parent := Page;
  Head.Height := MM(8);
  Cell(Head, 0, 0, 15, 8, '序号', 10, haCenter);
  Cell(Head, 15, 0, 75, 8, '产品名称', 10, haLeft);
  Cell(Head, 90, 0, 25, 8, '数量', 10, haRight);
  Cell(Head, 115, 0, 30, 8, '单价', 10, haRight);
  Cell(Head, 145, 0, 35, 8, '金额', 10, haRight);

  { 明细带：一行一条记录 }
  Master := TfrxMasterData.Create(Page);
  Master.CreateUniqueName;
  Master.Parent := Page;
  Master.Height := MM(7);
  Master.DataSetName := FR_DATASET;
  Cell(Master, 0, 0, 15, 7, '[Line#]', 10, haCenter);
  FieldCell(Master, 15, 0, 75, 7, 'Product', haLeft);
  FieldCell(Master, 90, 0, 25, 7, 'Qty', haRight);
  FieldCell(Master, 115, 0, 30, 7, 'Price', haRight);
  FieldCell(Master, 145, 0, 35, 7, 'Amount', haRight);

  { 汇总带：SUM 里的 Orders."Amount" 要靠 memo 自己的 DataSetName 提供上下文 }
  Sum := TfrxReportSummary.Create(Page);
  Sum.CreateUniqueName;
  Sum.Parent := Page;
  Sum.Height := MM(8);
  Cell(Sum, 0, 0, 90, 8, '合计', 10, haRight);
  Cell(Sum, 90, 0, 55, 8, '', 10, haRight);
  with Cell(Sum, 145, 0, 35, 8,
    '[SUM(<' + FR_DATASET + '."Amount">)]', 10, haRight) do
  begin
    DataSetName := FR_DATASET;
    Font.Style := [fsBold];
  end;

  { 页脚带：日期 + 页码 }
  Foot := TfrxPageFooter.Create(Page);
  Foot.CreateUniqueName;
  Foot.Parent := Page;
  Foot.Height := MM(8);
  Cell(Foot, 0, 0, 90, 8, '[Date]', 8, haLeft, False);
  Cell(Foot, 90, 0, 90, 8, '第 [Page#] 页 / 共 [TotalPages#] 页', 8, haRight,
    False);
end;

function EnsureDemoTemplate(const AFile: string; out AError: string): Boolean;
var
  rep: TfrxReport;
begin
  Result := False;
  AError := '';
  if FileExists(AFile) then
    Exit(True);
  rep := TfrxReport.Create(nil);
  try
    try
      BuildDemoTemplate(rep);
      ForceDirectories(ExtractFileDir(AFile));
      rep.SaveToFile(LWFRText(AFile));
      Result := FileExists(AFile);
      if not Result then
        AError := '写模板失败：' + AFile;
    except
      on E: Exception do
        AError := E.ClassName + ': ' + E.Message;
    end;
  finally
    rep.Free;
  end;
end;

end.
