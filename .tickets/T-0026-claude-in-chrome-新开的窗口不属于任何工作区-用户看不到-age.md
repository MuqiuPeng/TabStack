---
id: T-0026
title: Claude in Chrome 新开的窗口不属于任何工作区，用户看不到 agent 在哪个窗口操作
status: review
priority: P2
type: feature
labels: []
created: 2026-12-02T11:00+11:00
updated: 2026-12-02T11:18+11:00
created_by: local_67b4e577-f4bb-49d4-9ce6-1726465582c1
session: local_184b56ac-db19-4e9d-a08c-ea86fd03dfff
depends_on: []
files: [Sources/TabStack/ChromeAgent.swift, Sources/TabStack/WorkspaceManager.swift, Sources/TabStack/Views.swift, Sources/TabStack/ControlServer.swift, Sources/tabstack-mcp/main.swift]
---

2026-12-02 用户问：Claude in Chrome 打开的为什么不是自己最后用的那个窗口，TabStack 能不能管。

实测：
- 连接的浏览器是本机 Chrome 的“关舜”（Default）配置，配置没选错。
- 扩展只能操作它自己标签组里的标签，不会复用用户已打开的标签。用户自己开着 某个网站的账号页面，agent 另开了一个标签。
- 标签组为空时会新建，落点不固定。工具说明写“新窗口”，本次复测落在前台窗口（Career 工作区的 2636 / AppleScript id 480918059）。第一次落在哪里没有核实。
- 新建的窗口不在任何工作区。之前有一次标签组名就是用户的提问“你当前工作的chrome在哪，能不能切到当前workspace里”，挂在 AmazonAU 的 499 窗口里，说明这是重复出现的困扰。

已有能力：`BrowserLinks.windows/move/moveToNewWindow`（AppleScript 列窗口、移标签）和 `catchLink`（外部链接标签自动移到当前工作区的浏览器窗口），可以复用。

做法候选：
1. 识别 Claude 标签组所在窗口（窗口标题含 “Part of group”，或标签组名），新出现时自动加入当前工作区，或在侧边栏标出“agent 在用”。
2. 按 T-0015 先解决 Chrome 账号：只把同一配置的窗口归进来。
3. 在 MCP 的 list_windows 里标出哪个窗口有 Claude 标签组，让 agent 开完标签后自己调用 add_window。

- [ ] 能稳定判断哪个 Chrome 窗口里有 Claude in Chrome 的标签组（说明依据，不靠猜）
- [ ] agent 新开标签或窗口后，它出现在当前工作区，或在侧边栏可见并能一键归入
- [ ] 不同 Chrome 配置的窗口不会被误归入
- [ ] 关掉标签组后不留下失效的工作区标签

## 日志
- 2026-12-02 11:00 · local_67b4e577 · 创建
- 2026-12-02 11:02 · local_184b56ac · 状态 → 进行中, 认领会话 → local_184b56ac-db19-4e9d-a08c-ea86fd03dfff — 认领
- 2026-12-02 11:18 · local_184b56ac · 状态 → 待验收, 文件 → [Sources/TabStack/ChromeAgent.swift, Sources/TabStack/WorkspaceManager.swift, Sources/TabStack/Views.swift, Sources/TabStack/ControlServer.swift, Sources/tabstack-mcp/main.swift] — 实现并真机验证，PR https://github.com/MuqiuPeng/TabStack/pull/2 （提交 e8d4789）。识别依据：Chrome 标签栏 AX 树的组标题与 Claude 会话 JSON 的 chromeTabGroupId+标题对照；AppleScript 读不到标签组。四项验收：识别、自动加入/侧边栏一键共享、只认装了扩展的配置、组或窗口关闭后移除标签，均已验证；侧边栏按钮鼠标实点未做（全屏授权超时），记 T-0028；取舍记 T-0027。
