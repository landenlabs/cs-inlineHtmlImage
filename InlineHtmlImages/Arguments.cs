using System.Text.RegularExpressions;

namespace InlineHtmlImages_NS;

/// <summary>
/// Arguments class - Parse command line arguments into a dictonary.
///
/// Use properties Keys and Values and/or methods TryGetValue and ContainsKey
/// to access parsed commands.
///
/// Valid input command parameters syntax:
///  [-,/,--]param[ =][["']value["']]
///
/// Examples:
///  -param1 value1 --param2 /param3="Test-:-work"  /param4=happy -param5 '--=nice=--'
///
/// Code from CodeProject "C#/.NET Command Line Arguments Parser"
/// By GriffonRL, covered by MIT license.
///
/// http://www.codeproject.com/KB/recipes/command_line.aspx
///
/// Modified by Dennis Lang - 2014
/// https://landenlabs.com/
///
/// ========== License ==========
/// This file is part of InlineHtmlImages.
///
/// InlineHtmlImages is free software: you can redistribute it and/or modify
/// it under the terms of the GNU General Public License as published by
/// the Free Software Foundation, either version 3 of the License, or
/// (at your option) any later version.
///
/// InlineHtmlImages is distributed in the hope that it will be useful,
/// but WITHOUT ANY WARRANTY; without even the implied warranty of
/// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
/// GNU General Public License for more details.
///
/// The GNU General Public License: <http://www.gnu.org/licenses/>.
/// </summary>
public sealed partial class Arguments : Dictionary<string, List<string>>
{
    [GeneratedRegex(@"^-{1,2}|^/|[=]")]
    private static partial Regex Splitter();

    [GeneratedRegex(@"^'(?<a>[^']+)'|^""(?<a>[^""]+)""|^(?<a>[^'""]+)$")]
    private static partial Regex QuoteRemover();

    /// <summary>
    /// Parse arguments into two dictionaries.
    /// This dictionary gets the parsed arguments and rawArgs gets any arguments with no switch.
    /// The rawArgs dictionary is stored with key of the previous valid parameters.
    ///
    /// Ex:    /par1 value1  value2 value3 /par2 value4 value5
    ///   Arguments Dictionary
    ///      [par1] = value1
    ///      [par2] = value4
    ///   RawArgs Dictionary
    ///      [par1] = List[value2, value3]
    ///      [par2] = value5
    /// </summary>
    public Arguments(IEnumerable<string> args, bool foldArgToLowercase, Dictionary<string, List<string>>? rawArgs = null)
    {
        string? parameter = null;
        string lastParameter = string.Empty;

        foreach (string txt in args)
        {
            // Look for new parameters (-,/ or --) and a possible enclosed value (=)
            string[] parts = Splitter().Split(txt, 3);
            string[] goodParts = Array.FindAll(parts, s => !string.IsNullOrEmpty(s));
            if (goodParts.Length == 0)
                continue;

            if (parts.Length == 1)
            {
                // Found a value (for the last parameter found (space separator))
                if (parameter is not null)
                {
                    Append(parameter, Unquote(goodParts[0]));
                    parameter = null;
                }
                else if (rawArgs is not null)
                {
                    if (!rawArgs.TryGetValue(lastParameter, out var list))
                        rawArgs[lastParameter] = list = [];
                    list.Add(txt);
                }
                continue;
            }

            // Parameter, optionally with enclosed value: -parm=value --parm=value /parm=value
            // The last parameter is still waiting. With no value, set it to true.
            if (parameter is not null)
                TryAdd(parameter, ["true"]);

            lastParameter = parameter = foldArgToLowercase ? goodParts[0].ToLowerInvariant() : goodParts[0];

            // Remove possible enclosing characters (",')
            if (goodParts.Length > 1)
            {
                Append(parameter, Unquote(goodParts[1]));
                parameter = null;
            }
        }

        // In case a parameter is still waiting
        if (parameter is not null)
            TryAdd(parameter, ["true"]);
    }

    private static string Unquote(string value) => QuoteRemover().Replace(value, "${a}");

    private void Append(string key, string value)
    {
        if (!TryGetValue(key, out var list))
            this[key] = list = [];
        list.Add(value);
    }

    /// <summary>
    /// Gets the value associated with the specified key.
    /// If found, also removes it from Dictionary.
    /// </summary>
    public bool TryGetValueAndRemove(string key, [System.Diagnostics.CodeAnalysis.NotNullWhen(true)] out List<string>? value)
        => Remove(key, out value);
}
