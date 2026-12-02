program fastreport;

{$mode objfpc}{$H+}
{$IFDEF MSWINDOWS}{$APPTYPE CONSOLE}{$ENDIF}

{ lazarusWeb :: FastReport 报表导出 demo
  运行：fastreport.exe --port=8118   浏览器打开 http://127.0.0.1:8118/

  注意：本 demo 必须用 win32 控件集构建（FastReport 的 PDF 导出要真实画布，
  lazbuild --ws=win32 demos\fastreport\fastreport.lpi）。
  它是 GUI 构建，默认会弹服务端面板；加 --nogui 参数可无面板运行。

  两处"真实 widgetset"要求叠在一起：

  1) 编译期：nogui 控件集没有 Canvas.Handle，连排版后的导出都做不到
     （见 lwfastreport 单元头）。

  2) 运行期：框架 lwproxyws 会把 HTTP 工作线程路由到无头 widgetset ——
     那里的 CreateCompatibleDC 返回假句柄 HDC(1000)，于是 FastReport 导出
     PDF 时 GetFontData 拿到 GDI_ERROR、GetMemory(0) 直接 AV（现象就是页面
     上只剩一句 "Access violation"）。所以这里必须显式打开
     LWProxyUseRealWidgetSet，让工作线程也用真实 widgetset。

     代价与 treedemo 相同：失去框架靠"无头路由"换来的线程隔离。报表这条
     链路本身由 lwfastreport 内部一把全局锁串行（排版 + 导出），单机多会话
     够用；要更高并发就上多进程，别在同一进程里并行导出。 }
uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, lwapp, lwproxyws, uFastReportMain;

begin
  Application.Initialize;
  Application.Title := 'lazarusWeb · FastReport 报表';
  LWProxyUseRealWidgetSet(True);
  TLWApp.Register(TFastReportForm);
  TLWApp.Run;
end.
