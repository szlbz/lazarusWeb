program datetimer;

{$mode objfpc}{$H+}
{$IFDEF MSWINDOWS}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, lwapp, lwdatetime, uDateTimeMain;

begin
  Application.Initialize;
  Application.Title := 'lazarusWeb · 日期时间控件与 TTimer';
  TLWApp.Register(TDateTimeForm);
  TLWApp.Run;
end.
