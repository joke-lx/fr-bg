package io.github.xiaodouzi.fr.native.appgate

import io.github.xiaodouzi.fr.native.appgate.AppGateTunGuard.PROTO_TCP
import io.github.xiaodouzi.fr.native.appgate.AppGateTunGuard.PROTO_UDP
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * TUN 层流量引导（IPv6 黑洞 + QUIC 屏蔽）纯函数回归。
 *
 * 背景：双栈网络（蜂窝普遍 IPv6 优先）上应用直接走 IPv6，包不进 IPv4-only 的
 * TUN——抓包/解密被完全绕过且无任何记录；HTTP/3（UDP 443）同样绕过 TCP 代理。
 * 这里锁死引导策略的判定与 ICMPv6 回包构造（校验和错误会被内核静默丢弃）。
 */
class AppGateTunGuardTest {

    // ---------------- IPv6 识别与解析 ----------------

    @Test
    fun `ipv6 tcp packet is parsed with ports and addresses`() {
        val packet = ipv6Packet(PROTO_TCP, "2001:db8::1", "2606:4700::1111", 51000, 443, syn = true)
        assertTrue(AppGateTunGuard.isIpv6(packet))
        val meta = AppGateTunGuard.parseIpv6Header(packet)
        assertNotNull(meta)
        meta!!
        assertEquals(AppGateTunGuard.PROTO_TCP, meta.nextHeader)
        assertEquals(51000, meta.srcPort)
        assertEquals(443, meta.dstPort)
        assertEquals(
            InetAddress.getByName("2001:db8::1"),
            InetAddress.getByName(meta.srcIp),
        )
        assertEquals(
            InetAddress.getByName("2606:4700::1111"),
            InetAddress.getByName(meta.dstIp),
        )
    }

    @Test
    fun `ipv4 packet is not treated as ipv6`() {
        val v4 = ipv4TcpPacket()
        assertFalse(AppGateTunGuard.isIpv6(v4))
        assertEquals(null, AppGateTunGuard.parseIpv6Header(v4))
    }

    @Test
    fun `non tcp udp and truncated packets are not parsed`() {
        // ICMPv6（next header 58）不解析：邻居发现等协议保持静默丢弃
        val icmpv6 = ipv6Packet(58, "2001:db8::1", "ff02::1", 0, 0, ByteArray(8))
        assertEquals(null, AppGateTunGuard.parseIpv6Header(icmpv6))
        // 截断包不解析
        val truncated = ipv6Packet(PROTO_TCP, "2001:db8::1", "2606:4700::1", 1, 2, syn = true)
            .copyOf(39)
        assertEquals(null, AppGateTunGuard.parseIpv6Header(truncated))
    }

    // ---------------- 回包判定 ----------------

    @Test
    fun `global unicast tcp udp get unreachable but link local multicast stay silent`() {
        val global = AppGateTunGuard.parseIpv6Header(
            ipv6Packet(PROTO_TCP, "2001:db8::1", "2606:4700::1111", 51000, 443, syn = true),
        )!!
        assertTrue(AppGateTunGuard.shouldSendUnreachable(global))

        val udp = AppGateTunGuard.parseIpv6Header(
            ipv6Packet(PROTO_UDP, "2001:db8::1", "2606:4700::1111", 51000, 443, ByteArray(16)),
        )!!
        assertTrue(AppGateTunGuard.shouldSendUnreachable(udp))

        val linkLocal = AppGateTunGuard.parseIpv6Header(
            ipv6Packet(PROTO_TCP, "fe80::1", "fe80::2", 51000, 443, syn = true),
        )!!
        assertFalse(AppGateTunGuard.shouldSendUnreachable(linkLocal))

        val multicast = AppGateTunGuard.parseIpv6Header(
            ipv6Packet(PROTO_UDP, "2001:db8::1", "ff02::fb", 5353, 5353, ByteArray(16)),
        )!!
        assertFalse(AppGateTunGuard.shouldSendUnreachable(multicast))
    }

    // ---------------- QUIC 屏蔽判定 ----------------

    @Test
    fun `quic blocked only when mitm enabled and port 443`() {
        assertTrue(AppGateTunGuard.shouldBlockQuic(mitmEnabled = true, udpDstPort = 443))
        assertFalse(AppGateTunGuard.shouldBlockQuic(mitmEnabled = true, udpDstPort = 53))
        assertFalse(AppGateTunGuard.shouldBlockQuic(mitmEnabled = false, udpDstPort = 443))
        assertFalse(AppGateTunGuard.shouldBlockQuic(mitmEnabled = false, udpDstPort = 53))
    }

    // ---------------- ICMPv6 不可达构造 ----------------

    @Test
    fun `icmpv6 unreachable has swapped addresses and valid checksum`() {
        val original = ipv6Packet(
            PROTO_TCP, "2001:db8::1", "2606:4700::1111", 51000, 443, syn = true,
        )
        val reply = AppGateTunGuard.buildIcmpv6Unreachable(original)
        assertEquals(AppGateTunGuard.IPV6_HEADER_BYTES + 8 + original.size, reply.size)
        // version / next header / type / code
        assertEquals(6, (reply[0].toInt() shr 4) and 0x0F)
        assertEquals(AppGateTunGuard.PROTO_ICMPV6, reply[6].toInt() and 0xFF)
        assertEquals(1, reply[40].toInt() and 0xFF) // type = destination unreachable
        assertEquals(0, reply[41].toInt() and 0xFF) // code = no route
        // 源/目的互换：reply src = 原 dst，reply dst = 原 src
        assertArrayEquals(original.copyOfRange(24, 40), reply.copyOfRange(8, 24))
        assertArrayEquals(original.copyOfRange(8, 24), reply.copyOfRange(24, 40))
        // payload length = 8 (ICMPv6 头) + 引用的原包长度
        val payloadLength = ((reply[4].toInt() and 0xFF) shl 8) or (reply[5].toInt() and 0xFF)
        assertEquals(8 + original.size, payloadLength)
        // 伪首部校验和有效：含校验和字段的反码和必为 0xFFFF（补码为 0 才能过内核校验）
        val src = reply.copyOfRange(8, 24)
        val dst = reply.copyOfRange(24, 40)
        val icmp = reply.copyOfRange(40, reply.size)
        assertTrue(
            "ICMPv6 校验和无效（内核会静默丢弃回包）",
            icmpv6ChecksumValid(src, dst, icmp),
        )
        // 引用的原包紧跟在 ICMPv6 头之后
        assertArrayEquals(original, icmp.copyOfRange(8, icmp.size))
    }

    @Test
    fun `oversized original is quoted within 1280 total`() {
        val original = ipv6Packet(
            PROTO_TCP, "2001:db8::1", "2606:4700::1111", 51000, 443,
            ByteArray(2000), syn = true,
        )
        val reply = AppGateTunGuard.buildIcmpv6Unreachable(original)
        assertTrue(reply.size <= 1280)
        val payloadLength = ((reply[4].toInt() and 0xFF) shl 8) or (reply[5].toInt() and 0xFF)
        assertEquals(reply.size - AppGateTunGuard.IPV6_HEADER_BYTES, payloadLength)
        val src = reply.copyOfRange(8, 24)
        val dst = reply.copyOfRange(24, 40)
        assertTrue(
            icmpv6ChecksumValid(src, dst, reply.copyOfRange(40, reply.size)),
        )
    }

    @Test
    fun `malformed input yields empty reply`() {
        assertEquals(0, AppGateTunGuard.buildIcmpv6Unreachable(ipv4TcpPacket()).size)
        assertEquals(0, AppGateTunGuard.buildIcmpv6Unreachable(ByteArray(10)).size)
    }

    // ---------------- 脚手架 ----------------

    private fun ipv6Packet(
        nextHeader: Int,
        src: String,
        dst: String,
        srcPort: Int,
        dstPort: Int,
        payload: ByteArray = ByteArray(0),
        syn: Boolean = false,
    ): ByteArray {
        val srcBytes = InetAddress.getByName(src).address
        val dstBytes = InetAddress.getByName(dst).address
        val transport: ByteArray = when (nextHeader) {
            AppGateTunGuard.PROTO_TCP -> {
                val buf = ByteBuffer.allocate(20 + payload.size).order(ByteOrder.BIG_ENDIAN)
                buf.putShort(srcPort.toShort())
                buf.putShort(dstPort.toShort())
                buf.putInt(0x0000_0001) // seq
                buf.putInt(0) // ack
                buf.put(((5 shl 4) or if (syn) 0x02 else 0x10).toByte()) // offset5 + SYN/ACK
                buf.put(0x12) // window
                buf.putShort(0) // checksum
                buf.putShort(0) // urgent
                buf.put(payload)
                buf.array()
            }
            AppGateTunGuard.PROTO_UDP -> {
                val buf = ByteBuffer.allocate(8 + payload.size).order(ByteOrder.BIG_ENDIAN)
                buf.putShort(srcPort.toShort())
                buf.putShort(dstPort.toShort())
                buf.putShort((8 + payload.size).toShort())
                buf.putShort(0) // checksum
                buf.put(payload)
                buf.array()
            }
            else -> payload
        }
        val out = ByteBuffer.allocate(40 + transport.size).order(ByteOrder.BIG_ENDIAN)
        out.putInt(0x60000000) // version 6，traffic class / flow label 0
        out.putShort(transport.size.toShort())
        out.put(nextHeader.toByte())
        out.put(64) // hop limit
        out.put(srcBytes)
        out.put(dstBytes)
        out.put(transport)
        return out.array()
    }

    /** 最小 IPv4 TCP 包（version 4，IHL 5，SYN）。 */
    private fun ipv4TcpPacket(): ByteArray {
        val out = ByteBuffer.allocate(20 + 20).order(ByteOrder.BIG_ENDIAN)
        out.put(0x45)
        out.put(0)
        out.putShort(40)
        out.putShort(0)
        out.putShort(0)
        out.put(64)
        out.put(6)
        out.putShort(0)
        out.put(byteArrayOf(10, 0, 0, 2))
        out.put(byteArrayOf(93.toByte(), 184.toByte(), 216.toByte(), 34.toByte()))
        out.putShort(51000.toShort())
        out.putShort(443)
        out.putInt(1) // seq
        out.putInt(0) // ack
        out.put((5 shl 4).toByte())
        out.put(0x02.toByte()) // SYN
        out.putShort(0x2000)
        out.putShort(0)
        out.putShort(0)
        return out.array()
    }

    /** 复核 ICMPv6 校验和：含校验和字段的反码和应为 0xFFFF。 */
    private fun icmpv6ChecksumValid(src: ByteArray, dst: ByteArray, icmp: ByteArray): Boolean {
        var sum = 0L
        fun add(b: ByteArray, off: Int, len: Int) {
            var i = off
            val end = off + len
            while (i + 1 < end) {
                sum += ((b[i].toInt() and 0xFF) shl 8) or (b[i + 1].toInt() and 0xFF)
                i += 2
            }
            if (i < end) sum += (b[i].toInt() and 0xFF) shl 8
        }
        add(src, 0, 16)
        add(dst, 0, 16)
        sum += icmp.size
        sum += 58
        add(icmp, 0, icmp.size)
        while ((sum shr 16) != 0L) sum = (sum and 0xFFFF) + (sum shr 16)
        return sum == 0xFFFFL
    }
}
