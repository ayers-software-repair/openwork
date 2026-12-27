// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import java.io.Closeable
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.nio.file.Files
import java.security.KeyStore
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import kotlin.concurrent.thread

class Request(val path: String, val fields: Map<String, String>, val body: String)

/** What the computer answers. */
class Reply(val status: Int, val body: String, val chunked: Boolean = false)

/** A small TLS server that speaks the routes the way the real computer does. */
class FakeComputer(protocol: String = "TLSv1.3", private val answer: (Request) -> Reply) : Closeable {
    val requests = CopyOnWriteArrayList<Request>()
    @Volatile var connections = 0

    /** False when a job is over before the TV answers it. */
    @Volatile var wantsAnswers = true

    private val keys = newKeys()
    private val server = tls().serverSocketFactory
        .createServerSocket(0, 5, InetAddress.getByName("127.0.0.1")) as SSLServerSocket

    val address = Address("127.0.0.1", server.localPort)
    val pin = Match.pin(keys.getCertificate("computer").encoded)

    init {
        server.enabledProtocols = arrayOf(protocol)
        thread(isDaemon = true) {
            try {
                while (true) (server.accept() as SSLSocket).let { thread(isDaemon = true) { serve(it) } }
            } catch (_: IOException) {
            }
        }
    }

    override fun close() = server.close()

    private fun tls(): SSLContext {
        val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        managers.init(keys, PASSWORD)
        return SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
    }

    private fun serve(socket: SSLSocket) {
        connections++
        try {
            val input = socket.inputStream.buffered()
            while (true) {
                val path = line(input).split(' ')[1]
                val fields = generateSequence { line(input).ifEmpty { null } }
                    .associate { it.substringBefore(':').lowercase() to it.substringAfter(": ") }
                val asked = fields["expect"] == "100-continue"
                if (asked && !wantsAnswers) {
                    requests += Request(path, fields, "")
                    send(socket, "HTTP/1.1 410 Gone\r\nConnection: close\r\nContent-Length: 19\r\n\r\n{\"error\":\"no_job\"}\n")
                    return
                }
                if (asked) send(socket, "HTTP/1.1 100 Continue\r\n\r\n")
                val body = if (asked) chunks(input) else input.readNBytes(fields.getValue("content-length").toInt())
                val request = Request(path, fields, String(body))
                requests += request
                val reply = answer(request)
                val raw = reply.body.toByteArray()
                send(
                    socket,
                    if (reply.chunked) {
                        "HTTP/1.1 ${reply.status} X\r\nTransfer-Encoding: chunked\r\n\r\n" +
                            "${raw.size.toString(16)}\r\n${reply.body}\r\n0\r\n\r\n"
                    } else {
                        "HTTP/1.1 ${reply.status} X\r\nContent-Length: ${raw.size}\r\n\r\n${reply.body}"
                    },
                )
            }
        } catch (_: IOException) {
        } finally {
            socket.close()
        }
    }

    private fun chunks(input: InputStream): ByteArray {
        var all = ByteArray(0)
        while (true) {
            val size = line(input).toInt(16)
            all += input.readNBytes(size)
            line(input)
            if (size == 0) return all
        }
    }

    private fun line(input: InputStream): String {
        val line = StringBuilder()
        while (true) {
            val c = input.read()
            if (c < 0) throw IOException("closed")
            if (c == '\n'.code) return line.toString().removeSuffix("\r")
            line.append(c.toChar())
        }
    }

    private fun send(socket: SSLSocket, text: String) = socket.outputStream.run {
        write(text.toByteArray())
        flush()
    }

    private companion object {
        val PASSWORD = "only-for-this-test".toCharArray()

        /** A fresh certificate for every server, made by the JDK, so no key is kept in the repository. */
        fun newKeys(): KeyStore {
            val folder = Files.createTempDirectory("howland-tv").toFile()
            val file = File(folder, "keys.p12")
            try {
                val tool = File(System.getProperty("java.home"), "bin/keytool").path
                val made = ProcessBuilder(
                    tool, "-genkeypair", "-alias", "computer", "-keyalg", "EC", "-groupname", "secp256r1",
                    "-dname", "CN=Howland", "-storetype", "PKCS12", "-keystore", file.path, "-storepass", String(PASSWORD),
                ).redirectErrorStream(true).redirectOutput(File(folder, "log")).start()
                check(made.waitFor(60, TimeUnit.SECONDS) && made.exitValue() == 0) { File(folder, "log").readText() }
                return KeyStore.getInstance("PKCS12").apply { file.inputStream().use { load(it, PASSWORD) } }
            } finally {
                folder.deleteRecursively()
            }
        }
    }
}
