using System.Security.Cryptography;

namespace InlineHtmlImages_NS;

/// <summary>
/// ConvertData - Helper class with static method to perform base64 conversion
/// on one or more files.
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
internal static class ConvertData
{
    /// <summary>
    /// Encode/Decode data files into base64 character stream.
    /// Input can contain simple wildcard '*' or '?'.
    /// If output contains '*' it is replaced with input filename, excluding extension.
    /// Ex:  InlineHtmlImages -toB64 -in *.png -out b64\*.png
    ///
    /// Files are streamed through a base64 transform so memory use stays constant
    /// regardless of file size.
    /// </summary>
    /// <returns>0 if every file converted, 1 if any failed or nothing matched.</returns>
    public static int B64Convert(string inFilePat, string outFilePat, bool toB64)
    {
        // Escape braces so file names containing { or } don't break string.Format.
        string outFmt = outFilePat.Replace("{", "{{").Replace("}", "}}");
        outFmt = outFmt.Contains('*') ? outFmt.Replace("*", "{0}") : outFmt + "{0}";
        if (!Path.GetFileName(outFmt).Contains('.'))
            outFmt += "{1}";

        string inDir = Path.GetDirectoryName(inFilePat) is { Length: > 0 } dir ? dir : ".";
        string inPat = Path.GetFileName(inFilePat);

        int converted = 0, failed = 0;
        try
        {
            foreach (string inFile in Directory.EnumerateFiles(inDir, inPat))
            {
                string outFile = string.Format(outFmt, Path.GetFileNameWithoutExtension(inFile), Path.GetExtension(inFile));
                try
                {
                    long inLen, outLen;
                    using (FileStream input = File.OpenRead(inFile))
                    using (FileStream output = File.Create(outFile))
                    {
                        using ICryptoTransform transform = toB64
                            ? new ToBase64Transform()
                            : new FromBase64Transform(FromBase64TransformMode.IgnoreWhiteSpaces);
                        using (var crypto = new CryptoStream(output, transform, CryptoStreamMode.Write, leaveOpen: true))
                        {
                            input.CopyTo(crypto);
                        }
                        inLen = input.Length;
                        outLen = output.Length;
                    }

                    double ratio = inLen == 0 ? 0 : (double)outLen / inLen;
                    ConWriter.ColorizeLine(string.Format(" %0a{0}%0f {1} to {2} inSize:{3:N0}  outSize:{4:N0}  percent:{5:P1}",
                        toB64 ? "Encoded" : "Decoded", ConWriter.Esc(inFile), ConWriter.Esc(outFile), inLen, outLen, ratio));
                    converted++;
                }
                catch (DirectoryNotFoundException dex)
                {
                    failed++;
                    ConWriter.ColorizeLine($"%0c  {ConWriter.Esc(dex.Message)}%0f\n  Verify directory path exists");
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or FormatException or CryptographicException)
                {
                    failed++;
                    ConWriter.ColorizeLine($"%0c  Failed to convert {ConWriter.Esc(inFile)} to {ConWriter.Esc(outFile)}, error:{ConWriter.Esc(ex.Message)}%0f\n");
                }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
        {
            ConWriter.ColorizeLine($"%0c  {ConWriter.Esc(ex.Message)}%0f\n  Verify directory path exists");
            return 1;
        }

        if (converted + failed == 0)
        {
            ConWriter.ColorizeLine($"%0c  No files match {ConWriter.Esc(inFilePat)}%0f");
            return 1;
        }
        return failed == 0 ? 0 : 1;
    }
}
