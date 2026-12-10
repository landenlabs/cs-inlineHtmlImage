namespace InlineHtmlImages_NS;

/// <summary>
/// InlineHtmlImages - convert html image references to inlined base64 character streams.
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
internal static class Program
{
    private enum Command { Encode, Extract, Summary, ToBase64, FromBase64 }

    private const string HelpText = """
        %0aDes:  Convert HTML image references to inlined base64 images %0f
        %0eOptions:%0f
           -in <inputFile.html>   ;
           -out <outputFile.html> ;
           -embed                 ; Encode images into html (default)
           -exclude <pat>         ; Used with embed to exclude some images
                                  ;  from being embedded, ex -exclude 'foo.png|*.gif'
                                  ;  Can specify multiple exclude options
           -extract               ; Extract encoded image from html
           -summary               ; List image tag info
           -ok                    ; Okay to over write output files
           -threads <n>           ; Max threads used to optimize images (default #cpus)
           -help                  ; help

           -toB64                 ; Encode raw input data to base64
           -fromB64               ; Decode base64 input data

        %0eExamples:%0f
         ; Inline HTML images referenced in helpOrg.html
         %0aInlineHtmlImages%0f -embed    -in helpOrg.html -out helpInlined.html

         ; Reverse inlined HTML and get original images back
         %0aInlineHtmlImages%0f -extract  -in helpInlined.html -out helpNew.html

         ; Encode PNG images into base64 character stream
         %0aInlineHtmlImages%0f -toB64   -in *.png -out b64\*.png
         %0aInlineHtmlImages%0f -toB64   -in *.png -out *.b64
         %0aInlineHtmlImages%0f -fromB64 -in *.b64 -out *.png

        """;

    private static int Main(string[] args)
    {
        var cmdArgs = new Arguments(args, foldArgToLowercase: true);

        if (cmdArgs.Count == 0 || cmdArgs.ContainsKey("help"))
        {
            ConWriter.ColorizeLine("\n\n" + ConvertHtml.GetTitle() + "\n\n" + HelpText);
            return 0;
        }

        if (!cmdArgs.TryGetValueAndRemove("in", out List<string>? inFiles))
        {
            ConWriter.ColorizeLine("\n %0cError%0f - All commands require %0a-in <inHtml>%0f parameter, see -help\n");
            return 1;
        }
        cmdArgs.TryGetValueAndRemove("out", out List<string>? outFiles);
        outFiles ??= [];

        var convertHtml = new ConvertHtml();
        Command command = Command.Encode;
        List<string>? excludeList = null;

        foreach (var (key, values) in cmdArgs)
        {
            if (key.StartsWith("extract") || key.StartsWith("decode"))
                command = Command.Extract;
            else if (key.StartsWith("embed") || key.StartsWith("encode"))
                command = Command.Encode;
            else if (key.StartsWith("summary"))
                command = Command.Summary;
            else if (key.StartsWith("tob64"))
                command = Command.ToBase64;
            else if (key.StartsWith("fromb64"))
                command = Command.FromBase64;
            else if (key.StartsWith("exclud"))
                excludeList = values;
            else if (key.StartsWith("ok"))
                convertHtml.OkayToOverwrite = true;
            else if (key.StartsWith("thread") && int.TryParse(values[^1], out int threads) && threads > 0)
                convertHtml.MaxThreads = threads;
            else
                ConWriter.ColorizeLine($" %0eWarning%0f - unknown option -{ConWriter.Esc(key)} ignored");
        }

        if (command != Command.Summary)
        {
            if (outFiles.Count == 0)
            {
                ConWriter.ColorizeLine(command switch
                {
                    Command.Encode => "\n %0cError%0f - Inline(encoding) HTML images requires %0a-out <outHtml>%0f parameter, see -help\n",
                    Command.Extract => "\n %0cError%0f - Extracting(decoding) HTML images requires %0a-out <outHtml>%0f parameter, see -help\n",
                    Command.ToBase64 => "\n %0cError%0f  -toB64 requires %0a-out <outPathPattern>%0f parameter, see -help\n",
                    _ => "\n %0cError%0f  -fromB64 requires %0a-out <outPathPattern>%0f parameter, see -help\n",
                });
                return 1;
            }
            if (outFiles.Count != inFiles.Count)
                ConWriter.ColorizeLine($" %0eWarning%0f - {inFiles.Count} -in and {outFiles.Count} -out values, only {Math.Min(inFiles.Count, outFiles.Count)} pairs processed");
        }

        // TODO - let user select setImageAlt / optimizeImage, and how many shares are too many to inline.
        const bool setImageAlt = true;
        const bool optimizeImage = true;

        int exitStatus = 0;
        if (command == Command.Summary)
        {
            foreach (string inFile in inFiles)
                exitStatus |= convertHtml.SummaryOfImagesInHTML(inFile);
        }
        else
        {
            foreach (var (inFile, outFile) in inFiles.Zip(outFiles))
            {
                exitStatus |= command switch
                {
                    Command.Encode => convertHtml.EncodeImagesInHTML(inFile, outFile, excludeList, setImageAlt, optimizeImage),
                    Command.Extract => convertHtml.ExtractImagesInHTML(inFile, outFile),
                    Command.ToBase64 => ConvertData.B64Convert(inFile, outFile, toB64: true),
                    _ => ConvertData.B64Convert(inFile, outFile, toB64: false),
                };
            }
        }

        return exitStatus;
    }
}
