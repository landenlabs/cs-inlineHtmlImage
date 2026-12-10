package com.landenlabs.inlinehtmlimages

import java.awt.Color
import java.awt.image.BufferedImage
import java.nio.file.Files
import java.nio.file.Path
import javax.imageio.ImageIO
import kotlin.io.path.createDirectories
import kotlin.io.path.exists
import kotlin.io.path.readText
import kotlin.io.path.writeText
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class ArgumentsTest {
    @Test
    fun parsesSpaceAndEqualsValues() {
        val args = Arguments(arrayOf("-in", "a.html", "--OUT=b.html", "-ok", "-exclude", "'*.gif'"), true, allowSlashSwitch = false)
        assertEquals<List<String>>(listOf("a.html"), args["in"].orEmpty())
        assertEquals<List<String>>(listOf("b.html"), args["out"].orEmpty())
        assertEquals<List<String>>(listOf("true"), args["ok"].orEmpty())
        assertEquals<List<String>>(listOf("*.gif"), args["exclude"].orEmpty())
    }

    @Test
    fun repeatedParameterAppends() {
        val args = Arguments(arrayOf("-in", "a.html", "-in", "b.html"), true, allowSlashSwitch = false)
        assertEquals<List<String>>(listOf("a.html", "b.html"), args.takeValues("in").orEmpty())
        assertFalse(args.containsKey("in"))
    }

    @Test
    fun absolutePathIsValueOnUnix() {
        val args = Arguments(arrayOf("-in", "/tmp/x.html"), true, allowSlashSwitch = false)
        assertEquals<List<String>>(listOf("/tmp/x.html"), args["in"].orEmpty())
    }

    @Test
    fun slashSwitchOnWindows() {
        val args = Arguments(arrayOf("/in", "x.html"), true, allowSlashSwitch = true)
        assertEquals<List<String>>(listOf("x.html"), args["in"].orEmpty())
    }

    @Test
    fun extraValuesGoToRawArgs() {
        val args = Arguments(arrayOf("-in", "a", "b"), true, allowSlashSwitch = false)
        assertEquals<List<String>>(listOf("b"), args.rawArgs["in"].orEmpty())
    }
}

class ConWriterTest {
    @Test
    fun stripsColorCodesWhenNoColor() {
        assertEquals("Hello World", ConWriter.colorize("%0cHello %0aWorld%0f", color = false))
    }

    @Test
    fun percentHandling() {
        assertEquals("100% done", ConWriter.colorize("100%% done", color = false))
        assertEquals("a%20b.png", ConWriter.colorize(ConWriter.esc("a%20b.png"), color = false))
        assertEquals("50%", ConWriter.colorize("50%", color = false))
        assertEquals("%+1x", ConWriter.colorize("%+1x", color = false))
    }

    @Test
    fun emitsAnsiWhenColor() {
        val s = ConWriter.colorize("%0cRed%0f", color = true)
        assertContains(s, "\u001b[49;91m")
        assertTrue(s.endsWith("\u001b[0m"))
    }
}

class ImageCodecTest {
    @Test
    fun resizeKeepsAspect() {
        assertEquals(100 to 50, ImageCodec.resizeKeepAspect(400, 200, 100, 0))
        assertEquals(50 to 100, ImageCodec.resizeKeepAspect(200, 400, 0, 100))
        assertEquals(1000 to 1, ImageCodec.resizeKeepAspect(10000, 5, 1000, 0))   // never 0 px
    }

    @Test
    fun detectsTransparency() {
        val img = BufferedImage(4, 4, BufferedImage.TYPE_INT_ARGB)
        for (y in 0 until 4) for (x in 0 until 4) img.setRGB(x, y, Color.RED.rgb)
        assertFalse(ImageCodec.hasTransparentPixel(img))
        img.setRGB(3, 3, 0x00FFFFFF)
        assertTrue(ImageCodec.hasTransparentPixel(img))
    }

    @Test
    fun encodesAllFormats() {
        val img = BufferedImage(8, 8, BufferedImage.TYPE_INT_ARGB)
        for (fmt in listOf(ImageFmt.PNG, ImageFmt.JPEG, ImageFmt.GIF, ImageFmt.BMP)) {
            val bytes = ImageCodec.encode(img, fmt)
            assertTrue(bytes != null && bytes.isNotEmpty(), "encode $fmt")
            assertEquals(fmt, ImageCodec.load(bytes).format)
        }
    }
}

class ConvertRoundTripTest {
    private lateinit var dir: Path

    @BeforeTest
    fun setup() {
        dir = Files.createTempDirectory("inlinehtml-test")
        val alpha = BufferedImage(40, 20, BufferedImage.TYPE_INT_ARGB)       // transparent -> must stay png
        ImageIO.write(alpha, "png", dir.resolve("alpha.png").toFile())
        val photo = BufferedImage(200, 100, BufferedImage.TYPE_INT_RGB)
        val g = photo.createGraphics()
        for (x in 0 until 200) { g.color = Color(x, 255 - x, (x * 7) % 255); g.drawLine(x, 0, x, 99) }
        g.dispose()
        dir.resolve("img dir").createDirectories()
        ImageIO.write(photo, "jpeg", dir.resolve("img dir/photo.jpg").toFile())
        dir.resolve("page.html").writeText(
            """
            <html><body style="background-image: url('alpha.png');">
            <img src="alpha.png" alt="a">
            <img src="img%20dir/photo.jpg" width=50>
            <img src="missing.png">
            </body></html>
            """.trimIndent(),
        )
    }

    @AfterTest
    fun cleanup() {
        dir.toFile().deleteRecursively()
    }

    @Test
    fun embedThenExtract() {
        val conv = ConvertHtml()
        val embedded = dir.resolve("out/embedded.html")
        embedded.parent.createDirectories()
        assertEquals(0, conv.encodeImagesInHtml(dir.resolve("page.html").toString(), embedded.toString(), null, true, true))

        val html = embedded.readText()
        assertContains(html, "url(\"data:image/png;base64,")
        assertContains(html, "src=\"data:image/png;base64,")
        assertContains(html, "src=\"missing.png\"")                 // missing left alone
        assertFalse(html.contains("photo.jpg\""))

        // overwrite refused without -ok, allowed with it
        assertEquals(1, conv.encodeImagesInHtml(dir.resolve("page.html").toString(), embedded.toString(), null, true, true))
        conv.okayToOverwrite = true
        assertEquals(0, conv.encodeImagesInHtml(dir.resolve("page.html").toString(), embedded.toString(), null, true, true))

        // width=50 resized the 200x100 photo to 50x25
        val photoData = Regex("""src="data:image/(\w+);base64,\s*([^"]+)"[^>]*width=50""").find(html)
        assertNotNull(photoData, "resized photo data uri")
        val img = ImageCodec.load(java.util.Base64.getMimeDecoder().decode(photoData.groupValues[2])).image
        assertEquals(50, img.width)
        assertEquals(25, img.height)

        val raw = dir.resolve("out/raw.html")
        assertEquals(0, conv.extractImagesInHtml(embedded.toString(), raw.toString()))
        assertTrue(dir.resolve("out/cnvimage100.png").exists())     // next to the output html
        assertFalse(raw.readText().contains("base64"))
        assertEquals(1, conv.summaryOfImagesInHtml(raw.toString()))  // 1: missing.png is reported as an error
    }

    @Test
    fun excludeGlob() {
        val out = dir.resolve("excluded.html")
        assertEquals(0, ConvertHtml().encodeImagesInHtml(dir.resolve("page.html").toString(), out.toString(), listOf("*.png"), true, true))
        val html = out.readText()
        assertContains(html, "src=\"alpha.png\"")
        assertFalse(html.contains("photo.jpg\""))
    }

    /** Wildcard path as a string; Path.resolve("*") is illegal on Windows. */
    private fun pat(name: String) = dir.toString() + java.io.File.separator + name

    @Test
    fun base64FileRoundTrip() {
        val src = dir.resolve("alpha.png")
        assertEquals(0, ConvertData.b64Convert(src.toString(), pat("*.b64"), true))
        assertEquals(0, ConvertData.b64Convert(dir.resolve("alpha.b64").toString(), pat("copy-*.png"), false))
        assertContentEquals(Files.readAllBytes(src), Files.readAllBytes(dir.resolve("copy-alpha.png")))
        assertEquals(1, ConvertData.b64Convert(pat("nothing*.xyz"), pat("*"), true))
    }
}
