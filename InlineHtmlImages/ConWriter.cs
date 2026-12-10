using System.Globalization;

namespace InlineHtmlImages_NS;

/// <summary>
/// Console colorized output writer.
///
/// Two main methods to colorize console output:
///    public static void ColorizeLine(string str)
///    public void WriteLine(ConColors conColors, string outMsg)
///
/// Use the first as a static method to colorize text on the console.
/// Color is specified using %bf  where b=background and f=foreground color.
/// See ColorizeLine for color codes.
///
/// Use WriteLine and optionally CreateFile to use to stream either to
/// the console or redirect to a file.
///
/// Author: Dennis Lang - 2014
/// https://landenlabs.com/
///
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
public sealed class ConWriter : IDisposable
{
    public class ConColors
    {
        public ConsoleColor Fg { get; init; }
        public ConsoleColor Bg { get; init; }

        public virtual void Apply()
        {
            Console.ForegroundColor = Fg;
            Console.BackgroundColor = Bg;
        }
    }

    public sealed class ConFgColor : ConColors
    {
        public override void Apply() => Console.ForegroundColor = Fg;
    }

    private static readonly ConColors DefColors = new() { Fg = Console.ForegroundColor, Bg = Console.BackgroundColor };

    private TextWriter? writer;
    private bool isColorChanged;

    public ConWriter() => Console.CancelKeyPress += OnCancelKeyPress;

    private static void OnCancelKeyPress(object? sender, ConsoleCancelEventArgs e)
    {
        // Reset console colors when control-c pressed.
        Console.ResetColor();
        Console.WriteLine(" ");
    }

    public void CreateFile(string outFile)
    {
        writer?.Dispose();
        writer = new StreamWriter(outFile, append: false);
    }

    public void WriteLine(string outMsg)
    {
        if (writer is not null)
        {
            writer.WriteLine(outMsg);
            return;
        }

        if (isColorChanged)
        {
            isColorChanged = false;
            DefColors.Apply();
        }
        Console.WriteLine(outMsg);
    }

    public void WriteLine(ConColors conColors, string outMsg)
    {
        if (writer is not null)
        {
            writer.WriteLine(outMsg);
            return;
        }

        isColorChanged = true;
        conColors.Apply();
        Console.WriteLine(outMsg);
    }

    public void Dispose()
    {
        Console.CancelKeyPress -= OnCancelKeyPress;
        writer?.Dispose();
        writer = null;
    }

    /// <summary>
    /// Escape '%' in user supplied text (file names, exception messages) so it
    /// is printed literally by <see cref="ColorizeLine"/>. Ex: "a%20b.png"
    /// </summary>
    public static string Esc(string? str) => str?.Replace("%", "%%") ?? string.Empty;

    /// <summary>
    /// Output console text with inline colorization via %BF B=background, F=foreground
    ///
    /// Color hex codes (%0c = red foreground, %1c - red foreground dark blue background)
    ///     ---- Hex Color Values ---
    ///     00 Black           08 DarkGray
    ///     01 DarkBlue        09 Blue
    ///     02 DarkGreen       0a Green
    ///     03 DarkCyan        0b Cyan
    ///     04 DarkRed         0c Red
    ///     05 DarkMagenta     0d Magenta
    ///     06 DarkYellow      0e Yellow
    ///     07 Gray            0f White
    ///
    ///  "%%" prints a single '%'. A '%' not followed by two hex digits is printed as-is.
    ///
    ///  Example (Red Hello, Green World):
    ///    ConWriter.ColorizeLine("%0cHello %0aWorld%0f");
    /// </summary>
    public static void ColorizeLine(string str)
    {
        ConsoleColor bg = Console.BackgroundColor;
        ConsoleColor fg = Console.ForegroundColor;
        TextWriter output = Console.Out;

        try
        {
            int begIdx = 0;
            int endIdx;
            while ((endIdx = str.IndexOf('%', begIdx)) != -1)
            {
                output.Write(str.AsSpan(begIdx, endIdx - begIdx));

                if (endIdx + 1 < str.Length && str[endIdx + 1] == '%')
                {
                    output.Write('%');
                    begIdx = endIdx + 2;
                }
                else if (endIdx + 2 < str.Length
                    && byte.TryParse(str.AsSpan(endIdx + 1, 2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out byte hex))
                {
                    Console.BackgroundColor = (ConsoleColor)(hex >> 4);
                    Console.ForegroundColor = (ConsoleColor)(hex & 0x0f);
                    begIdx = endIdx + 3;
                }
                else
                {
                    output.Write('%');
                    begIdx = endIdx + 1;
                }
            }

            output.WriteLine(str.AsSpan(begIdx));
        }
        finally
        {
            Console.BackgroundColor = bg;
            Console.ForegroundColor = fg;
        }
    }
}
