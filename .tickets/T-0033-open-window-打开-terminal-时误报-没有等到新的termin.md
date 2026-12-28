---
id: T-0033
title: open_window 打开 Terminal 时误报“没有等到新的Terminal窗口”
status: todo
priority: P2
type: bug
labels: []
created: 2026-12-18T17:21+11:00
updated: 2026-12-18T17:21+11:00
created_by: local_14cf422f-edfc-4e06-a260-140b868cd9c1
session:
depends_on: []
files: []
---

在给 CurrencyAnalysis 建工作区时，调用 MCP `open_window`（`app: "terminal"`, `path: "~/projects/CurrencyAnalysis"`, `switch: false`）返回了错误“没有等到新的Terminal窗口”。但 Terminal 实际上已经打开了窗口（标题“CurrencyAnalysis — -zsh — 80×24”），只是没有被加进工作区，后来只能用 `add_window` 手动补上。

可能的原因：等待超时太短；或者 Terminal 的新窗口出现得比较晚，或标题变化较慢，没有被识别成新窗口。同一轮里 VS Code 的窗口正常打开了。

## 验收标准
- [ ] `open_window` 打开 Terminal 并指定 path 时，能稳定识别新窗口并加进工作区
- [ ] 超时后再扫描一次，如果有新出现的、匹配 path 的 Terminal 窗口，就加进工作区，而不是直接报错
- [ ] `switch: false` 和 `switch: true` 两种情况都验证过

## 日志
- 2026-12-18 17:21 · local_14cf422f · 创建
