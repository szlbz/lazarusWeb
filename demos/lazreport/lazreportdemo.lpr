program lazreportdemo;

{$mode objfpc}{$H+}
{$IFDEF MSWINDOWS}{$APPTYPE CONSOLE}{$ENDIF}

{ lazarusWeb :: LazReport 在线报表设计器 demo
  运行：lazreportdemo.exe --port=8120   浏览器打开 http://127.0.0.1:8120/

  本 demo 必须用宿主平台的真实控件集构建（Windows win32 / Linux gtk2 /
  macOS cocoa；不能用 nogui）：
      Windows:  build.bat lazreport
      其他平台: ./build.sh lazreport
      或        lazbuild -B demos/lazreport/lazreportdemo.lpi

  理由与 fastreport demo 完全一样，两条叠在一起：

  1) 编译期：LazReport 的排版要量字（GDI / GTK 的 GetTextExtent）、PDF 导出
     （addons\lrFclPDFExport -> fcl-pdf）要真画布；nogui 控件集连
     PrintersDlgs 都缺（printers 单元只有真实控件集目录里有 printersdlgs）。
     .lpi 不写死 LCLWidgetType（由 lazbuild 取宿主平台默认），并显式依赖
     Printer4Lazarus。

  2) 运行期：框架默认把 HTTP 工作线程路由到无头 widgetset，那里的
     CreateCompatibleDC 返回假句柄 HDC(1000)，字体会量成 0 宽、
     TfrEMFPages.Draw 画出一片空白。所以必须
     LWProxyUseRealWidgetSet(True)，让工作线程也用真实 widgetset。

     代价与 treedemo/fastreport 相同：失去"无头路由"给的线程隔离。
     报表链路本身由 lwlazreport 内部一把全局锁（GLR）串行 ——
     LazReport 的 CurReport / frVariables / 字体缓存都是进程级全局状态，
     并行排版一定互相踩。单机多会话够用；要更高并发就多开进程。 }
uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, lwapp, lwproxyws, lwlazreport,
  uLazReportDemo, uLazReportDemoData;

var
  DemoData: TLazReportDemoData;

begin
  Application.Initialize;
  Application.Title := 'lazarusWeb · LazReport 在线设计器';
  LWProxyUseRealWidgetSet(True);

  { 数据提供者：必须在 Run 之前挂上 —— 服务端每次预览/导出都从这里要数据集。
    不需要数据也行（LWLazReportData 保持 nil），那样设计器只能画静态版面，
    数据带（Master Data）预览时为空。 }
  DemoData := TLazReportDemoData.Create;
  LWLazReportData := DemoData;

  { 注册九个端点：designer / asset / files / new / open / save / preview /
    pdf / data。目录不传就是 <exe>\reports。 }
  LWLazReportStart();

  TLWApp.Register(TLazReportDemoForm);
  TLWApp.Run;

  { Run 返回后工作线程都停了，再收数据提供者 }
  LWLazReportData := nil;
  DemoData.Free;
end.
