# Changelog

本文件记录项目的用户可感知变更。格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/) 简化而来：
按日期倒序分组，模块前缀与 git commit scope 一致（`lab` / `appgate` / `ui` / `auth` …），`!` 标记破坏性变更。

**维护约定**：每完成一次功能 / 修复并 commit 后，在本文件最上方新增或合并到当日小节；只记 feat / fix / refactor 中影响行为或体验的条目，docs / chore / skill 内部工具变更不记。更早的历史用 `git log` 查阅。

---

## 2026-12-10

### 1.0.2

- **fix** 修正 Android 版本号：此前 v1.0.0 / v1.0.1 的 pubspec 版本停留在 `1.0.0+1`，两版 APK 的 `versionCode` 均为 1，覆盖安装会被系统拒绝；现升至 `1.0.2+3`。

## 2026-12-09

### 1.0.0（lab）

- **feat** 从 fr（小豆子）`f07be1ce` 分裂出独立应用**大豆子（dadouzi_fr）**：外壳与 fr 完全一致，Lab 只保留 **APPGate**（VpnService 抓包 + 分应用联网控制，Kotlin 原生核心与 BouncyCastle 依赖一并迁入），fr 侧同步移除该模块以保持轻量。
- **feat** APK 自动更新迁移到 `lib/services/apk_update/`（原 `api_test` demo 的下载管理器），更新文件 key 改为 `dadouzi_latest_apk`，与 fr 的 `fr_latest_apk` 互不覆盖。
- **!** 移除项（相对 fr 外壳）：其余 55 个 Lab demo、时钟桌面小组件数据源、录音 / Notion 拍照深链、联机游戏目录与 lobby 常量、Web 部署流水线。
