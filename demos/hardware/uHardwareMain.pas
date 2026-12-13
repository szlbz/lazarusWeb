{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: demos/hardware
  ------------------------------------------------------------------
  浏览器本地硬件接入演示（读卡器 / 高拍仪 / 串口设备）。

  演示五件事：
    1. 能力探测：页面上直接显示当前浏览器/来源下 T0~T4 哪几条通；
    2. 四条通道：T0 键盘模拟、T1 WebHID、T2 WebSerial、T4 WebUSB，
       设备型号未知也能接 —— 协议写在 hwprofiles\*.json 里；
    3. 抓包学习：点"录制"操作一次设备，停止后草稿自动发回服务端，
       填进右侧编辑器改名保存即可复用；
    4. 多设备并行：两个 TLWHardware 各自独立收发（同一页面可同时挂
       读卡器与扫码枪），状态、报文与 profile 互不干扰；
    5. 高拍仪/摄像头：直接复用 TLWCamera（安全上下文页面内取景，
       否则回退系统相机/选文件，照片走同一条上传通道）；
    6. 本地硬件桥（T5）：客户机上跑 hwbridge.exe，页面经 127.0.0.1 端口
       调它 —— 二代证 SAM 解密、OCR 这类"只有厂商 DLL 能做"的能力走这条
       路，返回的姓名/证件号直接显示在下方（号码脱敏）。见 bridge/。

  运行：
      build.bat hardware
      demos\hardware\hardwaredemo.exe --port=8117
    HID / Serial / USB 三条要求**安全上下文**，局域网访问必须带证书：
      hardwaredemo.exe --port=8117 --ssl-cert cert-ca\deploy-cert\server.crt
                       --ssl-key  cert-ca\deploy-cert\server.key
    证书要在客户机装进"受信任的根证书"，仅在提示页点"继续访问"不算安全上下文。

  注意：连接按钮不在服务端生成，而是 lw-hw.js 在浏览器里画的 ——
  WebHID/WebSerial 的 requestDevice 只认用户手势，服务端 RunJS 里调会被拒绝。
}
unit uHardwareMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, Graphics,
  fpjson, jsonparser,
  lwform, lwweb, lwhardware, lwcamera;

type
  THardwareForm = class(TLWForm)
    lblTitle: TLabel;
    lblSub: TLabel;
    gbEnv: TGroupBox;
    htmlEnv: TLWHTMLFrame;
    gbDev: TGroupBox;
    lblKind: TLabel;
    cboKind: TComboBox;
    lblProf: TLabel;
    cboProfile: TComboBox;
    hwMain: TLWHardware;
    hwSecond: TLWHardware;
    lblDev: TLabel;
    lblDev2: TLabel;
    lblCard: TLabel;
    lblCard2: TLabel;
    lblName: TLabel;
    lblName2: TLabel;
    gbBridge: TGroupBox;
    lblBridge: TLabel;
    lblIdName: TLabel;
    lblIdNo: TLabel;
    lblHint2: TLabel;
    gbProf: TGroupBox;
    lblList: TLabel;
    lstProfiles: TListBox;
    btnReload: TButton;
    btnNew: TButton;
    btnDel: TButton;
    edName: TEdit;
    btnSave: TButton;
    btnDraft: TButton;
    lblPHint: TLabel;
    mmoProfile: TMemo;
    gbPhoto: TGroupBox;
    camPhoto: TLWCamera;
    imgPhoto: TImage;
    lblPhotoHint: TLabel;
    mmoLog: TMemo;
    btnClearLog: TButton;
    lblStatus: TLabel;
    procedure FormCreate(Sender: TObject);
    procedure cboKindChange(Sender: TObject);
    procedure cboProfileChange(Sender: TObject);
    procedure hwMainData(Sender: TObject);
    procedure hwSecondData(Sender: TObject);
    procedure lstProfilesClick(Sender: TObject);
    procedure btnReloadClick(Sender: TObject);
    procedure btnNewClick(Sender: TObject);
    procedure btnSaveClick(Sender: TObject);
    procedure btnDelClick(Sender: TObject);
    procedure btnDraftClick(Sender: TObject);
    procedure camPhotoCapture(Sender: TObject; const AFileName: string);
    procedure btnClearLogClick(Sender: TObject);
  private
    procedure Log(const S: string);
    function KindOfIndex(AIndex: Integer): TLWHWKind;
    function SelectedProfile: string;
    function DefaultProfileFor(K: TLWHWKind): string;
    function ProfileKindOf(const AName: string): TLWHWKind;
    procedure SyncProfileCombo(const ASelect: string);
    procedure LoadProfileEditor(const AName: string);
    procedure DataOf(ACtl: TLWHardware; const Pfx: string;
      LDev, LCard, LName: TLabel);
    procedure ShowIdCard(const APfx: string; ACtl: TLWHardware);
    procedure ApplyChannel;
  end;

implementation

{$R *.lfm}

const
  { 通道说明。数组按枚举下标排，hwAuto 在 0 位（下拉框里不出现） }
  KIND_TEXT: array[TLWHWKind] of string = (
    '自动',
    '键盘模拟（T0，任何浏览器）',
    'USB HID（T1，需 https）',
    '串口（T2，需 https）',
    'USB（T4，需 WinUSB 驱动）',
    '本地硬件桥（T5，需先启动 hwbridge.exe）');
  KIND_PROFILE: array[TLWHWKind] of string = (
    '',
    'kb-generic',
    'hid-generic',
    'serial-generic',
    'serial-generic',
    'bridge-generic');

procedure THardwareForm.FormCreate(Sender: TObject);
var
  k: TLWHWKind;
begin
  { 第一次运行自动铺通用模板，用户不用先手写 JSON。
    桥模板单独补一次：老安装的 hwprofiles 目录非空，EnsureBuiltinProfiles
    就不会再写文件了，升级后新通道的模板得靠这一步 }
  LWEnsureBuiltinProfiles;
  LWEnsureBuiltinProfile('bridge-generic');

  { 能力面板由 lw-hw.js 填：这些信息只有浏览器知道（安全上下文 / API 是否
     存在），服务端无从判断，硬编码只会骗人 }
  htmlEnv.HTML.Text :=
    '<div data-lw-probe="1" style="padding:2px 4px"></div>' +
    '<div style="padding:2px 4px;color:var(--lw-fg3b,#5b6b7b);font-size:12px">' +
    '设备报文的字段位置写在 profile 里；型号未知时点"录制"，操作一次设备即可生成草稿。' +
    'T5 走本机硬件桥：先在客户机启动 demos\hardware\bridge\hwbridge.exe。</div>';

  cboKind.Items.Clear;
  { 枚举末尾是 hwLocal（T5 本地桥），循环上界跟着改，否则通道项少一条 }
  for k := hwKeyboard to hwLocal do
    cboKind.Items.Add(KIND_TEXT[k]);
  cboKind.ItemIndex := 0;

  SyncProfileCombo('kb-generic');
  ApplyChannel;

  mmoLog.Clear;
  Log('就绪：选择通道与 profile，然后点"连接主通道"（副通道单独点）');
  Log('提示：HID/串口需要 https 或 localhost，键盘模拟通道任何浏览器都能用');
end;

procedure THardwareForm.Log(const S: string);
begin
  mmoLog.Lines.Add(FormatDateTime('hh:nn:ss', Now) + '  ' + S);
  { 日志留最近 300 行：长时间跑批不至于把组件树撑爆 }
  while mmoLog.Lines.Count > 300 do
    mmoLog.Lines.Delete(0);
  lblStatus.Caption := S;
end;

function THardwareForm.KindOfIndex(AIndex: Integer): TLWHWKind;
begin
  { 下拉框从 hwKeyboard 开始（hwAuto 不进列表） }
  Result := TLWHWKind(Ord(hwKeyboard) + AIndex);
  if Result > hwLocal then Result := hwKeyboard;
end;

function THardwareForm.DefaultProfileFor(K: TLWHWKind): string;
begin
  Result := KIND_PROFILE[K];
end;

function THardwareForm.ProfileKindOf(const AName: string): TLWHWKind;
var
  js: string;
  d: TJSONData;
begin
  Result := hwAuto;
  js := LWProfileJSON(AName);
  if js = '' then Exit;
  d := nil;
  try
    try
      d := GetJSON(js);
    except
      Exit;
    end;
    if d is TJSONObject then
      Result := LWHWKindFromStr(TJSONObject(d).Get('kind', ''));
  finally
    d.Free;
  end;
end;

function THardwareForm.SelectedProfile: string;
begin
  if (cboProfile.ItemIndex >= 0) and (cboProfile.ItemIndex < cboProfile.Items.Count) then
    Result := cboProfile.Items[cboProfile.ItemIndex]
  else
    Result := '';
end;

{ 通道 + profile 一起下发。改完这两样，浏览器端会按新配置重挂设备 ——
  lw-hw.js 检测 data-hw-kind / data-hw-prof 变化后先断旧连接再重连 }
{ 通道短名：KIND_TEXT 里的括号说明是给下拉框用的，提示行放不下 }
function KindShort(k: TLWHWKind): string;
var
  i: Integer;
begin
  Result := KIND_TEXT[k];
  i := Pos('（', Result);
  if i > 0 then Result := Copy(Result, 1, i - 1);
end;

{ 证件号脱敏：前 6 后 4，中间打星。日志里也照此处理 —— 演示程序
  也不该把完整证件号打到屏幕和日志上，真项目更不该 }
function MaskId(const S: string): string;
begin
  if Length(S) <= 10 then Exit(S);
  Result := Copy(S, 1, 6) + StringOfChar('*', Length(S) - 10) +
    Copy(S, Length(S) - 3, 4);
end;

{ 18 位纯数字才当身份证号脱敏。读卡器的卡号长度各异，不能一律打星，
   但身份证号出现在演示的标签和日志里也不合适 —— 按形态判断最省事 }
function MaskIfId(const S: string): string;
var
  i: Integer;
begin
  Result := S;
  if Length(S) <> 18 then Exit;
  for i := 1 to Length(S) do
    if not (S[i] in ['0'..'9']) then Exit;
  Result := MaskId(S);
end;

{ 日志片段：值非空才拼接，避免出现"生于  号码"这种空档 }
function Extra(const ATitle, AVal: string): string;
begin
  if AVal = '' then Result := '' else Result := ' ' + ATitle + ' ' + AVal;
end;

procedure THardwareForm.ApplyChannel;
var
  k: TLWHWKind;
  pn: string;
begin
  k := KindOfIndex(cboKind.ItemIndex);
  pn := SelectedProfile;
  { 选错配的 profile（比如键盘通道配了 HID 模板）时回落到该通道默认模板：
     错配不报错，但设备一直"连上却没数据"，排查起来很费时间 }
  if (pn = '') or ((k <> hwAuto) and (ProfileKindOf(pn) <> hwAuto) and
     (ProfileKindOf(pn) <> k)) then
  begin
    if pn <> '' then
      Log('提示：profile ' + pn + ' 的 kind 与所选通道不一致，改用默认模板');
    pn := DefaultProfileFor(k);
  end;

  hwMain.Kind := k;
  hwMain.Profile := pn;
  hwMain.Caption := '连接主通道';
  { 副通道跟随同一通道与 profile，但 AutoStart=False：由用户点按钮显式
     连接。两个通道各自持有设备句柄，可以同时接不同硬件 }
  hwSecond.Kind := k;
  hwSecond.Profile := pn;
  hwSecond.Caption := '连接副通道';

  lblDev.Caption := '设备：—';
  lblDev2.Caption := '设备二：—';
  lblCard.Caption := '卡号：—';
  lblCard2.Caption := '卡号二：—';
  lblName.Caption := '姓名：—';
  lblName2.Caption := '姓名二：—';
  lblBridge.Caption := '桥：—';
  lblIdName.Caption := '姓名：—';
  lblIdNo.Caption := '身份证号：—';
  lblHint2.Caption :=
    '当前通道：' + KindShort(k) + '　profile：' + pn + #13#10 +
    '主/副通道各自独立收发；HID/串口需点按钮授权，键盘模拟直接监听。';
  Log('通道 -> ' + KIND_TEXT[k] + '，profile -> ' + pn);
  if k = hwLocal then
    Log('T5 提示：先在客户机启动 bridge\hwbridge.exe（默认 127.0.0.1:8737），' +
      '并把本页的 Origin 加进 hwbridge.json 的 allowOrigins');
end;

procedure THardwareForm.cboKindChange(Sender: TObject);
var
  k: TLWHWKind;
begin
  k := KindOfIndex(cboKind.ItemIndex);
  { 换通道时把 profile 也切到该通道的默认模板，避免键盘 profile 配 HID 通道 }
  SyncProfileCombo(DefaultProfileFor(k));
  ApplyChannel;
end;

procedure THardwareForm.cboProfileChange(Sender: TObject);
begin
  hwMain.Profile := SelectedProfile;
  hwSecond.Profile := SelectedProfile;
  LoadProfileEditor(SelectedProfile);
  Log('profile -> ' + SelectedProfile);
end;

procedure THardwareForm.SyncProfileCombo(const ASelect: string);
var
  names: TStringList;
  i: Integer;
begin
  names := LWProfileNames;
  try
    cboProfile.Items.BeginUpdate;
    try
      cboProfile.Items.Clear;
      for i := 0 to names.Count - 1 do
        cboProfile.Items.Add(names[i]);
    finally
      cboProfile.Items.EndUpdate;
    end;
    i := cboProfile.Items.IndexOf(ASelect);
    if i >= 0 then cboProfile.ItemIndex := i
    else if cboProfile.Items.Count > 0 then cboProfile.ItemIndex := 0
    else cboProfile.ItemIndex := -1;
  finally
    names.Free;
  end;

  lstProfiles.Items.Assign(cboProfile.Items);
  if cboProfile.ItemIndex >= 0 then
    lstProfiles.ItemIndex := cboProfile.ItemIndex;
end;

procedure THardwareForm.LoadProfileEditor(const AName: string);
begin
  if AName = '' then Exit;
  edName.Text := AName;
  mmoProfile.Text := LWProfileText(AName);
end;

procedure THardwareForm.lstProfilesClick(Sender: TObject);
begin
  if (lstProfiles.ItemIndex < 0) or (lstProfiles.ItemIndex >= lstProfiles.Items.Count) then Exit;
  LoadProfileEditor(lstProfiles.Items[lstProfiles.ItemIndex]);
end;

procedure THardwareForm.btnReloadClick(Sender: TObject);
begin
  { 外部编辑器改了文件、或者刚保存完，重新扫一遍目录 }
  SyncProfileCombo(SelectedProfile);
  Log('已刷新 profile 列表：' + IntToStr(lstProfiles.Items.Count) + ' 个');
end;

procedure THardwareForm.btnNewClick(Sender: TObject);
var
  k: TLWHWKind;
begin
  k := KindOfIndex(cboKind.ItemIndex);
  edName.Text := 'new-' + FormatDateTime('mmdd-hhnnss', Now);
  { 以当前通道的通用模板为起点，比空白更容易改对 }
  mmoProfile.Text := LWProfileText(DefaultProfileFor(k));
  Log('新建草稿：改完点"保存"，名称只用字母/数字/下划线/连字符');
end;

procedure THardwareForm.btnSaveClick(Sender: TObject);
var
  err: string;
begin
  if Trim(edName.Text) = '' then
  begin
    Log('保存失败：名称不能为空');
    Exit;
  end;
  if LWSaveProfile(edName.Text, mmoProfile.Text, err) then
  begin
    SyncProfileCombo(edName.Text);
    hwMain.Profile := edName.Text;
    hwSecond.Profile := edName.Text;
    Log('已保存 profile：' + edName.Text + '（浏览器端会按新配置重连）');
  end
  else
    Log('保存失败：' + err);
end;

procedure THardwareForm.btnDelClick(Sender: TObject);
var
  err, n: string;
begin
  { 以编辑器里那个名字为准：左侧列表/下拉框可能停在别的项上，
     按"当前选中项"删会让用户点错了还不知道删了谁 }
  n := Trim(edName.Text);
  if n = '' then n := SelectedProfile;
  if n = '' then
  begin
    Log('删除失败：先选一个 profile');
    Exit;
  end;
  if LWDeleteProfile(n, err) then
  begin
    SyncProfileCombo('');
    mmoProfile.Clear;
    Log('已删除 profile：' + n);
  end
  else
    Log('删除失败：' + err);
end;

procedure THardwareForm.btnDraftClick(Sender: TObject);
var
  d: string;
begin
  d := hwMain.Field('draft');
  { 录制可能发生在副通道上：主通道没有草稿时再看副通道 }
  if d = '' then d := hwSecond.Field('draft');
  if d = '' then
  begin
    Log('还没有草稿：先连接设备，点"录制"，操作一次后停止');
    Exit;
  end;
  mmoProfile.Text := d;
  edName.Text := 'learned-' + FormatDateTime('mmdd-hhnnss', Now);
  Log('草稿已填入编辑器：字段偏移是自动猜的，按实际报文调 offset/len 后保存');
end;

{ 标签统一写成"标题：值"。标题（含"二"字后缀）沿用原样，
   只替换冒号后的值 —— 否则副通道显示成"卡号：…"，与主通道分不清 }
function WithVal(const ACaption, AVal: string): string;
const
  { 全角冒号。注意 FPC 的字符串是字节序列：UTF-8 下它占 3 字节，
     Pos 返回的是首字节位置，直接 Copy(s,1,i) 会把它切成半个字 }
  COLON = '：';
var
  i: Integer;
begin
  i := Pos(COLON, ACaption);
  if i > 0 then
    Result := Copy(ACaption, 1, i - 1 + Length(COLON)) + AVal
  else
    Result := ACaption + COLON + AVal;
end;

{ 本地桥（T5）读到的身份证：单独铺一个结果面板。
  桥的字段名由 profile 的 fields 决定，这里认 idNo/name 这两个通用名 ——
  接真设备时把包装层的输出改成这两个键即可，界面不用动 }
procedure THardwareForm.ShowIdCard(const APfx: string; ACtl: TLWHardware);
var
  idNo, who, agency, bridge: string;
begin
  { 证件号字段名看 profile：内置 bridge-generic 把桥的 idNo 改名成 cardNo，
    真设备如果直接叫 idNo 也能认 —— 两个都试，别只认一个 }
  idNo := ACtl.Field('idNo');
  if idNo = '' then idNo := ACtl.Field('cardNo');
  if idNo = '' then Exit;
  who := ACtl.Field('name');
  if who = '' then who := '（未解析出姓名）';
  lblIdName.Caption := WithVal(lblIdName.Caption, who);
  lblIdNo.Caption := WithVal(lblIdNo.Caption, MaskId(idNo));
  { 桥一栏：设备标识 + 发证机关（profile 没映射 agency 时只有设备） }
  bridge := ACtl.Device;
  agency := ACtl.Field('agency');
  if agency <> '' then bridge := bridge + '　' + agency;
  lblBridge.Caption := WithVal(lblBridge.Caption, bridge);
  Log(APfx + '证件：' + who + Extra('性别', ACtl.Field('gender')) +
    Extra('民族', ACtl.Field('nation')) + Extra('出生', ACtl.Field('birth')) +
    '　号码 ' + MaskId(idNo) + Extra('住址', ACtl.Field('addr')));
end;

{ 设备数据到达。State 决定这次是"连上了""读到了"还是"出错了"，
   frame 才代表真正收到一张卡/一份报文。
   主副两个通道共用这段逻辑，区别只有日志前缀（Pfx）和显示标签 }
procedure THardwareForm.DataOf(ACtl: TLWHardware; const Pfx: string;
  LDev, LCard, LName: TLabel);
var
  cardNo, who: string;
begin
  if ACtl.State = 'error' then
  begin
    Log(Pfx + '错误：' + ACtl.LastError);
    lblStatus.Caption := Pfx + '通道异常：' + ACtl.LastError;
    Exit;
  end;

  if ACtl.State = 'connected' then
  begin
    LDev.Caption := WithVal(LDev.Caption, ACtl.Device);
    Log(Pfx + '已连接：' + ACtl.Device);
    Exit;
  end;

  if ACtl.State = 'closed' then
  begin
    LDev.Caption := '设备：—';
    Log(Pfx + '已断开');
    Exit;
  end;

  if ACtl.State = 'learn' then
  begin
    mmoProfile.Text := ACtl.Field('draft');
    edName.Text := 'learned-' + FormatDateTime('mmdd-hhnnss', Now);
    Log(Pfx + '录制结束：' + ACtl.Field('frames_count') + ' 帧，草稿已填进编辑器');
    Exit;
  end;

  { frame：真正的数据 }
  cardNo := ACtl.Field('cardNo');
  who := ACtl.Field('name');
  if cardNo <> '' then LCard.Caption := WithVal(LCard.Caption, MaskIfId(cardNo));
  if who <> '' then LName.Caption := WithVal(LName.Caption, who);
  if (cardNo = '') and (who = '') then
    Log(Pfx + '收到报文但 profile 没解析出字段：原始 ' + ACtl.Raw)
  else
    Log(Pfx + '读到数据：' + Trim(MaskIfId(cardNo) + ' ' + who) + '｜原始 ' + ACtl.Raw);

  { 桥回来的身份证：号码/住址等字段进专门面板，日志里只留脱敏版本 }
  ShowIdCard(Pfx, ACtl);
end;

procedure THardwareForm.hwMainData(Sender: TObject);
begin
  DataOf(hwMain, '', lblDev, lblCard, lblName);
end;

{ 副通道：与主通道完全独立 —— 各自的设备句柄、报文缓冲、学习状态。
   同一页面同时插读卡器与扫码枪时，两边各报各的，互不串台 }
procedure THardwareForm.hwSecondData(Sender: TObject);
begin
  DataOf(hwSecond, '② ', lblDev2, lblCard2, lblName2);
end;

procedure THardwareForm.camPhotoCapture(Sender: TObject; const AFileName: string);
begin
  lblPhotoHint.Caption := '最近照片：' + ExtractFileName(AFileName) + #13#10 +
    '服务端已落盘；浏览器里的预览是本地回显，不走组件树。';
  Log('照片已上传：' + ExtractFileName(AFileName));
end;

procedure THardwareForm.btnClearLogClick(Sender: TObject);
begin
  mmoLog.Clear;
  Log('日志已清空');
end;

end.
