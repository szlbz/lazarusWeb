{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwhardware
  ------------------------------------------------------------------
  浏览器本地硬件接入（读卡器 / 高拍仪 / 串口设备 / 自定义 USB HID）。

  为什么是"浏览器侧"而不是服务端直连
    · 服务端跑在 Session 0（RunService）或远端服务器时看不到客户机的
      USB 设备；浏览器也不允许网页随便打开任意设备，只能走标准 API：
      WebHID / WebSerial / WebUSB / getUserMedia。这些 API 只在**安全上下文**
      （https 或 localhost）里存在，且 Chromium 系才有 HID/Serial/USB。
    · 所以本单元的定位是"能力分层 + 声明式设备描述"：
        T0 键盘模拟   任何浏览器、http 也行（读卡器多数在模拟按键）
        T1 WebHID     HID 私有报文（需 https + Chromium）
        T2 WebSerial  串口字节流（需 https + Chromium）
        T4 WebUSB     WinUSB 重绑定设备，兜底
        T5 本地硬件桥 客户机上的 hwbridge.exe（127.0.0.1 端口）：
                      浏览器拿不到的能力走这里 —— 二代证 SAM 解密、OCR、
                      厂商 SDK 的回调式读卡。协议同样写在 profile 里
                      （bridge / device 两个键），见 demos/hardware/bridge。
      型号未知时不写厂商代码：设备协议写成 hwprofiles\*.json，
      由浏览器端 lw-hw.js 的通用解释器执行；抓包学习模式可以录一段
      真实报文自动生成草稿。详见 demos/hardware 与 docs/NOTES.md 坑 214。

  控件怎么用（三步）
      1. 拖一个 TLWHardware 到窗体上（它不占界面，浏览器里是隐藏节点）；
      2. Kind 选通道，Profile 填 hwprofiles 里的文件名（或直接贴 JSON）；
      3. 写 OnData：读 hw.Field('cardNo') 之类，和普通事件一样。
    浏览器侧的数据到达后走标准事件通道（/lw/api/event，ev=OnData），
    因此服务端拿到的永远是"最新树 + 最新值"，增量协调照常工作。

  下发/回传的约定
    · 下发：kind（hwkind）、profile JSON（prof）、autostart，随组件树一起走；
    · 回传：val 是一个 JSON 串，键为 device / kind / state / raw /
      fields / error；值回写器把它拆进 Fields / Data / Raw / State /
      LastError，然后触发 OnData（业务里用 hw.Field('cardNo') 取字段）。

  与 TLWCamera 的分工
    高拍仪/摄像头不在这里：TLWCamera 已经覆盖"安全上下文页面内取景，
    否则回退系统相机/选文件 + 上传落盘"，再实现一套只会多一份维护成本。
}
unit lwhardware;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, ExtCtrls, Controls, fpjson, jsonparser, lwbase, lwwriter,
  lwdispatch;

type
  { 通道。hwAuto = 让浏览器按 profile 的 kind 字段自己判断 }
  { hwLocal 走本地硬件桥（T5）：浏览器不直接碰设备，而是调客户机上
    hwbridge.exe 的 HTTP 接口。它是唯一能吃下"厂商 DLL 才能做的事"的通道 }
  TLWHWKind = (hwAuto, hwKeyboard, hwHID, hwSerial, hwUSB, hwLocal);

  TLWHWEvent = procedure(Sender: TObject) of object;

  TLWHardware = class(TPanel)
  private
    FKind: TLWHWKind;
    FProfile: string;
    FAutoStart: Boolean;
    FDevice: string;
    FRaw: string;
    FData: string;
    FState: string;
    FLastError: string;
    FFields: TStringList;
    FOnData: TLWHWEvent;
    procedure SetProfile(const AValue: string);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    { 取一个解析出来的字段（fields 里的键名，大小写不敏感）。
      没这个键返回 ADef }
    function Field(const AName: string; const ADef: string = ''): string;
    { 清空上一次的结果（业务处理完可以清掉，避免界面显示旧卡号） }
    procedure ClearData;

    { 最近一次回传的原始 JSON（调试/审计用） }
    property Data: string read FData;
    { 这次回传是什么事：connected / frame / error / closed / learn。
      业务常按它分支：error 只提示不动数据，frame 才当"读到一张卡" }
    property State: string read FState;
    { 设备标识：HID 是 VID:PID，串口是端口名 }
    property Device: string read FDevice;
    { 原始报文（十六进制串，抓包学习/排错用） }
    property Raw: string read FRaw;
    property LastError: string read FLastError;
    { 解析后的字段表，键名即 profile 里 fields[].name }
    property Fields: TStringList read FFields;
  published
    property Kind: TLWHWKind read FKind write FKind default hwAuto;
    { hwprofiles 下的文件名（可省 .json），或直接写一段 JSON（首字符是左花括号）。
      留空表示"只上报原始报文"，字段解析交给业务代码 }
    property Profile: string read FProfile write SetProfile;
    { 页面显示后是否自动连接（HID/Serial 仍需要用户手势授权，
      autostart 只是提前把设备找出来，不绕过浏览器的授权弹窗） }
    property AutoStart: Boolean read FAutoStart write FAutoStart default True;
    property OnData: TLWHWEvent read FOnData write FOnData;
  end;

{ 通道名（下发给浏览器，也是 profile 里 kind 的取值） }
function LWHWKindStr(K: TLWHWKind): string;
function LWHWKindFromStr(const S: string): TLWHWKind;

{ ---------------- profile 仓库 ----------------
  目录：<exe目录>\hwprofiles\（与"配置文件放 exe 目录"的部署约定一致）。
  每个 profile 一个 UTF-8 JSON 文件，文件名即 profile 名。 }
function LWProfileDir: string;
function LWProfilePath(const AName: string): string;
function LWProfileNames: TStringList;
{ ANameOrJson：以左花括号开头就当作内联 JSON 原样返回，否则按文件名读盘。
  读不到/解析失败返回空串（浏览器端会显示"profile 无效"，不会静默） }
function LWProfileJSON(const ANameOrJson: string): string;
{ 原样读出 profile 文件（不做 JSON 校验）—— 编辑器载入用，
  坏文件也要能让用户看到并修好 }
function LWProfileText(const AName: string): string;
{ 写入前先按 JSON 解析一遍，语法错直接报给调用方 —— 浏览器的解释器
  不做语法容错，落盘的坏文件只会让设备通道整个失效 }
function LWSaveProfile(const AName, AJSON: string; out AErr: string): Boolean;
function LWDeleteProfile(const AName: string; out AErr: string): Boolean;
{ 目录为空时写入四个通用模板（键盘/HID/串口/本地桥），方便上手 }
procedure LWEnsureBuiltinProfiles;
{ 只补一个内置模板：文件已存在就跳过。用途是"老安装升级后多了一种通道" ——
  此时 hwprofiles 目录非空，LWEnsureBuiltinProfiles 不会再动手 }
function LWEnsureBuiltinProfile(const AName: string): Boolean;

implementation

const
  LW_HW_PROFILE_DIR = 'hwprofiles';

  { 内置模板：不绑定任何厂商，字段位置都是示例值，按实际报文改 }
  LW_PROFILE_KB =
    '{' + LineEnding +
    '  "id": "kb-generic",' + LineEnding +
    '  "label": "键盘模拟读卡器（通用）",' + LineEnding +
    '  "kind": "keyboard",' + LineEnding +
    '  "suffix": "\r",' + LineEnding +
    '  "minLen": 8,' + LineEnding +
    '  "maxGapMs": 120,' + LineEnding +
    '  "pattern": "^[0-9A-Za-z]{8,40}$",' + LineEnding +
    '  "fields": [ { "name": "cardNo", "source": "text" } ]' + LineEnding +
    '}';
  LW_PROFILE_HID =
    '{' + LineEnding +
    '  "id": "hid-generic",' + LineEnding +
    '  "label": "USB HID 读卡器（通用）",' + LineEnding +
    '  "kind": "hid",' + LineEnding +
    '  "filters": [],' + LineEnding +
    '  "steps": [ { "op": "write", "hex": "02 00" },' + LineEnding +
    '             { "op": "read", "timeoutMs": 800, "minBytes": 4 } ],' + LineEnding +
    '  "fields": [ { "name": "cardNo", "offset": 4, "len": 10, "ascii": true, "trim": " 0" } ]' + LineEnding +
    '}';
  { T5：本地硬件桥。bridge 是桥的地址（实际部署永远是 127.0.0.1），
    device 是桥里配的设备 id；fields 里带 from 是"改名"，不带就同名透传 }
  LW_PROFILE_BRIDGE =
    '{' + LineEnding +
    '  "id": "bridge-generic",' + LineEnding +
    '  "label": "本地硬件桥（T5，需先启动 hwbridge.exe）",' + LineEnding +
    '  "kind": "local",' + LineEnding +
    '  "bridge": "http://127.0.0.1:8737",' + LineEnding +
    '  "device": "idcard-mock",' + LineEnding +
    '  "fields": [ { "name": "name" },' + LineEnding +
    '              { "name": "cardNo", "from": "idNo" } ]' + LineEnding +
    '}';
  LW_PROFILE_SERIAL =
    '{' + LineEnding +
    '  "id": "serial-generic",' + LineEnding +
    '  "label": "串口读卡器（通用）",' + LineEnding +
    '  "kind": "serial",' + LineEnding +
    '  "baud": 9600, "dataBits": 8, "parity": "none", "stopBits": 1,' + LineEnding +
    '  "steps": [ { "op": "read", "timeoutMs": 1200, "until": "0D" } ],' + LineEnding +
    '  "fields": [ { "name": "cardNo", "offset": 1, "len": 10, "ascii": true, "trim": " 0" } ]' + LineEnding +
    '}';

function LWHWKindStr(K: TLWHWKind): string;
begin
  case K of
    hwKeyboard: Result := 'keyboard';
    hwHID: Result := 'hid';
    hwSerial: Result := 'serial';
    hwUSB: Result := 'usb';
    hwLocal: Result := 'local';
  else
    Result := 'auto';
  end;
end;

function LWHWKindFromStr(const S: string): TLWHWKind;
begin
  if SameText(S, 'keyboard') then Result := hwKeyboard
  else if SameText(S, 'hid') then Result := hwHID
  else if SameText(S, 'serial') then Result := hwSerial
  else if SameText(S, 'usb') then Result := hwUSB
  else if SameText(S, 'local') or SameText(S, 'bridge') then Result := hwLocal
  else Result := hwAuto;
end;

{ ---------------- 文件读写（保持 UTF-8 字节原样，不做代码页转换） ---------------- }

function ReadAllText(const AFileName: string): string;
var
  fs: TFileStream;
begin
  Result := '';
  if not FileExists(AFileName) then Exit;
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, fs.Size);
    if fs.Size > 0 then fs.ReadBuffer(Result[1], fs.Size);
  finally
    fs.Free;
  end;
end;

procedure WriteAllText(const AFileName: string; const AText: string);
var
  fs: TFileStream;
begin
  ForceDirectories(ExtractFileDir(AFileName));
  fs := TFileStream.Create(AFileName, fmCreate);
  try
    if AText <> '' then fs.WriteBuffer(AText[1], Length(AText));
  finally
    fs.Free;
  end;
end;

{ ---------------- profile 仓库 ---------------- }

function LWProfileDir: string;
begin
  Result := IncludeTrailingPathDelimiter(
    LWResolveExeRelativePath(LW_HW_PROFILE_DIR));
end;

{ 只放行文件名字符：profile 名来自业务/界面输入，绝不能拿去做路径穿越 }
function SafeProfileName(const AName: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := Trim(AName);
  if Result = '' then Exit;
  for i := 1 to Length(Result) do
  begin
    c := Result[i];
    if not (c in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.']) then
    begin
      Result := '';
      Exit;
    end;
  end;
  { '..' 这种也能通过上面的字符集，单独挡掉 }
  if Pos('..', Result) > 0 then Result := '';
end;

function LWProfilePath(const AName: string): string;
var
  n: string;
begin
  n := SafeProfileName(AName);
  if n = '' then Exit('');
  if ExtractFileExt(n) = '' then n := n + '.json';
  Result := LWProfileDir + n;
end;

function LWProfileNames: TStringList;
var
  sr: TSearchRec;
  n: string;
begin
  Result := TStringList.Create;
  Result.Sorted := True;
  if FindFirst(LWProfileDir + '*.json', faAnyFile, sr) = 0 then
  begin
    repeat
      if (sr.Attr and faDirectory) = 0 then
      begin
        n := ChangeFileExt(sr.Name, '');
        if n <> '' then Result.Add(n);
      end;
    until FindNext(sr) <> 0;
    FindClose(sr);
  end;
end;

function LWProfileJSON(const ANameOrJson: string): string;
var
  s, fn: string;
  d: TJSONData;
begin
  Result := '';
  s := Trim(ANameOrJson);
  if s = '' then Exit;
  if s[1] = '{' then
    Result := s
  else
  begin
    fn := LWProfilePath(s);
    if fn = '' then Exit;
    Result := ReadAllText(fn);
  end;
  if Result = '' then Exit;
  { 落盘/内联都要过一遍解析：坏 JSON 直接当"没有 profile"，
    浏览器端会提示，而不是拿着半截数据乱解析报文 }
  d := nil;
  try
    d := GetJSON(Result);
  except
    d := nil;
  end;
  try
    if not (d is TJSONObject) then Result := '';
  finally
    d.Free;
  end;
end;

function LWProfileText(const AName: string): string;
var
  fn: string;
begin
  fn := LWProfilePath(AName);
  if fn = '' then Exit('');
  Result := ReadAllText(fn);
end;

function LWSaveProfile(const AName, AJSON: string; out AErr: string): Boolean;
var
  n, fn: string;
  d: TJSONData;
begin
  Result := False;
  AErr := '';
  n := SafeProfileName(AName);
  if n = '' then
  begin
    AErr := '名称只能含字母、数字、下划线、连字符（不含路径符号）';
    Exit;
  end;
  d := nil;
  try
    try
      d := GetJSON(AJSON);
    except
      on E: Exception do
      begin
        AErr := '不是合法 JSON：' + E.Message;
        Exit;
      end;
    end;
    if not (d is TJSONObject) then
    begin
      AErr := 'profile 必须是 JSON 对象';
      Exit;
    end;
  finally
    d.Free;
  end;
  fn := LWProfilePath(n);
  if fn = '' then
  begin
    AErr := '名称非法';
    Exit;
  end;
  try
    WriteAllText(fn, AJSON);
    Result := True;
  except
    on E: Exception do
      AErr := '写盘失败：' + E.Message;
  end;
end;

function LWDeleteProfile(const AName: string; out AErr: string): Boolean;
var
  fn: string;
begin
  Result := False;
  AErr := '';
  fn := LWProfilePath(AName);
  if fn = '' then
  begin
    AErr := '名称非法';
    Exit;
  end;
  if not FileExists(fn) then
  begin
    AErr := 'profile 不存在';
    Exit;
  end;
  try
    Result := DeleteFile(fn);
    if not Result then AErr := '删除失败（文件被占用？）';
  except
    on E: Exception do
      AErr := '删除失败：' + E.Message;
  end;
end;

function BuiltinTemplate(const AName: string): string;
begin
  if SameText(AName, 'kb-generic') then Result := LW_PROFILE_KB
  else if SameText(AName, 'hid-generic') then Result := LW_PROFILE_HID
  else if SameText(AName, 'serial-generic') then Result := LW_PROFILE_SERIAL
  else if SameText(AName, 'bridge-generic') then Result := LW_PROFILE_BRIDGE
  else Result := '';
end;

function LWEnsureBuiltinProfile(const AName: string): Boolean;
var
  tmpl, e: string;
begin
  Result := False;
  tmpl := BuiltinTemplate(AName);
  if tmpl = '' then Exit;
  { 已有的文件一律不动：用户可能已经把模板改成自己设备的真实协议了 }
  if FileExists(LWProfilePath(AName)) then Exit(True);
  Result := LWSaveProfile(AName, tmpl, e);
end;

procedure LWEnsureBuiltinProfiles;
var
  names: TStringList;
  e: string;
begin
  names := LWProfileNames;
  try
    if names.Count > 0 then Exit;
  finally
    names.Free;
  end;
  LWSaveProfile('kb-generic', LW_PROFILE_KB, e);
  LWSaveProfile('hid-generic', LW_PROFILE_HID, e);
  LWSaveProfile('serial-generic', LW_PROFILE_SERIAL, e);
  LWSaveProfile('bridge-generic', LW_PROFILE_BRIDGE, e);
end;

{ ---------------- 控件 ---------------- }

constructor TLWHardware.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FFields := TStringList.Create;
  FFields.CaseSensitive := False;
  FKind := hwAuto;
  FAutoStart := True;
  BevelOuter := bvNone;
  { 浏览器里是隐藏节点，占位尺寸只影响设计期观感 }
  Width := 180;
  Height := 24;
  Caption := '';
end;

destructor TLWHardware.Destroy;
begin
  FFields.Free;
  inherited Destroy;
end;

procedure TLWHardware.SetProfile(const AValue: string);
begin
  if FProfile = AValue then Exit;
  FProfile := AValue;
end;

function TLWHardware.Field(const AName: string; const ADef: string): string;
begin
  if FFields.IndexOfName(AName) >= 0 then
    Result := FFields.Values[AName]
  else
    Result := ADef;
end;

procedure TLWHardware.ClearData;
begin
  FData := '';
  FDevice := '';
  FRaw := '';
  FState := '';
  FLastError := '';
  FFields.Clear;
end;

{ 序列化：只下发浏览器需要的三样（通道、解析后的 profile、是否自动连） }
procedure HWProps(C: TControl; O: TJSONObject);
var
  H: TLWHardware;
begin
  H := TLWHardware(C);
  O.Add('hwkind', LWHWKindStr(H.Kind));
  O.Add('prof', LWProfileJSON(H.Profile));
  O.Add('profname', H.Profile);
  O.Add('autostart', H.AutoStart);
end;

{ 值回写：把浏览器回的 JSON 拆成字段表，OnData 里直接 Field('xxx') }
procedure HWWrite(C: TComponent; const S: string);
var
  H: TLWHardware;
  d: TJSONData;
  o, f: TJSONObject;
  i: Integer;
begin
  H := TLWHardware(C);
  H.ClearData;
  H.FData := S;
  if Trim(S) = '' then Exit;
  d := nil;
  try
    try
      d := GetJSON(S);
    except
      H.FLastError := '回传数据不是合法 JSON';
      Exit;
    end;
    if not (d is TJSONObject) then Exit;
    o := TJSONObject(d);
    H.FDevice := o.Get('device', '');
    H.FRaw := o.Get('raw', '');
    H.FState := o.Get('state', '');
    H.FLastError := o.Get('error', '');
    if o.Find('fields') is TJSONObject then
    begin
      f := TJSONObject(o.Find('fields'));
      for i := 0 to f.Count - 1 do
        H.FFields.Values[f.Names[i]] := f.Items[i].AsString;
    end;
  finally
    d.Free;
  end;
end;

initialization
  LWRegisterControlKind(TLWHardware, 'hardware', @HWProps);
  LWRegisterValueWriter(TLWHardware, @HWWrite);

end.
