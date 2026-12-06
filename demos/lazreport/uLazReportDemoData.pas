{
  SPDX-License-Identifier: MIT  (c) 2026 szlbz(秋风) QQ:315795176 -- 见仓库根目录 LICENSE
  lazarusWeb :: uLazReportDemoData
  ------------------------------------------------------------------
  lazyreport 在线设计器 demo 的数据提供者。

  宿主（业务系统）要做的只有两件事：
    1) 继承 TLWLazReportData，实现 CreateDataSet（按名字建一个"已打开"
       的数据集）和 GetDataSetNames（设计器左侧数据树里要列哪些数据集）；
    2) 把它挂到全局变量 LWLazReportData 上（见 lazreportdemo.lpr）。

  其余全由 src/core/lwlazreport.pas 负责：
    * 按模板里的 Dataset="Orders" 找数据集，自动建同名的 TfrDBDataSet 桥接；
    * [Orders."Customer"] 这类表达式由 LazReport 自己取值；
    * 每个请求新建数据集，用完立刻释放（fcl-db 数据集不是线程安全的，
      跨请求复用会踩状态错乱，所以这里只"建"不"缓存"）。

  真实项目里把 BuildOrders / BuildItems 换成自己的查询即可 —— 只要返回
  一个已打开、字段齐全的 TDataSet，FAST 无需其它适配。
}
unit uLazReportDemoData;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DB, BufDataset, lwlazreport;

type
  TLazReportDemoData = class(TLWLAzReportData)
  public
    { 设计器数据树里列出的数据集（顺序就是显示顺序） }
    procedure GetDataSetNames(AList: TStrings); override;
    { 建一个已打开的数据集；不认识的返回 nil（宿主可能只提供一部分） }
    function CreateDataSet(const AName: string): TDataSet; override;
  end;

const
  { 模板里写 Dataset="Orders" 必须与这里的名字完全一致 }
  DS_ORDERS = 'Orders';
  DS_ITEMS  = 'Items';

implementation

{ ---------------- Orders：主表 ---------------- }

function BuildOrders: TDataSet;
var
  ds: TBufDataset;

  procedure Add(const ANo, ACust, ACity: string; AAmount: Double; ADate: TDateTime);
  begin
    ds.Append;
    ds.FieldByName('OrderNo').AsString := ANo;
    ds.FieldByName('Customer').AsString := ACust;
    ds.FieldByName('City').AsString := ACity;
    ds.FieldByName('Amount').AsCurrency := AAmount;
    ds.FieldByName('OrderDate').AsDateTime := ADate;
    ds.Post;
  end;

begin
  ds := TBufDataset.Create(nil);
  ds.Name := DS_ORDERS;
  ds.FieldDefs.Add('OrderNo', ftString, 16);
  ds.FieldDefs.Add('Customer', ftString, 40);
  ds.FieldDefs.Add('City', ftString, 20);
  ds.FieldDefs.Add('Amount', ftCurrency);
  ds.FieldDefs.Add('OrderDate', ftDate);
  ds.CreateDataSet;
  { TBufDataset 建完还要 Open 一次才能追加记录 }
  ds.Open;

  Add('SO-2026-001', '深圳市海川贸易有限公司', '深圳',  15897.00, EncodeDate(2026, 3, 2));
  Add('SO-2026-002', '广州启元电子科技有限公司', '广州', 23640.50, EncodeDate(2026, 3, 4));
  Add('SO-2026-003', '东莞市恒立五金制品厂',   '东莞',   8720.00, EncodeDate(2026, 3, 6));
  Add('SO-2026-004', '上海积微信息技术有限公司', '上海', 41200.00, EncodeDate(2026, 3, 9));
  Add('SO-2026-005', '杭州云栖网络科技有限公司', '杭州', 19480.00, EncodeDate(2026, 3, 11));
  Add('SO-2026-006', '北京长风医疗器械有限公司', '北京', 62850.75, EncodeDate(2026, 3, 13));
  Add('SO-2026-007', '成都锦程物流有限公司',    '成都',  11260.00, EncodeDate(2026, 3, 16));
  Add('SO-2026-008', '武汉光谷机电设备有限公司', '武汉', 30150.00, EncodeDate(2026, 3, 18));
  Add('SO-2026-009', '苏州精工模具制造有限公司', '苏州',  9840.00, EncodeDate(2026, 3, 20));
  Add('SO-2026-010', '西安金城建材有限公司',    '西安', 17735.25, EncodeDate(2026, 3, 23));

  Result := ds;
end;

{ ---------------- Items：明细表（示范一个主报表用两个数据集） ---------------- }

function BuildItems: TDataSet;
var
  ds: TBufDataset;

  procedure Add(const ANo, AProd: string; AQty: Integer; APrice: Double);
  begin
    ds.Append;
    ds.FieldByName('OrderNo').AsString := ANo;
    ds.FieldByName('Product').AsString := AProd;
    ds.FieldByName('Qty').AsInteger := AQty;
    ds.FieldByName('Price').AsCurrency := APrice;
    ds.FieldByName('Amount').AsCurrency := AQty * APrice;
    ds.Post;
  end;

begin
  ds := TBufDataset.Create(nil);
  ds.Name := DS_ITEMS;
  ds.FieldDefs.Add('OrderNo', ftString, 16);
  ds.FieldDefs.Add('Product', ftString, 40);
  ds.FieldDefs.Add('Qty', ftInteger);
  ds.FieldDefs.Add('Price', ftCurrency);
  ds.FieldDefs.Add('Amount', ftCurrency);
  ds.CreateDataSet;
  ds.Open;

  Add('SO-2026-001', '工控主机 IPC-610',      2, 5800.00);
  Add('SO-2026-001', '工业交换机 8 口',        4,  760.00);
  Add('SO-2026-002', '贴片电阻 0603 盘装',    20,  118.00);
  Add('SO-2026-002', '贴片电容 0805 盘装',    15,  142.50);
  Add('SO-2026-003', '不锈钢法兰 DN50',       60,   68.00);
  Add('SO-2026-003', '密封垫片 DN50',        120,   11.50);
  Add('SO-2026-004', '机架式服务器 R450',      3, 9800.00);
  Add('SO-2026-004', '万兆光模块',            12,  980.00);
  Add('SO-2026-005', '云存储一体机',           1, 14800.00);
  Add('SO-2026-006', '监护仪支架',            25, 1480.00);
  Add('SO-2026-007', '重型托盘 1200x1000',    80,  128.00);
  Add('SO-2026-008', '伺服电机 750W',         10, 2180.00);
  Add('SO-2026-009', '注塑模具 M-320',          2, 4200.00);
  Add('SO-2026-010', '彩钢板 0.5mm',         300,   52.25);

  Result := ds;
end;

{ ---------------- TLWLazReportData ---------------- }

procedure TLazReportDemoData.GetDataSetNames(AList: TStrings);
begin
  AList.Clear;
  AList.Add(DS_ORDERS);
  AList.Add(DS_ITEMS);
end;

function TLazReportDemoData.CreateDataSet(const AName: string): TDataSet;
begin
  if SameText(AName, DS_ORDERS) then
    Result := BuildOrders
  else if SameText(AName, DS_ITEMS) then
    Result := BuildItems
  else
    Result := nil;
end;

end.
