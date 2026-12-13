# 组件面板图标生成脚本（24x24 PNG，蓝色 LCL 风格）
# 只给"能拖到窗体上"的控件画图标：窗体基类（TLWForm / TLWLoginForm）不进面板，
# 由向导生成，所以这里不画。
# 用法：python3 gen_icons.py  然后重新生成资源：
#   lazres ../lwdesign_icons.lrs TLWFileUpload.png TLWDBGrid.png \
#          TLWDBNavigator.png TLWChart.png TLWGauge.png TLWColorPicker.png \
#          TLWHTMLFrame.png TLWPDFFrame.png TLWSideMenu.png TLWCaptcha.png
from PIL import Image, ImageDraw

BLUE   = (59, 130, 196, 255); DBLUE = (39, 91, 150, 255)
LBLUE  = (166, 205, 236, 255); GREEN = (86, 156, 74, 255)
ORANGE = (240, 156, 40, 255); RED  = (214, 79, 79, 255)
WHITE  = (255, 255, 255, 255); GRAY = (130, 138, 148, 255)
LGRAY  = (225, 230, 236, 255); TEAL = (52, 152, 140, 255)
S = 24

def canvas():
    img = Image.new('RGBA', (S, S), (0, 0, 0, 0))
    return img, ImageDraw.Draw(img)

def window(d, x0=2, y0=3, x1=21, y1=20):
    d.rectangle([x0, y0, x1, y1], fill=WHITE, outline=DBLUE)
    d.rectangle([x0, y0, x1, y0+4], fill=BLUE)
    for i, c in enumerate((RED, ORANGE, GREEN)):
        d.rectangle([x0+2+i*3, y0+1, x0+3+i*3, y0+3], fill=c)

def arrow_up(d, x0, y0, h, color):
    cx = x0 + 3
    d.rectangle([cx, y0+4, cx+1, y0+h], fill=color)
    for i, w in enumerate((3, 2, 1)):
        d.line([cx-w, y0+4-i, cx+w+1, y0+4-i], fill=color)

def save(img, name):
    img.save(name + '.png'); print('ok', name)

img, d = canvas()
d.polygon([(4,2),(14,2),(18,6),(18,21),(4,21)], fill=WHITE, outline=DBLUE)
d.line([14,2,14,6], fill=DBLUE); d.line([14,6,18,6], fill=DBLUE)
arrow_up(d, 8, 8, 12, GREEN); d.rectangle([7, 19, 15, 20], fill=GREEN)
save(img, 'TLWFileUpload')

img, d = canvas()
d.rectangle([2, 3, 21, 20], fill=WHITE, outline=DBLUE)
d.rectangle([2, 3, 21, 7], fill=BLUE)
for x in (9, 15): d.line([x, 3, x, 20], fill=LBLUE)
for y in (11, 15): d.line([2, y, 21, y], fill=LBLUE)
d.rectangle([2, 7, 8, 10], fill=LBLUE); d.rectangle([2, 15, 8, 20], fill=LBLUE)
save(img, 'TLWDBGrid')

img, d = canvas()
d.rectangle([2, 8, 21, 16], fill=LGRAY, outline=GRAY)
def tri(cx, direction, color):
    if direction == 'L': d.polygon([(cx+1, 9), (cx+1, 15), (cx-2, 12)], fill=color)
    else: d.polygon([(cx, 9), (cx, 15), (cx+3, 12)], fill=color)
d.line([4, 9, 4, 15], fill=RED); tri(5, 'L', RED)
tri(11, 'L', ORANGE); tri(13, 'R', GREEN)
tri(18, 'R', BLUE); d.line([19, 9, 19, 15], fill=BLUE)
save(img, 'TLWDBNavigator')

img, d = canvas()
d.rectangle([2, 2, 21, 21], fill=WHITE, outline=DBLUE)
d.rectangle([4, 14, 7, 19], fill=BLUE); d.rectangle([9, 10, 12, 19], fill=GREEN)
d.rectangle([14, 6, 17, 19], fill=ORANGE)
d.line([4, 9, 10, 6], fill=RED); d.line([10, 6, 16, 3], fill=RED)
d.ellipse([15, 2, 17, 4], fill=RED)
save(img, 'TLWChart')

img, d = canvas()
d.arc([3, 5, 21, 21], start=180, end=270, fill=RED, width=3)
d.arc([3, 5, 21, 21], start=270, end=315, fill=ORANGE, width=3)
d.arc([3, 5, 21, 21], start=315, end=360, fill=GREEN, width=3)
d.line([12, 13, 18, 8], fill=DBLUE, width=2)
d.ellipse([10, 11, 14, 15], fill=BLUE, outline=DBLUE)
save(img, 'TLWGauge')

img, d = canvas()
d.rectangle([2, 4, 11, 13], fill=RED, outline=DBLUE)
d.rectangle([12, 4, 21, 13], fill=GREEN, outline=DBLUE)
d.rectangle([2, 14, 11, 21], fill=BLUE, outline=DBLUE)
d.rectangle([12, 14, 21, 21], fill=ORANGE, outline=DBLUE)
d.ellipse([9, 9, 15, 15], fill=WHITE, outline=DBLUE)
save(img, 'TLWColorPicker')

img, d = canvas()
d.polygon([(4,2),(15,2),(19,6),(19,21),(4,21)], fill=WHITE, outline=DBLUE)
d.line([15,2,15,6], fill=DBLUE); d.line([15,6,19,6], fill=DBLUE)
d.rectangle([4, 8, 19, 19], fill=(232, 240, 248, 255))
d.line([9, 10, 6, 14], fill=TEAL); d.line([6, 14, 9, 18], fill=TEAL)
d.line([13, 10, 16, 14], fill=TEAL); d.line([16, 14, 13, 18], fill=TEAL)
d.line([11, 9, 12, 19], fill=GRAY)
save(img, 'TLWHTMLFrame')

img, d = canvas()
d.polygon([(3,2),(14,2),(18,6),(18,21),(3,21)], fill=WHITE, outline=DBLUE)
d.line([14,2,14,6], fill=DBLUE); d.line([14,6,18,6], fill=DBLUE)
d.rectangle([1, 13, 15, 20], fill=RED)
px = [(3,14),(4,14),(5,14),(3,15),(5,15),(3,16),(4,16),(5,16),(5,17),(5,18),
      (7,14),(8,14),(8,15),(8,16),(8,17),(8,18),(7,15),(7,16),(7,17),(7,18),
      (10,14),(11,14),(12,14),(12,15),(12,16),(12,17),(11,17),(10,17),(10,18),(11,18)]
for x, y in px: d.point((x, y), fill=WHITE)
save(img, 'TLWPDFFrame')

# ---- TLWSideMenu：左侧深色折叠菜单（选中行带左侧高亮条 + 右侧内容块）----
# 侧栏用近黑深蓝、选中行亮蓝，靠强对比让小尺寸下也能一眼认出"左栏 + 右内容"
NAVY = (44, 57, 75, 255); HILITE = (74, 144, 217, 255)
img, d = canvas(); window(d)
d.rectangle([2, 8, 9, 20], fill=NAVY)           # 深色侧栏底色
d.rectangle([2, 12, 9, 15], fill=HILITE)        # 选中行
d.rectangle([2, 12, 2, 15], fill=WHITE)         # 选中行左侧高亮条
d.line([4, 13, 8, 13], fill=WHITE)              # 选中行文字
d.line([4, 9, 8, 9], fill=(150, 170, 195, 255))     # 顶部一级项
d.line([5, 10, 8, 10], fill=(120, 138, 160, 255))   # 二级项（缩进）
d.line([4, 18, 7, 18], fill=(150, 170, 195, 255))   # 折叠的分组
d.rectangle([11, 9, 20, 11], fill=LBLUE)        # 右侧内容区
d.rectangle([11, 13, 18, 15], fill=LGRAY)
d.rectangle([11, 17, 20, 19], fill=LGRAY)
save(img, 'TLWSideMenu')

# ---- TLWCaptcha：一张"歪斜字符 + 干扰线"的小图，右下角带刷新箭头 ----
img, d = canvas()
d.rectangle([1, 5, 22, 19], fill=(246, 249, 253, 255), outline=DBLUE)
def glyph(x, y, color):
    d.line([x, y, x+4, y], fill=color)
    d.line([x+4, y, x+2, y+3], fill=color)
    d.line([x+2, y+3, x+4, y+6], fill=color)
    d.line([x+4, y+6, x, y+6], fill=color)
glyph(3, 7, DBLUE); glyph(9, 8, TEAL); glyph(15, 7, ORANGE)
d.line([1, 15, 10, 9], fill=LBLUE)
d.line([12, 18, 22, 12], fill=LBLUE)
d.arc([14, 12, 23, 21], start=300, end=180, fill=GREEN, width=2)
d.polygon([(22, 12), (19, 14), (23, 15)], fill=GREEN)
save(img, 'TLWCaptcha')

# ---- TLWCamera：相机机身 + 镜头 + 取景凸起，右下绿色点表示"已交回服务端" ----
img, d = canvas()
d.rectangle([7, 4, 15, 8], fill=BLUE, outline=DBLUE)      # 取景凸起
d.rectangle([2, 7, 21, 20], fill=WHITE, outline=DBLUE)    # 机身
d.ellipse([7, 10, 16, 19], fill=LBLUE, outline=DBLUE)     # 镜头外圈
d.ellipse([9, 12, 14, 17], fill=DBLUE)                    # 镜片
d.rectangle([17, 9, 20, 11], fill=GREEN)                  # 拍摄指示
save(img, 'TLWCamera')

# ---- 数据感知树：树形结构 + 右下角数据库圆桶 ----
def db_cylinder(d, x0, y0, x1, y1, color, dark):
    """竖放的数据库柱体。24px 下椭圆轮廓容易碎成马赛克，
    这里用纯色填充 + 顶盖 + 两条横线分层，轮廓只留给顶盖。"""
    ry = max(2, (x1 - x0) // 4)
    d.rectangle([x0, y0 + ry, x1, y1 - ry], fill=color)
    d.ellipse([x0, y0, x1, y0 + 2 * ry], fill=color)
    d.ellipse([x0, y1 - 2 * ry, x1, y1], fill=color)
    d.ellipse([x0, y0 + 1, x1, y0 + 2 * ry - 1], outline=dark)
    d.line([x0, y0 + ry + 2, x1, y0 + ry + 2], fill=dark)
    d.line([x0, y0 + ry + 5, x1, y0 + ry + 5], fill=dark)

def tree_bit(d, x, y, color, dark):
    """一个树节点：小方块"""
    d.rectangle([x, y, x + 3, y + 3], fill=color, outline=dark)

# TLWDBTreeView：左边一棵三层小树，右下数据库
img, d = canvas()
d.rectangle([1, 3, 13, 21], fill=WHITE, outline=DBLUE)     # 树面板
d.rectangle([1, 3, 13, 6], fill=BLUE)                      # 标题条
tree_bit(d, 2, 9, BLUE, DBLUE)                             # 根
tree_bit(d, 7, 8, LBLUE, DBLUE)                            # 子 1
tree_bit(d, 7, 14, LBLUE, DBLUE)                           # 子 2
d.line([5, 10, 5, 16], fill=DBLUE)                         # 竖干
d.line([5, 10, 6, 10], fill=DBLUE)
d.line([5, 16, 6, 16], fill=DBLUE)
d.line([10, 9, 12, 9], fill=GRAY)                          # 文字
d.line([10, 15, 12, 15], fill=GRAY)
db_cylinder(d, 15, 13, 21, 22, GREEN, (58, 116, 50, 255))  # 数据库
save(img, 'TLWDBTreeView')

# TLWDBVirtualTreeView：树形缩进 + 多列表格 + 数据库
img, d = canvas()
d.rectangle([1, 3, 15, 20], fill=WHITE, outline=DBLUE)     # 表格
d.rectangle([1, 3, 15, 6], fill=BLUE)                      # 列头
d.line([7, 3, 7, 20], fill=LBLUE)                          # 列分隔
d.line([11, 3, 11, 20], fill=LBLUE)
for y in (10, 14, 17):                                     # 行线
    d.line([1, y, 15, y], fill=LGRAY)
# 第 1 行：展开箭头 + 缩进，第 2/3 行缩进更深
d.polygon([(2, 7), (2, 10), (5, 8)], fill=DBLUE)           # 展开三角
d.line([6, 8, 7, 8], fill=GRAY)
d.line([8, 8, 10, 8], fill=GRAY)                           # 第 2 列
d.line([13, 8, 14, 8], fill=GRAY)                          # 第 3 列
d.line([5, 12, 10, 12], fill=GRAY)                         # 子行
d.line([5, 15, 10, 15], fill=LGRAY)
d.line([13, 12, 14, 12], fill=LGRAY)
db_cylinder(d, 16, 12, 22, 22, ORANGE, (176, 108, 20, 255))
save(img, 'TLWDBVirtualTreeView')


# ---- TLWHardware：磁条卡 + 右侧三条感应波 + 绿色指示灯 ----
# 图标要表达"外部设备把数据送进页面"，不是某一种读卡器，
# 所以画成"卡片 + 无线信号"，串口/高拍仪也说得通。
img, d = canvas()
d.rectangle([1, 8, 14, 17], fill=WHITE, outline=DBLUE)     # 卡片
d.rectangle([1, 10, 14, 12], fill=BLUE)                    # 磁条
d.rectangle([3, 14, 5, 15], fill=DBLUE)                    # 芯片
d.line([7, 14, 12, 14], fill=GRAY)                         # 卡号占位
for r in (2, 4, 6):                                        # 感应波
    d.arc([17 - r, 12 - r, 17 + r, 12 + r], -55, 55, fill=DBLUE)
d.ellipse([15, 18, 18, 21], fill=GREEN)                    # 指示灯
save(img, 'TLWHardware')
