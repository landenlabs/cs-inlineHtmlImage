import Foundation

/// InlineHtmlImages - convert html image references to inlined base64 character streams.
///
/// Swift (macOS) port of the C# version.
/// Author: Dennis Lang - https://landenlabs.com/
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
public enum InlineHtmlImagesCLI {
    enum Command { case encode, extract, summary, toBase64, fromBase64 }

    static let helpText = """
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
         %0ainlinehtmlimages%0f -embed    -in helpOrg.html -out helpInlined.html

         ; Reverse inlined HTML and get original images back
         %0ainlinehtmlimages%0f -extract  -in helpInlined.html -out helpNew.html

         ; Encode PNG images into base64 character stream (quote the wildcards)
         %0ainlinehtmlimages%0f -toB64   -in '*.png' -out 'b64/*.png'
         %0ainlinehtmlimages%0f -toB64   -in '*.png' -out '*.b64'
         %0ainlinehtmlimages%0f -fromB64 -in '*.b64' -out '*.png'

        """

    /// Run the command line tool, returns the process exit status.
    public static func run(_ args: [String]) -> Int32 {
        var cmdArgs = Arguments(args, foldToLowercase: true)

        if cmdArgs.isEmpty || cmdArgs["help"] != nil {
            ConWriter.colorizeLine("\n\n\(ConvertHtml.title)\n\n\(helpText)")
            return 0
        }

        guard let inFiles = cmdArgs.takeValues("in") else {
            ConWriter.colorizeLine("\n %0cError%0f - All commands require %0a-in <inHtml>%0f parameter, see -help\n")
            return 1
        }
        let outFiles = cmdArgs.takeValues("out") ?? []

        let convertHtml = ConvertHtml()
        var command = Command.encode
        var excludeList: [String]?

        for key in cmdArgs.keys {
            let values = cmdArgs[key] ?? []
            if key.hasPrefix("extract") || key.hasPrefix("decode") { command = .extract }
            else if key.hasPrefix("embed") || key.hasPrefix("encode") { command = .encode }
            else if key.hasPrefix("summary") { command = .summary }
            else if key.hasPrefix("tob64") { command = .toBase64 }
            else if key.hasPrefix("fromb64") { command = .fromBase64 }
            else if key.hasPrefix("exclud") { excludeList = values }
            else if key.hasPrefix("ok") { convertHtml.okayToOverwrite = true }
            else if key.hasPrefix("thread"), let n = values.last.flatMap({ Int($0) }), n > 0 { convertHtml.maxThreads = n }
            else { ConWriter.colorizeLine(" %0eWarning%0f - unknown option -\(ConWriter.esc(key)) ignored") }
        }

        if command != .summary {
            if outFiles.isEmpty {
                switch command {
                case .encode:
                    ConWriter.colorizeLine("\n %0cError%0f - Inline(encoding) HTML images requires %0a-out <outHtml>%0f parameter, see -help\n")
                case .extract:
                    ConWriter.colorizeLine("\n %0cError%0f - Extracting(decoding) HTML images requires %0a-out <outHtml>%0f parameter, see -help\n")
                case .toBase64:
                    ConWriter.colorizeLine("\n %0cError%0f  -toB64 requires %0a-out <outPathPattern>%0f parameter, see -help\n")
                default:
                    ConWriter.colorizeLine("\n %0cError%0f  -fromB64 requires %0a-out <outPathPattern>%0f parameter, see -help\n")
                }
                return 1
            }
            if outFiles.count != inFiles.count {
                ConWriter.colorizeLine(" %0eWarning%0f - \(inFiles.count) -in and \(outFiles.count) -out values, only \(min(inFiles.count, outFiles.count)) pairs processed")
            }
        }

        // TODO - let user select setImageAlt / optimizeImage.
        let setImageAlt = true
        let optimizeImage = true

        var exitStatus: Int32 = 0
        if command == .summary {
            for inFile in inFiles { exitStatus |= convertHtml.summaryOfImagesInHtml(inFile: inFile) }
        } else {
            for (inFile, outFile) in zip(inFiles, outFiles) {
                switch command {
                case .encode:
                    exitStatus |= convertHtml.encodeImagesInHtml(inFile: inFile, outFile: outFile, excludeList: excludeList,
                                                                 addAlt: setImageAlt, optimizeImage: optimizeImage)
                case .extract:
                    exitStatus |= convertHtml.extractImagesInHtml(inFile: inFile, outFile: outFile)
                case .toBase64:
                    exitStatus |= ConvertData.b64Convert(inFilePat: inFile, outFilePat: outFile, toB64: true)
                default:
                    exitStatus |= ConvertData.b64Convert(inFilePat: inFile, outFilePat: outFile, toB64: false)
                }
            }
        }
        fflush(stdout)
        return exitStatus
    }
}
