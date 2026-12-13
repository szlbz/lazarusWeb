{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: demos/hardware/bridge
  ------------------------------------------------------------------
  本地硬件桥 —— 设备层（配置 + 三种后端执行）。

  为什么要桥
    浏览器拿不到的本机能力，标准 Web API 一律没有：二代证 SAM 解密、
    OCR、厂商 SDK 的回调式读卡。这些都只在客户机的 DLL 里。
    桥就是客户机上的小进程：页面 --HTTP--> 桥 --LoadLibrary--> 厂商 DLL。

  三种后端（hwbridge.json 里每个设备选一种）
    mock  内置模拟设备：没有硬件也能把整条链路跑通、能演示、能自测
    cmd   调命令行程序：请求 JSON 从 stdin 进，字段 JSON 从 stdout 出
    dll   调包装 DLL：固定 ABI 一个导出函数，见下

  DLL 的固定 ABI（包装层由实施方写，只要求这一个导出）
      function lwhw_read(const AReq: PAnsiChar; AOut: PAnsiChar;
                         AOutLen: Integer): Integer; cdecl;
      AReq   UTF-8 JSON 入参，含 device 与 arg 两个键
      AOut   UTF-8 JSON 出参，含 ok 与 fields 两个键
      返回   写入字节数；负数表示失败

    只定一个函数、一种调用约定，是因为"任意 DLL 任意签名"的配置表永远
    配不对，配错的结果是进程崩溃而不是一条错误信息。包装层的存在本来就
    不可避免（SAM 解密要按厂商 SDK 的会话流程走），把复杂度压在包装层，
    桥这边就只剩一个契约。

  cmd 的约定
    桥把请求对象写进子进程 stdin 并关闭它，然后读 stdout。
    stdout 可以是带 fields 键的对象，也可以直接是字段对象（键名即字段名）；
     返回带 ok:false 的对象则按失败上报，err 作为原因。
}

unit uhwbridge;

{$mode objfpc}{$H+}
{$codepage utf8}

interface

uses
  Classes, SysUtils, fpjson, jsonparser;

const
  HWB_VERSION = '1.0';

type
  THWBBackend = (hbMock, hbCmd, hbDll);

  THWBDevice = class
  public
    Id: string;
    Title: string;
    Backend: THWBBackend;
    Enabled: Boolean;
    { mock }
    DelayMs: Integer;
    FieldsJSON: string;
    { cmd / dll 的可执行文件或 DLL 路径 }
    Run: string;
    Args: TStringList;
    TimeoutMs: Integer;
    constructor Create;
    destructor Destroy; override;
    function BackendName: string;
  end;

  THWBConfig = class
  private
    FDevices: TList;
    function GetDevice(AIndex: Integer): THWBDevice;
    function GetCount: Integer;
  public
    Port: Integer;
    AllowOrigins: TStringList;
    FileName: string;
    constructor Create;
    destructor Destroy; override;
    procedure LoadDefaults;
    { 读配置；文件不存在就按默认值写一份（首次运行即可用） }
    function LoadOrCreate(const AFileName: string; out AErr: string): Boolean;
    function Save(out AErr: string): Boolean;
    function FindDevice(const AId: string): THWBDevice;
    function DeviceListJSON: string;
    function PingJSON: string;
    property Devices[AIndex: Integer]: THWBDevice read GetDevice;
    property Count: Integer read GetCount;
  end;

{ 执行一次设备调用。ARespJSON 永远是合法 JSON：
    成功 ok:true 带 device / backend / ms / fields / raw
    失败 ok:false 带 err
  AHttpCode 建议的 HTTP 状态：设备层失败也算 200，让页面拿到 err 文案；
  只有"设备不存在/被禁用"这类调用方错误才用 4xx }
function HWBExec(ACfg: THWBConfig; const ADevice, AArgJSON: string;
  out ARespJSON: string; out AHttpCode: Integer): Boolean;

function TicksMs: Int64;
function TruncateBytes(const S: string; AMax: Integer): string;

implementation

uses
  Math, process, dynlibs;

const
  { 输出缓冲上限。二代证照片 base64 也就几百 KB，64MB 是粗暴但安全的兜底 }
  HWB_MAX_OUT = 64 * 1024 * 1024;
  HWB_RAW_KEEP = 400;

type
  { 包装 DLL 的唯一导出函数 }
  THWBReadFunc = function(const AReq: PAnsiChar; AOut: PAnsiChar;
    AOutLen: Integer): Integer; cdecl;

function TicksMs: Int64;
begin
  { 只用于超时判等与耗时统计：TDateTime 乘毫秒数足够，跨平台且不依赖
    Windows 的 GetTickCount }
  Result := Round(Now * MSecsPerDay);
end;

function TruncateBytes(const S: string; AMax: Integer): string;
begin
  if (AMax > 0) and (Length(S) > AMax) then
    Result := Copy(S, 1, AMax) + '…'
  else
    Result := S;
end;

{ ---------------- 设备 ---------------- }

constructor THWBDevice.Create;
begin
  inherited Create;
  Id := '';
  Title := '';
  Backend := hbMock;
  Enabled := True;
  DelayMs := 600;
  FieldsJSON := '{}';
  Run := '';
  Args := TStringList.Create;
  TimeoutMs := 5000;
end;

destructor THWBDevice.Destroy;
begin
  Args.Free;
  inherited Destroy;
end;

function THWBDevice.BackendName: string;
begin
  case Backend of
    hbCmd: Result := 'cmd';
    hbDll: Result := 'dll';
  else
    Result := 'mock';
  end;
end;

function BackendOfStr(const S: string): THWBBackend;
begin
  if SameText(S, 'cmd') then Result := hbCmd
  else if SameText(S, 'dll') then Result := hbDll
  else Result := hbMock;
end;

{ ---------------- 配置 ---------------- }

constructor THWBConfig.Create;
begin
  inherited Create;
  FDevices := TList.Create;
  AllowOrigins := TStringList.Create;
  Port := 8737;
  FileName := '';
end;

destructor THWBConfig.Destroy;
var
  i: Integer;
begin
  for i := 0 to FDevices.Count - 1 do
    THWBDevice(FDevices[i]).Free;
  FDevices.Free;
  AllowOrigins.Free;
  inherited Destroy;
end;

function THWBConfig.GetDevice(AIndex: Integer): THWBDevice;
begin
  Result := THWBDevice(FDevices[AIndex]);
end;

function THWBConfig.GetCount: Integer;
begin
  Result := FDevices.Count;
end;

procedure THWBConfig.LoadDefaults;

  function NewDevice(const AId, ATitle: string; ABackend: THWBBackend): THWBDevice;
  begin
    Result := THWBDevice.Create;
    Result.Id := AId;
    Result.Title := ATitle;
    Result.Backend := ABackend;
    FDevices.Add(Result);
  end;

var
  d: THWBDevice;
begin
  { 白名单默认只放行本机调试页。部署时换成你的站点 Origin，
    不要图省事写 * —— 那等于把本机所有网页都放进来读证 }
  AllowOrigins.Clear;
  AllowOrigins.Add('http://127.0.0.1:8117');
  AllowOrigins.Add('http://localhost:8117');

  d := NewDevice('idcard-mock', '身份证读卡器（模拟，无需硬件）', hbMock);
  d.DelayMs := 700;
  d.FieldsJSON :=
    '{"name":"张三","gender":"男","nation":"汉","birth":"19900101",' +
    '"addr":"北京市东城区东华门街道示例路 1 号","idNo":"110101199001011234",' +
    '"agency":"示例市公安局","validFrom":"20200101","validTo":"20400101"}';

  { 下面两条是"怎么接真设备"的样板，默认关闭。改成 true 并填自己的路径
    即可；路径错只会在调用时报 err，不会崩进程 }
  d := NewDevice('idcard-cmd', '身份证读卡器（命令行包装，示例）', hbCmd);
  d.Enabled := False;
  d.Run := 'C:\vendor\readcard.exe';
  d.Args.Add('--json');
  d.TimeoutMs := 8000;

  d := NewDevice('idcard-dll', '身份证读卡器（DLL 包装，示例）', hbDll);
  d.Enabled := False;
  d.Run := 'C:\vendor\lwhw_idcard.dll';
  d.TimeoutMs := 10000;
end;

function THWBConfig.FindDevice(const AId: string): THWBDevice;
var
  i: Integer;
begin
  Result := nil;
  for i := 0 to FDevices.Count - 1 do
    if SameText(THWBDevice(FDevices[i]).Id, AId) then
    begin
      Result := THWBDevice(FDevices[i]);
      Exit;
    end;
end;

function THWBConfig.DeviceListJSON: string;
var
  arr: TJSONArray;
  o: TJSONObject;
  i: Integer;
  d: THWBDevice;
begin
  arr := TJSONArray.Create;
  try
    for i := 0 to FDevices.Count - 1 do
    begin
      d := THWBDevice(FDevices[i]);
      o := TJSONObject.Create;
      o.Add('id', d.Id);
      o.Add('label', d.Title);
      o.Add('backend', d.BackendName);
      o.Add('enabled', d.Enabled);
      arr.Add(o);
    end;
    Result := arr.AsJSON;
  finally
    arr.Free;
  end;
end;

function THWBConfig.PingJSON: string;
var
  o: TJSONObject;
  arr: TJSONArray;
  d: TJSONData;
begin
  o := TJSONObject.Create;
  try
    o.Add('ok', True);
    o.Add('app', 'hwbridge');
    o.Add('ver', HWB_VERSION);
    o.Add('port', Port);
    d := GetJSON(DeviceListJSON);
    o.Add('devices', d); { 所有权交给 o }
    o.Add('allowOrigins', AllowOrigins.CommaText);
    Result := o.AsJSON;
  finally
    o.Free;
  end;
end;

function THWBConfig.LoadOrCreate(const AFileName: string; out AErr: string): Boolean;
var
  txt: string;
  d: TJSONData;
  o, dev: TJSONObject;
  arr, devs, farr: TJSONArray;
  i, k: Integer;
  ds: THWBDevice;
  fs: TFileStream;
begin
  Result := False;
  AErr := '';
  FileName := AFileName;

  if not FileExists(AFileName) then
  begin
    LoadDefaults;
    if not Save(AErr) then Exit;
    Result := True;
    Exit;
  end;

  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(txt, fs.Size);
    if fs.Size > 0 then fs.ReadBuffer(txt[1], fs.Size);
  finally
    fs.Free;
  end;

  d := nil;
  try
    try
      d := GetJSON(txt);
    except
      on E: Exception do
      begin
        AErr := '配置文件不是合法 JSON：' + E.Message;
        Exit;
      end;
    end;
    if not (d is TJSONObject) then
    begin
      AErr := '配置文件顶层必须是 JSON 对象';
      Exit;
    end;
    o := TJSONObject(d);

    Port := o.Get('port', 8737);
    if (Port < 1) or (Port > 65535) then
    begin
      AErr := 'port 不在 1..65535 之间';
      Exit;
    end;

    AllowOrigins.Clear;
    arr := TJSONArray(o.Find('allowOrigins'));
    if (arr <> nil) and (arr.JSONType = jtArray) then
      for i := 0 to arr.Count - 1 do
        if arr.Items[i].JSONType = jtString then
          AllowOrigins.Add(arr.Items[i].AsString);

    devs := TJSONArray(o.Find('devices'));
    if (devs = nil) or (devs.JSONType <> jtArray) or (devs.Count = 0) then
    begin
      AErr := 'devices 为空：至少给一个设备';
      Exit;
    end;

    for i := 0 to devs.Count - 1 do
    begin
      if devs.Items[i].JSONType <> jtObject then Continue;
      dev := TJSONObject(devs.Items[i]);
      ds := THWBDevice.Create;
      ds.Id := dev.Get('id', '');
      if ds.Id = '' then
      begin
        ds.Free;
        Continue;
      end;
      ds.Title := dev.Get('label', ds.Id);
      ds.Backend := BackendOfStr(dev.Get('backend', 'mock'));
      ds.Enabled := dev.Get('enabled', True);
      ds.DelayMs := dev.Get('delayMs', 600);
      ds.Run := dev.Get('run', '');
      ds.TimeoutMs := dev.Get('timeoutMs', 5000);
      if dev.Find('fields') <> nil then
        ds.FieldsJSON := dev.Find('fields').AsJSON;
      farr := TJSONArray(dev.Find('args'));
      if (farr <> nil) and (farr.JSONType = jtArray) then
        for k := 0 to farr.Count - 1 do
          if farr.Items[k].JSONType = jtString then
            ds.Args.Add(farr.Items[k].AsString);
      FDevices.Add(ds);
    end;

    if FDevices.Count = 0 then
    begin
      AErr := 'devices 里没有可用的设备（id 为空？）';
      Exit;
    end;
    Result := True;
  finally
    d.Free;
  end;
end;

function THWBConfig.Save(out AErr: string): Boolean;
var
  o, dev, fld: TJSONObject;
  arr, devs, args: TJSONArray;
  i, k: Integer;
  d: THWBDevice;
  txt: string;
  fs: TFileStream;
begin
  Result := False;
  AErr := '';
  o := TJSONObject.Create;
  try
    o.Add('port', Port);
    arr := TJSONArray.Create;
    for i := 0 to AllowOrigins.Count - 1 do
      arr.Add(AllowOrigins[i]);
    o.Add('allowOrigins', arr);

    devs := TJSONArray.Create;
    for i := 0 to FDevices.Count - 1 do
    begin
      d := THWBDevice(FDevices[i]);
      dev := TJSONObject.Create;
      dev.Add('id', d.Id);
      dev.Add('label', d.Title);
      dev.Add('backend', d.BackendName);
      dev.Add('enabled', d.Enabled);
      if d.Backend = hbMock then
      begin
        dev.Add('delayMs', d.DelayMs);
        try
          fld := TJSONObject(GetJSON(d.FieldsJSON));
        except
          fld := TJSONObject.Create;
        end;
        dev.Add('fields', fld);
      end
      else
      begin
        dev.Add('run', d.Run);
        dev.Add('timeoutMs', d.TimeoutMs);
        if d.Args.Count > 0 then
        begin
          args := TJSONArray.Create;
          for k := 0 to d.Args.Count - 1 do
            args.Add(d.Args[k]);
          dev.Add('args', args);
        end;
      end;
      devs.Add(dev);
    end;
    o.Add('devices', devs);
    txt := o.FormatJSON([]);
  finally
    o.Free;
  end;

  try
    fs := TFileStream.Create(FileName, fmCreate);
    try
      if txt <> '' then fs.WriteBuffer(txt[1], Length(txt));
    finally
      fs.Free;
    end;
    Result := True;
  except
    on E: Exception do AErr := '写配置失败：' + E.Message;
  end;
end;

{ ---------------- 执行 ---------------- }

function ErrJSON(const AMsg: string): string;
var
  o: TJSONObject;
begin
  o := TJSONObject.Create;
  try
    o.Add('ok', False);
    o.Add('err', AMsg);
    Result := o.AsJSON;
  finally
    o.Free;
  end;
end;

function OkJSON(ADev: THWBDevice; const AFieldsJSON, ARaw: string;
  AMs: Int64): string;
var
  o: TJSONObject;
  f: TJSONData;
begin
  o := TJSONObject.Create;
  try
    o.Add('ok', True);
    o.Add('device', ADev.Id);
    o.Add('backend', ADev.BackendName);
    o.Add('ms', AMs);
    f := nil;
    if Trim(AFieldsJSON) <> '' then
      try
        f := GetJSON(AFieldsJSON);
      except
        f := nil;
      end;
    if (f = nil) or (f.JSONType <> jtObject) then
    begin
      f.Free;
      f := TJSONObject.Create;
    end;
    o.Add('fields', f);
    o.Add('raw', TruncateBytes(ARaw, HWB_RAW_KEEP * 2));
    Result := o.AsJSON;
  finally
    o.Free;
  end;
end;

{ 把包装程序的输出归一成字段对象：
    带 fields 键的对象 -> 取 fields；带 ok:false 的对象 -> 失败；
    其余对象 -> 整体当字段 }
function NormalizeChildOut(const AOut: string; out AFields, AErr: string): Boolean;
var
  d: TJSONData;
  o: TJSONObject;
  f: TJSONData;
begin
  Result := False;
  AFields := '';
  AErr := '';
  if Trim(AOut) = '' then
  begin
    AErr := '包装程序没有输出（stdout 为空）';
    Exit;
  end;
  d := nil;
  try
    try
      d := GetJSON(Trim(AOut));
    except
      AErr := '包装程序输出不是 JSON：' + TruncateBytes(AOut, 200);
      Exit;
    end;
    if d.JSONType <> jtObject then
    begin
      AErr := '包装程序输出必须是 JSON 对象';
      Exit;
    end;
    o := TJSONObject(d);
    if not o.Get('ok', True) then
    begin
      AErr := o.Get('err', '包装程序返回失败（ok=false）');
      Exit;
    end;
    f := o.Find('fields');
    if (f <> nil) and (f.JSONType = jtObject) then
      AFields := f.AsJSON
    else
      AFields := o.AsJSON;
    Result := True;
  finally
    d.Free;
  end;
end;

{ 跑子进程：stdin 写请求，stdout/stderr 各读各的（合成一路会把错误文本
  混进 JSON），超时强杀 }
function RunChild(const AExe, AInput: string; AArgs: TStringList;
  ATimeoutMs: Integer; out AOut, AErr: string): Boolean;
var
  p: TProcess;
  t0: Int64;
  timedOut: Boolean;
  buf: string;
  n: Integer;
  i: Integer;
begin
  Result := False;
  AOut := '';
  AErr := '';
  if not FileExists(AExe) then
  begin
    AErr := '找不到程序：' + AExe;
    Exit;
  end;
  p := TProcess.Create(nil);
  try
    p.Executable := AExe;
    if AArgs <> nil then
      for i := 0 to AArgs.Count - 1 do
        p.Parameters.Add(AArgs[i]);
    p.Options := [poUsePipes, poNoConsole];
    try
      p.Execute;
    except
      on E: Exception do
      begin
        AErr := '启动失败：' + E.Message;
        Exit;
      end;
    end;

    if AInput <> '' then
      p.Input.WriteBuffer(AInput[1], Length(AInput));
    p.CloseInput;

    t0 := TicksMs;
    timedOut := False;
    while p.Running do
    begin
      n := p.Output.NumBytesAvailable;
      while n > 0 do
      begin
        SetLength(buf, n);
        n := p.Output.Read(buf[1], n);
        if n <= 0 then Break;
        SetLength(buf, n);
        AOut := AOut + buf;
        n := p.Output.NumBytesAvailable;
      end;
      n := p.Stderr.NumBytesAvailable;
      while n > 0 do
      begin
        SetLength(buf, n);
        n := p.Stderr.Read(buf[1], n);
        if n <= 0 then Break;
        SetLength(buf, n);
        AErr := AErr + buf;
        n := p.Stderr.NumBytesAvailable;
      end;
      if (TicksMs - t0) > ATimeoutMs then
      begin
        timedOut := True;
        p.Terminate(0);
        Break;
      end;
      if (p.Output.NumBytesAvailable = 0) and (p.Stderr.NumBytesAvailable = 0) then
        Sleep(20);
    end;

    { 进程退出后管道里可能还有尾巴 }
    n := p.Output.NumBytesAvailable;
    while n > 0 do
    begin
      SetLength(buf, n);
      n := p.Output.Read(buf[1], n);
      if n <= 0 then Break;
      SetLength(buf, n);
      AOut := AOut + buf;
      n := p.Output.NumBytesAvailable;
    end;

    p.WaitOnExit;
    if timedOut then
    begin
      AErr := Format('调用超时（%d ms），已终止子进程', [ATimeoutMs]);
      Exit;
    end;
    if p.ExitStatus <> 0 then
    begin
      AErr := Format('子进程退出码 %d：%s', [p.ExitStatus, TruncateBytes(AErr, 200)]);
      Exit;
    end;
    Result := True;
  finally
    p.Free;
  end;
end;

function CallWrapperDll(const ADll, AReqJSON: string; ATimeoutMs: Integer;
  out AOut, AErr: string): Boolean;
var
  h: TLibHandle;
  fn: THWBReadFunc;
  buf: PAnsiChar;
  req: AnsiString;
  n: Integer;
  t0: Int64;
begin
  Result := False;
  AOut := '';
  AErr := '';
  if not FileExists(ADll) then
  begin
    AErr := '找不到 DLL：' + ADll;
    Exit;
  end;
  h := LoadLibrary(ADll);
  if h = NilHandle then
  begin
    AErr := '加载 DLL 失败（位数/依赖是否齐全）：' + ADll;
    Exit;
  end;
  try
    fn := THWBReadFunc(GetProcedureAddress(h, 'lwhw_read'));
    if not Assigned(fn) then
    begin
      AErr := 'DLL 没有导出 lwhw_read（见 README 的固定 ABI）';
      Exit;
    end;
    buf := GetMem(HWB_MAX_OUT);
    if buf = nil then
    begin
      AErr := '内存不足';
      Exit;
    end;
    try
      FillChar(buf^, HWB_MAX_OUT, 0);
      req := AnsiString(AReqJSON);
      t0 := TicksMs;
      n := fn(PAnsiChar(req), buf, HWB_MAX_OUT - 1);
      if TicksMs - t0 > ATimeoutMs then
        AErr := Format('包装 DLL 超过 %d ms 未返回（已取回结果，仅供诊断）', [ATimeoutMs]);
      if n <= 0 then
      begin
        if AErr = '' then
          AErr := Format('lwhw_read 返回 %d', [n]);
        Exit;
      end;
      AOut := buf;
      Result := True;
    finally
      FreeMem(buf);
    end;
  finally
    UnloadLibrary(h);
  end;
end;

function HWBExec(ACfg: THWBConfig; const ADevice, AArgJSON: string;
  out ARespJSON: string; out AHttpCode: Integer): Boolean;
var
  dev: THWBDevice;
  t0: Int64;
  raw, err, flds, out1: string;
begin
  Result := False;
  AHttpCode := 200;
  ARespJSON := '';

  dev := ACfg.FindDevice(ADevice);
  if dev = nil then
  begin
    ARespJSON := ErrJSON('没有这个设备：' + ADevice + '（先看 GET /devices）');
    AHttpCode := 404;
    Exit;
  end;
  if not dev.Enabled then
  begin
    ARespJSON := ErrJSON('设备已禁用（hwbridge.json 里 enabled=false）：' + ADevice);
    AHttpCode := 409;
    Exit;
  end;

  t0 := TicksMs;
  case dev.Backend of
    hbMock:
      begin
        { 模拟也要真的耗时，否则页面的"等待中"状态来不及出现 }
        Sleep(EnsureRange(dev.DelayMs, 0, 20000));
        raw := 'MOCK ' + dev.Id + ' arg=' + TruncateBytes(AArgJSON, 200);
        ARespJSON := OkJSON(dev, dev.FieldsJSON, raw, TicksMs - t0);
        Result := True;
      end;
    hbCmd:
      begin
        if not RunChild(dev.Run, AArgJSON, dev.Args, dev.TimeoutMs, out1, err) then
        begin
          ARespJSON := ErrJSON(err);
          Exit;
        end;
        if not NormalizeChildOut(out1, flds, err) then
        begin
          ARespJSON := ErrJSON(err);
          Exit;
        end;
        ARespJSON := OkJSON(dev, flds, out1, TicksMs - t0);
        Result := True;
      end;
    hbDll:
      begin
        if not CallWrapperDll(dev.Run, AArgJSON, dev.TimeoutMs, out1, err) then
        begin
          ARespJSON := ErrJSON(err);
          Exit;
        end;
        if not NormalizeChildOut(out1, flds, err) then
        begin
          ARespJSON := ErrJSON(err);
          Exit;
        end;
        ARespJSON := OkJSON(dev, flds, out1, TicksMs - t0);
        Result := True;
      end;
  end;
end;

end.
