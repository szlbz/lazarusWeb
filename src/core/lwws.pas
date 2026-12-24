{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwws
  ------------------------------------------------------------------
  nogui widgetset 补丁。

  发现的问题（实测）：LCL 的 TCustomForm.AfterConstruction 里有一句
      MonPPI := Monitor.PixelsPerInch;
  而 nogui widgetset 的 EnumDisplayMonitors 直接返回 False，
  于是屏幕上一个显示器都没有，Monitor 为 nil —— 只要创建 TForm 必崩。

  这个单元给 TNoGUIWidgetSet 补一个"虚拟显示器"（默认 1920x1080 @96DPI），
  让 TForm 能够正常构造。服务端本来也不需要真实显示器。
  如果以后要支持"按客户端分辨率自适应"，改这里的常量即可。

  ------------------------------------------------------------------
  为什么整段补丁要用 LCLnogui 条件编译（$IFDEF）包起来：

  noguiint 是 LCL 内部的 widgetset 单元，只在 LCL 按 nogui 编译时才有 .ppu，
  而且 lcl.lpk 里它的 AddToUsesPkgSection = False（即包编辑器里 "Use Unit"
  一栏没有勾），所以 LCL 不会把这个目录传给依赖它的包。于是在别的 widgetset
  下编译本包（典型场景：在 IDE 里直接编译，IDE 自己是 win32）就会报
      lwws.pas(31,3) Error: Can't find unit noguiint used by lwws
      ... Enable flag "Use Unit" of unit noguiint in package LCL

  正确的做法不是去改 LCL 的包（那会让 IDE 自带包被视为已修改，风险很大），
  而是让本单元在非 nogui 下退化成空实现 —— 真实 widgetset 本来就有完整的
  显示器 / 画布实现，压根不需要这套补丁。

  ------------------------------------------------------------------
  审计 4.6 中3：虚拟显示器 / 假字体 / 假 DC 的实现已统一抽到 lwvirtualws
  （TLWVirtualDisplay + 单例 LWVD）。本单元的 TLWWidgetSet 与 GUI 档
  lwproxyws.TLWVirtualWS 都转发到同一份实现，不再各维护一份约 200 行的
  重复代码；两档行为（显示器尺寸、文本测量估算、DC 句柄）保持一致。
}
unit lwws;

{$mode objfpc}{$H+}

interface

{ 安装补丁 widgetset；必须在 Application.Initialize 之后、创建任何窗体之前调用 }
procedure LWInstallWidgetSet;

{ 调整虚拟显示器尺寸（默认 1920x1080） }
procedure LWSetVirtualScreen(AWidth, AHeight: Integer);

implementation

{ LCLnogui 由 lazbuild --ws=nogui（以及 IDE 的 nogui 构建模式）自动下发 }

{$IFDEF LCLnogui}

uses
  Classes, SysUtils, Math, Types, Graphics, GraphType, LCLType, InterfaceBase, Forms,
  noguiint, Menus, WSMenus, WSLCLClasses, lwtimer, lwvirtualws;

type
  TLWWidgetSet = class(TNoGUIWidgetSet)
  public
    function EnumDisplayMonitors(hdc: HDC; lprcClip: PRect; lpfnEnum: MonitorEnumProc;
      dwData: LPARAM): LongBool; override;
    function GetMonitorInfo(hMonitor: HMONITOR; lpmi: PMonitorInfo): Boolean; override;
    function MonitorFromWindow(hWnd: HWND; dwFlags: DWord): HMONITOR; override;
    function MonitorFromPoint(pt: TPoint; dwFlags: DWord): HMONITOR; override;
    function GetDpiForMonitor(hmonitor: HMONITOR; dpiType: TMonitorDpiType;
      out dpiX: UINT; out dpiY: UINT): HRESULT; override;

    { ---- 虚拟画布：nogui 没有任何 GDI 实现，网格等控件创建时要量字高 ---- }
    function CreateCompatibleDC(DC: HDC): HDC; override;
    function DeleteDC(hDC: HDC): Boolean; override;
    function SelectObject(DC: HDC; GDIObj: HGDIOBJ): HGDIOBJ; override;
    function CreateFontIndirect(const LogFont: TLogFont): HFONT; override;
    function CreateFontIndirectEx(const LogFont: TLogFont; const LongFontName: string): HFONT; override;
    function GetTextExtentPoint32(DC: HDC; Str: PChar; Count: Integer; var Size: TSize): Boolean; override;
    function GetTextMetrics(DC: HDC; var TM: TTextMetric): Boolean; override;
    function GetDeviceCaps(DC: HDC; Index: Integer): Integer; override;
    { 控件画布的 DC 全部用假句柄顶上，让 TStringGrid 等控件可以完成
      创建期的文本测量（不真正绘制） }
    function GetDC(hWnd: HWND): HDC; override;
    function ReleaseDC(hWnd: HWND; hDC: HDC): Integer; override;
    function SetTextColor(DC: HDC; Color: TColorRef): TColorRef; override;
    function SetBkColor(DC: HDC; Color: TColorRef): TColorRef; override;
    function SaveDC(DC: HDC): Integer; override;
    function RestoreDC(DC: HDC; SavedDC: Integer): Boolean; override;
    { nogui 里这三个还是抽象的：所有就剩它们没实现，构造 TLWWidgetSet 时会
      提示 "constructing class with abstract methods"，一旦被调用直接崩。
      服务端不绘制，给空实现即可 }
    function DCGetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt): TColor; override;
    procedure DCSetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt; AColor: TColor); override;
    procedure DCRedraw(CanvasHandle: HDC); override;
    { 定时器：转给 lwtimer 的线程实现，标准 TTimer 在 nogui 下可用 }
    function CreateTimer(Interval: integer; TimerProc: TWSTimerProc): TLCLHandle; override;
    function DestroyTimer(TimerHandle: TLCLHandle): boolean; override;
    { 虚拟位图：nogui 没有 GDI 位图，TBitBtn/TSpeedButton 带 Glyph、TImageList
      会走 RawImage 链。转发到 lwvirtualws 的内存位图实现 }
    function DeleteObject(GDIObject: HGDIOBJ): Boolean; override;
    function RawImage_CreateBitmaps(const ARawImage: TRawImage;
      out ABitmap, AMask: HBitmap; ASkipMask: Boolean): Boolean; override;
    function RawImage_DescriptionFromBitmap(ABitmap: HBITMAP;
      out ADesc: TRawImageDescription): Boolean; override;
    function RawImage_DescriptionFromDevice(ADC: HDC;
      out ADesc: TRawImageDescription): Boolean; override;
    function RawImage_FromBitmap(out ARawImage: TRawImage;
      ABitmap, AMask: HBITMAP; ARect: PRect): Boolean; override;
    function CreateBitmap(Width, Height: Integer; Planes, BitCount: Longint;
      BitmapBits: Pointer): HBITMAP; override;
    function CreateCompatibleBitmap(DC: HDC; Width, Height: Integer): HBITMAP; override;
  end;

var
  GInstalled: Boolean = False;

{ ---- 虚拟显示/画布/字体：统一转发到 lwvirtualws.TLWVirtualDisplay ---- }

function TLWWidgetSet.EnumDisplayMonitors(hdc: HDC; lprcClip: PRect;
  lpfnEnum: MonitorEnumProc; dwData: LPARAM): LongBool;
begin
  Result := LWVD.EnumDisplayMonitors(hdc, lprcClip, lpfnEnum, dwData);
end;

function TLWWidgetSet.GetMonitorInfo(hMonitor: HMONITOR; lpmi: PMonitorInfo): Boolean;
begin
  Result := LWVD.GetMonitorInfo(hMonitor, lpmi);
end;

function TLWWidgetSet.MonitorFromWindow(hWnd: HWND; dwFlags: DWord): HMONITOR;
begin
  Result := LWVD.MonitorFromWindow(hWnd, dwFlags);
end;

function TLWWidgetSet.MonitorFromPoint(pt: TPoint; dwFlags: DWord): HMONITOR;
begin
  Result := LWVD.MonitorFromPoint(pt, dwFlags);
end;

function TLWWidgetSet.GetDpiForMonitor(hmonitor: HMONITOR; dpiType: TMonitorDpiType;
  out dpiX: UINT; out dpiY: UINT): HRESULT;
begin
  Result := LWVD.GetDpiForMonitor(hmonitor, dpiType, dpiX, dpiY);
end;

function TLWWidgetSet.CreateCompatibleDC(DC: HDC): HDC;
begin
  Result := LWVD.CreateCompatibleDC(DC);
end;

function TLWWidgetSet.DeleteDC(hDC: HDC): Boolean;
begin
  Result := LWVD.DeleteDC(hDC);
end;

function TLWWidgetSet.SelectObject(DC: HDC; GDIObj: HGDIOBJ): HGDIOBJ;
begin
  Result := LWVD.SelectObject(DC, GDIObj);
end;

function TLWWidgetSet.CreateFontIndirect(const LogFont: TLogFont): HFONT;
begin
  Result := LWVD.CreateFontIndirect(LogFont);
end;

function TLWWidgetSet.CreateFontIndirectEx(const LogFont: TLogFont;
  const LongFontName: string): HFONT;
begin
  Result := LWVD.CreateFontIndirectEx(LogFont, LongFontName);
end;

function TLWWidgetSet.GetTextExtentPoint32(DC: HDC; Str: PChar; Count: Integer;
  var Size: TSize): Boolean;
begin
  Result := LWVD.GetTextExtentPoint32(DC, Str, Count, Size);
end;

function TLWWidgetSet.GetTextMetrics(DC: HDC; var TM: TTextMetric): Boolean;
begin
  Result := LWVD.GetTextMetrics(DC, TM);
end;

function TLWWidgetSet.GetDeviceCaps(DC: HDC; Index: Integer): Integer;
begin
  Result := LWVD.GetDeviceCaps(DC, Index);
end;

function TLWWidgetSet.GetDC(hWnd: HWND): HDC;
begin
  Result := LWVD.GetDC(hWnd);
end;

function TLWWidgetSet.ReleaseDC(hWnd: HWND; hDC: HDC): Integer;
begin
  Result := LWVD.ReleaseDC(hWnd, hDC);
end;

function TLWWidgetSet.SetTextColor(DC: HDC; Color: TColorRef): TColorRef;
begin
  Result := LWVD.SetTextColor(DC, Color);
end;

function TLWWidgetSet.SetBkColor(DC: HDC; Color: TColorRef): TColorRef;
begin
  Result := LWVD.SetBkColor(DC, Color);
end;

function TLWWidgetSet.SaveDC(DC: HDC): Integer;
begin
  Result := LWVD.SaveDC(DC);
end;

function TLWWidgetSet.RestoreDC(DC: HDC; SavedDC: Integer): Boolean;
begin
  Result := LWVD.RestoreDC(DC, SavedDC);
end;

function TLWWidgetSet.DCGetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt): TColor;
begin
  Result := LWVD.DCGetPixel(CanvasHandle, X, Y);
end;

procedure TLWWidgetSet.DCSetPixel(CanvasHandle: HDC; X: LongInt; Y: LongInt;
  AColor: TColor);
begin
  LWVD.DCSetPixel(CanvasHandle, X, Y, AColor);
end;

procedure TLWWidgetSet.DCRedraw(CanvasHandle: HDC);
begin
  LWVD.DCRedraw(CanvasHandle);
end;

function TLWWidgetSet.CreateTimer(Interval: integer; TimerProc: TWSTimerProc): TLCLHandle;
begin
  Result := LWCreateTimer(Interval, TimerProc);
end;

function TLWWidgetSet.DestroyTimer(TimerHandle: TLCLHandle): boolean;
begin
  Result := LWDestroyTimer(TimerHandle);
end;

function TLWWidgetSet.DeleteObject(GDIObject: HGDIOBJ): Boolean;
begin
  Result := LWVD.DeleteObject(GDIObject);
end;

function TLWWidgetSet.RawImage_CreateBitmaps(const ARawImage: TRawImage;
  out ABitmap, AMask: HBitmap; ASkipMask: Boolean): Boolean;
begin
  Result := LWVD.RawImage_CreateBitmaps(ARawImage, ABitmap, AMask, ASkipMask);
end;

function TLWWidgetSet.RawImage_DescriptionFromBitmap(ABitmap: HBITMAP;
  out ADesc: TRawImageDescription): Boolean;
begin
  Result := LWVD.RawImage_DescriptionFromBitmap(ABitmap, ADesc);
end;

function TLWWidgetSet.RawImage_DescriptionFromDevice(ADC: HDC;
  out ADesc: TRawImageDescription): Boolean;
begin
  Result := LWVD.RawImage_DescriptionFromDevice(ADC, ADesc);
end;

function TLWWidgetSet.RawImage_FromBitmap(out ARawImage: TRawImage;
  ABitmap, AMask: HBITMAP; ARect: PRect): Boolean;
begin
  Result := LWVD.RawImage_FromBitmap(ARawImage, ABitmap, AMask, ARect);
end;

function TLWWidgetSet.CreateBitmap(Width, Height: Integer;
  Planes, BitCount: Longint; BitmapBits: Pointer): HBITMAP;
begin
  Result := LWVD.CreateBitmap(Width, Height, Planes, BitCount, BitmapBits);
end;

function TLWWidgetSet.CreateCompatibleBitmap(DC: HDC;
  Width, Height: Integer): HBITMAP;
begin
  Result := LWVD.CreateCompatibleBitmap(DC, Width, Height);
end;

procedure LWSetVirtualScreen(AWidth, AHeight: Integer);
begin
  LWVDSetVirtualScreen(AWidth, AHeight);
end;

procedure LWInstallWidgetSet;
var
  ws: TWidgetSet;
begin
  if GInstalled then Exit;
  GInstalled := True;
  { 旧实例不释放：interfaces 单元内部可能仍持有引用，泄漏一个对象无妨 }
  ws := TLWWidgetSet.Create;
  WidgetSet := ws;
  if Screen <> nil then
    Screen.UpdateMonitors;

  { 第二个坑：TCustomForm.CreateNew 里
        case Application.DoubleBuffered of
          adbDefault: FDoubleBuffered := TWSCustomFormClass(WidgetSetClass).GetDefaultDoubleBuffered;
     nogui 的 widgetset 实例不是 TWSCustomForm 的后代，这个类型转换会崩，
     adbDefault 正是默认值。显式关掉双缓冲即可绕过（服务端根本不绘制） }
  Application.DoubleBuffered := adbFalse;

  { 第三个坑：菜单。nogui 的 RegisterMainMenu 等直接 return False，
     菜单相关的 WS 类根本没注册，于是
        TMenu.CreateHandle: FItems.Handle := TWSMenuClass(WidgetSetClass).CreateHandle(Self)
     里的 WidgetSetClass 是 nil，硬转型后调用类方法 -> AV。
     LCL 自带的 TWSMenu/TWSMenuItem/TWSMainMenu/TWSPopupMenu 全是空实现，
     注册上去只为占位，浏览器端的菜单由 lw.js 用 Ext.menu.Menu 渲染。 }
  RegisterWSComponent(TMenuItem, TWSMenuItem);
  RegisterWSComponent(TMenu, TWSMenu);
  RegisterWSComponent(TMainMenu, TWSMainMenu);
  RegisterWSComponent(TPopupMenu, TWSPopupMenu);
end;

{$ELSE}

{ ---------------------------------------------------------------- }
{ 非 nogui widgetset（win32 / gtk2 / qt5 ...）：装"按线程路由"代理。 }
{ ---------------------------------------------------------------- }
{ 面板窗体（主线程创建）走真实 widgetset，正常显示；
  会话窗体（HTTP 工作线程创建）走无头实现，行为与 nogui 部署档完全一致。
  真实 widgetset 不是线程安全的（NOTES 坑 19），而本框架所有控件操作
  都发生在工作线程里 —— 不隔离就必然堆损坏（gtk2 下打开网站即闪退）。 }

uses
  lwproxyws, lwvirtualws;

procedure LWSetVirtualScreen(AWidth, AHeight: Integer);
begin
  { 审计 4.6 中3 顺带修正：GUI 档以前只改本单元自己的两个变量，代理
    widgetset 的虚拟显示器尺寸读的是另一份副本（改了不生效）；现在两档
    共用 lwvirtualws 的同一份状态 }
  LWVDSetVirtualScreen(AWidth, AHeight);
end;

procedure LWInstallWidgetSet;
begin
  LWInstallProxyWidgetSet;
end;

{$ENDIF}

end.
