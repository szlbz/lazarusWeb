{
  lazarusWeb :: demos/datetimer · uDateTimeMain
  ------------------------------------------------------------------
  日期时间控件 + 服务端定时器演示：

    TDateEdit           原生 <input type="date">，ISO 串回传写回 Date
    TDateTimePicker     按 Kind（dtkDate / dtkTime / dtkDateTime）渲染成
                        原生 date / time / datetime-local（lwdatetime 登记）
    TTimer             标准 LCL TTimer：nogui 下 lwtimer 补齐了 widgetset
                        的定时器实现，每秒触发 OnTimer，回调里改 Label，
                        回调返回后服务端推 refresh 指令让浏览器重取组件树 ——
                        页面不需要做任何轮询代码

  说明：TDateTimePicker 来自 DateTimeCtrls 包（lpi 已带依赖），
  lpr 的 uses 里有 lwdatetime，它负责登记 datetimeedit 的 kind 与值回写。
  tmClock 就是标准 TTimer（lfm 里写 TTimer），业务代码照桌面写法直接用。
}
unit uDateTimeMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, EditBtn,
  DateTimePicker, lwform;

type
  TDateTimeForm = class(TLWForm)
    lblTitle: TLabel;
    gbDate: TGroupBox;
    lblDeCap: TLabel;
    deDate: TDateEdit;
    lblDeVal: TLabel;
    lblDtpDCap: TLabel;
    dtpDate: TDateTimePicker;
    lblDtpDVal: TLabel;
    lblDtpTCap: TLabel;
    dtpTime: TDateTimePicker;
    lblDtpTVal: TLabel;
    lblDtpDtCap: TLabel;
    dtpDateTime: TDateTimePicker;
    lblDtpDtVal: TLabel;
    gbTimer: TGroupBox;
    lblClockCap: TLabel;
    lblClock: TLabel;
    lblTicksCap: TLabel;
    lblTicks: TLabel;
    btnToggle: TButton;
    btnReset: TButton;
    lblTimerNote: TLabel;
    tmClock: TTimer;
    gbLog: TGroupBox;
    mmoLog: TMemo;
    procedure FormCreate(Sender: TObject);
    procedure deDateChange(Sender: TObject);
    procedure dtpDateChange(Sender: TObject);
    procedure dtpTimeChange(Sender: TObject);
    procedure dtpDateTimeChange(Sender: TObject);
    procedure tmClockTimer(Sender: TObject);
    procedure btnToggleClick(Sender: TObject);
    procedure btnResetClick(Sender: TObject);
  private
    FTicks: Integer;
    procedure AddLog(const S: string);
    procedure UpdateClockLabels;
    procedure SyncToggleCaption;
  end;

implementation

{$R *.lfm}

procedure TDateTimeForm.AddLog(const S: string);
begin
  mmoLog.Lines.Add(FormatDateTime('hh:nn:ss ', Now) + S);
  while mmoLog.Lines.Count > 200 do
    mmoLog.Lines.Delete(0);
end;

procedure TDateTimeForm.UpdateClockLabels;
begin
  lblClock.Caption := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
  lblTicks.Caption := IntToStr(FTicks);
end;

procedure TDateTimeForm.SyncToggleCaption;
begin
  if tmClock.Enabled then
    btnToggle.Caption := '暂停时钟'
  else
    btnToggle.Caption := '继续时钟';
end;

procedure TDateTimeForm.FormCreate(Sender: TObject);
begin
  deDate.Date := Date;
  dtpDate.Date := Date;
  dtpTime.Time := Time;
  dtpDateTime.DateTime := Now;
  lblDeVal.Caption := FormatDateTime('yyyy-mm-dd', deDate.Date);
  lblDtpDVal.Caption := FormatDateTime('yyyy-mm-dd', dtpDate.Date);
  lblDtpTVal.Caption := FormatDateTime('hh:nn:ss', dtpTime.Time);
  lblDtpDtVal.Caption := FormatDateTime('yyyy-mm-dd hh:nn:ss', dtpDateTime.DateTime);
  FTicks := 0;
  UpdateClockLabels;
  tmClock.Interval := 1000;
  tmClock.Enabled := True;
  SyncToggleCaption;
  AddLog('窗体就绪：改日期/时间看右侧回显，或等一秒看服务端时钟自动刷新。');
end;

procedure TDateTimeForm.deDateChange(Sender: TObject);
begin
  lblDeVal.Caption := FormatDateTime('yyyy-mm-dd', deDate.Date);
  AddLog('TDateEdit 变更：' + lblDeVal.Caption);
end;

procedure TDateTimeForm.dtpDateChange(Sender: TObject);
begin
  lblDtpDVal.Caption := FormatDateTime('yyyy-mm-dd', dtpDate.Date);
  AddLog('TDateTimePicker(date) 变更：' + lblDtpDVal.Caption);
end;

procedure TDateTimeForm.dtpTimeChange(Sender: TObject);
begin
  lblDtpTVal.Caption := FormatDateTime('hh:nn:ss', dtpTime.Time);
  AddLog('TDateTimePicker(time) 变更：' + lblDtpTVal.Caption);
end;

procedure TDateTimeForm.dtpDateTimeChange(Sender: TObject);
begin
  lblDtpDtVal.Caption := FormatDateTime('yyyy-mm-dd hh:nn:ss', dtpDateTime.DateTime);
  AddLog('TDateTimePicker(datetime) 变更：' + lblDtpDtVal.Caption);
end;

{ TTimer.OnTimer：服务端后台线程按会话锁调用，直接改控件属性即可，
  回调返回后 lwtimer 自动推 refresh 指令让浏览器重画 }
procedure TDateTimeForm.tmClockTimer(Sender: TObject);
begin
  Inc(FTicks);
  UpdateClockLabels;
end;

procedure TDateTimeForm.btnToggleClick(Sender: TObject);
begin
  tmClock.Enabled := not tmClock.Enabled;
  SyncToggleCaption;
  AddLog('TTimer：' + btnToggle.Caption);
end;

procedure TDateTimeForm.btnResetClick(Sender: TObject);
begin
  FTicks := 0;
  UpdateClockLabels;
  AddLog('TTimer：计数清零');
end;

end.
