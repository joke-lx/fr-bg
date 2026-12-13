# 架构参考（具体）

## 文件清单

```
api/rtc/v1/rtc.go                    80 行  DTO：IceServer, CreateRoomReq/Res, GetRoomReq/Res, 等
internal/rtc/v1/service.go          101 行  RoomManager 单例 + CRUD + ICE 配置 -> JSON
internal/rtc/v1/room.go             121 行  Room/Peer/SignalingMessage 类型 + 线程安全操作
internal/rtc/v1/signaling.go        168 行  WS 升级 + 信令转发 + 心跳 + 错误处理
internal/rtc/v1/room_test.go         94 行  8 个单元测试
internal/rtc/v1/signaling_test.go    68 行  4 个中继测试
internal/rtc/v1/integration_test.go  55 行  4 个集成测试
internal/controller/rtc/v1/rtc.go    53 行  HTTP 控制器
internal/cmd/cmd.go                  路由注册（+ CORS + HTTPS）
```

## API 端点

| Method | Path | 用途 | 响应 |
|--------|------|------|------|
| POST | `/api/rtc/v1/rooms` | 创建房间 | `{code, ice_servers[], expires_at}` |
| GET | `/api/rtc/v1/rooms/{code}` | 查询 | `{code, peer_count, created_at, expires_at}` |
| DELETE | `/api/rtc/v1/rooms/{code}` | 删除 | 200/204 |
| GET | `/api/rtc/v1/rooms` | 列表 | `{count, rooms[]}` |
| GET | `/ws3/rtc/{code}` | WS 信令 | — |

Room code 格式：8 位大写字母数字（A-Z + 2-9，排除 0/O/1/I/l）。

## 信令 JSON 协议

### 所有类型

```json
// 客户端→服务器
{"type":"join",       "from":"peer-A"}                    // 必须第一个发
{"type":"offer",      "from":"peer-A", "to":"peer-B", "sdp":"v=0..."}
{"type":"answer",     "from":"peer-B", "to":"peer-A", "sdp":"v=0..."}
{"type":"candidate",  "from":"peer-A", "to":"peer-B",
  "candidate":{"candidate":"...", "sdpMid":"0", "sdpMLineIndex":0}}

// 服务器→客户端
{"type":"peer_joined", "from":"peer-B"}                   // 通知新加入者
{"type":"peer_left",   "from":"peer-B"}                   // 通知离开者
{"type":"error",       "from":"server", "reason":"room_full"}
```

### 时序

```
POST /api/rtc/v1/rooms → {code, ice_servers}
        │
  ┌─────┴─────┐
  │  Peer A   │           │  Peer B   │
  │ (offerer) │           │ (answerer)│
  └─────┬─────┘           └─────┬─────┘
        │                       │
        │── WS connect ────────→│
        │── {"type":"join"} ───→│
        │←─ peer_joined ────────│
        │                       │── WS connect →
        │                       │── {"type":"join"} →
        │←─ peer_joined ───────│ (server 广播)
        │                       │
        │── {"type":"offer"} ──→│
        │                       │── setRemote →
        │                       │── createAnswer →
        │←─ {"type":"answer"} ──│
        │                       │
        │── candidate 交换 ─────│
        │                       │
        │←── ICE connected ────→│
        │  (P2P 媒体/DataChannel 直连，不经过服务器)
```

## 错误处理

| 场景 | HTTP 码 | WS close | 日志 | 客户端动作 |
|------|---------|----------|------|-----------|
| join 超时 (5s 无消息) | — | 4400 | INFO | 重连 |
| 房间不存在 | 404 | — | INFO | 换 code |
| 房间满 | 423 | — | INFO | 等待或新建 |
| 非法 JSON | — | — | WARN | 自查客户端 |
| 目标 peer 不存在 | — | — | 单播 error | 提示对方已离开 |
| 重复 join | — | — | WARN | 忽略 |
| WS 断开 | — | — | INFO | 自动重连 |
| 服务重启 | — | 1001 | ERROR | 重建房间 |

## ICE 配置

```json
[
  {"urls": "stun:47.110.80.47:3478"},
  {"urls": "turn:47.110.80.47:3478", "username": "webrtc", "credential": "ZpEaOsinQhoZ07px"}
]
```

当前使用长期凭据机制。v 1.1 计划换成 HMAC 短期签发。

## Server 代码核心逻辑

`internal/rtc/v1/signaling.go` 中的 `HandleWS` 函数执行以下流程：

1. **WS upgrade 前检查**：房间存在？未满？
2. **WS upgrade**：`rtcupgrader.Upgrade(r.Response.Writer, r.Request, nil)`
3. **5s welcome timeout**：首条消息必须是 `{"type":"join","from":"..."}`，否则 close 4400
4. **AddPeer**：注册到房间，绑定 conn
5. **广播 peer_joined**：通知房间里其他 peer
6. **Reader goroutine**：循环读取信令消息，`from → to` 路由
   - `to=""` → 广播（排除发送方）
   - `to!=""` → 单播给指定 peer（不存在时回 error）
   - `type="join"`、非法 JSON → 静默丢弃 + WARN
7. **连接断开**：RemovePeer → 广播 peer_left → 空房间立即回收
