package com.landenlabs.inlinehtmlimages

import com.landenlabs.inlinehtmlimages.ConWriter.colorizeLine
import com.landenlabs.inlinehtmlimages.ConWriter.esc
import kotlin.system.exitProcess

/**
 * InlineHtmlImages - convert html image references to inlined base64 character streams.
 *
 * Kotlin port of the C# version.
 * Author: Dennis Lang - https://landenlabs.com/
 *
 * This file is part of InlineHtmlImages.
 *
 * InlineHtmlImages is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * InlineHtmlImages is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * The GNU General Public License: <http://www.gnu.org/licenses/>.
 */
private enum class Command { ENCODE, EXTRACT, SUMMARY, TO_BASE64, FROM_BASE64 }

private val HELP_TEXT = """
    |%0aDes:  Convert HTML image references to inlined base64 images %0f
    |%0eOptions:%0f
    |   -in <inputFile.html>   ;
    |   -out <outputFile.html> ;
    |   -embed                 ; Encode images into html (default)
    |   -exclude <pat>         ; Used with embed to exclude some images
    |                          ;  from being embedded, ex -exclude 'foo.png|*.gif'
    |                          ;  Can specify multiple exclude options
    |   -extract               ; Extract encoded image from html
    |   -summary               ; List image tag info
    |   -ok                    ; Okay to over write output files
    |   -threads <n>           ; Max threads used to optimize images (default #cpus)
    |   -help                  ; help
    |
    |   -toB64                 ; Encode raw input data to base64
    |   -fromB64               ; Decode base64 input data
    |
    |%0eExamples:%0f
    | ; Inline HTML images referenced in helpOrg.html
    | %0ainlinehtmlimages%0f -embed    -in helpOrg.html -out helpInlined.html
    |
    | ; Reverse inlined HTML and get original images back
    | %0ainlinehtmlimages%0f -extract  -in helpInlined.html -out helpNew.html
    |
    | ; Encode PNG images into base64 character stream (quote the wildcards)
    | %0ainlinehtmlimages%0f -toB64   -in '*.png' -out 'b64/*.png'
    | %0ainlinehtmlimages%0f -toB64   -in '*.png' -out '*.b64'
    | %0ainlinehtmlimages%0f -fromB64 -in '*.b64' -out '*.png'
    |
""".trimMargin()

fun runCli(args: Array<String>): Int {
    val cmdArgs = Arguments(args, foldArgToLowercase = true)

    if (cmdArgs.isEmpty() || cmdArgs.containsKey("help")) {
        colorizeLine("\n\n${ConvertHtml.title}\n\n$HELP_TEXT")
        return 0
    }

    val inFiles = cmdArgs.takeValues("in")
    if (inFiles == null) {
        colorizeLine("\n %0cError%0f - All commands require %0a-in <inHtml>%0f parameter, see -help\n")
        return 1
    }
    val outFiles = cmdArgs.takeValues("out").orEmpty()

    val convertHtml = ConvertHtml()
    var command = Command.ENCODE
    var excludeList: List<String>? = null

    for ((key, values) in cmdArgs) {
        when {
            key.startsWith("extract") || key.startsWith("decode") -> command = Command.EXTRACT
            key.startsWith("embed") || key.startsWith("encode") -> command = Command.ENCODE
            key.startsWith("summary") -> command = Command.SUMMARY
            key.startsWith("tob64") -> command = Command.TO_BASE64
            key.startsWith("fromb64") -> command = Command.FROM_BASE64
            key.startsWith("exclud") -> excludeList = values
            key.startsWith("ok") -> convertHtml.okayToOverwrite = true
            key.startsWith("thread") && (values.last().toIntOrNull() ?: 0) > 0 -> convertHtml.maxThreads = values.last().toInt()
            else -> colorizeLine(" %0eWarning%0f - unknown option -${esc(key)} ignored")
        }
    }

    if (command != Command.SUMMARY) {
        if (outFiles.isEmpty()) {
            colorizeLine(
                when (command) {
                    Command.ENCODE -> "\n %0cError%0f - Inline(encoding) HTML images requires %0a-out <outHtml>%0f parameter, see -help\n"
                    Command.EXTRACT -> "\n %0cError%0f - Extracting(decoding) HTML images requires %0a-out <outHtml>%0f parameter, see -help\n"
                    Command.TO_BASE64 -> "\n %0cError%0f  -toB64 requires %0a-out <outPathPattern>%0f parameter, see -help\n"
                    else -> "\n %0cError%0f  -fromB64 requires %0a-out <outPathPattern>%0f parameter, see -help\n"
                },
            )
            return 1
        }
        if (outFiles.size != inFiles.size) {
            colorizeLine(
                " %0eWarning%0f - ${inFiles.size} -in and ${outFiles.size} -out values, only " +
                    "${minOf(inFiles.size, outFiles.size)} pairs processed",
            )
        }
    }

    // TODO - let user select setImageAlt / optimizeImage.
    val setImageAlt = true
    val optimizeImage = true

    var exitStatus = 0
    if (command == Command.SUMMARY) {
        for (inFile in inFiles) exitStatus = exitStatus or convertHtml.summaryOfImagesInHtml(inFile)
    } else {
        for ((inFile, outFile) in inFiles.zip(outFiles)) {
            exitStatus = exitStatus or when (command) {
                Command.ENCODE -> convertHtml.encodeImagesInHtml(inFile, outFile, excludeList, setImageAlt, optimizeImage)
                Command.EXTRACT -> convertHtml.extractImagesInHtml(inFile, outFile)
                Command.TO_BASE64 -> ConvertData.b64Convert(inFile, outFile, toB64 = true)
                else -> ConvertData.b64Convert(inFile, outFile, toB64 = false)
            }
        }
    }
    return exitStatus
}

fun main(args: Array<String>) {
    // No display / macOS Dock icon needed for the java.awt image code.
    System.setProperty("java.awt.headless", "true")
    val status = runCli(args)
    System.out.flush()
    exitProcess(status)
}
