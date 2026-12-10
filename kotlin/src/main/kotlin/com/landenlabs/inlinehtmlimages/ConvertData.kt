package com.landenlabs.inlinehtmlimages

import com.landenlabs.inlinehtmlimages.ConWriter.colorizeLine
import com.landenlabs.inlinehtmlimages.ConWriter.esc
import java.io.IOException
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.util.Base64

/**
 * ConvertData - base64 encode / decode one or more files.
 *
 * Author: Dennis Lang - https://landenlabs.com/
 * This file is part of InlineHtmlImages, GNU General Public License v3 or later.
 */
object ConvertData {
    /**
     * Encode/Decode data files into base64 character stream.
     * Input can contain simple wildcard '*' or '?'.
     * If output contains '*' it is replaced with input filename, excluding extension.
     *   Ex:  inlinehtmlimages -toB64 -in "*.png" -out "out-*.b64"   (image2.png -> out-image2.b64)
     *
     * Files are streamed through the base64 codec so memory use stays constant.
     * @return 0 if every file converted, 1 if any failed or nothing matched.
     */
    fun b64Convert(inFilePat: String, outFilePat: String, toB64: Boolean): Int {
        val template = if ('*' in outFilePat) outFilePat else "$outFilePat*"
        val addExt = '.' !in template.substringAfterLast('/').substringAfterLast('\\')

        // Split the pattern as a string: '*' and '?' are not legal in a Windows Path.
        val sep = maxOf(inFilePat.lastIndexOf('/'), inFilePat.lastIndexOf('\\'))
        val inDir = if (sep >= 0) Path.of(inFilePat.substring(0, sep + 1)) else Path.of(".")
        val glob = inFilePat.substring(sep + 1).ifEmpty { "*" }

        val inFiles = try {
            Files.newDirectoryStream(inDir, glob).use { stream -> stream.filter { Files.isRegularFile(it) }.sorted() }
        } catch (ex: IOException) {
            colorizeLine("%0c  ${esc(ex.message ?: ex.toString())}%0f\n  Verify directory path exists")
            return 1
        }
        if (inFiles.isEmpty()) {
            colorizeLine("%0c  No files match ${esc(inFilePat)}%0f")
            return 1
        }

        var failed = 0
        for (inFile in inFiles) {
            val name = inFile.fileName.toString()
            val dot = name.lastIndexOf('.')
            val baseName = if (dot >= 0) name.substring(0, dot) else name
            val ext = if (dot >= 0) name.substring(dot) else ""
            val outFile = Path.of(template.replace("*", baseName) + if (addExt) ext else "")

            try {
                Files.newOutputStream(outFile).use { rawOut ->
                    Files.newInputStream(inFile).use { rawIn ->
                        if (toB64) {
                            Base64.getEncoder().wrap(rawOut).use { rawIn.copyTo(it) }
                        } else {
                            Base64.getMimeDecoder().wrap(rawIn).use { it.copyTo(rawOut) }
                        }
                    }
                }
                val inLen = Files.size(inFile)
                val outLen = Files.size(outFile)
                val percent = if (inLen == 0L) 0.0 else outLen * 100.0 / inLen
                colorizeLine(
                    " %%0a%s%%0f %s to %s inSize:%,d  outSize:%,d  percent:%.1f%%%%".format(
                        if (toB64) "Encoded" else "Decoded", esc(inFile.toString()), esc(outFile.toString()), inLen, outLen, percent,
                    ),
                )
            } catch (ex: NoSuchFileException) {
                failed++
                colorizeLine("%0c  ${esc(ex.message)}%0f\n  Verify directory path exists")
            } catch (ex: IOException) {
                failed++
                colorizeLine("%0c  Failed to convert ${esc(inFile.toString())} to ${esc(outFile.toString())}, error:${esc(ex.message)}%0f\n")
            } catch (ex: IllegalArgumentException) {
                failed++   // invalid base64
                colorizeLine("%0c  Failed to convert ${esc(inFile.toString())} to ${esc(outFile.toString())}, error:${esc(ex.message)}%0f\n")
            }
        }
        return if (failed == 0) 0 else 1
    }
}
