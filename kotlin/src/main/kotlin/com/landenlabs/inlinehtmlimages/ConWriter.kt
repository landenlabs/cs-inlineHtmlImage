package com.landenlabs.inlinehtmlimages

import java.io.PrintStream

/**
 * Console colorized output.
 *
 * Color is specified inline using %BF where B=background and F=foreground hex color,
 * same codes as the Windows / C# version:
 *
 *     00 Black           08 DarkGray
 *     01 DarkBlue        09 Blue
 *     02 DarkGreen       0a Green
 *     03 DarkCyan        0b Cyan
 *     04 DarkRed         0c Red
 *     05 DarkMagenta     0d Magenta
 *     06 DarkYellow      0e Yellow
 *     07 Gray            0f White
 *
 * Rendered with ANSI escape codes. Background 0 (black) and foreground 7/f (gray/white) map
 * to the terminal's default colors so text stays readable on light themes.
 * "%%" prints one '%'; a '%' not followed by two hex digits prints as-is.
 * Colors are disabled when output is not a terminal or NO_COLOR is set.
 *
 * Author: Dennis Lang - https://landenlabs.com/
 * This file is part of InlineHtmlImages, GNU General Public License v3 or later.
 */
object ConWriter {
    private val FG = intArrayOf(30, 34, 32, 36, 31, 35, 33, 39, 90, 94, 92, 96, 91, 95, 93, 39)
    private val BG = intArrayOf(49, 44, 42, 46, 41, 45, 43, 47, 100, 104, 102, 106, 101, 105, 103, 107)

    var useColor: Boolean = detectColor()

    private fun detectColor(): Boolean {
        if (System.getenv("NO_COLOR") != null || System.getenv("TERM") == "dumb") return false
        val console = System.console() ?: return false
        // Java 22+ returns a Console even when redirected; isTerminal() tells the truth.
        return try {
            console.javaClass.getMethod("isTerminal").invoke(console) as Boolean
        } catch (_: ReflectiveOperationException) {
            true
        }
    }

    /** Escape '%' in user supplied text (file names, error messages) so it prints literally. */
    fun esc(str: String?): String = str?.replace("%", "%%") ?: ""

    /** Convert inline %BF color codes to ANSI (or strip them). */
    fun colorize(str: String, color: Boolean = useColor): String {
        val sb = StringBuilder(str.length + 16)
        var colored = false
        var beg = 0
        while (true) {
            val end = str.indexOf('%', beg)
            if (end < 0) break
            sb.append(str, beg, end)
            val hex = if (end + 2 < str.length && isHex(str[end + 1]) && isHex(str[end + 2]))
                str.substring(end + 1, end + 3).toInt(16) else null
            when {
                end + 1 < str.length && str[end + 1] == '%' -> { sb.append('%'); beg = end + 2 }
                hex != null -> {
                    if (color) {
                        sb.append("\u001b[").append(BG[hex shr 4]).append(';').append(FG[hex and 15]).append('m')
                        colored = true
                    }
                    beg = end + 3
                }
                else -> { sb.append('%'); beg = end + 1 }
            }
        }
        sb.append(str, beg, str.length)
        if (colored) sb.append("\u001b[0m")
        return sb.toString()
    }

    private fun isHex(c: Char) = c in '0'..'9' || c in 'a'..'f' || c in 'A'..'F'

    fun colorizeLine(str: String, out: PrintStream = System.out) = out.println(colorize(str))
}
