---
id: T-0031
title: 程序坞自动隐藏时系统仍预留底部空间，Claude/Chrome/微信窗口变矮且被居中
status: review
priority: P2
type: bug
labels: [layout, dock]
created: 2026-12-08T02:31+11:00
updated: 2026-12-23T22:50+11:00
created_by: local_03a83a20-230a-4695-8083-07a329adb757
session: local_43b6255a-d4a7-456e-9e60-daff98979cce
depends_on: []
files: [Sources/TabStack/Displays.swift, Sources/TabStack/WorkspaceManager.swift]
---

2026-12-08 用户报告窗口高度又错了。程序坞设为自动隐藏（CoreDockGetAutoHideEnabled 为 true），但 `NSScreen.visibleFrame` 底部仍预留 72pt（高 877，应为 949）。TabStack 自己的布局已经用 `Displays.usableFrame` 忽略这块预留，但 Claude、Chrome、微信会拒绝长进这块区域，`AX.setFrame` 于是把它们居中（y=69，高 877），上下各留一截空白。VS Code、QQ、ChatGPT 不受影响。

上次的解决办法是手动 `killall Dock`。这次实测把自动隐藏关掉再打开（CoreDockSetAutoHideEnabled false → true）也能让系统重新计算，预留立刻消失。

已修复：`Displays.dockReservationIsStale` 检测这种状态，`repairDockReservation` 自动把自动隐藏关了再开（最多 5 分钟一次），之后调用 `layoutChanged()` 重新铺当前窗口。每 6 秒检查一次。

## 验收标准
- [x] 手动切换一次自动隐藏后，Chrome、Claude 窗口恢复为全高（949）
- [ ] 下次系统再出现残留预留时，日志里出现 "toggling auto-hide to clear it" 且窗口自动恢复全高（自动触发路径还没在真实场景里跑过）
- [ ] 弄清是什么让预留重新出现（显示器变化、睡眠唤醒？）

## 日志
- 2026-12-08 02:31 · local_03a83a20 · 创建
- 2026-12-08 02:31 · local_03a83a20 · 状态 → 待验收 — 修复已构建并重启；手动验证通过，自动触发路径待下次复现时确认。
- 2026-12-23 22:48 · local_43b6255a · 状态 → 进行中, 认领会话 → local_43b6255a-d4a7-456e-9e60-daff98979cce — 认领
- 2026-12-23 22:50 · local_43b6255a · 状态 → 待验收 — 已在本地 main 提交 080b082（Displays.usableFrame 与 repairDockReservation，侧边栏和窗口布局改用 usableFrame），单独编译通过，未推送。自动触发路径仍待真实场景确认。
