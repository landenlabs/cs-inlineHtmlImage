package com.landenlabs.inlinehtmlimages

import java.awt.Color
import java.awt.RenderingHints
import java.awt.color.ColorSpace
import java.awt.image.BufferedImage
import java.awt.image.IndexColorModel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.file.Path
import javax.imageio.ImageIO
import javax.imageio.stream.ImageInputStream
import kotlin.math.max
import kotlin.math.roundToInt

/** Image file formats the tool can write. */
enum class ImageFmt(val ext: String, val mime: String, val ioName: String) {
    PNG("png", "png", "png"),
    JPEG("jpg", "jpeg", "jpeg"),
    GIF("gif", "gif", "gif"),
    BMP("bmp", "bmp", "bmp"),
    TIFF("tiff", "tiff", "tiff");

    companion object {
        fun fromReaderName(name: String?): ImageFmt? = when (name?.lowercase()) {
            "png" -> PNG
            "jpeg", "jpg" -> JPEG
            "gif" -> GIF
            "bmp" -> BMP
            "tif", "tiff" -> TIFF
            else -> null
        }
    }
}

/** A decoded image plus the file format it was read from (null if unknown). */
class LoadedImage(val image: BufferedImage, val format: ImageFmt?)

/**
 * Image helpers built on javax.imageio / java.awt (thread safe: no shared state).
 *
 * Author: Dennis Lang - https://landenlabs.com/
 * This file is part of InlineHtmlImages, GNU General Public License v3 or later.
 */
object ImageCodec {
    init {
        // Encode in memory, don't spill to temp files.
        ImageIO.setUseCache(false)
    }

    fun load(path: Path): LoadedImage =
        (ImageIO.createImageInputStream(path.toFile()) ?: throw IOException("Cannot open $path")).use { load(it, path.toString()) }

    fun load(bytes: ByteArray): LoadedImage =
        (ImageIO.createImageInputStream(ByteArrayInputStream(bytes)) ?: throw IOException("Cannot read image data")).use { load(it, "image data") }

    private fun load(input: ImageInputStream, what: String): LoadedImage {
        val readers = ImageIO.getImageReaders(input)
        if (!readers.hasNext()) throw IOException("Unsupported image format: $what")
        val reader = readers.next()
        try {
            reader.input = input
            return LoadedImage(reader.read(0), ImageFmt.fromReaderName(reader.formatName))
        } finally {
            reader.dispose()
        }
    }

    /** Bits per pixel, ex 32 for ARGB. */
    fun depth(image: BufferedImage): Int = image.colorModel.pixelSize

    /** Pixel format description in the same style as the C# version, ex Format32bppArgb. */
    fun pixelFormat(image: BufferedImage): String {
        val cm = image.colorModel
        val kind = when {
            cm is IndexColorModel -> "Indexed"
            cm.hasAlpha() -> "Argb"
            cm.colorSpace.type == ColorSpace.TYPE_GRAY -> "GrayScale"
            else -> "Rgb"
        }
        return "Format${cm.pixelSize}bpp$kind"
    }

    /** True if any pixel is not fully opaque. Scans one row at a time. */
    fun hasTransparentPixel(image: BufferedImage): Boolean {
        if (!image.colorModel.hasAlpha()) return false
        val row = IntArray(image.width)
        for (y in 0 until image.height) {
            image.getRGB(0, y, image.width, 1, row, 0, image.width)
            for (argb in row) {
                if ((argb ushr 24) != 0xFF) return true
            }
        }
        return false
    }

    /** Compute image size which fits in max dimensions while keeping aspect ratio. */
    fun resizeKeepAspect(width: Int, height: Int, maxWidth: Int, maxHeight: Int): Pair<Int, Int> {
        var w = width.toDouble()
        var h = height.toDouble()
        if (maxWidth > 0 && w > maxWidth) { h *= maxWidth / w; w = maxWidth.toDouble() }
        if (maxHeight > 0 && h > maxHeight) { w *= maxHeight / h; h = maxHeight.toDouble() }
        return max(1, w.roundToInt()) to max(1, h.roundToInt())
    }

    /**
     * High quality resize. Java2D bicubic alone aliases on large reductions, so halve
     * the image (bilinear) until within 2x of the target, then finish with bicubic.
     */
    fun resize(src: BufferedImage, width: Int, height: Int): BufferedImage {
        var current = src
        var w = src.width
        var h = src.height
        while (w / 2 >= width && h / 2 >= height) {
            w /= 2; h /= 2
            current = draw(current, w, h, RenderingHints.VALUE_INTERPOLATION_BILINEAR)
        }
        return draw(current, width, height, RenderingHints.VALUE_INTERPOLATION_BICUBIC)
    }

    private fun draw(src: BufferedImage, width: Int, height: Int, interpolation: Any): BufferedImage {
        val out = BufferedImage(width, height, BufferedImage.TYPE_INT_ARGB)
        val g = out.createGraphics()
        try {
            g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, interpolation)
            g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY)
            g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
            g.setRenderingHint(RenderingHints.KEY_ALPHA_INTERPOLATION, RenderingHints.VALUE_ALPHA_INTERPOLATION_QUALITY)
            g.setRenderingHint(RenderingHints.KEY_COLOR_RENDERING, RenderingHints.VALUE_COLOR_RENDER_QUALITY)
            g.drawImage(src, 0, 0, width, height, null)
        } finally {
            g.dispose()
        }
        return out
    }

    /** Copy onto an opaque RGB image (JPEG / BMP writers reject alpha and some indexed images). */
    private fun toRgb(src: BufferedImage): BufferedImage {
        if (src.type == BufferedImage.TYPE_INT_RGB || src.type == BufferedImage.TYPE_3BYTE_BGR) return src
        val out = BufferedImage(src.width, src.height, BufferedImage.TYPE_INT_RGB)
        val g = out.createGraphics()
        try {
            g.color = Color.WHITE
            g.fillRect(0, 0, src.width, src.height)
            g.drawImage(src, 0, 0, null)
        } finally {
            g.dispose()
        }
        return out
    }

    /** Encode image in the given format, or null if this format can't encode it. */
    fun encode(image: BufferedImage, fmt: ImageFmt): ByteArray? {
        val toWrite = if (fmt == ImageFmt.JPEG || fmt == ImageFmt.BMP) toRgb(image) else image
        val bytes = ByteArrayOutputStream(64 * 1024)
        return try {
            if (ImageIO.write(toWrite, fmt.ioName, bytes) && bytes.size() > 0) bytes.toByteArray() else null
        } catch (_: IOException) {
            null
        } catch (_: IllegalArgumentException) {
            null    // some writers reject unusual color models
        }
    }
}
