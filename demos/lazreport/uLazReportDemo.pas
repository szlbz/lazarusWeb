{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: uLazReportDemo
  ------------------------------------------------------------------
  LazReport（QF fork）在线报表设计器 demo 的宿主窗体。

  这个 demo 的 LCL 侧只有一条顶栏 —— 设计器本体完全跑在浏览器里
  （src/client/lazreport/designer.html|css|js），所以这里只需要把
  /lw/ajax/lazreport/designer 塞进一个铺满窗口的 iframe：

      TLWHTMLFrame.HTML = '<iframe src="/lw/ajax/lazreport/designer">'

  产物只有一份 .lrf：浏览器里拖出来的版面 -> 保存 -> reports\*.lrf，
  与 QF_LazReport 自带的 lr_desgn 存出来的文件完全同构（Version 31），
  可以直接用桌面版 LazReport 设计器打开，反之亦然。

  「起始报表」下拉框走的是设计器的 ?file= 参数：换一项 -> 换 iframe
  的 URL -> 整页重载并直接打开那份 .lrf。这也顺带示范了"从别的页面
  跳进设计器并指定文件"的用法。
}
unit uLazReportDemo;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, StdCtrls, ExtCtrls,
  lwform, lwweb, lwlazreport;

type
  TLazReportDemoForm = class(TLWForm)
    pnlTop: TPanel;
    lblTitle: TLabel;
    lblSub: TLabel;
    lblFile: TLabel;
    cboFile: TComboBox;
    btnReload: TButton;
    lblDir: TLabel;
    frDes: TLWHTMLFrame;
    procedure FormCreate(Sender: TObject);
    procedure btnReloadClick(Sender: TObject);
  private
    function ReportsDir: string;
    procedure ScanReports;
    { 把设计器页面重新注入 iframe（换 URL 才会真的重载） }
    procedure LoadDesigner;
  public
  end;

implementation

{$R *.lfm}

function UrlEnc(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
  begin
    c := S[i];
    if c in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.', '~'] then
      Result := Result + c
    else
      Result := Result + '%' + IntToHex(Ord(c), 2);
  end;
end;

function TLazReportDemoForm.ReportsDir: string;
begin
  { 与服务端默认一致：<exe>\reports（LWLazReportStart 没传目录时也用它） }
  Result := IncludeTrailingPathDelimiter(
    ExtractFilePath(ExpandFileName(ParamStr(0)))) + 'reports';
end;

procedure TLazReportDemoForm.ScanReports;
var
  sr: TSearchRec;
begin
  cboFile.Items.Clear;
  if FindFirst(ReportsDir + '*.lrf', faAnyFile, sr) = 0 then
  try
    repeat
      if (sr.Attr and faDirectory) = 0 then
        cboFile.Items.Add(ChangeFileExt(sr.Name, '.lrf'));
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
  if cboFile.Items.Count > 0 then
    cboFile.ItemIndex := 0;
  cboFile.Enabled := cboFile.Items.Count > 0;
end;

procedure TLazReportDemoForm.LoadDesigner;
var
  src: string;
  tick: string;
begin
  src := '/lw/ajax/lazreport/designer';
  if cboFile.ItemIndex >= 0 then
    src := src + '?file=' + UrlEnc(cboFile.Items[cboFile.ItemIndex]);

  { 换一个 cache-buster：iframe 只有 URL 变了才会真的重新加载，
    否则点"重新加载"什么都不会发生 }
  tick := IntToStr(GetTickCount64);
  if Pos('?', src) > 1 then
    src := src + '&_=' + tick
  else
    src := src + '?_=' + tick;

  frDes.HTML.Text :=
    '<iframe id="lrdFrame" src="' + src + '" title="LazReport 在线设计器"' +
    ' style="width:100%;height:100%;border:0;display:block;background:#eef1f5">' +
    '</iframe>' + LineEnding +
    { htmlframe 注入的是"一段 HTML"，外层容器高度是 auto —— iframe 写
      height:100% 会退化成 0，必须用脚本量。
      高度按 .lw-win-body 的 clientHeight 减父容器 offsetTop 算，不再只看父容器：
      窗口最大化/还原时，框架要等到下一帧才重排这个 alClient 容器，那一刻读到的
      还是旧高度；iframe 一旦按旧高度写死，之后没有任何事件会再改它，底下就留出
      一条空白带。.lw-win-body 是 flex:1 的定尺元素，任何时候量都准。
      再挂 ResizeObserver：点标题栏的 ⤢ 最大化窗口时浏览器不派发 window.resize。 }
    '<script>(function(){' +
    'var f=document.getElementById("lrdFrame");if(!f)return;' +
    'var p=f.parentElement;if(!p)return;' +
    'var box=p.closest?p.closest("[data-lwid]"):null;if(!box)box=p;' +
    'function fit(){var b=box.closest?box.closest(".lw-win-body"):null;' +
    'var h=b?b.clientHeight-box.offsetTop:0;' +
    'if(h<120)h=window.innerHeight-56;' +
    'if(f.__lh!==h){f.__lh=h;f.style.height=h+"px";p.style.height=h+"px";box.style.height=h+"px";}}' +
    'if(window.__lrdFit)window.removeEventListener("resize",window.__lrdFit);' +
    'window.__lrdFit=fit;window.addEventListener("resize",fit);' +
    'if(window.ResizeObserver){if(window.__lrdRO)window.__lrdRO.disconnect();' +
    'var b0=box.closest?box.closest(".lw-win-body"):null;window.__lrdRO=new ResizeObserver(fit);' +
    'if(b0)window.__lrdRO.observe(b0);window.__lrdRO.observe(box);}' +
    'fit();setTimeout(fit,60);setTimeout(fit,300);})();</script>';
end;

procedure TLazReportDemoForm.FormCreate(Sender: TObject);
begin
  lblDir.Caption := '报表目录：' + ReportsDir;
  ScanReports;
  LoadDesigner;
end;

procedure TLazReportDemoForm.btnReloadClick(Sender: TObject);
begin
  LoadDesigner;
  ShowToast('设计器已重新加载', 'LazReport');
end;

end.
