---
id: T-0027
title: Claude in Chrome 归入工作区：T-0026 留下的取舍和识别限制
status: todo
priority: P3
type: chore
labels: [browser, claude]
created: 2026-12-02T11:17+11:00
updated: 2026-12-02T11:17+11:00
created_by: local_184b56ac-db19-4e9d-a08c-ea86fd03dfff
session:
depends_on: [T-0026]
files: [Sources/TabStack/ChromeAgent.swift, Sources/TabStack/WorkspaceManager.swift]
---

T-0026 的实现（`ChromeAgent.swift` + `WorkspaceManager.scanAgentGroups`）有意留下的取舍和已知限制：

取舍：
- 标签组落在别的工作区的窗口里时，只在侧边栏给出虚线入口，点击后把整个窗口共享进当前工作区（用户在该窗口的其他标签也一起出现）。没有把组挪到新窗口：AppleScript 读不到也挪不动标签组，用“新开同网址标签”的方式挪会让标签离开组，agent 就失去它的标签。AX 里的组标题元素没有可用动作（无 AXShowMenu），无法自动点“移到新窗口”。
- 不属于任何工作区的窗口自动加入“当前工作区”，没有按会话的项目文件夹去匹配工作区（`ClaudeSessions.matching` 可以做到）。
- 组关闭后，为它加入的标签直接移除，即使窗口还开着、用户可能想留着。

识别限制：
- 只认英文界面的 Chrome：依赖 AX 标题里的 `group ` 前缀和窗口标题里的 ` – Part of group `、` - Google Chrome – <配置名>`。
- 依赖 Claude 桌面端私有的会话 JSON（`chromeTabGroupId`、`title`）以及“组名 = 会话标题（前面可能有 ✅ 等状态标记）”这一行为；扩展 ID `fcoeoabgfenejglbffodgkkbkcdhcgfn` 写死。
- claude.ai 网页聊天（非 Claude Code 会话）用扩展建的组认不出来。Edge / Brave 未覆盖。
- 两个配置同名（如两个 Robin）时，只有两个都装了扩展才算数。

## 验收标准
- [ ] 决定是否按会话所属项目选择目标工作区，而不是一律当前工作区
- [ ] 决定组关闭后、窗口仍开着时是否保留标签
- [ ] 非英文 Chrome 界面下的识别方式（或明确不支持）

## 日志
- 2026-12-02 11:17 · local_184b56ac · 创建
