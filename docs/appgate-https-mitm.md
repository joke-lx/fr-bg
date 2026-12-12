# APPGate HTTPS 解密（明文抓包）设计与使用说明

本文描述 Lab / APPGate 在既有 VPN 抓包基础上新增的 **HTTPS 明文预览**能力：默认关闭、按「域名白名单 / 目标应用」启用、其余流量保持原样透传。

## 1. 背景与边界

APPGate 原有的抓包链路是：`VpnService` 建 TUN → 读取 IP 包 → 解析 TCP/UDP → 用真实 Socket 转发字节。这条链路只能看到**加密载荷**，无法看到 URL、请求头与响应体。

本能力的目标是：对**明确指定域名或指定应用**的 HTTPS 连接做进程内 TLS 终结（MITM），把解密后的 HTTP/1.x 报文同时用于两件事：

1. 原样转发给应用（不改变应用行为）；
2. 截取头部与正文片段，供 Lab 页面展示。

两种命中条件是「或」关系：

- **域名白名单**：适合域名固定、自己可控的场景（支持 `*.example.com`）；
- **目标应用**（反馈第 2 轮新增）：很多 App 的域名无法预知（动态下发、SDK 域名池），改为按应用勾选——命中即解密该应用的**全部** HTTPS 连接，无需填写域名。

明确的非目标：

- 不替换系统 CA，不尝试绕过应用的证书固定（SSL Pinning）——被拒绝的连接会记录「应用 + 主机」失败键并自动回退透传，该应用不断网；
- 不解密 QUIC / HTTP/3、UDP 与私有协议——解密开启时会**屏蔽 QUIC（UDP 443）**促使应用回退到可解密的 TCP/TLS（见 §4）；
- 不做全局中间人：未命中的连接一律原始隧道透传。

## 2. 架构

```
应用 App
  │  写入 TUN（原始 IP 包）
  ▼
AppGateVpnService ──► AppGateForwarder（IP/TCP 重组、5 元组连接表）
                         │ 443/80 且本地代理可用时
                         ▼
                    AppGateLocalProxy（127.0.0.1 随机端口，仅本进程可连）
                         │ 读 5 元组握手头 → 窥探 ClientHello(SNI)
                         ├── 未命中白名单 / 非 TLS → 原始透传（protect 上游 socket）
                         └── 命中白名单 → 双端 TLS
                                ├─ 服务端：AppGateCertificateAuthority 按 SNI 签发叶子证书
                                ├─ 客户端：系统信任链校验真实服务器
                                └─ 明文 HTTP/1.x 由 AppGateHttpStream 逐字节转发并截取
                         ▼
                    AppGateBus（事件 + 抓包记录）→ Flutter Lab 页面
```

关键组件：

| 文件 | 职责 |
| --- | --- |
| `AppGateTlsPeek.kt` | 只读窥探 TLS ClientHello，解析 SNI；支持跨多条 record；窥探后字节全部回推 |
| `AppGateCertificateAuthority.kt` | 进程内 Root CA（PKCS#12 存私有目录）+ 按主机名缓存的叶子证书（IP SAN / DNS SAN） |
| `AppGateLocalProxy.kt` | 回环地址上的 TLS 终结与 HTTP 流转换；含非命中流量的原始透传 |
| `AppGateHttpStream.kt` | HTTP/1.x 流式读写：Content-Length / chunked / HEAD / 204 / 304 / 连接关闭 |
| `AppGateMitmConfig.kt` | 开关与命中条件（SharedPreferences）：域名白名单（支持 `*.example.com`）+ 解密目标应用（包名集合） |
| `AppGateMitmFailureCache.kt` | 握手失败键缓存：客户端拒绝自签证书后，同「应用 + 主机」后续连接自动回退透传 |
| `AppGateChannel.kt` | 方法通道：导出 / 安装 / 分享 CA、读写配置（域名 + 应用）、查询指纹、复位失败缓存 |

### 2.1 为什么需要回环 socket 桥

JSSE 的服务端 TLS 只能基于 `Socket` 建立（`SSLSocketFactory.createSocket(Socket, host, port, autoClose)`），没有"从 InputStream 接管已窥探字节"的构造方式。因此窥探完成后，用一个回环 `ServerSocket` 建一对 socket：

- 一条泵线程把应用明文（含已回推的 ClientHello）写入其中一个 socket；
- `SSLSocket` 作为服务端在另一个 socket 上完成握手；
- 第二条泵线程把 TLS 输出的密文写回应用。

这样既保留了 SNI 窥探，又不用把加密字节重新塞回 TUN 层。每连接额外开销为 2 个 loopback socket 与 2 条守护线程，仅在白名单命中时产生。

### 2.2 ALPN 与协议版本

两侧都不显式声明 ALPN，因此协商结果为 HTTP/1.1；这是 `AppGateHttpStream` 能按 HTTP/1.x 解析的前提。若后续要支持 h2，需要引入 HPACK 与帧层，成本显著上升，暂不纳入。

## 3. 使用流程

**第 0 步（前提，决定能不能看到明文）**：确认目标应用会信任本 CA。Android 7（API 24）起第三方应用默认**不信任**用户安装的 CA——不满足时解密 100% 被拒绝，无论代理链路多正确都抓不到明文（详见 §3.1）。可选路径：

- 设备已 root → 跑一键脚本把 CA 装入**系统证书区**（绝大多数应用的唯一可行路径）：
  `bash scripts/appgate_install_system_ca.sh`；
- 目标应用是自己构建的 debug 包 → 让它信任 user 证书；
- 都办不到 → 只能用信任用户证书的客户端（如 Chrome 浏览器）配「目标域名」验证链路。

随后：

1. 打开 Lab → APPGate → 「网关」页签，切到 HTTPS 解密卡片；
2. 安装 Root CA，三选一：
   - **安装**（推荐）：直接唤起系统「安装证书」页，证书内容已预填，确认命名即装进用户凭据库；
   - **导出**：PEM 落到用户可见的 `Download/APPGate/appgate_root_ca.pem`（路径回显在卡片上，可复制），再到系统设置手动安装；
   - **分享**：系统分享面板把 PEM 发到电脑 / 网盘等；
3. 选择解密范围（二者可同时用，任一命中即解密）：
   - 「目标域名」：填写域名（逗号或换行分隔，支持 `*.example.com`）；
   - 「目标应用」：勾选 App，免填域名（适合域名不可知的应用）；
4. 打开「HTTPS 解密」开关——代理是懒启动的，开关与名单变更对**新连接即时生效**，无需重启网关；
5. 操作目标应用，回到「抓包」页签查看明文请求/响应。

> 若某连接的握手被客户端拒绝（证书固定 / 未信任用户 CA），会写入一条 `TLS` 抓包记录说明原因；同「应用 + 主机」的后续连接自动回退透传。安装 CA 或修改配置后失败缓存自动复位。

### 3.2 明文查看入口与明文 / 密文区分（反馈第 3 轮）

解密成功的请求 / 响应各自成为一条「明文记录」，与原始记录在抓包列表和详情页都有明确区分：

- **列表行**：明文记录 = 绿色系协议芯片 + 行尾「明文」徽章 + 行底色微着色；原始记录维持协议本色（TCP accent / UDP teal / HTTPS indigo…），一眼可分辨；绿色按主题亮度取 shade（浅色 `green.shade700` / 深色 `green.shade300`），保证徽章小字可读；
- **详情页**：点击任意记录打开底部详情。明文记录落「明文」视图，原始记录落「Hex」视图，两态互斥、无切换控件——明文记录**不保存原始密文**（`emitDecrypted` 的 `rawHex` 恒空），详情页会标注「不含原始密文」；若将来需要同包明密对照，需在代理层同时留存密文并重新引入切换视图；
- **明文视图**分区展示：请求 / 状态行（accent 色）→ 头部（键值对，顺序保留）→ 正文；正文是 JSON 时自动格式化，疑似二进制（图片 / 压缩流）时给出提示；超出上限的内容标注截断；
- **搜索**：过滤框匹配摘要 / 应用 / IP / 协议 / 端口，**同时匹配明文正文**（正文此前塞在摘要里可被搜到，本轮迁入明文块后过滤已同步覆盖）。

明文块由 Kotlin `AppGateHttpStream.toPlainText` 组装（请求行 + 头部 + 空行 + 正文，正文捕获上限 64 KiB、导出上限 32K 字符，超限带尾部标记），Flutter `AppGatePlaintext.parse` 按同约定分区解析。两侧约定用**字面量 fixture 测试**锁死（Kotlin 断言字面量输出，Dart 断言字面量解析 + 标记字符串逐字符一致），任何一侧单改格式都会让测试失败而非静默漂移。

### 3.1 目标应用必须信任该 CA（「抓不到明文」的第一大根因）

Android 7（API 24）起，应用默认**不再信任用户安装的 CA**，只信任系统 CA。这不是本实现的缺陷，是系统安全机制：在「设置 → 安装证书」里装好的 CA 属于**用户凭据**，绝大多数第三方应用（targetSdk ≥ 24）根本不看它。所以点「安装」装完 CA 之后的典型现象是——抓包页出现「TLS 握手被拒绝」记录、解密自动回退透传、明文一条都没有。

要让某个应用被解密，必须满足其一：

- **设备已 root**：把 CA 装入**系统证书区**（`/system/etc/security/cacerts/<subject_hash_old>.0`）。这是绝大多数应用的唯一可行路径，仓库提供一键脚本 `scripts/appgate_install_system_ca.sh`（tmpfs 叠加方式，不动系统分区，重启失效、重跑即恢复；装完**杀掉重开目标应用**）；
- 该应用的 `targetSdk < 24`（如今罕见）；
- 该应用自带 `network_security_config.xml` 且显式信任 `user` 证书（常见于自己构建的 debug 包）。

没有 root 时的自测路径：浏览器（Chrome 等**信任**用户 CA）+ 「目标域名」白名单，可以完整验证解密链路；验证通过后再考虑 root 装系统区去解密真正目标的应用。

> SSL Pinning（证书固定）是另一层拒绝：即使 CA 装进系统区，做了固定的应用仍会拒绝——失败键机制保证该应用不断网、自动回退透传。

### 3.3 独立「明文」Tab（反馈第 4 轮）

明文记录不再只混在「抓包」实时流里（原始 TCP 包每条占一行，明文容易被淹没，且必须逐条点进详情才能看到内容——表现为「看不见任何明文」）。Lab → APPGate 新增第 3 个 tab「明文」：

- **只收明文记录**：过滤掉原始 / TLS 失败说明记录，请求 / 状态行 + 应用 + 正文预览（前 3 行、JSON 原样）直接铺在行上，不点进详情也能读；
- **进入即见历史**：首次构建时从原生缓存补拉最近明文（广播流的补发只发生在最早订阅者身上，若先逛「抓包」再进本页，事件流里没有历史明文——缓存兜底修复这一成因）；
- **空态即排查指引**：没有明文时列出三步检查（解密开关 → 目标域名 / 应用 → 目标应用信任 Root CA），并说明未信任 / 证书固定会回退透传、在抓包页留下 TLS 拒绝说明记录；
- 点行进完整明文详情（与 §3.2 同一视图）；过滤无匹配时明确提示「没有匹配」，与「暂无明文」的排查指引区分。

> 记录 id 由 `AppGateBus.emit` 统一重编为 `tsMillis × 1000 + seq 低位`（进程内单调唯一，且保持 double 精确范围内）。此前 id 取 `System.currentTimeMillis()`，并发突发时同毫秒记录碰撞，明文 tab 的按 id 去重会静默丢行——评审探针复现后根治于 emit 处。

### 3.4 真机「抓不到明文」排查顺序（最直白版）

按下面的顺序对症状，绝大多数「抓不到」都在前两条里：

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 抓包页有「TLS 握手被拒绝」记录 | 目标应用不信任用户 CA（Android 7+ 默认）或做了证书固定 | root 跑 `scripts/appgate_install_system_ca.sh` 把 CA 装进系统证书区；固定的应用无解（自动回退透传，不断网） |
| 抓包页只有原始记录、连 TLS 拒绝都没有 | ① 解密开关没开 / 没配目标；② 流量没进 TUN（IPv6 或 QUIC 绕过——新版已自动引导/屏蔽，老版本 APK 需更新） | 核对开关与目标配置；确认装的是最新 APK；用浏览器 + 目标域名先验证链路 |
| 有「QUIC 已屏蔽」记录但无明文 | QUIC 屏蔽生效了，但回退后的 TCP TLS 握手又被拒（回到第一行） | 同第一行：装系统 CA |
| 抓的是本 App 自己的流量 | 本 App 被排除在 VPN 之外（防回环），永远抓不到自己 | 换一个目标应用测 |
| 明文记录存在但「明文」tab 是空的 | 事件流补发只给最早订阅者，后进的 tab 靠缓存兜底 | 清一下过滤框；仍为空则重启 Lab 页 |

## 4. 已知限制

1. **证书固定 / 不可信服务端**：握手拒绝有三种形态，都会记录失败键并让同「应用 + 主机」的后续连接自动回透传（应用不断网；安装 CA 或调整配置后失败缓存自动复位重试）：
   - 客户端拒绝自签叶子证书并回 TLS alert（SSL Pinning / 未信任用户 CA）；
   - 客户端不回 alert 直接断 TCP（部分精简实现，服务端已发出握手消息时判定）；
   - **上游真实服务器**证书不可信（自签名 IoT 端点 / 私有 CA / captive portal）——部分应用自带自定义信任库，直连本可成功，回退透传后交由应用自身校验。
   客户端未收到任何握手消息就断开视为正常取消，不计失败；连接停滞超时（`SocketTimeoutException`）同样不误标——保守不误伤可解密主机，真实拒绝总会以 alert / 断连形态再现。两类判定的分界由 `AppGateMitmFailureCache.isRejection` 纯函数承担（有单测覆盖），客户端腿与上游腿共用。失败形态会写入一条 `TLS` 抓包记录说明原因。
2. **非 HTTP/1.1 流量**：WebSocket（`Upgrade: websocket`，101 响应后转为双向帧）、gRPC、QUIC 等无法按 HTTP/1.x 解析。当前实现对这类升级连接会在 101 之后解析失败并中断，因此**建议把这类域名排除在白名单外**（保持原始透传）。后续若要支持，需要在收到 101 后切换为纯字节中继。
3. **HTTP/2 客户端**：若客户端在 ClientHello 中只提供 h2 且不接受回退，会因为服务端未选 h2 而失败；主流客户端都保留 http/1.1，实际影响有限。
4. **QUIC 自动屏蔽（解密开启时）**：HTTP/3 走 UDP 443、不经 TCP 代理——不屏蔽的话，QUIC 竞速成功的应用永远不产生明文（也不留 TLS 拒绝记录，看似「什么都没发生」）。解密开关开启时，Forwarder 对 UDP 443 回 ICMPv4 端口不可达，应用按协议回退 TCP/TLS 进入可解密链路，抓包页留下一条「QUIC 已屏蔽」说明记录；关闭解密即时恢复放行。代价：解密开启期间应用失去 HTTP/3。
5. **IPv6 自动引导**：VPN 此前只注册 IPv4 路由，双栈网络（蜂窝普遍 IPv6 优先）上应用直接走 IPv6——包根本不进 TUN，抓包/分应用控制/解密全部被绕过且无记录。现在底层网络有 IPv4 时把 `::/1 + 8000::/1` 一并路由进 TUN，对 IPv6 TCP/UDP 回 ICMPv6 不可达，应用立即回退 IPv4 进入可抓包链路；IPv6-only 网络不注册 IPv6 路由（避免断网），启动状态会提示「IPv6 流量可能绕过抓包与解密」。
6. **正文截取上限**：单条消息最多保留 64 KiB 用于展示，超出部分标记 `truncated`，但转发不受影响；明文块导出到 UI 再限 32K 字符（列表补发 recent(100) 时的首帧性能保护），两处超限都以尾部标记说明。
7. **名单容量**：域名白名单上限 64 条、目标应用上限 128 个（`AppGateMitmConfig` 写入时静默截断），超出部分不生效。
8. **旧版导出路径**：API < 29 无 MediaStore.Downloads——有存储权限时写公共 `Download/APPGate/`，无权限时退到应用外部专属目录（`Android/data/<pkg>/files/Download/APPGate/`，文件管理器可访问但位置较深）。
9. **明文内容的敏感性**：解密后的头部与正文进入内存与抓包列表，仅建议在调试场景开启，用完即关。驻留上界：抓包环形缓冲 500 条 × 明文导出上限 32K 字符 ≈ 最坏 32MB 内存（典型远小于此），属调试场景可接受的取舍；「抓包」「明文」两个 tab 共享同一批记录对象引用（广播流只解析一次），并不同时翻倍。
10. **未真机回归项**（本轮验证止于模拟层：单测 / 静态检查 / APK 构建）：MediaStore 导出的文件管理器可见性、KeyChain 安装意图在各 ROM 的行为（部分 ROM 要求先设锁屏凭据）、按应用解密端到端、API < 29 导出路径、无 SNI 直连 IP 终结、ICMPv6 引导与 QUIC 屏蔽在真机上的回退速度（依赖应用自身的 Happy Eyeballs 实现），均需真机走一遍（见 §3 使用流程）。

## 5. 验证

- 单元测试：`android/app/src/test/java/io/github/xiaodouzi/fr/native/appgate/`
  - `AppGateTlsPeekTest`：单 record / 分片 record 的 SNI 解析、非 TLS 与截断报文的回推不变量、主机名校验；
  - `AppGateHttpStreamTest`：请求转发、chunked 响应、重复 Content-Length 拒绝、204 + close 结束、明文块组装 `toPlainText`（分区结构 / 正文截断标记 / 导出限长标记）；
  - `AppGateMitmConfigTest`：命中判定（禁用 / 精确与通配域名 / 无 SNI 按应用命中 / 未知应用透传）与包名规范化；
  - `AppGateMitmFailureCacheTest`：失败键标记与按应用隔离、主机大小写归一、容量淘汰与 LRU 刷新、复位；拒绝判定纯函数 `isRejection`（SSL alert 恒拒绝 / 不回 alert 的 IOException 仅在服务端已发出握手消息后拒绝 / 未发字节的取消与停滞超时不误标 / 无关异常永不拒绝）。
  - `AppGateLocalProxyEndToEndTest`：本地代理上游链路端到端回归（纯 JVM 真实 socket + 真实 TLS）。锁死三件事：80 端口明文 HTTP 必须真实转发到源站并截取双向明文；443 端口必须「服务端 TLS（SNI 窥探）→ 直连源站 → 客户端 TLS」双端终结成功；窥探回推的 ClientHello 必须作为前缀直写泵（PushbackInputStream 回推读会与底层阻塞读合并，曾导致 TLS 桥三方死锁）。上游 TLS 源站的叶子证书由被测 CA 签发、并装进 JVM 默认 SSLContext 信任库，整条链不绕过任何校验。这条测试是「误发 CONNECT 导致明文功能整体不可用」的回归锁：旧实现下两用例必挂（握手前就 4xx 失败）。
  - `AppGateTunGuardTest`：TUN 层流量引导（反馈第 5 轮新增）。锁死 IPv6 头解析（TCP/UDP 端口与地址、非 TCP/UDP 与截断包不解析）、回包判定（全局单播回不可达、链路本地/多播静默）、QUIC 屏蔽判定（仅解密开启且 443）、ICMPv6 不可达构造（源/目的互换、引用原包 ≤1280、伪首部校验和有效——错校验和的回包会被内核静默丢弃，回退就失效）。
- Dart 侧（`flutter test test/lab/appgate_plaintext_test.dart`）：明文块分区解析、CRLF 归一、两类截断标记剥离、残缺行跳过、JSON 美化与失败兜底、二进制正文识别。
- 运行方式（本机需 JDK 21）：

```bash
cd android && JAVA_HOME=<jdk21> ./gradlew :app:testDebugUnitTest \
  --tests "io.github.xiaodouzi.fr.native.appgate.*" --no-parallel -x lint
```

> 注：本仓库 `gradle.properties` 开启了 `org.gradle.parallel=true`，与 Flutter 的 included build 组合时偶发 composite 构建死锁（卡在 `DefaultBuildControllers.awaitCompletion`）。命令行验证统一加 `--no-parallel`。

## 6. 安全设计要点

- Root CA 私钥仅以 PKCS#12 形式保存在应用私有目录，不导出；导出接口只输出 PEM 公钥证书。
- 解密默认关闭，且必须显式配置命中条件（域名白名单和 / 或目标应用）；两个集合都为空时，解密不命中任何流量。
- 按应用解密的判定依赖连接的 uid 归属（ConnectivityManager），uid 解析失败的连接按透传处理，不会误伤未知应用。
- 叶子证书按 SNI 动态签发，有效期 397 天（受浏览器/系统对服务器证书上限约束），缓存上限 64 个主机名。
- 本地代理只监听 `127.0.0.1`，且协议要求先写入 5 元组握手头，设备上其他应用无法借它做通用代理。
