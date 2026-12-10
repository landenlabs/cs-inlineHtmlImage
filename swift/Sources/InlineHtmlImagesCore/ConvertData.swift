import Foundation

/// ConvertData - base64 encode / decode one or more files.
///
/// Author: Dennis Lang - https://landenlabs.com/
/// This file is part of InlineHtmlImages, GNU General Public License v3 or later.
public enum ConvertData {
    private static let chunk = 3 * 64 * 1024       // multiple of 3 so encoded chunks join cleanly

    /// Encode/Decode data files into base64 character stream.
    /// Input can contain simple wildcard '*' or '?'.
    /// If output contains '*' it is replaced with input filename, excluding extension.
    ///
    ///     inlinehtmlimages -toB64 -in '*.png' -out 'b64/*.b64'
    ///
    /// Files are streamed in chunks so memory use stays constant.
    /// - Returns: 0 if every file converted, 1 if any failed or nothing matched.
    public static func b64Convert(inFilePat: String, outFilePat: String, toB64: Bool) -> Int32 {
        let template = outFilePat.contains("*") ? outFilePat : outFilePat + "*"
        let addExt = !ConvertHtml.fileName(template).contains(".")

        let inDir = (inFilePat as NSString).deletingLastPathComponent
        let glob = (inFilePat as NSString).lastPathComponent
        let dir = inDir.isEmpty ? "." : inDir

        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: dir)
                .filter { fnmatch(glob, $0, 0) == 0 }
                .filter { var isDir: ObjCBool = false
                    return FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent($0), isDirectory: &isDir) && !isDir.boolValue }
                .sorted()
        } catch {
            ConWriter.colorizeLine("%0c  \(ConWriter.esc(error.localizedDescription))%0f\n  Verify directory path exists")
            return 1
        }
        if names.isEmpty {
            ConWriter.colorizeLine("%0c  No files match \(ConWriter.esc(inFilePat))%0f")
            return 1
        }

        var failed = 0
        for name in names {
            let inFile = inDir.isEmpty ? name : (inDir as NSString).appendingPathComponent(name)
            let ext = (name as NSString).pathExtension
            let baseName = (name as NSString).deletingPathExtension
            let outFile = template.replacingOccurrences(of: "*", with: baseName) + (addExt && !ext.isEmpty ? "." + ext : "")
            do {
                let (inLen, outLen) = try convert(inFile, outFile, toB64: toB64)
                let percent = inLen == 0 ? 0 : Double(outLen) * 100 / Double(inLen)
                ConWriter.colorizeLine(" %0a\(toB64 ? "Encoded" : "Decoded")%0f \(ConWriter.esc(inFile)) to \(ConWriter.esc(outFile))"
                    + " inSize:\(ConvertHtml.n0(inLen))  outSize:\(ConvertHtml.n0(outLen))  percent:\(String(format: "%.1f", percent))%%")
            } catch {
                failed += 1
                ConWriter.colorizeLine("%0c  Failed to convert \(ConWriter.esc(inFile)) to \(ConWriter.esc(outFile)), error:\(ConWriter.esc(error.localizedDescription))%0f\n")
            }
        }
        return failed == 0 ? 0 : 1
    }

    private static func isBase64Byte(_ b: UInt8) -> Bool {
        (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 43 || b == 47 || b == 61
    }

    private static func convert(_ inFile: String, _ outFile: String, toB64: Bool) throws -> (Int, Int) {
        let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: inFile))
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: outFile, contents: nil) else {
            throw ImageError("Cannot create \(outFile)")
        }
        let output = try FileHandle(forWritingTo: URL(fileURLWithPath: outFile))
        defer { try? output.close() }

        var inLen = 0
        var outLen = 0
        var pending = Data()        // decode: base64 chars not yet a multiple of 4
        while let block = try input.read(upToCount: chunk), !block.isEmpty {
            inLen += block.count
            let outData: Data
            if toB64 {
                outData = block.base64EncodedData()
            } else {
                pending.append(contentsOf: block.filter(isBase64Byte))
                let usable = pending.count / 4 * 4
                guard let decoded = Data(base64Encoded: pending.prefix(usable)) else { throw ImageError("Invalid base64 data") }
                outData = decoded
                pending = Data(pending.dropFirst(usable))
            }
            try output.write(contentsOf: outData)
            outLen += outData.count
        }
        if !pending.isEmpty { throw ImageError("Truncated base64 data") }
        return (inLen, outLen)
    }
}
