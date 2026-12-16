# Changelog

本文件记录项目的用户可感知变更。格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/) 简化而来：
按日期倒序分组，模块前缀与 git commit scope 一致（`lab` / `appgate` / `ui` / `auth` …），`!` 标记破坏性变更。

**维护约定**：每完成一次功能 / 修复并 commit 后，在本文件最上方新增或合并到当日小节；只记 feat / fix / refactor 中影响行为或体验的条目，docs / chore / skill 内部工具变更不记。更早的历史用 `git log` 查阅。

---

## 2026-12-16

### feat（ui / lab，删除远程 KV 悬浮 + 号 + 访客 WebRTC 打通 —— 发版 v1.0.6）

- **feat** 彻底删除远程 KV 悬浮 `+` 号（全局圆环）：移除 `lib/core/ui/global_ring/` 整套组件（圆环宿主、气泡、位置存储、开关 provider、提交面板）与 `lib/core/kvcli/` 下的 todo 提交链路（`todo_submit_service`、`kvcli_todo_models`、`active_group_provider` 等），`main.dart` 不再挂载圆环宿主。此前该悬浮按钮与远程 KV 任务提交绑定，是历史遗留入口。
- **fix** `rtc_call` 访客端拿不到 ICE 配置：改为经 offer 帧转达 ICE，并在缺失时回落到 STUN 兜底；`urls` 字段同时兼容 String 与 List 两种形态。修复访客加入通话后无法建立连接。
- **style** lab 样式组件对齐 fr 基准：APPGate 网关卡收敛到 Settings 骨架，空态 / 搜索框 / 按钮 / 通知统一用全局组件。
- **note** 版本号 bump 到 1.0.6+6（versionCode 6）。本次 CI 因 Maven Central 返回 HTTP 429（瞬时限流，非代码问题）失败，复跑后通过。

## 2026-12-15

### feat（apk，更新源切回服务器直链，更新界面对齐 fr —— 处理第 2 轮反馈）

- **feat** APK 更新源改为「43.143.58.89 服务器直链优先、GitHub Releases 兜底」：检查更新与下载统一走 `https://43.143.58.89/files/by-key/dadouzi_latest_apk`（CI 推 `v*` tag 时原子刷新），探包用 `Range: bytes=0-0` 的 GET（该服务器对不带 Range 的 HEAD 返回 404），版本信号取 `Last-Modified`（转 UTC ISO 串，与旧源的 `published_at` 同格式持久化）。GitHub Releases 保留为兜底：CI 的 SCP 刷新步骤末尾执行且失败不阻塞流水线，直链可能短暂落后于 Release。
- **feat** 设置 → 应用更新页按 fr 基准重排：文件大小 / 上传时间信息框、自动更新卡（服务器最新版本 / 本地已处理版本两个槽位）、绿色已下载文件卡、下载地址框与安装步骤说明；操作按钮改为按语义分色的描边按钮（检查更新 / 浏览器下载 / 内部下载·暂停·继续 / 取消），新增「浏览器下载」直开服务器直链。
- **note** 版本号 bump 到 1.0.5+5（versionCode 5，保证覆盖安装与更新识别）。仅使用 https 直链：该服务器明文 http 实测返回 `200 OK` + `Content-Length: 0`（空包），证书为 Let's Encrypt IP SAN、完整链锚定 ISRG Root X1（Android 7.1+ 系统信任），未放宽网络安全配置。

## 2026-12-14

### note（ci，43xxx 静态分发通道接入 CI 自动刷新 —— 处理第 9 轮反馈）

- **note** `build-apk.yml` 末段新增「Refresh 43.143.58.89 static APK channel」步骤（仅 `v*` tag）：把本次 CI 构建的 `app-arm64-v8a-release.apk` 经 SSH 上传到服务器 `/srv/dadouzi/` 临时名，备份旧包到 `~/dadouzi-apk-backup/` 后原子替换，最后拉公网直链核对 Content-Length 与产物一致。推 tag 发版时 GitHub Release 与静态直链两条通道同步更新，不再需要手动刷新（2026-12-14 早前「仍需手动替换」的约定就此作废）。部署参数走 GitHub Secrets `DADOUZI_DEPLOY_SSH_KEY` + `DADOUZI_APK_REMOTE_PATH`（key 不入库），已配置；本机已按同一脚本对临时路径实测演练通过。

### note（apk，43xxx 静态分发通道刷新到 v1.0.4 —— 处理第 5 轮反馈）

- **note** 文件服务器（43.143.58.89）上的静态 APK 已手动替换为 v1.0.4 的 CI 产物（GitHub Release 资产 `app-arm64-v8a-release.apk`，51,356,882 字节，sha256 `f81e3418…8993a`，公网直链实测哈希一致；旧 v1.0.2 包备份在服务器 `~/dadouzi-apk-backup/`）。到此服务器版本与 GitHub Release 同步，视频通话、apk 自动更新两个 lab 齐备。
- **note** 该通道（`/files/by-key/<key>` 稳定直链 + `/dadouzi/` 目录浏览）只服务 ≤v1.0.2 的存量安装：它们探测这个文件的 Content-Length / Last-Modified 判断更新，但应用内无安装入口，升级实际靠浏览器直链重装；≥v1.0.3 走 GitHub Releases 自动更新，不经此通道。服务器上 `/api/*` 是 Caddy 空壳（goframe 后端在 47.110.80.47:8988），API 上传不可用——后续发版如需照顾存量安装，仍需手动替换该文件（拉 Release 资产 → 备份 → 原子 mv）。

## 2026-12-13

### feat（apk，补全自动更新闭环）

- **feat** 设置页新增「应用更新」入口（`lib/screens/settings/app_update_page.dart`）：当前版本、自动更新开关、手动检查 / 下载 / 暂停 / 继续 / 取消，以及已下载安装包的安装 / 分享 / 清除。此前同步过来的只有下载管理器（`lib/services/apk_update/`），原 `api_test` demo 的界面在分裂时被移除——下载完成后没有任何入口能安装，「检查 → 下载 → 安装」的最后一环缺失，机制实际不可用。
- **feat** 自动更新默认开启：首次安装没有持久化开关时视为开启。本应用的分发渠道就是自更新，默认关闭且没有可见开关等于没有机制；用户可在设置页随时关闭。
- **feat** 下载完成后的安装提示：主屏常驻隐藏宿主（`ApkAutoUpdateHost`，不再按开关条件挂载）在冷启动 / 回前台时检测「已下载且未提示过」的安装包，弹「立即安装 / 稍后」，确认后经 `open_filex` 唤起系统安装器。判据抽成纯函数（`apk_install_prompt.dart`）并补了单测（同版本只提示一次，新版本体积变化后再次提示）。
- **note** 分发侧未动：CI 仍只产 GitHub Release；文件服务器（43.143.58.89，Caddy 静态站）没有上传 API，APK 上架仍需手动上传。

## 2026-12-12

### fix（appgate，真机仍然抓不到明文——第 2 层根因：流量根本没进解密链路）

- **fix** IPv6 绕过：VPN 此前只注册 IPv4 路由，双栈网络（蜂窝普遍 IPv6 优先）上应用直接走 IPv6，包根本不进 TUN——抓包、分应用控制、明文解密全部被绕过且无任何记录。现在底层网络有 IPv4 时把 `::/1 + 8000::/1` 一并路由进 TUN，对 IPv6 TCP/UDP 回 ICMPv6 不可达，应用立即回退 IPv4 进入可抓包/可解密链路；IPv6-only 网络不启用（避免断网），启动状态明确提示。判定与回包构造在 `AppGateTunGuard`（纯 JVM 可单测）。
- **fix** QUIC 绕过：HTTP/3 走 UDP 443、不经 TCP 代理，QUIC 竞速成功的应用即使 CA 受信任也永远不产生明文（连 TLS 拒绝记录都没有）。解密开关开启时 Forwarder 屏蔽 UDP 443 并回端口不可达，应用按协议回退 TCP/TLS 进入可解密链路，抓包页留下「QUIC 已屏蔽」说明记录；关闭解密即时恢复放行。
- **feat** 新增一键脚本 `scripts/appgate_install_system_ca.sh`：root 设备把 APPGate CA 装入系统证书区（tmpfs 叠加方式，不动系统分区，兼容 Android 7~15，重启失效重跑即恢复）——目标应用不信任用户 CA（Android 7+ 默认）是「抓不到明文」的第一大根因，绝大多数应用的唯一可行路径就是装系统证书区。
- **docs** 使用前提白话化：使用流程新增「第 0 步」前提检查、§3.1 重写为「为什么装了 CA 还抓不到」、新增 §3.4 真机排查顺序表；网关页解密卡片与明文页空态指引同步改写（点破「解密会被目标应用拒绝」的系统机制）。
- **test** 新增 `AppGateTunGuardTest`：IPv6 头解析、回包判定（链路本地/多播静默）、QUIC 屏蔽判定、ICMPv6 构造与伪首部校验和有效性。

### fix（appgate，HTTPS 明文抓包不可用）

- **fix** 根治「装了 CA 也抓不到明文」：本地代理此前把源站当 HTTP 代理用，向 `host:443` 直连的 socket 误发 `CONNECT` 握手——真实源站不是代理，恒以 4xx 回绝，解密连接在 TLS 握手前 100% 失败且无任何记录，HTTPS 明文功能整体不可用。现改为直连源站后直接进入客户端 TLS（与透传链路同构），上游握手阶段加 15s 超时防挂死。
- **fix** 修复 TLS 桥三方死锁（CONNECT 修复后暴露的第二层根因）：`PushbackInputStream.read(byte[], off, len)` 会把窥探回推的 ClientHello 与底层**阻塞**读合并，泵线程吐完回推字节后继续等客户端下一个字节，而客户端在等服务器握手消息、服务器又在等 ClientHello 进桥——三方互等直至 15s 超时。现窥探字节作为前缀直写 TLS 桥与透传泵，不再依赖回推读；顺带修复透传泵继承窥探阶段 15s 超时导致空闲连接被静默掐断的问题。
- **fix** 80 端口明文 HTTP 同修：旧实现开启解密后根本没有上游转发 socket，请求被原样回显给应用自身（发不出去、也抓不到）；现建立真实双向转发并截取明文；响应端收到 `Connection: close` 时主动关闭双腿，不再残留占用。
- **test** 新增 `AppGateLocalProxyEndToEndTest`（纯 JVM 真实 socket + 双端 TLS 端到端），锁死 80/443 两条上游链路；`AppGateCertificateAuthority` / `AppGateMitmConfig` 构造器拆出非 Android 版本供测试直构，行为不变。

## 2026-12-10

### 1.0.2

- **fix** 修正 Android 版本号：此前 v1.0.0 / v1.0.1 的 pubspec 版本停留在 `1.0.0+1`，两版 APK 的 `versionCode` 均为 1，覆盖安装会被系统拒绝；现升至 `1.0.2+3`。

## 2026-12-09

### 1.0.0（lab）

- **feat** 从 fr（小豆子）`f07be1ce` 分裂出独立应用**大豆子（dadouzi_fr）**：外壳与 fr 完全一致，Lab 只保留 **APPGate**（VpnService 抓包 + 分应用联网控制，Kotlin 原生核心与 BouncyCastle 依赖一并迁入），fr 侧同步移除该模块以保持轻量。
- **feat** APK 自动更新迁移到 `lib/services/apk_update/`（原 `api_test` demo 的下载管理器），更新文件 key 改为 `dadouzi_latest_apk`，与 fr 的 `fr_latest_apk` 互不覆盖。
- **!** 移除项（相对 fr 外壳）：其余 55 个 Lab demo、时钟桌面小组件数据源、录音 / Notion 拍照深链、联机游戏目录与 lobby 常量、Web 部署流水线。
