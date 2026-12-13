---
name: rtc-connect
description: RTC/v1 信令服务器项目架构参考。当用户想了解 rtc/v1 信令服务的 API、部署架构、端口配置、文件组织、工作流、部署方式时使用。包含 Python 客户端对接示例。
---

# rtc-connect: RTC/v1 Signaling Server Reference

## 项目定位

GoFrame v2 项目中新增的 `rtc/v1` 信令模块，与 `relay-v3` 并列运行。**纯信令中继**（不解析 SDP、不做媒体协商），为 WebRTC PeerConnection 提供 SDP/ICE 交换通道。走同容器同端口（8988），路由前缀隔离。

**关键技术栈：** GoFrame v2, gorilla/websocket, coturn (STUN/TURN), aiortc (测试验证)

## 成功标准（已验证）

- Go 单元测试 16/16 PASS
- CI/CD: GitHub Actions → 47 服务器自动部署
- E2E: DataChannel ping/pong PASS
- 数据传输: 300×64KB @ 30fps, 零丢包, RTT avg 8.5ms

---

## 快速开始

### 1. 读取架构参考

查看 `references/architecture.md` 了解文件组织、数据流、端口映射。

### 2. 运行验证

```bash
# 本地 Python 端到端验证（需服务已部署）
cd .tool/rtc-verifier
venv\Scripts\python verify.py --server 47.110.80.47:8988

# 数据传输测试（64KB × 30fps × 10s）
venv\Scripts\python verify.py --server 47.110.80.47:8988 --data-test
```

### 3. 对接客户端

查看 `references/python-client.md` 获取 Python 对接示例。

---

## 项目文件树

```
api/rtc/v1/rtc.go                     HTTP DTO 定义
internal/rtc/v1/service.go           RoomManager 单例 + ICE 配置
internal/rtc/v1/room.go              Room/Peer 模型 + 线程安全
internal/rtc/v1/signaling.go         WS 信令转发 Handler
internal/rtc/v1/room_test.go         Room 模型测试
internal/rtc/v1/signaling_test.go    中继逻辑测试
internal/rtc/v1/integration_test.go  集成测试
internal/controller/rtc/v1/rtc.go    HTTP 控制器
internal/cmd/cmd.go                  路由注册

.tool/rtc-verifier/verify.py         Python 端到端验证脚本
.tool/rtc-verifier/requirements.txt  Python 依赖
.tool/coturn-config/turnserver.conf  TURN 服务器配置模板

.claude/skills/rtc-connect/SKILL.md                      本 skill（架构总览）
.claude/skills/rtc-connect/references/architecture.md    架构参考
.claude/skills/rtc-connect/references/deployment.md      部署参考
.claude/skills/rtc-connect/references/python-client.md   Python 客户端模板
.claude/skills/rtc-connect/references/rtc-call.html      HTML 视频通话 MVP（单文件分享）

docs/superpowers/specs/2026-07-27-rtc-signaling-design.md  设计文档
docs/superpowers/plans/2026-07-27-rtc-signaling.md         实施计划
```

## API 端点

| Method | Path | 用途 | 响应 |
|--------|------|------|------|
| POST | `/api/rtc/v1/rooms` | 创建信令房间 | `{code, ice_servers[], expires_at}` |
| GET | `/api/rtc/v1/rooms/{code}` | 查询房间 | `{code, peer_count, created_at, expires_at}` |
| DELETE | `/api/rtc/v1/rooms/{code}` | 删除房间 | 200/204 |
| GET | `/api/rtc/v1/rooms` | 房间列表 | `{count, rooms[]}` |
| GET | `/ws3/rtc/{code}` | 信令 WS 升级 | WebSocket |

> 所有 `code` 字段为 8 位字母数字（大写 A-Z + 2-9，排除 0/O/1/I/l），见 `room.go:generateCode()`

## 信令 JSON 协议

```json
{"type":"join|offer|answer|candidate|leave|bye|error|peer_joined|peer_left", "from":"peer-A", "to":"peer-B", "sdp":"...", "candidate":{...}, "reason":"..."}
```

**Wire 模式：** 服务器只做 `from → to` 路由。`to` 为空时广播给除发送方外所有 peer。`to` 不存在时发送 `error:peer_not_found`。

## WS Close Codes

| Code | 场景 |
|------|------|
| 4400 | join 超时 (5s) |
| 4404 | 房间不存在（HTTP 层面） |
| 4409 | 房间满（HTTP 层面） |

## ICE 服务器

```json
[
  {"urls": "stun:47.110.80.47:3478"},
  {"urls": "turn:47.110.80.47:3478", "username": "webrtc", "credential": "ZpEaOsinQhoZ07px"}
]
```

TURN 使用长期凭据机制（v1 静态；v1.1 计划 HMAC 短期签发）。

## 端口映射（47.110.80.47）

| 主机端口 | 容器 | 服务 | 协议 | 备注 |
|---------|------|------|------|------|
| 22 | — | SSH | TCP | root 登录 |
| 80 | ve_app | Nginx/WEB | TCP | 业务入口 |
| 81 | rt_app | 另一服务 | TCP | |
| 3306 | mysql-test | MySQL | TCP | |
| 3478 | coturn | STUN+TURN | TCP+UDP | WebRTC ICE |
| 5432 | postgres-db | PostgreSQL | TCP | |
| 8080 | gost | gost 隧道 | TCP | 主机进程 |
| 8443 | gost | gost TLS | TCP | 主机进程 |
| 8988 | file-server | GoFrame API | TCP | rtc/v1 + relay-v3 |

> coturn 用 `network_mode: host`，49152-65535/udp relay 段直接在主机侧绑定（不开 -p 映射，防 iptables OOM）。

## 部署模型

```
本地 git push → GitHub Actions (deploy.yml) → docker build → scp → 47 服务器 docker load → docker run
```

**触发器：** push to `main` branch。CI/CD 在 `.github/workflows/deploy.yml`。

**容器启动参数（历史值）：**
```bash
docker run -d --name file-server --restart unless-stopped \
  -p 8988:8080 \
  -v /opt/file-server-storage:/app/storage \
  file-server:latest
```

<div class="page-break"></div>

## 开发工作流

### 设计 → 实现 → 部署 → 验证

```
┌──────────┐    ┌──────────┐    ┌──────────┐    ┌──────────┐
│ Brainstorm│───▶│ Writing  │───▶│ Subagent │───▶│  CI/CD   │
│ + Spec   │    │  Plan    │    │  Driven  │    │  Deploy  │
└──────────┘    └──────────┘    └──────────┘    └──────────┘
     │                               │                │
     ▼                               ▼                ▼
  spec/文档                     代码 + 测试         自动部署
```

### 关键实践

1. **Subagent-Driven Development：** 每个 task 独立 subagent → task 间 review + commit → 问题隔离
2. **先 Spec 后 Code：** 5 节设计（架构/组件/数据流/错误处理/测试）→ 用户逐节确认 → 写 spec → 实施
3. **Review Gate：** 每个 task 的 reviewer（spec+quality）→ fix loop（≤5 轮）→ breaker 机制
4. **平行子任务：** 独立 task（如 Go 测试 + Python 脚本）可并行 dispatch

## 反思总结

### 成功根因

| 因素 | 说明 |
|------|------|
| 设计与实施分离 | Spec 先经用户确认，减少后期返工 |
| 逐级 review | Task review → whole-branch review，问题早发现 |
| Subagent 隔离 | 每个 task 独立 agent，错误不串扰 |
| Python + Go 双验证 | Go 测单元，Python 测端到端，覆盖不同层次 |
| CI/CD 自动化 | GitHub Actions push → deploy，部署零人工 |

### 关键坑点（本次修复）

| 坑 | 后果 | 修复 |
|----|------|------|
| `.gitignore` 拦截 `*_test.go` | 测试文件无法 git add | 加 `!internal/rtc/v1/**/*_test.go` |
| 非 join 首包误发 4400 close | 违反 spec "静默丢弃" | 改为 WARN + retry read |
| Python aiortc ICE 配置格式 | `dict` 传给 RTCPeerConnection 报错 | 改用 `RTCConfiguration(iceServers=[RTCIceServer(...)])` |

### 参考资料

- [WebRTC 信令模式 — MDN](https://developer.mozilla.org/en-US/docs/Web/API/WebRTC_API/Signaling_and_video_calling)
- [coturn 官方 Docker](https://github.com/coturn/coturn)
- [aiortc 文档](https://aiortc.readthedocs.io/)
- [GoFrame v2 WebSocket](.claude/skills/goframe-v2/references/WEB服务开发/高级特性/WebSocket服务.md)
- [relay-v3 SKILL](.claude/skills/relay-v3-server/SKILL.md)
- [HTML 客户端参考](references/rtc-call.html) — 可分享的单文件 WebRTC 视频通话页面

### Ref 索引

| ref | 何时读取 | 路径 |
|-----|---------|------|
| 架构参考 | 信令协议 / 数据流 / 文件组织 / 端点清单 | `references/architecture.md` |
| 部署参考 | coturn 原始 compose / 安全组 / 端口映射 / 完整命令 | `references/deployment.md` |
| Python 客户端 | 生产级音视频通话 / 批量加压 / DataChannel 文件传输模板 | `references/python-client.md` |
| HTML 客户端 | 浏览器端视频通话 MVP — 单文件，直接分享 | `references/rtc-call.html` |
