{
  lazarusWeb :: lwconvert_core
  ------------------------------------------------------------------
  桌面工程 -> lazarusWeb 工程转换器的核心逻辑。

  从 lwconvert.lpr 抽出来的单元（原 lwconvert.lpr 是单文件程序，
  GUI 版 lwconvert_gui 需要复用同一套逻辑，控制台版只留命令行壳）。

  职责不变：
    - 只做确定性的文本改写，不猜业务语义；
    - 源文件按字节读写，GBK/UTF-8 都不会被转码破坏；
    - 不依赖 LCL —— 控制台版用纯 fpc 就能编。
}
unit lwconvert_core;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils;

const
  VERSION = '2.1';

type
  TUnitInfo = class
    RelFile: string;      { unit1.pas（相对工程目录） }
    UName: string;        { Unit1 }
    BaseClass: string;    { TForm / TDataModule / '' }
    FormClass: string;    { TForm1 —— 被改写过的窗体类 }
    LfmRoot: string;      { Form1 —— .lfm 根组件名 }
  end;

  TConv = class
  public
    SrcDir: string;
    ProjName: string;             { project1（主程序名） }
    OutDir: string;
    Root: string;                 { lazarusWeb 根目录 }
    Units: TList;                 { TUnitInfo }
    Copied: TStringList;          { 全部复制的文件（相对路径） }
    Changed: TStringList;         { "unit1.pas: TForm1 -> TLWForm" }
    Registers: TStringList;       { TLWApp.Register(TForm1) 顺序 }
    Warnings: TStringList;
    Skipped: TStringList;         { 未转换的 class(Txxx)（非 TForm 基类） }
    Matrix: TStringList;          { 类名 -> ok/placeholder/...（来自 CONTROL_MATRIX.md） }
    Pkgs: TStringList;            { 原 .lpi 的 RequiredPackages（按原顺序保留） }
    ExtraUnits: TStringList;      { .lfm 命中控件需要补进 .lpr uses 的单元：单元名=控件类 }
    NeedDateTimeCtrls: Boolean;   { .lfm 里有 TDateTimePicker（DateTimeCtrls 包） }
    constructor Create;
    destructor Destroy; override;
  end;

  TNode = class
    Name: string;
    Cls: string;
    Children: TList;
    constructor Create(const AName, ACls: string);
    destructor Destroy; override;
  end;

  TFormReport = class
    LfmFile: string;
    Root: TNode;
    Counts: TStringList;
    Unknown: TStringList;
  end;

{ ==================== 字节级文件读写 ==================== }

function LoadRaw(const AFile: string): RawByteString;
procedure SaveRaw(const AFile: string; const S: RawByteString);
function SplitLines(const S: RawByteString): TStringList;
function JoinLines(ALines: TStringList; const AEol: RawByteString): RawByteString;
function DetectEol(const S: RawByteString): RawByteString;

{ ==================== 目录扫描 / 复制 ==================== }

function SkipDir(const AName: string): Boolean;
function SkipFile(const AName: string): Boolean;
procedure CollectFiles(const ADir, AMask: string; AList: TStringList);
procedure CopyTree(const ASrc, ADst: string; AConv: TConv);

{ ==================== .lfm 解析 ==================== }

function ParseLfm(const AFile: string; out AErr: string): TNode;
procedure CollectCounts(ANode: TNode; ACounts, AUnknown: TStringList; AIsRoot: Boolean;
  AMatrix: TStringList);

{ ==================== 支持度矩阵（来自 docs/CONTROL_MATRIX.md） ==================== }

procedure LoadControlMatrix(const ARoot: string; AMap: TStringList);
function StatusText(const AStatus: string): string;

{ ==================== 报告 ==================== }

procedure WriteReport(ACtx: TConv; AReports: TList; const AOutFile: string);

{ ==================== 转换主流程 ==================== }

function DoConvert(ACtx: TConv; const AProjLpi, AProjLpr: string): Boolean;

{ ==================== 工程定位 ==================== }

function FindProjectIn(const ADir: string; out ALpi, ALpr: string): Boolean;
function FindLazarusWebRoot(const AStart: string): string;

implementation

{ ==================== 字节级文件读写 ==================== }

function LoadRaw(const AFile: string): RawByteString;
var
  fs: TFileStream;
  n: Int64;
begin
  Result := '';
  fs := TFileStream.Create(AFile, fmOpenRead or fmShareDenyNone);
  try
    n := fs.Size;
    SetLength(Result, n);
    if n > 0 then fs.ReadBuffer(Result[1], n);
  finally
    fs.Free;
  end;
end;

procedure SaveRaw(const AFile: string; const S: RawByteString);
var
  fs: TFileStream;
begin
  ForceDirectories(ExtractFileDir(AFile));
  fs := TFileStream.Create(AFile, fmCreate);
  try
    if Length(S) > 0 then fs.WriteBuffer(S[1], Length(S));
  finally
    fs.Free;
  end;
end;

function SplitLines(const S: RawByteString): TStringList;
var
  i, start, n: Integer;
  line: RawByteString;
begin
  Result := TStringList.Create;
  Result.SkipLastLineBreak := True;
  n := Length(S);
  start := 1;
  i := 1;
  while i <= n do
  begin
    if S[i] = #10 then
    begin
      line := Copy(S, start, i - start);
      if (Length(line) > 0) and (line[Length(line)] = #13) then
        SetLength(line, Length(line) - 1);
      Result.Add(line);
      start := i + 1;
    end;
    Inc(i);
  end;
  if start <= n then
    Result.Add(Copy(S, start, n - start + 1));
end;

function JoinLines(ALines: TStringList; const AEol: RawByteString): RawByteString;
var
  i: Integer;
begin
  Result := '';
  for i := 0 to ALines.Count - 1 do
  begin
    if i > 0 then Result := Result + AEol;
    Result := Result + RawByteString(ALines[i]);
  end;
  if ALines.Count > 0 then Result := Result + AEol;
end;

{ 检测原文件的换行风格 }
function DetectEol(const S: RawByteString): RawByteString;
var
  p: Integer;
begin
  p := Pos(#13#10, S);
  if p > 0 then
    Result := #13#10
  else if Pos(#10, S) > 0 then
    Result := #10
  else
    Result := #13#10;
end;

{ ==================== 文本小工具 ==================== }

function PosCI(const ASub, AText: string): Integer;
begin
  Result := Pos(LowerCase(ASub), LowerCase(AText));
end;

function Trim2(const S: string): string;
begin
  Result := Trim(S);
  while (Length(Result) > 0) and (Result[Length(Result)] in [#13, #10]) do
    SetLength(Result, Length(Result) - 1);
end;

{ 从 APos（指向标识符的最后一个字符）往回取一个标识符 }
function WordBefore(const AText: string; APos: Integer): string;
var
  a: Integer;
begin
  a := APos;
  while (a >= 1) and (AText[a] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) do
    Dec(a);
  Result := Copy(AText, a + 1, APos - a);
end;

function PathPartsOf(const APath: string): TStringList;
var
  i: Integer;
  p: string;
begin
  Result := TStringList.Create;
  p := ExpandFileName(APath);
  p := StringReplace(p, '/', PathDelim, [rfReplaceAll]);
  Result.Delimiter := PathDelim;
  Result.StrictDelimiter := True;
  Result.DelimitedText := ExcludeTrailingPathDelimiter(p);
end;

{ 从 AFromDir 指向 AToDir 的相对路径（同盘才可能成功，失败返回绝对路径） }
function RelPath(const AFromDir, AToDir: string): string;
var
  f, t: TStringList;
  i, common: Integer;
begin
  f := PathPartsOf(AFromDir);
  t := PathPartsOf(AToDir);
  try
    if (f.Count = 0) or (t.Count = 0) or
       (not SameText(f[0], t[0])) then
      Exit(ExcludeTrailingPathDelimiter(ExpandFileName(AToDir)));
    common := 0;
    while (common < f.Count) and (common < t.Count) and
          SameText(f[common], t[common]) do
      Inc(common);
    if common = 0 then
      Exit(ExcludeTrailingPathDelimiter(ExpandFileName(AToDir)));
    Result := '';
    for i := common to f.Count - 1 do
      Result := Result + '..' + PathDelim;
    for i := common to t.Count - 1 do
      Result := Result + t[i] + PathDelim;
    if Result = '' then
      Result := '.'
    else
      SetLength(Result, Length(Result) - 1);
  finally
    f.Free;
    t.Free;
  end;
end;

{ 相对于工程目录的文件名（ExtractRelativePath 要求 Base 带分隔符，这里统一兜住）}
function RelFileIn(const ADir, AFile: string): string;
begin
  Result := ExtractRelativePath(IncludeTrailingPathDelimiter(ExpandFileName(ADir)),
    ExpandFileName(AFile));
  Result := StringReplace(Result, '/', PathDelim, [rfReplaceAll]);
end;

{ ==================== 目录扫描 / 复制 ==================== }

function SkipDir(const AName: string): Boolean;
begin
  Result := SameText(AName, 'lib') or SameText(AName, 'backup') or
    SameText(AName, 'backups') or SameText(AName, '.git') or
    SameText(AName, '.svn') or SameText(AName, '__history');
end;

function SkipFile(const AName: string): Boolean;
var
  ext: string;
begin
  ext := LowerCase(ExtractFileExt(AName));
  Result := (ext = '.exe') or (ext = '.o') or (ext = '.ppu') or
    (ext = '.obj') or (ext = '.compiled') or (ext = '.log') or
    (ext = '.dbg') or (ext = '.bak') or (ext = '.lps') or
    (ext = '.a') or (ext = '.or') or
    (ext = '.dll') or (ext = '.so') or (ext = '.dylib');
end;

procedure CollectFiles(const ADir, AMask: string; AList: TStringList);
var
  sr: TSearchRec;
  sub: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(ADir) + AMask, faAnyFile, sr) = 0 then
  try
    repeat
      if (sr.Attr and faDirectory) = 0 then
        AList.Add(IncludeTrailingPathDelimiter(ADir) + sr.Name);
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
  if FindFirst(IncludeTrailingPathDelimiter(ADir) + '*', faDirectory, sr) = 0 then
  try
    repeat
      sub := sr.Name;
      if ((sr.Attr and faDirectory) <> 0) and (sub <> '.') and (sub <> '..') and
         (not SkipDir(sub)) then
        CollectFiles(IncludeTrailingPathDelimiter(ADir) + sub, AMask, AList);
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
end;

{ 复制整个工程（跳过产物目录；跳过输出目录自身） }
procedure CopyTree(const ASrc, ADst: string; AConv: TConv);
var
  sr: TSearchRec;
  sub, s, d: string;
begin
  ForceDirectories(ADst);
  if FindFirst(IncludeTrailingPathDelimiter(ASrc) + '*', faAnyFile, sr) = 0 then
  try
    repeat
      sub := sr.Name;
      if (sub = '.') or (sub = '..') then Continue;
      s := IncludeTrailingPathDelimiter(ASrc) + sub;
      d := IncludeTrailingPathDelimiter(ADst) + sub;
      if (sr.Attr and faDirectory) <> 0 then
      begin
        if SkipDir(sub) then Continue;
        { 输出目录可能就在源目录里，别自己复制自己 }
        if SameText(ExpandFileName(s), ExpandFileName(AConv.OutDir)) then Continue;
        CopyTree(s, d, AConv);
      end
      else
      begin
        if SkipFile(sub) then Continue;
        { 单个文件失败不能拖垮整次转换：先例是 QF123 工程里嵌套了一份
          Lazarus 源码副本，其中中文文件名在 ANSI 版 FindFirst 下变成 '?'，
          LoadRaw 抛 EFOpenError 直接终止 DoConvert —— 输出目录留上一轮的
          旧文件，用户看到的是「转换成功但窗体没改写」。 }
        try
          ForceDirectories(ExtractFileDir(d));
          SaveRaw(d, LoadRaw(s));
          AConv.Copied.Add(sub);
        except
          on E: Exception do
            AConv.Warnings.Add('复制失败（已跳过）: ' + s + ' — ' + E.Message);
        end;
      end;
    until FindNext(sr) <> 0;
  finally
    FindClose(sr);
  end;
end;

{ ==================== .lfm 解析 ==================== }

function ParseObjectLine(const ALine: string; out AName, ACls: string): Boolean;
var
  s, p: string;
  c1, c2: Integer;
begin
  Result := False;
  s := Trim(ALine);
  if Copy(s, 1, 7) = 'object ' then
    Delete(s, 1, 7)
  else if Copy(s, 1, 6) = 'inline ' then
    Delete(s, 1, 6)
  else
    Exit;
  c1 := Pos(':', s);
  if c1 < 2 then Exit;
  AName := Trim(Copy(s, 1, c1 - 1));
  p := Trim(Copy(s, c1 + 1, MaxInt));
  c2 := Pos(' ', p);
  if c2 > 0 then
    p := Copy(p, 1, c2 - 1);
  ACls := p;
  Result := (AName <> '') and (ACls <> '');
end;

function IsEndLine(const ALine: string): Boolean;
var
  s: string;
begin
  s := Trim(ALine);
  Result := (s = 'end') or (Copy(s, 1, 4) = 'end>');
end;

function ParseLfm(const AFile: string; out AErr: string): TNode;
var
  sl: TStringList;
  stack: TList;
  i: Integer;
  nm, cs: string;
  nd: TNode;
begin
  Result := nil;
  AErr := '';
  sl := TStringList.Create;
  stack := TList.Create;
  try
    try
      sl.Text := string(LoadRaw(AFile));
    except
      on E: Exception do
      begin
        AErr := E.Message;
        Exit;
      end;
    end;
    for i := 0 to sl.Count - 1 do
    begin
      if ParseObjectLine(sl[i], nm, cs) then
      begin
        nd := TNode.Create(nm, cs);
        if stack.Count = 0 then
        begin
          if Result <> nil then
          begin
            AErr := '一个文件里有多个根对象';
            nd.Free;
            Exit;
          end;
          Result := nd;
        end
        else
          TNode(stack[stack.Count - 1]).Children.Add(nd);
        stack.Add(nd);
      end
      else if IsEndLine(sl[i]) then
      begin
        if stack.Count > 0 then
          stack.Delete(stack.Count - 1);
      end;
    end;
    if Result = nil then
      AErr := '没有找到根对象';
  finally
    stack.Free;
    sl.Free;
  end;
end;

procedure CollectCounts(ANode: TNode; ACounts, AUnknown: TStringList; AIsRoot: Boolean;
  AMatrix: TStringList);
var
  i, n: Integer;
  lvl: string;
begin
  if not AIsRoot then
  begin
    n := ACounts.IndexOf(ANode.Cls);
    if n < 0 then
      ACounts.AddObject(ANode.Cls, TObject(PtrInt(1)))
    else
      ACounts.Objects[n] := TObject(PtrInt(PtrInt(ACounts.Objects[n]) + 1));
    if AMatrix.IndexOfName(ANode.Cls) >= 0 then
      lvl := AMatrix.Values[ANode.Cls]
    else
      lvl := '';
    if (lvl <> 'ok') and (lvl <> '可用') and (AUnknown.IndexOf(ANode.Cls) < 0) then
      AUnknown.Add(ANode.Cls);
  end;
  for i := 0 to ANode.Children.Count - 1 do
    CollectCounts(TNode(ANode.Children[i]), ACounts, AUnknown, False, AMatrix);
end;

{ ==================== 支持度矩阵（来自 docs/CONTROL_MATRIX.md） ==================== }

procedure LoadControlMatrix(const ARoot: string; AMap: TStringList);
var
  f: string;
  sl: TStringList;
  i, p1, p2, p3, p4: Integer;
  s, cls, status: string;
begin
  f := IncludeTrailingPathDelimiter(ARoot) + 'docs' + PathDelim + 'CONTROL_MATRIX.md';
  if not FileExists(f) then Exit;
  sl := TStringList.Create;
  try
    sl.Text := string(LoadRaw(f));
    for i := 0 to sl.Count - 1 do
    begin
      s := Trim(sl[i]);
      if (Copy(s, 1, 3) <> '| `') then Continue;
      p1 := Pos('|', s);
      p2 := PosEx('|', s, p1 + 1);   { class 之后 }
      p3 := PosEx('|', s, p2 + 1);   { kind 之后 }
      p4 := PosEx('|', s, p3 + 1);   { status 之后 }
      if (p2 < 0) or (p3 < 0) or (p4 < 0) then Continue;
      cls := Trim(Copy(s, p1 + 1, p2 - p1 - 1));
      cls := StringReplace(cls, '`', '', [rfReplaceAll]);
      status := Trim(Copy(s, p3 + 1, p4 - p3 - 1));
      if (cls <> '') and (Pos(' ', cls) = 0) then
        AMap.Values[cls] := status;
    end;
  finally
    sl.Free;
  end;
end;

{ 控件类 -> 运行期登记单元（src/core）。这些控件各自的单元在 initialization
  里登记 kind / 回写（lwdatetime / lwhardware …），或提供 nogui 适配（lwtimer
  由 lwws 的 TLWWidgetSet 转调）；转换后的 .lpr 只补 lwapp 不够，.lfm 命中就补。
  TTimer 是标准 LCL 非可视组件，lwtimer 由 lwapp -> lwws 已带入，这里显式补上
  保证转换产物里的标准 TTimer 在 nogui 下可用。 }
function ControlUnitFor(const ACls: string): string;
begin
  Result := '';
  if SameText(ACls, 'TDateTimePicker') then Result := 'lwdatetime'
  else if SameText(ACls, 'TTimer') then Result := 'lwtimer'
  else if SameText(ACls, 'TLWHardware') then Result := 'lwhardware'
  else if SameText(ACls, 'TLWFileUpload') then Result := 'lwfileupload'
  else if SameText(ACls, 'TLWCamera') then Result := 'lwcamera'
  else if SameText(ACls, 'TLWCaptcha') then Result := 'lwcaptcha'
  else if SameText(ACls, 'TLWChart') then Result := 'lwchart'
  else if SameText(ACls, 'TLWGauge') or SameText(ACls, 'TLWColorPicker') then
    Result := 'lwui'
  else if SameText(ACls, 'TLWDBGrid') then Result := 'lwdbgrid'
  else if SameText(ACls, 'TLWDBNavigator') then Result := 'lwdbnav'
  else if SameText(ACls, 'TLWDBTreeView') then Result := 'lwdbtree'
  else if SameText(ACls, 'TLWDBVirtualTreeView') then Result := 'lwdbvst'
  else if SameText(ACls, 'TLWHTMLFrame') or SameText(ACls, 'TLWPDFFrame') then
    Result := 'lwweb'
  else if SameText(ACls, 'TLWSideMenu') then Result := 'lwsidemenu'
  else if SameText(ACls, 'TLWReport') then Result := 'lwreport';
end;

procedure CollectControlUnits(ACtx: TConv; ACounts: TStringList);
var
  i: Integer;
  cls, un: string;
begin
  for i := 0 to ACounts.Count - 1 do
  begin
    cls := ACounts[i];
    un := ControlUnitFor(cls);
    if (un <> '') and (ACtx.ExtraUnits.IndexOfName(un) < 0) then
      ACtx.ExtraUnits.Values[un] := cls;
  end;
end;

function StatusText(const AStatus: string): string;
begin
  if AStatus = 'ok' then Result := '支持'
  else if AStatus = 'placeholder' then Result := '占位'
  else if AStatus = 'create-failed' then Result := '无法创建'
  else if AStatus = '' then Result := '未收录'
  else Result := AStatus;
end;

{ ==================== .pas 改写 ==================== }

{ 替换 class(TForm) -> class(TLWForm)，返回改写的类名（可能多个，逗号分隔） }
function RewritePasBase(AText: RawByteString; ACtx: TConv;
  const ARelName: string; out AClasses: string): RawByteString;
var
  scan, p, q, q2, q3, i, cnt: Integer;
  s, clsName, low: string;
begin
  Result := AText;
  AClasses := '';
  cnt := 0;
  s := string(Result);
  scan := 1;
  while scan <= Length(s) do
  begin
    low := LowerCase(s);
    p := PosEx('class(', low, scan);
    if p = 0 then Break;
    q := p + 6;                               { class( 之后 }
    while (q <= Length(s)) and (s[q] = ' ') do Inc(q);
    if LowerCase(Copy(s, q, 5)) <> 'tform' then
    begin
      scan := q;                              { 不是 TForm，继续往后找 }
      Continue;
    end;
    { TForm 后面必须紧跟 ')' / ',' / 空白 —— 否则是 TFormXxx 这种自定义
      祖先类（class(TFormWithGrid)），改成 TLWFormWithGrid 会直接编译不过 }
    q3 := q + 5;
    while (q3 <= Length(s)) and (s[q3] in [' ']) do Inc(q3);
    if (q3 <= Length(s)) and (s[q3] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) then
    begin
      scan := q3;
      Continue;
    end;
    { 类名紧贴在 '=' 左边：TForm1 = class(TForm)。不能取"前面第一个等号"
      —— 前面的类声明、常量里也有等号，取到的是别人（QF123 的 TWorker） }
    clsName := '';
    i := p - 1;
    while (i >= 1) and (s[i] in [' ', #9]) do Dec(i);
    if (i >= 1) and (s[i] = '=') then
    begin
      Dec(i);
      while (i >= 1) and (s[i] in [' ', #9]) do Dec(i);
      q2 := i;                                { 标识符的最后一个字符 }
      if (q2 >= 1) and (s[q2] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) then
      begin
        while (i >= 1) and (s[i] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) do Dec(i);
        clsName := Copy(s, i + 1, q2 - i);
      end;
    end;
    s := Copy(s, 1, q - 1) + 'TLWForm' + Copy(s, q + 5, MaxInt);
    Inc(cnt);
    scan := q + 7;
    if clsName <> '' then
    begin
      if AClasses <> '' then AClasses := AClasses + ',';
      AClasses := AClasses + clsName;
      ACtx.Changed.Add(ARelName + ': ' + clsName + ' = class(TForm) -> class(TLWForm)');
    end;
  end;
  if cnt > 0 then
    Result := s;
end;

{ 注释/字符串屏蔽：把注释体与字符串字面量的内容换成空格，长度与位置都保持不变，
  这样后续 Pos/PosEx 命中的一定是真代码，拿到的偏移能直接用在原文上。
  跳过四种写法：花括号注释、圆括号注释、双斜杠行注释、单引号字符串（两个单引号
  表示一个引号）。注意编译指令（左花括号紧跟美元符）不是注释，整段原样保留。
  换行符原样保留。 }
function MaskNonCode(const S: string): string;
var
  i, n: Integer;
  c: Char;
begin
  Result := S;
  n := Length(S);
  i := 1;
  while i <= n do
  begin
    c := S[i];
    if c = '{' then
    begin
      if (i < n) and (S[i + 1] = '$') then
      begin
        { 编译指令：原样保留，一直跳到配对的右花括号 }
        Inc(i, 2);
        while (i <= n) and (S[i] <> '}') do Inc(i);
        Inc(i);
      end
      else
      begin
        Result[i] := ' ';
        Inc(i);
        while (i <= n) and (S[i] <> '}') do
        begin
          if not (S[i] in [#10, #13]) then Result[i] := ' ';
          Inc(i);
        end;
        if i <= n then Result[i] := ' ';
        Inc(i);
      end;
    end
    else if (c = '(') and (i < n) and (S[i + 1] = '*') then
    begin
      Result[i] := ' ';
      Result[i + 1] := ' ';
      Inc(i, 2);
      while i <= n do
      begin
        if (S[i] = '*') and (i < n) and (S[i + 1] = ')') then
        begin
          Result[i] := ' ';
          Result[i + 1] := ' ';
          Inc(i, 2);
          Break;
        end;
        if not (S[i] in [#10, #13]) then Result[i] := ' ';
        Inc(i);
      end;
    end
    else if (c = '/') and (i < n) and (S[i + 1] = '/') then
    begin
      while (i <= n) and not (S[i] in [#10, #13]) do
      begin
        Result[i] := ' ';
        Inc(i);
      end;
    end
    else if c = '''' then
    begin
      Inc(i);
      while i <= n do
      begin
        if S[i] = '''' then
        begin
          if (i < n) and (S[i + 1] = '''') then
          begin
            Result[i] := ' ';
            Result[i + 1] := ' ';
            Inc(i, 2);
          end
          else
          begin
            Inc(i);
            Break;
          end;
        end
        else
        begin
          if not (S[i] in [#10, #13]) then Result[i] := ' ';
          Inc(i);
        end;
      end;
    end
    else
      Inc(i);
  end;
end;

function IsIdentChar(Ch: Char): Boolean;
begin
  Result := Ch in ['a'..'z', 'A'..'Z', '0'..'9', '_'];
end;

{ 在（已小写的）屏蔽串里找独立的关键字：前后都不能是标识符字符，
  避免 "uses" 命中 "xxxuses" }
function FindKeywordAt(const ALowMasked, ALowKw: string; AStart: Integer): Integer;
var
  p, n: Integer;
  before, after: Char;
begin
  Result := 0;
  n := Length(ALowMasked);
  p := PosEx(ALowKw, ALowMasked, AStart);
  while p > 0 do
  begin
    before := #0;
    after := #0;
    if p > 1 then before := ALowMasked[p - 1];
    if p + Length(ALowKw) <= n then after := ALowMasked[p + Length(ALowKw)];
    if not (IsIdentChar(before) or IsIdentChar(after)) then
      Exit(p);
    p := PosEx(ALowKw, ALowMasked, p + 1);
  end;
end;

{ 定位真正该插的 uses 位置。
  不能直接取文件里第一个 uses：文件开头常常残留一段注释掉/废弃的旧单元代码，
  里面也有 interface + uses，插到那里等于白改（坑 210，khzl_find_unit.pas）。
  做法：先找文件头关键字 unit / program / library / package，再从它后面找 uses；
  一个都找不到（例如 include 片段）才退回文件里第一个 uses。 }
function FindRealUses(const ALowMasked: string): Integer;
var
  p, q: Integer;
begin
  Result := 0;
  p := FindKeywordAt(ALowMasked, 'unit', 1);
  if p = 0 then p := FindKeywordAt(ALowMasked, 'program', 1);
  if p = 0 then p := FindKeywordAt(ALowMasked, 'library', 1);
  if p = 0 then p := FindKeywordAt(ALowMasked, 'package', 1);
  if p > 0 then
  begin
    { 跳过 'unit xxx;' 这一行 }
    q := PosEx(';', ALowMasked, p);
    if q > 0 then p := q;
    Result := FindKeywordAt(ALowMasked, 'uses', p + 1);
    if Result > 0 then Exit;
  end;
  Result := FindKeywordAt(ALowMasked, 'uses', 1);
end;

{ 在 interface 段的 uses 里补一个单元名 }
function EnsureUsesUnit(AText: RawByteString; const AUnitName: string;
  out AAdded: Boolean): RawByteString;
var
  s, masked, lowMasked: string;
  usesPos, semiPos: Integer;
begin
  AAdded := False;
  Result := AText;
  s := string(Result);
  masked := MaskNonCode(s);
  lowMasked := LowerCase(masked);
  { 已在 uses 里就跳过。只在真代码里找：文件开头常有一段整块注释掉的旧单元
    代码，里面也有 uses lwform，按原文搜会把真 uses 判成"已有"（坑 210）。 }
  if FindKeywordAt(lowMasked, LowerCase(AUnitName), 1) > 0 then Exit;
  { 找真正单元头里的 uses：文件开头那段废弃代码里也有 uses，不能用 }
  usesPos := FindRealUses(lowMasked);
  if usesPos = 0 then Exit;
  semiPos := PosEx(';', masked, usesPos);
  if semiPos = 0 then Exit;
  s := Copy(s, 1, semiPos - 1) + ', ' + AUnitName + Copy(s, semiPos, MaxInt);
  AAdded := True;
  Result := s;
end;

{ ==================== .lpr 改写 ==================== }

function ExtractCreateFormClass(const ALine: string; out ACls: string): Boolean;
var
  p, q: Integer;
  args, a1: string;
begin
  Result := False;
  ACls := '';
  p := PosCI('createform(', ALine);
  if p = 0 then Exit;
  q := PosEx(')', ALine, p);
  if q = 0 then Exit;
  args := Copy(ALine, p + Length('createform('), q - p - Length('createform('));
  a1 := Trim(Copy(args, 1, Pos(',', args + ',') - 1));
  if (a1 = '') or (a1[1] <> 'T') then Exit;
  ACls := a1;
  Result := True;
end;

function LookupBaseClass(ACtx: TConv; const ACls: string): string;
var
  i: Integer;
  u: TUnitInfo;
begin
  Result := '';
  for i := 0 to ACtx.Units.Count - 1 do
  begin
    u := TUnitInfo(ACtx.Units[i]);
    if SameText(u.FormClass, ACls) then
      Exit(u.BaseClass);
  end;
end;

function RewriteLpr(AText: RawByteString; ACtx: TConv; const ARelName: string): RawByteString;
var
  sl, out2: TStringList;
  eol: RawByteString;
  i, p: Integer;
  line, cls, base: string;
  regLines: TStringList;
  hasRun, hasRes: Boolean;
begin
  eol := DetectEol(AText);
  sl := SplitLines(AText);
  out2 := TStringList.Create;
  regLines := TStringList.Create;
  try
    hasRun := False;
    hasRes := False;
    for i := 0 to sl.Count - 1 do
    begin
      line := sl[i];
      { Application.CreateForm(TXxx, Xxx); }
      if ExtractCreateFormClass(line, cls) then
      begin
        base := LookupBaseClass(ACtx, cls);
        if SameText(base, 'TDataModule') then
        begin
          { 数据模块：保留原语句（全局只建一次），给个警告 }
          out2.Add(line);
          ACtx.Warnings.Add(ARelName + ': ' + cls +
            ' 是 TDataModule，保留启动时创建（所有会话共享同一实例）');
        end
        else
        begin
          regLines.Add('  TLWApp.Register(' + cls + ');');
          ACtx.Registers.Add(cls);
          out2.Add('  TLWApp.Register(' + cls + ');   { 原 Application.CreateForm }');
          ACtx.Changed.Add(ARelName + ': Application.CreateForm(' + cls +
            ') -> TLWApp.Register(' + cls + ')');
        end;
        Continue;
      end;
      { Application.Run; }
      p := PosCI('application.run;', line);
      if p > 0 then
      begin
        line := Copy(line, 1, p - 1) + 'TLWApp.Run;' +
          Copy(line, p + Length('application.run;'), MaxInt);
        hasRun := True;
        ACtx.Changed.Add(ARelName + ': Application.Run -> TLWApp.Run');
        out2.Add(line);
        Continue;
      end;
      { $R *.res 但 .res 不存在 -> 删掉，否则 lazbuild 直接编译失败 }
      if PosCI('{$r *.res}', line) > 0 then
      begin
        hasRes := True;
        if not FileExists(IncludeTrailingPathDelimiter(ACtx.OutDir) +
          ChangeFileExt(ARelName, '.res')) then
        begin
          ACtx.Warnings.Add(ARelName + ': 没有 .res 文件，已移除 {$R *.res}');
          Continue;
        end;
      end;
      out2.Add(line);
    end;
    if not hasRun then
      ACtx.Warnings.Add(ARelName + ': 没找到 Application.Run，请手工确认入口');
    if not hasRes then ;
    Result := JoinLines(out2, eol);
  finally
    sl.Free;
    out2.Free;
    regLines.Free;
  end;
end;

{ ==================== .lpi 生成 ==================== }

function XmlEscape(const S: string): string;
begin
  Result := StringReplace(S, '&', '&amp;', [rfReplaceAll]);
  Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
  Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '&quot;', [rfReplaceAll]);
end;

function BuildLpi(ACtx: TConv; const AProjName, ATitle, ALprRel, AUnitsPath: string): string;
var
  sl: TStringList;
  i, p: Integer;
  u: TUnitInfo;
  fn: string;
begin
  sl := TStringList.Create;
  try
    sl.Add('<?xml version="1.0" encoding="UTF-8"?>');
    sl.Add('<CONFIG>');
    sl.Add('  <ProjectOptions>');
    sl.Add('    <Version Value="12"/>');
    sl.Add('    <General>');
    sl.Add('      <Flags>');
    sl.Add('        <MainUnitHasCreateFormStatements Value="False"/>');
    sl.Add('        <MainUnitHasTitleStatement Value="False"/>');
    sl.Add('      </Flags>');
    sl.Add('      <SessionStorage Value="InProjectDir"/>');
    sl.Add('      <Title Value="' + XmlEscape(ATitle) + '"/>');
    sl.Add('      <UseAppBundle Value="False"/>');
    sl.Add('    </General>');
    sl.Add('    <MacroValues Count="1">');
    sl.Add('      <Macro1 Name="LCLWidgetType" Value="nogui"/>');
    sl.Add('    </MacroValues>');
    sl.Add('    <BuildModes>');
    sl.Add('      <Item Name="Default" Default="True"/>');
    sl.Add('    </BuildModes>');
    sl.Add('    <PublishOptions>');
    sl.Add('      <Version Value="2"/>');
    sl.Add('    </PublishOptions>');
    sl.Add('    <RunParams>');
    sl.Add('      <FormatVersion Value="2"/>');
    sl.Add('    </RunParams>');
    sl.Add('    <RequiredPackages>');
    { 原工程的依赖包按原顺序保留（DateTimeCtrls / fr_lazarus / lazreport …），
      只把 LCL 保证在里面；缺了它们，工程里 uses 的第三方单元根本找不到 }
    if ACtx.Pkgs.IndexOf('LCL') < 0 then
      ACtx.Pkgs.Add('LCL');
    for i := 0 to ACtx.Pkgs.Count - 1 do
    begin
      sl.Add('      <Item>');
      sl.Add('        <PackageName Value="' + XmlEscape(ACtx.Pkgs[i]) + '"/>');
      sl.Add('      </Item>');
    end;
    sl.Add('    </RequiredPackages>');
    sl.Add('    <Units>');
    sl.Add('      <Unit>');
    sl.Add('        <Filename Value="' + XmlEscape(ALprRel) + '"/>');
    sl.Add('        <IsPartOfProject Value="True"/>');
    sl.Add('      </Unit>');
    for i := 0 to ACtx.Units.Count - 1 do
    begin
      u := TUnitInfo(ACtx.Units[i]);
      sl.Add('      <Unit>');
      sl.Add('        <Filename Value="' + XmlEscape(u.RelFile) + '"/>');
      sl.Add('        <IsPartOfProject Value="True"/>');
      if u.LfmRoot <> '' then
      begin
        sl.Add('        <ComponentName Value="' + XmlEscape(u.LfmRoot) + '"/>');
        sl.Add('        <HasResources Value="True"/>');
        sl.Add('        <ResourceBaseClass Value="Form"/>');
      end;
      sl.Add('      </Unit>');
    end;
    sl.Add('    </Units>');
    sl.Add('  </ProjectOptions>');
    sl.Add('  <CompilerOptions>');
    sl.Add('    <Version Value="11"/>');
    sl.Add('    <Target>');
    sl.Add('      <Filename Value="' + XmlEscape(AProjName) + '"/>');
    sl.Add('    </Target>');
    sl.Add('    <SearchPaths>');
    sl.Add('      <IncludeFiles Value="$(ProjOutDir)"/>');
    sl.Add('      <UnitOutputDirectory Value="lib'+DirectorySeparator+'$(TargetCPU)-$(TargetOS)"/>');
    sl.Add('      <OtherUnitFiles Value="' + XmlEscape(AUnitsPath) + '"/>');
    sl.Add('    </SearchPaths>');
    sl.Add('    <Linking>');
    sl.Add('      <Options>');
    sl.Add('        <Win32>');
    sl.Add('          <GraphicApplication Value="False"/>');
    sl.Add('        </Win32>');
    sl.Add('      </Options>');
    sl.Add('    </Linking>');
    sl.Add('  </CompilerOptions>');
    sl.Add('</CONFIG>');
    Result := sl.Text;
    { TStringList.Text 用平台换行；XML 无所谓，但保持 LF 更干净 }
    Result := StringReplace(Result, #13#10, #10, [rfReplaceAll]);
  finally
    sl.Free;
  end;
end;

{ 读原 .lpi 里的 Title / OtherUnitFiles（简单文本抓取，不做完整 XML 解析） }
procedure ReadLpiMeta(const ALpiFile: string; out ATitle, AOtherUnits: string);
var
  s: string;
  p, q: Integer;
begin
  ATitle := '';
  AOtherUnits := '';
  if not FileExists(ALpiFile) then Exit;
  s := string(LoadRaw(ALpiFile));
  p := PosCI('<Title Value="', s);
  if p > 0 then
  begin
    p := p + Length('<Title Value="');
    q := PosEx('"', s, p);
    if q > p then ATitle := Copy(s, p, q - p);
  end;
  p := PosCI('<OtherUnitFiles Value="', s);
  if p > 0 then
  begin
    p := p + Length('<OtherUnitFiles Value="');
    q := PosEx('"', s, p);
    if q > p then AOtherUnits := Copy(s, p, q - p);
  end;
end;

{ 读原 .lpi 的单元列表（<Filename Value="xx.pas"/>） }
procedure ReadLpiUnits(const ALpiFile: string; AList: TStringList);
var
  s: string;
  p, q: Integer;
  v: string;
begin
  if not FileExists(ALpiFile) then Exit;
  s := string(LoadRaw(ALpiFile));
  p := 1;
  while True do
  begin
    p := PosEx('<Filename Value="', s, p);
    if p = 0 then Break;
    p := p + Length('<Filename Value="');
    q := PosEx('"', s, p);
    if q = 0 then Break;
    v := Copy(s, p, q - p);
    if (LowerCase(ExtractFileExt(v)) = '.pas') or (LowerCase(ExtractFileExt(v)) = '.pp') then
      if AList.IndexOf(v) < 0 then AList.Add(v);
    p := q;
  end;
end;

{ 读原 .lpi 的 RequiredPackages（<PackageName Value="LCL"/>）。
  转换后必须原样保留：桌面工程往往依赖一堆第三方包（DateTimeCtrls、
  fr_lazarus、lazreport…），只写 LCL 的话生成工程一编译就"unit not found" }
procedure ReadLpiPackages(const ALpiFile: string; AList: TStringList);
var
  s: string;
  p, q: Integer;
  v: string;
begin
  if not FileExists(ALpiFile) then Exit;
  s := string(LoadRaw(ALpiFile));
  p := 1;
  while True do
  begin
    p := PosEx('<PackageName Value="', s, p);
    if p = 0 then Break;
    p := p + Length('<PackageName Value="');
    q := PosEx('"', s, p);
    if q = 0 then Break;
    v := Trim(Copy(s, p, q - p));
    if (v <> '') and (AList.IndexOf(v) < 0) then AList.Add(v);
    p := q;
  end;
end;

{ 找 .pas 里的基类：Txxx = class(TForm|TDataModule|TOther) }
procedure ScanUnitClasses(ACtx: TConv; const AFile, ARelFile: string; AInfo: TUnitInfo);
var
  sl: TStringList;
  i, p: Integer;
  s, lhs, rhs: string;
  firstCls, firstBase: string;
begin
  sl := SplitLines(LoadRaw(AFile));
  try
    AInfo.RelFile := ARelFile;
    AInfo.UName := ChangeFileExt(ExtractFileName(AFile), '');
    firstCls := '';
    firstBase := '';
    for i := 0 to sl.Count - 1 do
    begin
      s := Trim(sl[i]);
      p := PosCI('= class(', s);
      if p = 0 then Continue;
      lhs := Trim(Copy(s, 1, p - 1));
      if (lhs = '') or (lhs[1] <> 'T') or (Pos(' ', lhs) > 0) then Continue;
      rhs := Trim(Copy(s, p + Length('= class('), MaxInt));
      if (Length(rhs) > 0) and (rhs[Length(rhs)] = ')') then
        SetLength(rhs, Length(rhs) - 1);
      if Pos(',', rhs) > 0 then rhs := Trim(Copy(rhs, 1, Pos(',', rhs) - 1));
      { 窗体类不一定排在最前面：QF123 的 QFLazarusUnit.pas 先声明 5 个
        TThread 后代，TQFBuildFrm 在第 6 个。只认第一个类的话整个单元被
        判成"非 TForm"跳过 —— 表现为 base 不改成 TLWForm、uses 也没补
        lwform（坑 200）。所以这里优先认第一个 TForm 后代，一个都没有时
        才退回第一个类（TDataModule / 其它基类的判定保持不变）。 }
      if SameText(rhs, 'TForm') then
      begin
        AInfo.FormClass := lhs;
        AInfo.BaseClass := rhs;
        Exit;
      end;
      if firstCls = '' then
      begin
        firstCls := lhs;
        firstBase := rhs;
      end;
    end;
    AInfo.FormClass := firstCls;
    AInfo.BaseClass := firstBase;
  finally
    sl.Free;
  end;
end;

{ ==================== 报告 ==================== }

procedure WriteReport(ACtx: TConv; AReports: TList; const AOutFile: string);
var
  sl: TStringList;
  i, j, total, unknownTotal: Integer;
  r: TFormReport;
  cls, lvl: string;
begin
  sl := TStringList.Create;
  try
    sl.Add('# lazarusWeb 转换报告');
    sl.Add('');
    sl.Add('生成时间: ' + FormatDateTime('yyyy-mm-dd hh:nn:ss', Now));
    sl.Add('源工程  : `' + ACtx.SrcDir + '`');
    sl.Add('输出目录: `' + ACtx.OutDir + '`');
    sl.Add('转换器  : lwconvert ' + VERSION);
    sl.Add('依赖包  : ' + ACtx.Pkgs.DelimitedText);
    sl.Add('');
    sl.Add('## 一、源码改写');
    sl.Add('');
    if ACtx.Changed.Count = 0 then
      sl.Add('（没有需要改写的行）')
    else
    begin
      sl.Add('| 文件 | 改写 |');
      sl.Add('|---|---|');
      for i := 0 to ACtx.Changed.Count - 1 do
        sl.Add('| ' + ACtx.Changed[i] + ' |');
    end;
    sl.Add('');
    sl.Add('## 二、窗体注册顺序（第一个是默认窗体）');
    sl.Add('');
    if ACtx.Registers.Count = 0 then
      sl.Add('（没有找到 Application.CreateForm —— 请手工在 .lpr 里加 TLWApp.Register）')
    else
      for i := 0 to ACtx.Registers.Count - 1 do
        sl.Add(Format('%d. `TLWApp.Register(%s);`', [i + 1, ACtx.Registers[i]]));
    sl.Add('');
    sl.Add('## 三、控件支持度');
    sl.Add('');
    total := 0;
    unknownTotal := 0;
    for i := 0 to AReports.Count - 1 do
    begin
      r := TFormReport(AReports[i]);
      sl.Add('### ' + ExtractFileName(r.LfmFile));
      sl.Add('');
      sl.Add('| 控件类 | 数量 | 支持度 |');
      sl.Add('|---|---:|---|');
      for j := 0 to r.Counts.Count - 1 do
      begin
        cls := r.Counts[j];
        if ACtx.Matrix.IndexOfName(cls) >= 0 then
          lvl := StatusText(ACtx.Matrix.Values[cls])
        else
          lvl := '未收录';
        sl.Add(Format('| %s | %d | %s |', [cls, PtrInt(r.Counts.Objects[j]), lvl]));
        Inc(total, PtrInt(r.Counts.Objects[j]));
      end;
      if r.Unknown.Count > 0 then
      begin
        Inc(unknownTotal);
        sl.Add('');
        sl.Add('> 这些类不在支持矩阵里 / 只做占位：' + r.Unknown.CommaText);
      end;
      sl.Add('');
    end;
    sl.Add(Format('共 %d 个窗体、%d 个控件实例；%d 个窗体含未完整支持的控件。',
      [AReports.Count, total, unknownTotal]));
    sl.Add('');
    sl.Add('## 四、警告与待办');
    sl.Add('');
    if ACtx.Warnings.Count = 0 then
      sl.Add('无。')
    else
      for i := 0 to ACtx.Warnings.Count - 1 do
        sl.Add('- ' + ACtx.Warnings[i]);
    if ACtx.Skipped.Count > 0 then
    begin
      sl.Add('');
      sl.Add('非 TForm 基类的类（未改写基类，按原逻辑处理）：');
      for i := 0 to ACtx.Skipped.Count - 1 do
        sl.Add('- ' + ACtx.Skipped[i]);
    end;
    sl.Add('');
    sl.Add('## 五、编译与运行');
    sl.Add('');
    sl.Add('```bat');
    sl.Add('lazbuild -B --ws=nogui ' + IncludeTrailingPathDelimiter(ACtx.OutDir) +
      ACtx.ProjName + '.lpi');
    sl.Add('```');
    sl.Add('');
    SaveRaw(AOutFile, sl.Text);
  finally
    sl.Free;
  end;
end;

{ ==================== 转换主流程 ==================== }

function DoConvert(ACtx: TConv; const AProjLpi, AProjLpr: string): Boolean;
var
  lpiUnits, pasFiles, lfmFiles: TStringList;
  i, p: Integer;
  u: TUnitInfo;
  rel, src, dst, lprRel, projName, title, otherUnits, unitsPath, base: string;
  root: TNode;
  err: string;
  reports: TList;
  r: TFormReport;
  txt: RawByteString;
  classes, added, lfmDst, lt, un: string;
  added2, added3: Boolean;
begin
  Result := False;
  reports := TList.Create;
  lpiUnits := TStringList.Create;
  pasFiles := TStringList.Create;
  lfmFiles := TStringList.Create;
  try
    { 1) 复制工程 }
    CopyTree(ACtx.SrcDir, ACtx.OutDir, ACtx);

    { 2) 单元清单：优先用 .lpi 的列表（避免把不相关 .pas 也转进来） }
    ReadLpiUnits(AProjLpi, lpiUnits);
    if lpiUnits.Count = 0 then
    begin
      CollectFiles(ACtx.SrcDir, '*.pas', pasFiles);
      for i := 0 to pasFiles.Count - 1 do
        lpiUnits.Add(RelFileIn(ACtx.SrcDir, pasFiles[i]));
    end;

    { 3) 逐单元扫描 + 改写 }
    for i := 0 to lpiUnits.Count - 1 do
    begin
      rel := StringReplace(lpiUnits[i], '/', PathDelim, [rfReplaceAll]);
      src := IncludeTrailingPathDelimiter(ACtx.SrcDir) + rel;
      if not FileExists(src) then
      begin
        ACtx.Warnings.Add('单元文件不存在（.lpi 里列了但磁盘没有）: ' + rel);
        Continue;
      end;
      u := TUnitInfo.Create;
      ScanUnitClasses(ACtx, src, rel, u);
      { .lfm 根组件名 }
      dst := ChangeFileExt(src, '.lfm');
      if FileExists(dst) then
      begin
        root := ParseLfm(dst, err);
        if root <> nil then
        begin
          u.LfmRoot := root.Name;
          r := TFormReport.Create;
          r.LfmFile := dst;
          r.Root := root;
          r.Counts := TStringList.Create;
          r.Unknown := TStringList.Create;
          CollectCounts(root, r.Counts, r.Unknown, True, ACtx.Matrix);
          CollectControlUnits(ACtx, r.Counts);
          reports.Add(r);
          { DateTimeCtrls 包的 TDateTimePicker：nogui 下能创建、能序列化
            （由 lwdatetime 登记 kind 与回写），但生成工程必须带上
            DateTimeCtrls 依赖和 lwdatetime 单元，否则编译期就找不到单元 }
          if r.Counts.IndexOf('TDateTimePicker') >= 0 then
            ACtx.NeedDateTimeCtrls := True;
        end
        else
          ACtx.Warnings.Add(rel + ': .lfm 解析失败 (' + err + ')');
      end;

      { 改写：只改 TForm 基类（TDataModule 等保持原样）。
        基类已经是 TLWForm 的（人工改过，或上一轮漏改 uses 的遗留）也进来，
        交给下面只补 uses 的分支，否则这类工程永远补不上 lwform。 }
      if SameText(u.BaseClass, 'TForm') or SameText(u.BaseClass, 'TLWForm') then
      begin
        dst := IncludeTrailingPathDelimiter(ACtx.OutDir) + rel;
        txt := LoadRaw(dst);
        if PosCI('class(tform', string(txt)) > 0 then
        begin
          txt := RewritePasBase(txt, ACtx, rel, classes);
          if classes <> '' then
          begin
            u.FormClass := Trim(Copy(classes, 1, Pos(',', classes + ',') - 1));
            txt := EnsureUsesUnit(txt, 'lwform', added2);
            if added2 then
              ACtx.Changed.Add(rel + ': uses + lwform');
            SaveRaw(dst, txt);
          end;

          { .lfm 里的 TDBNavigator 必须换成子类名：TDBNavigator 这个类名
            LCL 已经注册过，RegisterClassAlias 抢不过来（NOTES 坑 41-4），
            nogui 下加载会去读 glyph 位图直接崩。 }
          lfmDst := IncludeTrailingPathDelimiter(ACtx.OutDir) + ChangeFileExt(rel, '.lfm');
          if FileExists(lfmDst) then
          begin
            lt := LoadRaw(lfmDst);
            if PosCI(': TDBNavigator', lt) > 0 then
            begin
              lt := StringReplace(lt, ': TDBNavigator', ': TLWDBNavigator',
                [rfReplaceAll, rfIgnoreCase]);
              SaveRaw(lfmDst, lt);
              txt := EnsureUsesUnit(txt, 'lwdbnav', added3);
              if added3 then
                ACtx.Changed.Add(rel + ': .lfm TDBNavigator -> TLWDBNavigator, uses + lwdbnav');
              SaveRaw(dst, txt);
            end;
          end;
        end
        else if PosCI('class(tlwform', string(txt)) > 0 then
        begin
          { 输出目录里的副本已经是 TLWForm（重复转换，或旧版本遗留）：
            基类不用再改，但 uses 必须保证有 lwform —— 原来这里直接走
            「没找到 class(TForm)」分支跳过，于是重转一次反而把 uses
            留成缺 lwform 的状态，编译期报找不到单元。 }
          txt := EnsureUsesUnit(txt, 'lwform', added2);
          if added2 then
          begin
            ACtx.Changed.Add(rel + ': uses + lwform（基类已是 TLWForm）');
            SaveRaw(dst, txt);
          end;
        end
        else
          ACtx.Warnings.Add(rel + ': 有 .lfm 但没找到 class(TForm)，跳过基类改写');
      end
      else if u.BaseClass <> '' then
        ACtx.Skipped.Add(rel + ': ' + u.FormClass + ' = class(' + u.BaseClass + ')');

      if u.FormClass <> '' then
        ACtx.Units.Add(u)
      else
        u.Free;
    end;

    { 4) 主程序改写 }
    lprRel := RelFileIn(ACtx.SrcDir, AProjLpr);
    dst := IncludeTrailingPathDelimiter(ACtx.OutDir) + lprRel;
    if not FileExists(dst) then
    begin
      ACtx.Warnings.Add('输出目录没有主程序 ' + lprRel);
      Exit;
    end;
    txt := LoadRaw(dst);
    txt := RewriteLpr(txt, ACtx, lprRel);
    txt := EnsureUsesUnit(txt, 'lwapp', added2);
    if added2 then
      ACtx.Changed.Add(lprRel + ': uses + lwapp');
    { .lfm 命中需要登记单元的控件（TDateTimePicker -> lwdatetime / TTimer ->
      lwtimer / TLWHardware -> lwhardware …）时补进 .lpr uses：它们的
      initialization 负责登记 kind 与回写（核心包不依赖第三方包，只能由用到
      它们的工程自己 uses）；lwdatetime 同时决定 .lpi 的 DateTimeCtrls 依赖 }
    for i := 0 to ACtx.ExtraUnits.Count - 1 do
    begin
      un := ACtx.ExtraUnits.Names[i];
      txt := EnsureUsesUnit(txt, un, added3);
      if added3 then
      begin
        if SameText(un, 'lwdatetime') then
          ACtx.Changed.Add(lprRel + ': uses + lwdatetime（DateTimeCtrls 支持）')
        else
          ACtx.Changed.Add(lprRel + ': uses + ' + un + '（' +
            ACtx.ExtraUnits.ValueFromIndex[i] + ' 支持）');
      end;
    end;
    SaveRaw(dst, txt);

    { 5) 生成 .lpi }
    projName := ChangeFileExt(ExtractFileName(AProjLpr), '');
    ACtx.ProjName := projName;
    ReadLpiMeta(AProjLpi, title, otherUnits);
    { 原工程的依赖包整套保留 —— 之前只写 LCL，DateTimeCtrls / fr_lazarus /
      lazreport 之类的依赖全丢，转换结果自然编译不过 }
    ReadLpiPackages(AProjLpi, ACtx.Pkgs);
    if ACtx.NeedDateTimeCtrls and (ACtx.Pkgs.IndexOf('DateTimeCtrls') < 0) then
      ACtx.Pkgs.Add('DateTimeCtrls');
    if title = '' then title := projName;
    { 搜索路径 = lazarusWeb/src/core + 原工程的额外单元路径 }
    unitsPath := RelPath(ACtx.OutDir, IncludeTrailingPathDelimiter(ACtx.Root) + 'src' + PathDelim + 'core');
    if (otherUnits <> '') and (Pos('$(ProjOutDir)', otherUnits) = 0) then
      unitsPath := unitsPath + ';' + otherUnits;
    dst := IncludeTrailingPathDelimiter(ACtx.OutDir) + projName + '.lpi';
    SaveRaw(dst, BuildLpi(ACtx, projName, title, lprRel, unitsPath));
    ACtx.Changed.Add(projName + '.lpi: 重新生成为 nogui 工程');

    { 6) 报告 }
    WriteReport(ACtx, reports, IncludeTrailingPathDelimiter(ACtx.OutDir) + 'lwconvert-report.md');
    Result := True;
  finally
    for i := 0 to reports.Count - 1 do
    begin
      r := TFormReport(reports[i]);
      r.Counts.Free;
      r.Unknown.Free;
      r.Free;
    end;
    reports.Free;
    lpiUnits.Free;
    pasFiles.Free;
    lfmFiles.Free;
  end;
end;

{ ==================== 工程定位 ==================== }

function FindProjectIn(const ADir: string; out ALpi, ALpr: string): Boolean;
var
  sr: TSearchRec;
  lpis, lprs: TStringList;
  i: Integer;
begin
  Result := False;
  ALpi := '';
  ALpr := '';
  lpis := TStringList.Create;
  lprs := TStringList.Create;
  try
    if FindFirst(IncludeTrailingPathDelimiter(ADir) + '*.lpi', faAnyFile, sr) = 0 then
    try
      repeat
        if Pos('_web', LowerCase(sr.Name)) = 0 then
          lpis.Add(IncludeTrailingPathDelimiter(ADir) + sr.Name);
      until FindNext(sr) <> 0;
    finally
      FindClose(sr);
    end;
    if FindFirst(IncludeTrailingPathDelimiter(ADir) + '*.lpr', faAnyFile, sr) = 0 then
    try
      repeat
        lprs.Add(IncludeTrailingPathDelimiter(ADir) + sr.Name);
      until FindNext(sr) <> 0;
    finally
      FindClose(sr);
    end;
    if lpis.Count > 0 then
    begin
      ALpi := lpis[0];
      for i := 0 to lprs.Count - 1 do
        if SameText(ChangeFileExt(ExtractFileName(lprs[i]), ''),
          ChangeFileExt(ExtractFileName(ALpi), '')) then
        begin
          ALpr := lprs[i];
          Break;
        end;
      if (ALpr = '') and (lprs.Count > 0) then
        ALpr := lprs[0];
      Result := ALpr <> '';
    end
    else if lprs.Count > 0 then
    begin
      ALpr := lprs[0];
      ALpi := ChangeFileExt(ALpr, '.lpi');
      Result := True;
    end;
  finally
    lpis.Free;
    lprs.Free;
  end;
end;

function FindLazarusWebRoot(const AStart: string): string;
var
  d: string;
  i: Integer;
begin
  Result := '';
  d := IncludeTrailingPathDelimiter(ExpandFileName(AStart));
  for i := 0 to 8 do
  begin
    if FileExists(d + 'src' + PathDelim + 'core' + PathDelim + 'lwapp.pas') then
      Exit(ExcludeTrailingPathDelimiter(d));
    d := ExcludeTrailingPathDelimiter(ExtractFileDir(ExcludeTrailingPathDelimiter(d)));
    if d = '' then Break;
    d := IncludeTrailingPathDelimiter(d);
  end;
end;

{ ==================== 类型实现 ==================== }

constructor TNode.Create(const AName, ACls: string);
begin
  inherited Create;
  Name := AName;
  Cls := ACls;
  Children := TList.Create;
end;

destructor TNode.Destroy;
var
  i: Integer;
begin
  for i := 0 to Children.Count - 1 do
    TNode(Children[i]).Free;
  Children.Free;
  inherited Destroy;
end;

constructor TConv.Create;
begin
  inherited Create;
  Units := TList.Create;
  Copied := TStringList.Create;
  Changed := TStringList.Create;
  Registers := TStringList.Create;
  Warnings := TStringList.Create;
  Skipped := TStringList.Create;
  Matrix := TStringList.Create;
  Pkgs := TStringList.Create;
  Pkgs.CaseSensitive := False;
  ExtraUnits := TStringList.Create;
  ExtraUnits.CaseSensitive := False;
  NeedDateTimeCtrls := False;
end;

destructor TConv.Destroy;
var
  i: Integer;
begin
  for i := 0 to Units.Count - 1 do
    TUnitInfo(Units[i]).Free;
  Units.Free;
  Copied.Free;
  Changed.Free;
  Registers.Free;
  Warnings.Free;
  Skipped.Free;
  Matrix.Free;
  Pkgs.Free;
  ExtraUnits.Free;
  inherited Destroy;
end;

end.
