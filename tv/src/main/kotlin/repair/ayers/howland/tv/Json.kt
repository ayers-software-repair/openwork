// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException

class BadJson : IOException("The computer's answer cannot be read")

/**
 * Reads and writes JSON strictly. Android's own reader forgives repeated keys, bare words and text
 * after the end, and it is missing from the tests that run off a TV.
 */
object Json {
    private const val DEEPEST = 8
    private val number = Regex("-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?")

    fun read(bytes: ByteArray): Any? = try {
        read(Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString())
    } catch (_: CharacterCodingException) {
        throw BadJson()
    }

    fun read(text: String): Any? = Reader(text).whole()

    fun write(value: Any?): String = StringBuilder().also { put(it, value) }.toString()

    private fun put(out: StringBuilder, value: Any?) {
        when (value) {
            null, is Boolean, is Int, is Long -> out.append(value)
            is String -> quote(out, value)
            is Map<*, *> -> {
                out.append('{')
                value.entries.forEachIndexed { i, (key, item) ->
                    if (i > 0) out.append(',')
                    quote(out, key as String)
                    out.append(':')
                    put(out, item)
                }
                out.append('}')
            }
            is List<*> -> {
                out.append('[')
                value.forEachIndexed { i, item ->
                    if (i > 0) out.append(',')
                    put(out, item)
                }
                out.append(']')
            }
            else -> throw IllegalArgumentException("not a JSON value")
        }
    }

    private fun quote(out: StringBuilder, text: String) {
        out.append('"')
        for (c in text) {
            when {
                c == '"' || c == '\\' -> out.append('\\').append(c)
                c < ' ' -> out.append("\\u").append(c.code.toString(16).padStart(4, '0'))
                else -> out.append(c)
            }
        }
        out.append('"')
    }

    private class Reader(private val text: String) {
        private var at = 0

        fun whole(): Any? {
            val value = value(0)
            space()
            if (at != text.length) throw BadJson()
            return value
        }

        private fun space() {
            while (at < text.length && text[at] in " \t\r\n") at++
        }

        private fun next(c: Char): Boolean {
            space()
            if (text.getOrNull(at) != c) return false
            at++
            return true
        }

        private fun need(c: Char) {
            if (!next(c)) throw BadJson()
        }

        private fun value(depth: Int): Any? {
            if (depth > DEEPEST) throw BadJson()
            space()
            return when (text.getOrNull(at)) {
                '{' -> fields(depth)
                '[' -> items(depth)
                '"' -> string()
                't' -> word("true", true)
                'f' -> word("false", false)
                'n' -> word("null", null)
                else -> number()
            }
        }

        private fun fields(depth: Int): Map<String, Any?> {
            need('{')
            val fields = LinkedHashMap<String, Any?>()
            if (next('}')) return fields
            do {
                space()
                val key = string()
                need(':')
                if (key in fields) throw BadJson()
                fields[key] = value(depth + 1)
            } while (next(','))
            need('}')
            return fields
        }

        private fun items(depth: Int): List<Any?> {
            need('[')
            val items = ArrayList<Any?>()
            if (next(']')) return items
            do {
                items += value(depth + 1)
            } while (next(','))
            need(']')
            return items
        }

        private fun word(word: String, value: Any?): Any? {
            if (!text.startsWith(word, at)) throw BadJson()
            at += word.length
            return value
        }

        private fun number(): Any {
            val found = number.matchAt(text, at)?.value ?: throw BadJson()
            at += found.length
            return found.toLongOrNull() ?: found.toDouble()
        }

        private fun string(): String {
            if (text.getOrNull(at) != '"') throw BadJson()
            at++
            val out = StringBuilder()
            while (true) {
                val c = text.getOrNull(at++) ?: throw BadJson()
                when {
                    c == '"' -> return out.toString()
                    c < ' ' -> throw BadJson()
                    c != '\\' -> out.append(c)
                    else -> out.append(escaped())
                }
            }
        }

        private fun escaped(): Char = when (val c = text.getOrNull(at++) ?: throw BadJson()) {
            '"', '\\', '/' -> c
            'b' -> '\b'
            'f' -> '\u000c'
            'n' -> '\n'
            'r' -> '\r'
            't' -> '\t'
            'u' -> {
                val digits = text.substring(at, minOf(at + 4, text.length))
                if (digits.length != 4 || !digits.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) throw BadJson()
                at += 4
                digits.toInt(16).toChar()
            }
            else -> throw BadJson()
        }
    }
}
