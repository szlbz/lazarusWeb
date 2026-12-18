{ SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwvirtualws
  ------------------------------------------------------------------
  审计 4.6 中3：无头 widgetset 的"虚拟显示器 + 假字体/DC"实现提取到本单元，
  nogui 部署档（lwws.TLWWidgetSet）与 GUI 档工作线程（lwproxyws.TLWVirtualWS）
  共用同一份行为，不再各维护一份约 200 行的重复实现。

  TLWVirtualDisplay  : 纯实现体（屏幕尺寸、字体像素高度、文本测量估算）
  TLWVirtualWSBase   : 继承 TWidgetSet 并把上述方法按 override 转发到 LWVD，
                       GUI 档的 TLWVirtualWS 直接继承它
  LWVD               : 进程单例（初始化段建好，线程安全只读访问；
                       字体像素高度用 threadvar，见 LWVDCurFontPx）
}
unit lwvirtualws;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Types, Graphics, LCLType, InterfaceBase;

type
  TLWVirtualDisplay = class
  public
    ScreenW: Integer;
    ScreenH: Integer;
    constructor Create;
    function EnumDisplayMonitors(hdc: HDC; lprcClip: PRect; lpfnEnum: MonitorEnumProc;
      dwData: LPARAM): LongBool;
    function GetMonitorInfo(hMonitor: HMONITOR; lpmi: PMonitorInfo): Boolean;
    function MonitorFromWindow(hWnd: HWND; dwFlags: DWord): HMONITOR;
    function MonitorFromPoint(pt: TPoint; dwFlags: DWord): HMONITOR;
    function GetDpiForMonitor(hmonitor: HMONITOR; dpiType: TMonitorDpiType;
      out dpiX: UINT; out dpiY: UINT): HRESULT;
    function CreateCompatibleDC(DC: HDC): HDC;
    function DeleteDC(hDC: HDC): Boolean;
    function SelectObject(DC: HDC; GDIObj: HGDIOBJ): HGDIOBJ;
    function CreateFontIndirect(const LogFont: TLogFont): HFONT;
    function CreateFontIndirectEx(const LogFont: TLogFont;
      const LongFontName: string): HFONT;
    function GetTextExtentPoint32(DC: HDC; Str: PChar; Count: Integer;
      var Size: TSize): Boolean;
    function GetTextMetrics(DC: HDC; var TM: TTextMetric): Boolean;
    function GetDeviceCaps(DC: HDC; Index: Integer): Integer;
    function GetDC(hWnd: HWND): HDC;
    function ReleaseDC(hWnd: HWND; hDC: HDC): Integer;
    function SetTextColor(DC: HDC; Color: TColorRef): TColorRef;
    function SetBkColor(DC: HDC; Color: TColorRef): TColorRef;
    function SaveDC(DC: HDC): Integer;
    function RestoreDC(DC: HDC; SavedDC: Integer): Boolean;
    function DCGetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt): TColor;
    procedure DCSetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt; AColor: TColor);
    procedure DCRedraw(CanvasHandle: HDC);
  end;

  { 供 GUI 档工作线程的 TLWVirtualWS 继承：只实现虚拟显示/画布/字体部分，
    App*、定时器、DestroyLCLComponent 等仍由派生类按各自部署档语义实现 }
  TLWVirtualWSBase = class(TWidgetSet)
  public
    constructor Create; override;
    function EnumDisplayMonitors(hdc: HDC; lprcClip: PRect; lpfnEnum: MonitorEnumProc;
      dwData: LPARAM): LongBool; override;
    function GetMonitorInfo(hMonitor: HMONITOR; lpmi: PMonitorInfo): Boolean; override;
    function MonitorFromWindow(hWnd: HWND; dwFlags: DWord): HMONITOR; override;
    function MonitorFromPoint(pt: TPoint; dwFlags: DWord): HMONITOR; override;
    function GetDpiForMonitor(hmonitor: HMONITOR; dpiType: TMonitorDpiType;
      out dpiX: UINT; out dpiY: UINT): HRESULT; override;
    function CreateCompatibleDC(DC: HDC): HDC; override;
    function DeleteDC(hDC: HDC): Boolean; override;
    function SelectObject(DC: HDC; GDIObj: HGDIOBJ): HGDIOBJ; override;
    function CreateFontIndirect(const LogFont: TLogFont): HFONT; override;
    function CreateFontIndirectEx(const LogFont: TLogFont;
      const LongFontName: string): HFONT; override;
    function GetTextExtentPoint32(DC: HDC; Str: PChar; Count: Integer;
      var Size: TSize): Boolean; override;
    function GetTextMetrics(DC: HDC; var TM: TTextMetric): Boolean; override;
    function GetDeviceCaps(DC: HDC; Index: Integer): Integer; override;
    function GetDC(hWnd: HWND): HDC; override;
    function ReleaseDC(hWnd: HWND; hDC: HDC): Integer; override;
    function SetTextColor(DC: HDC; Color: TColorRef): TColorRef; override;
    function SetBkColor(DC: HDC; Color: TColorRef): TColorRef; override;
    function SaveDC(DC: HDC): Integer; override;
    function RestoreDC(DC: HDC; SavedDC: Integer): Boolean; override;
    function DCGetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt): TColor; override;
    procedure DCSetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt; AColor: TColor); override;
    procedure DCRedraw(CanvasHandle: HDC); override;
  end;

{ 进程单例（初始化段已建好） }
function LWVD: TLWVirtualDisplay;

{ 调整虚拟显示器尺寸（默认 1920x1080）。LWSetVirtualScreen 两个部署档都转到这里 }
procedure LWVDSetVirtualScreen(AWidth, AHeight: Integer);

{ 当前线程最近一次"虚拟字体"的像素高度（threadvar；未设置过给 13） }
function LWVDCurFontPx: Integer;

implementation

const
  LW_MONITOR_HANDLE = HMONITOR(1);
  MONITORINFOF_PRIMARY_LW = 1;

var
  GVD: TLWVirtualDisplay = nil;
  GScreenW: Integer = 1920;
  GScreenH: Integer = 1080;

{ 审计 4.6 中5：原为普通全局变量，工作线程并发 CreateFontIndirect 会互相
  覆盖（文本测量取值交错）。改为 threadvar：每个线程只读写自己的那份，
  零初始化由 LWVDCurFontPx 兜底成 13 }
threadvar
  GFontHeightPx: Integer;

function LWVD: TLWVirtualDisplay;
begin
  Result := GVD;
end;

procedure LWVDSetVirtualScreen(AWidth, AHeight: Integer);
begin
  if AWidth > 0 then GScreenW := AWidth;
  if AHeight > 0 then GScreenH := AHeight;
end;

function LWVDCurFontPx: Integer;
begin
  if GFontHeightPx <= 0 then
    Result := 13
  else
    Result := GFontHeightPx;
end;

constructor TLWVirtualDisplay.Create;
begin
  inherited Create;
  ScreenW := 1920;
  ScreenH := 1080;
end;

function TLWVirtualDisplay.EnumDisplayMonitors(hdc: HDC; lprcClip: PRect;
  lpfnEnum: MonitorEnumProc; dwData: LPARAM): LongBool;
var
  r: TRect;
begin
  Result := False;
  if not Assigned(lpfnEnum) then Exit;
  r.Left := 0;
  r.Top := 0;
  r.Right := GScreenW;
  r.Bottom := GScreenH;
  lpfnEnum(LW_MONITOR_HANDLE, 0, @r, dwData);
  Result := True;
end;

function TLWVirtualDisplay.GetMonitorInfo(hMonitor: HMONITOR;
  lpmi: PMonitorInfo): Boolean;
begin
  Result := False;
  if lpmi = nil then Exit;
  FillChar(lpmi^, SizeOf(lpmi^), 0);
  lpmi^.cbSize := SizeOf(lpmi^);
  lpmi^.rcMonitor.Left := 0;
  lpmi^.rcMonitor.Top := 0;
  lpmi^.rcMonitor.Right := GScreenW;
  lpmi^.rcMonitor.Bottom := GScreenH;
  lpmi^.rcWork := lpmi^.rcMonitor;
  lpmi^.dwFlags := MONITORINFOF_PRIMARY_LW;
  Result := True;
end;

function TLWVirtualDisplay.MonitorFromWindow(hWnd: HWND; dwFlags: DWord): HMONITOR;
begin
  Result := LW_MONITOR_HANDLE;
end;

function TLWVirtualDisplay.MonitorFromPoint(pt: TPoint; dwFlags: DWord): HMONITOR;
begin
  Result := LW_MONITOR_HANDLE;
end;

function TLWVirtualDisplay.GetDpiForMonitor(hmonitor: HMONITOR;
  dpiType: TMonitorDpiType; out dpiX: UINT; out dpiY: UINT): HRESULT;
begin
  dpiX := 96;
  dpiY := 96;
  Result := S_OK;
end;

function TLWVirtualDisplay.CreateCompatibleDC(DC: HDC): HDC;
begin
  Result := HDC(1000);
end;

function TLWVirtualDisplay.DeleteDC(hDC: HDC): Boolean;
begin
  Result := True;
end;

function TLWVirtualDisplay.SelectObject(DC: HDC; GDIObj: HGDIOBJ): HGDIOBJ;
begin
  Result := 0;
end;

function TLWVirtualDisplay.CreateFontIndirect(const LogFont: TLogFont): HFONT;
begin
  if LogFont.lfHeight <> 0 then
    GFontHeightPx := Abs(LogFont.lfHeight);
  Result := HFONT(7000);
end;

function TLWVirtualDisplay.CreateFontIndirectEx(const LogFont: TLogFont;
  const LongFontName: string): HFONT;
begin
  if LogFont.lfHeight <> 0 then
    GFontHeightPx := Abs(LogFont.lfHeight);
  Result := HFONT(7001);
end;

function TLWVirtualDisplay.GetTextExtentPoint32(DC: HDC; Str: PChar;
  Count: Integer; var Size: TSize): Boolean;
var
  h: Integer;
begin
  h := LWVDCurFontPx;
  Size.cx := Max(1, Round(Count * h * 0.55));
  Size.cy := Round(h * 1.25) + 3;
  Result := True;
end;

function TLWVirtualDisplay.GetTextMetrics(DC: HDC; var TM: TTextMetric): Boolean;
var
  h: Integer;
begin
  h := LWVDCurFontPx;
  TM.tmHeight := h;
  TM.tmAscent := h - 3;
  TM.tmDescent := 3;
  TM.tmInternalLeading := 2;
  TM.tmExternalLeading := 2;
  TM.tmAveCharWidth := Max(6, Round(h * 0.5));
  TM.tmMaxCharWidth := Max(8, Round(h * 0.9));
  TM.tmWeight := 400;
  TM.tmCharSet := 1;
  TM.tmItalic := 0;
  TM.tmUnderlined := 0;
  TM.tmStruckOut := 0;
  TM.tmPitchAndFamily := $22;
  Result := True;
end;

function TLWVirtualDisplay.GetDeviceCaps(DC: HDC; Index: Integer): Integer;
begin
  { LOGPIXELSX/SY = 88/90，其余给个通用值 }
  case Index of
    88, 90: Result := 96;
    6: Result := GScreenW;    { HORZRES }
    10: Result := GScreenH;   { VERTRES }
  else
    Result := 0;
  end;
end;

function TLWVirtualDisplay.GetDC(hWnd: HWND): HDC;
begin
  Result := HDC(2000);
end;

function TLWVirtualDisplay.ReleaseDC(hWnd: HWND; hDC: HDC): Integer;
begin
  Result := 1;
end;

function TLWVirtualDisplay.SetTextColor(DC: HDC; Color: TColorRef): TColorRef;
begin
  Result := Color;
end;

function TLWVirtualDisplay.SetBkColor(DC: HDC; Color: TColorRef): TColorRef;
begin
  Result := Color;
end;

function TLWVirtualDisplay.SaveDC(DC: HDC): Integer;
begin
  Result := 1;
end;

function TLWVirtualDisplay.RestoreDC(DC: HDC; SavedDC: Integer): Boolean;
begin
  Result := True;
end;

function TLWVirtualDisplay.DCGetPixel(CanvasHandle: HDC; X: LongInt;
  Y: LongInt): TColor;
begin
  Result := clBlack;
end;

procedure TLWVirtualDisplay.DCSetPixel(CanvasHandle: HDC; X: LongInt;
  Y: LongInt; AColor: TColor);
begin
end;

procedure TLWVirtualDisplay.DCRedraw(CanvasHandle: HDC);
begin
end;

{ ---------------- TLWVirtualWSBase：全部转发到 LWVD ---------------- }

constructor TLWVirtualWSBase.Create;
begin
  inherited Create;
end;

function TLWVirtualWSBase.EnumDisplayMonitors(hdc: HDC; lprcClip: PRect;
  lpfnEnum: MonitorEnumProc; dwData: LPARAM): LongBool;
begin
  Result := LWVD.EnumDisplayMonitors(hdc, lprcClip, lpfnEnum, dwData);
end;

function TLWVirtualWSBase.GetMonitorInfo(hMonitor: HMONITOR;
  lpmi: PMonitorInfo): Boolean;
begin
  Result := LWVD.GetMonitorInfo(hMonitor, lpmi);
end;

function TLWVirtualWSBase.MonitorFromWindow(hWnd: HWND; dwFlags: DWord): HMONITOR;
begin
  Result := LWVD.MonitorFromWindow(hWnd, dwFlags);
end;

function TLWVirtualWSBase.MonitorFromPoint(pt: TPoint; dwFlags: DWord): HMONITOR;
begin
  Result := LWVD.MonitorFromPoint(pt, dwFlags);
end;

function TLWVirtualWSBase.GetDpiForMonitor(hmonitor: HMONITOR;
  dpiType: TMonitorDpiType; out dpiX: UINT; out dpiY: UINT): HRESULT;
begin
  Result := LWVD.GetDpiForMonitor(hmonitor, dpiType, dpiX, dpiY);
end;

function TLWVirtualWSBase.CreateCompatibleDC(DC: HDC): HDC;
begin
  Result := LWVD.CreateCompatibleDC(DC);
end;

function TLWVirtualWSBase.DeleteDC(hDC: HDC): Boolean;
begin
  Result := LWVD.DeleteDC(hDC);
end;

function TLWVirtualWSBase.SelectObject(DC: HDC; GDIObj: HGDIOBJ): HGDIOBJ;
begin
  Result := LWVD.SelectObject(DC, GDIObj);
end;

function TLWVirtualWSBase.CreateFontIndirect(const LogFont: TLogFont): HFONT;
begin
  Result := LWVD.CreateFontIndirect(LogFont);
end;

function TLWVirtualWSBase.CreateFontIndirectEx(const LogFont: TLogFont;
  const LongFontName: string): HFONT;
begin
  Result := LWVD.CreateFontIndirectEx(LogFont, LongFontName);
end;

function TLWVirtualWSBase.GetTextExtentPoint32(DC: HDC; Str: PChar;
  Count: Integer; var Size: TSize): Boolean;
begin
  Result := LWVD.GetTextExtentPoint32(DC, Str, Count, Size);
end;

function TLWVirtualWSBase.GetTextMetrics(DC: HDC; var TM: TTextMetric): Boolean;
begin
  Result := LWVD.GetTextMetrics(DC, TM);
end;

function TLWVirtualWSBase.GetDeviceCaps(DC: HDC; Index: Integer): Integer;
begin
  Result := LWVD.GetDeviceCaps(DC, Index);
end;

function TLWVirtualWSBase.GetDC(hWnd: HWND): HDC;
begin
  Result := LWVD.GetDC(hWnd);
end;

function TLWVirtualWSBase.ReleaseDC(hWnd: HWND; hDC: HDC): Integer;
begin
  Result := LWVD.ReleaseDC(hWnd, hDC);
end;

function TLWVirtualWSBase.SetTextColor(DC: HDC; Color: TColorRef): TColorRef;
begin
  Result := LWVD.SetTextColor(DC, Color);
end;

function TLWVirtualWSBase.SetBkColor(DC: HDC; Color: TColorRef): TColorRef;
begin
  Result := LWVD.SetBkColor(DC, Color);
end;

function TLWVirtualWSBase.SaveDC(DC: HDC): Integer;
begin
  Result := LWVD.SaveDC(DC);
end;

function TLWVirtualWSBase.RestoreDC(DC: HDC; SavedDC: Integer): Boolean;
begin
  Result := LWVD.RestoreDC(DC, SavedDC);
end;

function TLWVirtualWSBase.DCGetPixel(CanvasHandle: HDC; X: LongInt;
  Y: LongInt): TColor;
begin
  Result := LWVD.DCGetPixel(CanvasHandle, X, Y);
end;

procedure TLWVirtualWSBase.DCSetPixel(CanvasHandle: HDC; X: LongInt;
  Y: LongInt; AColor: TColor);
begin
  LWVD.DCSetPixel(CanvasHandle, X, Y, AColor);
end;

procedure TLWVirtualWSBase.DCRedraw(CanvasHandle: HDC);
begin
  LWVD.DCRedraw(CanvasHandle);
end;

initialization
  GVD := TLWVirtualDisplay.Create;

finalization
  FreeAndNil(GVD);

end.
