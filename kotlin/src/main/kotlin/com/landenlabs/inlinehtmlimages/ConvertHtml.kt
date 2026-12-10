package com.landenlabs.inlinehtmlimages

import com.landenlabs.inlinehtmlimages.ConWriter.colorizeLine
import com.landenlabs.inlinehtmlimages.ConWriter.esc
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.Writer
import java.nio.charset.StandardCharsets
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.InvalidPathException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.util.Base64
import java.util.Properties
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import kotlin.io.path.exists
import kotlin.io.path.isRegularFile

/**
 * ConvertHtml - encode (embed) and decode (extract) images to/from Html.
 *
 * Author: Dennis Lang - https://landenlabs.com/
 * This file is part of InlineHtmlImages, GNU General Public License v3 or later.
 */
class ConvertHtml {
    var okayToOverwrite = false

    /** Max worker threads used to load/optimize images while embedding. */
    var maxThreads = Runtime.getRuntime().availableProcessors()

    // ---- Html image reference parsing ----

    private enum class RefKind { IMG, URL }

    /** One image reference found in the html, either <img src=...> or image: url(...) */
    private data class ImageRef(
        val kind: RefKind, val valueStart: Int, val valueEnd: Int,
        val data: String, val alt: String, val width: Int, val height: Int,
    ) {
        val isData get() = data.startsWith("data", ignoreCase = true)
    }

    private data class EncodeKey(val path: Path, val maxWidth: Int, val maxHeight: Int)

    private class EncodedImage(val base64: String, val fileType: String, val mime: String, val dimStr: String)

    private class ImageInfo(
        val name: String, val fType: String, val pType: String,
        val width: Int, val height: Int, val depth: Int, val byteCnt: Long,
    ) {
        val uses = mutableListOf<Pair<Int, Int>>()
    }

    /**
     * EncodeImagesInHTML - change img and background-image from referencing an external
     * image to an inline base64 data uri:
     *
     *   <img alt="Layout.png" src="Layout.png">     ->  <img alt="Layout.png" src="data:image/png;base64,...">
     *   background-image: url("bg512.png");         ->  background-image: url("data:image/png;base64,...");
     *
     * Distinct images are loaded and optimized in parallel; an image referenced several
     * times (same size) is only processed once.
     * @return 0 on success, 1 on any error.
     */
    fun encodeImagesInHtml(inFile: String, outFile: String, excludeList: List<String>?, addAlt: Boolean, optimizeImage: Boolean): Int {
        colorizeLine("\n\n$title\n Encode\n")
        return runReporting {
            val inPath = Path.of(inFile)
            val text = readText(inPath)
            throwIfExists(Path.of(outFile))     // fail fast, before doing any image work
            val baseDir = inPath.toAbsolutePath().parent
            val excludes = buildExcludeList(excludeList)
            val refs = findImageRefs(text).filterNot { it.isData }.toList()

            // Pass 1 - classify each reference.
            val keys = refs.map { r ->
                if (matches(r.data, excludes)) null
                else resolveImagePath(baseDir, r.data)?.let { EncodeKey(it, r.width, r.height) }
            }

            // Pass 2 - load / resize / optimize distinct images in parallel.
            val results = parallelMap(keys.filterNotNull().distinct()) { encodeImageFile(it, optimizeImage) }

            // Pass 3 - write the html, in document order.
            var imageB64SizeTotal = 0L
            var imageCnt = 0
            var errorCnt = 0
            writeOutput(Path.of(outFile)) { writer ->
                var lastPos = 0
                refs.forEachIndexed { idx, r ->
                    val key = keys[idx]
                    if (key == null) {
                        println((if (matches(r.data, excludes)) "Image excluded:" else "Image missing:") + r.data)
                        return@forEachIndexed
                    }
                    val img = results.getValue(key).getOrElse { ex ->
                        errorCnt++
                        colorizeLine("%0c${esc(r.data)}: ${esc(ex.message ?: ex.toString())}%0f")
                        return@forEachIndexed
                    }

                    println("  ${img.dimStr}  ${"%,9d".format(img.base64.length)} ${img.fileType} ${r.data}")
                    imageB64SizeTotal += img.base64.length
                    imageCnt++

                    writer.write(text, lastPos, r.valueStart - lastPos)
                    if (r.kind == RefKind.IMG) {
                        writer.write("src=\"data:image/${img.mime};base64,\n")
                        writer.write(img.base64)
                        writer.write(if (addAlt && r.alt.isEmpty()) "\" alt='${fileName(r.data)}' " else "\" ")
                    } else {
                        writer.write("url(\"data:image/${img.mime};base64,")
                        writer.write(img.base64)
                        writer.write("\" ")
                    }
                    lastPos = r.valueEnd
                }
                writer.write(text, lastPos, text.length - lastPos)
            }

            colorizeLine("%0eEncoded #Images:${"%,d".format(imageCnt)}   #Base64Bytes:${"%,d".format(imageB64SizeTotal)} %0f")
            if (errorCnt == 0) 0 else 1
        }
    }

    /**
     * ExtractImagesInHTML - change img and background-image base64 data streams back to
     * external image references. Images are written as cnvimageNNN.png next to the output html.
     * @return 0 on success, 1 on any error.
     */
    fun extractImagesInHtml(inFile: String, outFile: String): Int {
        colorizeLine("\n\n$title\n Extract\n")
        return runReporting {
            val text = readText(Path.of(inFile))
            val outPath = Path.of(outFile)
            throwIfExists(outPath)
            val outDir = outPath.toAbsolutePath().parent
            var imageNum = 100
            var imageB64SizeTotal = 0L
            var imageCnt = 0
            var errorCnt = 0

            writeOutput(outPath) { writer ->
                var lastPos = 0
                for (r in findImageRefs(text)) {
                    if (!r.isData) continue     // Ignore non-encoded images

                    val imageName = "cnvimage${imageNum++}.png"
                    val split = splitDataUri(r.data)
                    if (split == null) {
                        println("Skipped non-base64 data uri: " + r.data.take(40))
                        continue
                    }
                    val imageBase64 = split.second

                    try {
                        val imagePath = outDir.resolve(imageName)
                        throwIfExists(imagePath)
                        val image = ImageCodec.load(decodeBase64(imageBase64)).image
                        val png = ImageCodec.encode(image, ImageFmt.PNG) ?: throw IOException("Unable to encode $imageName as png")
                        Files.write(imagePath, png)
                        println("  ${dimStr(image.width, image.height, ImageCodec.depth(image))}  ${"%,9d".format(imageBase64.length)} $imageName")

                        imageB64SizeTotal += imageBase64.length
                        imageCnt++

                        writer.write(text, lastPos, r.valueStart - lastPos)
                        writer.write(if (r.kind == RefKind.IMG) "src=\"" else "url(\"")
                        writer.write(imageName)
                        writer.write("\" ")
                        lastPos = r.valueEnd
                    } catch (ex: IOException) {
                        errorCnt++
                        reportError(ex)
                    } catch (ex: IllegalArgumentException) {
                        errorCnt++
                        reportError(ex)
                    }
                }
                writer.write(text, lastPos, text.length - lastPos)
            }

            colorizeLine("%0eExtracted #Images:${"%,d".format(imageCnt)}   #Base64Bytes:${"%,d".format(imageB64SizeTotal)} %0f")
            if (errorCnt == 0) 0 else 1
        }
    }

    /**
     * Report summary of images (encoded or regular) in html file.
     * @return 0 on success, 1 on any error.
     */
    fun summaryOfImagesInHtml(inFile: String): Int {
        colorizeLine("\n\n$title\n Summary\n")
        return runReporting(prefix = "infile ") {
            val inPath = Path.of(inFile)
            val text = readText(inPath)
            val baseDir = inPath.toAbsolutePath().parent
            println(inPath.fileName)

            var imageB64SizeTotal = 0L
            var encodedImageCnt = 0
            var rawImageCnt = 0
            var errorCnt = 0
            val imageInfos = linkedMapOf<String, ImageInfo>()

            for (r in findImageRefs(text)) {
                try {
                    if (r.isData) {
                        val (header, imageBase64) = splitDataUri(r.data) ?: continue
                        val image = ImageCodec.load(decodeBase64(imageBase64)).image
                        println(
                            "  %3d# Encoded %s  Length(Base64):%,9d %20s %s".format(
                                ++encodedImageCnt, dimStr(image.width, image.height, ImageCodec.depth(image)),
                                imageBase64.length, ImageCodec.pixelFormat(image), header,
                            ),
                        )
                        imageB64SizeTotal += imageBase64.length
                        continue
                    }

                    val info = imageInfos.getOrPut(r.data) {
                        val path = resolveImagePath(baseDir, r.data) ?: throw IOException("Image missing:" + r.data)
                        val loaded = ImageCodec.load(path)
                        val bmp = loaded.image
                        ImageInfo(
                            r.data, loaded.format?.ext ?: "unk", ImageCodec.pixelFormat(bmp),
                            bmp.width, bmp.height, ImageCodec.depth(bmp), base64Length(Files.size(path)),
                        )
                    }
                    info.uses += r.width to r.height
                    rawImageCnt++
                    imageB64SizeTotal += info.byteCnt
                } catch (ex: IOException) {
                    errorCnt++
                    reportError(ex)
                } catch (ex: IllegalArgumentException) {
                    errorCnt++
                    reportError(ex)
                }
            }

            if (encodedImageCnt != 0) println()
            imageInfos.values.forEachIndexed { idx, info ->
                println(
                    "  %3d#   Image %s  Length(Base64):%,9d %20s %s %s".format(
                        idx + 1, dimStr(info.width, info.height, info.depth), info.byteCnt, info.pType, info.fType, info.name,
                    ),
                )
                for ((width, height) in info.uses) {
                    if (width != 0 || height != 0) {
                        println("       Use Width:${if (width != 0) "%,d".format(width) else "na"}  Height:${if (height != 0) "%,d".format(height) else "na"}")
                    }
                }
            }

            colorizeLine(
                "%0eSummary Images #Native:${"%,d".format(rawImageCnt)}   #Encoded:${"%,d".format(encodedImageCnt)}   " +
                    "#Base64Bytes:${"%,d".format(imageB64SizeTotal)} %0f",
            )
            if (errorCnt == 0) 0 else 1
        }
    }

    // ---- helpers ----

    private fun throwIfExists(outFile: Path) {
        if (!okayToOverwrite && outFile.exists()) throw IOException("$outFile already exists")
    }

    /**
     * Write output to a temp file next to outFile and move it into place only on success,
     * so a failure never leaves a truncated output file (and in == out with -ok is safe).
     */
    private fun writeOutput(outFile: Path, write: (Writer) -> Unit) {
        val target = outFile.toAbsolutePath()
        throwIfExists(target)
        val tmp = Files.createTempFile(target.parent, target.fileName.toString() + ".", ".tmp")
        try {
            Files.newBufferedWriter(tmp, StandardCharsets.UTF_8).use(write)
            try {
                Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING)
            }
        } finally {
            Files.deleteIfExists(tmp)
        }
    }

    private inline fun runReporting(prefix: String = "", block: () -> Int): Int =
        try {
            block()
        } catch (ex: Exception) {
            colorizeLine(prefix + "%0c" + esc(ex.message ?: ex.toString()) + "%0f")
            1
        }

    private fun reportError(ex: Exception) = colorizeLine("%0c" + esc(ex.message ?: ex.toString()) + "%0f")

    /** Run [work] for each item on a fixed thread pool, capturing failures per item. */
    private fun <K, V> parallelMap(items: List<K>, work: (K) -> V): Map<K, Result<V>> {
        if (items.isEmpty()) return emptyMap()
        val threads = maxThreads.coerceIn(1, items.size)
        if (threads == 1) return items.associateWith { runCatching { work(it) } }
        val pool = Executors.newFixedThreadPool(threads) { r -> Thread(r, "image-worker").apply { isDaemon = true } }
        try {
            val futures = items.associateWith { item -> pool.submit(Callable { runCatching { work(item) } }) }
            return futures.mapValues { it.value.get() }
        } finally {
            pool.shutdownNow()
        }
    }

    companion object {
        private const val RE_VALUE = """("[^"]+"|'[^']+'| *[^ ]+)"""
        private val IMAGE_PAT = Regex("""(<img [^>]+|image: *url[^)]+)""", RegexOption.IGNORE_CASE)
        private val IMAGE_SRC_PAT = Regex("src=$RE_VALUE", RegexOption.IGNORE_CASE)
        private val IMAGE_ALT_PAT = Regex("alt=$RE_VALUE", RegexOption.IGNORE_CASE)
        private val IMAGE_WIDTH_PAT = Regex("width=$RE_VALUE", RegexOption.IGNORE_CASE)
        private val IMAGE_HEIGHT_PAT = Regex("height=$RE_VALUE", RegexOption.IGNORE_CASE)
        private val IMAGE_URL_PAT = Regex("""url\(([^)]+)""", RegexOption.IGNORE_CASE)

        /** Program title banner (with %BF color codes). */
        val title: String by lazy {
            val props = Properties()
            ConvertHtml::class.java.getResourceAsStream("/inlinehtmlimages/version.properties")?.use(props::load)
            val version = props.getProperty("version", "?")
            val build = props.getProperty("buildDate", "unknown")
            "%0eInlineHtmlImages v$version (Kotlin)\n Build:%0f  $build\n %0eAuthor:%0f Dennis Lang\n %0eWeb:%0f    landenlabs.com"
        }

        private fun readText(path: Path): String = Files.readString(path, StandardCharsets.UTF_8)

        private fun cleanValue(match: MatchResult?): String =
            match?.groupValues?.get(1)?.trim()?.trim('"', '\'')?.trim() ?: ""

        private fun findImageRefs(text: String): Sequence<ImageRef> =
            IMAGE_PAT.findAll(text).mapNotNull { tag ->
                val imgStr = tag.value
                val tagStart = tag.range.first
                when (imgStr[0].lowercaseChar()) {
                    'i' -> IMAGE_URL_PAT.find(imgStr)?.let { v ->
                        ImageRef(RefKind.URL, tagStart + v.range.first, tagStart + v.range.last + 1, cleanValue(v), "", 0, 0)
                    }
                    '<' -> IMAGE_SRC_PAT.find(imgStr)?.let { v ->
                        ImageRef(
                            RefKind.IMG, tagStart + v.range.first, tagStart + v.range.last + 1, cleanValue(v),
                            cleanValue(IMAGE_ALT_PAT.find(imgStr)),
                            cleanValue(IMAGE_WIDTH_PAT.find(imgStr)).toIntOrNull() ?: 0,
                            cleanValue(IMAGE_HEIGHT_PAT.find(imgStr)).toIntOrNull() ?: 0,
                        )
                    }
                    else -> null
                }
            }

        private fun fileName(ref: String): String = ref.substringAfterLast('/').substringAfterLast('\\')

        /** Decode %xx escapes (ex my%20image.png). Unlike URLDecoder, '+' is left alone. */
        private fun percentDecode(s: String): String {
            if ('%' !in s) return s
            val out = ByteArrayOutputStream(s.length)
            var i = 0
            var segStart = 0
            while (i < s.length) {
                if (s[i] == '%' && i + 2 < s.length && s[i + 1].isHexDigit() && s[i + 2].isHexDigit()) {
                    out.write(s.substring(segStart, i).toByteArray(StandardCharsets.UTF_8))
                    out.write(s.substring(i + 1, i + 3).toInt(16))
                    i += 3
                    segStart = i
                } else {
                    i++
                }
            }
            out.write(s.substring(segStart).toByteArray(StandardCharsets.UTF_8))
            return out.toString(StandardCharsets.UTF_8)
        }

        private fun Char.isHexDigit() = this in '0'..'9' || this in 'a'..'f' || this in 'A'..'F'

        /**
         * Resolve an image reference relative to the html file directory.
         * Falls back to the URL-decoded name (ex: my%20image.png).
         */
        private fun resolveImagePath(baseDir: Path, imageRef: String): Path? {
            if (imageRef.isEmpty() || imageRef.contains("://")) return null
            for (candidate in listOf(imageRef, percentDecode(imageRef)).distinct()) {
                try {
                    val path = baseDir.resolve(candidate).normalize()
                    if (path.isRegularFile()) return path
                } catch (_: InvalidPathException) {
                }
            }
            return null
        }

        /** Split "data:image/png;base64,xxxx" into header and base64 payload, or null if not base64. */
        private fun splitDataUri(data: String): Pair<String, String>? {
            val comma = data.indexOf(',')
            if (comma < 0 || !data.substring(0, comma).contains(";base64", ignoreCase = true)) return null
            return data.substring(0, comma) to data.substring(comma + 1)
        }

        /** MIME decoder ignores line breaks / whitespace inside the data. */
        private fun decodeBase64(base64: String): ByteArray = Base64.getMimeDecoder().decode(base64)

        private fun base64Length(byteCount: Long): Long = (byteCount + 2) / 3 * 4

        private fun dimStr(width: Int, height: Int, depth: Int): String =
            if (depth != 0) "Dim:%,6d x %,5d x %,2d".format(width, height, depth)
            else "Dim:%,6d x %,5d     ".format(width, height)

        /**
         * Patterns are file globs (* and ?), multiple patterns separated by '|'.
         * A pattern matches either the full reference or its file name.
         */
        private fun buildExcludeList(patterns: List<String>?): List<Regex> =
            patterns.orEmpty()
                .flatMap { it.split('|') }
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .map { glob ->
                    val re = glob.split('*').joinToString(".*") { part ->
                        part.split('?').joinToString(".") { Regex.escape(it) }
                    }
                    Regex("^$re$", RegexOption.IGNORE_CASE)
                }

        private fun matches(str: String, matchList: List<Regex>): Boolean {
            if (matchList.isEmpty()) return false
            val name = fileName(str)
            return matchList.any { it.matches(str) || it.matches(name) }
        }

        /**
         * Load image, optionally resize it, and pick the smallest encoding (jpg, png, gif).
         * Thread safe - every image object used is local to the call.
         */
        private fun encodeImageFile(key: EncodeKey, optimizeImage: Boolean): EncodedImage {
            val loaded = ImageCodec.load(key.path)
            val src = loaded.image
            val srcFmt = loaded.format
            val hasAlpha = ImageCodec.hasTransparentPixel(src)

            var work = src
            var workFmt = srcFmt
            if (key.maxWidth + key.maxHeight != 0) {
                val (w, h) = ImageCodec.resizeKeepAspect(src.width, src.height, key.maxWidth, key.maxHeight)
                if (w.toLong() * h < src.width.toLong() * src.height) {
                    work = ImageCodec.resize(src, w, h)
                    workFmt = null      // in-memory bitmap, no file format
                }
            }

            var bestFmt = (if (optimizeImage) srcFmt else workFmt) ?: ImageFmt.PNG
            var best: ByteArray = ImageCodec.encode(work, bestFmt) ?: run {
                bestFmt = ImageFmt.PNG
                ImageCodec.encode(work, bestFmt) ?: throw IOException("Unable to encode ${key.path}")
            }

            if (optimizeImage) {
                val candidates = buildList {
                    if (!hasAlpha && workFmt != ImageFmt.JPEG) add(ImageFmt.JPEG)
                    if (workFmt != ImageFmt.PNG) add(ImageFmt.PNG)
                    if (!hasAlpha && workFmt != ImageFmt.GIF) add(ImageFmt.GIF)
                }
                for (fmt in candidates) {
                    if (fmt == bestFmt) continue
                    val bytes = ImageCodec.encode(work, fmt) ?: continue
                    if (base64Length(bytes.size.toLong()) < base64Length(best.size.toLong())) {
                        best = bytes
                        bestFmt = fmt
                    }
                }
            }

            return EncodedImage(
                Base64.getEncoder().encodeToString(best), bestFmt.ext, bestFmt.mime,
                dimStr(work.width, work.height, ImageCodec.depth(work)),
            )
        }
    }
}
