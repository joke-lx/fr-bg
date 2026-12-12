package io.github.xiaodouzi.fr.native.appgate

import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * TUN 层流量引导策略（反馈第 5 轮「真机仍然抓不到明文」的两大盲区根治）。
 *
 * 此前两条链路完全绕开本地代理，解密开关形同虚设：
 *
 * 1. **IPv6 直连**：VPN 只注册了 IPv4 路由（0.0.0.0/1 + 128.0.0.0/1），双栈网络
 *    （蜂窝网络普遍 IPv6 优先）上应用直接走 IPv6——包根本不进 TUN，抓包、分应用
 *    控制、明文解密全部失效，且没有任何记录可解释。现在底层网络有 IPv4 时把
 *    `::/1 + 8000::/1` 也路由进 TUN，对 TCP/UDP 回 ICMPv6 不可达，应用立即回退
 *    IPv4（Happy Eyeballs / 逐地址重试），流量进入可解密的 IPv4 链路。
 *    底层网络无 IPv4（IPv6-only）时不注册 IPv6 路由，避免断网——此时 IPv6 流量
 *    仍会绕过抓包，Service 启动状态里明确提示。
 *
 * 2. **QUIC（UDP 443）**：HTTP/3 流量走 UDP，不经 TCP 代理，解密永远看不到；
 *    即使 CA 受信任，QUIC 竞速成功的应用也不会产生任何明文或 TLS 拒绝记录。
 *    解密开关开启时屏蔽 UDP 443（回 ICMPv4 端口不可达），应用按协议回退到
 *    可解密的 TCP/TLS；开关关闭后即时恢复放行（逐包判定）。
 *
 * 解析与构造都是纯 JVM 函数，便于单测；转发判定见 [AppGateForwarder]。
 */
object AppGateTunGuard {

    const val PROTO_TCP = 6
    const val PROTO_UDP = 17
    const val PROTO_ICMPV6 = 58

    /** IPv6 固定头长度。 */
    const val IPV6_HEADER_BYTES = 40

    /** ICMPv6 报文内引用的原始包前缀上限：RFC 4443 建议整包 ≤ 1280。 */
    private const val ICMPV6_MAX_TOTAL = 1280

    /** IPv6 包头摘要：转发判定需要的最小字段。 */
    data class Ipv6Meta(
        val nextHeader: Int,
        val srcIp: String,
        val dstIp: String,
        val srcPort: Int,
        val dstPort: Int,
    )

    /** 是否为 IPv6 包（TUN 读到的原始包）。 */
    fun isIpv6(packet: ByteArray): Boolean =
        packet.size >= IPV6_HEADER_BYTES && (packet[0].toInt() shr 4) == 6

    /**
     * 解析 IPv6 固定头 + TCP/UDP 首部；非 IPv6、截断或扩展头（分片等）返回 null，
     * 调用方按「静默丢弃」处理——引导策略只针对最典型的 TCP/UDP 明文链路。
     */
    fun parseIpv6Header(packet: ByteArray): Ipv6Meta? {
        if (!isIpv6(packet)) return null
        val nextHeader = packet[6].toInt() and 0xFF
        if (nextHeader != PROTO_TCP && nextHeader != PROTO_UDP) return null
        val src = address(packet, 8) ?: return null
        val dst = address(packet, 24) ?: return null
        if (packet.size < IPV6_HEADER_BYTES + 4) return null
        val srcPort = u16(packet, IPV6_HEADER_BYTES)
        val dstPort = u16(packet, IPV6_HEADER_BYTES + 2)
        return Ipv6Meta(nextHeader, src, dst, srcPort, dstPort)
    }

    /**
     * 是否应回 ICMPv6 不可达：只对普通单播目的地的 TCP/UDP 回包；
     * 链路本地（fe80::/10）与多播（ff00::/8）不回——它们本来就不可路由，
     * 回包反而多余，NDP/邻居探测保持静默丢弃。
     */
    fun shouldSendUnreachable(meta: Ipv6Meta): Boolean {
        if (meta.nextHeader != PROTO_TCP && meta.nextHeader != PROTO_UDP) return false
        val first = meta.dstIp.firstOrNull()?.lowercaseChar() ?: return false
        if (first == 'f') return false // ff00::/8 多播与 fe80::/10 链路本地都不回
        return true
    }

    /**
     * 解密开启时是否屏蔽该 UDP 包：仅 443 端口（QUIC / HTTP-3）。
     * 53 等其他 UDP 流量不受影响；关闭解密后本判定恒 false。
     */
    fun shouldBlockQuic(mitmEnabled: Boolean, udpDstPort: Int): Boolean =
        mitmEnabled && udpDstPort == 443

    /**
     * 构造 ICMPv6 目标不可达（type=1 code=0 no-route）：源/目的互换，引用原包前缀，
     * 校验和按 ICMPv6 伪首部回填。原包畸形时返回空数组，调用方静默丢弃。
     */
    fun buildIcmpv6Unreachable(packet: ByteArray): ByteArray {
        if (!isIpv6(packet)) return ByteArray(0)
        val quoted = packet.size.coerceAtMost(ICMPV6_MAX_TOTAL - IPV6_HEADER_BYTES - 8)
        if (quoted <= 0) return ByteArray(0)
        val payloadLength = 8 + quoted
        val total = IPV6_HEADER_BYTES + payloadLength
        val out = ByteBuffer.allocate(total).order(ByteOrder.BIG_ENDIAN)
        // IPv6 头：version 6，源/目的互换
        out.putInt(0x60000000)
        out.putShort(payloadLength.toShort())
        out.put(PROTO_ICMPV6.toByte())
        out.put(64) // hop limit
        out.put(packet, 24, 16) // src = 原 dst
        out.put(packet, 8, 16)  // dst = 原 src
        // ICMPv6：type=1 destination unreachable, code=0 no route
        out.put(1)
        out.put(0)
        out.putShort(0) // checksum 待回填
        out.putInt(0)   // unused
        out.put(packet, 0, quoted)
        val message = out.array()
        fillIcmpv6Checksum(message, src = message.copyOfRange(8, 24), dst = message.copyOfRange(24, 40))
        return message
    }

    /**
     * 回填 ICMPv6 校验和（偏移 40+2）。伪首部与 IPv4 不同：源/目的各 16 字节 +
     * 32 位上层报文长度 + 24 位零 + 8 位 next header(58)。
     */
    private fun fillIcmpv6Checksum(packet: ByteArray, src: ByteArray, dst: ByteArray) {
        val icmpStart = IPV6_HEADER_BYTES
        val icmpLength = packet.size - icmpStart
        packet[icmpStart + 2] = 0
        packet[icmpStart + 3] = 0
        val buf = ByteBuffer.allocate(40 + icmpLength).order(ByteOrder.BIG_ENDIAN)
        buf.put(src).put(dst)
        buf.putInt(icmpLength)
        buf.put(0).put(0).put(0).put(PROTO_ICMPV6.toByte())
        buf.put(packet, icmpStart, icmpLength)
        val c = AppGateChecksum.checksum(buf.array())
        packet[icmpStart + 2] = (c shr 8).toByte()
        packet[icmpStart + 3] = (c and 0xFF).toByte()
    }

    private fun u16(b: ByteArray, off: Int): Int =
        ((b[off].toInt() and 0xFF) shl 8) or (b[off + 1].toInt() and 0xFF)

    private fun address(b: ByteArray, off: Int): String? = try {
        InetAddress.getByAddress(b.copyOfRange(off, off + 16)).hostAddress
    } catch (_: Exception) {
        null
    }
}
