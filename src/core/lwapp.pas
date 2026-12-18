{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwapp
  ------------------------------------------------------------------
  应用门面：注册窗体、解析命令行、启动服务。

  最小可用的服务程序（整个"服务端"就这么点代码）：

      program hello;
      uses Interfaces, Forms, lwapp, uHello;
      begin
        Application.Initialize;
        TLWApp.Register(THelloForm);     // 窗体名自动取类名去掉 T
        TLWApp.Run;
      end.

  业务窗体 uHello.pas 仍然是普通的 Lazarus 窗体，
  只需要把 TForm 换成 TLWForm。
}
unit lwapp;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, lwbase, lwhttp, lwajax, lwlang, lwpwa;

type
  { 窗体工厂：把"按名字建窗体"以对象方法的形式交给 HTTP 层 }
  TLWFormProvider = class
  public
    function CreateForm(const AName: string; out AForm: TCustomForm): Boolean;
    procedure ListForms(AList: TStrings);
  end;

  TLWApp = class
  public
    class procedure RegisterForm(const AName: string; AClass: TFormClass);
    { 用类名注册：THelloForm -> HelloForm }
    class procedure Register(AFormClass: TFormClass);
    { 登录窗体：注册 + 启用登录（每个新会话先显示它，认证通过才进主窗体）。
      传 TLWLoginForm 子类，内部自动 RegisterForm }
    class procedure SetLogin(ALoginClass: TFormClass);
    { 自定义 AJAX 端点（AddAjaxProcedure 对应物）。
      注册后浏览器/第三方 JS 直接 fetch('/lw/ajax/<名字>')，不经过组件树。 }
    class procedure AddAjax(const AName: string; AHandler: TLWAjaxHandler);
    class function CreateForm(const AName: string; out AForm: TCustomForm): Boolean;
    { 把注册名映射到外部页面 URL（进程级插件互相跳转用）。
      独立 exe 形态下每个进程只注册自己的窗体，OpenForm('Notes') 在 dash
      进程里找不到本地窗体；登记 page.Notes=/p/notes/ 后，OpenForm 会回退
      成推 JS 让浏览器同标签跳到那个 URL。编译期形态不登记，行为不变。 }
    class procedure RegisterPageURL(const AName, AUrl: string);
    { 按注册名打开页面：会话里已有该窗体就复用，没有就建一个，然后推给浏览器。
      与 lwlogin 切主窗体同一条路径（S.SessionShowForm）。
      未注册为本地窗体但登记过 RegisterPageURL 时，回退为推 JS 跳转外部页面。
      返回 False = 这个名字既没注册也没映射，或当前线程不在会话里。
      典型用法：按钮事件里 TLWApp.OpenForm('Notes')。 }
    class function OpenForm(const AName: string): Boolean;
    class procedure ListForms(AList: TStrings);
    class function FormNames: string;
    { 默认主窗体名（登录成功后 lwlogin 用它创建主窗体）}
    class function DefaultFormName: string;
    class procedure Run;
    { 作为 Windows 服务 / 守护进程运行时的入口。
      与 Run 的差别：强制 NoUI（无面板、accept 在主线程）、不调用 Halt
      （服务里 Halt 会绕过 SCM 的 Stop 协议），把致命配置错误记日志后
      以 ExitCode 返回；被 StopService 唤醒后正常收尾。
      典型用法：TDaemon 的 OnStart 里起 worker 线程调它，OnStop 调 StopService。 }
    class procedure RunService;
    { 请求服务停止：唤醒阻塞在 accept 循环的 RunService，让它走正常收尾。
      供 TDaemon.OnStop 调用，幂等（Stop 内部本来就可重复调用）。 }
    class procedure StopService;
    class function Server: TLWServer;
  end;

var
  { 全局运行配置。上移到接口段是为了让 lwlogin 能读到登录锁定参数 ——
    lwlogin 只依赖 lwbase/lwapp，不能反向引用 lwhttp 取 GCfg；而 lwhttp
    本身不 uses lwapp，把 GCfg 暴露在这里不会形成循环单元引用。 }
  GCfg: TLWServerConfig;

implementation

uses
  fpjson, lwws, lwdlg, lwdbnav, lwpanel, lwrlog, lwconfig, lwform, lwroute,
  lwtimer;

type
  { 坑 107：无头 widgetset 上的"异常对话框"是颗雷。
    TApplication.ShowException -> PromptUser -> DialogImageList.LoadImage /
    TLCLGlyphs.GetImageIndex -> ImageList.ScaleImage -> TLazIntfImage.LoadFromBitmap
    -> 虚拟 widgetset 没有 RawImage -> FPImageException
    （"Failed to get raw image description from bitmap"）。
    这颗雷会**吞掉真正的原始异常**再炸出来：40 并发压测看到的 FPImageException
    就是某个 FormCreate 异常的"替身"，真凶全被盖住。
    所以统一接管 Application.OnException：无头线程 / 工作线程只记日志，绝不弹窗；
    只有 GUI 构建且异常发生在主线程（真实 widgetset）才允许 ShowException。 }
  TLWAppExceptionHandler = class
  public
    procedure HandleException(Sender: TObject; E: Exception);
  end;

  { 服务模式下致命配置错误的哨兵：RunService 捕获它后正常收尾，
    不让它冒泡到 TDaemon（冒泡会被记成未处理异常，掩盖真正原因）。 }
  ELWServiceAbort = class(Exception);

var
  GExcHandler: TLWAppExceptionHandler = nil;

procedure TLWAppExceptionHandler.HandleException(Sender: TObject; E: Exception);
begin
  if Sender is TComponent then
    LWLog('[lw] unhandled ' + E.ClassName + ': ' + E.Message +
      '  (at ' + TComponent(Sender).Name + ')')
  else
    LWLog('[lw] unhandled ' + E.ClassName + ': ' + E.Message);
  {$IFNDEF LCLnogui}
  { 真实 widgetset + 主线程：弹窗安全（GUI 面板应用保留可见性） }
  if GetCurrentThreadId = MainThreadID then
    Application.ShowException(E);
  {$ENDIF}
end;

var
  GRegistry: TStringList = nil;   { 名字 -> TFormClass，已排序，用于查表 }
  GOrder: TStringList = nil;      { 注册顺序，决定默认窗体与 /lw/api/forms 顺序 }
  GServer: TLWServer = nil;
  GProvider: TLWFormProvider = nil;
  GLoginName: string = '';        { 登录窗体名（'' = 未启用登录）}
  GExternalPages: TStringList = nil;  { 注册名 -> 外部页面 URL（跨进程插件跳转）}
  GServiceMode: Boolean = False;  { RunService 期间为真：致命错误不 Halt，改记日志+ExitCode }
  GStopRequested: Boolean = False;{ StopService 早于服务器建好时先记一笔，RunService 兜底处理 }

procedure EnsureExternalPages;
begin
  if GExternalPages = nil then
  begin
    GExternalPages := TStringList.Create;
    GExternalPages.CaseSensitive := False;
    GExternalPages.Sorted := True;
    GExternalPages.Duplicates := dupIgnore;
  end;
end;

procedure EnsureRegistry;
begin
  if GRegistry = nil then
  begin
    GRegistry := TStringList.Create;
    GRegistry.Sorted := True;
    GRegistry.CaseSensitive := False;
    GRegistry.Duplicates := dupIgnore;
  end;
  if GOrder = nil then
  begin
    GOrder := TStringList.Create;
    GOrder.CaseSensitive := False;
    GOrder.Duplicates := dupIgnore;
    GOrder.Sorted := False;
  end;
end;

{ ---------------- TLWFormProvider ---------------- }

{ LCL 装载 .lfm 时会给重名的根组件自动加 _1/_2… 后缀，
  这里把后缀去掉，保证每个会话里窗体名和设计期一致 }
function TLWFormProvider.CreateForm(const AName: string; out AForm: TCustomForm): Boolean;
var
  i: Integer;
  cls: TFormClass;
begin
  AForm := nil;
  Result := False;
  EnsureRegistry;
  i := GRegistry.IndexOf(AName);
  if i < 0 then Exit;
  cls := TFormClass(GRegistry.Objects[i]);
  { 建窗体要串行：TBitBtn 构造时会解码 LCLGlyphs 的标准字形位图，
    多线程同时建会踩坏 Graphics/FPImage 的全局缓存（见 lwbase 的闸门注释） }
  LWLCLEnter;
  try
    AForm := cls.Create(nil);
    AForm.Name := LWStripUniqSuffix(AForm.Name);
    { 没有 lfm 的窗体（纯代码建窗 / TLWLoginForm 基类直接当登录窗体用）
      建出来 Name 是空串 —— 而 TLWForm.SetVisible 靠 Name<>'' 来区分
      "网页窗体"和"LCL 装载期"，空名字会让 Hide/Show 落到 nogui 的
      inherited 路径（不生效）。名字就是注册名，正好。 }
    if AForm.Name = '' then AForm.Name := AName;
  finally
    LWLCLLeave;
  end;
  Result := True;
end;

procedure TLWFormProvider.ListForms(AList: TStrings);
var
  i: Integer;
begin
  AList.Clear;
  EnsureRegistry;
  for i := 0 to GOrder.Count - 1 do
    AList.Add(GOrder[i]);
end;

{ ---------------- TLWApp ---------------- }

class procedure TLWApp.RegisterForm(const AName: string; AClass: TFormClass);
begin
  EnsureRegistry;
  if GRegistry.IndexOf(AName) < 0 then
    GOrder.Add(AName);
  GRegistry.AddObject(AName, TObject(AClass));
end;

class procedure TLWApp.Register(AFormClass: TFormClass);
var
  n: string;
begin
  n := AFormClass.ClassName;
  if (Length(n) > 1) and (n[1] = 'T') then
    Delete(n, 1, 1);
  RegisterForm(n, AFormClass);
end;

class procedure TLWApp.AddAjax(const AName: string; AHandler: TLWAjaxHandler);
begin
  LWRegisterAjax(AName, AHandler);
end;

class procedure TLWApp.SetLogin(ALoginClass: TFormClass);
var
  n: string;
begin
  if ALoginClass = nil then Exit;
  n := ALoginClass.ClassName;
  if (Length(n) > 1) and (n[1] = 'T') then
    Delete(n, 1, 1);
  GLoginName := n;
  { 只进查找表（GRegistry），不进顺序表（GOrder）：
    顺序表决定默认主窗体，登录窗体不能抢这个位置 }
  EnsureRegistry;
  GRegistry.AddObject(n, TObject(ALoginClass));
end;

class function TLWApp.DefaultFormName: string;
begin
  Result := GCfg.DefaultForm;
end;

class function TLWApp.CreateForm(const AName: string; out AForm: TCustomForm): Boolean;
begin
  if GProvider = nil then
    GProvider := TLWFormProvider.Create;
  Result := GProvider.CreateForm(AName, AForm);
end;

class procedure TLWApp.RegisterPageURL(const AName, AUrl: string);
begin
  if (AName = '') or (AUrl = '') then Exit;
  EnsureExternalPages;
  GExternalPages.Values[AName] := AUrl;
end;

class function TLWApp.OpenForm(const AName: string): Boolean;
var
  S: TLWSessionBase;
  f: TCustomForm;
  url: string;
  j: TJSONObject;
  jsUrl: TJSONString;
begin
  Result := False;
  if AName = '' then Exit;
  S := LWCurrentSession;
  if S = nil then Exit;
  f := S.SessionFindForm(AName);
  if f = nil then
  begin
    if not CreateForm(AName, f) then
    begin
      { 独立 exe 形态：目标窗体在另一个插件进程里，本进程没注册它。
        若登记过 page.<注册名>=<URL>，回退成推 JS 让浏览器同标签跳转；
        这保持"模块源码两种形态复用" —— 模块只管调 OpenForm('名字')，
        是进程内切页还是跨进程跳 URL 由框架按登记情况决定。
        编译期形态两窗体同进程，CreateForm 成功，走不到这里，行为不变。 }
      if (GExternalPages <> nil) and
         (GExternalPages.IndexOfName(AName) >= 0) then
      begin
        url := GExternalPages.ValueFromIndex[GExternalPages.IndexOfName(AName)];
        { 用 TJSONObject 统一序列化，别手工拼引号 —— URL 里的引号/反斜杠
          若没转义会生成非法 JSON（"code":"location.href="/p/notes/""），
          前端 Ext.decode 解析失败，跳转静默丢失 }
        j := TJSONObject.Create;
        jsUrl := TJSONString.Create(url);
        try
          j.Add('type', 'js');
          { jsUrl.AsJSON 给出带引号的 JS 字符串字面量 "/p/notes/"；
            拼上 location.href= 得到合法 JS，TJSONObject 再整体转义 }
          j.Add('code', 'location.href=' + jsUrl.AsJSON);
          S.SessionPushCommand(j.AsJSON);
        finally
          jsUrl.Free;
          j.Free;
        end;
        Exit(True);
      end;
      Exit;
    end;
  end;
  { 页面切换语义：
    - 目标页已是唯一可见页（用户在当前页又点了一次导航）：跳过推送，
      否则前端会重复开窗；
    - 其余情况：先把浏览器上其它可见页撤下（SessionHideOthers，
      服务端实例保留），再推目标页。
      注意不能只凭"目标页 WebVisible=True"就跳过 —— 那个标记在多窗体
      切换时会残留（打开 B 页后 A 页的 WebVisible 仍是 True），跳过推送
      会让"返回上一页"静默失效。 }
  if (f is TLWForm) and TLWForm(f).WebVisible and
     (S.VisibleWebFormCount = 1) then
    Exit(True);
  S.SessionHideOthers(f);
  S.SessionShowForm(f);
  Result := True;
end;

class procedure TLWApp.ListForms(AList: TStrings);
begin
  EnsureRegistry;
  AList.Clear;
  AList.Assign(GOrder);
end;

class function TLWApp.FormNames: string;
var
  i: Integer;
begin
  Result := '';
  EnsureRegistry;
  for i := 0 to GOrder.Count - 1 do
  begin
    if i > 0 then Result := Result + ',';
    Result := Result + GOrder[i];
  end;
end;

class function TLWApp.Server: TLWServer;
begin
  Result := GServer;
end;

{ Run 里三处致命错误统一走这里。普通模式维持历史行为 Halt（独立 exe
  直接退出）；服务模式绝不 Halt —— 那会绕过 SCM 的 Stop 协议，让服务
  变成"意外终止"。改为记日志 + ExitCode，再抛出这个哨兵异常由 RunService
  捕获，走 finally 正常收尾后把控制权交回 TDaemon。 }
procedure LWRunAbort(ACode: Integer; const AMsg: string);
begin
  LWLog(AMsg);
  if GServiceMode then
  begin
    ExitCode := ACode;
    raise ELWServiceAbort.Create(AMsg);
  end;
  Halt(ACode);
end;

class procedure TLWApp.Run;
var
  i: Integer;
  arg, val, err: string;
  cfgPath: string;
  ini: TLWConfig;
  portVal: Integer;
  alpineOK, extOK: Boolean;
  plugins, pages: TStringList;

  { ext 渲染层是否可用：ExtDir 给了看它，否则 ext-<版本> 目录，
    目录名对不上时根下唯一一个 ext-* 也算（与 lwhttp.ExtRootFor 同语义） }
  function ExtReady: Boolean;
  var
    base, cand, one: string;
    sr: TSearchRec;
    cnt: Integer;
  begin
    if GCfg.ExtDir <> '' then
      Exit(FileExists(IncludeTrailingPathDelimiter(GCfg.ExtDir) +
        'build' + PathDelim + 'ext-all.js'));
    base := IncludeTrailingPathDelimiter(GCfg.Root);
    cand := base + 'ext-' + GCfg.DefaultExt;
    if DirectoryExists(cand) then
      Exit(FileExists(IncludeTrailingPathDelimiter(cand) +
        'build' + PathDelim + 'ext-all.js'));
    cnt := 0;
    one := '';
    if FindFirst(base + 'ext-*', faDirectory, sr) = 0 then
    try
      repeat
        if ((sr.Attr and faDirectory) <> 0) and (sr.Name <> '.') and
          (sr.Name <> '..') then
        begin
          Inc(cnt);
          if cnt = 1 then one := sr.Name;
        end;
      until FindNext(sr) <> 0;
    finally
      FindClose(sr);
    end;
    if (cnt = 1) and (one <> '') then
      Result := FileExists(base + one + PathDelim + 'build' + PathDelim +
        'ext-all.js')
    else
      Result := False;
  end;

  function ValueOf(const APrefix: string; out AValue: string): Boolean;
  begin
    Result := Copy(arg, 1, Length(APrefix)) = APrefix;
    if Result then
      AValue := Copy(arg, Length(APrefix) + 1, MaxInt);
  end;

  { 主题名合法性：拼错时给个提示，别让用户对着"看起来没生效"猜半天 }
  function ThemeKnown(const ATheme: string): Boolean;
  const
    Known: array[0..5] of string =
      ('classic', 'crisp', 'gray', 'material', 'neptune', 'graphite');
  var
    k: Integer;
  begin
    for k := Low(Known) to High(Known) do
      if SameText(Trim(ATheme), Known[k]) then Exit(True);
    Result := False;
  end;

  { 应用配置文件里的键（命令行随后会再覆盖一遍）：port/theme/extdir/patch/
    ssl/sslhost/sslcert/sslkey/client。命令行永远优先，避免两处配置打架。 }
  procedure ApplyConfigFile;
  var
    k: Integer;
    k64: Int64;
  begin
    if ini.Path = '' then Exit;
    { 只记住路径：这一行要等语言定下来再打（--lang=en 时也得是英文）}
    GCfg.IniPath := ini.Path;
    for k := 0 to ini.Notes.Count - 1 do
      LWLog('  ! ' + ini.Notes[k]);

    if ini.Has(['port']) then
    begin
      portVal := ini.Int(['port'], 0);
      if (portVal >= 1) and (portVal <= 65535) then
        GCfg.Port := portVal
      else
        LWLogFmt('警告: 配置文件 port=%d 非法（应为 1..65535），用默认 %d',
          [portVal, GCfg.Port]);
    end;

    if ini.Has(['theme']) then
    begin
      val := Trim(ini.Str(['theme'], ''));
      { auto 是向导模板/各 demo ini 的默认值，语义就是"交给框架选默认主题"。
        以前它不在 ThemeKnown 里，每次启动都刷一条"未收录"警告；这里与空值
        同等对待（不警告），不把 auto 本身下发给前端。 }
      if (val = '') or SameText(val, 'auto') then
        GCfg.Theme := 'crisp'
      else if ThemeKnown(val) then
        GCfg.Theme := LowerCase(val)
      else
      begin
        LWLog(LWLangFmt('警告: 配置文件 theme=%s' +
          ' 未收录（classic/crisp/gray/material/neptune/graphite），按 crisp 处理', [val]));
        GCfg.Theme := 'crisp';
      end;
    end;

    if ini.Has(['extdir', 'extjs', 'extroot']) then
      GCfg.ExtDir := Trim(ini.Str(['extdir', 'extjs', 'extroot'], ''));

    { 日志文件：服务化部署时 cwd 常是 C:\Windows\System32，相对路径若按 cwd
      解析会写到系统目录（或没权限直接失败、日志凭空消失）。与 --config=、
      --ssl-cert= 一致，相对一律按 exe 目录展开。命令行 --log= 随后覆盖。 }
    if ini.Has(['log', 'logfile']) then
    begin
      val := Trim(ini.Str(['log', 'logfile'], ''));
      if val <> '' then
      begin
        if (Pos(':', val) = 2) or (Copy(val, 1, 2) = '\\') or
           (Copy(val, 1, 1) = '/') then
          GCfg.LogFile := val   { 已是绝对路径 }
        else
          GCfg.LogFile := ExpandFileName(
            IncludeTrailingPathDelimiter(
              ExtractFileDir(ExpandFileName(ParamStr(0)))) + val);
      end;
    end;

    { 界面语言：language=en / language=zh（也认 lang / locale）。
      非法值不报错退出，退回中文并留一条日志 —— 多语言是可选能力，
      配置写错了不该让服务起不来。 }
    if ini.Has(['language', 'lang', 'locale']) then
    begin
      val := Trim(ini.Str(['language', 'lang', 'locale'], ''));
      if LWLangNormalize(val) <> '' then
        GCfg.Language := LWLangNormalize(val)
      else
        LWLog(LWLangFmt('警告: 配置文件 language=%s' +
          ' 未收录（zh/en），忽略（保持系统语言）', [val]));
    end;

    { 增量补丁（阶段 2）：1/0。灰度期间默认 0，出事直接改回 0 重启 }
    if ini.Has(['patch']) then
      LWServerPatchMode := ini.Int(['patch'], 0) <> 0;

    { 登录失败锁定：连续失败 N 次锁 M 分钟。0 = 关闭；非法值回默认并告警。
      范围放宽到 1000 次 / 10080 分钟（一周），足够覆盖合理部署。 }
    if ini.Has(['loginfailmax', 'loginfailcount']) then
    begin
      k := ini.Int(['loginfailmax', 'loginfailcount'], GCfg.LoginFailMax);
      if (k < 0) or (k > 1000) then
        LWLogFmt('警告: 配置文件 loginfailmax=%d 非法（0..1000），用默认 %d',
          [k, GCfg.LoginFailMax])
      else
        GCfg.LoginFailMax := k;
    end;
    if ini.Has(['loginlockmin', 'loginlockminutes']) then
    begin
      k := ini.Int(['loginlockmin', 'loginlockminutes'], GCfg.LoginLockMin);
      if (k < 0) or (k > 10080) then
        LWLogFmt('警告: 配置文件 loginlockmin=%d 非法（0..10080），用默认 %d',
          [k, GCfg.LoginLockMin])
      else
        GCfg.LoginLockMin := k;
    end;
    { 复杂密码开关：1/true/yes 开，其余关。默认关（见 InitConfig） }
    if ini.Has(['complexpassword']) then
    begin
      val := LowerCase(Trim(ini.Str(['complexpassword'], '0')));
      GCfg.ComplexPassword := (val = '1') or (val = 'true') or (val = 'yes');
    end;
    { 缺省 admin/admin 后门开关（安全审计 3.1a）：0/false/no 关闭。
      默认 True（见 InitConfig），老工程不受影响；生产设 0 去掉后门。 }
    if ini.Has(['allowdemologin', 'allowdemodefaultlogin']) then
    begin
      val := LowerCase(Trim(ini.Str(['allowdemologin', 'allowdemodefaultlogin'], '1')));
      GCfg.AllowDemoDefaultLogin := not ((val = '0') or (val = 'false') or (val = 'no'));
    end;
    { 请求体上限（审计 3.10）：字节数，0 = 不限；非法值回默认并告警 }
    if ini.Has(['maxbody']) then
    begin
      k64 := StrToInt64Def(Trim(ini.Str(['maxbody'], '16777216')), GCfg.MaxBody);
      if k64 < 0 then
      begin
        LWLogFmt('警告: 配置文件 maxbody=%d 非法（>=0），用默认 %d',
          [k64, GCfg.MaxBody]);
        k64 := GCfg.MaxBody;
      end;
      GCfg.MaxBody := k64;
    end;
    { 并发上限（审计 M6）：整数，<=0 不限；非法值回默认并告警 }
    if ini.Has(['maxconn']) then
    begin
      k := StrToIntDef(Trim(ini.Str(['maxconn'], '512')), GCfg.MaxConn);
      if k < 0 then
      begin
        LWLogFmt('警告: 配置文件 maxconn=%d 非法（>=0），用默认 %d',
          [k, GCfg.MaxConn]);
        k := GCfg.MaxConn;
      end;
      GCfg.MaxConn := k;
    end;

    { TLS（纯 FPC）：ssl=1 开 HTTPS；没给证书就自动生成自签证书 }
    if ini.Has(['ssl']) then
    begin
      val := LowerCase(Trim(ini.Str(['ssl'], '0')));
      GCfg.UseSSL := (val = '1') or (val = 'true') or (val = 'yes');
    end;
    if ini.Has(['sslhost']) then
      GCfg.SSLHost := Trim(ini.Str(['sslhost'], ''));
    if ini.Has(['sslcert']) then
      GCfg.SSLCertFile := Trim(ini.Str(['sslcert'], ''));
    if ini.Has(['sslkey']) then
      GCfg.SSLKeyFile := Trim(ini.Str(['sslkey'], ''));

    { PWA：pwa=1 开总开关；名称/主题色可缺省，推送密钥与令牌按需配置。
      命令行随后覆盖这里的值，命令行永远优先。 }
    if ini.Has(['pwa']) then
    begin
      val := LowerCase(Trim(ini.Str(['pwa'], '0')));
      GCfg.PWAEnabled := (val = '1') or (val = 'true') or (val = 'yes');
    end;
    if ini.Has(['pwaname']) then GCfg.PWAName := Trim(ini.Str(['pwaname'], ''));
    if ini.Has(['pwashortname']) then GCfg.PWAShortName := Trim(ini.Str(['pwashortname'], ''));
    if ini.Has(['pwatheme', 'pwathemecolor']) then
      GCfg.PWAThemeColor := Trim(ini.Str(['pwatheme', 'pwathemecolor'], GCfg.PWAThemeColor));
    if ini.Has(['pwabg', 'pwabackground', 'pwabackgroundcolor']) then
      GCfg.PWABackgroundColor := Trim(ini.Str(['pwabg', 'pwabackground', 'pwabackgroundcolor'],
        GCfg.PWABackgroundColor));
    if ini.Has(['pwavapidpublic']) then
      GCfg.PWAVapidPublic := Trim(ini.Str(['pwavapidpublic'], ''));
    if ini.Has(['pwavapidprivate']) then
      GCfg.PWAVapidPrivate := Trim(ini.Str(['pwavapidprivate'], ''));
    if ini.Has(['pwavapidsubject']) then
      GCfg.PWAVapidSubject := Trim(ini.Str(['pwavapidsubject'], ''));
    if ini.Has(['pwapushtoken']) then
      GCfg.PWAPushToken := Trim(ini.Str(['pwapushtoken'], ''));
    if ini.Has(['pwapushfile']) then
      GCfg.PWAPushFile := Trim(ini.Str(['pwapushfile'], ''));
    if ini.Has(['pwamessagefile']) then
      GCfg.PWAMessageFile := Trim(ini.Str(['pwamessagefile'], ''));

    { 浏览器渲染层：ext（Ext JS，需要 ext-<版本> 目录）| alpine（Alpine.js，
      内置 src\client\alpine.min.js，不需要 ext 目录）。协议两者完全一致 }
    if ini.Has(['client']) then
    begin
      val := LowerCase(Trim(ini.Str(['client'], 'ext')));
      if (val = 'ext') or (val = 'alpine') then
      begin
        GCfg.DefaultClient := val;
        GCfg.ClientExplicit := True;
      end
      else
        LWLog(LWLangFmt('警告: 配置文件 client=%s' +
          ' 非法（应为 ext 或 alpine），按 ext 处理', [ini.Str(['client'], '')]));
    end;

    { 进程级插件路由：plugin.<名>=host:port（或 http://host:port）。
      只登记，转发由 lwroute 在 lwhttp 路由入口完成 }
    plugins := TStringList.Create;
    try
      ini.ItemsWithPrefix('plugin.', plugins);
      for k := 0 to plugins.Count - 1 do
        LWRouteSet(plugins.Names[k], plugins.ValueFromIndex[k]);
    finally
      plugins.Free;
    end;

    { 跨插件页面导航：page.<注册名>=<URL>。
      OpenForm 找不到本地窗体时按这张表推 JS 同标签跳转 —— 让模块源码
      两种形态复用（编译期切页 / 独立 exe 跳 URL） }
    pages := TStringList.Create;
    try
      ini.ItemsWithPrefix('page.', pages);
      for k := 0 to pages.Count - 1 do
        RegisterPageURL(pages.Names[k], pages.ValueFromIndex[k]);
    finally
      pages.Free;
    end;
  end;

{$IF FPC_FULLVERSION < 30301}
var
  { FPC 3.2.2 没有 SetTextAutoFlush。这里用 1 字节的文本缓冲达到同样效果：
    缓冲一满（每写 1 个字节）就立刻 write 出去，等价于逐行刷新。
    缓冲区必须一直有效，所以放单元级变量而不是局部变量。 }
  GLWOutFlushBuf: array[0..0] of AnsiChar;
  GLWErrFlushBuf: array[0..0] of AnsiChar;
{$ENDIF}

begin
  { 控制台日志逐行立即写出。FPC 默认只在 stdout 是"真控制台设备"时才
    逐行刷新（OpenStdIO 按 GetFileType 判断）；一旦 stdout 是管道/重定向
    （Windows 11 的 Windows Terminal 用 ConPTY 接管时就是管道），输出会积压
    在缓冲区里直到进程退出 —— 而本服务永不退出，结果就是横幅和日志
    一个字都看不见（程序本身完全正常）。这里强制逐行刷新，两种情形都覆盖。 }
  if LWStdOutOpen then
  begin
    {$IF FPC_FULLVERSION >= 30301}
    SetTextAutoFlush(Output, True);
    SetTextAutoFlush(ErrOutput, True);
    {$ELSE}
    SetTextBuf(Output, GLWOutFlushBuf, SizeOf(GLWOutFlushBuf));
    SetTextBuf(ErrOutput, GLWErrFlushBuf, SizeOf(GLWErrFlushBuf));
    {$ENDIF}
  end;

  { 坑 107：先接管异常，再允许建任何窗体 }
  if GExcHandler = nil then
  begin
    GExcHandler := TLWAppExceptionHandler.Create;
    Application.OnException := @GExcHandler.HandleException;
  end;

  EnsureRegistry;
  { 给 nogui widgetset 打补丁：虚拟显示器 + 关闭双缓冲，
    否则创建任何 TForm 都会 AV }
  LWInstallWidgetSet;
  { 把 LCL 的对话框改道到浏览器：ShowMessage / MessageDlg / InputQuery /
    Application.MessageBox / QuestionDlg / TOpenDialog.Execute / TSaveDialog.Execute。
    必须在创建任何窗体之前完成（TOpenDialog 的 widgetset 类在实例化时就绑定了）。 }
  LWInstallDialogs;
  { 打开 LCL 的 DPI 自适配。窗体是 96 DPI 的虚拟显示器上创建的，而设计窗体的
    IDE 可能跑在 125% / 150% 缩放下（lfm 里 DesignTimePPI=120/144）；
    LCL 拿 Application.Scaled 当开关，nogui 下它默认 False —— 结果是谁都不缩，
    144 DPI 设计的窗体原样下发，浏览器里字体和控件整体大 1.5 倍。
    打开它，TCustomForm.AfterConstruction 会自动把窗体按
    DesignTimePPI -> Monitor.PixelsPerInch(=96) 缩放（几何 + 字体一起）。 }
  Application.Scaled := True;

  if GProvider = nil then
    GProvider := TLWFormProvider.Create;

  GCfg.Port := 8090;
  GCfg.DefaultClient := 'ext';
  GCfg.ClientExplicit := False;
  GCfg.DefaultExt := '7.0.0';
  GCfg.Title := 'lazarusWeb';
  GCfg.SessionTimeoutMin := 20;
  GCfg.Verbose := False;
  GCfg.Theme := 'crisp';
  { 界面语言：默认跟随**系统语言**（Lazarus 的 Translations.GetLanguageID：
    中文系统给中文 —— 中文就是源码原文，不需要翻译文件；其它系统给英文）。
    显式 --lang= / 配置文件 / 环境变量都能压过它。 }
  GCfg.Language := LWLangSystem;
  if GCfg.Language = '' then GCfg.Language := LW_LANG_ZH;
  { 环境变量 LW_LANG 作为"部署默认值"：优先级 命令行 > 配置文件 > LW_LANG > 系统语言 }
  arg := Trim(GetEnvironmentVariable('LW_LANG'));
  if LWLangNormalize(arg) <> '' then
    GCfg.Language := LWLangNormalize(arg);
  GCfg.LoginForm := GLoginName;
  { 登录失败锁定默认 5 次 / 15 分钟；任一项设为 0 即关闭 }
  GCfg.LoginFailMax := 5;
  GCfg.LoginLockMin := 15;
  { 复杂密码默认关闭：不配置时现有简单口令账号照常登录 }
  GCfg.ComplexPassword := False;
  { 缺省 admin/admin 后门：默认放行以保持老工程/演示兼容；
    生产环境在 ini 里设 allowdemologin=0 即可彻底关闭（安全审计 3.1a）。 }
  GCfg.AllowDemoDefaultLogin := True;
  { 请求体上限默认 16MB（审计 3.10），0 = 不限 }
  GCfg.MaxBody := 16 * 1024 * 1024;
  { 进程级并发上限（审计 M6）：默认 512，够高不影响正常使用；<=0 不限 }
  GCfg.MaxConn := 512;
  GCfg.AjaxCORS := False;
  GCfg.TrustProxy := False;
  { 服务模式强制无面板：accept 留在调用线程（worker 线程），
    这样 StopService 调 Server.Stop 就能唤醒它、走正常收尾。
    GUI 面板依赖消息循环，服务里没有桌面会话，绝不能开。 }
  GCfg.NoUI := GServiceMode;
  GCfg.LogFile := '';
  GCfg.UseSSL := False;
  GCfg.SSLHost := '';
  GCfg.SSLCertFile := '';
  GCfg.SSLKeyFile := '';
  GCfg.Root := LWDefaultRoot(GCfg.DefaultExt);
  GCfg.ExtDir := '';
  { 空 = 不开放 /lw/shutdown。lwhyper 作为负载均衡器拉起 worker 时会生成
    随机令牌并用 --shutdown-token= 注入，换版时才走优雅退出 }
  GCfg.ShutdownToken := '';
  { PWA 默认关闭；开启命令/配置文件见 --help }
  GCfg.PWAEnabled := False;
  GCfg.PWAName := '';
  GCfg.PWAShortName := '';
  GCfg.PWAThemeColor := '#1e88e5';
  GCfg.PWABackgroundColor := '#ffffff';
  GCfg.PWAVapidPublic := '';
  GCfg.PWAVapidPrivate := '';
  GCfg.PWAVapidSubject := '';
  GCfg.PWAPushToken := '';
  GCfg.PWAPushFile := '';
  GCfg.PWAMessageFile := '';
  if GOrder.Count > 0 then
    GCfg.DefaultForm := GOrder[0];

  { ---- 配置文件（INI）----
    顺序：内置默认值 -> 配置文件 -> 命令行。命令行永远赢，所以
    "同一个 exe 拷十份、各自一个 ini" 和 "临时 --port= 覆盖一下" 都好使。
    --config=<路径> 显式指定；不给就自动找 exe 目录/当前目录里的
    <exe名>.ini 或 lazarusWeb.ini（见 lwconfig）。 }
  cfgPath := '';
  for i := 1 to ParamCount do
    if Copy(ParamStr(i), 1, 9) = '--config=' then
      cfgPath := Trim(Copy(ParamStr(i), 10, MaxInt));
  ini := TLWConfig.Create;
  try
    if cfgPath <> '' then
    begin
      if not ini.Load(cfgPath) then
        LWRunAbort(1, LWLangFmt('错误: 找不到配置文件 -> %s', [cfgPath]));
    end
    else
      ini.Load('');
    ApplyConfigFile;
  finally
    ini.Free;
  end;

  for i := 1 to ParamCount do
  begin
    arg := ParamStr(i);
    { --config= 在上面的预扫描里已处理（决定 ini.Path），这里用一个无害的
      真语句消费掉，避免落到末尾的"未识别参数"警告——它其实合法且已生效。 }
    if Copy(arg, 1, 9) = '--config=' then
      val := val { 已在预扫描处理，此处仅占位以吞掉该参数 }
    else if ValueOf('--port=', val) then
      GCfg.Port := StrToIntDef(val, GCfg.Port)
    else if ValueOf('--maxconn=', val) then
      GCfg.MaxConn := StrToIntDef(val, GCfg.MaxConn)
    else if ValueOf('--maxbody=', val) then
      GCfg.MaxBody := StrToInt64Def(val, GCfg.MaxBody)
    else if ValueOf('--root=', val) then
      GCfg.Root := val
    else if ValueOf('--form=', val) then
      GCfg.DefaultForm := val
    else if ValueOf('--ext=', val) then
      GCfg.DefaultExt := val
    else if ValueOf('--client=', val) then
    begin
      val := LowerCase(Trim(val));
      if (val = 'ext') or (val = 'alpine') then
      begin
        GCfg.DefaultClient := val;
        GCfg.ClientExplicit := True;
      end
      else
        LWLog(LWLangFmt('警告: --client=%s 非法（应为 ext 或 alpine），忽略', [val]));
    end
    else if ValueOf('--extdir=', val) then
      GCfg.ExtDir := val
    else if ValueOf('--theme=', val) then
    begin
      { 与配置文件分支保持一致：--theme=auto 也按默认 crisp 处理 }
      val := Trim(val);
      if (val = '') or SameText(val, 'auto') then
        GCfg.Theme := 'crisp'
      else
        GCfg.Theme := val;
    end
    { --lang=en / --language=en：界面语言（PO 文件见 languages\<lang>\）}
    else if ValueOf('--lang=', val) or ValueOf('--language=', val) then
    begin
      if LWLangNormalize(val) <> '' then
        GCfg.Language := LWLangNormalize(val)
      else
        LWLog(LWLangFmt('警告: --lang=%s 未收录（zh/en），忽略（保持系统语言）', [val]));
    end
    else if ValueOf('--title=', val) then
      GCfg.Title := val
    else if ValueOf('--timeout=', val) then
      GCfg.SessionTimeoutMin := StrToIntDef(val, GCfg.SessionTimeoutMin)
    else if arg = '--verbose' then
      GCfg.Verbose := True
    else if arg = '--ajax-cors' then
      GCfg.AjaxCORS := True
    else if arg = '--trust-proxy' then
      GCfg.TrustProxy := True
    else if arg = '--ssl' then
      GCfg.UseSSL := True
    else if ValueOf('--ssl-host=', val) then
      GCfg.SSLHost := val
    { --tls-cert / --tls-key 是 --ssl-cert / --ssl-key 的别名（很多 Web 服务器
      用 tls 前缀）。给了证书/私钥就自动开 HTTPS —— 都把证书交出来了还要
      再记一个 --ssl 才生效，纯属坑人。这条也是"少了 --ssl 就刷
      Invalid control character in request"的根因：参数被静默忽略，
      服务以纯 HTTP 起来，浏览器却用 https 握手（NOTES 坑 178）。 }
    else if ValueOf('--ssl-cert=', val) or ValueOf('--tls-cert=', val) then
    begin
      GCfg.SSLCertFile := val;
      GCfg.UseSSL := True;
    end
    else if ValueOf('--ssl-key=', val) or ValueOf('--tls-key=', val) then
    begin
      GCfg.SSLKeyFile := val;
      GCfg.UseSSL := True;
    end
    else if arg = '--nogui' then
      GCfg.NoUI := True
    else if ValueOf('--shutdown-token=', val) then
      GCfg.ShutdownToken := Trim(val)
    { PWA：--pwa 开总开关；--pwa-* 设置细节，命令行优先于配置文件 }
    else if arg = '--pwa' then
      GCfg.PWAEnabled := True
    else if ValueOf('--pwa-name=', val) then
      GCfg.PWAName := Trim(val)
    else if ValueOf('--pwa-short-name=', val) then
      GCfg.PWAShortName := Trim(val)
    else if ValueOf('--pwa-theme=', val) then
      GCfg.PWAThemeColor := Trim(val)
    else if ValueOf('--pwa-bg=', val) then
      GCfg.PWABackgroundColor := Trim(val)
    else if ValueOf('--pwa-vapid-public=', val) then
      GCfg.PWAVapidPublic := Trim(val)
    else if ValueOf('--pwa-vapid-private=', val) then
      GCfg.PWAVapidPrivate := Trim(val)
    else if ValueOf('--pwa-vapid-subject=', val) then
      GCfg.PWAVapidSubject := Trim(val)
    else if ValueOf('--pwa-push-token=', val) then
      GCfg.PWAPushToken := Trim(val)
    else if ValueOf('--pwa-push-file=', val) then
      GCfg.PWAPushFile := Trim(val)
    else if ValueOf('--pwa-message-file=', val) then
      GCfg.PWAMessageFile := Trim(val)
    else if ValueOf('--patch=', val) then
      LWServerPatchMode := (Trim(val) = '1') or SameText(Trim(val), 'true')
    else if arg = '--patch' then
      LWServerPatchMode := True
    { --login-fail-max / --login-lock-min：命令行永远优先于 ini }
    else if ValueOf('--login-fail-max=', val) then
      GCfg.LoginFailMax := StrToIntDef(Trim(val), GCfg.LoginFailMax)
    else if ValueOf('--login-lock-min=', val) then
      GCfg.LoginLockMin := StrToIntDef(Trim(val), GCfg.LoginLockMin)
    else if ValueOf('--log=', val) then
      GCfg.LogFile := val
    else if (arg = '--help') or (arg = '-h') then
    begin
      { 用 LWLogRaw 而非裸 WriteLn：GUI 构建（-WG）没有初始化 Output，
        直接 WriteLn 会触发 I/O 103 "File not open" 弹错误框。LWLogRaw
        内部按 LWStdOutOpen 判断，GUI 下改走面板/--log 文件。 }
      LWLogRaw('用法: ' + ExtractFileName(ParamStr(0)) + ' [选项]');
      LWLogRaw('  --config=path         配置文件（缺省自动找 <exe名>.ini / lazarusWeb.ini）');
      LWLogRaw('  --port=8090           监听端口');
      LWLogRaw('  --root=C:\LazarusWeb  项目根目录（含 ext-<版本> 目录）；缺省取当前目录');
      LWLogRaw('  --form=Name           默认窗体名');
      LWLogRaw('  --client=ext          浏览器渲染层：ext | alpine；不指定时自动探测（都在优先 alpine）');
      LWLogRaw('  --ext=7.0.0           默认 Ext 版本（对应 ext-<版本> 目录，任意版本号都行）');
      LWLogRaw('  --extdir=目录         ext-js 目录（配置文件 extdir 的等价物）');
      LWLogRaw('  --theme=crisp         主题（classic/crisp/gray/material/neptune/graphite，?theme= 可覆盖）');
      LWLogRaw('  --lang=zh             界面语言：zh | en；缺省跟随系统语言（中文系统中文，其它英文）');
      LWLogRaw('                        单会话可用 ?lwlang=en 临时切换（写进会话，不影响别人）');
      LWLogRaw('  --title=标题          浏览器标签页标题（缺省取 Application.Title）');
      LWLogRaw('  --timeout=20          会话空闲超时（分钟）');
      LWLogRaw('  --verbose             打印每个请求');
      LWLogRaw('  --ajax-cors           /lw/ajax/* 回 CORS 头（第三方站点直接调）');
      LWLogRaw('  --trust-proxy         在 nginx/Caddy 反代后面：取 X-Forwarded-For 作客户端 IP');
      LWLogRaw('  --ssl                 开 HTTPS（纯 FPC；自签证书零配置即可用）');
      LWLogRaw('  --ssl-host=名         证书主机名/SAN 域名或 IP；留空用自签证书');
      LWLogRaw('  --ssl-cert=文件       指定 PEM 证书（配 --ssl-key=）；给了证书即自动开 HTTPS');
      LWLogRaw('  --ssl-key=文件        指定 PEM 私钥（同上，不必再写 --ssl）');
      LWLogRaw('  别名: --tls-cert= / --tls-key= 等价于 --ssl-cert= / --ssl-key=');
      LWLogRaw('  提示: 需随包带 libssl-3-x64.dll + libcrypto-3-x64.dll');
      LWLogRaw('  --nogui               GUI 构建下也不弹服务端面板（服务化部署）');
      LWLogRaw('  --patch=1             增量补丁（事件只回变化的 ops，默认关；老前端自动退回全量）');
      LWLogRaw('  --login-fail-max=5    同 IP 连续登录失败几次后锁定（0 = 关闭，默认 5）');
      LWLogRaw('  --login-lock-min=15   锁定时长分钟（0 = 关闭，默认 15）；成功登录即清零');
      LWLogRaw('  --log=path            把服务端日志追加写入文件');
      LWLogRaw('  --shutdown-token=X    开放 POST /lw/shutdown 优雅退出（只认回环地址 +');
      LWLogRaw('                        该令牌，缺省不开）。lwhyper 拉起 worker 时自动注入');
      LWLogRaw('  --pwa                 开启 PWA（manifest + Service Worker + 可安装 + 离线缓存）');
      LWLogRaw('  --pwa-name=名         安装后的应用名（缺省取 --title=）');
      LWLogRaw('  --pwa-short-name=名   主屏幕短名（缺省取应用名前 12 字）');
      LWLogRaw('  --pwa-theme=#RRGGBB   浏览器工具栏颜色（默认 #1e88e5）');
      LWLogRaw('  --pwa-bg=#RRGGBB      manifest 背景色（默认 #ffffff）');
      LWLogRaw('  --pwa-vapid-public=   Web Push VAPID 公钥（base64url，未配置则不启用推送）');
      LWLogRaw('  --pwa-vapid-private=  VAPID EC 私钥 PEM 路径（相对路径按 exe 目录解析）');
      LWLogRaw('  --pwa-vapid-subject=  VAPID sub，如 mailto:admin@example.com');
      LWLogRaw('  --pwa-push-token=     投递接口令牌；POST /lw/pwa/push 需带 X-LW-PWA-Token');
      LWLogRaw('  --pwa-push-file=      订阅存储文件（默认 <root>\pwa-subscriptions.json）');
      LWLogRaw('  --pwa-message-file=   广播消息文件（默认 <root>\pwa-message.json）');
      LWLogRaw('已注册窗体: ' + FormNames);
      Halt(0);
    end
    { 宿主拉起插件时注入的三个守卫参数由 upluginguard.PlugGuardCheck 自己
      读取，框架不消费；落到下面会被当成拼写错误逐条警告，每个插件启动
      都刷三行。这里显式吞掉，其余未知参数仍然照常警告。 }
    else if Copy(arg, 1, 10) = '--lw-plug-' then
      Continue
    { 未知参数以前被静默忽略：--tls-cert 拼错成 --tlscert 这种，服务照常
      以 HTTP 起来，直到浏览器 https 握手才报一堆看不懂的二进制。现在直接
      说清楚，别让人对着"参数好像没生效"猜半天。 }
    else if Copy(arg, 1, 2) = '--' then
      LWLog(LWLangFmt('警告: 未识别的参数 %s，已忽略（检查拼写；TLS 参数是 ' +
        '--ssl / --ssl-host / --ssl-cert / --ssl-key，也接受 --tls-cert / --tls-key）', [arg]));
  end;

  { TLS 证书路径：相对路径以 exe 目录为基准（服务方式启动时 cwd 常是
    System32）。证书/私钥不成对或文件不存在时不再 Halt —— 改为打警告并
    回退 HTTP：INI 里 ssl=1 但 crt/key 没放好是常见部署失误，直接退出会
    "服务根本起不来"，GUI 版更会因裸 WriteLn 弹 I/O 103 "File not open"
    （见 lwrlog.pas 的说明）。降级后服务照常以 HTTP 起来，日志里说清楚。 }
  if GCfg.UseSSL then
  begin
    GCfg.SSLCertFile := LWResolveExeRelativePath(GCfg.SSLCertFile);
    GCfg.SSLKeyFile := LWResolveExeRelativePath(GCfg.SSLKeyFile);
    if not LWValidateTLSFiles(GCfg.SSLCertFile, GCfg.SSLKeyFile, err) then
    begin
      LWLog(LWLangFmt('警告: %s；已关闭 HTTPS，回退 HTTP 启动（请检查证书路径或改回 ssl=0）', [err]));
      GCfg.UseSSL := False;
      GCfg.SSLCertFile := '';
      GCfg.SSLKeyFile := '';
    end;
  end;

  { 浏览器标签页标题：--title= / 配置文件 > Application.Title > 内置默认。
    标题仍是内置默认 'lazarusWeb'（说明用户没显式指定）时取 Application.Title，
    与桌面程序"标题栏显示 Application.Title"的语义一致；
    gallery.lpr 里的 Application.Title 赋值发生在 Run 之前，此处必然已就绪。 }
  if (GCfg.Title = 'lazarusWeb') and (Application.Title <> '') then
    GCfg.Title := Application.Title;

  GCfg.Root := LWResolveRoot(GCfg.Root, GCfg.DefaultExt);
  if not DirectoryExists(GCfg.Root) then
  begin
    LWLog(LWLangFmt('错误: 项目根目录不存在 -> %s', [GCfg.Root]));
    if GServiceMode then
    begin
      ExitCode := 1;
      raise ELWServiceAbort.Create(GCfg.Root);
    end;
    Halt(1);
  end;
  { PWA 配置收尾：名称缺省跟标签页标题；路径统一相对 exe 目录解析，
    避免服务模式下 cwd=System32 时把订阅写到系统目录。 }
  if GCfg.PWAName = '' then GCfg.PWAName := GCfg.Title;
  if GCfg.PWAShortName = '' then GCfg.PWAShortName := Copy(GCfg.PWAName, 1, 12);
  if GCfg.PWAVapidPrivate <> '' then
    GCfg.PWAVapidPrivate := LWResolveExeRelativePath(GCfg.PWAVapidPrivate);
  if GCfg.PWAPushFile <> '' then
    GCfg.PWAPushFile := LWResolveExeRelativePath(GCfg.PWAPushFile);
  if GCfg.PWAMessageFile <> '' then
    GCfg.PWAMessageFile := LWResolveExeRelativePath(GCfg.PWAMessageFile);
  LWPWAConfigure(GCfg.PWAName, GCfg.PWAShortName, GCfg.PWAThemeColor,
    GCfg.PWABackgroundColor, GCfg.PWAVapidPublic, GCfg.PWAVapidPrivate,
    GCfg.PWAVapidSubject, GCfg.PWAPushToken, GCfg.PWAPushFile,
    GCfg.PWAMessageFile, GCfg.Root, LW_VERSION, GCfg.PWAEnabled);
  { 多语言：选语言并预热 PO（languages\<lang>\*.po，见 lwlang）。
    中文是源码原文、不需要翻译文件；英文缺文件时只告警并回落中文，
    服务照常起来 —— 多语言是可选能力，不该因为少一个 po 就起不来。 }
  if not LWLangInit(GCfg.Language, GCfg.Root) then
  begin
    LWLog(LWLangFmt('警告: 未找到翻译文件 languages\%s\lazarusweb.po，界面回退中文',
      [GCfg.Language]));
    GCfg.Language := LW_LANG_ZH;
    LWLangInit(GCfg.Language, GCfg.Root);
  end;
  { 明确报出实际生效的语言：默认是"跟随系统语言"，用户需要看到判到了哪一种 }
  if GCfg.IniPath <> '' then
    LWLog(LWLangFmt('配置文件: %s', [GCfg.IniPath]));
  if GCfg.Language = LW_LANG_ZH then
    LWLog(LWLangFmt('界面语言: %s（中文即源码原文；单会话可用 ?lwlang=en 切换）',
      [GCfg.Language]))
  else
    LWLog(LWLangFmt('界面语言: %s（languages\%s\；单会话可用 ?lwlang=zh 切换）',
      [GCfg.Language, GCfg.Language]));
  { ext-js 目录：配置/命令行给了就用它（相对路径按 exe 目录、当前目录展开），
    没给（或给的空目录/不存在）就退回"从根目录找 ext-<版本>"。
    根目录下只有一个 ext-* 时，服务端会直接用那个目录，不管它叫什么名字；
    "ext-all.js 到底在不在"由启动横幅统一检查（见 lwhttp.PrintBanner）。 }
  GCfg.ExtDir := LWResolveExtDir(GCfg.ExtDir);

  { 渲染层自动探测（坑 92）：配置文件 client= 和命令行 --client= 都没给时，
    检查 alpine.min.js / lw-alpine.js 与 ext-all.js 是否真实存在——
    两个渲染层都可用 → 优先 alpine；只有一个 → 用在的那个；
    都没有 → 保持 ext（启动横幅会给出白屏警告）。 }
  if not GCfg.ClientExplicit then
  begin
    alpineOK := (LWFindClientFile('alpine.min.js', GCfg.Root) <> '') and
      (LWFindClientFile('lw-alpine.js', GCfg.Root) <> '');
    extOK := ExtReady;
    if alpineOK then
      GCfg.DefaultClient := 'alpine'
    else if not extOK then
    begin
      LWLog(LWLangText('警告: 未找到 alpine.min.js 也没有可用的 ext-all.js，'));
      LWLog(LWLangText('      浏览器渲染层保持 ext 默认值 —— 两种渲染层都会白屏，请部署 src\client\ 或 ext-<版本>\。'));
    end;
  end;

  { 客户端脚本缺失不会让服务报错，但浏览器一定白屏 —— 启动时就拦住。
    常见于只拷了一个 ext-<版本> 目录的自包含部署。 }
  if LWFindClientFile('lw.js', GCfg.Root) = '' then
  begin
    LWLog('警告: 未找到客户端脚本 lw.js，浏览器将白屏！');
    LWLog('      把 src\client\ 拷到部署目录（或用 root\lw\ 扁平部署，或把文件拷到 exe 同目录）。');
  end;

  GServer := TLWServer.Create(GCfg, @GProvider.CreateForm, @GProvider.ListForms);
  try
    { 竞态：SCM 可能在服务器还没建好时就发了 Stop（例如快速启停）。
      StopService 那时看不到 GServer，只置了 GStopRequested —— 这里补上。
      Stop 幂等，未 Start 时调用也安全（见 lwhttp.TLWServer.Stop）。 }
    if GStopRequested then
    begin
      GStopRequested := False;
      GServer.Stop;
    end;
    { --log= 开文件日志：服务化部署留证据；GUI 面板只显示到窗口里。
      必须在 PrintBanner 之前打开 —— 否则启动横幅只进了控制台/面板，
      日志文件从第一条请求日志才开始，排查"起不来"时恰好缺了最关键的
      那几行（监听地址、配置文件、Form 名）。 }
    if GCfg.LogFile <> '' then
      LWOpenLogFile(GCfg.LogFile);
    { 横幅必须打在 Start 之前：Start 进入 accept 循环后不再返回 }
    GServer.PrintBanner;
    { TLWServer.Start 一进 accept 循环就永不返回，所以 Start 与
      "服务运行期间做什么" 都交给 LWRunPanel：
      - nogui 构建 / --nogui：同线程跑 accept（历史行为，Ctrl+C 退出）；
      - GUI 构建：accept 放后台线程，主线程跑服务端面板消息循环。 }
    LWRunPanel(GServer, GCfg);
    LWStopTrace('lwapp ① LWRunPanel 返回');
  finally
    GServer.Free;
    GServer := nil;
    LWStopTrace('lwapp ② 服务器对象已释放');
  end;
end;

class procedure TLWApp.RunService;
begin
  GServiceMode := True;
  GStopRequested := False;
  ExitCode := 0;
  LWLog('[lw] 服务模式启动（无面板；由 SCM/守护进程管理生命周期）');
  try
    { Run 内部不再 Halt：致命配置错误会抛 ELWServiceAbort，
      在 finally 释放服务器后到这里被吞掉，控制权交回 TDaemon。 }
    Run;
  except
    on E: ELWServiceAbort do
      LWLog('[lw] 服务启动失败（已记录错误，进程将退出）: ' + E.Message);
  end;
end;

class procedure TLWApp.StopService;
begin
  { 幂等：Stop 本身可重复调用；GServer 可能为 nil —— 那是 SCM 来得太早，
    记下标志，Run 在建好服务器后会补一次 Stop（见 Run 里的竞态处理）。 }
  GStopRequested := True;
  if GServer <> nil then
    GServer.Stop;
end;

finalization
  LWStopTrace('lwapp ③ 单元收尾开始');
  GServer.Free;
  if GRegistry <> nil then GRegistry.Free;
  { GOrder 是 EnsureRegistry 里和 GRegistry 一起建的，早期收尾漏了它
    （-gh 构建下退出会报一个 TStringList + 两段字符串扩容块，见坑 162） }
  if GOrder <> nil then GOrder.Free;
  if GProvider <> nil then GProvider.Free;
  { 异常处理器挂在 Application.OnException 上。Forms 单元在 lwapp 之后
    才收尾，此刻 Application 还活着，先摘钩子再释放，避免 Application
    析构时回调到已释放对象。 }
  if GExcHandler <> nil then
  begin
    if Application <> nil then
      Application.OnException := nil;
    FreeAndNil(GExcHandler);
  end;
  LWStopTrace('lwapp ④ 单元收尾完毕（接下来是 RTL/GTK 收尾）');

end.
