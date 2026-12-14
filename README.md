# fr-bg（大豆子）

大豆子是 [fr（小豆子）](https://github.com/ZHLX2005/fr) 的**姊妹应用**：外壳与 fr 完全一致，Lab 只承载**实验性的重型功能**（当前唯一成员：APPGate）。

fr 保持轻量（APPGate 的 VpnService 抓包/拦截 + BouncyCastle 等重依赖已整体迁出），重实验进这里，互不拖累。

## 身份

| 项 | 值 |
| --- | --- |
| 显示名 | 大豆子 |
| pubspec 包名 | `dadouzi_fr` |
| applicationId | `io.github.dadouzi.fr`（debug 追加 `.debug`） |
| Kotlin namespace | `io.github.xiaodouzi.fr`（沿用，未改包路径） |
| APK 自动更新 key | `dadouzi_latest_apk` |

## 功能特性（外壳，与 fr 一致）

- **番茄钟** — 专注计时器，支持统计记录与科目管理
- **课程表** — Hive 本地存储 + home_widget Android 桌面小组件实时同步
- **AI 聊天** — AI 助手与智能体对话（Supabase / pi 后端），消息策略与系统消息
- **块编辑笔记** — Block 模型 + RichText 内联格式
- **日历** — 支持农历
- **统一登录（authhub）** — PKCE + 扫码批准 + e2ekv 客户端加密
- **APK 自动更新** — 默认开启：启动 / 回前台自动检查分发服务器，发现新版本带断点续传下载，完成后主屏弹安装提示；设置 → 应用更新 可看当前版本、开关与手动检查 / 安装（`lib/services/apk_update/` + `lib/screens/settings/app_update_page.dart`）
- **主题系统** — 七套主题三层架构（tokens → strategy → extension）
- **fr:// 路由** — 全局深链，原生与 Flutter 双向可达

### Lab（唯一成员）

- **APPGate** — Android VpnService 流量抓包 + 分应用联网控制（Flutter UI + Kotlin 原生核心，文档见 `docs/appgate-https-mitm.md`）

### 与 fr 的差异

fr 的 55 个 Lab demo 与配套桌面 widget 数据源（时钟）、录音 / Notion 深链、联机游戏目录等已移除；保留的只有外壳本体 + APPGate + APK 自动更新（原 `api_test` demo 中的下载管理器已迁至 `lib/services/apk_update/`）。

## 技术栈

- Flutter 3.41.4 stable（CI 锁定）/ Dart SDK ^3.11.1
- Riverpod 2 + Provider、get_it（Lab IoC 容器）
- Hive + SharedPreferences、http + web_socket_channel
- crypto + cryptography（e2ekv）、Rive
- 原生：MethodChannel、home_widget、BouncyCastle（APPGate 证书签发）

## 项目结构

```
lib/
├── main.dart                    # 应用入口（初始化 / 全局错误兜底 / fr:// 分发）
├── app_lifecycle/               # 前后台信号、crash log、APK 启动钩子、MethodChannel 翻译、MainScreen 壳
├── api/                         # API 模块（authhub / goframe / token / 第三方）
├── core/                        # 外壳核心模块（ai_chat / theme / nav / schema / focus / timetable / note / storage …）
├── lab/
│   ├── lab_container.dart       # IoC 容器 + DemoPage 注册契约
│   ├── lab_bootstrap.dart       # 仅注册 APPGate
│   ├── demo_session_host.dart   # demo 会话托管
│   └── demos/appgate/           # APPGate 页面（4 Tab：网关 / 抓包 / 明文 / 应用）
├── native/                      # 原生桥接（home_widget / overlay 等，沿用 fr 外壳）
├── screens/                     # 壳层页面（chat / profile / settings / Lab 入口）
└── services/                    # 业务服务（apk_update / api_client / metronome …）
```

## 开发指南

### 常用命令

```bash
flutter pub get
flutter analyze
dart run build_runner build
flutter test
flutter build web --release
```

### CI/CD

| Workflow | 触发 | 说明 |
| -------- | ---- | ---- |
| `build-apk.yml` | push / PR 到 master、`v*` tag | Flutter 3.41.4 + Java 17，`--split-per-abi` arm64 单架构 + obfuscate，`v*` tag 自动发 GitHub Release 挂 APK，并自动刷新 43.143.58.89 静态分发直链（临时名上传 → 备份 → 原子替换 → 直链核验） |

签名密钥通过 `KEYSTORE_BASE64` secret 注入（见 `.github/KEYSTORE_SETUP.md`）；静态通道部署参数走 `DADOUZI_DEPLOY_SSH_KEY`（部署私钥）+ `DADOUZI_APK_REMOTE_PATH`（服务器上目标路径，key 不入库）两个 secret。

### 工作流程约定

1. 代码修改后先 `flutter analyze` 确认无编译错误
2. 变更文件单独 `add` / `commit`（禁止 `git add .`）
3. Conventional Commits 规范，模块前缀与 CHANGELOG scope 一致
4. 用户可感知变更同步记录到 `CHANGELOG.md`

## 许可

MIT
