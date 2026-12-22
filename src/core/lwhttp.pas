{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: lwhttp
  ------------------------------------------------------------------
  内置 HTTP 服务（fcl-web / TFPHttpServer，tmThread 多线程）。

  路由：
    GET  /                       界面外壳（HTML，加载 Ext JS + lw.js）
    GET  /lw/lw.js, /lw/lw.css   浏览器端运行时
    GET  /lw/tpl/<名称>.m.html   移动端布局模板（静态资源，<root>\tpl\ 或 <exe目录>\tpl\；
                                 客户端在其中做 {%控件名%} 占位符的 DOM 搬迁）
    GET  /ext/<版本>/<路径>       Ext JS 静态资源（<版本> 对应 <root>/ext-<版本>，
                                 任意版本号都行，见 ExtRootFor）
    GET  /lw/api/forms           已注册窗体清单
    POST /lw/api/session         新建会话 -> 返回初始组件树
    GET  /lw/api/tree?sid=       取当前组件树
    POST /lw/api/event           请求体: sid/id/ev/val/row/col -> 新组件树
    GET  /lw/api/poll?sid=       长轮询取服务端推送（模态窗体/消息框）
    POST /lw/api/close           结束会话
    POST /lw/api/upload?sid=&id= 文件上传（multipart/form-data）
    POST /lw/api/dlg            浏览器对话框的答复（sid/id/r/text）
    POST /lw/api/dlgfile?sid=&id= 选文件对话框上传（multipart/form-data）
    GET  /lw/download?t=<令牌>   文件下载（令牌由 lwdownload 登记）
    GET  /lw/view?t=<令牌>       内嵌查看（PDF 帧的 iframe 用，可重复访问）

  FPC 版本兼容（本项目同时支持 FPC 3.2.2 与 3.3.1，见各处的
  {$IF FPC_FULLVERSION >= 30301} 分支）：
    - WebSocket 连接升级：3.3.1 用 fphttpserver 的 RegisterUpdateHandler，
      3.2.2 没有该机制，改在 OnRequest 里手工接管（WSRun + ELWUpgraded）；
    - 服务器属性：3.3.1 是 ThreadMode/tmThread，3.2.2 只有 Threaded: Boolean；
    - 连接清点：3.3.1 用 ConnectionHandler.GetActiveConnectionCount，
      3.2.2 只有 ConnectionCount（见 LiveConnections）；
    - 状态行文本：3.3.1 有 GetHTTPStatusText，3.2.2 没有
      （统一走 lwbase.LWHTTPStatusText 自带码表）；
    - TSocketStream 的 CanRead / Close：3.3.1 才有
      （统一走 lwwebsocket.LWCanRead / LWSocketClose）。
}
unit lwhttp;
{$codepage utf8}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, fphttpserver, httpdefs, httpprotocol, fpjson, jsonparser,
  ssockets, Sockets, Forms, Controls, lwbase, lwsession, lwdispatch, lwform, lwupload, lwdownload,
  lwajax, lwwebsocket, lwrlog, lwcaptcha, lwroute, lwlang, lwpwa, opensslsockets;

type
  TLWServerConfig = record
    Port: Word;
    Root: string;          { 项目根目录，里面放 ext-<版本> / src\client }
    DefaultForm: string;
    { 默认浏览器客户端：'ext'（Ext JS 渲染层）| 'alpine'（Alpine.js 渲染层）。
      两者协议完全一致，?client= 仍可按请求覆盖 }
    DefaultClient: string;
    { client= 是否被显式指定（配置文件 client= 或命令行 --client=）。
      False = 启动阶段自动探测：alpine.min.js 与 ext-all.js 都可用时优先
      alpine，只有一个就用那一个（坑 92） }
    ClientExplicit: Boolean;
    DefaultExt: string;    { 默认 Ext 版本，对应 <root>\ext-<DefaultExt>；
                             目录名不必严格等于版本号，见 ExtRootFor }
    { ext-js 目录（配置文件 extdir）；'' = 自动查找 <root>\ext-<DefaultExt>。
      非空时所有 /ext/<版本>/... 请求都从这个目录取（部署时通常只带一个
      ext 版本，也就没必要再按版本分开）}
    ExtDir: string;
    Title: string;
    SessionTimeoutMin: Integer;
    Verbose: Boolean;
    { 默认主题（?theme= 可按请求覆盖）：classic/crisp/gray/material/
      neptune/graphite }
    Theme: string;
    { 登录窗体名（'' = 未启用登录）。非空时每个新会话先显示登录窗体，
      认证通过才创建默认主窗体（lwlogin / TLWApp.SetLogin）}
    LoginForm: string;
    { 登录失败锁定（lwlogin 读取）：同一 IP 连续失败 LoginFailMax 次后锁定
      LoginLockMin 分钟，期间不再校验口令；任一项 <= 0 = 关闭该防线。
      默认 5 次 / 15 分钟；成功登录即清零该 IP 的失败计数。 }
    LoginFailMax: Integer;
    LoginLockMin: Integer;
    { 复杂密码开关（lwlogin 读取）：True 时登录口令必须长度 >= 8 且同时包含
      大写字母、小写字母、数字、特殊符号，否则拒绝登录。默认 False，
      不配置时行为与以前完全一致。SecureLogin 模式下浏览器上报的是摘要
      而非原文，此时跳过该校验（见 lwlogin.TryLogin）。 }
    ComplexPassword: Boolean;
    { 是否允许"未挂 OnLogin 时用演示账号 admin/admin 登录"（安全审计 3.1a）。
      默认 True 保持既有演示/工程可用；生产部署应设为 False —— 设为 False
      后未挂 OnLogin 的登录窗一律认证失败，彻底去掉后门账号。
      ini 键：allowdemologin=0，命令行：--no-default-login。 }
    AllowDemoDefaultLogin: Boolean;
    { 请求体上限（字节）：审计 3.10，防止超大 POST 把内存吃光。
      默认 16MB；ini 键 maxbody，命令行 --maxbody=N；<=0 表示不限。 }
    MaxBody: Int64;
    { 进程级并发请求上限（审计 M6）：--maxconn=N / ini maxconn。默认 512；
      <=0 表示不限。超限直接 503，避免连接/线程无限增长耗尽内存 }
    MaxConn: Integer;
    { /lw/ajax/* 回 Access-Control-Allow-Origin: *（给第三方站点直接调）}
    AjaxCORS: Boolean;
    { 部署在 nginx / Caddy 反代后面：客户端 IP 取 X-Forwarded-For 的第一段 }
    TrustProxy: Boolean;
    { GUI 构建下不弹服务端面板（--nogui），服务化部署用 }
    NoUI: Boolean;
    { --log=path：服务端日志追加写入文件（GUI 面板只显示到窗口） }
    LogFile: string;
    { TLS：用 FPC 自带 TFPHttpServer.UseSSL + opensslsockets（纯 FPC，无第三方依赖）。
      False = 常规 HTTP（默认，行为与以前完全一致）。True = 同一端口走 HTTPS。
      SSLHost = 证书主机名；空则自动生成自签证书（不指定 HostName 时 OpenSSL
      handler 会自己造一张）。SSLCertFile/SSLKeyFile 非空则改用指定 PEM 文件。
      须随包带 libssl-3-x64.dll + libcrypto-3-x64.dll（或 1.1 版），见坑 160 }
    UseSSL: Boolean;
    SSLHost: string;
    SSLCertFile: string;
    SSLKeyFile: string;
    { 优雅退出令牌（--shutdown-token=）。非空时开放 POST /lw/shutdown：
      只接受回环地址 + X-LW-Shutdown 头等于本令牌的请求，收到后先回 200，
      再由看护线程收尾退出。留空 = 该端点根本不存在，普通应用不受影响。
      lwhyper 启动时会生成随机令牌并注入到每个 worker 的命令行，
      热更新用它让 worker 自己收尾，而不是 Terminate 强杀。 }
    ShutdownToken: string;
    { 界面语言（多语言，PO/gettext 模式）：'zh' | 'en'。
       缺省跟随系统语言（见 lwlang.LWLangSystem）；
       来自配置文件 language= / 命令行 --lang= / 环境变量 LW_LANG。
       单个会话可用 ?lwlang=en 覆盖（写进会话变量，见 lwlang）。 }
    Language: string;
    { 实际加载的 ini 路径（'' = 没找到配置文件）。启动横幅里报出来，
       但要等语言定了以后再打 —— 否则 --lang=en 时这一行仍是中文 }
    IniPath: string;
    { PWA（默认关闭）：开启后宿主直出 manifest/Service Worker/图标，
      并在两种客户端外壳注入相应 head/script。名称留空时取 GCfg.Title。
      推送需要 VAPID 密钥对；私钥路径、订阅/消息文件相对 exe 目录解析。 }
    PWAEnabled: Boolean;
    PWAName: string;
    PWAShortName: string;
    PWAThemeColor: string;
    PWABackgroundColor: string;
    PWAVapidPublic: string;
    PWAVapidPrivate: string;
    PWAVapidSubject: string;
    PWAPushToken: string;
    PWAPushFile: string;
    PWAMessageFile: string;
  end;

  { 由 lwapp 提供：按名字创建窗体实例 }
  TLWFormFactory = function(const AName: string; out AForm: TCustomForm): Boolean of object;
  TLWFormLister = procedure(AList: TStrings) of object;

  TLWSweepThread = class(TThread)
  private
    FStore: TLWSessionStore;
    FMinutes: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(AStore: TLWSessionStore; AMinutes: Integer);
  end;

  { 只为拿到 protected 的 ConnectionHandler（fphttpserver 没把它的
    CloseSockets 公开出来）：停服时主动断开残留连接，不用等 Free 里
    那套 10×100ms 的空转探测。
    注意这里不能只 close：浏览器 keep-alive 留下的空闲连接，其工作线程
    正阻塞在 select 上等数据，close(fd) 在 Linux 上叫不醒它，线程要睡满
    RequestReadTimeout（默认 30 秒）才醒。而 TFPCustomHttpServer.Destroy
    里最后一句是 WaitForRequests(High(Integer)) —— 于是"打开过网站再点
    退出"就变成干等 29 秒，窗口一直关不掉。先 shutdown(SHUT_RDWR)，
    select 立刻返回，线程马上收工。 }
  TLWHttpServer = class(TFPHttpServer)
  public
    procedure AbortConnections;
  end;

  { FPC 3.2.2 专用控制流信号：OnRequest 里已经手工写完 101 应答并跑完了
    WebSocket 帧循环，用它把控制流从 fcl-web 的"继续发响应"流程里拽出来。
    该异常不会产生任何输出，fcl-web 捕获后直接回收连接；本单元的
    HandleRequestError 把它静默吞掉（不写日志）。3.3.1 下不会用到。 }
  ELWUpgraded = class(Exception);

  TLWServer = class;
  TLWShutdownWatch = class;

  { /lw/shutdown 的看护线程。请求回调里只置标志并回 200 —— Stop 会
    AbortConnections，如果在自己这条连接的回调里调它，客户端连"确认
    收到"都看不到。本线程看到标志后先等 300ms 让应答写回去，再收尾。 }
  TLWShutdownWatch = class(TThread)
  protected
    FServer: TLWServer;
    procedure Execute; override;
  end;

  TLWServer = class
  private
    FHTTP: TLWHttpServer;
    FStore: TLWSessionStore;
    FCfg: TLWServerConfig;
    FFactory: TLWFormFactory;
    FLister: TLWFormLister;
    FSweeper: TLWSweepThread;
    FStartedAt: TDateTime;
    { /lw/shutdown 的看护线程与它的标志：请求线程只置位并回 200，
      真正的 Stop 由看护线程做（Stop 会 AbortConnections，不能在自己的
      请求回调里调，否则那条 200 应答会被自己掐断） }
    FShutdownWatch: TLWShutdownWatch;
    FStopRequested: Boolean;
    { Start 已经进去过（accept 循环跑起来了）。Stop 里靠它判断
      要不要等 Start 返回，避免在别人脚下把 FHTTP 拆掉 }
    FStartCalled: Boolean;
    { Start 真正返回时置位（正常返回或异常退出都置）。
      accept 循环里 FAccepting 变 False 到"真的跳出循环"之间有个间隙，
      不等这一步就 Free，accept 线程会踩到已经释放的对象 —— 表现为
      启动线程里抛 Access violation（关窗日志里那句"无法启动服务"）。 }
    FRunDone: PRTLEvent;
    { Start 已经返回。RTLEventWaitFor 在这个 FPC 版本里不带返回值，
      所以用一个标志配事件：事件只负责"叫醒"，结果看这个标志 }
    FRunFinished: Boolean;
    FStopping: Boolean;
    { --root 下唯一的 ext-* 目录名（'ext-<版本>' 形式）；多版本共存或没有
      这样的目录时为 ''。用于「目录名跟版本号对不上」时兜底。 }
    FSingleExtDir: string;
    procedure HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    procedure Route(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    procedure ServeIndex(const AExtVer, AForm, ATheme, ABase: string; var AResponse: TFPHTTPConnectionResponse);
    { Alpine.js 客户端外壳（?client=alpine）：与 Ext 版同协议，渲染层换 Alpine }
    function BuildAlpineHtml(const AForm, ABase, ANonce: string): string;
    procedure ServeAlpineIndex(const AForm, ABase: string; var AResponse: TFPHTTPConnectionResponse);
    { 严格白名单：?form= 必须是已注册窗体名（含登录窗体），否则回退默认 }
    function IsRegisteredForm(const AName: string): Boolean;
    procedure ServeFile(const AFullPath: string; var AResponse: TFPHTTPConnectionResponse);
    procedure ServeExt(const APath: string; var AResponse: TFPHTTPConnectionResponse);
    procedure Reply(const AText, AMime: string; ACode: Integer; var AResponse: TFPHTTPConnectionResponse);
    procedure ApiSession(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    procedure ApiEvent(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    procedure ApiPoll(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    procedure ApiTree(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 文件上传：落到会话目录并触发 TLWFileUpload.OnUpload }
    procedure ApiUpload(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 对话框答复：浏览器点按钮 / 输入框确定后回传结果 }
    procedure ApiDialog(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 选文件对话框：浏览器把选中的文件传上来，直接当作对话框的答案 }
    procedure ApiDialogFile(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 文件下载：凭一次性令牌取文件，响应头带 Content-Disposition }
    procedure ApiDownload(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 内嵌查看（PDF 帧）：令牌可重复访问、不失效，Content-Disposition: inline，
      浏览器自带查看器直接在 iframe 里渲染 }
    procedure ApiView(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 会话日志：Show / ShowModal / EndModal 之类的事件都记在会话里，
      浏览器打不开时用它排查最省事 }
    procedure ApiLog(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 自定义 AJAX 端点：/lw/ajax/<名字>（lwajax 注册表）}
    procedure ApiAjax(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 负载均衡健康检查：/lw/healthz }
    procedure ApiHealth(var AResponse: TFPHTTPConnectionResponse);
    { 优雅退出：/lw/shutdown（只在配置了 ShutdownToken 时存在） }
    procedure ApiShutdown(var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    { 图形验证码图片：/lw/api/captcha?k=<令牌>&v=<版本>&n&w&h[&r=<时间戳>]
      带 r 表示"换一张"（浏览器端点图刷新），会强制重新生成答案 }
    procedure ApiCaptcha(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 跨页签会话共享：新页签挂到已有 sid 上（不新建会话）}
    procedure ApiAttach(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 页签离开（pagehide sendBeacon）：从会话摘除该页签，多页签判定回落 }
    procedure ApiDetach(var ARequest: TFPHTTPConnectionRequest; var AResponse: TFPHTTPConnectionResponse);
    { 会话标识（?sid= 或 X-LW-Sid 头）；找不到返回 '' }
    function RequestSid(var ARequest: TFPHTTPConnectionRequest): string;
    { 客户端 IP（反代后面取 X-Forwarded-For） }
    function ClientIP(var ARequest: TFPHTTPConnectionRequest): string;
    function ParseBody(var ARequest: TFPHTTPConnectionRequest): TJSONObject;
    function QueryP(const ARequest: TFPHTTPConnectionRequest; const AName, ADef: string): string;
    { 本次请求要用的界面语言：?lwlang= > X-LW-Lang 头 > Cookie(lwlang) > ''
      （''= 用进程默认）。见 lwlang 的 LWLangSetRequest。 }
    function ReqLang(const ARequest: TFPHTTPConnectionRequest): string;
    { 把语言写进 Cookie，让后续页面（/lw/api/* 与刷新）都保持同一语言 }
    procedure SetLangCookie(const ALang: string; var AResponse: TFPHTTPConnectionResponse);
    { ext 目录下的相对路径是否存在（用来判断 charts 包、主题 CSS 有没有）}
    function ExtFileExists(const AVer, ARel: string): Boolean;
    { 选一个在磁盘上真实存在的主题：新版本 Ext 可能删掉某个主题，
      请求的主题没有 CSS 时依次退到 crisp / classic / neptune }
    function PickTheme(const AVer, ATheme: string): string;
    { --root 下唯一的 ext-* 目录名（不含路径），没有或不唯一返回 '' }
    function FindSingleExtDir: string;
    { 还活着的连接数（3.3.1 走 ConnectionHandler，3.2.2 走 ConnectionCount）}
    function LiveConnections: Integer;
  public
    constructor Create(const ACfg: TLWServerConfig; AFactory: TLWFormFactory;
      ALister: TLWFormLister);
    destructor Destroy; override;
    { 打印启动横幅。必须在 Start 之前调用：Start 里 fcl-web 的
      Active := True 会进入永返不回的 accept 循环（TSocketServer.
      StartAccepting），写在它后面的代码执行不到。 }
    procedure PrintBanner;
    procedure Start;
    procedure Stop;
    { 收到 /lw/shutdown（看护线程正在收尾）。nogui 主循环靠它判断
      "服务已被停掉"，从而正常返回而不是空转 }
    property StopRequested: Boolean read FStopRequested;
    { 服务端面板（lwpanel）用的只读视图 }
    function Cfg: TLWServerConfig;
    function SessionCount: Integer;
    procedure SetVerbose(AValue: Boolean);
    function ExtRootFor(const AVer: string): string;
    function BuildIndexHtml(const AExtVer, AForm, ATheme, ABase, ANonce: string): string;
    { WebSocket（/lw/ws）}
    procedure WSHandlesUpgrade(aRequest: TFPHTTPConnectionRequest;
      var aHandles: Boolean);
    procedure WSUpgrade(aConnection: TFPHTTPConnection;
      aRequest: TFPHTTPConnectionRequest);
    { WebSocket 帧主循环本体。两个 FPC 版本的差别只在外层怎么把连接交进来：
        FPC 3.3.1 有 fphttpserver 的连接升级机制（RegisterUpdateHandler），
        socket 所有权移交给我们，AOwnSocket=True，循环结束自己 Free；
        FPC 3.2.2 没有这套机制，改由 OnRequest 里自己接管（WSRun 后抛
        ELWUpgraded 终止 fcl-web 的响应流程），socket 由连接析构释放，
        AOwnSocket=False。 }
    procedure WSRun(ASock: TSocketStream; aRequest: TFPHTTPConnectionRequest;
      AOwnSocket: Boolean);
    { fphttpserver 的请求级异常回调。只做一件事：把"客户端提前断开"
      这类读/写失败记一行日志 —— 它们已经被 fcl-web 捕获、连接被断开，
      服务器照常服务，但 IDE 调试器会在 raise 处停下来弹框，看起来像
      我们的 bug（见 NOTES 坑 73；EReadError 是同一族在读侧的表现，
      同样无害） }
    procedure HandleRequestError(Sender: TObject; E: Exception);
    property Store: TLWSessionStore read FStore;
    property Config: TLWServerConfig read FCfg;
  end;

function LWDefaultRoot(const APreferVer: string = ''): string;
function LWResolveRoot(const AHint: string; const APreferVer: string = ''): string;
{ 定位客户端运行时文件（lw.js / lw.css）。支持三种部署布局：
  ① <root>/src/client/（标准仓库布局）
  ② <exe目录>/（扁平部署，直接把 lw.js 拷到 exe 旁边）
  ③ <exe目录>/lw/  或  <root>/client/
  都找不到再从 root 向上逐级找 src/client，返回 '' 表示没有。 }
function LWFindClientFile(const AName, ARoot: string): string;

{ 当前请求携带的宿主签发身份（threadvar，在事件处理里读）。
  只有经过宿主 /p/ 反代的请求才有；直连插件监听端口读不到。
  这些值不经过校验，业务层应通过 demo 的 upluginidentity 这类单元
  验签后再用，不要直接信任。 }
function LWIdentityUser: string;
function LWIdentityRoles: string;
function LWIdentityToken: string;
function LWIdentityTs: string;

{ 关停耗时追踪。设 LW_EXIT_TRACE=1 后，Stop / 面板收尾的每一步都往日志
  打一行"距开始多少毫秒"，用来定位"关窗/退出要等好几秒"到底卡在哪一环
  （mips64 这类慢机器上尤其需要实测，靠猜容易改错地方）。
  未设环境变量时全部是空调用，零开销。 }
procedure LWStopTraceBegin;
procedure LWStopTrace(const AText: string);

implementation

const
  LW_POLL_MS = 20000;
  { 与 lwroute 的 LW_ROUTE_IDENTITY_*_HDR 同值。lwhttp 不能 uses lwroute
    （lwroute 已经 uses lwhttp），所以这里各写一份字面量，改头名要两处同步 }
  LW_ID_USER_HDR  = 'X-LW-User';
  LW_ID_ROLES_HDR = 'X-LW-Roles';
  LW_ID_TOKEN_HDR = 'X-LW-Identity-Token';
  LW_ID_TS_HDR    = 'X-LW-Identity-Ts';

threadvar
  { 宿主在 /p/ 反代时签发的身份头（未验签）。业务事件与请求在同一线程，
    所以线程变量能安全传到事件里。请求开头覆盖、finally 清空 —— 连接线程
    会被复用，不清空就会把上一个用户的身份带给下一个请求 }
  GReqIdUser: string;
  GReqIdRoles: string;
  GReqIdToken: string;
  GReqIdTs: string;

function ReqAnyHeader(ARequest: TFPHTTPConnectionRequest;
  const AName: string): string;
begin
  { 3.2.2 把未映射头塞进 CustomHeaders，3.3.1 放进 Headers；
    两处都查一遍，跟 LWReqHeader 的思路一致 }
  Result := Trim(ARequest.GetCustomHeader(AName));
  if Result = '' then
    Result := Trim(ARequest.CustomHeaders.Values[AName]);
end;

function LWIdentityUser: string;
begin
  Result := GReqIdUser;
end;

function LWIdentityRoles: string;
begin
  Result := GReqIdRoles;
end;

function LWIdentityToken: string;
begin
  Result := GReqIdToken;
end;

function LWIdentityTs: string;
begin
  Result := GReqIdTs;
end;

{ 状态行文本统一走 lwbase.LWHTTPStatusText（自带码表，3.2.2/3.3.1 一致） }

{ ---------------- 关停耗时追踪 ---------------- }

var
  GTraceOn: Boolean = False;
  GTraceInit: Boolean = False;
  GTraceT0: QWord = 0;

procedure LWStopTraceBegin;
begin
  if not GTraceInit then
  begin
    GTraceInit := True;
    GTraceOn := GetEnvironmentVariable('LW_EXIT_TRACE') <> '';
  end;
  GTraceT0 := GetTickCount64;
end;

procedure LWStopTrace(const AText: string);
begin
  if GTraceOn then
    LWLogFmt('[exit] %6d ms  %s', [Int64(GetTickCount64 - GTraceT0), AText]);
end;

{ ---------------- 事件耗时剖析（LW_PROF=1 打开） ----------------

  单位：**微秒**。disp = 事件派发（业务代码 + BuildPayload 里的控件树重建），
  json = 把树编码成文本，send = 写 socket。
  为什么不用 GetTickCount64：Windows 上精度 15.6ms，正好和这里的单次事件
  同量级，量出来全是 0/16 两个值，等于没测。计数器的实现统一放在
  lwbase.LWNowUS（Windows 走 QPC，Unix 走 clock_gettime），这里只取时间差。
  默认关闭；打开时每个事件一行，只适合短时间采样。 }
var
  GProfOn: Boolean = False;
  GProfInit: Boolean = False;

function LWProfOn: Boolean;
begin
  if not GProfInit then
  begin
    GProfInit := True;
    GProfOn := GetEnvironmentVariable('LW_PROF') <> '';
  end;
  Result := GProfOn;
end;

{ 单调微秒计数 }
function LWProfNow: Int64;
begin
  Result := LWNowUS;
end;

procedure LWProfLog(const ATag: string; ADisp, AJson, ASend: Int64; ABytes: Integer);
begin
  if not LWProfOn then Exit;
  LWLogFmt('[prof] %s disp=%d us json=%d us send=%d us bytes=%d',
    [ATag, ADisp, AJson, ASend, ABytes]);
end;

{ ---------------- 活着的 WebSocket 连接 ---------------- }

{ 升级成功后 socket 的所有权从 fcl-web 移交给 WSUpgrade 里的帧循环，
  ConnectionHandler 的连接列表里已经找不到它了（aConnection.Socket 被
  置 nil）。停服时普通连接靠 shutdown 叫醒，这条也得照顾到 —— 否则
  WS 线程要等在 WSReadFrame 的 30 秒读超时才醒，退出又变成"卡半分钟"。 }
var
  GWSLock: TRTLCriticalSection;
  GWSSocks: TList = nil;
  GWSActive: LongInt = 0;   { M5：正在运行的 WS 升级线程数，Stop 有界等待 }
  GActiveConns: LongInt = 0; { M6：正在处理的请求数（进程级并发上限） }

procedure LWWSRegister(ASock: TSocketStream);
begin
  InterLockedIncrement(GWSActive);
  if GWSSocks = nil then Exit;
  EnterCriticalSection(GWSLock);
  try
    if GWSSocks.IndexOf(ASock) < 0 then
      GWSSocks.Add(ASock);
  finally
    LeaveCriticalSection(GWSLock);
  end;
end;

procedure LWWSUnregister(ASock: TSocketStream);
begin
  InterLockedDecrement(GWSActive);
  if GWSSocks = nil then Exit;
  EnterCriticalSection(GWSLock);
  try
    GWSSocks.Remove(ASock);
  finally
    LeaveCriticalSection(GWSLock);
  end;
end;

procedure LWWShutdownAll;
var
  i: Integer;
begin
  if GWSSocks = nil then Exit;
  EnterCriticalSection(GWSLock);
  try
    for i := 0 to GWSSocks.Count - 1 do
      try
        { shutdown 只是"叫醒"，不释放 socket —— 释放仍由 WSUpgrade 的
          帧循环自己 Free，这里不能代劳 }
        fpShutdown(TSocket(TSocketStream(GWSSocks[i]).Handle), SHUT_RDWR);
      except
      end;
  finally
    LeaveCriticalSection(GWSLock);
  end;
end;

function LWValidTheme(const ATheme: string): string;
const
  Themes: array[0..5] of string =
    ('classic', 'crisp', 'gray', 'material', 'neptune', 'graphite');
var
  i: Integer;
begin
  Result := LowerCase(Trim(ATheme));
  for i := Low(Themes) to High(Themes) do
    if Result = Themes[i] then Exit;
  Result := 'crisp';
end;

{ 版本段的安全性：它会被拼进路径（<root>\ext-<ver>），必须挡掉路径分隔符
  和 '..'，否则 /ext/..\..\Windows 这类请求能跳出根目录。只放行字母、数字、
  '.'、'_'、'-'，长度也设个上限（真实版本号不会超过 32 字符）。 }
function LWIsSafeExtVer(const AVer: string): Boolean;
var
  i: Integer;
  c: Char;
begin
  Result := False;
  if (AVer = '') or (AVer = '.') or (AVer = '..') or (Length(AVer) > 32) then Exit;
  for i := 1 to Length(AVer) do
  begin
    c := AVer[i];
    if not (((c >= '0') and (c <= '9')) or ((c >= 'a') and (c <= 'z')) or
            ((c >= 'A') and (c <= 'Z')) or (c = '.') or (c = '_') or (c = '-')) then
      Exit;
  end;
  Result := True;
end;

{ ---------- 外壳响应安全：JS 字符串转义 / 参数白名单 / CSP ---------- }

{ 把服务端字符串转成可直接嵌入内联 <script> 的 JS 单引号字符串字面量。
  QuotedStr 只翻倍单引号，不处理反斜杠、双引号、控制字符，更关键的是
  不处理 '<'：攻击串 %3C%2Fscript%3E 解码成 </script> 后会提前闭合脚本
  标签注入新脚本。这里把 < > & / 都写成 JS 转义形式，使原始字节流里
  不出现可闭合标签的序列；同时处理 U+2028/U+2029（JS 的行终止符）。 }
function LWJsString(const S: string): string;
const
  BS = #92;
  SQ = #39;
var
  i: Integer;
  c: Char;
begin
  Result := SQ;
  for i := 1 to Length(S) do
  begin
    c := S[i];
    case c of
      SQ:   Result := Result + BS + SQ;
      '"':  Result := Result + BS + '"';
      BS:   Result := Result + BS + BS;
      '/':  Result := Result + BS + '/';
      '<':  Result := Result + BS + 'u003C';
      '>':  Result := Result + BS + 'u003E';
      '&':  Result := Result + BS + 'u0026';
      #8:   Result := Result + BS + 'b';
      #9:   Result := Result + BS + 't';
      #10:  Result := Result + BS + 'n';
      #12:  Result := Result + BS + 'f';
      #13:  Result := Result + BS + 'r';
      #0..#7, #11, #14..#31, #127:
            Result := Result + BS + 'u' + LowerCase(IntToHex(Ord(c), 4));
    else
      Result := Result + c;
    end;
  end;
  { UTF-8 编码的 U+2028/U+2029：逐字节循环会原样保留，单独替换 }
  Result := StringReplace(Result, #$E2#$80#$A8, BS + 'u2028', [rfReplaceAll]);
  Result := StringReplace(Result, #$E2#$80#$A9, BS + 'u2029', [rfReplaceAll]);
  Result := Result + SQ;
end;

{ 主题名等只进 HTML 属性/URL 的入口参数用的严格标识符白名单。
  只允许 [A-Za-z0-9_]，长度 <= 64 —— 足以覆盖 classic/crisp 等主题名。 }
{ 页面标题写入 <title>：配置里的站点名按 HTML 文本转义，防止标题夹带标签/脚本。 }
function LWTitleHtml(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
  begin
    c := S[i];
    case c of
      '&': Result := Result + '&amp;';
      '<': Result := Result + '&lt;';
      '>': Result := Result + '&gt;';
      '"': Result := Result + '&quot;';
      '''': Result := Result + '&#39;';
    else
      Result := Result + c;
    end;
  end;
end;

function LWIsSafeToken(const S: string): Boolean;
var
  i: Integer;
  c: Char;
begin
  Result := False;
  if (S = '') or (Length(S) > 64) then Exit;
  for i := 1 to Length(S) do
  begin
    c := S[i];
    if not (((c >= '0') and (c <= '9')) or ((c >= 'a') and (c <= 'z')) or
            ((c >= 'A') and (c <= 'Z')) or (c = '_')) then Exit;
  end;
  Result := True;
end;

{ 每份外壳一个随机 nonce（32 位十六进制），与响应头里的 CSP 配对。
  运行时已有 Randomize（lwcaptcha / lwhyper），GUID 另带系统熵。 }
function LWCSPNonce: string;
var
  g: TGUID;
begin
  CreateGUID(g);
  { GUIDToString 形如 {8-4-4-4-12}；去掉大括号与连字符，得到 32 位
    纯十六进制，便于日志比对，也是 CSP nonce 的常见形态 }
  Result := LowerCase(StringReplace(Copy(GUIDToString(g), 2, 36), '-', '', [rfReplaceAll]));
end;

{ CSP 策略。script-src 带 nonce 而非 'unsafe-inline'，所以注入的脚本
  即使混进 HTML 也执行不了；'unsafe-eval' 是 Ext JS 模板编译与 Alpine
  表达式求值所必需，去掉会破坏现有页面。style-src 同理需要
  'unsafe-inline'（Ext JS 大量写内联 style）。connect-src 放行 ws/wss
  供长轮询之外的 WebSocket 通道使用；frame-src 放行 blob: 供 PDF 预览。 }
function LWCSPHeader(const ANonce: string): string;
begin
  Result := 'default-src ''self''; ' +
    'script-src ''self'' ''nonce-' + ANonce + ''' ''unsafe-eval''; ' +
    'style-src ''self'' ''unsafe-inline''; ' +
    'img-src ''self'' data: blob:; ' +
    'font-src ''self'' data:; ' +
    'connect-src ''self'' ws: wss:; ' +
    'frame-src ''self'' blob:; ' +
    'object-src ''none''; ' +
    'base-uri ''self''';
end;

{ 在 ADir 下找 ext-* 目录，返回目录名（'ext-7.6.0' 这种，不含路径）。
  APreferVer 非空时优先精确命中 ext-<APreferVer>；否则只在「有且仅有一个」
  ext-* 目录时返回它 —— 多版本共存时不做猜测，交给调用方严格匹配。
  这样部署时把目录改名成任意 ext-<版本> 名字都能被认出来。 }
function LWFindExtDirIn(const ADir, APreferVer: string): string;
var
  sr: TSearchRec;
  found: Integer;
begin
  Result := '';
  if (ADir = '') or (not DirectoryExists(ADir)) then Exit;
  if APreferVer <> '' then
    if DirectoryExists(IncludeTrailingPathDelimiter(ADir) + 'ext-' + APreferVer) then
      Exit('ext-' + APreferVer);
  found := 0;
  if FindFirst(IncludeTrailingPathDelimiter(ADir) + 'ext-*', faDirectory, sr) = 0 then
  try
    repeat
      if ((sr.Attr and faDirectory) <> 0) and (sr.Name <> '.') and (sr.Name <> '..') then
      begin
        Inc(found);
        if Result = '' then Result := sr.Name;
      end;
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
  if found <> 1 then Result := '';
end;

{ 出站指令 -> 是否需要在同一响应里附带最新组件树。
  modal：模态窗体/对话框要按树画出来；
  refresh：服务端 TTimer 触发完 OnTimer 后推来的刷新指令，浏览器拿树重同步。
  不能对字符串做 Pos('"type":"modal"') —— fpjson 输出的 AsJSON 带空格
  变成带空格的 "type" : "modal"，字面匹配会漏。 }
function CmdCarriesTree(const ACmd: string): Boolean;
var
  d: TJSONData;
  t: TJSONData;
  s: string;
begin
  Result := False;
  if ACmd = '' then Exit;
  try
    d := GetJSON(ACmd);
    try
      if d is TJSONObject then
      begin
        t := TJSONObject(d).Find('type');
        if t <> nil then
        begin
          s := t.AsString;
          Result := SameText(s, 'modal') or SameText(s, 'refresh');
        end;
      end;
    finally
      d.Free;
    end;
  except
    Result := False;
  end;
end;

function LWDefaultRoot(const APreferVer: string): string;
var  d: string;
  i: Integer;
  firstExt: string;
  par, up: string;
begin
  { 不加 --root= 时按以下顺序定位根目录：
    ① 当前工作目录（GetCurrentDir）—— 在哪个目录启动就用哪个目录，
       这也是「把 ext-<版本> 目录和应用放同一目录」最自然的用法；
    ② 从可执行文件目录向上最多 5 层（双击运行 / 从别处启动的兜底）。
    两者都优先挑「ext 目录 + src/client/lw.js 都在」的完整根；若只找到
    ext（客户端脚本缺失），退回第一个含 ext 的候选，保持旧行为不让
    页面彻底起不来。
    ext 目录不按固定版本号认：ext-<APreferVer> 优先，其次是唯一的
    ext-*（见 LWFindExtDirIn），所以任意 ext-<版本> 目录名都能当根。 }
  firstExt := '';
  d := IncludeTrailingPathDelimiter(GetCurrentDir);
  if LWFindExtDirIn(ExcludeTrailingPathDelimiter(d), APreferVer) <> '' then
    { 当前目录里有 ext，就认定它是根 —— 哪怕没有 src/client
      （扁平部署：lw.js 直接拷到 exe 同目录，由 LWFindClientFile 兜底） }
    Exit(ExcludeTrailingPathDelimiter(d));

  d := IncludeTrailingPathDelimiter(ExtractFilePath(ExpandFileName(ParamStr(0))));
  for i := 0 to 5 do
  begin
    if LWFindExtDirIn(ExcludeTrailingPathDelimiter(d), APreferVer) <> '' then
    begin
      if FileExists(d + 'src' + PathDelim + 'client' + PathDelim + 'lw.js') then
        Exit(ExcludeTrailingPathDelimiter(d));
      if firstExt = '' then
        firstExt := d;
    end;
    par := ExcludeTrailingPathDelimiter(d);
    up := ExtractFileDir(par);
    if (up = '') or (up = par) then Break;   { 已到根（/' 或 C:\） }
    d := IncludeTrailingPathDelimiter(up);
  end;
  if firstExt <> '' then
    Result := ExcludeTrailingPathDelimiter(firstExt)
  else
    Result := '';
end;

function LWFindClientFile(const AName, ARoot: string): string;
var
  d, cand, par, up: string;
  i: Integer;
begin
  Result := '';
  if AName = '' then Exit;
  d := IncludeTrailingPathDelimiter(ExtractFilePath(ExpandFileName(ParamStr(0))));
  { ② 扁平部署：exe 同目录 或 exe/lw/ }
  if FileExists(d + AName) then Exit(d + AName);
  if FileExists(d + 'lw' + PathDelim + AName) then
    Exit(d + 'lw' + PathDelim + AName);
  { ① 标准仓库布局 }
  if ARoot <> '' then
  begin
    cand := IncludeTrailingPathDelimiter(ARoot) + 'src' + PathDelim + 'client' + PathDelim + AName;
    if FileExists(cand) then Exit(cand);
    { 扁平部署（推荐）：root\lw\ —— 目录名与 /lw/ URL 前缀、exe\lw\ 惯例一致 }
    cand := IncludeTrailingPathDelimiter(ARoot) + 'lw' + PathDelim + AName;
    if FileExists(cand) then Exit(cand);
    { 旧部署兼容：root\client\ —— 目录名容易被当成"客户端源码目录"，
      语义不清，仅继续识别不再推荐 }
    cand := IncludeTrailingPathDelimiter(ARoot) + 'client' + PathDelim + AName;
    if FileExists(cand) then Exit(cand);
    { ③ 兜底：从 root 向上逐级找 src/client }
    d := IncludeTrailingPathDelimiter(ARoot);
    for i := 0 to 4 do
    begin
      cand := d + 'src' + PathDelim + 'client' + PathDelim + AName;
      if FileExists(cand) then Exit(cand);
      par := ExcludeTrailingPathDelimiter(d);
      up := ExtractFileDir(par);
      if (up = '') or (up = par) then Break;   { 已到根（/ 或 C://） }
      d := IncludeTrailingPathDelimiter(up);
    end;
  end;
end;

function LWResolveRoot(const AHint: string; const APreferVer: string): string;
begin
  { 跨平台：不写死任何盘符/路径。显式 --root= 优先，其次按
    LWDefaultRoot 的规则（cwd → exe 向上），最后退回 exe 所在目录。 }
  if (AHint <> '') and DirectoryExists(AHint) then
    Exit(ExcludeTrailingPathDelimiter(AHint));
  Result := LWDefaultRoot(APreferVer);
  if Result = '' then
    Result := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(ParamStr(0))));
  if Result = '' then
    Result := ExcludeTrailingPathDelimiter(GetCurrentDir);
end;

{ ---------------- TLWHttpServer ---------------- }

{ 当前还活着的连接数。FPC 3.3.1 走 ConnectionHandler（3.2.2 根本没有
  这个类），3.2.2 只有公开的 ConnectionCount 计数器。包一层，
  Stop 里的收尾逻辑就能两个版本共用。 }
function TLWServer.LiveConnections: Integer;
begin
  Result := 0;
  if FHTTP = nil then
    Exit;
  {$IF FPC_FULLVERSION >= 30301}
  if FHTTP.ConnectionHandler <> nil then
    Result := FHTTP.ConnectionHandler.GetActiveConnectionCount;
  {$ELSE}
  Result := FHTTP.ConnectionCount;
  {$ENDIF}
end;

procedure TLWHttpServer.AbortConnections;
{$IF FPC_FULLVERSION >= 30301}
var
  h: TFPHTTPServerConnectionHandler;
  lst: TThreadList;
  L: TList;
  i: Integer;
  c: TFPHTTPConnection;
{$ENDIF}
begin
  {$IF FPC_FULLVERSION >= 30301}
  if ConnectionHandler = nil then Exit;
  { ① 先 shutdown 每个活跃连接：这是唯一能立刻叫醒阻塞在 select/recv
       里的连接线程的办法（见类声明处的注释）。fd 无效时 fpShutdown
       只是返回 -1，忽略即可。 }
  if ConnectionHandler is TFPHTTPServerConnectionListHandler then
  begin
    h := ConnectionHandler;
    lst := TFPHTTPServerConnectionListHandler(h).List;
    if lst <> nil then
    begin
      L := lst.LockList;
      try
        for i := 0 to L.Count - 1 do
        begin
          c := TFPHTTPConnection(L[i]);
          if (c <> nil) and (c.Socket <> nil) then
          begin
            try
              fpShutdown(TSocket(c.Socket.Handle), SHUT_RDWR);
            except
            end;
          end;
        end;
      finally
        lst.UnlockList;
      end;
    end;
  end;
  { ② 再走 fcl-web 自己的 CloseSockets（顺带把 keep-alive 标记清掉） }
  try
    ConnectionHandler.CloseSockets;
  except
  end;
  {$ELSE}
  { 3.2.2 没有 ConnectionHandler：连接线程列表是 TFPCustomHttpServer 的私有
    字段，外部（含子类）都拿不到，没法逐个 shutdown。好在这个版本的
    fphttpserver 是一连接一请求、不做 keep-alive —— 请求处理完连接线程
    自己就退，不存在"阻塞在 select 上等下一个请求"的空闲连接，所以这里
    只需要处理 WebSocket（它们已经不在 fcl-web 的连接列表里，见 ③）。 }
  {$ENDIF}
  { ③ WebSocket 连接不在 ConnectionHandler 的列表里，单独叫醒 }
  LWWShutdownAll;
end;

{ ---------------- TLWSweepThread ---------------- }

constructor TLWSweepThread.Create(AStore: TLWSessionStore; AMinutes: Integer);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FStore := AStore;
  FMinutes := AMinutes;
end;

procedure TLWSweepThread.Execute;
var
  i: Integer;
begin
  while not Terminated do
  begin
    { 一分钟一轮。用 250ms 切片等，停服时最多耽误 250ms 而不是 1 秒 }
    for i := 1 to 240 do
    begin
      if Terminated then Exit;
      Sleep(250);
    end;
    try
      LWDownloadSweep(30);   { 没人取的下载令牌 30 分钟后作废 }
      if FStore.Sweep(FMinutes) > 0 then
        LWLog('[lw] idle sessions swept');
    except
      on E: Exception do   { 低危：不再静默吞异常 }
        LWLog('[lw] sweeper 异常: ' + E.ClassName + ': ' + E.Message);
    end;
  end;
end;

{ ---------------- TLWServer ---------------- }

procedure TLWShutdownWatch.Execute;
begin
  while not Terminated do
  begin
    if FServer.FStopRequested then
    begin
      { 300ms 让刚才那条 200 应答先写回对端：Stop ③ 会 AbortConnections，
        抢在发送前面就把连接掐了，lwhyper 那边会看到"连接被重置"而不是回执 }
      Sleep(300);
      LWLog('[lw] /lw/shutdown 已受理，优雅退出中');
      try
        FServer.Stop;
      except
        on E: Exception do
          LWLog('警告: 优雅退出时出错: ' + E.Message);
      end;
      Exit;
    end;
    Sleep(100);
  end;
end;

constructor TLWServer.Create(const ACfg: TLWServerConfig; AFactory: TLWFormFactory;
  ALister: TLWFormLister);
begin
  inherited Create;
  FCfg := ACfg;
  FFactory := AFactory;
  FLister := ALister;
  FStore := TLWSessionStore.Create;
  FStartedAt := Now;
  { 根目录下只有一个 ext-* 时就记下它：部署时目录名跟 DefaultExt 对不上
    （ext 目录名与默认版本对不上、或只部署精简版）也能直接跑。传 '' 而不是
    DefaultExt —— 多版本共存时必须严格按版本号匹配，不能因为「默认版本
    存在」就把别的版本号也指到它上面。 }
  if FCfg.ExtDir = '' then
    FSingleExtDir := LWFindExtDirIn(FCfg.Root, '')
  else
    FSingleExtDir := '';
  FRunDone := RTLEventCreate;
end;

destructor TLWServer.Destroy;
begin
  LWStopTrace('Destroy 进入（Stop 幂等，这里通常是空转）');
  { 看护线程可能正停在 Stop 里面（/lw/shutdown 路径）：必须等它说完，
    否则这边接着拆 FHTTP/FStore 会和它撞上。它没被触发时靠 Terminate
    叫醒，最多 100ms }
  if FShutdownWatch <> nil then
  begin
    FShutdownWatch.Terminate;
    FShutdownWatch.WaitFor;
    FreeAndNil(FShutdownWatch);
  end;
  Stop;
  LWStopTrace('Destroy ① Stop 完毕');
  FStore.Free;
  LWStopTrace('Destroy ② 会话仓库已释放');
  if FRunDone <> nil then
  begin
    RTLEventDestroy(FRunDone);
    FRunDone := nil;
  end;
  inherited Destroy;
end;

function TLWServer.Cfg: TLWServerConfig;
begin
  Result := FCfg;
end;

procedure TLWServer.SetVerbose(AValue: Boolean);
begin
  FCfg.Verbose := AValue;
end;

function TLWServer.SessionCount: Integer;
begin
  if FStore <> nil then
    Result := FStore.Count
  else
    Result := 0;
end;

function TLWServer.ExtRootFor(const AVer: string): string;
var
  v, exact: string;
begin
  { 配置文件指定了 ext-js 目录就以它为准：一个部署一般只带一个 ext 版本，
    按版本再分目录反而多一层歧义。 }
  if FCfg.ExtDir <> '' then
    Exit(IncludeTrailingPathDelimiter(FCfg.ExtDir));
  v := AVer;
  if v = '' then v := FCfg.DefaultExt;
  exact := IncludeTrailingPathDelimiter(FCfg.Root) + 'ext-' + v;
  { ① 正常情况：<root>\ext-<版本> 存在就用它（多版本并存时各走各的）
    ② 目录名对不上：根目录下只有一个 ext-* 目录，就用那个 —— 这样把
       ext 目录名与版本号不一致、或只部署精简版都能跑，
       版本号不再需要改源码。 }
  if DirectoryExists(exact) or (FSingleExtDir = '') then
    Result := exact
  else
    Result := IncludeTrailingPathDelimiter(FCfg.Root) + FSingleExtDir;
end;

{ 某个 ext 目录下是否存在相对路径 ARel（'/' 分隔） }
function TLWServer.ExtFileExists(const AVer, ARel: string): Boolean;
var
  p: string;
begin
  p := StringReplace(ARel, '/', PathDelim, [rfReplaceAll]);
  Result := FileExists(IncludeTrailingPathDelimiter(ExtRootFor(AVer)) + p);
end;

function TLWServer.FindSingleExtDir: string;
begin
  Result := FSingleExtDir;
end;

{ 主题 CSS 三件套在不在。新版 Ext 可能删掉某个主题（比如 7.6 之后
  classic 改名），请求的主题没 CSS 就退到还在的，避免整页没样式。 }
function TLWServer.PickTheme(const AVer, ATheme: string): string;
const
  Fallback: array[0..2] of string = ('crisp', 'classic', 'neptune');
var
  i: Integer;
begin
  Result := LWValidTheme(ATheme);
  if ExtFileExists(AVer, 'build/classic/theme-' + Result + '/resources/theme-' +
    Result + '-all.css') then
    Exit;
  for i := Low(Fallback) to High(Fallback) do
    if ExtFileExists(AVer, 'build/classic/theme-' + Fallback[i] + '/resources/theme-' +
      Fallback[i] + '-all.css') then
      Exit(Fallback[i]);
  { 一个都没有：保持用户要的，404 至少能看出是主题名不对 }
  Result := LWValidTheme(ATheme);
end;

{ 本机对外的 IPv4 —— 手机/平板该填的那个地址。
  用 UDP connect 探路：UDP 的 connect 不发任何包，只让内核按路由选出口网卡，
  随后 getSockName 读回本端地址。比 gethostbyname 靠谱（多网卡 + 虚拟网卡
  的机器上后者经常只回 127.0.0.1 或回一个错网段的地址）。 }
function LWOutboundIPv4: string;
var
  s: TSocket;
  sa: TInetSockAddr;
  len: TSockLen;
begin
  Result := '';
  s := fpSocket(AF_INET, SOCK_DGRAM, 0);
  if s = -1 then Exit;
  try
    FillChar(sa, SizeOf(sa), 0);
    sa.sin_family := AF_INET;
    sa.sin_port := htons(53);
    sa.sin_addr.s_addr := StrToNetAddr('8.8.8.8').s_addr;
    if fpConnect(s, @sa, SizeOf(sa)) = 0 then
    begin
      len := SizeOf(sa);
      if fpGetSockName(s, @sa, @len) = 0 then
        Result := NetAddrToStr(sa.sin_addr);
    end;
  finally
    CloseSocket(s);
  end;
end;

procedure TLWServer.PrintBanner;
var
  s, lanip, scheme: string;
  sr: TSearchRec;
begin
  if FCfg.UseSSL then scheme := 'https' else scheme := 'http';
  LWLogRaw('');
  LWLogRaw('  lazarusWeb ' + LW_VERSION);
  LWLogRaw('  --------------------------------------------------');
  LWLogRaw('  Root      : ' + FCfg.Root);
  if SameText(FCfg.DefaultClient, 'alpine') then
  begin
    { Alpine.js 渲染层：样式内置（lw-alpine.css），不依赖 ext-<版本> 目录 }
    if FCfg.ClientExplicit then
       LWLogRaw(LWLangFmt('  Client    : alpine（Alpine.js %s）   (切换: /?client=ext)',
      //LWLogRaw(LWLangFmt('  Client    : alpine（Alpine.js %s，无需 ext 目录）   (切换: /?client=ext)',
        [ALPINE_VERSION]))
    else
      LWLogRaw(LWLangFmt('  Client    : alpine（Alpine.js %s，自动探测优先）   (切换: /?client=ext)',
        [ALPINE_VERSION]));
    LWLogRaw('  Form      : ' + FCfg.DefaultForm);
    LWLogRaw('  Listen    : ' + scheme + '://127.0.0.1:' + IntToStr(FCfg.Port) + '/');
    { 手机/平板访问要用局域网地址，横幅里直接给出来 —— 只写 127.0.0.1 时
      很容易照着输，结果手机永远打不开（本机回环地址） }
    lanip := LWOutboundIPv4;
    if (lanip <> '') and (lanip <> '127.0.0.1') then
      LWLogRaw('  LAN       : ' + scheme + '://' + lanip + ':' + IntToStr(FCfg.Port) +
        LWLangText('/   <- 手机/平板用这个地址'));
      { 全设备同时打不开的头号原因不是代码：Windows 防火墙规则只落在另一种
        网络配置文件上（这台电脑从“公用网络”变成“专用网络”后，原有放行失效，
        而 127.0.0.1 走回环不受影响，于是“本机能开、手机全打不开”）。 }
      LWLogRaw(LWLangText('              仍打不开？管理员运行 tools\allow-firewall.bat' +
        '（放行 专用+公用 两种配置文件）'));
    if FCfg.UseSSL then
      LWLogRaw(LWLangText('  TLS       : 开（自签证书时浏览器会告警，点“继续访问”即可；' +
        '相机取景需 https 或 localhost）'));
  end
  else
  begin
    if FCfg.ClientExplicit then
      LWLogRaw(LWLangText('  Client    : ext（Ext JS）   (切换: /?client=alpine)'))
    else
      LWLogRaw(LWLangText('  Client    : ext（Ext JS，自动探测：未找到 alpine.min.js）   (切换: /?client=alpine)'));
    if FCfg.ExtDir <> '' then
      LWLogRaw(LWLangFmt('  Ext       : %s  (配置文件 extdir)',
        [IncludeTrailingPathDelimiter(FCfg.ExtDir)]))
    else
    begin
      LWLogRaw(LWLangFmt('  Ext       : %s  (版本 %s)',
        [ExtRootFor(FCfg.DefaultExt), FCfg.DefaultExt]));
      { 目录名跟版本号不一致时提示一句，免得以后看到 "/ext/<版本>/..." 犯迷糊 }
      if (FSingleExtDir <> '') and (FSingleExtDir <> 'ext-' + FCfg.DefaultExt) then
        LWLogRaw(LWLangFmt('              根目录下只有 %s，按它提供所有版本号的请求',
          [FSingleExtDir]));
    end;
    if not ExtFileExists(FCfg.DefaultExt, 'build/ext-all.js') then
      LWLogRaw(LWLangFmt('  警告      : %s 不存在，页面会白屏',
        [ExtRootFor(FCfg.DefaultExt) + PathDelim + 'build' + PathDelim + 'ext-all.js']));
    LWLogRaw('  Form      : ' + FCfg.DefaultForm);
    LWLogRaw('  Listen    : ' + scheme + '://127.0.0.1:' + IntToStr(FCfg.Port) + '/');
    lanip := LWOutboundIPv4;
    if (lanip <> '') and (lanip <> '127.0.0.1') then
      LWLogRaw('  LAN       : ' + scheme + '://' + lanip + ':' + IntToStr(FCfg.Port) +
        LWLangText('/   <- 手机/平板用这个地址'));
      { 全设备同时打不开的头号原因不是代码：Windows 防火墙规则只落在另一种
        网络配置文件上（这台电脑从“公用网络”变成“专用网络”后，原有放行失效，
        而 127.0.0.1 走回环不受影响，于是“本机能开、手机全打不开”）。 }
      LWLogRaw(LWLangText('              仍打不开？管理员运行 tools\allow-firewall.bat' +
        '（放行 专用+公用 两种配置文件）'));
    { 根目录里有多个 ext-* 时列出来：?ext=<版本> 可以逐个切（默认走 DefaultExt）}
    if FCfg.ExtDir = '' then
    begin
      s := '';
      if FindFirst(IncludeTrailingPathDelimiter(FCfg.Root) + 'ext-*', faDirectory, sr) = 0 then
      try
        repeat
          if ((sr.Attr and faDirectory) <> 0) and (sr.Name <> '.') and (sr.Name <> '..') then
            s := s + '  ' + sr.Name;
        until FindNext(sr) <> 0;
      finally
        FindClose(sr);
      end;
      if s <> '' then
        LWLogRaw(LWLangFmt('  Ext dirs  :%s   (切换: /?ext=<版本>)', [s]));
    end;
    LWLogRaw(LWLangFmt('  Theme      : %s   (切换: /?theme=gray 等)',
      [PickTheme(FCfg.DefaultExt, FCfg.Theme)]));
  end;
  if FCfg.LoginForm <> '' then
    LWLogRaw(LWLangFmt('  Login      : %s（未认证会话先显示登录窗体）', [FCfg.LoginForm]));
  LWLogRaw('  --------------------------------------------------');
  if FCfg.NoUI then
    LWLogRaw(LWLangText('  无窗口模式（--nogui），Ctrl+C 退出'))
  else
    LWLogRaw(LWLangText('  关闭面板窗口 = 隐藏到系统托盘；结束服务请用面板菜单「退出」'));
  LWLogRaw('');
end;

procedure TLWServer.Start;
begin
  LWSetServerStopping(False);
  FStopping := False;
  FHTTP := TLWHttpServer.Create(nil);
  FHTTP.Port := FCfg.Port;
  { TLS（纯 FPC）：UseSSL 打开后，fcl-web 的 socket handler 在 accept 时做
    SSL 握手，HTTP/WS/上传的 OnRequest 管线一行都不用改。证书不指定就用
    handler 自带的自签生成器（opensslsockets.InitContext -> CreateSelfSignedCertificate），
    所以零配置文件也能立刻起 HTTPS；正式用再给 SSLCertFile/SSLKeyFile。 }
  if FCfg.UseSSL then
  begin
    FHTTP.UseSSL := True;
    if FCfg.SSLHost <> '' then
      FHTTP.CertificateData.HostName := FCfg.SSLHost;
    if FCfg.SSLCertFile <> '' then
      FHTTP.CertificateData.Certificate.FileName := FCfg.SSLCertFile;
    if FCfg.SSLKeyFile <> '' then
      FHTTP.CertificateData.PrivateKey.FileName := FCfg.SSLKeyFile;
  end;
  { 每连接一个线程。3.3.1 用枚举 ThreadMode，3.2.2 只有一个布尔开关 }
  {$IF FPC_FULLVERSION >= 30301}
  FHTTP.ThreadMode := tmThread;
  {$ELSE}
  FHTTP.Threaded := True;
  {$ENDIF}
  FHTTP.QueueSize := 64;
  { accept 循环的超时。默认 0 = 阻塞在 accept() 里直到有人连进来，
    于是 Active := False 只是把 FAccepting 置 False，循环却还要等下一个
    连接才醒 —— 关窗时进程就这么吊着（NOTES 坑 44）。给个 250ms 的
    select 超时，循环每 250ms 看一次标志，停服时立刻退出。
    新连接的处理没有延迟：select 一有数据就返回。 }
  FHTTP.AcceptIdleTimeout := 250;
  FHTTP.OnRequest := @HandleRequest;
  { 请求级异常：客户端中途断开/中止请求时向死 socket 写响应会抛
    EWriteError/ESocketError，fcl-web 已捕获并断开该连接（不影响服务），
    这里只记日志，方便在 --log 里确认"这是断连不是故障" }
  FHTTP.OnRequestError := @HandleRequestError;
  { WebSocket：升级 /lw/ws。握手与帧循环见 WSUpgrade/WSRun。
    FPC 3.3.1 起 fphttpserver 原生支持连接升级：注册处理器后，命中
    Upgrade: websocket 的连接被标记 IsUpgraded、socket 所有权移交给
    WSUpgrade；FPC 3.2.2 没有这套机制（fphttpserver 里连
    RegisterUpdateHandler 都没有），改由 HandleRequest 自己接管，
    见那里 {$IF FPC_FULLVERSION < 30301} 的分支。 }
  {$IF FPC_FULLVERSION >= 30301}
  FHTTP.RegisterUpdateHandler('websocket', @WSHandlesUpgrade, @WSUpgrade);
  {$ENDIF}

  { 清扫线程必须在 Active := True 之前起：Active := True 一进 accept
    循环就不返回，写在它后面的代码要等服务停了才执行（早期版本就是这么
    写的，等于会话过期清理从来没跑过） }
  FSweeper := TLWSweepThread.Create(FStore, FCfg.SessionTimeoutMin);
  FSweeper.Start;

  { /lw/shutdown 的看护线程。同样必须赶在 Active := True 之前起。
    令牌为空时不建线程 —— 普通应用连这个退出端点都没有，也就用不着看护 }
  if FCfg.ShutdownToken <> '' then
  begin
    FShutdownWatch := TLWShutdownWatch.Create(True);
    FShutdownWatch.FServer := Self;
    FShutdownWatch.Start;
  end;

  FStartCalled := True;
  try
    FHTTP.Active := True;   { 阻塞在 accept 循环里，直到 Stop }
  finally
    FRunFinished := True;
    RTLEventSetEvent(FRunDone);
  end;
end;

procedure TLWServer.Stop;
var
  i: Integer;
begin
  { 幂等：关窗时 OnClose 调一次，TLWServer.Destroy 里还会再调一次 }
  if FStopping then Exit;
  FStopping := True;
  LWStopTraceBegin;

  { ① 先叫醒挂起的长轮询。它们卡在 WaitCommand 里最长 20 秒，
       不叫醒的话下面释放 HTTP 服务器会一直等这些连接线程收工，
       关窗就变成"等半天"。 }
  LWSetServerStopping(True);
  { 审计：叫醒所有会话挂起的轮询等待，避免 Store.Destroy 时还有请求线程
    握着会话引用（UAF 防护由 WaitAllIdle 兜底，这里让它们尽快退出） }
  if FStore <> nil then FStore.PrepareShutdown;
  LWStopTrace('Stop ① 长轮询已置退出标志');

  { ② 清扫线程：切片 250ms，最多耽误 250ms }
  if FSweeper <> nil then
  begin
    FSweeper.Terminate;
    FSweeper.WaitFor;
    FreeAndNil(FSweeper);
  end;
  LWStopTrace('Stop ② 清扫线程已结束');

  if FHTTP <> nil then
  begin
    { ③ 关监听：accept 循环最多 250ms 后自己退出 }
    try
      FHTTP.Active := False;
    except
      on E: Exception do
        LWLog('警告: 停止监听时出错: ' + E.Message);
    end;
    LWStopTrace('Stop ③ 监听已关闭');
    { ④ 还挂着的连接（浏览器 keep-alive、正在读一半的请求）直接断掉。
         不主动断的话，下面 Free 里那套 WaitForRequests 会按 10×100ms
         的节奏空等一秒多才轮到 CloseSockets —— 关窗白白慢一拍 }
    FHTTP.AbortConnections;
    LWStopTrace('Stop ④ 残留连接已断开');
    { M5：等 WS 升级线程收工（有界 3 秒），避免随后释放 FHTTP/会话时
      WS 线程还在读会话或写 socket }
    i := 0;
    while (GWSActive > 0) and (i < 60) do
    begin
      Sleep(50);
      Inc(i);
    end;
    if GWSActive > 0 then
      LWLog('[warn] Stop: 仍有 ' + IntToStr(GWSActive) + ' 条 WS 线程未退出');
    { ⑤ 等 Start 真的返回再释放。少了这一步，accept 线程可能在
         FHTTP 已经被释放之后才回到循环里，踩空指针抛 Access violation }
    if FStartCalled and (not FRunFinished) then
    begin
      RTLEventWaitFor(FRunDone, 3000);
      if not FRunFinished then
        LWLog('警告: 监听线程 3 秒内没有退出，跳过服务器清理（内存泄漏但可安全退出）');
    end;
    LWStopTrace('Stop ⑤ Start 已返回');
    if (not FStartCalled) or FRunFinished then
    begin
      { ⑥ 释放 HTTP 服务器。这里有两个坑，都是 fcl-web 内部的：
         1) TFPCustomHttpServer.Destroy 在连接列表非空时会调
            WaitForRequests(High(Integer)) —— 无限等，而个别连接线程
            可能还睡在自己的读超时里（实测浏览器连过之后能干等
            10~29 秒）；
         2) 就算跳过析构，把还活着的连接线程留在进程里，收尾阶段
            （停服务 -> 释放会话 -> RTL 退出）也可能被它拖住几十秒
            （实测一次 33 秒）。
         所以先给 1 秒宽限（shutdown 之后绝大多数连接 50ms 内就收工，
         通常这里一次都不循环就过去了），还没走完就直接结束进程：
         退出这一刻没有任何必须保住的资源，让 OS 回收远比让用户
         盯着关不掉的窗口划算。 }
      i := 0;
      while (i < 20) and (LiveConnections > 0) do
      begin
        Sleep(50);
        Inc(i);
      end;
      if LiveConnections > 0 then
      begin
        LWStopTrace('Stop ⑥ 仍有 ' + IntToStr(LiveConnections) +
          ' 个连接没退，直接结束进程');
        FHTTP := nil;
        Halt(0);
      end
      else
        FreeAndNil(FHTTP);
    end
    else
      FHTTP := nil;   { 线程还卡在里面：宁可泄漏，也不能在它脚下拆对象 }
    LWStopTrace('Stop ⑥ HTTP 服务器已释放');
  end;
  LWStopTrace('Stop 结束');
end;

procedure TLWServer.Reply(const AText, AMime: string; ACode: Integer;
  var AResponse: TFPHTTPConnectionResponse);
begin
  AResponse.Code := ACode;
  {$IF FPC_FULLVERSION >= 30301}
  AResponse.CodeText := GetHTTPStatusText(ACode);   { 3.3.1 原生，与合并前一致 }
  {$ELSE}
  AResponse.CodeText := LWHTTPStatusText(ACode);    { 3.2.2 无此函数，用自带码表 }
  {$ENDIF}
  AResponse.ContentType := AMime;
  AResponse.Content := AText;
end;

procedure TLWServer.ServeFile(const AFullPath: string; var AResponse: TFPHTTPConnectionResponse);
var
  fs: TFileStream;
begin
  if not FileExists(AFullPath) then
  begin
    Reply('404 not found: ' + ExtractFileName(AFullPath), 'text/plain; charset=utf-8', 404, AResponse);
    Exit;
  end;
  try
    fs := TFileStream.Create(AFullPath, fmOpenRead or fmShareDenyWrite);
  except
    Reply('500 cannot open ' + ExtractFileName(AFullPath), 'text/plain; charset=utf-8', 500, AResponse);
    Exit;
  end;
  AResponse.Code := 200;
  AResponse.CodeText := 'OK';
  AResponse.ContentType := LWMimeOf(AFullPath);
  { lw.js/lw.css 是浏览器端运行时，改动频繁 —— 禁止缓存，避免用户
    浏览器拿着旧版运行时对不上服务端（表现为按钮点了没反应、新控件
    渲染成占位框等"时灵时不灵"的怪象） }
  AResponse.SetCustomHeader('Cache-Control', 'no-store');
  AResponse.ContentStream := fs;
  AResponse.FreeContentStream := True;
end;

procedure TLWServer.ServeExt(const APath: string; var AResponse: TFPHTTPConnectionResponse);
var
  rest, ver, rel, full: string;
  p: Integer;
begin
  { /ext/<版本>/build/ext-all.js  ->  <root>\ext-<版本>\build\ext-all.js }
  rest := Copy(APath, 6, MaxInt);
  p := Pos('/', rest);
  if p <= 0 then
  begin
    Reply('400 bad ext path', 'text/plain; charset=utf-8', 400, AResponse);
    Exit;
  end;
  ver := Copy(rest, 1, p - 1);
  rel := Copy(rest, p + 1, MaxInt);
  rel := StringReplace(rel, '/', PathDelim, [rfReplaceAll]);
  { 版本段和相对路径都会拼进文件名，必须挡掉越界：版本只放行
    [0-9A-Za-z._-]，相对路径不许有 '..' 和盘符。 }
  if (not LWIsSafeExtVer(ver)) or (rel = '') or
     (Pos('..', rel) > 0) or (Pos(':', rel) > 0) then
  begin
    Reply('403 forbidden', 'text/plain; charset=utf-8', 403, AResponse);
    Exit;
  end;
  { 版本目录必须真实存在（ExtDir 模式下所有版本都落到同一目录，
    ExtRootFor 已经把它换掉了）。不再维护版本白名单：7.6.0、8.0.0
    甚至 ext-custom 这样自己起的目录名都能用。 }
  if (FCfg.ExtDir = '') and (not DirectoryExists(ExtRootFor(ver))) then
  begin
    Reply('404 unknown ext version: ' + ver, 'text/plain; charset=utf-8', 404, AResponse);
    Exit;
  end;
  full := IncludeTrailingPathDelimiter(ExtRootFor(ver)) + rel;
  ServeFile(full, AResponse);
end;

function TLWServer.BuildIndexHtml(const AExtVer, AForm, ATheme, ABase, ANonce: string): string;
var
  ver, th: string;
  hasChartCss, hasChartJs: Boolean;
begin
  { 版本号不再归一化成固定值：?ext=7.6.0 就按 7.6.0 找目录（ExtRootFor 负责
    落到 ext-7.6.0，或在只有一个 ext 目录时落到那个目录）。不合法的版本段
    （带路径分隔符等）退回默认版本，避免拼出越界路径。 }
  ver := Trim(AExtVer);
  if not LWIsSafeExtVer(ver) then ver := FCfg.DefaultExt;
  th := PickTheme(ver, ATheme);
  { charts 包按「磁盘上有没有」决定注入：Ext 6.5 以来 charts.js 与
    charts-all.css 的路径一直没变，7.0.0 其实也有，所以不再按版本号判断。
    charts CSS 用 crisp 变体：图表配色是自包含的，配哪个主题都协调 }
  hasChartCss := ExtFileExists(ver,
    'build/packages/charts/classic/crisp/resources/charts-all.css');
  hasChartJs := ExtFileExists(ver, 'build/packages/charts/classic/charts.js');
  { 注意：必须分步拼接，不能写成一条 "常量 + 运行时值 + 常量 + ..." 的长链。
    本机 FPC 3.3.1 (2026-11-07 trunk) 编译器在这种链式折叠 + {$codepage utf8}
    组合下会丢字节：字面量末尾的 ":" ">" 和 LineEnding 的 "\n" 都会被吃掉，
    浏览器端 LW.start(...) 变成非法 JS，页面只剩白块。
    分步（s := s + ...）实测逐字节正确，见 docs/NOTES.md 坑 22。 }
  Result := '<!DOCTYPE html>';
  Result := Result + LineEnding + '<html lang="' + LWLangGet + '"><head><meta charset="utf-8">';
  Result := Result + LineEnding + '<meta name="viewport" content="width=device-width, initial-scale=1">';
  Result := Result + LineEnding + '<title>' + LWTitleHtml(FCfg.Title) + '</title>';
  { ABase：外壳资源的前缀。直接访问为 '/'（与旧行为逐字节一致）；
    经 lwroute 代理时为 /p/<插件名>/（X-Forwarded-Prefix），
    资源 URL 落在代理前缀下再被剥前缀转发回本进程 }
  Result := Result + LineEnding + '<link rel="icon" href="' + ABase + 'favicon.ico" type="image/x-icon">';
  Result := Result + LWPWAHeadHtml(ABase);
  Result := Result + LineEnding + '<link rel="stylesheet" href="' + ABase + 'ext/' + ver + '/build/classic/theme-' + th + '/resources/theme-' + th + '-all.css">';
  if hasChartCss then
  begin
    Result := Result + LineEnding + '<link rel="stylesheet" href="' + ABase + 'ext/' + ver + '/build/packages/charts/classic/crisp/resources/charts-all.css">';
  end;
  Result := Result + LineEnding + '<link rel="stylesheet" href="' + ABase + 'lw/lw.css?v=' + LW_VERSION + '">';
  Result := Result + LineEnding + '<script src="' + ABase + 'ext/' + ver + '/build/ext-all.js"></script>';
  if hasChartJs then
  begin
    Result := Result + LineEnding + '<script src="' + ABase + 'ext/' + ver + '/build/packages/charts/classic/charts.js"></script>';
  end;
  Result := Result + LineEnding + '<script src="' + ABase + 'lw/lw-hw.js?v=' + LW_VERSION + '"></script>';
  Result := Result + LineEnding + '<script src="' + ABase + 'lw/lw.js?v=' + LW_VERSION + '"></script>';
  Result := Result + LineEnding + '<script nonce="' + ANonce +
    '">window.__LW_LANG={"code":' + LWJsString(LWLangGet) +
    ',"t":' + LWLangJsonFor(LWLangGet, FCfg.Root) + '};</script>';
  Result := Result + LineEnding + '</head><body>';
  Result := Result + LineEnding + '<div id="lw-busy"></div>';
  Result := Result + LineEnding + '<div id="lw-splash"><div class="lw-splash-box">' +
    LWLangText('正在连接 lazarusWeb 服务端…') + '</div></div>';
  Result := Result + LineEnding + '<script nonce="' + ANonce +
    '">LW.start({form:' + LWJsString(AForm) + ',ext:' + LWJsString(ver) + '});</script>';
  Result := Result + LWPWAScriptHtml(ABase);
  Result := Result + LineEnding + '</body></html>';
end;

procedure TLWServer.ServeIndex(const AExtVer, AForm, ATheme, ABase: string;
  var AResponse: TFPHTTPConnectionResponse);
var
  nonce: string;
begin
  nonce := LWCSPNonce;
  Reply(BuildIndexHtml(AExtVer, AForm, ATheme, ABase, nonce),
    'text/html; charset=utf-8', 200, AResponse);
  AResponse.SetCustomHeader('Content-Security-Policy', LWCSPHeader(nonce));
end;

{ ---------------- Alpine.js 客户端外壳（?client=alpine） ----------------
  与 Ext 版同一套 /lw/api/* 协议，只是页面壳换成：
    alpine.min.js（defer，本地文件，不走 CDN）+ lw-alpine.js/lw-alpine.css。
  外壳 UI（遮罩/对话框/toast/忙条）用 Alpine store + 指令声明在静态标记里，
  业务控件树由 lw-alpine.js 动态渲染。注意坑 22：分步拼接，别折叠成长链。 }
function TLWServer.BuildAlpineHtml(const AForm, ABase, ANonce: string): string;
var
  s, lang, dict: string;
begin
  { 界面语言：html lang 属性给浏览器（拼写检查/朗读/字体选择都看它），
    字典给药 JS。dict 只含 lwclient 域，几十条，直出不心疼。 }
  lang := LWLangGet;
  dict := LWLangJsonFor(lang, FCfg.Root);
  s := '<!DOCTYPE html>';
  s := s + LineEnding + '<html lang="' + lang + '"><head><meta charset="utf-8">';
  s := s + LineEnding + '<meta name="viewport" content="width=device-width, initial-scale=1">';
  s := s + LineEnding + '<title>' + LWTitleHtml(FCfg.Title) + '</title>';
  s := s + LineEnding + '<link rel="icon" href="' + ABase + 'favicon.ico" type="image/x-icon">';
  s := s + LWPWAHeadHtml(ABase);
  s := s + LineEnding + '<link rel="stylesheet" href="' + ABase + 'lw/lw.css?v=' + LW_VERSION + '">';
  s := s + LineEnding + '<link rel="stylesheet" href="' + ABase + 'lw/lw-alpine.css?v=' + LW_VERSION + '">';
  s := s + LineEnding + '<script src="' + ABase + 'lw/alpine.min.js" defer></script>';
  s := s + LineEnding + '<script nonce="' + ANonce +
    '">window.__LW_LANG={"code":' + LWJsString(lang) + ',"t":' + dict + '};</script>';
  s := s + LineEnding + '<script src="' + ABase + 'lw/lw-hw.js?v=' + LW_VERSION + '"></script>';
  s := s + LineEnding + '<script src="' + ABase + 'lw/lw-alpine.js?v=' + LW_VERSION + '"></script>';
  s := s + LineEnding + '</head><body>';
  s := s + LineEnding + '<div id="lw-busy" x-data x-show="$store.lw.busy > 0" style="display:none"></div>';
  s := s + LineEnding + '<div id="lw-splash" x-data x-show="$store.lw.splash">';
  s := s + LineEnding + '<div class="lw-splash-box" x-text="$store.lw.splash">' +
    LWLangText('正在连接 lazarusWeb 服务端…') + '</div>';
  s := s + LineEnding + '</div>';
  s := s + LineEnding + '<div id="lw-root"></div>';
  { 会话级遮罩（LWShowScreenMask）—— 顶层指令必须在 x-data 作用域内 }
  s := s + LineEnding + '<div x-data>';
  s := s + LineEnding + '<template x-if="$store.lw.mask.show">';
  s := s + LineEnding + '<div class="lw-mask" @click="$store.lw.mask.show = false"><div class="lw-mask-box"><div class="lw-mask-spin"></div>';
  s := s + LineEnding + '<div class="lw-mask-text" x-text="$store.lw.mask.text"></div></div></div>';
  s := s + LineEnding + '</template>';
  s := s + LineEnding + '</div>';
  { 轻提示（ShowToast）：右上角弹几秒消失 }
  s := s + LineEnding + '<div class="lw-toast-wrap" x-data x-show="$store.lw.toasts.length > 0">';
  s := s + LineEnding + '<template x-for="t in $store.lw.toasts" :key="t.id">';
  s := s + LineEnding + '<div class="lw-toast"><div class="lw-toast-title" x-text="t.title"></div>';
  s := s + LineEnding + '<div class="lw-toast-text" x-text="t.text"></div></div>';
  s := s + LineEnding + '</template></div>';
  { 服务端模态对话框（ShowMessage/MessageDlg/InputBox/选文件） }
  s := s + LineEnding + '<div x-data>';
  s := s + LineEnding + '<template x-if="$store.lw.dialog">';
  s := s + LineEnding + '<div class="lw-dlg-overlay" @keydown.escape.window="$lwDlgClose()">';
  s := s + LineEnding + '<div class="lw-dlg-win" role="dialog">';
  s := s + LineEnding + '<div class="lw-dlg-title">';
  s := s + LineEnding + '<template x-if="$store.lw.dialog.kind === ''info''"><span class="lw-dlg-title-icon lw-dlg-i-info">i</span></template>';
  s := s + LineEnding + '<template x-if="$store.lw.dialog.kind === ''warning''"><span class="lw-dlg-title-icon lw-dlg-i-warn">!</span></template>';
  s := s + LineEnding + '<template x-if="$store.lw.dialog.kind === ''error''"><span class="lw-dlg-title-icon lw-dlg-i-err">✕</span></template>';
  s := s + LineEnding + '<template x-if="$store.lw.dialog.kind === ''question''"><span class="lw-dlg-title-icon lw-dlg-i-ques">?</span></template>';
  s := s + LineEnding + '<span x-text="$store.lw.dialog.caption || ''' +
    LWLangText('消息') + '''"></span>';
  s := s + LineEnding + '<span class="lw-dlg-x" @click="$lwDlgClose()">×</span>';
  s := s + LineEnding + '</div>';
  s := s + LineEnding + '<div class="lw-dlg-body">';
  s := s + LineEnding + '<div class="lw-dlg-msg" x-text="$store.lw.dialog.text"></div>';
  s := s + LineEnding + '<template x-if="$store.lw.dialog.kind === ''input'' || $store.lw.dialog.kind === ''savefile''">';
  s := s + LineEnding + '<input type="text" class="lw-input lw-dlg-input" x-model="$store.lw.dlgText" @keydown.enter="$lwDlgKey($event)"/>';
  s := s + LineEnding + '</template>';
  s := s + LineEnding + '<template x-if="$store.lw.dialog.kind === ''openfile''">';
  s := s + LineEnding + '<div class="lw-dlg-file"><span x-text="$store.lw.dlgUpload || ''' +
    LWLangText('点「浏览」选择文件，确认后自动上传') + '''"></span></div>';
  s := s + LineEnding + '</template>';
  s := s + LineEnding + '</div>';
  s := s + LineEnding + '<div class="lw-dlg-btns">';
  s := s + LineEnding + '<template x-for="b in $store.lw.dialog.buttons" :key="b.id">';
  { Alpine x-for 模板要求单根节点，这里用 display:contents 包住两个兄弟节点 }
  s := s + LineEnding + '<span style="display:contents">';
  s := s + LineEnding + '<template x-if="$store.lw.dialog.kind === ''openfile'' && b[''default'']">';
  s := s + LineEnding + '<button type="button" class="lw-btn" @click="$store.lw.dialog.pick()">' +
    LWLangText('浏览…') + '</button>';
  s := s + LineEnding + '</template>';
  s := s + LineEnding + '<button type="button" class="lw-btn" :class="b[''default''] ? ''lw-dlg-default'' : ''''"';
  { 按钮文字走 $lwCap：LCL Caption 的 &X 加速键显示成下划线（如 rsmbOK 的"确定(&O)"），
    而不是把 & 原样露出来；Alt+X 由 lw-alpine.js 的全局 keydown 触发 }
  s := s + LineEnding + ' x-show="!($store.lw.dialog.kind === ''openfile'' && b[''default''] )" @click="$lwDlgAnswer(b)" x-html="$lwCap(b.text)"></button>';
  s := s + LineEnding + '</span>';
  s := s + LineEnding + '</template>';
  s := s + LineEnding + '</div>';
  s := s + LineEnding + '</div></div>';
  s := s + LineEnding + '</template>';
  s := s + LineEnding + '</div>';
  s := s + LineEnding + '<script nonce="' + ANonce +
    '">LW.start({form:' + LWJsString(AForm) +
    ',lang:' + LWJsString(lang) + '});</script>';
  s := s + LWPWAScriptHtml(ABase);
  s := s + LineEnding + '</body></html>';
  Result := s;
end;

procedure TLWServer.ServeAlpineIndex(const AForm, ABase: string;
  var AResponse: TFPHTTPConnectionResponse);
var
  nonce: string;
begin
  nonce := LWCSPNonce;
  Reply(BuildAlpineHtml(AForm, ABase, nonce), 'text/html; charset=utf-8', 200, AResponse);
  AResponse.SetCustomHeader('Content-Security-Policy', LWCSPHeader(nonce));
end;

{ 严格白名单：?form= 必须是已注册窗体名（含登录窗体），否则返回 False。
  用 lwapp 注入的 FLister（ListForms -> GOrder）取注册表，避免 lwhttp
  反向 uses lwapp 形成循环依赖；登录窗体不在 GOrder 里，单独放行。 }
function TLWServer.IsRegisteredForm(const AName: string): Boolean;
var
  names: TStringList;
  i: Integer;
begin
  Result := False;
  if AName = '' then Exit;
  names := TStringList.Create;
  try
    if Assigned(FLister) then
    begin
      FLister(names);
      for i := 0 to names.Count - 1 do
        if SameText(names[i], AName) then Exit(True);
    end;
    Result := (FCfg.LoginForm <> '') and SameText(FCfg.LoginForm, AName);
  finally
    names.Free;
  end;
end;

function TLWServer.QueryP(const ARequest: TFPHTTPConnectionRequest; const AName, ADef: string): string;
var
  s: string;
begin
  s := '';
  if Assigned(ARequest.QueryFields) then
    s := Trim(ARequest.QueryFields.Values[AName]);
  if s = '' then Result := ADef else Result := s;
end;

{ Cookie 头里取一个键。fcl-web 的 TRequest.Cookie 是原始头（"a=1; b=2"），
  这里自己解析，避免依赖不同 FPC 版本上 Cookies 属性的差异。 }
function LWCookieValue(const ARaw, AName: string): string;
var
  rest, item, k, v: string;
  p: Integer;
begin
  Result := '';
  rest := ARaw;
  while rest <> '' do
  begin
    p := Pos(';', rest);
    if p > 0 then
    begin
      item := Trim(Copy(rest, 1, p - 1));
      rest := Copy(rest, p + 1, MaxInt);
    end
    else
    begin
      item := Trim(rest);
      rest := '';
    end;
    if item = '' then Continue;
    p := Pos('=', item);
    if p <= 0 then Continue;
    k := Trim(Copy(item, 1, p - 1));
    v := Trim(Copy(item, p + 1, MaxInt));
    if SameText(k, AName) then Exit(v);
  end;
end;

function TLWServer.ReqLang(const ARequest: TFPHTTPConnectionRequest): string;
var
  s, raw: string;
begin
  { 1) 显式 ?lwlang=en（点语言开关时带上来，最权威）}
  s := LWLangNormalize(QueryP(ARequest, 'lwlang', ''));
  if s <> '' then Exit(s);
  { 2) 反向代理/客户端自己带的头 }
  s := LWLangNormalize(ARequest.GetCustomHeader('X-LW-Lang'));
  if s <> '' then Exit(s);
  { 3) 上次选的（Cookie）。fcl-web 把 Cookie 头放进了 TRequest.Cookie，
       不一定留在 CustomHeaders 里 —— 只读后者会永远拿到空串 }
  raw := Trim(ARequest.Cookie);
  if raw = '' then
    raw := ARequest.GetCustomHeader('Cookie');
  s := LWCookieValue(raw, 'lwlang');
  Result := LWLangNormalize(s);
end;

procedure TLWServer.SetLangCookie(const ALang: string;
  var AResponse: TFPHTTPConnectionResponse);
begin
  if ALang = '' then Exit;
  { 一年有效；Path=/ 让插件代理前缀下也能带上。
    必须走 Cookies（TCookie）：CustomHeaders.Add('Set-Cookie: lwlang=zh-CN')
    会被 TStringList 按 '=' 拆成 Name='Set-Cookie: lwlang'、Value='zh-CN'，
    实际发出 "Set-Cookie: lwlang: zh-CN"，浏览器不认 —— 语言 Cookie 以前
    一直没生效，刷新后靠 ?lwlang= 或默认值兜着，不易察觉 }
  with AResponse.Cookies.Add do
  begin
    Name := 'lwlang';
    Value := ALang;
    Path := '/';
    {$IF FPC_FULLVERSION >= 30301}
    MaxAge := 31536000;
    {$else}
    Expires := Now + 365;
    {$endif}
    SameSite := ssLax;
  end;
end;

function TLWServer.ParseBody(var ARequest: TFPHTTPConnectionRequest): TJSONObject;
var
  d: TJSONData;
  s: string;
begin
  Result := nil;
  s := ARequest.Content;
  if Trim(s) = '' then Exit;
  { chunked 请求没有 Content-Length，入口预检挡不住；读进内存后兜底检查 }
  if (FCfg.MaxBody > 0) and (Length(s) > FCfg.MaxBody) then
  begin
    LWLogFmt('[lw] 请求体超限（读后）: length=%d max=%d',
      [Length(s), FCfg.MaxBody]);
    raise Exception.Create('request body too large');
  end;
  try
    d := GetJSON(s);
  except
    Exit(nil);
  end;
  if (d <> nil) and (d.JSONType = jtObject) then
    Result := TJSONObject(d)
  else
    d.Free;
end;

procedure TLWServer.ApiSession(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  body: TJSONObject;
  fname, tab, pg: string;
  f: TCustomForm;
  s: TLWSession;
  payload: TJSONObject;
begin
  f := nil;
  tab := '';
  pg := '';
  body := ParseBody(ARequest);
  try
    if body <> nil then
    begin
      fname := JGetStr(body, 'form', FCfg.DefaultForm);
      tab := JGetStr(body, 'tab');
      pg := JGetStr(body, 'pg');
    end
    else
      fname := FCfg.DefaultForm;
  finally
    body.Free;
  end;
  if fname = '' then
  begin
    Reply('{"ok":false,"err":"no form specified"}', 'application/json; charset=utf-8', 400, AResponse);
    Exit;
  end;
  { 启用了登录（TLWApp.SetLogin）：不管浏览器请求哪个窗体，
    新会话一律先创建登录窗体；主窗体等认证通过后由 lwlogin 创建 }
  if FCfg.LoginForm <> '' then
    fname := FCfg.LoginForm;

  { 建窗体和首次序列化都在 lwapp / lwsession 内部串行了（LWLCLEnter），
    这里保持顺序调用即可 }
  if (FFactory = nil) or (not FFactory(fname, f)) then
  begin
    Reply('{"ok":false,"err":"form not registered: ' + fname + '"}',
      'application/json; charset=utf-8', 404, AResponse);
    Exit;
  end;

  try
    s := FStore.NewSession(f, ClientIP(ARequest));
  except
    on E: Exception do
    begin
      { 低危：工厂窗体还没交给会话，建会话失败时必须自己释放，避免泄漏 }
      f.Free;
      LWLog('[lw] NewSession 失败: ' + E.ClassName + ': ' + E.Message);
      Reply('{"ok":false,"err":"internal server error"}',
        'application/json; charset=utf-8', 500, AResponse);
      Exit;
    end;
  end;
  { 语言跟着会话走：本请求的 ?lwlang= / Cookie 已经决定了语言（HandleRequest
    设进线程本地），这里落到会话变量上，之后的事件/推送/长轮询都用同一语言 }
  s.SessionSetVar(LW_SESSION_LANG, LWLangGet);
  s.RequireAuth := FCfg.LoginForm <> '';
  s.LoginForm := f;
  if FCfg.Verbose then
    LWLog(Format('[lw] %s session %s form=%s', [FormatDateTime('hh:nn:ss', Now), s.Sid, fname]));
  s.AttachTab(tab, pg);
  { M7：会话标识写入 HttpOnly Cookie（SameSite=Strict），后续请求优先从 Cookie 取，
    不再依赖 URL 查询串（防 XSS 偷读与 Referer/代理日志泄露）；
    ?sid= 仍作为兼容通道保留 }
  with AResponse.Cookies.Add do
  begin
    Name := 'lw_sid';
    Value := s.Sid;
    Path := '/';
    HttpOnly := True;
    SameSite := ssStrict;
  end;
  payload := s.BuildPayload;
  try
    payload.Add('seq', s.Seq);
    Reply(payload.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
  finally
    payload.Free;
  end;
end;

procedure TLWServer.ApiAttach(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  sid: string;
  s: TLWSession;
  payload: TJSONObject;
  dlg: string;
  d: TJSONData;
begin
  sid := RequestSid(ARequest);
  s := FStore.Find(sid);
  if s = nil then
  begin
    { 会话过期/服务重启：浏览器会退回新建会话 }
    Reply('{"ok":false,"gone":true,"err":"session gone"}',
      'application/json; charset=utf-8', 410, AResponse);
    Exit;
  end;
  try
    s.Touch;
    { 审计：按页签标识登记（同一页签刷新重复 attach 不重复计数） }
    s.AttachTab(QueryP(ARequest, 'tab', ''), QueryP(ARequest, 'pg', ''));
    payload := s.BuildPayload;
    try
      payload.Add('attached', True);
      payload.Add('seq', s.Seq);
      { 页签刷新（Shift+F5）时挂起的对话框指令已经被旧游标消费掉，
        不重发的话：对话框消失、服务端线程吊在 MessageDlg 上直到超时，
        期间整个会话的事件全部堵死。attach 响应里带回重发一次。 }
      dlg := s.PendingDialogCmd;
      if dlg <> '' then
      begin
        d := GetJSON(dlg);
        if d is TJSONObject then
          payload.Add('cmd', TJSONObject(d))
        else
          d.Free;
      end;
      Reply(payload.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
    finally
      payload.Free;
    end;
  finally
    FStore.Release(s);
  end;
end;

{ 页签离开（pagehide 时 sendBeacon）：把该页签从会话的挂接集合里摘掉，
  多页签判定随之回落。会话本身不动 —— 刷新后同一页签会重新 attach。 }
procedure TLWServer.ApiDetach(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  s: TLWSession;
begin
  s := FStore.Find(RequestSid(ARequest));
  if s <> nil then
    try
      s.DetachTab(QueryP(ARequest, 'tab', ''), QueryP(ARequest, 'pg', ''));
    finally
      FStore.Release(s);
    end;
  Reply('{"ok":true}', 'application/json; charset=utf-8', 200, AResponse);
end;

procedure TLWServer.ApiTree(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  s: TLWSession;
  payload: TJSONObject;
begin
  s := FStore.Find(RequestSid(ARequest));
  if s = nil then
  begin
    Reply('{"ok":false,"err":"session gone"}', 'application/json; charset=utf-8', 410, AResponse);
    Exit;
  end;
  try
    s.Touch;
    payload := s.BuildPayload;
    try
      Reply(payload.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
    finally
      payload.Free;
    end;
  finally
    FStore.Release(s);
  end;
end;

procedure TLWServer.ApiUpload(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  s: TLWSession;
  sid, err: string;
  id: Integer;
  payload: TJSONObject;
begin
  sid := RequestSid(ARequest);
  id := StrToIntDef(QueryP(ARequest, 'id', '0'), 0);
  s := FStore.Find(sid);
  if s = nil then
  begin
    Reply('{"ok":false,"err":"session gone"}', 'application/json; charset=utf-8', 410, AResponse);
    Exit;
  end;
  try
    s.Touch;
    payload := LWProcessUpload(s, ARequest, id, err);
    if payload = nil then
    begin
      Reply('{"ok":false,"err":' + LWJsonEsc(err) + '}',
        'application/json; charset=utf-8', 400, AResponse);
      Exit;
    end;
    try
      Reply(payload.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
    finally
      payload.Free;
    end;
  finally
    FStore.Release(s);
  end;
end;

{ 浏览器对话框的答复：请求体 sid / id / r / text

  服务端此刻正有一个线程挂在 SessionDialog 里等（ShowMessage / MessageDlg /
  InputQuery / TOpenDialog.Execute 都在那儿），这里把结果交给它唤醒即可。
  id 是对话框令牌，过期的令牌（用户连点两次、或者已经超时）会被忽略。 }
procedure TLWServer.ApiDialog(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  body: TJSONObject;
  s: TLWSession;
  sid: string;
  id, r: Integer;
  txt: string;
  ok: Boolean;
begin
  body := ParseBody(ARequest);
  if body = nil then
  begin
    Reply('{"ok":false,"err":"bad json"}', 'application/json; charset=utf-8', 400, AResponse);
    Exit;
  end;
  try
    sid := JGetStr(body, 'sid');
    s := FStore.Find(sid);
    if s = nil then
    begin
      Reply('{"ok":false,"err":"session gone"}', 'application/json; charset=utf-8', 410, AResponse);
      Exit;
    end;
    try
      s.Touch;
      id := JGetInt(body, 'id', 0);
      r := JGetInt(body, 'r', 0);
      txt := JGetStr(body, 'text');
      ok := s.ResolveDialog(id, r, txt);
      if ok then
        Reply('{"ok":true}', 'application/json; charset=utf-8', 200, AResponse)
      else
        Reply('{"ok":false,"err":"dialog not pending"}',
          'application/json; charset=utf-8', 200, AResponse);
    finally
      FStore.Release(s);
    end;
  finally
    body.Free;
  end;
end;

{ TOpenDialog.Execute：浏览器选中的文件以 multipart 传上来，
  服务端存到会话临时目录，路径直接作为对话框的答案。 }
procedure TLWServer.ApiDialogFile(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  s: TLWSession;
  sid, saved, err: string;
  id: Integer;
  j: TJSONObject;
begin
  sid := RequestSid(ARequest);
  id := StrToIntDef(QueryP(ARequest, 'id', '0'), 0);
  s := FStore.Find(sid);
  if s = nil then
  begin
    Reply('{"ok":false,"err":"session gone"}', 'application/json; charset=utf-8', 410, AResponse);
    Exit;
  end;
  try
    s.Touch;
    saved := LWProcessDialogUpload(s, ARequest, id, err);
    if saved = '' then
    begin
      Reply('{"ok":false,"err":' + LWJsonEsc(err) + '}',
        'application/json; charset=utf-8', 400, AResponse);
      Exit;
    end;
    j := TJSONObject.Create;
    try
      j.Add('ok', True);
      j.Add('path', saved);
      Reply(j.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
    finally
      j.Free;
    end;
  finally
    FStore.Release(s);
  end;
end;

{ RFC 5987 的 filename*=UTF-8''<百分号编码>，中文文件名才不会变乱码 }function UrlEncodeUTF8(const S: string): string;
var
  b: RawByteString;
  i: Integer;
const
  Hex = '0123456789ABCDEF';
begin
  Result := '';
  b := UTF8Encode(S);
  for i := 1 to Length(b) do
    if (b[i] in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.', '~']) then
      Result := Result + b[i]
    else
      Result := Result + '%' + Hex[(Ord(b[i]) shr 4) + 1] + Hex[(Ord(b[i]) and $F) + 1];
end;

procedure TLWServer.ApiDownload(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  token, fname, dname, mime: string;
  fs: TFileStream;
begin
  token := QueryP(ARequest, 't', '');
  if not LWDownloadResolve(token, fname, dname, mime) then
  begin
    Reply('404 下载链接无效或已过期', 'text/plain; charset=utf-8', 404, AResponse);
    Exit;
  end;
  try
    fs := TFileStream.Create(fname, fmOpenRead or fmShareDenyWrite);
  except
    Reply('500 无法打开文件', 'text/plain; charset=utf-8', 500, AResponse);
    Exit;
  end;
  dname := LWSafeDownloadName(dname);   { M10：进头前再清洗一次 }
  LWDownloadRelease(token);   { 一次有效 }

  AResponse.Code := 200;
  AResponse.CodeText := 'OK';
  AResponse.ContentType := mime;
  AResponse.ContentLength := fs.Size;
  AResponse.SetCustomHeader('Content-Disposition',
    'attachment; filename="' + dname + '"; filename*=UTF-8''' + UrlEncodeUTF8(dname) + '''');
  AResponse.SetCustomHeader('Cache-Control', 'no-store');
  AResponse.ContentStream := fs;
  AResponse.FreeContentStream := True;
  if FCfg.Verbose then
    LWLog('[lw] download ' + dname + ' (' + IntToStr(fs.Size) + ' bytes)');
end;

procedure TLWServer.ApiView(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  token, fname, dname, mime: string;
  fs: TFileStream;
begin
  token := QueryP(ARequest, 't', '');
  if not LWDownloadResolve(token, fname, dname, mime) then
  begin
    Reply('404 查看链接无效或已过期', 'text/plain; charset=utf-8', 404, AResponse);
    Exit;
  end;
  try
    fs := TFileStream.Create(fname, fmOpenRead or fmShareDenyWrite);
  except
    Reply('500 无法打开文件', 'text/plain; charset=utf-8', 500, AResponse);
    Exit;
  end;
  dname := LWSafeDownloadName(dname);   { M10：进头前再清洗一次 }
  { 查看：不释放令牌（iframe 可能反复请求），续期即可 }
  LWDownloadTouch(token);

  AResponse.Code := 200;
  AResponse.CodeText := 'OK';
  AResponse.ContentType := mime;
  AResponse.ContentLength := fs.Size;
  AResponse.SetCustomHeader('Content-Disposition',
    'inline; filename="' + dname + '"; filename*=UTF-8''' + UrlEncodeUTF8(dname) + '''');
  AResponse.SetCustomHeader('Cache-Control', 'no-store');
  AResponse.ContentStream := fs;
  AResponse.FreeContentStream := True;
end;

procedure TLWServer.ApiEvent(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  body: TJSONObject;
  sid, err, sjson: string;
  s: TLWSession;
  payload: TJSONObject;
  t0, t1, t2, t3: Int64;
begin
  body := ParseBody(ARequest);
  if body = nil then
  begin
    Reply('{"ok":false,"err":"bad json"}', 'application/json; charset=utf-8', 400, AResponse);
    Exit;
  end;
  try
    sid := JGetStr(body, 'sid');
    s := FStore.Find(sid);
    if s = nil then
    begin
      Reply('{"ok":false,"err":"session gone"}', 'application/json; charset=utf-8', 410, AResponse);
      Exit;
    end;
    try
      s.Touch;
      { 事件来自哪个页签（多页签共享会话时用来定向对话框），
        事件处理完必须清掉 —— 线程会被下一个请求复用 }
      LWSetCurrentTab(JGetStr(body, 'tab'));
      { 同一会话的事件串行执行：LCL 控件不是线程安全的，浏览器在对话框
        挂起期间仍可能发来第二个事件（连点 / 点别处 / 失败重试）。串行化
        同时保证"事件里再 BuildPayload"不会与其他序列化并发（见 TLWSession.FExec）}
      s.LockExec;
      t0 := LWProfNow;
      try
        payload := LWHandleEvent(s, body, err);
      finally
        t1 := LWProfNow;
        s.UnlockExec;
        LWSetCurrentTab('');
      end;
      if payload = nil then
      begin
        Reply('{"ok":false,"err":' + LWJsonEsc(err) + '}',
          'application/json; charset=utf-8', 400, AResponse);
        Exit;
      end;
      try
        t2 := LWProfNow;
        sjson := payload.AsJSON;
        t3 := LWProfNow;
        Reply(sjson, 'application/json; charset=utf-8', 200, AResponse);
        if LWProfOn then
          LWProfLog(Format('http ev=%s id=%d', [JGetStr(body, 'ev'),
            JGetInt(body, 'id', 0)]),
            t1 - t0, t3 - t2, LWProfNow - t3, Length(sjson));
      finally
        payload.Free;
      end;
    finally
      FStore.Release(s);
    end;
  finally
    body.Free;
  end;
end;

procedure TLWServer.ApiLog(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  s: TLWSession;
  j: TJSONObject;
begin
  s := FStore.Find(RequestSid(ARequest));
  if s = nil then
  begin
    Reply('{"ok":false,"err":"session gone"}', 'application/json; charset=utf-8', 410, AResponse);
    Exit;
  end;
  try
    j := TJSONObject.Create;
    try
      j.Add('ok', True);
      j.Add('log', s.ConsoleText);
      Reply(j.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
    finally
      j.Free;
    end;
  finally
    FStore.Release(s);
  end;
end;

procedure TLWServer.ApiPoll(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  sid, cmd, outJson, asj, afterStr: string;
  s: TLWSession;
  t, after, seq: Integer;
  j: TJSONObject;
begin
  sid := RequestSid(ARequest);
  s := FStore.Find(sid);
  if s = nil then
  begin
    Reply('{"cmd":null,"gone":true}', 'application/json; charset=utf-8', 410, AResponse);
    Exit;
  end;
  try
    s.Touch;
    t := StrToIntDef(QueryP(ARequest, 't', IntToStr(LW_POLL_MS)), LW_POLL_MS);
    if t < 1000 then t := 1000;   { 低危：轮询时长夹取 [1000, 60000] }
    if t > 60000 then t := 60000;
    cmd := '';
    afterStr := QueryP(ARequest, 'after', '');
    if afterStr = '' then
    begin
      { 单页签（老行为）：销毁式队列 }
      s.WaitCommand(cmd, t);
      seq := s.Seq;
    end
    else
    begin
      { 多页签：每个页签带自己的游标。after=-1 表示"从现在开始"，
        只回当前序号，不回任何历史指令（新挂上的页签用） }
      after := StrToIntDef(afterStr, -1);
      if after < 0 then
      begin
        cmd := '';
        seq := s.Seq;
      end
      else
        s.WaitCommandAfter(after, t, cmd, seq);
    end;
    if cmd = '' then
      outJson := '{"cmd":null,"seq":' + IntToStr(seq) + '}'
    else
    begin
      outJson := '{"cmd":' + cmd + ',"seq":' + IntToStr(seq) + '}';
      { 模态窗体 / 定时器刷新指令已经推送过去了，顺便把最新的树塞进响应里 }
      if CmdCarriesTree(cmd) then
      begin
        j := s.BuildPayload;
        try
          asj := j.AsJSON;
        finally
          j.Free;
        end;
        // 注意：必须先把 AsJSON 落到局部变量再 Format。
        // FPC 对 "常量 + 属性取值 + 常量" 这种链式拼接会丢末尾字符
        // （实测少了最后一个花括号，浏览器端 JSON.parse 直接失败）
        { seq 必须带上：多页签靠它推进游标，漏了会一直重复取同一条指令 }
        outJson := Format('{"cmd":%s,"tree":%s,"seq":%d}', [cmd, asj, seq]);
      end;
    end;
    Reply(outJson, 'application/json; charset=utf-8', 200, AResponse);
  finally
    FStore.Release(s);
  end;
end;

function TLWServer.RequestSid(var ARequest: TFPHTTPConnectionRequest): string;
var
  raw: string;
begin
  { M7：会话标识优先从 HttpOnly Cookie 读取（SameSite=Strict，防 XSS 偷读和
    Referer/代理日志泄露）；其次是 X-LW-Sid 自定义头（第三方 JS / 跨域调用）；
    最后保留 ?sid= 查询串兼容旧客户端 }
  raw := Trim(ARequest.Cookie);
  if raw = '' then
    raw := Trim(ARequest.GetCustomHeader('Cookie'));
  Result := LWCookieValue(raw, 'lw_sid');
  if Result = '' then
    Result := Trim(ARequest.GetCustomHeader('X-LW-Sid'));
  if Result = '' then
    Result := QueryP(ARequest, 'sid', '');
end;

function TLWServer.ClientIP(var ARequest: TFPHTTPConnectionRequest): string;
var
  xff: string;
  p: Integer;
begin
  Result := ARequest.RemoteAddress;
  if not FCfg.TrustProxy then Exit;
  { 反代后面：X-Forwarded-For 可能是 "client, proxy1, proxy2"，取第一段 }
  xff := Trim(ARequest.GetCustomHeader('X-Forwarded-For'));
  if xff = '' then Exit;
  p := Pos(',', xff);
  if p > 0 then xff := Trim(Copy(xff, 1, p - 1));
  if xff <> '' then Result := xff;
end;

procedure TLWServer.ApiHealth(var AResponse: TFPHTTPConnectionResponse);
var
  j: TJSONObject;
  up: Int64;
begin
  up := SecondsBetween(Now, FStartedAt);
  j := TJSONObject.Create;
  try
    j.Add('ok', True);
    j.Add('app', FCfg.Title);
    j.Add('ver', LW_VERSION);
    j.Add('sessions', FStore.Count);
    j.Add('uptime', up);
    j.Add('time', FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
    Reply(j.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
  finally
    j.Free;
  end;
end;

{ 优雅退出：POST /lw/shutdown

  为什么要有它：负载均衡器换版时如果只能 Terminate 强杀 worker，正在处理
  的请求会断在半截、日志缓冲可能丢、退出清理（会话落盘之类）全被跳过。
  让 worker 自己走正常停服流程（Stop）要干净得多。

  三道闸，缺一不可：
    ① 只有给了 --shutdown-token= 才存在这个端点（留空 = 路径不存在）；
    ② 只认回环地址（lwhyper 与 worker 同机，127.0.0.1 就够）；
    ③ 令牌放在自定义头里，不放 URL —— 浏览器里的页面给跨域请求加不了
       自定义头（会先发 CORS 预检，我们不应答），所以"点个链接就把本机
       开发服务器关掉"这条路走不通。

  本回调只置标志 + 回 200，真正的 Stop 交给看护线程：Stop 会
  AbortConnections，在这里做会把这条应答自己掐断。 }
procedure TLWServer.ApiShutdown(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  ra, tok: string;
begin
  ra := LowerCase(Trim(ARequest.RemoteAddress));
  if (Pos('127.0.0.1', ra) = 0) and (Pos('::1', ra) = 0) and
     (ra <> 'localhost') then
  begin
    LWLog('[lw] 拒绝 /lw/shutdown：来源非回环地址 (' + ra + ')');
    Reply('{"ok":false,"err":"loopback only"}',
      'application/json; charset=utf-8', 403, AResponse);
    Exit;
  end;
  tok := Trim(ARequest.GetCustomHeader('X-LW-Shutdown'));
  if tok <> FCfg.ShutdownToken then
  begin
    LWLog('[lw] 拒绝 /lw/shutdown：令牌不匹配');
    Reply('{"ok":false,"err":"bad token"}',
      'application/json; charset=utf-8', 403, AResponse);
    Exit;
  end;
  if not SameText(ARequest.Method, 'POST') then
  begin
    Reply('{"ok":false,"err":"POST required"}',
      'application/json; charset=utf-8', 405, AResponse);
    Exit;
  end;
  Reply('{"ok":true,"bye":"shutting down"}',
    'application/json; charset=utf-8', 200, AResponse);
  FStopRequested := True;   { 看护线程接手，见 TLWShutdownWatch.Execute }
end;

{ 图形验证码图片。

  URL 由 lwwriter 按控件状态生成：k=令牌 v=版本 n=字符数 w/h=像素尺寸。
  浏览器端"点图刷新"只是在 URL 后追加 &r=<时间戳>，服务端看到 r 就
  强制换一个新答案 —— 刷新不占会话执行锁，也不需要一次事件往返。

  缓存策略必须 no-store：同一 URL 在"页签重绘 / 补丁重建 img"时会被
  再次请求，若命中缓存倒也无妨（同一令牌本来就复用同一答案），但
  换图后浏览器若拿旧缓存就会"点了没反应"，所以干脆一律不缓存。 }
procedure TLWServer.ApiCaptcha(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  token, force: string;
  n, w, h: Integer;
  png: TMemoryStream;
begin
  token := QueryP(ARequest, 'k', '');
  force := QueryP(ARequest, 'r', '');
  n := StrToIntDef(QueryP(ARequest, 'n', '4'), 4);
  w := StrToIntDef(QueryP(ARequest, 'w', '110'), 110);
  h := StrToIntDef(QueryP(ARequest, 'h', '34'), 34);
  if token = '' then
  begin
    Reply('missing token', 'text/plain; charset=utf-8', 400, AResponse);
    Exit;
  end;
  png := TMemoryStream.Create;
  try
    LWCaptchaPng(token, n, w, h, force <> '', png);
    png.Position := 0;
    AResponse.Code := 200;
    {$IF FPC_FULLVERSION >= 30301}
    AResponse.CodeText := GetHTTPStatusText(200);
    {$ELSE}
    AResponse.CodeText := LWHTTPStatusText(200);
    {$ENDIF}
    AResponse.ContentType := 'image/png';
    AResponse.SetCustomHeader('Cache-Control', 'no-store, no-cache, must-revalidate');
    AResponse.SetCustomHeader('Pragma', 'no-cache');
    AResponse.ContentStream := png;
    AResponse.FreeContentStream := True;
    png := nil;   { 所有权交给响应对象，finally 里不能再释放 }
  finally
    png.Free;
  end;
end;

{ 自定义 AJAX 端点。
  约定：/lw/ajax/<名字>，名字里允许 '/'；GET/POST/PUT/DELETE 都收；
  响应格式由处理器决定（默认 JSON）。第三方 JS 只需要知道 URL。 }
procedure TLWServer.ApiAjax(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  p, name, sid: string;
  q: Integer;
  h: TLWAjaxHandler;
  ctx: TLWAjaxContext;
  s: TLWSession;
  hdr: TStringList;
begin
  p := ARequest.URL;
  q := Pos('?', p);
  if q > 0 then p := Copy(p, 1, q - 1);
  name := Copy(p, 10, MaxInt);          { 去掉 '/lw/ajax/' }
  while (name <> '') and (name[Length(name)] = '/') do
    Delete(name, Length(name), 1);

  { CORS 预检：--ajax-cors 时允许跨域，浏览器就不再发 OPTIONS，
    但为了兼容手写的 fetch(method:'PUT') 还是应答一下 }
  if FCfg.AjaxCORS then
  begin
    AResponse.SetCustomHeader('Access-Control-Allow-Origin', '*');
    AResponse.SetCustomHeader('Access-Control-Allow-Headers', 'Content-Type, X-LW-Sid, Authorization');
    AResponse.SetCustomHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, OPTIONS');
    AResponse.SetCustomHeader('Access-Control-Max-Age', '600');
  end;
  if UpperCase(ARequest.Method) = 'OPTIONS' then
  begin
    AResponse.Code := 204;
    Exit;
  end;

  if not LWLookupAjax(name, h) then
  begin
    Reply('{"ok":false,"err":' + LWJsonEsc('未注册的 AJAX 端点: ' + name) +
      ',"names":"' + LWAjaxNames + '"}', 'application/json; charset=utf-8', 404, AResponse);
    Exit;
  end;

  sid := RequestSid(ARequest);
  s := nil;
  if sid <> '' then
    s := FStore.Find(sid);

  hdr := TStringList.Create;
  ctx := nil;
  try
    try
      if Assigned(ARequest.CustomHeaders) then
        hdr.Assign(ARequest.CustomHeaders);
    except
    end;
    ctx := TLWAjaxContext.Create(ARequest.Method, name, ARequest.QueryString,
      ARequest.Content, hdr, s);
    try
      try
        h(ctx);
      except
        on E: Exception do
        begin
          { M9：对外固定文案，异常详情只进日志 }
          ctx.Error('internal server error', 500);
          LWLog('[lw] AJAX ERROR ' + name + ': ' + E.ClassName + ': ' + E.Message);
        end;
      end;
      if ctx.Code <= 0 then ctx.Code := 200;
      if ctx.Response = '' then ctx.Response := '{"ok":true}';
      Reply(ctx.Response, ctx.ContentType, ctx.Code, AResponse);
    finally
      ctx.Free;
    end;
  finally
    hdr.Free;
    if s <> nil then FStore.Release(s);
  end;
end;

procedure TLWServer.HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  handles: Boolean;
  rl: string;
  counted: Boolean;
begin
  { FPC 3.2.2 兼容路径：这个版本的 fphttpserver 没有连接升级机制，只能在
    请求回调里自己接管。握手应答、帧循环全部在 WSRun 里同步完成 —— 连接
    线程被这条 WebSocket 独占（与 3.3.1 升级路径的行为一致）。
    循环结束后抛 ELWUpgraded 跳出，避免 fcl-web 再往这条已升级的连接上
    写一份 HTTP 响应（那不是合法的 WebSocket 数据）。 }
  {$IF FPC_FULLVERSION < 30301}
  handles := False;
  if ARequest.Connection <> nil then
  begin
    WSHandlesUpgrade(ARequest, handles);
    if handles then
    begin
      WSRun(ARequest.Connection.Socket, ARequest, False);
      raise ELWUpgraded.Create('websocket connection finished');
    end;
  end;
  {$ENDIF}
  { 界面语言（按请求）：?lwlang= > X-LW-Lang > Cookie。放到线程本地，
    同一进程里中文会话与英文会话可以同时存在。空串 = 用进程默认。 }
  rl := ReqLang(ARequest);
  LWLangSetRequest(rl);
  { 宿主签发的身份（未验签）落到线程变量，供本次请求的事件处理读取 }
  GReqIdUser := ReqAnyHeader(ARequest, LW_ID_USER_HDR);
  GReqIdRoles := ReqAnyHeader(ARequest, LW_ID_ROLES_HDR);
  GReqIdToken := ReqAnyHeader(ARequest, LW_ID_TOKEN_HDR);
  GReqIdTs := ReqAnyHeader(ARequest, LW_ID_TS_HDR);
  { 请求体上限（审计 3.10）：Content-Length 声明超限时直接 413，不读 body。
    chunked（ContentLength<0）无法预检，交给 ParseBody 读后兜底检查。 }
  if (FCfg.MaxBody > 0) and (ARequest.ContentLength > FCfg.MaxBody) then
  begin
    LWLogFmt('[lw] 请求体超限: length=%d max=%d path=%s',
      [ARequest.ContentLength, FCfg.MaxBody, ARequest.PathInfo]);
    try
      Reply('{"ok":false,"err":"request body too large"}',
        'application/json; charset=utf-8', 413, AResponse);
    except
    end;
    Exit;
  end;
  { M6：进程级并发上限（--maxconn / ini maxconn），超限直接 503 }
  counted := FCfg.MaxConn > 0;
  if counted then
  begin
    if InterLockedIncrement(GActiveConns) > FCfg.MaxConn then
    begin
      InterLockedDecrement(GActiveConns);
      Reply('{"ok":false,"err":"too many connections"}',
        'application/json; charset=utf-8', 503, AResponse);
      Exit;
    end;
  end;
  try
    try
      Route(ARequest, AResponse);
      { 用户这次显式选了语言：记进 Cookie，刷新/后续请求都保持 }
      if QueryP(ARequest, 'lwlang', '') <> '' then
        SetLangCookie(rl, AResponse);
    except
      on E: Exception do
      begin
        try
          if AResponse.ContentStream <> nil then
            { FPC 3.2.2 的 FreeAndNil 是 var 参数，不能传属性（报 Can't take
              the address of constant expressions）；置 nil 走 SetContentStream：
              FreeContentStream=True 时自行释放旧流，False 时只摘链 }
            AResponse.ContentStream := nil;
          Reply('{"ok":false,"err":"internal server error"}',
            'application/json; charset=utf-8', 500, AResponse);
        except
        end;
        LWLog('[lw] ERROR ' + E.ClassName + ': ' + E.Message);
        if FCfg.Verbose then
        begin
          LWLog('[lw] backtrace:');
          DumpExceptionBackTrace(ErrOutput);
          Flush(ErrOutput);
        end;
      end;
    end;
  finally
    if counted then
      InterLockedDecrement(GActiveConns);
    LWLangSetRequest('');
    GReqIdUser := '';
    GReqIdRoles := '';
    GReqIdToken := '';
    GReqIdTs := '';
  end;
end;

{ M8：内置端点的允许方法表。空串 = 不校验（插件 /lw/ajax/ 等自行决定）。
  GET 端点同时放行 HEAD（浏览器/探针会用 HEAD 检查资源） }
function LWAllowedMethods(const APath: string): string;
begin
  Result := '';
  if (APath = '/') or (APath = '/index.html') or (APath = '/favicon.ico') or
     (APath = '/lw/api/forms') or (APath = '/lw/api/tree') or
     (APath = '/lw/api/poll') or (APath = '/lw/api/log') or
     (APath = '/lw/api/attach') or (APath = '/lw/download') or
     (APath = '/lw/view') or (APath = '/lw/api/plugins') or
     (APath = '/lw/api/captcha') or
     (APath = '/lw/healthz') or (APath = '/lw/health') or
     (Copy(APath, 1, 5) = '/ext/') or (Copy(APath, 1, 6) = '/ext-') or
     (Copy(APath, 1, 8) = '/lw/tpl/') or
     (APath = '/lw/lw.js') or (APath = '/lw/lw-hw.js') or
     (APath = '/lw/lw.css') or (APath = '/lw/lw-alpine.js') or
     (APath = '/lw/lw-alpine.css') or (APath = '/lw/alpine.min.js') then
    Result := 'GET, HEAD'
  else if (APath = '/lw/api/session') or (APath = '/lw/api/event') or
     (APath = '/lw/api/detach') or
     (APath = '/lw/api/close') or (APath = '/lw/api/upload') or
     (APath = '/lw/api/dlg') or (APath = '/lw/api/dlgfile') or
     (APath = '/lw/shutdown') then
    Result := 'POST';
end;

procedure TLWServer.Route(var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  p, method, lf, tname, tfull: string;
  base, lp, formName, extVer, themeName: string;
  q: Integer;
  am: string;
  names: TStringList;
  j: TJSONObject;
  frms: TJSONArray;
  fi: Integer;
  s: TLWSession;
begin
  method := UpperCase(ARequest.Method);
  p := ARequest.URL;
  q := Pos('?', p);
  if q > 0 then p := Copy(p, 1, q - 1);
  if p = '' then p := '/';
  { M8：内置端点方法校验——方法不对返回 405 + Allow 头 }
  am := LWAllowedMethods(p);
  if (am <> '') and
     (Pos(',' + method + ',', ',' + StringReplace(am, ' ', '', [rfReplaceAll]) + ',') = 0) then
  begin
    AResponse.SetCustomHeader('Allow', am);
    Reply('{"ok":false,"err":"method not allowed"}',
      'application/json; charset=utf-8', 405, AResponse);
    Exit;
  end;

  if FCfg.Verbose then
    LWLog(Format('[lw] %s %s', [method, p]));

  { 进程级插件：/p/<名>/... 反向代理到独立 exe 上游（lwroute）。
    放在所有自身路由之前 —— 启用插件时 /p/ 归插件路由，这是保留前缀。
    但只有**登记过插件**才拦：一个插件都没有的工程直接跳过，业务里
    自建的 /p/xxx 路由照旧可用（不为没用到的功能占用命名空间）。
    Dispatch 未命中（rrNotPlugin，理论上只有 /p/ 单独出现）落到自身路由。
    例外：框架静态资源（客户端 JS/CSS、alpine.min.js、favicon、Ext 资源）
    改写成本地路径由宿主直出 —— 插件只负责业务，非业务功能由主程序处理，
    升级客户端运行时只换宿主一处 }
  if (Copy(p, 1, 3) = '/p/') and (LWRouteCount > 0) then
  begin
    lp := LWRouteStaticLocal(p);
    if lp <> '' then
      p := lp
    else if LWRouteDispatch(ARequest, AResponse, p) <> rrNotPlugin then
      Exit;
  end;

  { PWA：manifest / Service Worker / 图标 / 订阅与推送端点由框架直出。
    放在插件路由之后、业务路由之前；关闭时 LWPWAHandle 立即返回 False。 }
  if LWPWAHandle(ARequest, AResponse) then Exit;

  if (p = '/') or (p = '/index.html') then
  begin
    { ?client= 选渲染层：'alpine' 走 Alpine.js 外壳，其余走 Ext 版。
      默认取 GCfg.DefaultClient（配置文件 client= / --client=），
      两个客户端协议完全一致、可并存切换。
      base：外壳资源前缀。经代理（X-Forwarded-Prefix: /p/<名>/）时
      资源 URL 生成到代理前缀下；直接访问为 '/'，与旧行为一致 }
    base := Trim(ARequest.GetCustomHeader('X-Forwarded-Prefix'));
    { 只接受 /xxx/ 这种站内相对前缀。挡掉几类越界写法：
        //evil.com/  协议相对 URL，浏览器会把外壳资源指到外站
        /p// …      连写斜杠（含开头 //）
        \  :  %     反斜杠 / scheme 注入 / 百分号编码绕过
      这个头正常由 lwroute 代理时自己写（会覆盖客户端同名头），直连时
      客户端能塞什么就不可信，保持严格 }
    if (Length(base) < 2) or (base[1] <> '/') or
       (base[Length(base)] <> '/') or (Pos('..', base) > 0) or
       (Pos('//', base) > 0) or (Pos('\', base) > 0) or
       (Pos(':', base) > 0) or (Pos('%', base) > 0) or
       { base 会拼进 href/src 双引号属性，尖括号/引号/& 同样能越界 }
       (Pos('<', base) > 0) or (Pos('>', base) > 0) or
       (Pos('"', base) > 0) or (Pos('''', base) > 0) or
       (Pos('&', base) > 0) then
      base := '/';
    { 入口参数白名单：form 必须是已注册窗体名，ext/theme 走字符白名单。
      非法值一律回退默认，绝不原样进入 HTML。 }
    formName := QueryP(ARequest, 'form', FCfg.DefaultForm);
    if not IsRegisteredForm(formName) then
      formName := FCfg.DefaultForm;
    extVer := QueryP(ARequest, 'ext', FCfg.DefaultExt);
    if not LWIsSafeExtVer(extVer) then
      extVer := FCfg.DefaultExt;
    themeName := QueryP(ARequest, 'theme', FCfg.Theme);
    if not LWIsSafeToken(themeName) then
      themeName := FCfg.Theme;
    if SameText(QueryP(ARequest, 'client', FCfg.DefaultClient), 'alpine') then
      ServeAlpineIndex(formName, base, AResponse)
    else
      ServeIndex(extVer, formName, themeName, base, AResponse);
    Exit;
  end;

  if p = '/favicon.ico' then
  begin
    { 站点图标：先找 --root 下的 favicon.ico，再找 exe 同目录。
      都没有时保持 204 —— 浏览器显示默认图标，行为同旧版 }
    if FileExists(IncludeTrailingPathDelimiter(FCfg.Root) + 'favicon.ico') then
      ServeFile(IncludeTrailingPathDelimiter(FCfg.Root) + 'favicon.ico', AResponse)
    else if FileExists(ExtractFilePath(ParamStr(0)) + 'favicon.ico') then
      ServeFile(ExtractFilePath(ParamStr(0)) + 'favicon.ico', AResponse)
    else
      AResponse.Code := 204;
    if AResponse.Code = 200 then
      AResponse.SetCustomHeader('Cache-Control', 'public, max-age=86400');
    Exit;
  end;

  { 负载均衡 / k8s 探针：不建会话、不碰磁盘，纯内存读 }
  if (p = '/lw/healthz') or (p = '/lw/health') then
  begin
    ApiHealth(AResponse);
    Exit;
  end;

  { 优雅退出：只有配了 --shutdown-token= 时才存在这个端点（见 ApiShutdown）。
    没配就落到后面的普通路由，等同"没有这个路径" }
  if (p = '/lw/shutdown') and (FCfg.ShutdownToken <> '') then
  begin
    ApiShutdown(ARequest, AResponse);
    Exit;
  end;

  { 图形验证码图片。不走会话：令牌本身就是"哪一张图"的凭证，
    放在静态资源判断之前，免得被当成未知路径 }
  if p = '/lw/api/captcha' then
  begin
    ApiCaptcha(ARequest, AResponse);
    Exit;
  end;

  { 自定义 AJAX 端点（第三方 JS 逃生舱）。放在静态资源之前判断，
    名字里允许带 '/'，比如 /lw/ajax/orders/stats }
  if Copy(p, 1, 9) = '/lw/ajax/' then
  begin
    ApiAjax(ARequest, AResponse);
    Exit;
  end;

  if Copy(p, 1, 5) = '/ext/' then
  begin
    ServeExt(p, AResponse);
    Exit;
  end;

  if (p = '/lw/lw.js') or (p = '/lw/lw-hw.js') or (p = '/lw/lw.css') or

     (p = '/lw/lw-alpine.js') or (p = '/lw/lw-alpine.css') or
     (p = '/lw/alpine.min.js') then
  begin
    lf := LWFindClientFile(ExtractFileName(p), FCfg.Root);
    if lf <> '' then
      ServeFile(lf, AResponse)
    else
      Reply('404 not found: ' + ExtractFileName(p) +
        '（部署目录需含 src/client/ 或 lw/' + ExtractFileName(p) +
        '，或把该文件拷到 exe 同目录）',
        'text/plain; charset=utf-8', 404, AResponse);
    Exit;
  end;

  { 窗体布局模板（方案 B，自研）：/lw/tpl/<名称>.m.html（移动）、
    /lw/tpl/<名称>.html（桌面）。
    纯静态资源：不建会话、不碰会话锁。名称只放行文件名字符，
    挡掉路径穿越；查找顺序 <root>\tpl\ -> <exe目录>\tpl\（与 favicon
    的部署惯例一致）。模板由客户端 fetch 后在浏览器里对 {%控件名%}
    占位符做 DOM 搬迁，服务端不解析模板内容。 }
  if Copy(p, 1, 8) = '/lw/tpl/' then
  begin
    tname := Copy(p, 9, MaxInt);
    if (tname = '') or (Pos('..', tname) > 0) or (Pos(':', tname) > 0) or
       (Pos('/', tname) > 0) or (Pos('\', tname) > 0) then
      Reply('403 forbidden', 'text/plain; charset=utf-8', 403, AResponse)
    else
    begin
      tfull := IncludeTrailingPathDelimiter(FCfg.Root) + 'tpl' + PathDelim + tname;
      if not FileExists(tfull) then
        tfull := ExtractFilePath(ParamStr(0)) + 'tpl' + PathDelim + tname;
      if FileExists(tfull) then
        ServeFile(tfull, AResponse)
      else
        Reply('404 no template: ' + tname,
          'text/plain; charset=utf-8', 404, AResponse);
    end;
    Exit;
  end;

  if p = '/lw/api/forms' then
  begin
    { M4：返回真实已注册窗体清单（FLister 由 lwapp 注入，避免反向依赖） }
    names := TStringList.Create;
    j := TJSONObject.Create;
    try
      if Assigned(FLister) then
        FLister(names);
      frms := TJSONArray.Create;
      for fi := 0 to names.Count - 1 do
        frms.Add(names[fi]);
      j.Add('ok', True);
      j.Add('ver', LW_VERSION);
      j.Add('form', FCfg.DefaultForm);
      j.Add('forms', frms);
      Reply(j.AsJSON, 'application/json; charset=utf-8', 200, AResponse);
    finally
      j.Free;
      names.Free;
    end;
    Exit;
  end;

  { 进程级插件清单（lwroute 登记表）：测试与主页面导航用。
    names 是逗号分隔的插件名，对应页面路径 /p/<名>/ }
  if p = '/lw/api/plugins' then
  begin
    Reply('{"ok":true,"ver":"' + LW_VERSION + '","names":["' +
      StringReplace(LWRouteNames, ',', '","', [rfReplaceAll]) + '"]}',
      'application/json; charset=utf-8', 200, AResponse);
    Exit;
  end;

  if p = '/lw/api/session' then
  begin
    ApiSession(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/attach' then
  begin
    ApiAttach(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/detach' then
  begin
    ApiDetach(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/tree' then
  begin
    ApiTree(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/event' then
  begin
    ApiEvent(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/poll' then
  begin
    ApiPoll(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/log' then
  begin
    ApiLog(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/upload' then
  begin
    ApiUpload(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/dlg' then
  begin
    ApiDialog(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/dlgfile' then
  begin
    ApiDialogFile(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/download' then
  begin
    ApiDownload(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/view' then
  begin
    ApiView(ARequest, AResponse);
    Exit;
  end;
  if p = '/lw/api/close' then
  begin
    { 审计：会话关闭路径同样摘除页签（先摘再 Remove，Remove 负责释放） }
    s := FStore.Find(RequestSid(ARequest));
    if s <> nil then
      try
        s.DetachTab(QueryP(ARequest, 'tab', ''), QueryP(ARequest, 'pg', ''));
      finally
        FStore.Release(s);
      end;
    FStore.Remove(RequestSid(ARequest));
    Reply('{"ok":true}', 'application/json; charset=utf-8', 200, AResponse);
    Exit;
  end;

  Reply('404 not found: ' + p, 'text/plain; charset=utf-8', 404, AResponse);
end;

{ ---------------- WebSocket（/lw/ws） ---------------- }

{ 升级判定：Upgrade: websocket 且路径以 /lw/ws 开头 }
{ 读一个请求头：先查标准位置，查不到再退回 CustomHeaders。
  为什么需要这个：FPC 3.2.2 的 fphttpserver 用 SetFieldByName 存请求头，
  THTTPHeader 字段表里没有映射的头（Upgrade、Sec-WebSocket-* 等）会被
  塞进 CustomHeaders，GetHeader 返回空串 —— 于是"是不是 WebSocket 升级"
  永远判 False，浏览器侧的 /lw/ws 直接落进普通路由变成 404。
  3.3.1 把常见头放进了 Headers，但两个位置都查一遍对它是无害的。 }
function LWReqHeader(aRequest: TFPHTTPConnectionRequest;
  const AStdValue: string; const AAlt: string): string;
begin
  Result := Trim(AStdValue);
  { 只有 3.2.2 需要退回 CustomHeaders 兜底；3.3.1 下保持原样（只看标准位置），
    行为与合并前一致 }
  {$IF FPC_FULLVERSION < 30301}
  if Result = '' then
    Result := Trim(aRequest.CustomHeaders.Values[AAlt]);
  {$ENDIF}
end;

procedure TLWServer.WSHandlesUpgrade(aRequest: TFPHTTPConnectionRequest;
  var aHandles: Boolean);
begin
  aHandles :=
    SameText(LWReqHeader(aRequest, aRequest.GetHeader(hhUpgrade), 'upgrade'),
      'websocket') and
    (Copy(aRequest.URL, 1, 6) = '/lw/ws');
end;

{ 会话出站指令直推：SessionPushCommand 在 WS 连接线程上同步调用这里
  （对话框指令、Show/Hide/Modal 等都是事件处理过程中产生的） }
procedure TLWServer.HandleRequestError(Sender: TObject; E: Exception);
var
  Benign: Boolean;
begin
  { FPC 3.2.2 的 WebSocket 兼容路径用异常跳出响应流程，不是故障：静默返回 }
  if E is ELWUpgraded then
    Exit;
  { 浏览器用 https:// 连到了纯 HTTP 端口：fcl-web 会把 TLS ClientHello 的
    二进制当 HTTP 请求行解析，抛 EHTTPServer「Invalid control character in
    request」，消息里带着整段握手字节 —— 刷屏且看不懂（NOTES 坑 178）。
    换成一句能照做的提示，别把用户吓以为服务崩了。 }
  if (Pos('EHTTPServer', E.ClassName) > 0) and
     (Pos('Invalid control character', E.Message) > 0) then
  begin
    LWLog('[warn] 收到非 HTTP 流量（看起来是 TLS 握手），本服务当前是 HTTP。' +
      '若浏览器地址是 https:// 请改成 http://；要 HTTPS 请在启动参数加 --ssl' +
      '（或给 --ssl-cert/--ssl-key，给证书会自动开启 HTTPS）。');
    Exit;
  end;
  { 到这里的异常都是"这一个连接"的问题：最常见是浏览器已经断开/中止了
    请求（关页签、切走、Ext 的请求超时 abort、长轮询被取消），我们这时
    才把响应写下去，socket 已死 -> TStream.WriteBuffer 抛 EWriteError
    （streams.inc:631）。fcl-web 的 TFPHTTPConnection.HandleRequest 捕获
    它、把连接标记为不可 keep-alive 并回收，服务本身完全不受影响。
    只记一行日志：不写日志的话，用户在 IDE 里看到的就是一个吓人的
    异常框，而没有任何线索说明它无害。
    断开类异常是正常现象，措辞降为 [info] 别吓人；其余（真正的服务端
    bug）保留 [warn] 并带上异常详情。 }
    Benign := (E is EWriteError) or (E is EReadError) or
    (Pos('socket', LowerCase(E.ClassName)) > 0) or
    (Pos('conn', LowerCase(E.ClassName)) > 0);
  if Benign then
    LWLog('[info] 客户端已断开，本次请求/响应中止（正常现象，无需处理）——' +
      '常见于浏览器关页签/刷新或请求超时取消；连接已被 fcl-web 自动回收，服务不受影响。')
  else
    LWLog('[warn] ' + LWLangFmt('处理请求时出错: %s: %s', [E.ClassName, E.Message]));
end;

{ 升级 + 帧主循环。FPC 3.3.1 的约定：本方法返回后连接被标记
  IsUpgraded 且 FSocket 已置 nil —— socket 所有权移交给本方法，
  循环结束后必须自己 Free（AOwnSocket=True）。
  FPC 3.2.2 走 OnRequest 里的兼容路径，socket 仍归连接对象所有，
  AOwnSocket=False，这里只关不释放。 }
procedure TLWServer.WSUpgrade(aConnection: TFPHTTPConnection;
  aRequest: TFPHTTPConnectionRequest);
begin
  WSRun(aConnection.Socket, aRequest, True);
end;

procedure TLWServer.WSRun(ASock: TSocketStream;
  aRequest: TFPHTTPConnectionRequest; AOwnSocket: Boolean);
var
  sock: TSocketStream;
  key, sid, txt, err, sjson: string;
  op: Byte;
  s: TLWSession;
  body, payload: TJSONObject;
  jd: TJSONData;
  okconn: Boolean;
  idle: Integer;
  t0, t1, t2, t3: Int64;
begin
  sock := ASock;
  key := Trim(aRequest.CustomHeaders.Values['sec-websocket-key']);
  if (sock = nil) or (key = '') then
  begin
    { 异常握手。3.3.1 下 fphttpserver 在 CheckUpgrade 返回后把 FSocket 置
      nil，所有权在我们手里 —— 这两条提前退出也必须自己 Free，否则每个
      畸形升级请求漏一个 TSocketStream（正常收尾在方法末尾的 finally 里） }
    if AOwnSocket then
      sock.Free;
    Exit;
  end;

  { RFC 6455 握手应答 }
  okconn := lwwebsocket.WSSendRaw(sock,
    'HTTP/1.1 101 Switching Protocols' + #13#10 +
    'Upgrade: websocket' + #13#10 +
    'Connection: Upgrade' + #13#10 +
    'Sec-WebSocket-Accept: ' + lwwebsocket.WSAcceptValue(key) + #13#10 + #13#10);
  if not okconn then
  begin
    if AOwnSocket then
      sock.Free;
    Exit;
  end;

  { 绑定会话：WS 连接期间持有引用，sweeper 不会清理。
    FStore.Find 之后整个循环只在最外层 Release 这一次。 }
  sid := RequestSid(aRequest);
  s := FStore.Find(sid);
  { 登记到 WS 连接表：停服时要靠它 shutdown 叫醒下面这个读循环 }
  LWWSRegister(sock);
  try
    try
      if s <> nil then
      begin
        s.Touch;
        { M1：WS 直推机制已删除，推送统一走会话出站队列 + /lw/api/poll }
      end;
      { 帧主循环：30s 没帧不是错误 —— 发 ping 保活继续等（浏览器自动回
        pong，下一轮就收到帧把 idle 清零）。连续 ~10 分钟一个帧都没有才
        认定连接已死收掉。旧的 100ms 超时直接断连是"点了没反应"的根因：
        连接活不过 100ms，浏览器 2 秒一重连，事件经常落进死连接里静默丢。 }
      idle := 0;
      while okconn do
      begin
        okconn := lwwebsocket.WSReadFrame(sock, 30000, op, txt);
        if not okconn then
        begin
          if op = Byte(lwwebsocket.WS_IDLE_SENTINEL) then
          begin
            Inc(idle);
            if idle >= 20 then
              Break;   { ~10 分钟无任何帧：连接早没了，收线程 }
            okconn := lwwebsocket.WSSendControl(sock, Byte(lwwebsocket.wsPing));
            Continue;
          end;
          Break;
        end;
        idle := 0;
        if op = Byte(lwwebsocket.wsClose) then
          Break
        else if op = Byte(lwwebsocket.wsPing) then
          okconn := lwwebsocket.WSSendControl(sock, Byte(lwwebsocket.wsPong))
        else if (op = Byte(lwwebsocket.wsText)) or (op = Byte(lwwebsocket.wsBinary)) then
        begin
          { 一帧 = 一个事件请求（与 POST /lw/api/event 的 body 同构） }
          body := nil;
          try
            try
              { 审计 3.8：GetJSON 可能返回数组/标量等合法 JSON，硬转
                TJSONObject 会按对象布局读内存而错乱。先判类型。 }
              jd := GetJSON(txt);
              if (jd <> nil) and (jd.JSONType = jtObject) then
                body := TJSONObject(jd)
              else
                jd.Free;
            except
              body := nil;
            end;
            if body = nil then
              okconn := lwwebsocket.WSSendText(sock, '{"ok":false,"err":"bad json"}')
            else if s = nil then
              okconn := lwwebsocket.WSSendText(sock, '{"ok":false,"err":"session gone"}')
            else
            begin
              s.Touch;
              err := '';
              LWSetCurrentTab(JGetStr(body, 'tab'));
              { 与 HTTP 事件路径同一把执行锁：WS 帧事件与 HTTP 事件可能
                同时到达（浏览器 WS 重连期间走 HTTP 兜底），必须串行 }
              s.LockExec;
              t0 := LWProfNow;
              try
                payload := LWHandleEvent(s, body, err);
              finally
                t1 := LWProfNow;
                s.UnlockExec;
                LWSetCurrentTab('');
              end;
              try
                if payload = nil then
                  okconn := lwwebsocket.WSSendText(sock,
                    '{"ok":false,"err":' + LWJsonEsc(err) + '}')
                else
                begin
                  t2 := LWProfNow;
                  sjson := payload.AsJSON;
                  t3 := LWProfNow;
                  okconn := lwwebsocket.WSSendText(sock, sjson);
                  if LWProfOn then
                    LWProfLog(Format('ws ev=%s id=%d', [JGetStr(body, 'ev'),
                      JGetInt(body, 'id', 0)]),
                      t1 - t0, t3 - t2, LWProfNow - t3, Length(sjson));
                end;
              finally
                payload.Free;
              end;
            end;
          finally
            body.Free;
          end;
          { 事件期间产生的对话框等指令走会话出站队列，
            由各页签的 /lw/api/poll 取走（见 SessionPushCommand） }
        end;
      end;
    finally
    end;
  finally
    LWWSUnregister(sock);
    FStore.Release(s);
    if AOwnSocket then
      sock.Free;
  end;
end;

initialization
  InitCriticalSection(GWSLock);
  GWSSocks := TList.Create;

finalization
  FreeAndNil(GWSSocks);
  DoneCriticalSection(GWSLock);

end.
