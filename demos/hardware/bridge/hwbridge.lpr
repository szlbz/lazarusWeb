{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: demos/hardware/bridge
  ------------------------------------------------------------------
  hwbridge —— 客户机上的本地硬件桥（HTTP 版）。

  只监听回环地址，给本机浏览器页面调用：
      页面  --http://127.0.0.1:8737-->  hwbridge  --LoadLibrary-->  厂商 DLL

  为什么只绑 127.0.0.1
    桥能读身份证、能调厂商 SDK，等于本机的一个特权接口。绑回环 + Origin
    白名单是底线：本机任何网页都能访问 127.0.0.1 的端口，白名单不是可选项。

  运行
      hwbridge.exe                    配置文件取 exe 同目录的 hwbridge.json
      hwbridge.exe --port=8737
      hwbridge.exe --config=D:\x\hwbridge.json
      hwbridge.exe --selftest         不启动服务，直接跑一遍模拟设备自检
  首次运行会按默认值写出一份 hwbridge.json（含一个模拟身份证设备）。

  接口（全部 UTF-8 JSON + CORS）
      GET  /ping     活着 + 设备清单
      GET  /devices  设备清单
      POST /exec     请求体带 device 与 arg，响应带 ok 与 fields
      OPTIONS *      预检（含私有网络访问放行）
}

program hwbridge;

{$mode objfpc}{$H+}
{$codepage utf8}

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  SysUtils, Classes, StrUtils, fpjson, jsonparser, fphttpserver, httpdefs, uhwbridge;

type
  THWBServer = class
  public
    Cfg: THWBConfig;
    Quiet: Boolean;
    procedure Handle(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
  end;

{ 从原始头行里取一个字段。fphttpserver 不提供 HeaderFields，
  头都摆在 CustomHeaders 里（形如 'Origin: http://x'），这里自己按行匹配 }
function HeaderValue(AHeaders: TStrings; const AName: string): string;
var
  i, p1, p2, p: Integer;
  s: string;
begin
  Result := '';
  if AHeaders = nil then Exit;
  for i := 0 to AHeaders.Count - 1 do
  begin
    s := AHeaders[i];
    { fphttpserver 把原始头塞进 CustomHeaders，行形如 "Origin=..."（重点：
      它用的是等号，不是 HTTP 里的冒号）。两种写法都认，取最先出现的分隔符，
      否则 "Origin=http://x:8117" 会被从中间的冒号切开 }
    p1 := Pos(':', s);
    p2 := Pos('=', s);
    if (p1 > 0) and ((p2 = 0) or (p1 < p2)) then p := p1
    else if p2 > 0 then p := p2
    else Continue;
    if SameText(Trim(Copy(s, 1, p - 1)), AName) then
    begin
      Result := Trim(Copy(s, p + 1, MaxInt));
      Exit;
    end;
  end;
end;

function PathOnly(const AURI: string): string;
var
  i: Integer;
begin
  i := Pos('?', AURI);
  if i > 0 then Result := Copy(AURI, 1, i - 1) else Result := AURI;
  if Result = '' then Result := '/';
end;

function OriginAllowed(ACfg: THWBConfig; const AOrigin: string): Boolean;
var
  i: Integer;
begin
  { 没有 Origin 的请求来自本机工具（curl / 自检），放行；
     带 Origin 的来自网页，必须命中白名单。 '*' 仅供临时调试 }
  if AOrigin = '' then
  begin
    Result := True;
    Exit;
  end;
  for i := 0 to ACfg.AllowOrigins.Count - 1 do
  begin
    if ACfg.AllowOrigins[i] = '*' then
    begin
      Result := True;
      Exit;
    end;
    if SameText(TrimRight(ACfg.AllowOrigins[i]), AOrigin) then
    begin
      Result := True;
      Exit;
    end;
  end;
  Result := False;
end;

procedure ApplyCORS(var AResponse: TFPHTTPConnectionResponse;
  ARequest: TFPHTTPConnectionRequest; const AOrigin: string);
begin
  { 回显具体 Origin 而不是 *，将来要带凭据也不用改协议。
    注意：值为空串时 fcl-web 会把这条头直接删掉（不动 Value 只删 Key），
    所以"白名单没命中"时宁可整条不给，也不要发一个空的 Allow-Origin }
  AResponse.SetCustomHeader('Access-Control-Allow-Origin', AOrigin);
  AResponse.SetCustomHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  AResponse.SetCustomHeader('Access-Control-Allow-Headers', 'Content-Type');
  AResponse.SetCustomHeader('Access-Control-Max-Age', '600');
  { 页面在 https 下访问 127.0.0.1 属于"私有网络访问"，Chrome 要这一条；
    其他浏览器忽略，无副作用 }
  AResponse.SetCustomHeader('Access-Control-Allow-Private-Network', 'true');
  AResponse.SetCustomHeader('Vary', 'Origin');
end;

procedure THWBServer.Handle(Sender: TObject;
  var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  path, origin, body, device, argJSON: string;
  respJSON: string;
  code: Integer;
  d: TJSONData;
  o, dbg: TJSONObject;
  hdrs: TJSONArray;
  i: Integer;
begin
  path := PathOnly(ARequest.URI);
  origin := HeaderValue(ARequest.CustomHeaders, 'Origin');

  if not OriginAllowed(Cfg, origin) then
  begin
    { 不回 CORS 头：浏览器会把响应挡在页面之外。日志里留一行，
      部署时"页面调不通"多半就是白名单没加站点 Origin }
    if not Quiet then
      WriteLn(Format('  拒绝 %s %s  origin=%s（不在 hwbridge.json 的 allowOrigins）',
        [ARequest.Method, path, origin]));
    AResponse.Code := 403;
    AResponse.ContentType := 'application/json; charset=utf-8';
    AResponse.Content := '{"ok":false,"err":"origin 不在白名单"}';
    Exit;
  end;

  if SameText(ARequest.Method, 'OPTIONS') then
  begin
    ApplyCORS(AResponse, ARequest, origin);
    AResponse.Code := 204;
    AResponse.Content := '';
    Exit;
  end;

  ApplyCORS(AResponse, ARequest, origin);
  AResponse.ContentType := 'application/json; charset=utf-8';
  code := 200;

  if SameText(ARequest.Method, 'GET') and (path = '/_dbg') then
  begin
    { 诊断端点：页面调不通时先 curl 这里，看头部到底有没有 Origin ——
      白名单没配对的典型现象就是"请求到了但浏览器说没 CORS 头" }
    dbg := TJSONObject.Create;
    try
      dbg.Add('ok', True);
      dbg.Add('method', ARequest.Method);
      dbg.Add('uri', ARequest.URI);
      dbg.Add('remoteAddr', ARequest.RemoteAddress);
      hdrs := TJSONArray.Create;
      for i := 0 to ARequest.CustomHeaders.Count - 1 do
        hdrs.Add(ARequest.CustomHeaders[i]);
      dbg.Add('customHeaders', hdrs);
      respJSON := dbg.AsJSON;
    finally
      dbg.Free;
    end;
  end
  else if SameText(ARequest.Method, 'GET') and (path = '/ping') then
  begin
    respJSON := Cfg.PingJSON;
  end
  else if SameText(ARequest.Method, 'GET') and (path = '/devices') then
  begin
    respJSON := '{"ok":true,"devices":' + Cfg.DeviceListJSON + '}';
  end
  else if SameText(ARequest.Method, 'GET') and (path = '/') then
  begin
    respJSON := '{"ok":true,"app":"hwbridge","ver":"' + HWB_VERSION +
      '","hint":"GET /ping | GET /devices | POST /exec"}';
  end
  else if SameText(ARequest.Method, 'POST') and (path = '/exec') then
  begin
    body := ARequest.Content;
    d := nil;
    try
      try
        d := GetJSON(body);
      except
        on E: Exception do
        begin
          code := 400;
          respJSON := '{"ok":false,"err":"请求体不是合法 JSON：' +
            StringReplace(E.Message, '"', '''', [rfReplaceAll]) + '"}';
          d := nil;
        end;
      end;
      if d <> nil then
      begin
        if d.JSONType <> jtObject then
        begin
          code := 400;
          respJSON := '{"ok":false,"err":"请求体必须是 JSON 对象"}';
        end
        else
        begin
          o := TJSONObject(d);
          device := o.Get('device', '');
          if o.Find('arg') <> nil then
            argJSON := o.Find('arg').AsJSON
          else
            argJSON := '{}';
          if device = '' then
          begin
            code := 400;
            respJSON := '{"ok":false,"err":"缺少 device 字段"}';
          end
          else
            HWBExec(Cfg, device, argJSON, respJSON, code);
        end;
      end;
    finally
      d.Free;
    end;
  end
  else
  begin
    code := 404;
    respJSON := '{"ok":false,"err":"没有这个路径：' + path + '"}';
  end;

  if not Quiet then
    WriteLn(Format('  %s %s origin=%s -> %d (%d 字节)',
      [ARequest.Method, path, origin, code, Length(respJSON)]));

  AResponse.Code := code;
  AResponse.Content := respJSON;
end;

function ExeDir: string;
begin
  Result := ExtractFileDir(ExpandFileName(ParamStr(0)));
end;

procedure Banner(ACfg: THWBConfig; APortOverride: Boolean);
var
  i: Integer;
  d: THWBDevice;
begin
  WriteLn('hwbridge ' + HWB_VERSION + '  ·  本地硬件桥（页面 -> 本机 -> 厂商 DLL）');
  WriteLn('  监听        http://127.0.0.1:' + IntToStr(ACfg.Port) +
    IfThen(APortOverride, '  （--port 覆盖）'));
  WriteLn('  配置        ' + ACfg.FileName);
  WriteLn('  白名单      ' + ACfg.AllowOrigins.CommaText);
  WriteLn('  设备        ' + IntToStr(ACfg.Count) + ' 个');
  for i := 0 to ACfg.Count - 1 do
  begin
    d := ACfg.Devices[i];
    WriteLn(Format('    %-14s %-6s %s%s', [d.Id, d.BackendName,
      IfThen(d.Enabled, '', '[已禁用] '), d.Title]));
  end;
  WriteLn('  停止        Ctrl+C');
  WriteLn;
end;

function ArgValue(const APrefix, ADefault: string): string;
var
  i: Integer;
  p: string;
begin
  Result := ADefault;
  p := '--' + APrefix + '=';
  for i := 1 to ParamCount do
    if Copy(ParamStr(i), 1, Length(p)) = p then
    begin
      Result := Copy(ParamStr(i), Length(p) + 1, MaxInt);
      Exit;
    end;
end;

function HasArg(const AName: string): Boolean;
var
  i: Integer;
begin
  Result := False;
  for i := 1 to ParamCount do
    if SameText(ParamStr(i), '--' + AName) then
    begin
      Result := True;
      Exit;
    end;
end;

var
  cfg: THWBConfig;
  srv: THWBServer;
  http: TFPHTTPServer;
  cfgPath, err: string;
  portStr: string;
  portNum: Integer;
  respJSON: string;
  code: Integer;
  i: Integer;
  dev: THWBDevice;
begin
  { 整个程序只认 UTF-8：配置、JSON、控制台输出都不做代码页转换。
    不设 DefaultSystemCodePage 的话，RTL 会把 UTF-8 字面量按 936 转，
    中文在 JSON 里会被压成问号（fpjson 尤其明显）}
  DefaultSystemCodePage := CP_UTF8;
  {$IFDEF WINDOWS}
  SetConsoleOutputCP(CP_UTF8);
  {$ENDIF}

  if HasArg('help') then
  begin
    WriteLn('hwbridge [--port=N] [--config=path] [--selftest] [--quiet]');
    Exit;
  end;

  cfgPath := ArgValue('config', IncludeTrailingPathDelimiter(ExeDir) + 'hwbridge.json');
  cfg := THWBConfig.Create;
  srv := THWBServer.Create;
  srv.Cfg := cfg;
  srv.Quiet := HasArg('quiet');
  http := nil;
  try
    if not cfg.LoadOrCreate(cfgPath, err) then
    begin
      WriteLn('配置读取失败：' + err);
      Halt(2);
    end;
    portStr := ArgValue('port', '');
    if portStr <> '' then
    begin
      portNum := StrToIntDef(portStr, 0);
      if (portNum < 1) or (portNum > 65535) then
      begin
        WriteLn('--port 不合法：' + portStr);
        Halt(2);
      end;
      cfg.Port := portNum;
    end;

    if HasArg('selftest') then
    begin
      Banner(cfg, portStr <> '');
      if not srv.Quiet then WriteLn('  --selftest：直接调设备层，不启服务');
      WriteLn('  ping: ' + TruncateBytes(cfg.PingJSON, 200));
      dev := nil;
      for i := 0 to cfg.Count - 1 do
        if cfg.Devices[i].Enabled then
        begin
          dev := cfg.Devices[i];
          Break;
        end;
      if dev = nil then
      begin
        WriteLn('  自检失败：没有启用的设备');
        Halt(1);
      end;
      if not HWBExec(cfg, dev.Id, '{"from":"selftest"}', respJSON, code) then
      begin
        WriteLn('  自检失败：' + respJSON);
        Halt(1);
      end;
      WriteLn('  exec(' + dev.Id + '): ' + TruncateBytes(respJSON, 400));
      WriteLn('  自检通过');
      Exit;
    end;

    Banner(cfg, portStr <> '');

    http := TFPHTTPServer.Create(nil);
    http.Port := cfg.Port;
    http.Threaded := True;
    http.OnRequest := @srv.Handle;
    try
      http.Active := True;
    except
      on E: Exception do
      begin
        WriteLn('监听失败：' + E.Message);
        WriteLn('端口被占用？换个 --port，或先停掉已运行的 hwbridge');
        Halt(3);
      end;
    end;
    WriteLn('  已就绪，等待页面调用…');
    while True do
      Sleep(250);
  finally
    http.Free;
    srv.Free;
    cfg.Free;
  end;
end.
