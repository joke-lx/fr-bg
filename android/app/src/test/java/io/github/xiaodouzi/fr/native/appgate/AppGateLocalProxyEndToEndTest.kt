package io.github.xiaodouzi.fr.native.appgate

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.security.SecureRandom
import java.security.cert.CertificateFactory
import java.util.Base64
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManagerFactory

/**
 * AppGateLocalProxy 上游链路端到端回归（纯 JVM，无 Android 依赖）。
 *
 * 背景：旧实现对源站误发 HTTP CONNECT（源站不是代理，恒回 4xx），
 * 443 解密在 TLS 握手前必然失败——装了 CA 也永远抓不到明文；80 端口
 * 明文路径则完全没有上游 socket。本文件用真实 socket + 真实 TLS 锁死两条链路：
 * - 80：应用 → 代理 → 源站双向转发 + 明文截取；
 * - 443：应用 → 代理（服务端 TLS，SNI 窥探）→ 源站（客户端 TLS）双端终结。
 *
 * 回环内自证：上游 TLS 服务器的叶子证书由被测 CA 签发，测试把该 CA 装进
 * JVM 默认 SSLContext 信任库（代理上游腿走默认工厂），因此整条链无需绕过校验。
 */
class AppGateLocalProxyEndToEndTest {

    // ---------------- 80 端口明文 HTTP ----------------

    @Test
    fun `plaintext http is forwarded upstream and captured`() {
        // 明文路径的上游端口取自 5 元组头（真实链路里恒为 80），必须在 80 上起源站。
        val origin = runCatching { PlainHttpOrigin(InetAddress.getByName("127.0.0.1"), 80) }
        Assume.assumeTrue("本机 80 端口被占用，跳过明文链路测试", origin.isSuccess)
        val server = origin.getOrThrow()
        try {
            val messages = MessageSink()
            val proxy = AppGateLocalProxy(
                config(enabled = true),
                ca(),
                protect = { true },
                onMessage = messages,
            )
            val port = proxy.start()
            val client = Socket(InetAddress.getByName("127.0.0.1"), port)
            client.soTimeout = TIMEOUT_MS
            writeHeader(client, InetAddress.getByName("127.0.0.1"), 80, key = "http-key")
            client.getOutputStream().apply {
                write("GET /plain HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".toByteArray(StandardCharsets.US_ASCII))
                flush()
            }
            val response = readUntilEof(client.getInputStream())
            client.close()
            val body = String(response, StandardCharsets.US_ASCII)
            assertTrue("响应应包含源站正文，实际：$body", body.contains("hello-plaintext"))
            assertTrue("应带 Connection: close 让响应泵退出", body.contains("Connection: close"))
            messages.await(2)
            assertEquals(1, messages.requests().size)
            val req = messages.requests().single()
            assertEquals("GET", req.method)
            assertEquals("/plain", req.path)
            assertTrue(req.body.isEmpty())
            val resp = messages.responses().single()
            assertEquals(200, resp.statusCode)
            assertEquals("hello-plaintext", resp.body)
        } finally {
            server.close()
        }
    }

    // ---------------- 443 端口 HTTPS MITM ----------------

    @Test
    fun `https mitm terminates both tls legs and captures plaintext`() {
        val ca = ca()
        // 源站：TLS 服务器，叶子证书由被测 CA 签发（SAN = localhost）。
        val origin = TlsHttpOrigin(ca, "localhost")
        // 代理上游腿走 JVM 默认工厂：先把 CA 装进默认 SSLContext 信任库。
        val previousContext = SSLContext.getDefault()
        SSLContext.setDefault(trustContext(ca))
        try {
            val messages = MessageSink()
            val proxy = AppGateLocalProxy(
                config(enabled = true, hosts = setOf("localhost")),
                ca,
                protect = { true },
                onMessage = messages,
            )
            val port = proxy.start()
            // 应用侧：连代理 → 写 5 元组头（指向源站端口）→ 以 SNI=localhost 发起 TLS。
            val client = Socket(InetAddress.getByName("127.0.0.1"), port)
            client.soTimeout = TIMEOUT_MS
            writeHeader(client, InetAddress.getByName("127.0.0.1"), origin.port, key = "tls-key")
            val tls = trustContext(ca).socketFactory
                .createSocket(client, "localhost", origin.port, true) as SSLSocket
            tls.soTimeout = TIMEOUT_MS
            // JSSE 的 wrapped socket 不会隐式带 SNI（实测 ClientHello 无 server_name
            // 扩展），而真实 Android 客户端 443 恒带 SNI——这里显式补上，
            // 否则代理按「无主机名可匹配」正确地走透传，测不到 MITM 链路。
            tls.sslParameters = tls.sslParameters.apply {
                serverNames = listOf(javax.net.ssl.SNIHostName("localhost"))
            }
            tls.startHandshake()
            tls.getOutputStream().apply {
                write("GET /secret HTTP/1.1\r\nHost: localhost\r\n\r\n".toByteArray(StandardCharsets.US_ASCII))
                flush()
            }
            val response = readUntilEof(tls.inputStream)
            tls.close()
            client.close()
            val body = String(response, StandardCharsets.US_ASCII)
            assertTrue("TLS 通道应收到源站正文，实际：$body", body.contains("hello-mitm"))
            messages.await(2)
            val req = messages.requests().single()
            assertEquals("GET", req.method)
            assertEquals("/secret", req.path)
            assertEquals("localhost", req.host)
            val resp = messages.responses().single()
            assertEquals(200, resp.statusCode)
            assertEquals("hello-mitm", resp.body)
        } finally {
            SSLContext.setDefault(previousContext)
            origin.close()
        }
    }

    // ---------------- 测试脚手架 ----------------

    /** JUnit 每个测试方法新建实例，这里各自拿到独立目录下的 CA。 */
    private fun ca(): AppGateCertificateAuthority {
        val dir = File(System.getProperty("java.io.tmpdir"), "appgate-e2e-${System.nanoTime()}")
        dir.mkdirs()
        return AppGateCertificateAuthority(dir)
    }

    /** enabled + 可选域名白名单的最小配置（内存 SharedPreferences）。 */
    private fun config(enabled: Boolean, hosts: Set<String> = emptySet()): AppGateMitmConfig {
        val prefs = FakeSharedPreferences()
        prefs.edit().putBoolean("enabled", enabled).commit()
        if (hosts.isNotEmpty()) prefs.edit().putStringSet("hosts", hosts).commit()
        return AppGateMitmConfig(prefs)
    }

    /** 代理协议握手头：地址长度 + 地址 + 端口 + key。 */
    private fun writeHeader(socket: Socket, address: InetAddress, port: Int, key: String) {
        val bytes = address.address
        socket.getOutputStream().apply {
            write(bytes.size)
            write(bytes)
            write((port shr 8) and 0xFF)
            write(port and 0xFF)
            val keyBytes = key.toByteArray(StandardCharsets.US_ASCII)
            write(keyBytes.size)
            write(keyBytes)
            flush()
        }
    }

    private fun readUntilEof(input: InputStream): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(4096)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }

    /** 把 CA 证书放进信任库的 SSLContext（同时用于客户端腿与默认工厂）。 */
    private fun trustContext(ca: AppGateCertificateAuthority): SSLContext {
        val pem = ca.rootPem()
            .replace("-----BEGIN CERTIFICATE-----", "")
            .replace("-----END CERTIFICATE-----", "")
            .replace("\\s".toRegex(), "")
        val cert = CertificateFactory.getInstance("X.509")
            .generateCertificate(ByteArrayInputStream(Base64.getDecoder().decode(pem)))
        val keyStore = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
            load(null, null)
            setCertificateEntry("appgate-test-ca", cert)
        }
        val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply {
            init(keyStore)
        }
        return SSLContext.getInstance("TLS").apply { init(null, tmf.trustManagers, SecureRandom()) }
    }

    /** 收集解密消息，按方向分组，供断言等待。 */
    private class MessageSink : (AppGateDecryptedMessage, String) -> Unit {
        private val all = ConcurrentLinkedQueue<AppGateDecryptedMessage>()
        private val latch = CountDownLatch(2)

        override fun invoke(message: AppGateDecryptedMessage, key: String) {
            all.add(message)
            latch.countDown()
        }

        fun await(count: Int) {
            assertTrue("等待 $count 条明文消息超时，实际 ${all.size} 条", latch.await(TIMEOUT_MS.toLong(), TimeUnit.MILLISECONDS))
            assertEquals(count, all.size)
        }

        fun requests() = all.filter { it.request }
        fun responses() = all.filter { !it.request }
    }

    /** 明文 HTTP 源站：读一个请求，回定长响应后关闭。 */
    private class PlainHttpOrigin(address: InetAddress, port: Int) : AutoCloseable {
        private val server = ServerSocket(port, 1, address)
        private val closed = AtomicBoolean(false)
        private val thread = Thread({
            val conn = server.accept()
            conn.use { c ->
                readHeaders(c.getInputStream())
                c.getOutputStream().apply {
                    write(
                        "HTTP/1.1 200 OK\r\nContent-Length: 15\r\nConnection: close\r\n\r\nhello-plaintext"
                            .toByteArray(StandardCharsets.US_ASCII),
                    )
                    flush()
                }
            }
        }, "e2e-plain-origin").apply { isDaemon = true; start() }

        override fun close() {
            if (!closed.compareAndSet(false, true)) return
            runCatching { server.close() }
            runCatching { thread.join(1000) }
        }
    }

    /** TLS HTTP 源站：叶子证书按主机名从被测 CA 签发，读一个请求回一个响应。 */
    private class TlsHttpOrigin(ca: AppGateCertificateAuthority, host: String) : AutoCloseable {
        private val server = ca.sslContextFor(host).serverSocketFactory
            .createServerSocket(0, 1, InetAddress.getByName("localhost")) as SSLServerSocket
        private val closed = AtomicBoolean(false)
        private val thread = Thread({
            val conn = server.accept() as SSLSocket
            conn.use { c ->
                c.soTimeout = TIMEOUT_MS
                readHeaders(c.getInputStream())
                c.getOutputStream().apply {
                    write(
                        "HTTP/1.1 200 OK\r\nContent-Length: 10\r\nConnection: close\r\n\r\nhello-mitm"
                            .toByteArray(StandardCharsets.US_ASCII),
                    )
                    flush()
                }
            }
        }, "e2e-tls-origin").apply { isDaemon = true; start() }

        val port: Int get() = server.localPort

        override fun close() {
            if (!closed.compareAndSet(false, true)) return
            runCatching { server.close() }
            runCatching { thread.join(1000) }
        }
    }

    private companion object {
        const val TIMEOUT_MS = 20_000
    }
}

/** 读到请求头结束（\r\n\r\n），忽略内容；顶层函数供各源站类复用。 */
private fun readHeaders(input: InputStream) {
    val marker = "\r\n\r\n".toByteArray()
    var matched = 0
    while (matched < marker.size) {
        val value = input.read()
        if (value < 0) return
        matched = if (value == marker[matched].toInt()) matched + 1 else 0
    }
}

/** 内存 SharedPreferences：仅覆盖 AppGateMitmConfig 用到的读取路径。 */
private class FakeSharedPreferences : android.content.SharedPreferences {
    private val values = HashMap<String, Any>()

    override fun getAll(): Map<String, *> = values.toMap()
    override fun getString(key: String, defValue: String?): String? = values[key] as? String ?: defValue
    override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String> {
        @Suppress("UNCHECKED_CAST")
        return (values[key] as? Set<String>)?.toMutableSet() ?: defValues ?: mutableSetOf()
    }
    override fun getInt(key: String, defValue: Int): Int = values[key] as? Int ?: defValue
    override fun getLong(key: String, defValue: Long): Long = values[key] as? Long ?: defValue
    override fun getFloat(key: String, defValue: Float): Float = values[key] as? Float ?: defValue
    override fun getBoolean(key: String, defValue: Boolean): Boolean = values[key] as? Boolean ?: defValue
    override fun contains(key: String): Boolean = values.containsKey(key)
    override fun edit(): android.content.SharedPreferences.Editor = FakeEditor(values)
    override fun registerOnSharedPreferenceChangeListener(l: android.content.SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
    override fun unregisterOnSharedPreferenceChangeListener(l: android.content.SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

    private class FakeEditor(private val values: HashMap<String, Any>) : android.content.SharedPreferences.Editor {
        override fun putString(key: String, value: String?): android.content.SharedPreferences.Editor {
            if (value == null) values.remove(key) else values[key] = value
            return this
        }
        override fun putStringSet(key: String, values: MutableSet<String>?): android.content.SharedPreferences.Editor {
            if (values == null) this.values.remove(key) else this.values[key] = values.toSet()
            return this
        }
        override fun putInt(key: String, value: Int): android.content.SharedPreferences.Editor = apply { values[key] = value }
        override fun putLong(key: String, value: Long): android.content.SharedPreferences.Editor = apply { values[key] = value }
        override fun putFloat(key: String, value: Float): android.content.SharedPreferences.Editor = apply { values[key] = value }
        override fun putBoolean(key: String, value: Boolean): android.content.SharedPreferences.Editor = apply { values[key] = value }
        override fun remove(key: String): android.content.SharedPreferences.Editor = apply { values.remove(key) }
        override fun clear(): android.content.SharedPreferences.Editor = apply { values.clear() }
        override fun commit(): Boolean = true
        override fun apply() = Unit
    }
}
