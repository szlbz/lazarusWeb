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
  Classes, SysUtils, Math, Types, Graphics, GraphType, LCLType, InterfaceBase;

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
    { 虚拟位图：给 nogui / GUI 工作线程补上 RawImage 链，
      否则 TBitBtn/TSpeedButton 带 Glyph、TImageList 等会抛
      "Failed to get raw image description from bitmap" }
    function DeleteObject(GDIObject: HGDIOBJ): Boolean;
    function RawImage_CreateBitmaps(const ARawImage: TRawImage;
      out ABitmap, AMask: HBitmap; ASkipMask: Boolean): Boolean;
    function RawImage_DescriptionFromBitmap(ABitmap: HBITMAP;
      out ADesc: TRawImageDescription): Boolean;
    function RawImage_DescriptionFromDevice(ADC: HDC;
      out ADesc: TRawImageDescription): Boolean;
    function RawImage_FromBitmap(out ARawImage: TRawImage;
      ABitmap, AMask: HBITMAP; ARect: PRect): Boolean;
    function CreateBitmap(Width, Height: Integer; Planes, BitCount: Longint;
      BitmapBits: Pointer): HBITMAP;
    function CreateCompatibleBitmap(DC: HDC; Width, Height: Integer): HBITMAP;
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
    { 虚拟位图（同上，见 lwvirtualws 实现说明） }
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

{ 进程单例（初始化段已建好） }
function LWVD: TLWVirtualDisplay;

{ 调整虚拟显示器尺寸（默认 1920x1080）。LWSetVirtualScreen 两个部署档都转到这里 }
procedure LWVDSetVirtualScreen(AWidth, AHeight: Integer);

{ 当前线程最近一次"虚拟字体"的像素高度（threadvar；未设置过给 13） }
function LWVDCurFontPx: Integer;

implementation

uses
  intfgraphics;

const
  LW_MONITOR_HANDLE = HMONITOR(1);
  MONITORINFOF_PRIMARY_LW = 1;

type
  { 虚拟位图：RawImage 链的最小内存实现。
    图像统一存成 32 位 RGBA（字节序 R,G,B,A，自上而下）；
    掩码位图的 Data 是每像素 1 字节（0/1）。 }
  TLWVirtualBitmap = class
  public
    Handle: PtrUInt;
    Width, Height: Integer;
    IsMask: Boolean;
    Data: TBytes;
  end;

var
  GVD: TLWVirtualDisplay = nil;
  GScreenW: Integer = 1920;
  GScreenH: Integer = 1080;
  GVBitmaps: TList = nil;
  GVBitmapLock: TRTLCriticalSection;
  GVNextBmpHandle: PtrUInt = $4C570001;

function LWVDescRGBA32(AW, AH: Integer): TRawImageDescription;
begin
  Result.Init_BPP32_R8G8B8A8_BIO_TTB(AW, AH);
end;

{ 调用方需已持有 GVBitmapLock }
function LWVBmpFindLocked(AHandle: PtrUInt): TLWVirtualBitmap;
var
  i: Integer;
begin
  Result := nil;
  if (AHandle = 0) or (GVBitmaps = nil) then Exit;
  for i := 0 to GVBitmaps.Count - 1 do
    if TLWVirtualBitmap(GVBitmaps[i]).Handle = AHandle then
    begin
      Result := TLWVirtualBitmap(GVBitmaps[i]);
      Exit;
    end;
end;

function LWVBmpAdd(ABmp: TLWVirtualBitmap): PtrUInt;
begin
  EnterCriticalSection(GVBitmapLock);
  try
    ABmp.Handle := GVNextBmpHandle;
    Inc(GVNextBmpHandle);
    GVBitmaps.Add(ABmp);
    Result := ABmp.Handle;
  finally
    LeaveCriticalSection(GVBitmapLock);
  end;
end;

{ TRawImage（任意字节序/位深/行序/调色板） -> 统一 RGBA32 / 掩码 } 
function LWVConvertRawToBitmap(const ARawImage: TRawImage; AIsMask: Boolean;
  out ABmp: TLWVirtualBitmap): Boolean;
var
  Src, Dst: TLazIntfImage;
  Raw: TRawImage;
  W, H, X, Y: Integer;
  LS: TRawImageLineStarts;
  Masked: Boolean;
  SrcHasAlpha: Boolean;
begin
  Result := False;
  ABmp := nil;
  W := ARawImage.Description.Width;
  H := ARawImage.Description.Height;
  if (W <= 0) or (H <= 0) then Exit;
  ABmp := TLWVirtualBitmap.Create;
  try
    ABmp.Width := W;
    ABmp.Height := H;
    ABmp.IsMask := AIsMask;
    if AIsMask then
    begin
      SetLength(ABmp.Data, W * H);
      if (ARawImage.Mask <> nil) and (ARawImage.Description.MaskBitsPerPixel > 0) then
      begin
        LS.Init(W, H, ARawImage.Description.MaskBitsPerPixel,
          ARawImage.Description.MaskLineEnd, ARawImage.Description.LineOrder);
        for Y := 0 to H - 1 do
          for X := 0 to W - 1 do
          begin
            ARawImage.ReadMask(LS.GetPosition(X, Y), Masked);
            if Masked then ABmp.Data[Y * W + X] := 1;
          end;
      end;
    end
    else
    begin
      SetLength(ABmp.Data, W * H * 4);
      if (ARawImage.Data <> nil) and (ARawImage.DataSize > 0) then
      begin
        Src := TLazIntfImage.Create(ARawImage, False);
        try
          Dst := TLazIntfImage.Create(0, 0, []);
          try
            Dst.DataDescription := LWVDescRGBA32(W, H);
            Dst.CopyPixels(Src);
            Raw.Init;
            Dst.GetRawImage(Raw);
            if (Raw.Data = nil) or (Raw.DataSize < PtrUInt(W) * PtrUInt(H) * 4) then
            begin
              FreeAndNil(ABmp);
              Exit;
            end;
            Move(Raw.Data^, ABmp.Data[0], PtrUInt(W) * PtrUInt(H) * 4);
            SrcHasAlpha := ARawImage.Description.AlphaPrec <> 0;
            if not SrcHasAlpha then
              for Y := 0 to H - 1 do
                for X := 0 to W - 1 do
                  ABmp.Data[(Y * W + X) * 4 + 3] := 255;
          finally
            Dst.Free;
          end;
        finally
          Src.Free;
        end;
      end
      else
      begin
        { 无像素数据的虚位图：按不透明黑处理 }
        for Y := 0 to H - 1 do
          for X := 0 to W - 1 do
            ABmp.Data[(Y * W + X) * 4 + 3] := 255;
      end;
    end;
    Result := True;
  except
    FreeAndNil(ABmp);
    Result := False;
  end;
end;

function TLWVirtualDisplay.CreateBitmap(Width, Height: Integer;
  Planes, BitCount: Longint; BitmapBits: Pointer): HBITMAP;
var
  Bmp: TLWVirtualBitmap;
  W, H, X, Y: Integer;
  RowIn: PByte;
  RowStride: PtrUInt;
begin
  Result := 0;
  W := Width;
  H := Height;
  if (W <= 0) or (H <= 0) then Exit;
  Bmp := TLWVirtualBitmap.Create;
  try
    Bmp.Width := W;
    Bmp.Height := H;
    if BitCount = 1 then
    begin
      { LCL 的 CreateMask 用 CreateBitmap(..., 1, 1, nil) 建临时掩码位图 }
      Bmp.IsMask := True;
      SetLength(Bmp.Data, W * H);
      if BitmapBits <> nil then
      begin
        RowStride := ((W + 15) div 16) * 2; { Win32 单色 DDB 行按 WORD 对齐 }
        for Y := 0 to H - 1 do
        begin
          RowIn := PByte(BitmapBits) + PtrUInt(Y) * RowStride;
          for X := 0 to W - 1 do
            if (RowIn[X shr 3] and (Byte(1) shl (X and 7))) <> 0 then
              Bmp.Data[Y * W + X] := 1;
        end;
      end;
    end
    else
    begin
      Bmp.IsMask := False;
      SetLength(Bmp.Data, W * H * 4);
      for Y := 0 to H - 1 do
        for X := 0 to W - 1 do
          Bmp.Data[(Y * W + X) * 4 + 3] := 255;
    end;
  except
    Bmp.Free;
    Exit;
  end;
  Result := HBITMAP(LWVBmpAdd(Bmp));
end;

function TLWVirtualDisplay.CreateCompatibleBitmap(DC: HDC;
  Width, Height: Integer): HBITMAP;
begin
  Result := CreateBitmap(Width, Height, 1, 32, nil);
end;

function TLWVirtualDisplay.DeleteObject(GDIObject: HGDIOBJ): Boolean;
var
  i: Integer;
begin
  Result := False;
  if GVBitmaps = nil then Exit;
  EnterCriticalSection(GVBitmapLock);
  try
    for i := GVBitmaps.Count - 1 downto 0 do
      if TLWVirtualBitmap(GVBitmaps[i]).Handle = PtrUInt(GDIObject) then
      begin
        TLWVirtualBitmap(GVBitmaps[i]).Free;
        GVBitmaps.Delete(i);
        Result := True;
        Exit;
      end;
  finally
    LeaveCriticalSection(GVBitmapLock);
  end;
end;

function TLWVirtualDisplay.RawImage_CreateBitmaps(const ARawImage: TRawImage;
  out ABitmap, AMask: HBitmap; ASkipMask: Boolean): Boolean;
var
  ImgBmp, MaskBmp: TLWVirtualBitmap;
begin
  Result := False;
  ABitmap := 0;
  AMask := 0;
  if not LWVConvertRawToBitmap(ARawImage, False, ImgBmp) then Exit;
  ABitmap := HBitmap(LWVBmpAdd(ImgBmp));
  if (not ASkipMask) and ARawImage.IsMasked(False) then
  begin
    MaskBmp := nil;
    if LWVConvertRawToBitmap(ARawImage, True, MaskBmp) then
      AMask := HBitmap(LWVBmpAdd(MaskBmp))
    else
    begin
      DeleteObject(HGDIOBJ(ABitmap));
      ABitmap := 0;
      Exit;
    end;
  end;
  Result := True;
end;

function TLWVirtualDisplay.RawImage_DescriptionFromBitmap(ABitmap: HBITMAP;
  out ADesc: TRawImageDescription): Boolean;
var
  Bmp: TLWVirtualBitmap;
begin
  Result := False;
  ADesc.Init;
  if GVBitmaps = nil then Exit;
  EnterCriticalSection(GVBitmapLock);
  try
    Bmp := LWVBmpFindLocked(PtrUInt(ABitmap));
    if (Bmp = nil) or Bmp.IsMask then Exit;
    ADesc := LWVDescRGBA32(Bmp.Width, Bmp.Height);
    Result := True;
  finally
    LeaveCriticalSection(GVBitmapLock);
  end;
end;

function TLWVirtualDisplay.RawImage_DescriptionFromDevice(ADC: HDC;
  out ADesc: TRawImageDescription): Boolean;
begin
  { 与 LCL 的 TWidgetSet.RawImage_QueryDescription 约定一致：设备描述里
    也要给出单色/掩码面的布局，否则 riqfMono 会得到 BitsPerPixel=0 }
  ADesc := LWVDescRGBA32(GScreenW, GScreenH);
  ADesc.MaskBitsPerPixel := 1;
  ADesc.MaskLineEnd := rileDWordBoundary;
  ADesc.MaskBitOrder := riboBitsInOrder;
  ADesc.MaskShift := 0;
  Result := True;
end;

function TLWVirtualDisplay.RawImage_FromBitmap(out ARawImage: TRawImage;
  ABitmap, AMask: HBITMAP; ARect: PRect): Boolean;
var
  Bmp, MBmp: TLWVirtualBitmap;
  R: TRect;
  W, H, X, Y: Integer;
  SrcRow, DstRow, MaskRow: PByte;
  Stride: PtrUInt;
  MX, MY: Integer;
begin
  Result := False;
  ARawImage.Init;
  if GVBitmaps = nil then Exit;
  EnterCriticalSection(GVBitmapLock);
  try
    try
      Bmp := LWVBmpFindLocked(PtrUInt(ABitmap));
      if (Bmp = nil) or Bmp.IsMask then Exit;
      if ARect = nil then
        R := Rect(0, 0, Bmp.Width, Bmp.Height)
      else
      begin
        R := ARect^;
        if R.Left < 0 then R.Left := 0;
        if R.Top < 0 then R.Top := 0;
        if R.Right > Bmp.Width then R.Right := Bmp.Width;
        if R.Bottom > Bmp.Height then R.Bottom := Bmp.Height;
        if R.Right < R.Left then R.Right := R.Left;
        if R.Bottom < R.Top then R.Bottom := R.Top;
      end;
      W := R.Right - R.Left;
      H := R.Bottom - R.Top;
      if (W <= 0) or (H <= 0) then Exit;

      ARawImage.Description := LWVDescRGBA32(W, H);
      ARawImage.DataSize := PtrUInt(W) * PtrUInt(H) * 4;
      GetMem(ARawImage.Data, ARawImage.DataSize);
      for Y := 0 to H - 1 do
      begin
        SrcRow := @Bmp.Data[((R.Top + Y) * Bmp.Width + R.Left) * 4];
        DstRow := ARawImage.Data + PtrUInt(Y) * PtrUInt(W) * 4;
        Move(SrcRow^, DstRow^, PtrUInt(W) * 4);
      end;

      if AMask <> 0 then
      begin
        MBmp := LWVBmpFindLocked(PtrUInt(AMask));
        if (MBmp <> nil) and MBmp.IsMask then
        begin
          ARawImage.Description.MaskBitsPerPixel := 1;
          ARawImage.Description.MaskLineEnd := rileDWordBoundary;
          ARawImage.Description.MaskBitOrder := riboBitsInOrder;
          ARawImage.Description.MaskShift := 0;
          Stride := GetBytesPerLine(W, 1, ARawImage.Description.MaskLineEnd);
          ARawImage.MaskSize := Stride * PtrUInt(H);
          GetMem(ARawImage.Mask, ARawImage.MaskSize);
          FillChar(ARawImage.Mask^, ARawImage.MaskSize, 0);
          for Y := 0 to H - 1 do
          begin
            MaskRow := ARawImage.Mask + PtrUInt(Y) * Stride;
            for X := 0 to W - 1 do
            begin
              MX := R.Left + X;
              MY := R.Top + Y;
              if (MX < MBmp.Width) and (MY < MBmp.Height)
              and (MBmp.Data[MY * MBmp.Width + MX] <> 0) then
                MaskRow[X shr 3] := MaskRow[X shr 3] or (Byte(1) shl (X and 7));
            end;
          end;
        end;
      end;
      Result := True;
    except
      ARawImage.FreeData;
      ARawImage.Init;
      Result := False;
    end;
  finally
    LeaveCriticalSection(GVBitmapLock);
  end;
end;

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

function TLWVirtualWSBase.DeleteObject(GDIObject: HGDIOBJ): Boolean;
begin
  Result := LWVD.DeleteObject(GDIObject);
end;

function TLWVirtualWSBase.RawImage_CreateBitmaps(const ARawImage: TRawImage;
  out ABitmap, AMask: HBitmap; ASkipMask: Boolean): Boolean;
begin
  Result := LWVD.RawImage_CreateBitmaps(ARawImage, ABitmap, AMask, ASkipMask);
end;

function TLWVirtualWSBase.RawImage_DescriptionFromBitmap(ABitmap: HBITMAP;
  out ADesc: TRawImageDescription): Boolean;
begin
  Result := LWVD.RawImage_DescriptionFromBitmap(ABitmap, ADesc);
end;

function TLWVirtualWSBase.RawImage_DescriptionFromDevice(ADC: HDC;
  out ADesc: TRawImageDescription): Boolean;
begin
  Result := LWVD.RawImage_DescriptionFromDevice(ADC, ADesc);
end;

function TLWVirtualWSBase.RawImage_FromBitmap(out ARawImage: TRawImage;
  ABitmap, AMask: HBITMAP; ARect: PRect): Boolean;
begin
  Result := LWVD.RawImage_FromBitmap(ARawImage, ABitmap, AMask, ARect);
end;

function TLWVirtualWSBase.CreateBitmap(Width, Height: Integer;
  Planes, BitCount: Longint; BitmapBits: Pointer): HBITMAP;
begin
  Result := LWVD.CreateBitmap(Width, Height, Planes, BitCount, BitmapBits);
end;

function TLWVirtualWSBase.CreateCompatibleBitmap(DC: HDC;
  Width, Height: Integer): HBITMAP;
begin
  Result := LWVD.CreateCompatibleBitmap(DC, Width, Height);
end;

initialization
  InitCriticalSection(GVBitmapLock);
  GVBitmaps := TList.Create;
  GVD := TLWVirtualDisplay.Create;

finalization
  FreeAndNil(GVD);
  if GVBitmaps <> nil then
  begin
    while GVBitmaps.Count > 0 do
    begin
      TObject(GVBitmaps[GVBitmaps.Count - 1]).Free;
      GVBitmaps.Delete(GVBitmaps.Count - 1);
    end;
    FreeAndNil(GVBitmaps);
  end;
  DoneCriticalSection(GVBitmapLock);

end.
