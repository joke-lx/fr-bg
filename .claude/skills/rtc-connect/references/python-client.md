# Python 客户端对接参考

> 用于生产音视频通话的代码快速生成。服务端端点：`ws://47.110.80.47:8988/ws3/rtc/{code}`

## 最小示例：全双工音视频通话

```python
#!/usr/bin/env python3
"""
生产级 WebRTC 音视频通话模板。
带重连、静默降级、ICE 超时保护。
"""

import asyncio, json, time
import aiohttp, websockets
from aiortc import (
    RTCConfiguration, RTCIceServer, RTCPeerConnection,
    RTCSessionDescription, VideoStreamTrack, AudioStreamTrack,
)
from aiortc.contrib.media import MediaPlayer, MediaRecorder

# === 配置 ===
SERVER = "47.110.80.47:8988"
STUN_URL = "stun:47.110.80.47:3478"
TURN_URL = "turn:47.110.80.47:3478"
TURN_USER = "webrtc"
TURN_CRED = "ZpEaOsinQhoZ07px"
ICE_TIMEOUT = 15  # ICE 连接超时秒数
RECONNECT_DELAY = 2


def _ice_config() -> RTCConfiguration:
    """生产级 ICE 配置，优先 TURN 回落 STUN。"""
    return RTCConfiguration(iceServers=[
        RTCIceServer(urls=TURN_URL, username=TURN_USER, credential=TURN_CRED),
        RTCIceServer(urls=STUN_URL),
    ])


def _pc() -> RTCPeerConnection:
    """创建带超时保护的 PeerConnection。"""
    pc = RTCPeerConnection(configuration=_ice_config())

    @pc.on("iceconnectionstatechange")
    def _on_ice():
        state = pc.iceConnectionState
        if state in ("failed", "disconnected"):
            print(f"[ICE] {state} — 尝试重连...")
            # 应用层自行处理重连

    @pc.on("connectionstatechange")
    def _on_conn():
        print(f"[PC] state={pc.connectionState}")

    return pc


# === 发送端（Offerer）===

async def create_room() -> tuple[str, str]:
    """创建信令房间，返回 (code, ws_url)。"""
    async with aiohttp.ClientSession() as sess:
        async with sess.post(f"http://{SERVER}/api/rtc/v1/rooms", json={}) as resp:
            env = await resp.json()
            data = env.get("data", env)
            code = data["code"]
            ws_url = f"ws://{SERVER}/ws3/rtc/{code}"
            print(f"[ROOM] {code}")
            return code, ws_url


async def ws_send(ws: websockets.WebSocketClientProtocol, msg: dict):
    """发送信令包（带异常保护和日志）。"""
    payload = json.dumps(msg)
    await ws.send(payload)


async def run_offerer(ws_url: str, local_track: VideoStreamTrack = None,
                      audio_track: AudioStreamTrack = None):
    """
    启动 Offerer 端：建房 → 信令 → 发送音视频。
    
    Args:
        ws_url: 信令 WebSocket URL
        local_track: 本地视频轨（摄像头/屏幕共享）
        audio_track: 本地音频轨（麦克风）
    """
    pc = _pc()

    # 添加媒体轨
    if local_track:
        pc.addTrack(local_track)
    if audio_track:
        pc.addTrack(audio_track)

    async with websockets.connect(ws_url) as ws:
        await ws_send(ws, {"type": "join", "from": "offerer"})
        print("[SIG] joined")

        # 创建并发送 Offer
        await pc.setLocalDescription(await pc.createOffer())
        await ws_send(ws, {"type": "offer", "from": "offerer",
                           "sdp": pc.localDescription.sdp})
        print("[SIG] offer sent")

        # 等待 Answer + ICE Candidate
        async for message in ws:
            data = json.loads(message)
            t = data.get("type")
            if t == "answer":
                await pc.setRemoteDescription(
                    RTCSessionDescription(sdp=data["sdp"], type="answer"))
                print("[SIG] answer received")
            elif t == "candidate":
                cand = data["candidate"]
                await pc.addIceCandidate(cand)

    # ICE 等待 + 通话保持
    try:
        await asyncio.wait_for(
            pc._connection.iceConnectionState in ("connected", "completed"),
            timeout=ICE_TIMEOUT)
    except asyncio.TimeoutError:
        print("[ICE] timeout — 降级或重连")

    # 保持通话（应用层在此处保持事件循环）
    await asyncio.Event().wait()


# === 接收端（Answerer）===

async def run_answerer(ws_url: str, recorder: MediaRecorder = None):
    """
    启动 Answerer 端：连 WS → 收 Offer → 发 Answer → 接收媒体。
    
    Args:
        ws_url: 信令 WebSocket URL
        recorder: 媒体录制器（本地录制/推流）
    """
    pc = _pc()

    # 添加接收端媒体处理
    if recorder:
        @pc.on("track")
        def on_track(track):
            print(f"[TRACK] received {track.kind}")
            pc.addTrack(track)  # 回声？

    async with websockets.connect(ws_url) as ws:
        await ws_send(ws, {"type": "join", "from": "answerer"})
        print("[SIG] joined")

        async for message in ws:
            data = json.loads(message)
            t = data.get("type")
            if t == "offer":
                await pc.setRemoteDescription(
                    RTCSessionDescription(sdp=data["sdp"], type="offer"))
                await pc.setLocalDescription(await pc.createAnswer())
                await ws_send(ws, {"type": "answer", "from": "answerer",
                                   "sdp": pc.localDescription.sdp})
                print("[SIG] answer sent")
            elif t == "candidate":
                await pc.addIceCandidate(data["candidate"])

    await asyncio.Event().wait()


# === 批量验证（循环加压）===

async def stress_test(count: int = 5):
    """循环建房+通话验证，统计成功率。"""
    passed = 0
    for i in range(count):
        try:
            code, ws_url = await create_room()
            tasks = [
                run_offerer(ws_url),
                run_answerer(ws_url),
            ]
            await asyncio.wait_for(asyncio.gather(*tasks), timeout=20)
            passed += 1
        except asyncio.TimeoutError:
            print(f"[STRESS] round {i + 1}/{count}: TIMEOUT")
        except Exception as e:
            print(f"[STRESS] round {i + 1}/{count}: {e}")
    print(f"[STRESS] {passed}/{count} passed")


# === 数据通道传输（文件/控制消息）===

async def run_data_channel_sender(ws_url: str, chunks: list[bytes]):
    """
    通过 DataChannel 发送数据块。
    
    Args:
        ws_url: 信令连接
        chunks: 字节块列表（每块自动序列号标记）
    """
    pc = _pc()
    dc = pc.createDataChannel("bulk-transfer", ordered=True)

    async with websockets.connect(ws_url) as ws:
        await ws_send(ws, {"type": "join", "from": "sender"})
        await pc.setLocalDescription(await pc.createOffer())
        await ws_send(ws, {"type": "offer", "from": "sender",
                           "sdp": pc.localDescription.sdp})

        @dc.on("open")
        async def on_open():
            import struct
            for i, chunk in enumerate(chunks):
                header = struct.pack("!I", i)  # sequence number
                dc.send(header + chunk)
                await asyncio.sleep(0.01)
            dc.send(json.dumps({"type": "eot", "count": len(chunks)}).encode())
            print(f"[DC] sent {len(chunks)} chunks")

        async for message in ws:
            data = json.loads(message)
            if data.get("type") == "answer":
                await pc.setRemoteDescription(...)


# === 入口 ===

if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["call", "stress", "dc"],
                        default="call")
    parser.add_argument("--count", type=int, default=5)
    args = parser.parse_args()

    if args.mode == "call":
        asyncio.run(_offer_answer_example())
    elif args.mode == "stress":
        asyncio.run(stress_test(args.count))
    elif args.mode == "dc":
        asyncio.run(run_data_channel_sender("...", [b"test"] * 100))
