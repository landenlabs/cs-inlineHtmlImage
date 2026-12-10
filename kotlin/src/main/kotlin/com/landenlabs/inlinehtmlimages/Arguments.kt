package com.landenlabs.inlinehtmlimages

import java.util.regex.Pattern

/**
 * Parse command line arguments into a map of parameter -> values.
 *
 * Valid input command parameters syntax:
 *   [-,--]param[ =][["']value["']]     (also /param on Windows)
 *
 * Examples:
 *   -param1 value1 --param2 -param4=happy -param5 '--=nice=--'
 *
 * Ported from the C# version (originally CodeProject "C#/.NET Command Line Arguments Parser"
 * by GriffonRL, MIT license). Modified by Dennis Lang - https://landenlabs.com/
 *
 * Arguments without a switch are collected in [rawArgs] keyed by the previous parameter.
 *
 * This file is part of InlineHtmlImages, GNU General Public License v3 or later.
 */
class Arguments(
    args: Array<String>,
    foldArgToLowercase: Boolean,
    val rawArgs: MutableMap<String, MutableList<String>> = linkedMapOf(),
    allowSlashSwitch: Boolean = isWindows,
) : LinkedHashMap<String, MutableList<String>>() {

    init {
        // '/' is only a switch prefix on Windows; elsewhere it starts an absolute path.
        val splitter = if (allowSlashSwitch) SPLITTER_WIN else SPLITTER_UNIX
        var parameter: String? = null
        var lastParameter = ""

        for (txt in args) {
            val parts = splitter.split(txt, 3)
            val goodParts = parts.filter { it.isNotEmpty() }
            if (goodParts.isEmpty()) continue

            if (parts.size == 1) {
                // Found a value (for the last parameter found, space separator)
                if (parameter != null) {
                    append(parameter, unquote(goodParts[0]))
                    parameter = null
                } else {
                    rawArgs.getOrPut(lastParameter) { mutableListOf() }.add(txt)
                }
                continue
            }

            // Parameter, optionally with enclosed value: -parm=value --parm=value
            // The last parameter is still waiting. With no value, set it to true.
            parameter?.let { putIfAbsent(it, mutableListOf("true")) }

            val name = if (foldArgToLowercase) goodParts[0].lowercase() else goodParts[0]
            parameter = name
            lastParameter = name

            if (goodParts.size > 1) {
                append(name, unquote(goodParts[1]))
                parameter = null
            }
        }

        // In case a parameter is still waiting
        parameter?.let { putIfAbsent(it, mutableListOf("true")) }
    }

    private fun append(key: String, value: String) {
        getOrPut(key) { mutableListOf() }.add(value)
    }

    /** Get the values for [key] and remove it from the map. */
    fun takeValues(key: String): MutableList<String>? = remove(key)

    companion object {
        val isWindows: Boolean = System.getProperty("os.name").orEmpty().startsWith("Windows", ignoreCase = true)

        private val SPLITTER_WIN: Pattern = Pattern.compile("^-{1,2}|^/|[=]")
        private val SPLITTER_UNIX: Pattern = Pattern.compile("^-{1,2}|[=]")
        private val QUOTE_REMOVER = Regex("""^'(?<a>[^']+)'|^"(?<a2>[^"]+)"|^(?<a3>[^'"]+)$""")

        private fun unquote(value: String): String =
            QUOTE_REMOVER.replace(value) { m ->
                m.groups["a"]?.value ?: m.groups["a2"]?.value ?: m.groups["a3"]?.value ?: m.value
            }
    }
}
