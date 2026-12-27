// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

/** A command this app does not have, or one that is not written as it must be. Nothing was done. */
class BadCommand(val reason: String) : Exception(reason)

/** Everything the paired computer can ask of this TV. There is nothing else, and no free text runs. */
sealed interface Command {
    data object Status : Command
    data object Apps : Command
    data class Open(val app: String) : Command
    data class Press(val key: String) : Command
    data class Say(val text: String) : Command

    companion object {
        const val LONGEST_TEXT = 200
        private val app = Regex("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+")
        private val key = Regex("[a-z_]{1,32}")

        /** Reads a job's body. An extra, missing or wrong field refuses the whole command. */
        fun parse(body: Any?): Command {
            val fields = body as? Map<*, *> ?: throw bad()
            fun only(name: String): String {
                if (fields.keys != setOf("do", name)) throw bad()
                return fields[name] as? String ?: throw bad()
            }
            return when (fields["do"]) {
                "status" -> if (fields.size == 1) Status else throw bad()
                "apps" -> if (fields.size == 1) Apps else throw bad()
                "open" -> Open(only("app").takeIf { it.length <= 255 && app.matches(it) } ?: throw bad())
                "key" -> Press(only("key").takeIf(key::matches) ?: throw bad())
                "say" -> {
                    val text = only("text")
                    if (text.codePointCount(0, text.length) > LONGEST_TEXT) throw bad()
                    Say(cleanLine(text, LONGEST_TEXT).ifEmpty { throw bad() })
                }
                is String -> throw BadCommand("not_supported")
                else -> throw bad()
            }
        }

        private fun bad() = BadCommand("bad_request")
    }
}
