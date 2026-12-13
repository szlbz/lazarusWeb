program hardwaredemo;

{$mode objfpc}{$H+}
{$IFDEF MSWINDOWS}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, lwapp, uHardwareMain;

begin
  Application.Initialize;
  Application.Title := 'lazarusWeb · 浏览器本地硬件接入';
  TLWApp.Register(THardwareForm);
  TLWApp.Run;
end.
