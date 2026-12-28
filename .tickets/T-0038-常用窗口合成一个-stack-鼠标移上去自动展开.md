---
id: T-0038
title: 常用窗口合成一个 stack，鼠标移上去自动展开
status: review
priority: P2
type: feature
labels: [sidebar, ui]
created: 2026-12-27T01:29+11:00
updated: 2026-12-27T01:38+11:00
created_by: local_43b6255a-d4a7-456e-9e60-daff98979cce
session: local_43b6255a-d4a7-456e-9e60-daff98979cce
depends_on: []
files: [Sources/TabStack/CommonViews.swift, Sources/TabStack/WorkspaceManager.swift, Sources/TabStack/AppDelegate.swift, Sources/TabStack/ControlServer.swift, Sources/tabstack-mcp/main.swift]
---

用户使用 T-0034 的常用区后反馈：占位太多；作为常用窗口的 Chrome 和工作区里普通的 Chrome 标签看不出区别。

现状：每个常用窗口单独占一行（34px 图标，约 44px 高），社交组展开后再加 6 行；样式和工作区标签几乎一样。

做法：常用区改成一块带底色的小托盘，图标缩小、每行两个；常用浏览器图标加角标。

## 验收标准
- [ ] 折叠和展开时常用区高度都明显变小
- [ ] 常用 Chrome 不看提示也能和工作区里的 Chrome 区分
- [ ] 选中高亮、未读数、右键菜单、⌃⌥S / ⌃⌥B 行为不变

## 日志
- 2026-12-27 01:29 · local_43b6255a · 创建
- 2026-12-27 01:30 · local_43b6255a · 状态 → 进行中, 认领会话 → local_43b6255a-d4a7-456e-9e60-daff98979cce — 认领
- 2026-12-27 01:31 · local_43b6255a · 状态 → 待验收 — 常用区改成带底色的两列小图标托盘（CommonViews.swift）：高度折叠约 147→56pt、展开约 363→134pt（旧值按代码算）；常用浏览器图标加星标，起过名字的改显示名字首字，名字不再显示在图标下方。编译通过，已重启应用，折叠/展开各截图核对，⌃⌥S 实测正常。未验证：未读角标、选中高亮、鼠标点击、右键菜单、⌃⌥B。未提交。
- 2026-12-27 01:33 · local_43b6255a · 状态 → 进行中 — 认领
- 2026-12-27 01:36 · local_43b6255a · 标题 → 常用窗口合成一个 stack，鼠标移上去自动展开, 状态 → 待验收, 文件 → [Sources/TabStack/CommonViews.swift, Sources/TabStack/WorkspaceManager.swift, Sources/TabStack/AppDelegate.swift, Sources/TabStack/ControlServer.swift, Sources/tabstack-mcp/main.swift] — 按用户反馈推翻上一版两列托盘和星标：不再区分社交 / 其他，全部常用窗口合成一格（44pt）；鼠标停 0.12 秒向上展开成一列，盖在标签上不挤动布局，离开 0.3 秒收起；⌃⌥S 同样展开。去掉社交组设置（AppTab.chat、右键菜单、MCP 的 chat 参数），⌃⌥↑/↓ 改为在全部常用窗口间切换，未读合计包含全部。编译通过，已重启；用户实际悬停时截图确认展开和收起状态。未验证：点击打开、未读角标、选中态、右键菜单、多显示器。未提交。
- 2026-12-27 01:36 · local_43b6255a · 自定义名字与应用名相同时不再显示（QuickFox 单独带字的原因）；已重新编译并重启，⌃⌥S 展开正常。未提交。
- 2026-12-27 01:38 · local_43b6255a · 状态 → 进行中 — 认领
- 2026-12-27 01:38 · local_43b6255a · 状态 → 待验收 — 按用户要求加图标角标：飞书蓝底“飞”、Lark 橙底“L”、常用浏览器星标（与工作区里的同款浏览器区分）。编译通过，已重启，展开状态截图。未提交。
