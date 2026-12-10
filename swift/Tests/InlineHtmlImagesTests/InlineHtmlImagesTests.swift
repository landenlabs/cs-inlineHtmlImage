import CoreGraphics
import Foundation
import ImageIO
@testable import InlineHtmlImagesCore
import Testing

@Suite struct ArgumentsTests {
    @Test func parsesSpaceAndEqualsValues() {
        let args = Arguments(["-in", "a.html", "--OUT=b.html", "-ok", "-exclude", "'*.gif'"], foldToLowercase: true)
        #expect(args["in"] == ["a.html"])
        #expect(args["out"] == ["b.html"])
        #expect(args["ok"] == ["true"])
        #expect(args["exclude"] == ["*.gif"])
    }

    @Test func repeatedParameterAppends() {
        var args = Arguments(["-in", "a.html", "-in", "b.html"], foldToLowercase: true)
        #expect(args.takeValues("in") == ["a.html", "b.html"])
        #expect(args["in"] == nil)
    }

    @Test func absolutePathIsValue() {
        let args = Arguments(["-in", "/tmp/x.html"], foldToLowercase: true)
        #expect(args["in"] == ["/tmp/x.html"])
    }

    @Test func splitMatchesCSharpRegexSplit() {
        #expect(Arguments.split("-in", allowSlashSwitch: false) == ["", "in"])
        #expect(Arguments.split("-in=a.html", allowSlashSwitch: false) == ["", "in", "a.html"])
        #expect(Arguments.split("-a=b=c", allowSlashSwitch: false) == ["", "a", "b=c"])
        #expect(Arguments.split("x=y=z", allowSlashSwitch: false) == ["x", "y", "z"])
        #expect(Arguments.split("/in", allowSlashSwitch: true) == ["", "in"])
    }

    @Test func extraValuesGoToRawArgs() {
        let args = Arguments(["-in", "a", "b"], foldToLowercase: true)
        #expect(args.rawArgs["in"] == ["b"])
    }
}

@Suite struct ConWriterTests {
    @Test func stripsColorCodes() {
        #expect(ConWriter.colorize("%0cHello %0aWorld%0f", color: false) == "Hello World")
    }

    @Test func percentHandling() {
        #expect(ConWriter.colorize("100%% done", color: false) == "100% done")
        #expect(ConWriter.colorize(ConWriter.esc("a%20b.png"), color: false) == "a%20b.png")
        #expect(ConWriter.colorize("50%", color: false) == "50%")
    }

    @Test func emitsAnsi() {
        let s = ConWriter.colorize("%0cRed%0f", color: true)
        #expect(s.contains("\u{1B}[49;91m"))
        #expect(s.hasSuffix("\u{1B}[0m"))
    }
}

@Suite struct VersionTests {
    @Test func matchesSharedVersionFile() throws {
        let versionFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VERSION")
        let shared = try String(contentsOf: versionFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(appVersion == shared)
    }
}

/// Make a CGImage filled by `pixel(x, y) -> RGBA`.
private func makeImage(_ w: Int, _ h: Int, _ pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let (r, g, b, a) = pixel(x, y)
            let i = (y * w + x) * 4
            bytes[i] = r; bytes[i + 1] = g; bytes[i + 2] = b; bytes[i + 3] = a
        }
    }
    let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

@Suite struct ImageCodecTests {
    @Test func resizeKeepsAspect() {
        #expect(ImageCodec.resizeKeepAspect(width: 400, height: 200, maxWidth: 100, maxHeight: 0) == (100, 50))
        #expect(ImageCodec.resizeKeepAspect(width: 200, height: 400, maxWidth: 0, maxHeight: 100) == (50, 100))
        #expect(ImageCodec.resizeKeepAspect(width: 10000, height: 5, maxWidth: 1000, maxHeight: 0) == (1000, 1))
    }

    @Test func detectsTransparency() {
        #expect(!ImageCodec.hasTransparentPixel(makeImage(4, 4) { _, _ in (255, 0, 0, 255) }))
        #expect(ImageCodec.hasTransparentPixel(makeImage(4, 4) { x, y in x == 3 && y == 3 ? (0, 0, 0, 0) : (255, 0, 0, 255) }))
    }

    @Test(arguments: [ImageFmt.png, .jpeg, .gif, .bmp])
    func encodesAndReadsBack(fmt: ImageFmt) throws {
        let data = try #require(ImageCodec.encode(makeImage(8, 8) { x, _ in (UInt8(x * 30), 0, 0, 255) }, as: fmt))
        #expect(try ImageCodec.load(data: data).format == fmt)
    }
}

@Suite struct RoundTripTests {
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("inlinehtml-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("img dir"), withIntermediateDirectories: true)
        let alpha = makeImage(40, 20) { _, _ in (0, 0, 0, 0) }
        try ImageCodec.encode(alpha, as: .png)!.write(to: dir.appendingPathComponent("alpha.png"))
        let photo = makeImage(200, 100) { x, _ in (UInt8(x), UInt8(255 - x), UInt8((x * 7) % 255), 255) }
        try ImageCodec.encode(photo, as: .jpeg)!.write(to: dir.appendingPathComponent("img dir/photo.jpg"))
        try """
            <html><body style="background-image: url('alpha.png');">
            <img src="alpha.png" alt="a">
            <img src="img%20dir/photo.jpg" width=50>
            <img src="missing.png">
            </body></html>
            """.write(to: dir.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    @Test func embedThenExtract() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let conv = ConvertHtml()
        try FileManager.default.createDirectory(atPath: path("out"), withIntermediateDirectories: true)
        #expect(conv.encodeImagesInHtml(inFile: path("page.html"), outFile: path("out/embedded.html"), excludeList: nil, addAlt: true, optimizeImage: true) == 0)

        let html = try String(contentsOfFile: path("out/embedded.html"), encoding: .utf8)
        #expect(html.contains("url(\"data:image/png;base64,"))
        #expect(html.contains("src=\"data:image/png;base64,"))
        #expect(html.contains("src=\"missing.png\""))
        #expect(!html.contains("photo.jpg\""))

        // overwrite refused without -ok, allowed with it
        #expect(conv.encodeImagesInHtml(inFile: path("page.html"), outFile: path("out/embedded.html"), excludeList: nil, addAlt: true, optimizeImage: true) == 1)
        conv.okayToOverwrite = true
        #expect(conv.encodeImagesInHtml(inFile: path("page.html"), outFile: path("out/embedded.html"), excludeList: nil, addAlt: true, optimizeImage: true) == 0)

        // width=50 resized the 200x100 photo to 50x25
        let re = try NSRegularExpression(pattern: #"src="data:image/\w+;base64,\s*([^"]+)"[^>]*width=50"#)
        let m = try #require(re.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)))
        let photo = try ImageCodec.load(data: ConvertHtml.decodeBase64((html as NSString).substring(with: m.range(at: 1)))).image
        #expect(photo.width == 50 && photo.height == 25)

        #expect(conv.extractImagesInHtml(inFile: path("out/embedded.html"), outFile: path("out/raw.html")) == 0)
        #expect(FileManager.default.fileExists(atPath: path("out/cnvimage100.png")))
        #expect(!(try String(contentsOfFile: path("out/raw.html"), encoding: .utf8)).contains("base64"))
        #expect(conv.summaryOfImagesInHtml(inFile: path("out/raw.html")) == 1)   // missing.png reported
    }

    @Test func excludeGlob() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ConvertHtml().encodeImagesInHtml(inFile: path("page.html"), outFile: path("excluded.html"), excludeList: ["*.png"], addAlt: true, optimizeImage: true) == 0)
        let html = try String(contentsOfFile: path("excluded.html"), encoding: .utf8)
        #expect(html.contains("src=\"alpha.png\""))
        #expect(!html.contains("photo.jpg\""))
    }

    @Test func base64FileRoundTrip() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ConvertData.b64Convert(inFilePat: path("alpha.png"), outFilePat: path("*.b64"), toB64: true) == 0)
        #expect(ConvertData.b64Convert(inFilePat: path("alpha.b64"), outFilePat: path("copy-*.png"), toB64: false) == 0)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path("alpha.png"))) == Data(contentsOf: URL(fileURLWithPath: path("copy-alpha.png"))))
        #expect(ConvertData.b64Convert(inFilePat: path("nothing*.xyz"), outFilePat: path("*"), toB64: true) == 1)
    }
}
