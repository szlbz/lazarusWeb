{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwtimer
  ------------------------------------------------------------------
  让标准 LCL TTimer 在 Web（nogui）模式下可用。

  背景：nogui widgetset（TNoGUIWidgetSet）的 CreateTimer 恒返回 0，
  TCustomTimer.UpdateTimer 拿不到句柄就抛 EOutOfResources（NOTES 坑 48）。
  以前业务只能改用 FCL 的 TFPTimer，而且线程里不能碰 LCL 控件。

  为什么不在 TTimer 类名上做文章：LFM 流式加载时 FPC 的 TReader 先在
  窗体类的字段表里按"发布字段的声明类型"解析组件类（FindInFieldTable），
  窗体上写 tmClock: TTimer，读出来的永远是原生 TTimer，
  RegisterClassAlias 根本轮不到。所以只能从根上把 widgetset 的
  CreateTimer / DestroyTimer 做出来。

  做法：
    1. 本单元实现定时器的线程层（LWCreateTimer / LWDestroyTimer）。
       nogui 下由 lwws 的补丁 widgetset（TLWWidgetSet）覆盖的两个方法
       转调过来 —— 那是框架最终装进全局 WidgetSet 的类。于是任何
       TTimer（设计期摆的、代码里 Create 的、LCL 内部自建的）都能启用。
    2. LWCreateTimer 为每个启用的定时器起一条后台线程，按 Interval 调
       TimerProc（即 TCustomTimer.Timer 方法，带回 TTimer 实例）；句柄
       是登记表里的编号，LWDestroyTimer 摘表并通知线程退出（线程自释放）。
    3. 线程从 TTimer 实例沿 Owner 链找到所属窗体，再找到窗体的会话：
       套会话执行锁 + 进程级 LCL 闸门，设好 LWCurrentSession 后调
       TimerProc —— OnTimer 里可以像桌面程序一样直接改 Label.Caption /
       ProgressBar.Position / 数据表。
    4. 回调结束向该会话推一条 type=refresh 的指令，浏览器收到后重取
       组件树刷新界面（长轮询 / WebSocket 两条通道都会带树）。

  限制：
    · 定时器要挂在某个窗体上（Owner 链上有 TCustomForm）且该窗体已加入
      会话才会触发并推送刷新；窗体还没进会话时本轮跳过（没有页面可刷，
      也避开建窗期并发碰 LCL）。
    · 不在任何窗体下的定时器（Application 内建的提示定时器等）仍按间隔
      触发，但只在 LCL 闸门内执行，不锁会话、不推刷新。
    · OnTimer 在后台线程执行：回调应尽快返回，不要在里头弹模态框或做
      长时间阻塞操作（会挡住同会话的请求与其它定时器）。
    · 只有 nogui 构建（LCLnogui）启用；win32 等真实 widgetset 仍由 LCL
      原生定时器驱动，接口函数退化为空实现。
}
unit lwtimer;

{$mode objfpc}{$H+}

interface

uses
  InterfaceBase, WSReferences;

{ 由 lwws 的 nogui 补丁 widgetset（TLWWidgetSet）转调。
  Interval 单位毫秒；TimerProc 即 TCustomTimer.Timer 方法。
  非 nogui 构建里分别返回 0 / False（不做事）。 }
function LWCreateTimer(Interval: integer; TimerProc: TWSTimerProc): TLCLHandle;
function LWDestroyTimer(TimerHandle: TLCLHandle): boolean;

implementation

{$IFDEF LCLnogui}

uses
  Classes, SysUtils, SyncObjs, Forms, Controls, lwbase, lwsession, lwrlog;

type
  TLWTimerThread = class;

  PTimerRec = ^TTimerRec;
  TTimerRec = record
    Handle: TLCLHandle;
    Thread: TLWTimerThread;
  end;

  { 一个启用的定时器对应一条线程；停用 / 改间隔时 LWDestroyTimer 摘表并
    置 Terminated，线程在检查点退出后自行释放（FreeOnTerminate） }
  TLWTimerThread = class(TThread)
  private
    FInterval: Cardinal;
    FProc: TWSTimerProc;
    FForm: TCustomForm;
    FFormName: string;
    FWake: TEvent;
    FLock: TCriticalSection;
    procedure FireOnce;
  protected
    procedure Execute; override;
  public
    constructor Create(AInterval: Cardinal; const AProc: TWSTimerProc;
      AForm: TCustomForm);
    destructor Destroy; override;
    procedure StopNow;
  end;

var
  GTimerLock: TCriticalSection = nil;
  GTimerRecs: TList = nil;
  GNextTimerHandle: TLCLHandle = 1;

{ ---------------- TLWTimerThread ---------------- }

constructor TLWTimerThread.Create(AInterval: Cardinal; const AProc: TWSTimerProc;
  AForm: TCustomForm);
begin
  inherited Create(True);
  FreeOnTerminate := True;
  FInterval := AInterval;
  FProc := AProc;
  FForm := AForm;
  if AForm <> nil then
    FFormName := AForm.Name;
  FWake := TEvent.Create(nil, False, False, '');
  FLock := TCriticalSection.Create;
end;

destructor TLWTimerThread.Destroy;
begin
  { 与 StopNow 互斥：StopNow 持有 FLock 时 FWake 一定还活着 }
  if FLock <> nil then
  begin
    FLock.Enter;
    try
      FreeAndNil(FWake);
    finally
      FLock.Leave;
    end;
    FreeAndNil(FLock);
  end
  else
    FreeAndNil(FWake);
  inherited Destroy;
end;

procedure TLWTimerThread.StopNow;
begin
  { 先置 Terminated 再唤醒：线程看到 Terminated 就退出，期间不会再多
    触发一次回调；FLock 防止与析构里的 FWake.Free 撞车 }
  FLock.Enter;
  try
    Terminate;
    if FWake <> nil then
      FWake.SetEvent;
  finally
    FLock.Leave;
  end;
end;

{ 触发一次：在所属会话的执行锁 + LCL 闸门内调 TimerProc，成功后推刷新 }
procedure TLWTimerThread.FireOnce;
var
  s: TLWSession;
  ran: Boolean;
  prevSess: TLWSessionBase;
begin
  if not Assigned(FProc) then Exit;
  if FForm = nil then
  begin
    { 不属于任何窗体（Application 内建的定时器等）：只套 LCL 闸门触发 }
    if Terminated then Exit;
    LWLCLEnter;
    try
      if Terminated then Exit;
      try
        FProc();
      except
        on E: Exception do
          LWLog('[timer] OnTimer 抛异常: ' + E.ClassName + ': ' + E.Message);
      end;
    finally
      LWLCLLeave;
    end;
    Exit;
  end;

  { 窗体还没挂到会话（建窗途中 / 本次未进任何会话）：跳过本次。
    没有会话既没有页面可刷新，也避开建窗期并发碰 LCL }
  s := LWAcquireSessionByForm(FForm);
  if s = nil then Exit;
  ran := False;
  try
    s.LockExec;
    try
      if Terminated then Exit;
      LWLCLEnter;
      try
        if Terminated then Exit;
        prevSess := LWCurrentSession;
        LWCurrentSession := s;
        try
          ran := True;
          try
            FProc();
          except
            on E: Exception do
              LWLog('[timer] OnTimer 抛异常（' + FFormName + '）: ' +
                E.ClassName + ': ' + E.Message);
          end;
        finally
          LWCurrentSession := prevSess;
        end;
      finally
        LWLCLLeave;
      end;
    finally
      s.UnlockExec;
    end;
    { 即使回调里把定时器停掉 / 释放了，也要把这次改动刷到页面；
      ran=True 说明已经进入过回调，树可能有变化 }
    if ran then
      s.SessionPushCommand('{"type":"refresh"}');
  finally
    LWSessionReleaseHold(s);
  end;
end;

procedure TLWTimerThread.Execute;
var
  nextDue, nowT: QWord;
  waitMs: Int64;
  w: TWaitResult;
begin
  nextDue := GetTickCount64 + FInterval;
  while not Terminated do
  begin
    repeat
      nowT := GetTickCount64;
      if nowT >= nextDue then Break;
      waitMs := Int64(nextDue - nowT);
      { 小步等待：停用 / 改间隔后最多 100ms 内就能退出 }
      if waitMs > 100 then waitMs := 100;
      w := FWake.WaitFor(waitMs);
      if Terminated then Exit;
    until (w = wrSignaled) or (GetTickCount64 >= nextDue);
    if Terminated then Exit;
    FireOnce;
    if Terminated then Exit;
    nowT := GetTickCount64;
    Inc(nextDue, FInterval);
    { 回调耗时超过间隔：跳过已经错过的节拍，下一拍从现在起算，不补发 }
    if nextDue <= nowT then
      nextDue := nowT + FInterval;
  end;
end;

{ ---------------- 对外实现（由 lwws 的 TLWWidgetSet 转调） ---------------- }

function LWCreateTimer(Interval: integer; TimerProc: TWSTimerProc): TLCLHandle;
var
  th: TLWTimerThread;
  form: TCustomForm;
  c: TComponent;
  obj: TObject;
  rec: PTimerRec;
begin
  Result := 0;
  if (Interval <= 0) or not Assigned(TimerProc) then Exit;
  { TimerProc 是 TTimer 的 Timer 方法：TMethod.Data 就是那个 TTimer 实例 }
  obj := TObject(TMethod(TimerProc).Data);
  form := nil;
  if obj is TComponent then
  begin
    c := TComponent(obj);
    while c <> nil do
    begin
      if c is TCustomForm then
      begin
        form := TCustomForm(c);
        Break;
      end;
      c := c.Owner;
    end;
  end;
  th := TLWTimerThread.Create(Cardinal(Interval), TimerProc, form);
  New(rec);
  rec^.Thread := th;
  GTimerLock.Enter;
  try
    rec^.Handle := GNextTimerHandle;
    Inc(GNextTimerHandle);
    Result := rec^.Handle;
    GTimerRecs.Add(rec);
  finally
    GTimerLock.Leave;
  end;
  th.Start;
end;

function LWDestroyTimer(TimerHandle: TLCLHandle): boolean;
var
  i: Integer;
  rec: PTimerRec;
  th: TLWTimerThread;
begin
  Result := False;
  if TimerHandle = 0 then Exit;
  th := nil;
  GTimerLock.Enter;
  try
    for i := 0 to GTimerRecs.Count - 1 do
    begin
      rec := PTimerRec(GTimerRecs[i]);
      if rec^.Handle = TimerHandle then
      begin
        th := rec^.Thread;
        Dispose(rec);
        GTimerRecs.Delete(i);
        Break;
      end;
    end;
  finally
    GTimerLock.Leave;
  end;
  if th <> nil then
  begin
    th.StopNow;
    Result := True;
  end;
end;

{ 进程退出 / 单元卸载：通知所有定时器线程退出并清表 }
procedure ShutdownTimers;
var
  rec: PTimerRec;
begin
  if GTimerRecs = nil then Exit;
  GTimerLock.Enter;
  try
    while GTimerRecs.Count > 0 do
    begin
      rec := PTimerRec(GTimerRecs[0]);
      if rec^.Thread <> nil then
        rec^.Thread.StopNow;
      Dispose(rec);
      GTimerRecs.Delete(0);
    end;
  finally
    GTimerLock.Leave;
  end;
  FreeAndNil(GTimerRecs);
end;

{$ELSE}

function LWCreateTimer(Interval: integer; TimerProc: TWSTimerProc): TLCLHandle;
begin
  Result := 0;
end;

function LWDestroyTimer(TimerHandle: TLCLHandle): boolean;
begin
  Result := False;
end;

{$ENDIF}

initialization
  {$IFDEF LCLnogui}
  GTimerLock := TCriticalSection.Create;
  GTimerRecs := TList.Create;
  {$ENDIF}
  ;

finalization
  {$IFDEF LCLnogui}
  ShutdownTimers;
  FreeAndNil(GTimerLock);
  {$ENDIF}
  ;
end.
