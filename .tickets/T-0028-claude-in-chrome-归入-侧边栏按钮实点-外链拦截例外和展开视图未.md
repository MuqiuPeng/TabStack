---
id: T-0028
title: Claude in Chrome 归入：侧边栏按钮实点、外链拦截例外和展开视图未做真机验证
status: todo
priority: P3
type: chore
labels: [browser, claude, sidebar]
created: 2026-12-02T11:17+11:00
updated: 2026-12-02T11:17+11:00
created_by: local_184b56ac-db19-4e9d-a08c-ea86fd03dfff
session:
depends_on: [T-0026]
files: [Sources/TabStack/Views.swift, Sources/TabStack/WorkspaceManager.swift]
---

T-0026 真机验证时没覆盖到的部分：

- 侧边栏虚线入口（`AgentWindowOffer`）只看到了渲染，没有真的用鼠标点过：全屏控制授权超时，TabStack 的面板也不在 AX 树里。按钮调用的 `adoptAgentWindow` 已经通过 MCP `add_window` 走同一路径验证过。
- `catchLink` 新加的例外（前台窗口的活动标签属于 Claude 会话的组时不搬走它）没有现场触发过。
- 展开的工作区列表（`WorkspaceColumns`）不显示 Claude 标记和虚线入口，是否需要待定。
- 横向标签栏（非竖排）下 AX 树里组标题的结构没实测，用户当前是竖排标签栏。

## 验收标准
- [ ] 鼠标点击虚线入口，窗口共享进当前工作区并带标记
- [ ] agent 的标签在别的工作区窗口里处于活动状态时点进该窗口，标签不被搬走
- [ ] 横向标签栏下能识别出 Claude 的组
- [ ] 决定展开视图是否显示标记

## 日志
- 2026-12-02 11:17 · local_184b56ac · 创建
