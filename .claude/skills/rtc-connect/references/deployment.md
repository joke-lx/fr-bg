# 部署参考（具体操作）

## 生产环境：47.110.80.47

### Docker 容器一览

| 容器        | 镜像                 | 主机端口            | 状态 | 备注                             |
| ----------- | -------------------- | ------------------- | ---- | -------------------------------- |
| file-server | file-server:latest   | 8988→8080          | 运行 | GoFrame API（rtc/v1 + relay-v3） |
| coturn      | coturn/coturn:latest | host 3478 (UDP+TCP) | 运行 | STUN+TURN，network_mode: host    |
| postgres-db | postgres:17-alpine   | 5432                | 运行 |                                  |
| mysql-test  | mysql:8              | 3306                | 运行 |                                  |
| ve_app      | ve:latest            | 80                  | 运行 | 业务 Nginx                       |
| rt_app      | rt:latest            | 81                  | 运行 |                                  |
| gost-access | gost-gost            | —                  | 运行 | 隧道                             |
| gost-tunnel | gost-gost-tunnel     | —                  | 运行 | 隧道                             |

---

## coturn 部署（完整流程）

### docker-compose.yml（`~/sql-harness/coturn/`）

```yaml
services:
  coturn:
    image: coturn/coturn:latest
    container_name: coturn
    restart: unless-stopped
    network_mode: host           # 直接绑定主机端口，49152-65535 UDP 段不开 -p
    volumes:
      - ./turnserver.conf:/etc/turnserver.conf:ro
      - ./data:/var/lib/coturn
    command: ["-c", "/etc/turnserver.conf"]
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
```

> **为什么用 host 网络？** coturn 的 relay UDP 段（49152-65535 = ~16k 端口）如果用 docker `-p` 映射，Docker 会创建 ~16k 条 iptables DNAT 规则，导致小规格 ECS OOM。host 网络直接用主机接口绑定，零 iptables 开销。

### turnserver.conf

```ini
realm=turn.zhlx.dev
listening-ip=0.0.0.0
external-ip=47.110.80.47        # Aliyun ECS 内网 IP → 外网 IP 映射
listening-port=3478

user=webrtc:ZpEaOsinQhoZ07px     # 用 https://www.uuidgenerator.net/ 生成随机密码
lt-cred-mech                      # 长期凭据机制（v1.1 换成 HMAC 短期签发）

min-port=49152
max-port=65535

fingerprint
no-cli
no-tls
no-dtls

log-file=stdout
simple-log
```

### 部署命令

```bash
# 首次部署
mkdir -p ~/sql-harness/coturn/data
# 将 docker-compose.yml + turnserver.conf 传到服务器
# 编辑 turnserver.conf 中的 user/credential

docker compose -f ~/sql-harness/coturn/docker-compose.yml up -d

# 检查状态
docker logs coturn --tail 20

# 验证 STUN（从服务器内部）
docker exec coturn turnutils_uclient -y -u webrtc -w ZpEaOsinQhoZ07px 47.110.80.47 3478

# 预期输出（关键行）：
#   allocate response received
#   IPv4. Received relay addr: 47.110.80.47:55XXX

# 重新部署（换配置后）
docker compose -f ~/sql-harness/coturn/docker-compose.yml down
docker compose -f ~/sql-harness/coturn/docker-compose.yml up -d
```

### 安全组规则（阿里云 ECS 控制台）

| 方向   | 协议 | 端口范围    | 授权对象  | 用途                  |
| ------ | ---- | ----------- | --------- | --------------------- |
| 入方向 | UDP  | 3478/3478   | 0.0.0.0/0 | STUN + TURN 主端口    |
| 入方向 | TCP  | 3478/3478   | 0.0.0.0/0 | TURN 回落 TCP（备用） |
| 入方向 | UDP  | 49152/65535 | 0.0.0.0/0 | TURN relay 端口段     |

> ⚠️ `0.0.0.0/0` 意味着全球 IP 都能连你 TURN。密码 `ZpEaOsinQhoZ07px` 是唯一防护。生产环境建议加安全组白名单或改用 HMAC 短期凭据。

### 从本地验证 coturn 连通性

```python
# STUN Binding Request（本地任意机器）
python -c "
import socket, struct, os
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.settimeout(5)
tid = os.urandom(12)
magic = struct.pack('!I', 0x2112A442)
header = struct.pack('!HH', 0x0001, 0) + magic + tid
sock.sendto(header, ('47.110.80.47', 3478))
data, addr = sock.recvfrom(1024)
rtype = struct.unpack('!HH', data[:4])[0]
print('STUN:', 'OK' if rtype == 0x0101 else 'FAIL')
"
```

---

## file-server 部署

### Docker 启动命令

```bash
docker run -d --name file-server --restart unless-stopped \
  -p 8988:8080 \
  -p 8991:8991 \
  -v /opt/file-server-storage:/app/storage \
  file-server:latest
```

参数说明：

- `8988:8080` — HTTP（GoFrame API，含 rtc/v1 + relay-v3）
- `8991:8991` — HTTPS（自签名证书，用于 getUserMedia）
- `/opt/file-server-storage` — 持久化存储目录

### CI/CD 自动部署

GitHub Actions 工作流：`.github/workflows/deploy.yml`

```yaml
on:
  push:
    branches: [main]
```

流程：`docker build` → `docker save | gzip` → `scp app.tar.gz` → `ssh: docker load && docker stop/rm/run`

> 不依赖任何 registry，ssh-action + scp-action 直接传递 tar.gz 镜像。

### HTTPS 证书

自签名证书位于 `manifest/cert/`，有效期 365 天。

```bash
# 自己生成（可选）
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout manifest/cert/server.key \
  -out manifest/cert/server.crt \
  -subj "//CN=47.110.80.47\C=CN" \
  -addext "subjectAltName=IP:47.110.80.47,DNS:localhost"
```

---

## 端口总表

| 主机端口 | 容器/进程   | 服务        | 协议    | 说明            |
| -------- | ----------- | ----------- | ------- | --------------- |
| 22       | —          | SSH         | TCP     |                 |
| 80       | ve_app      | 业务入口    | TCP     |                 |
| 81       | rt_app      | 业务入口    | TCP     |                 |
| 3306     | mysql-test  | MySQL       | TCP     |                 |
| 3478     | coturn      | STUN+TURN   | TCP+UDP | WebRTC ICE      |
| 5432     | postgres-db | PostgreSQL  | TCP     |                 |
| 8080     | gost        | 隧道        | TCP     | 主机进程        |
| 8443     | gost        | 隧道 TLS    | TCP     | 主机进程        |
| 8988     | file-server | GoFrame API | TCP     | HTTP            |
| 8991     | file-server | GoFrame TLS | TCP     | HTTPS（自签名） |

---

## 常见操作（速查）

```bash
# 查看应用日志
docker logs file-server --tail 50
docker logs file-server --tail 50 2>&1 | grep rtc

# 重启
docker restart file-server

# 查看容器环境变量
docker inspect file-server --format '{{range .Config.Env}}{{println .}}{{end}}'

# 进入容器
docker exec -it file-server sh

# 远程 curl（从服务器本地测试）
docker exec file-server curl -s localhost:8080/api/rtc/v1/rooms -X POST -H "Content-Type: application/json" -d "{}"
```
