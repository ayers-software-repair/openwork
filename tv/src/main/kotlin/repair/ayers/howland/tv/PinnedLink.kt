// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.annotation.SuppressLint
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/** The certificate is not the paired computer's. Nothing was sent to it. */
class WrongComputer : IOException("Another computer answers at this address")

/** This TV's Android has no TLS 1.3, and the computer accepts nothing older. */
class OldTv : IOException("The computer does not accept this older TV")

/** The computer answered, but not with a yes. */
class Refused(val status: Int, val reason: String) : IOException("The computer answered $status $reason")

/**
 * The app's only way out: one connection at a time to one address, with the certificate's
 * fingerprint in place of public certificate and host name trust. Nothing is sent before it matches.
 *
 * With no fingerprint yet, which is only while pairing, the first certificate is taken and kept for
 * every later connection of this link. Its owner is proven afterwards by the matching numbers.
 *
 * Android has TLS 1.3 from version 10. Fire OS 7 is Android 9 and gets TLS 1.2, only with forward
 * secrecy and authenticated encryption. A TV that has TLS 1.3 never goes lower.
 */
class PinnedLink(
    private val address: Address,
    pin: String? = null,
    private val protocols: Array<String> = newestProtocol(),
) : Closeable {
    var pin: String? = pin
        private set

    private class Open(val socket: SSLSocket, val input: InputStream)
    private class Head(val status: Int, val fields: Map<String, String>)

    private val tls = SSLContext.getInstance("TLS").apply { init(null, arrayOf<TrustManager>(ThisCertificateOnly()), null) }
    private var open: Open? = null
    @Volatile private var current: Socket? = null
    @Volatile private var closed = false
    @Volatile private var mismatch = false

    /** Sends one JSON object and returns the one that comes back. [within] is the longest silence. */
    fun post(path: String, body: Map<String, Any?>, credential: String? = null, within: Int = ANSWER_MS): Map<*, *> =
        exchange { link ->
            val raw = Json.write(body).toByteArray()
            link.socket.soTimeout = within
            send(link, head(path, credential, "application/json", "Content-Length: ${raw.size}") + raw)
            var head = readHead(link.input)
            while (head.status in 100..199) head = readHead(link.input)
            finish(link, head)
        }

    /**
     * Answers a job, and does the work only once the computer says it still wants it. It says so by
     * asking for the body (100 Continue). A job that ended while this TV slept is refused instead,
     * and then [work] never runs: a late command must not surprise whoever is watching.
     */
    fun answer(path: String, credential: String, work: () -> String): Unit = exchange { link ->
        link.socket.soTimeout = ANSWER_MS
        send(link, head(path, credential, "application/octet-stream", "Transfer-Encoding: chunked", "Expect: 100-continue"))
        val head = readHead(link.input)
        if (head.status != 100) {
            try {
                finish(link, head)
            } finally {
                drop() // the body was never sent, so this connection cannot go on
            }
            throw BadJson()
        }
        val raw = work().toByteArray()
        send(link, "${raw.size.toString(16)}\r\n".toByteArray() + raw + "\r\n0\r\n\r\n".toByteArray())
        finish(link, readHead(link.input))
        Unit
    }

    /** Safe from any thread but Android's main one, where the system forbids network calls. */
    override fun close() {
        closed = true
        try {
            current?.close()
        } catch (_: IOException) {
        }
    }

    private fun <T> exchange(work: (Open) -> T): T {
        val link = open ?: connect().also { open = it }
        var whole = false
        try {
            return work(link).also { whole = true }
        } catch (e: Refused) {
            whole = true
            throw e
        } finally {
            // After anything unexpected the next bytes could belong to an older answer.
            if (!whole) drop()
        }
    }

    private fun drop() {
        open = null
        try {
            current?.close()
        } catch (_: IOException) {
        }
    }

    private fun connect(): Open {
        // These are private addresses. A proxy setting on the TV must never see them.
        val plain = Socket(Proxy.NO_PROXY)
        current = plain
        try {
            if (closed) throw IOException("closed")
            plain.connect(InetSocketAddress(address.host, address.port), CONNECT_MS)
            plain.tcpNoDelay = true
            val socket = tls.socketFactory.createSocket(plain, address.host, address.port, true) as SSLSocket
            current = socket
            if (closed) throw IOException("closed")
            socket.soTimeout = ANSWER_MS
            socket.enabledProtocols = protocols
            if (TLS_13 !in protocols) {
                socket.enabledCipherSuites = socket.supportedCipherSuites
                    .filter { it.startsWith("TLS_ECDHE_") && ("_GCM_" in it || "_CHACHA20_" in it) }.toTypedArray()
            }
            socket.startHandshake()
            // The trust check does not run when the system resumes an earlier session, so look again.
            val seen = Match.pin(socket.session.peerCertificates.first().encoded)
            if (pin != null && pin != seen) throw WrongComputer()
            pin = seen
            return Open(socket, BufferedInputStream(socket.inputStream))
        } catch (e: IOException) {
            drop()
            throw when {
                mismatch -> WrongComputer()
                e is SSLException && TLS_13 !in protocols -> OldTv()
                else -> e
            }
        }
    }

    private fun head(path: String, credential: String?, type: String, vararg more: String): ByteArray {
        val lines = mutableListOf("POST $path HTTP/1.1", "Host: $address", "User-Agent: Howland-TV", "Content-Type: $type")
        if (credential != null) lines += "Authorization: Bearer $credential"
        lines += more
        return (lines.joinToString("\r\n") + "\r\n\r\n").toByteArray()
    }

    private fun send(link: Open, raw: ByteArray) = link.socket.outputStream.run {
        write(raw)
        flush()
    }

    private fun readHead(input: InputStream): Head {
        val first = readLine(input).split(' ', limit = 3)
        val status = first.getOrNull(1)?.toIntOrNull()
        if (first[0] != "HTTP/1.1" || status == null || status !in 100..599) throw BadJson()
        val fields = HashMap<String, String>()
        while (true) {
            val line = readLine(input)
            if (line.isEmpty()) return Head(status, fields)
            if (fields.size >= 64 || ':' !in line) throw BadJson()
            fields[line.substringBefore(':').lowercase()] = line.substringAfter(':').trim()
        }
    }

    /** Reads the rest of an answer. Only 200 with a JSON object is a yes. */
    private fun finish(link: Open, head: Head): Map<*, *> {
        val raw = ByteArrayOutputStream()
        val length = head.fields["content-length"]?.toIntOrNull()
        if (head.fields["transfer-encoding"].equals("chunked", ignoreCase = true)) {
            while (true) {
                val size = readLine(link.input).substringBefore(';').toIntOrNull(16) ?: throw BadJson()
                if (size == 0) break
                copy(link.input, raw, size)
                if (readLine(link.input).isNotEmpty()) throw BadJson()
            }
            while (readLine(link.input).isNotEmpty()) Unit
        } else {
            copy(link.input, raw, length ?: throw BadJson())
        }
        if (head.fields["connection"].equals("close", ignoreCase = true)) drop()
        val answer = try {
            Json.read(raw.toByteArray()) as? Map<*, *>
        } catch (e: BadJson) {
            if (head.status == 200) throw e else null
        }
        if (head.status != 200) throw Refused(head.status, answer?.get("error") as? String ?: "")
        return answer ?: throw BadJson()
    }

    private fun copy(input: InputStream, into: ByteArrayOutputStream, size: Int) {
        if (size < 0 || size > LARGEST_ANSWER - into.size()) throw BadJson()
        val part = ByteArray(size)
        var at = 0
        while (at < size) {
            val count = input.read(part, at, size - at)
            if (count < 0) throw EOFException()
            at += count
        }
        into.write(part)
    }

    private fun readLine(input: InputStream): String {
        val line = StringBuilder()
        while (true) {
            val c = input.read()
            if (c < 0) throw EOFException()
            if (c == '\n'.code) return line.toString().removeSuffix("\r")
            if (line.length >= 4096) throw BadJson()
            line.append(c.toChar())
        }
    }

    /** Not a way around certificate checks: it accepts exactly one certificate, by fingerprint. */
    @SuppressLint("CustomX509TrustManager")
    private inner class ThisCertificateOnly : X509TrustManager {
        override fun checkServerTrusted(chain: Array<X509Certificate>?, authType: String?) {
            val leaf = chain?.firstOrNull() ?: throw CertificateException("no certificate")
            if (pin != null && Match.pin(leaf.encoded) != pin) {
                mismatch = true
                throw CertificateException("another computer's certificate")
            }
        }

        override fun checkClientTrusted(chain: Array<X509Certificate>?, authType: String?) {
            throw CertificateException("this app is never a server")
        }

        override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
    }

    companion object {
        const val CONNECT_MS = 3_000
        const val ANSWER_MS = 10_000
        private const val LARGEST_ANSWER = 64 shl 10
        private const val TLS_13 = "TLSv1.3"

        private fun newestProtocol(): Array<String> {
            val has13 = TLS_13 in SSLContext.getDefault().supportedSSLParameters.protocols
            return arrayOf(if (has13) TLS_13 else "TLSv1.2")
        }
    }
}
