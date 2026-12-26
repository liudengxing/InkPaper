import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// 设置页专用图标集。
///
/// 这一套图标是给「纸本目录」这套设置页骨架重新画的，不是 Material Icons。
/// 统一规则（和 `settings_kit.dart` 的排版规格对齐）：
///
/// * 24 × 24 的设计网格，实际按 20 逻辑像素取用；
/// * 线宽 1.5，圆头圆角，闭合图形一律不填充；
/// * 只画轮廓，不用面性图标 —— 面性图标在白底上会和文字抢注意力。
///
/// 之所以自己画而不是继续用 `Icons.*`，是因为 Material 图标是 24px 网格配
/// 2.0 线宽画的，缩到 20 逻辑像素后线偏粗、圆角偏小，和这套「发丝线 + 大留白」
/// 的版式放在一起会显得很重。旧图标仍然可用（`SettingsIconData` 兼容层），
/// 但新页面请只用这里的 [SettingsGlyph]。
enum SettingsGlyph {
  // 设置首页
  tune,
  sparkle,
  backup,
  draft,
  eraser,
  flask,
  shield,
  help,
  info,
  settings,

  // 偏好设置
  theme,
  textSize,
  typeface,
  paragraph,
  language,
  sidebar,
  filter,
  clock,
  history,
  editNote,
  download,
  heart,

  // WebDAV / 表单
  cloud,
  server,
  user,
  lock,
  folder,
  link,
  check,
  warning,
  refresh,
  trash,
  arrowDown,
  arrowUp,
  eye,
  eyeOff,

  // 结构件
  chevronRight,
  chevronLeft,
  close,
  plus,

  // 侧边栏
  grid,
  image,
  video,
  shuffle,
  nodes,
  tag,
  book,
  chevronDown,
  pin,
  copy,
  activity,

  // 其它设置子页
  star,
  code,
  email,
  devices,
  key,
  mic,
  bolt,
  gauge,
  split,
  drag,
  checkCircle,
  bell,
  serverPreferences,
  menu,
  search,

  // 桌面端（Windows 三栏壳与编辑工具栏）
  more,
  grip,
  chat,
  checklist,
  quote,
  list,
  codeBlock,
  rule,
  attachment,
  sort,
  openExternal,

  // Wave 4 收官：窗口标题栏 / 编辑工具栏 / 灯箱 / 提示反馈补齐
  captionMinimize,
  captionMaximize,
  captionRestore,
  zen,
  zoomIn,
  zoomOut,
  rotateCw,
  fitWindow,
  error,
  share,
}

/// 24 × 24 网格上的路径数据。全部按「一笔画完」的方式拼接，`Path.parse` 直接吃。
const Map<SettingsGlyph, String> _glyphPaths = <SettingsGlyph, String>{
  // 三条滑轨 + 三个旋钮：比 Material 的 tune 更细，旋钮是空心圈。
  // 旋钮圆走 `_glyphCircles`，不用路径拼圆（两条半圆弧在小尺寸下容易画歪）。
  SettingsGlyph.tune:
      'M3 7h2.4M10.2 7H21M3 12h9.2M17 12H21M3 17h2.4M10.2 17H21',

  // 主星 + 副星，副星缩小到 0.55 倍，避免抢主星。
  SettingsGlyph.sparkle:
      'M11.2 3.2l1.6 4.5 4.5 1.6-4.5 1.6-1.6 4.5-1.6-4.5L5.1 9.3l4.5-1.6z'
          'M17.6 14.2l.9 2.5 2.5.9-2.5.9-.9 2.5-.9-2.5-2.5-.9 2.5-.9z',

  // 下箭头落进托盘：备份与导入。托盘用直角，20px 下比圆角更清楚。
  SettingsGlyph.backup: 'M4.6 14.4v5.4h14.8v-5.4'
      'M12 3.4v8.6M8.6 9.2L12 12.6l3.4-3.4',

  // 折角文档 + 两条正文线：草稿箱。
  SettingsGlyph.draft:
      'M6.6 3.4h6.3l4.5 4.5v11.7a1 1 0 01-1 1H6.6a1 1 0 01-1-1V4.4a1 1 0 011-1z'
          'M12.9 3.4V7.9h4.5M9 12.2h6M9 15.6h4.2',

  // 橡皮 + 基线：数据清理。
  SettingsGlyph.eraser:
      'M5.8 16.7l7.7-7.7a1.9 1.9 0 012.7 0l2.4 2.4a1.9 1.9 0 010 2.7'
          'l-4.6 4.6H8.4z'
          'M9.9 20.2h10.3',

  // 锥形瓶 + 液面：实验室。
  SettingsGlyph.flask: 'M9.4 3.6h5.2'
      'M10.6 3.6v5.3l-4.7 8.7a2 2 0 001.8 3h8.6a2 2 0 001.8-3l-4.7-8.7V3.6'
      'M7.9 14.2h8.2',

  // 盾牌 + 勾：隐私政策。
  SettingsGlyph.shield:
      'M12 3.3l7 2.7v6.2c0 4.5-3 7.7-7 8.9-4-1.2-7-4.4-7-8.9V6z'
          'M9.1 11.8l2.2 2.2 3.9-3.9',

  // 问号：帮助。圆与圆点由 `_glyphCircles` 提供。
  SettingsGlyph.help: 'M9.7 9.6a2.4 2.4 0 114.3 2.1c-.9.8-1.9 1.1-1.9 2.3',

  // 信息：关于。
  SettingsGlyph.info: 'M12 10.9v5.4',

  // 齿轮：设置（六齿对称外廓，中心轴孔由 `_glyphCircles` 提供）。
  SettingsGlyph.settings:
      'M10.1 5.8L10.4 3.1L13.6 3.1L13.9 5.8L16.4 7.2L18.9 6.2L20.5 8.9'
          'L18.3 10.5L18.3 13.5L20.5 15.1L18.9 17.8L16.4 16.8L13.9 18.2'
          'L13.6 20.9L10.4 20.9L10.1 18.2L7.6 16.8L5.1 17.8L3.5 15.1'
          'L5.7 13.5L5.7 10.5L3.5 8.9L5.1 6.2L7.6 7.2Z',

  // 半缺圆：主题（明暗切换）。圆圈本身由 `_glyphCircles` 画。
  SettingsGlyph.theme: 'M12 3.4v17.2',

  // T 字标：字号。
  SettingsGlyph.textSize: 'M5.2 7.1V5.2h13.6v1.9'
      'M12 5.2v13.6'
      'M9.4 18.8h5.2',

  // 折叠文档：界面字体。
  SettingsGlyph.typeface:
      'M6.6 3.4h6.3l4.5 4.5v11.7a1 1 0 01-1 1H6.6a1 1 0 01-1-1V4.4a1 1 0 011-1z'
          'M12.9 3.4V7.9h4.5M9 12.4h1.6M12.4 12.4H15M9 15.8h6',

  // 四行不等长横线：笔记正文字体 / 行高。
  SettingsGlyph.paragraph: 'M4 6.4h16M4 11h16M4 15.6h10.5M4 20.2h6.5',

  // 经纬球：语言。
  SettingsGlyph.language: 'M3.4 12h17.2'
      'M12 3.4c2.3 2.4 3.5 5.4 3.5 8.6c0 3.2-1.2 6.2-3.5 8.6'
      'c-2.3-2.4-3.5-5.4-3.5-8.6C8.5 8.8 9.7 5.8 12 3.4z',

  // 框 + 左侧分栏：侧边栏。直角矩形，和备份托盘同一套语言。
  SettingsGlyph.sidebar: 'M3.6 4.8h16.8v14.4H3.6zM9.8 4.8v14.4',

  // 漏斗：标签屏蔽。
  SettingsGlyph.filter: 'M4 5.4h16l-6.3 7.4v5.3l-3.4 1.9v-7.2z',

  // 钟：刷新间隔。
  SettingsGlyph.clock: 'M12 7.4V12l3.2 1.9',

  // 逆向箭头 + 圆：回顾范围 / 历史。
  SettingsGlyph.history: 'M3.6 12a8.4 8.4 0 108.4-8.4c-2.9 0-5.5 1.5-7 3.8'
      'M3.4 4.6v4.4h4.4'
      'M12 8.2V12l3 1.8',

  // 便签 + 铅笔：编辑。
  SettingsGlyph.editNote:
      'M11.6 5.4H7.2a2 2 0 00-2 2v9.4a2 2 0 002 2h9.4a2 2 0 002-2v-4.4'
          'M16.4 4.2l3.4 3.4-7 7H9.4v-3.4z',

  // 下箭头 + 横线：下载。
  SettingsGlyph.download: 'M12 4.2v10.4M7.8 10.4L12 14.6l4.2-4.2M4.6 19.2h14.8',

  // 下载来源：矩形源站，底部一道托盘线，不与具体服务商绑定。
  SettingsGlyph.serverPreferences: 'M5.2 5h13.6M5.2 12h13.6M5.2 19h13.6',

  // 心形：赞助捐赠。
  SettingsGlyph.heart: 'M12 20.4l-7.1-7.1a4.4 4.4 0 016.2-6.2l.9.9.9-.9'
      'a4.4 4.4 0 016.2 6.2z',

  // 云 + 下箭头：WebDAV 同步。
  SettingsGlyph.cloud:
      'M7.4 18.2a4.3 4.3 0 01-.6-8.5 5.7 5.7 0 0110.8-1.3 3.7 3.7 0 01.6 7.3'
          'M12 12.4v6.2M9.6 16.2L12 18.6l2.4-2.4',

  // 双层机架：服务器。
  SettingsGlyph.server:
      'M6.4 4.6h11.2a1.8 1.8 0 011.8 1.8v2.4a1.8 1.8 0 01-1.8 1.8H6.4'
          'a1.8 1.8 0 01-1.8-1.8V6.4a1.8 1.8 0 011.8-1.8z'
          'M6.4 13.4h11.2a1.8 1.8 0 011.8 1.8V18a1.8 1.8 0 01-1.8 1.8H6.4'
          'A1.8 1.8 0 014.6 18v-2.8a1.8 1.8 0 011.8-1.8z'
          'M7.6 7.6h.01M7.6 16.4h.01',

  // 人：用户名。
  SettingsGlyph.user: 'M12 12.2a3.9 3.9 0 100-7.8 3.9 3.9 0 000 7.8z'
      'M4.9 20.2c0-3.6 3.2-6.1 7.1-6.1c3.9 0 7.1 2.5 7.1 6.1',

  // 挂锁：密码。
  SettingsGlyph.lock:
      'M7.6 10.6h8.8a1.6 1.6 0 011.6 1.6v5.6a1.6 1.6 0 01-1.6 1.6H7.6'
          'A1.6 1.6 0 016 17.8v-5.6a1.6 1.6 0 011.6-1.6z'
          'M9.2 10.6V8.2a2.8 2.8 0 015.6 0v2.4',

  // 文件夹：远程路径。
  SettingsGlyph.folder:
      'M3.6 8.2a1.8 1.8 0 011.8-1.8h3.4l2 2.2h6.8a1.8 1.8 0 011.8 1.8v7.4'
          'a1.8 1.8 0 01-1.8 1.8H5.4a1.8 1.8 0 01-1.8-1.8z',

  // 链环：测试连接。
  SettingsGlyph.link: 'M10.6 13.4l2.8-2.8'
      'M13.9 8.1l1.7-1.7a2.9 2.9 0 014.1 4.1l-1.7 1.7'
      'M10.1 15.9l-1.7 1.7a2.9 2.9 0 01-4.1-4.1l1.7-1.7',

  SettingsGlyph.check: 'M5.2 12.6l4.3 4.3L18.8 7.6',

  SettingsGlyph.warning: 'M12 4.4l8.3 14.4H3.7zM12 9.6v4.2',

  SettingsGlyph.refresh: 'M19.3 12a7.3 7.3 0 11-2.4-5.4'
      'M19.3 4.7v4.6h-4.6',

  SettingsGlyph.trash: 'M4.6 6.6h14.8'
      'M9.4 6.6V4.9h5.2v1.7'
      'M6.7 6.6l.9 12.1a1.6 1.6 0 001.6 1.5h5.6a1.6 1.6 0 001.6-1.5'
      'l.9-12.1',

  SettingsGlyph.arrowDown: 'M12 4.6v13M6.6 12.2L12 17.6l5.4-5.4',

  SettingsGlyph.arrowUp: 'M12 18.4V5.4M6.6 10.8L12 5.4l5.4 5.4',

  // 眼睛：全部用三次贝塞尔，不用 S（解析器不支持，且 S 会让形状悄悄消失）。
  SettingsGlyph.eye: 'M12 5.6c-3.7 0-6.8 2.1-9.2 6.4 2.4 4.3 5.5 6.4 9.2 6.4'
      '3.7 0 6.8-2.1 9.2-6.4-2.4-4.3-5.5-6.4-9.2-6.4z',

  SettingsGlyph.eyeOff: 'M12 5.6c-3.7 0-6.8 2.1-9.2 6.4 2.4 4.3 5.5 6.4 9.2 6.4'
      '3.7 0 6.8-2.1 9.2-6.4-2.4-4.3-5.5-6.4-9.2-6.4z'
      'M4.6 4.6L19.4 19.4',

  SettingsGlyph.chevronRight: 'M9.6 5.4L16 12l-6.4 6.6',

  SettingsGlyph.chevronLeft: 'M14.4 5.4L8 12l6.4 6.6',

  SettingsGlyph.close: 'M6 6l12 12M18 6L6 18',

  SettingsGlyph.plus: 'M12 5.4v13.2M5.4 12h13.2',

  // 四宫格：全部笔记。
  SettingsGlyph.grid: 'M4.6 4.6h5.2v5.2H4.6zM14.2 4.6h5.2v5.2h-5.2z'
      'M4.6 14.2h5.2v5.2H4.6zM14.2 14.2h5.2v5.2h-5.2z',

  // 相框 + 山线：有图片。太阳是 _glyphCircles 里的小圈。
  SettingsGlyph.image:
      'M4.4 5.2h15.2a1.6 1.6 0 011.6 1.6v10.4a1.6 1.6 0 01-1.6 1.6H4.4'
          'a1.6 1.6 0 01-1.6-1.6V6.8a1.6 1.6 0 011.6-1.6z'
          'M3 16.2l5.2-5.2 3.2 3.2 2.6-2.6 6 6',

  // 取景框 + 播放三角：有视频。
  SettingsGlyph.video:
      'M3.4 6.4h12.6a1.6 1.6 0 011.6 1.6v8a1.6 1.6 0 01-1.6 1.6H3.4'
          'a1.6 1.6 0 01-1.6-1.6V8a1.6 1.6 0 011.6-1.6z'
          'M20.8 8.6l-3.2 3.4 3.2 3.4z',

  // 交叉的两支箭：随机回顾。
  SettingsGlyph.shuffle:
      'M3.4 7h3.3c2.3 0 3.8 1 5 2.9l1.7 2.9c1.2 1.9 2.7 2.9 5 2.9h2.1'
          'M3.4 17h3.3c1.6 0 2.8-.6 3.8-1.8M14.4 8.8c1-1.2 2.2-1.8 3.8-1.8h2.3'
          'M18.3 4.8L20.5 7l-2.2 2.2M18.3 14.8L20.5 17l-2.2 2.2',

  // 三个节点相连：随机漫步 / 认知地图。圆由 _glyphCircles 提供。
  SettingsGlyph.nodes: 'M7.6 15.6l3-8.4M13 7.3l3.4 6.3M8.2 16.8l7.5-1.2',

  // 标签：五边形牌面 + 孔。孔是 _glyphCircles 里的小圈。
  SettingsGlyph.tag: 'M4 4h6l10.4 10.4-6 6L4 10z',

  // 摊开的书：周期回顾 / 阅读同步。
  SettingsGlyph.book:
      'M3.6 4.6h2c2.8 0 4.9.7 6.4 2 1.5-1.3 3.6-2 6.4-2h2v13.2h-2'
          'c-2.8 0-4.9.7-6.4 1.8-1.5-1.1-3.6-1.8-6.4-1.8h-2z'
          'M12 6.6v13',

  // 向下的小折线：可展开分组。
  SettingsGlyph.chevronDown: 'M5.4 9.4L12 16l6.6-6.6',

  // 图钉：置顶标签。
  SettingsGlyph.pin: 'M9 4.2h6l-.8 4.6 2.8 2.6v1.4H7v-1.4l2.8-2.6zM12 12.8v6.8',

  // 两张叠起来的纸：复制。
  SettingsGlyph.copy:
      'M9.2 8.4h8.8a1.4 1.4 0 011.4 1.4v8.8a1.4 1.4 0 01-1.4 1.4H9.2'
          'a1.4 1.4 0 01-1.4-1.4v-8.8a1.4 1.4 0 011.4-1.4z'
          'M15.8 8.4V5.4A1.4 1.4 0 0014.4 4H5.6A1.4 1.4 0 004.2 5.4V14.2'
          'A1.4 1.4 0 005.6 15.6H7.8',

  // 一段脉搏线：活动记录。
  SettingsGlyph.activity: 'M3.4 12.4h3.9l2.3-7 3.8 14 2.4-7h4.8',

  // 五角星：核心能力 / 会员。
  SettingsGlyph.star:
      'M12 3.8l2.5 5.3 5.7.8-4.1 4.1 1 5.7-5.1-2.7-5.1 2.7 1-5.7-4.1-4.1 5.7-.8z',

  // 尖括号：开源代码。
  SettingsGlyph.code: 'M9.2 7.2L4.4 12l4.8 4.8M14.8 7.2L19.6 12l-4.8 4.8',

  // 信封：邮件。
  SettingsGlyph.email:
      'M3.6 6.2h16.8a1.4 1.4 0 011.4 1.4v8.8a1.4 1.4 0 01-1.4 1.4H3.6'
          'a1.4 1.4 0 01-1.4-1.4V7.6a1.4 1.4 0 011.4-1.4z'
          'M3 7.4l9 6.2 9-6.2',

  // 显示器 + 手机：多端支持。
  SettingsGlyph.devices:
      'M3.2 5h11.8a1.4 1.4 0 011.4 1.4v7.2a1.4 1.4 0 01-1.4 1.4H3.2'
          'a1.4 1.4 0 01-1.4-1.4V6.4A1.4 1.4 0 013.2 5z'
          'M7 18.6h4.6M9.3 15v3.6'
          'M17.6 7.8h3a1.2 1.2 0 011.2 1.2v9.4a1.2 1.2 0 01-1.2 1.2h-3'
          'a1.2 1.2 0 01-1.2-1.2V9a1.2 1.2 0 011.2-1.2z',

  // 钥匙：API Key。圆由 _glyphCircles 提供。
  SettingsGlyph.key: 'M12.8 11.2L4.2 19.8M7.4 16.8l2 2M9.4 14.8l2 2',

  // 麦克风：语音输入。
  SettingsGlyph.mic:
      'M12 3.8a2.7 2.7 0 012.7 2.7v4.8a2.7 2.7 0 01-5.4 0V6.5A2.7 2.7 0 0112 3.8z'
          'M6.6 11.6a5.4 5.4 0 0010.8 0M12 17v3.2M8.8 20.2h6.4',

  // 闪电：快速模式。
  SettingsGlyph.bolt: 'M13.6 3.4L5.8 13.6h5.2l-.6 7 7.8-10.2h-5.2z',

  // 半圆表盘 + 指针：速度 / 采样参数。轴心圆由 _glyphCircles 提供。
  SettingsGlyph.gauge: 'M4 16.8a8.2 8.2 0 0116 0M12 16.8l3.4-5.2',

  // 并排两张卡：把笔记拆成卡片。
  SettingsGlyph.split: 'M4 4.8h6.6v14.4H4zM13.4 4.8H20v14.4h-6.6z',

  // 三条横线：拖动排序把手。
  SettingsGlyph.drag: 'M7 8.6h10M7 12h10M7 15.4h10',

  // 圈里打勾：完成 / 验证通过。圆由 _glyphCircles 提供。
  SettingsGlyph.checkCircle: 'M8.2 12.2l2.6 2.6 5-5.2',

  // 铃铛：通知。
  SettingsGlyph.bell:
      'M6.6 16.4V11a5.4 5.4 0 0110.8 0v5.4l1.6 2H5zM10 19.4a2.2 2.2 0 004 0',

  // 三条等长横线：页面导航菜单。比 drag 顺手的排序把手更对称。
  SettingsGlyph.menu: 'M4 7h16M4 12h16M4 17h16',

  // 放大镜：搜索。镜框圆由 _glyphCircles 提供，只留斜柄。
  SettingsGlyph.search: 'M15.4 15.4L20.2 20.2',

  // 三个圆点：更多操作。圆由 _glyphCircles 提供。
  SettingsGlyph.more: '',

  // 气泡 + 两行字：问笔记 / 对话。
  SettingsGlyph.chat:
      'M4.8 5.4h14.4v9.6H11.2L7 18.6V15H4.8zM8.2 9h7.6M8.2 11.8h4.8',

  // 两行勾选：待办事项。
  SettingsGlyph.checklist:
      'M4.6 8.4l1.8 1.8 3.4-3.8M11.4 8.4h8.2M4.6 15.4l1.8 1.8 3.4-3.8M11.4 15.4h8.2',

  // 一对引号：引用块。
  SettingsGlyph.quote:
      'M6.4 16.4c2.2-.4 3.8-2 4.2-4.4H6.6V7.4h4.4v4.4c0 3.4-1.8 5.4-4.6 6.4'
          'M14 16.4c2.2-.4 3.8-2 4.2-4.4h-4V7.4h4.4v4.4c0 3.4-1.8 5.4-4.6 6.4',

  // 无序列表：三条横线，圆点由 _glyphCircles 提供。
  SettingsGlyph.list: 'M9.4 7h10.4M9.4 12h10.4M9.4 17h10.4',

  // 代码块：方框 + 尖括号。
  SettingsGlyph.codeBlock:
      'M4.2 5.6h15.6v12.8H4.2zM9.2 10.2L7.2 12l2 1.8M14.8 10.2l2 1.8-2 1.8',

  // 分割线：一条横线。
  SettingsGlyph.rule: 'M4 12h16',

  // 回形针：附件。
  SettingsGlyph.attachment:
      'M16.4 8.4l-7 7a2.1 2.1 0 002.97 2.97l7.2-7.2a4 4 0 00-5.66-5.66'
          'l-7.8 7.8a5.7 5.7 0 007.2 7.2l5.2-5.2',

  // 上下箭头：排序。
  SettingsGlyph.sort: 'M8 5.2v13.6M5 8.2l3-3 3 3M16 18.8V5.2M13 15.8l3 3 3-3',

  // 方框 + 右上箭头：在独立页面打开。
  SettingsGlyph.openExternal:
      'M13.6 4.8h5.6v5.6M19.2 4.8L11 13M9.4 6.8H5.4v11.8h11.8v-4',

  // 窗口最小化：一条短横线。
  SettingsGlyph.captionMinimize: 'M5.6 12h12.8',

  // 窗口最大化：细线方框。
  SettingsGlyph.captionMaximize: 'M5.4 5.4h13.2v13.2H5.4z',

  // 窗口还原：两个错位叠放的方框。
  SettingsGlyph.captionRestore: 'M8.4 8.4h10.4v10.4H8.4zM5.2 15.4V5.2h10.2',

  // 禅模式：四角取景框 + 三行渐短正文线。
  SettingsGlyph.zen: 'M4.4 8V4.4H8M16 4.4h3.6V8M19.6 16v3.6H16M8 19.6H4.4V16'
      'M9 9.6h6M9 12.6h6M9 15.6h3.6',

  // 放大 / 缩小：镜柄与加减号，镜框圆走 _glyphCircles。
  SettingsGlyph.zoomIn: 'M15.4 15.4L20.2 20.2M10.8 8.2v5.2M8.2 10.8h5.2',
  SettingsGlyph.zoomOut: 'M15.4 15.4L20.2 20.2M8.2 10.8h5.2',

  // 顺时针旋转：环形箭头。
  SettingsGlyph.rotateCw: 'M19.3 12a7.3 7.3 0 11-2.4-5.4M19.3 4.7v4.6h-4.6',

  // 适应窗口：四角取景框 + 中心小方框。
  SettingsGlyph.fitWindow:
      'M4.4 9V4.4H9M15 4.4h4.6V9M19.6 15v4.6H15M9 19.6H4.4V15'
          'M9 9h6v6H9z',

  // 圆圈感叹号：错误反馈。圆由 _glyphCircles 提供。
  SettingsGlyph.error: 'M12 7.6v5M12 16.2h.01',

  // 分享 / 导出：向上箭头离开托盘。
  SettingsGlyph.share:
      'M4.6 13.8v5.2a1.2 1.2 0 001.2 1.2h12.4a1.2 1.2 0 001.2-1.2'
          'v-5.2M12 14.2V4.2M8.4 7.8L12 4.2l3.6 3.6',
};

/// 圆形 / 圆点单独用 [Path.addOval] 画。
///
/// 为什么不用路径拼圆：SVG 里两条半圆弧拼整圆要同时给对 large-arc 与 sweep，
/// 少一个 flag 就会画成「C」或「b」那种歪形，20px 下特别明显。椭圆走几何
/// 坐标最省心。每项是 `[cx, cy, r]`，描边不填充，线宽与其它笔画一致。
const Map<SettingsGlyph, List<List<double>>> _glyphCircles =
    <SettingsGlyph, List<List<double>>>{
  // 三个旋钮
  SettingsGlyph.tune: <List<double>>[
    <double>[7.7, 7, 1.85],
    <double>[14.6, 12, 1.85],
    <double>[7.7, 17, 1.85],
  ],
  SettingsGlyph.theme: <List<double>>[
    <double>[12, 12, 8.6],
  ],
  SettingsGlyph.language: <List<double>>[
    <double>[12, 12, 8.6],
  ],
  SettingsGlyph.clock: <List<double>>[
    <double>[12, 12, 8.6],
  ],
  // 问号 / 感叹号里的点
  SettingsGlyph.help: <List<double>>[
    <double>[12, 12, 8.6],
    <double>[12, 17.2, 0.85],
  ],
  SettingsGlyph.info: <List<double>>[
    <double>[12, 12, 8.6],
    <double>[12, 8, 0.85],
  ],
  SettingsGlyph.warning: <List<double>>[
    <double>[12, 16.9, 0.85],
  ],
  SettingsGlyph.eye: <List<double>>[
    <double>[12, 12, 2.9],
  ],
  SettingsGlyph.eyeOff: <List<double>>[
    <double>[12, 12, 2.9],
  ],
  // 图片里的太阳
  SettingsGlyph.image: <List<double>>[
    <double>[8.2, 9.4, 1.3],
  ],
  // 标签的孔
  SettingsGlyph.tag: <List<double>>[
    <double>[7.2, 7.4, 1.15],
  ],
  // 三个节点（随机漫步 / 认知地图）
  SettingsGlyph.nodes: <List<double>>[
    <double>[6.2, 17.2, 2],
    <double>[17.6, 15.4, 2],
    <double>[11.8, 5.4, 2],
  ],
  // 手机底部的小点
  SettingsGlyph.devices: <List<double>>[
    <double>[18.9, 17.6, 0.85],
  ],
  // 钥匙头
  SettingsGlyph.key: <List<double>>[
    <double>[15.2, 8.8, 3.4],
  ],
  // 表盘轴心
  SettingsGlyph.gauge: <List<double>>[
    <double>[12, 16.8, 1.2],
  ],
  // 圈里打勾的圆
  SettingsGlyph.checkCircle: <List<double>>[
    <double>[12, 12, 8.4],
  ],
  // 齿轮中心轴孔
  SettingsGlyph.settings: <List<double>>[
    <double>[12, 12, 2.8],
  ],
  SettingsGlyph.search: <List<double>>[
    <double>[10.8, 10.8, 6.3],
  ],
  // 更多操作的三个圆点
  SettingsGlyph.more: <List<double>>[
    <double>[5, 12, 1.4],
    <double>[12, 12, 1.4],
    <double>[19, 12, 1.4],
  ],
  // 块级拖拽把手：2 列 × 3 行 6 个圆点
  SettingsGlyph.grip: <List<double>>[
    <double>[9, 6.5, 1.2],
    <double>[15, 6.5, 1.2],
    <double>[9, 12, 1.2],
    <double>[15, 12, 1.2],
    <double>[9, 17.5, 1.2],
    <double>[15, 17.5, 1.2],
  ],
  // 无序列表的圆点
  SettingsGlyph.list: <List<double>>[
    <double>[5.2, 7, 1.2],
    <double>[5.2, 12, 1.2],
    <double>[5.2, 17, 1.2],
  ],
  // 放大镜镜框
  SettingsGlyph.zoomIn: <List<double>>[
    <double>[10.8, 10.8, 6.3],
  ],
  SettingsGlyph.zoomOut: <List<double>>[
    <double>[10.8, 10.8, 6.3],
  ],
  // 错误提示圆圈
  SettingsGlyph.error: <List<double>>[
    <double>[12, 12, 8.4],
  ],
};

/// 用 [CustomPaint] 画 [SettingsGlyph]，颜色默认跟随 `IconTheme`。
class SettingsIcon extends StatelessWidget {
  const SettingsIcon(this.glyph, {super.key, this.size = 20, this.color});

  final SettingsGlyph glyph;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final resolved = color ?? iconTheme.color ?? const Color(0xFF1A1A1A);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _GlyphPainter(glyph: glyph, color: resolved, size: size),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter({
    required this.glyph,
    required this.color,
    required this.size,
  });

  final SettingsGlyph glyph;
  final Color color;
  final double size;

  /// 路径解析 + 缩放的结果缓存。key 带上尺寸，因为同一图标可能在
  /// 20（列表行）和 16（chevron）两种尺寸下各画一次。
  static final Map<String, ui.Path> _cache = <String, ui.Path>{};

  @override
  void paint(Canvas canvas, Size canvasSize) {
    final scale = size / 24;
    final path = _cache.putIfAbsent('${glyph.index}@$size', () {
      final parsed = _SvgPathParser(_glyphPaths[glyph] ?? '').parse();
      // 圆形 / 圆点用几何方式补上，见 `_glyphCircles` 的说明。
      for (final circle in _glyphCircles[glyph] ?? const <List<double>>[]) {
        parsed.addOval(
          Rect.fromCircle(
            center: Offset(circle[0], circle[1]),
            radius: circle[2],
          ),
        );
      }
      // 24 网格 → 目标尺寸。直接给列主序 4×4 矩阵缩放，
      // 不走 Matrix4，避免依赖 vector_math 的具体方法名。
      return parsed.transform(
        Float64List.fromList(<double>[
          scale, 0, 0, 0, //
          0, scale, 0, 0, //
          0, 0, 1, 0, //
          0, 0, 0, 1, //
        ]),
      );
    });
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      // 20 逻辑像素下 1.5 的线；其它尺寸等比缩放，避免大图标显得细。
      ..strokeWidth = 1.5 * (size / 20)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.color != color ||
      oldDelegate.size != size;
}

/// 极简 SVG path-data 解析器。
///
/// dart:ui 的 `Path` 没有 `parse`，而这套图标用路径字符串维护（改起来比一长串
/// `lineTo/arcToPoint` 直观得多），所以自己解析。只支持我们数据里用到的命令：
/// `M m L l H h V v C c A a Z z`，够用且不含意外行为。
///
/// 弧线一律按圆弧处理（数据里 rx == ry 且 rotation == 0），用
/// [ui.Path.arcToPoint] 落地，和 SVG 的 sweep-flag 语义一致（y 轴向下，
/// sweep-flag 1 == clockwise true）。
class _SvgPathParser {
  _SvgPathParser(this.src);

  final String src;
  final ui.Path _path = ui.Path();

  int _i = 0;
  double _x = 0;
  double _y = 0;
  double _startX = 0;
  double _startY = 0;

  bool get _end => _i >= src.length;

  static bool _isLetter(int c) =>
      (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  void _skipSeparators() {
    while (!_end) {
      final c = src.codeUnitAt(_i);
      if (c == 0x20 || c == 0x2C || c == 0x0A || c == 0x0D || c == 0x09) {
        _i++;
      } else {
        break;
      }
    }
  }

  String? _readCommand() {
    _skipSeparators();
    if (_end) {
      return null;
    }
    if (!_isLetter(src.codeUnitAt(_i))) {
      return null;
    }
    final command = src[_i];
    _i++;
    return command;
  }

  bool get _numberAhead {
    _skipSeparators();
    if (_end) {
      return false;
    }
    final c = src.codeUnitAt(_i);
    return _isDigit(c) || c == 0x2E || c == 0x2B || c == 0x2D;
  }

  /// 读一个数字。SVG 允许 `.5`、`12.2-5.4` 这类写法，所以不能用 split。
  /// 读一个 arc 的 flag。SVG 允许两个 flag 紧挨着写（`0 01` 甚至 `001`），
  /// 所以只能按单个字符读，不能走 [_number]。
  bool _flag() {
    _skipSeparators();
    if (_end) {
      return false;
    }
    final c = src.codeUnitAt(_i);
    if (c == 0x31) {
      _i++;
      return true;
    }
    if (c == 0x30) {
      _i++;
    }
    return false;
  }

  double _number() {
    _skipSeparators();
    final start = _i;
    if (!_end) {
      final c = src.codeUnitAt(_i);
      if (c == 0x2B || c == 0x2D) {
        _i++;
      }
    }
    var digits = 0;
    while (!_end && _isDigit(src.codeUnitAt(_i))) {
      _i++;
      digits++;
    }
    if (!_end && src.codeUnitAt(_i) == 0x2E) {
      _i++;
      while (!_end && _isDigit(src.codeUnitAt(_i))) {
        _i++;
        digits++;
      }
    }
    // 数据是我们自己写的；缺参数说明写错了，按 0 兜底，不让一像素的笔误崩应用。
    if (digits == 0) {
      _i = start;
      return 0;
    }
    return double.parse(src.substring(start, _i));
  }

  ui.Path parse() {
    String? command;
    while (true) {
      final before = _i;
      final explicit = _readCommand();
      if (explicit != null) {
        command = explicit;
      } else if (command == null || !_numberAhead) {
        break;
      }
      _execute(command);
      // 兜底：不认识的命令（数据里出现 Q 之类）不消耗字符，那样循环会
      // 原地打转把 UI 卡死。没前进就收工。
      if (_i == before) {
        break;
      }
      // moveto 之后省略的命令字母按 lineto 处理（SVG 规范）。
      if (command == 'M') {
        command = 'L';
      } else if (command == 'm') {
        command = 'l';
      }
    }
    return _path;
  }

  void _execute(String command) {
    final relative = command.toLowerCase() == command;
    switch (command.toUpperCase()) {
      case 'M':
        final x = _number();
        final y = _number();
        _x = relative ? _x + x : x;
        _y = relative ? _y + y : y;
        _startX = _x;
        _startY = _y;
        _path.moveTo(_x, _y);
        break;
      case 'L':
        final x = _number();
        final y = _number();
        _x = relative ? _x + x : x;
        _y = relative ? _y + y : y;
        _path.lineTo(_x, _y);
        break;
      case 'H':
        final x = _number();
        _x = relative ? _x + x : x;
        _path.lineTo(_x, _y);
        break;
      case 'V':
        final y = _number();
        _y = relative ? _y + y : y;
        _path.lineTo(_x, _y);
        break;
      case 'C':
        final x1 = _number();
        final y1 = _number();
        final x2 = _number();
        final y2 = _number();
        final x = _number();
        final y = _number();
        if (relative) {
          _path.cubicTo(
            _x + x1,
            _y + y1,
            _x + x2,
            _y + y2,
            _x + x,
            _y + y,
          );
          _x += x;
          _y += y;
        } else {
          _path.cubicTo(x1, y1, x2, y2, x, y);
          _x = x;
          _y = y;
        }
        break;
      case 'A':
        final rx = _number();
        final ry = _number();
        final rotation = _number();
        // arc 的两个 flag 在 SVG 里可以连写（`0 01` / `0101`），必须按单个
        // 字符读，不能用 _number() —— 否则 "011.6" 会被当成一个数 11.6。
        final largeArc = _flag();
        final clockwise = _flag();
        final x = _number();
        final y = _number();
        final targetX = relative ? _x + x : x;
        final targetY = relative ? _y + y : y;
        _path.arcToPoint(
          ui.Offset(targetX, targetY),
          radius: ui.Radius.elliptical(rx.abs(), ry.abs()),
          rotation: rotation,
          largeArc: largeArc,
          clockwise: clockwise,
        );
        _x = targetX;
        _y = targetY;
        break;
      case 'Z':
        _path.close();
        _x = _startX;
        _y = _startY;
        break;
      default:
        // 未知命令：跳过，不画错线。
        break;
    }
  }
}
