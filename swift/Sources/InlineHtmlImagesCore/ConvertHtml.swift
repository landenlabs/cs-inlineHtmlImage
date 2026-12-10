import Foundation

/// ConvertHtml - encode (embed) and decode (extract) images to/from Html.
///
/// Author: Dennis Lang - https://landenlabs.com/
/// This file is part of InlineHtmlImages, GNU General Public License v3 or later.
public final class ConvertHtml {
    public var okayToOverwrite = false

    /// Max worker threads used to load/optimize images while embedding.
    public var maxThreads = ProcessInfo.processInfo.activeProcessorCount

    public init() {}

    // MARK: - Html image reference parsing

    enum RefKind { case img, url }

    /// One image reference found in the html, either <img src=...> or image: url(...).
    /// Ranges are UTF-16 offsets (NSString) into the html text.
    struct ImageRef {
        let kind: RefKind
        let valueRange: NSRange
        let data: String
        let alt: String
        let width: Int
        let height: Int
        var isData: Bool { data.lowercased().hasPrefix("data") }
    }

    struct EncodeKey: Hashable, Sendable {
        let url: URL
        let maxWidth: Int
        let maxHeight: Int
    }

    struct EncodedImage: Sendable {
        let base64: String
        let fileType: String
        let mime: String
        let dimStr: String
    }

    final class ImageInfo {
        let name: String, fType: String, pType: String
        let width: Int, height: Int, depth: Int
        let byteCnt: Int
        var uses: [(width: Int, height: Int)] = []

        init(name: String, fType: String, pType: String, width: Int, height: Int, depth: Int, byteCnt: Int) {
            self.name = name; self.fType = fType; self.pType = pType
            self.width = width; self.height = height; self.depth = depth; self.byteCnt = byteCnt
        }
    }

    /// Regexes are created per conversion (NSRegularExpression is not Sendable).
    struct Patterns {
        private static func re(_ pattern: String) -> NSRegularExpression {
            // swiftlint:disable:next force_try
            try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
        private static let value = #"("[^"]+"|'[^']+'| *[^ ]+)"#
        let image = re(#"(<img [^>]+|image: *url[^)]+)"#)
        let src = re("src=" + value)
        let alt = re("alt=" + value)
        let width = re("width=" + value)
        let height = re("height=" + value)
        let url = re(#"url\(([^)]+)"#)
    }

    // MARK: - Commands

    /// EncodeImagesInHTML - change img and background-image from referencing an external
    /// image to an inline base64 data uri:
    ///
    ///     <img alt="Layout.png" src="Layout.png">  ->  <img alt="Layout.png" src="data:image/png;base64,...">
    ///     background-image: url("bg512.png");      ->  background-image: url("data:image/png;base64,...");
    ///
    /// Distinct images are loaded and optimized in parallel; an image referenced several
    /// times (same size) is only processed once.
    /// - Returns: 0 on success, 1 on any error.
    public func encodeImagesInHtml(inFile: String, outFile: String, excludeList: [String]?, addAlt: Bool, optimizeImage: Bool) -> Int32 {
        ConWriter.colorizeLine("\n\n\(Self.title)\n Encode\n")
        return runReporting {
            let inURL = URL(fileURLWithPath: inFile)
            let text = try Self.readText(inURL)
            let outURL = URL(fileURLWithPath: outFile)
            try throwIfExists(outURL)        // fail fast, before doing any image work
            let baseDir = inURL.deletingLastPathComponent()
            let excludes = Self.buildExcludeList(excludeList)
            let refs = Self.findImageRefs(text, Patterns()).filter { !$0.isData }

            // Pass 1 - classify each reference.
            let keys: [EncodeKey?] = refs.map { r in
                if Self.matches(r.data, excludes) { return nil }
                return Self.resolveImagePath(baseDir, r.data).map { EncodeKey(url: $0, maxWidth: r.width, maxHeight: r.height) }
            }

            // Pass 2 - load / resize / optimize distinct images in parallel.
            let results = Self.parallelMap(Array(Set(keys.compactMap { $0 })), maxThreads: maxThreads) {
                try Self.encodeImageFile($0, optimizeImage: optimizeImage)
            }

            // Pass 3 - write the html, in document order.
            var imageB64SizeTotal = 0
            var imageCnt = 0
            var errorCnt = 0
            try writeOutput(outURL) { out in
                var lastPos = 0
                for (r, key) in zip(refs, keys) {
                    guard let key else {
                        print((Self.matches(r.data, excludes) ? "Image excluded:" : "Image missing:") + r.data)
                        continue
                    }
                    let img: EncodedImage
                    switch results[key] {
                    case .success(let value)?:
                        img = value
                    case .failure(let error)?:
                        errorCnt += 1
                        ConWriter.colorizeLine("%0c\(ConWriter.esc(r.data)): \(ConWriter.esc(error.localizedDescription))%0f")
                        continue
                    case nil:
                        continue
                    }

                    print("  \(img.dimStr)  \(Self.n0(img.base64.count, 9)) \(img.fileType) \(r.data)")
                    imageB64SizeTotal += img.base64.count
                    imageCnt += 1

                    out += text.substring(with: NSRange(location: lastPos, length: r.valueRange.location - lastPos))
                    if r.kind == .img {
                        out += "src=\"data:image/\(img.mime);base64,\n"
                        out += img.base64
                        out += addAlt && r.alt.isEmpty ? "\" alt='\(Self.fileName(r.data))' " : "\" "
                    } else {
                        out += "url(\"data:image/\(img.mime);base64,"
                        out += img.base64
                        out += "\" "
                    }
                    lastPos = NSMaxRange(r.valueRange)
                }
                out += text.substring(from: lastPos)
            }

            ConWriter.colorizeLine("%0eEncoded #Images:\(Self.n0(imageCnt))   #Base64Bytes:\(Self.n0(imageB64SizeTotal)) %0f")
            return errorCnt == 0 ? 0 : 1
        }
    }

    /// ExtractImagesInHTML - change img and background-image base64 data streams back to
    /// external image references. Images are written as cnvimageNNN.png next to the output html.
    /// - Returns: 0 on success, 1 on any error.
    public func extractImagesInHtml(inFile: String, outFile: String) -> Int32 {
        ConWriter.colorizeLine("\n\n\(Self.title)\n Extract\n")
        return runReporting {
            let text = try Self.readText(URL(fileURLWithPath: inFile))
            let outURL = URL(fileURLWithPath: outFile)
            try throwIfExists(outURL)
            let outDir = outURL.deletingLastPathComponent()
            var imageNum = 100
            var imageB64SizeTotal = 0
            var imageCnt = 0
            var errorCnt = 0

            try writeOutput(outURL) { out in
                var lastPos = 0
                for r in Self.findImageRefs(text, Patterns()) where r.isData {
                    let imageName = "cnvimage\(imageNum).png"
                    imageNum += 1
                    guard let (_, imageBase64) = Self.splitDataUri(r.data) else {
                        print("Skipped non-base64 data uri: " + r.data.prefix(40))
                        continue
                    }
                    do {
                        let imageURL = outDir.appendingPathComponent(imageName)
                        try throwIfExists(imageURL)
                        let image = try ImageCodec.load(data: Self.decodeBase64(imageBase64)).image
                        guard let png = ImageCodec.encode(image, as: .png) else {
                            throw ImageError("Unable to encode \(imageName) as png")
                        }
                        try png.write(to: imageURL)
                        print("  \(Self.dimStr(image.width, image.height, ImageCodec.depth(image)))  \(Self.n0(imageBase64.utf16.count, 9)) \(imageName)")

                        imageB64SizeTotal += imageBase64.utf16.count
                        imageCnt += 1

                        out += text.substring(with: NSRange(location: lastPos, length: r.valueRange.location - lastPos))
                        out += r.kind == .img ? "src=\"" : "url(\""
                        out += imageName
                        out += "\" "
                        lastPos = NSMaxRange(r.valueRange)
                    } catch {
                        errorCnt += 1
                        Self.reportError(error)
                    }
                }
                out += text.substring(from: lastPos)
            }

            ConWriter.colorizeLine("%0eExtracted #Images:\(Self.n0(imageCnt))   #Base64Bytes:\(Self.n0(imageB64SizeTotal)) %0f")
            return errorCnt == 0 ? 0 : 1
        }
    }

    /// Report summary of images (encoded or regular) in html file.
    /// - Returns: 0 on success, 1 on any error.
    public func summaryOfImagesInHtml(inFile: String) -> Int32 {
        ConWriter.colorizeLine("\n\n\(Self.title)\n Summary\n")
        return runReporting(prefix: "infile ") {
            let inURL = URL(fileURLWithPath: inFile)
            let text = try Self.readText(inURL)
            let baseDir = inURL.deletingLastPathComponent()
            print(inURL.lastPathComponent)

            var imageB64SizeTotal = 0
            var encodedImageCnt = 0
            var rawImageCnt = 0
            var errorCnt = 0
            var infos: [String: ImageInfo] = [:]
            var order: [ImageInfo] = []

            for r in Self.findImageRefs(text, Patterns()) {
                do {
                    if r.isData {
                        guard let (header, imageBase64) = Self.splitDataUri(r.data) else { continue }
                        let image = try ImageCodec.load(data: Self.decodeBase64(imageBase64)).image
                        encodedImageCnt += 1
                        print("  \(Self.pad(String(encodedImageCnt), 3))# Encoded \(Self.dimStr(image.width, image.height, ImageCodec.depth(image)))"
                            + "  Length(Base64):\(Self.n0(imageBase64.utf16.count, 9)) \(Self.pad(ImageCodec.pixelFormat(image), 20)) \(header)")
                        imageB64SizeTotal += imageBase64.utf16.count
                        continue
                    }

                    let info: ImageInfo
                    if let existing = infos[r.data] {
                        info = existing
                    } else {
                        guard let url = Self.resolveImagePath(baseDir, r.data) else { throw ImageError("Image missing:" + r.data) }
                        let loaded = try ImageCodec.load(url: url)
                        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
                        info = ImageInfo(
                            name: r.data, fType: loaded.format?.ext ?? "unk", pType: ImageCodec.pixelFormat(loaded.image),
                            width: loaded.image.width, height: loaded.image.height, depth: ImageCodec.depth(loaded.image),
                            byteCnt: Self.base64Length(size))
                        infos[r.data] = info
                        order.append(info)
                    }
                    info.uses.append((r.width, r.height))
                    rawImageCnt += 1
                    imageB64SizeTotal += info.byteCnt
                } catch {
                    errorCnt += 1
                    Self.reportError(error)
                }
            }

            if encodedImageCnt != 0 { print() }
            for (idx, info) in order.enumerated() {
                print("  \(Self.pad(String(idx + 1), 3))#   Image \(Self.dimStr(info.width, info.height, info.depth))"
                    + "  Length(Base64):\(Self.n0(info.byteCnt, 9)) \(Self.pad(info.pType, 20)) \(info.fType) \(info.name)")
                for use in info.uses where use.width != 0 || use.height != 0 {
                    print("       Use Width:\(use.width != 0 ? Self.n0(use.width) : "na")  Height:\(use.height != 0 ? Self.n0(use.height) : "na")")
                }
            }

            ConWriter.colorizeLine("%0eSummary Images #Native:\(Self.n0(rawImageCnt))   #Encoded:\(Self.n0(encodedImageCnt))   #Base64Bytes:\(Self.n0(imageB64SizeTotal)) %0f")
            return errorCnt == 0 ? 0 : 1
        }
    }

    // MARK: - Helpers

    private func throwIfExists(_ url: URL) throws {
        if !okayToOverwrite && FileManager.default.fileExists(atPath: url.path) {
            throw ImageError("\(url.path) already exists")
        }
    }

    /// Write output to a temp file next to outFile and rename it into place only on success,
    /// so a failure never leaves a truncated output file (and in == out with -ok is safe).
    private func writeOutput(_ outURL: URL, _ build: (inout String) throws -> Void) throws {
        try throwIfExists(outURL)
        var out = ""
        try build(&out)
        let tmp = outURL.deletingLastPathComponent()
            .appendingPathComponent(".\(outURL.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(out.utf8).write(to: tmp)
        if rename(tmp.path, outURL.path) != 0 {
            throw ImageError("Cannot write \(outURL.path): \(String(cString: strerror(errno)))")
        }
    }

    private func runReporting(prefix: String = "", _ block: () throws -> Int32) -> Int32 {
        do {
            return try block()
        } catch {
            ConWriter.colorizeLine(prefix + "%0c" + ConWriter.esc(error.localizedDescription) + "%0f")
            return 1
        }
    }

    private static func reportError(_ error: Error) {
        ConWriter.colorizeLine("%0c" + ConWriter.esc(error.localizedDescription) + "%0f")
    }

    /// Run `work` for each item on a bounded OperationQueue, capturing failures per item.
    static func parallelMap<K: Hashable & Sendable, V: Sendable>(
        _ items: [K], maxThreads: Int, _ work: @escaping @Sendable (K) throws -> V
    ) -> [K: Result<V, Error>] {
        let box = ResultBox<K, V>()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(1, min(maxThreads, items.count))
        for item in items {
            queue.addOperation {
                let result = Result { try work(item) }
                box.lock.withLock { box.results[item] = result }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return box.results
    }

    /// Program title banner (with %BF color codes).
    public static var title: String {
        var build = "unknown"
        if let exe = Bundle.main.executableURL,
           let date = try? exe.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            build = date.formatted(.iso8601.year().month().day())
        }
        return "%0eInlineHtmlImages v\(appVersion) (Swift)\n Build:%0f  \(build)\n %0eAuthor:%0f Dennis Lang\n %0eWeb:%0f    landenlabs.com"
    }

    /// Read html; invalid UTF-8 bytes become U+FFFD instead of failing.
    static func readText(_ url: URL) throws -> NSString {
        String(decoding: try Data(contentsOf: url), as: UTF8.self) as NSString
    }

    private static func cleanValue(_ match: NSTextCheckingResult?, in str: NSString) -> String {
        guard let match, match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound else { return "" }
        return str.substring(with: match.range(at: 1))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func findImageRefs(_ text: NSString, _ pats: Patterns) -> [ImageRef] {
        pats.image.matches(in: text as String, range: NSRange(location: 0, length: text.length)).compactMap { tag in
            let imgStr = text.substring(with: tag.range) as NSString
            let full = NSRange(location: 0, length: imgStr.length)
            let offset = tag.range.location
            switch imgStr.substring(to: 1).lowercased() {
            case "i":
                guard let v = pats.url.firstMatch(in: imgStr as String, range: full) else { return nil }
                return ImageRef(kind: .url, valueRange: NSRange(location: offset + v.range.location, length: v.range.length),
                                data: cleanValue(v, in: imgStr), alt: "", width: 0, height: 0)
            case "<":
                guard let v = pats.src.firstMatch(in: imgStr as String, range: full) else { return nil }
                return ImageRef(
                    kind: .img, valueRange: NSRange(location: offset + v.range.location, length: v.range.length),
                    data: cleanValue(v, in: imgStr),
                    alt: cleanValue(pats.alt.firstMatch(in: imgStr as String, range: full), in: imgStr),
                    width: Int(cleanValue(pats.width.firstMatch(in: imgStr as String, range: full), in: imgStr)) ?? 0,
                    height: Int(cleanValue(pats.height.firstMatch(in: imgStr as String, range: full), in: imgStr)) ?? 0)
            default:
                return nil
            }
        }
    }

    static func fileName(_ ref: String) -> String {
        String(ref.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? Substring(ref))
    }

    /// Resolve an image reference relative to the html file directory.
    /// Falls back to the URL-decoded name (ex: my%20image.png).
    static func resolveImagePath(_ baseDir: URL, _ imageRef: String) -> URL? {
        if imageRef.isEmpty || imageRef.contains("://") { return nil }
        var candidates = [imageRef]
        if let decoded = imageRef.removingPercentEncoding, decoded != imageRef { candidates.append(decoded) }
        for candidate in candidates {
            let url = (candidate.hasPrefix("/") ? URL(fileURLWithPath: candidate) : baseDir.appendingPathComponent(candidate))
                .standardizedFileURL
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue { return url }
        }
        return nil
    }

    /// Split "data:image/png;base64,xxxx" into header and base64 payload, or nil if not base64.
    static func splitDataUri(_ data: String) -> (String, String)? {
        guard let comma = data.firstIndex(of: ",") else { return nil }
        let header = String(data[..<comma])
        guard header.lowercased().contains(";base64") else { return nil }
        return (header, String(data[data.index(after: comma)...]))
    }

    /// Decoding ignores line breaks / whitespace inside the data.
    static func decodeBase64(_ base64: String) throws -> Data {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
            throw ImageError("Invalid base64 image data")
        }
        return data
    }

    static func base64Length(_ byteCount: Int) -> Int { (byteCount + 2) / 3 * 4 }

    /// Number with thousands separators, optionally right aligned to `width`.
    static func n0(_ value: Int, _ width: Int = 0) -> String { pad(value.formatted(), width) }

    static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : String(repeating: " ", count: width - s.count) + s
    }

    static func dimStr(_ width: Int, _ height: Int, _ depth: Int) -> String {
        depth != 0
            ? "Dim:\(n0(width, 6)) x \(n0(height, 5)) x \(n0(depth, 2))"
            : "Dim:\(n0(width, 6)) x \(n0(height, 5))     "
    }

    /// Patterns are file globs (* and ?), multiple patterns separated by '|'.
    /// A pattern matches either the full reference or its file name.
    static func buildExcludeList(_ patterns: [String]?) -> [NSRegularExpression] {
        (patterns ?? [])
            .flatMap { $0.split(separator: "|") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .compactMap { glob in
                let re = NSRegularExpression.escapedPattern(for: glob)
                    .replacingOccurrences(of: "\\*", with: ".*")
                    .replacingOccurrences(of: "\\?", with: ".")
                return try? NSRegularExpression(pattern: "^\(re)$", options: [.caseInsensitive])
            }
    }

    static func matches(_ str: String, _ list: [NSRegularExpression]) -> Bool {
        if list.isEmpty { return false }
        let name = fileName(str)
        return list.contains { re in
            [str, name].contains { re.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
        }
    }

    /// Load image, optionally resize it, and pick the smallest encoding (jpg, png, gif).
    /// Thread safe - every image object used is local to the call.
    static func encodeImageFile(_ key: EncodeKey, optimizeImage: Bool) throws -> EncodedImage {
        let loaded = try ImageCodec.load(url: key.url)
        let src = loaded.image
        let hasAlpha = ImageCodec.hasTransparentPixel(src)

        var work = src
        var workFmt = loaded.format
        if key.maxWidth + key.maxHeight != 0 {
            let size = ImageCodec.resizeKeepAspect(width: src.width, height: src.height, maxWidth: key.maxWidth, maxHeight: key.maxHeight)
            if size.width * size.height < src.width * src.height {
                work = try ImageCodec.resize(src, width: size.width, height: size.height)
                workFmt = nil       // in-memory bitmap, no file format
            }
        }

        var bestFmt = (optimizeImage ? loaded.format : workFmt) ?? .png
        var best: Data
        if let bytes = ImageCodec.encode(work, as: bestFmt) {
            best = bytes
        } else {
            bestFmt = .png
            guard let bytes = ImageCodec.encode(work, as: .png) else { throw ImageError("Unable to encode \(key.url.path)") }
            best = bytes
        }

        if optimizeImage {
            var candidates: [ImageFmt] = []
            if !hasAlpha && workFmt != .jpeg { candidates.append(.jpeg) }
            if workFmt != .png { candidates.append(.png) }
            if !hasAlpha && workFmt != .gif { candidates.append(.gif) }
            for fmt in candidates where fmt != bestFmt {
                guard let bytes = ImageCodec.encode(work, as: fmt) else { continue }
                if base64Length(bytes.count) < base64Length(best.count) {
                    best = bytes
                    bestFmt = fmt
                }
            }
        }

        return EncodedImage(base64: best.base64EncodedString(), fileType: bestFmt.ext, mime: bestFmt.mime,
                            dimStr: dimStr(work.width, work.height, ImageCodec.depth(work)))
    }
}

/// Thread safe result collector for `ConvertHtml.parallelMap` (all access goes through `lock`).
final class ResultBox<K: Hashable, V>: @unchecked Sendable {
    var results: [K: Result<V, Error>] = [:]
    let lock = NSLock()
}
