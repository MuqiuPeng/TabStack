---
id: T-0039
title: 常用窗口 stack 的键盘唤出：⌃⌥S 后按 ↑/↓ 选择，另加切回原窗口的快捷键
status: review
priority: P2
type: feature
labels: [sidebar, hotkey]
created: 2026-12-27T18:28+11:00
updated: 2026-12-27T18:31+11:00
created_by: local_43b6255a-d4a7-456e-9e60-daff98979cce
session: local_43b6255a-d4a7-456e-9e60-daff98979cce
depends_on: []
files: [Sources/TabStack/HotKeys.swift, Sources/TabStack/AppDelegate.swift, Sources/TabStack/CommonViews.swift, Sources/TabStack/WorkspaceManager.swift]
---

用户要求：给侧边栏底部的常用窗口 stack（T-0038）加键盘快速唤出，例如按住 ⌃⌥ 按 S，再按 ↑/↓ 选中某个窗口并打开；另加一个快捷键，唤出后切回原来的窗口。

## 验收标准
- [ ] 按住 ⌃⌥，按 S 展开 stack，按 ↑/↓ 移动选择，松开 ⌃⌥ 后打开所选窗口
- [ ] 只按 ⌃⌥S 不选择时，行为和原来一样：只展开 / 收起，不切换窗口
- [ ] 有快捷键能从常用窗口切回唤出前的窗口
- [ ] 设置页和 README 的快捷键说明已更新

## 日志
- 2026-12-27 18:28 · local_43b6255a · 创建
- 2026-12-27 18:28 · local_43b6255a · 状态 → 进行中, 认领会话 → local_43b6255a-d4a7-456e-9e60-daff98979cce — 认领
- 2026-12-27 18:31 · local_43b6255a · 状态 → 待验收 — 已实现：⌃⌥S 后按 ↑/↓ 选择，松开 ⌃⌥ 打开，再按 S 取消；⌃⌥Z 在原窗口和刚才的常用窗口之间来回切。模拟按键实测通过：选择、取消、只展开、松开后再选、切回工作区窗口、切回工作区外的窗口（计算器）。未测：全屏或侧边栏隐藏时用 HUD 选择、侧边栏常驻模式、多显示器。改动未提交。
