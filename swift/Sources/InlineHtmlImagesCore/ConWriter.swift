import Foundation

/// Console colorized output.
///
/// Color is specified inline using %BF where B=background and F=foreground hex color,
/// same codes as the Windows / C# version:
///
///     00 Black           08 DarkGray
///     01 DarkBlue        09 Blue
///     02 DarkGreen       0a Green
///     03 DarkCyan        0b Cyan
///     04 DarkRed         0c Red
///     05 DarkMagenta     0d Magenta
///     06 DarkYellow      0e Yellow
///     07 Gray            0f White
///
/// Rendered with ANSI escape codes. Background 0 (black) and foreground 7/f (gray/white) map
/// to the terminal's default colors so text stays readable on light themes.
/// "%%" prints one '%'; a '%' not followed by two hex digits prints as-is.
/// Colors are disabled when output is not a terminal or NO_COLOR is set.
///
/// Author: Dennis Lang - https://landenlabs.com/
/// This file is part of InlineHtmlImages, GNU General Public License v3 or later.
public enum ConWriter {
    private static let fg = [30, 34, 32, 36, 31, 35, 33, 39, 90, 94, 92, 96, 91, 95, 93, 39]
    private static let bg = [49, 44, 42, 46, 41, 45, 43, 47, 100, 104, 102, 106, 101, 105, 103, 107]

    nonisolated(unsafe) public static var useColor: Bool = {
        let env = ProcessInfo.processInfo.environment
        return isatty(STDOUT_FILENO) != 0 && env["NO_COLOR"] == nil && env["TERM"] != "dumb"
    }()

    /// Escape '%' in user supplied text (file names, error messages) so it prints literally.
    public static func esc(_ str: String?) -> String {
        (str ?? "").replacingOccurrences(of: "%", with: "%%")
    }

    private static func hexValue(_ c: Character) -> Int? {
        guard c.isASCII, let v = c.hexDigitValue else { return nil }
        return v
    }

    /// Convert inline %BF color codes to ANSI (or strip them).
    public static func colorize(_ str: String, color: Bool = ConWriter.useColor) -> String {
        let chars = Array(str)
        var out = ""
        out.reserveCapacity(chars.count + 16)
        var colored = false
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c != "%" {
                out.append(c)
                i += 1
            } else if i + 1 < chars.count, chars[i + 1] == "%" {
                out.append("%")
                i += 2
            } else if i + 2 < chars.count, let hi = hexValue(chars[i + 1]), let lo = hexValue(chars[i + 2]) {
                if color {
                    out += "\u{1B}[\(bg[hi]);\(fg[lo])m"
                    colored = true
                }
                i += 3
            } else {
                out.append("%")
                i += 1
            }
        }
        if colored { out += "\u{1B}[0m" }
        return out
    }

    public static func colorizeLine(_ str: String) {
        print(colorize(str))
    }
}
