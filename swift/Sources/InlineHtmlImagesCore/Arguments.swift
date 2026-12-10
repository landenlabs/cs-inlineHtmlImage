import Foundation

/// Parse command line arguments into parameter -> values.
///
/// Valid input command parameters syntax:
///   [-,--]param[ =][["']value["']]     (also /param when allowSlashSwitch, Windows style)
///
/// Examples:
///   -param1 value1 --param2 -param4=happy -param5 '--=nice=--'
///
/// Ported from the C# version (originally CodeProject "C#/.NET Command Line Arguments Parser"
/// by GriffonRL, MIT license). Modified by Dennis Lang - https://landenlabs.com/
///
/// Arguments without a switch are collected in `rawArgs` keyed by the previous parameter.
/// This file is part of InlineHtmlImages, GNU General Public License v3 or later.
public struct Arguments {
    /// Parameters in the order first seen.
    public private(set) var keys: [String] = []
    public private(set) var values: [String: [String]] = [:]
    public private(set) var rawArgs: [String: [String]] = [:]

    public var isEmpty: Bool { keys.isEmpty }
    public subscript(key: String) -> [String]? { values[key] }

    public init(_ args: [String], foldToLowercase: Bool, allowSlashSwitch: Bool = false) {
        var parameter: String?
        var lastParameter = ""

        for txt in args {
            let parts = Self.split(txt, allowSlashSwitch: allowSlashSwitch)
            let goodParts = parts.filter { !$0.isEmpty }
            if goodParts.isEmpty { continue }

            if parts.count == 1 {
                // Found a value (for the last parameter found, space separator)
                if let param = parameter {
                    append(param, Self.unquote(goodParts[0]))
                    parameter = nil
                } else {
                    rawArgs[lastParameter, default: []].append(txt)
                }
                continue
            }

            // Parameter, optionally with enclosed value: -parm=value --parm=value
            // The last parameter is still waiting. With no value, set it to true.
            if let param = parameter, values[param] == nil { append(param, "true") }

            let name = foldToLowercase ? goodParts[0].lowercased() : goodParts[0]
            parameter = name
            lastParameter = name

            if goodParts.count > 1 {
                append(name, Self.unquote(goodParts[1]))
                parameter = nil
            }
        }

        // In case a parameter is still waiting
        if let param = parameter, values[param] == nil { append(param, "true") }
    }

    private mutating func append(_ key: String, _ value: String) {
        if values[key] == nil { keys.append(key) }
        values[key, default: []].append(value)
    }

    /// Get the values for `key` and remove it.
    public mutating func takeValues(_ key: String) -> [String]? {
        guard let v = values.removeValue(forKey: key) else { return nil }
        keys.removeAll { $0 == key }
        return v
    }

    /// Same result as the C# Regex.Split(txt, 3) with pattern  ^-{1,2}|^/|[=]
    static func split(_ txt: String, allowSlashSwitch: Bool) -> [String] {
        var parts: [String] = []
        var rest = Substring(txt)
        if rest.hasPrefix("--") {
            parts.append("")
            rest = rest.dropFirst(2)
        } else if rest.hasPrefix("-") || (allowSlashSwitch && rest.hasPrefix("/")) {
            parts.append("")
            rest = rest.dropFirst()
        }
        while parts.count < 2, let eq = rest.firstIndex(of: "=") {
            parts.append(String(rest[..<eq]))
            rest = rest[rest.index(after: eq)...]
        }
        parts.append(String(rest))
        return parts
    }

    /// Remove enclosing ' or " quotes.
    static func unquote(_ value: String) -> String {
        if value.count >= 3, let q = value.first, q == "'" || q == "\"",
           let close = value.dropFirst().firstIndex(of: q), close > value.index(after: value.startIndex) {
            return String(value[value.index(after: value.startIndex)..<close]) + value[value.index(after: close)...]
        }
        return value
    }
}
