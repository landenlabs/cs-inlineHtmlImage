using System.Buffers;
using System.Collections.Concurrent;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace InlineHtmlImages_NS;

/// <summary>
/// ConvertHtml - main class to encode (embed) and decode (extract) images to/from Html.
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
internal sealed partial class ConvertHtml
{
    [GeneratedRegex("(<img [^>]+|image: *url[^)]+)", RegexOptions.IgnoreCase)]
    private static partial Regex ImagePat();

    [GeneratedRegex("src=(\"[^\"]+\"|'[^']+'| *[^ ]+)", RegexOptions.IgnoreCase)]
    private static partial Regex ImageSrcPat();

    [GeneratedRegex("alt=(\"[^\"]+\"|'[^']+'| *[^ ]+)", RegexOptions.IgnoreCase)]
    private static partial Regex ImageAltPat();

    [GeneratedRegex("width=(\"[^\"]+\"|'[^']+'| *[^ ]+)", RegexOptions.IgnoreCase)]
    private static partial Regex ImageWidthPat();

    [GeneratedRegex("height=(\"[^\"]+\"|'[^']+'| *[^ ]+)", RegexOptions.IgnoreCase)]
    private static partial Regex ImageHeightPat();

    [GeneratedRegex(@"url\(([^)]+)", RegexOptions.IgnoreCase)]
    private static partial Regex ImageUrlPat();

    public bool OkayToOverwrite { get; set; }

    /// <summary>Max worker threads used to load/optimize images while embedding.</summary>
    public int MaxThreads { get; set; } = Environment.ProcessorCount;

    #region ---- Html image reference parsing ----

    private enum RefKind { Img, Url }

    /// <summary>One image reference found in the html, either &lt;img src=...&gt; or image: url(...)</summary>
    private sealed record ImageRef(RefKind Kind, int ValueStart, int ValueLength, string Data, string Alt, int Width, int Height)
    {
        public int ValueEnd => ValueStart + ValueLength;
        public bool IsData => Data.StartsWith("data", StringComparison.OrdinalIgnoreCase);
    }

    private static string GetMatch(Match? match) =>
        match is { Success: true } ? match.Groups[1].Value.Trim().Trim('"', '\'').Trim() : string.Empty;

    private static IEnumerable<ImageRef> FindImageRefs(string text)
    {
        foreach (Match tag in ImagePat().Matches(text))
        {
            string imgStr = tag.Value;
            switch (char.ToLowerInvariant(imgStr[0]))
            {
                case 'i':   // background-image: url(foo.png);
                {
                    Match value = ImageUrlPat().Match(imgStr);
                    if (value.Success)
                        yield return new ImageRef(RefKind.Url, tag.Index + value.Index, value.Length, GetMatch(value), "", 0, 0);
                    break;
                }
                case '<':   // <img src="foo.png">
                {
                    Match value = ImageSrcPat().Match(imgStr);
                    if (value.Success)
                    {
                        _ = int.TryParse(GetMatch(ImageWidthPat().Match(imgStr)), out int width);
                        _ = int.TryParse(GetMatch(ImageHeightPat().Match(imgStr)), out int height);
                        yield return new ImageRef(RefKind.Img, tag.Index + value.Index, value.Length, GetMatch(value),
                            GetMatch(ImageAltPat().Match(imgStr)), width, height);
                    }
                    break;
                }
            }
        }
    }

    /// <summary>
    /// Resolve an image reference relative to the html file directory.
    /// Falls back to the URL-decoded name (ex: my%20image.png).
    /// </summary>
    private static string? ResolveImagePath(string baseDir, string imageRef)
    {
        if (imageRef.Length == 0 || imageRef.Contains("://"))
            return null;
        try
        {
            string path = Path.GetFullPath(Path.Combine(baseDir, imageRef));
            if (File.Exists(path))
                return path;

            string unescaped = Uri.UnescapeDataString(imageRef);
            if (unescaped != imageRef)
            {
                path = Path.GetFullPath(Path.Combine(baseDir, unescaped));
                if (File.Exists(path))
                    return path;
            }
        }
        catch (ArgumentException) { }   // invalid path characters
        return null;
    }

    /// <summary>Split "data:image/png;base64,xxxx" into header and base64 payload.</summary>
    private static bool TrySplitDataUri(string data, out string header, out string base64)
    {
        int comma = data.IndexOf(',');
        if (comma < 0 || data.IndexOf(";base64", 0, comma, StringComparison.OrdinalIgnoreCase) < 0)
        {
            header = base64 = string.Empty;
            return false;
        }
        header = data[..comma];
        base64 = data[(comma + 1)..];   // Convert.FromBase64String ignores embedded whitespace / newlines.
        return true;
    }

    #endregion

    #region ---- Image helpers ----

    private const string Dim3Fmt = "Dim:{0,6:N0} x {1,5:N0} x {2,2:N0}";
    private const string Dim2Fmt = "Dim:{0,6:N0} x {1,5:N0}     ";

    private static string GetImageDimStr(int width, int height, int depth) =>
        depth != 0 ? string.Format(Dim3Fmt, width, height, depth) : string.Format(Dim2Fmt, width, height);

    private static string GetImageDimStr(Image image) =>
        GetImageDimStr(image.Width, image.Height, Image.GetPixelFormatSize(image.PixelFormat));

    private static bool HasAlphaFlag(Image image) => (image.Flags & (int)ImageFlags.HasAlpha) != 0;

    private static int Base64Length(long byteCount) => checked((int)((byteCount + 2) / 3 * 4));

    private static Image LoadImage(string path) => Image.FromFile(path, useEmbeddedColorManagement: true);

    /// <summary>Decode base64 data into an image. The caller must dispose the result.</summary>
    private static Image Base64ToImage(string base64)
    {
        byte[] bytes = Convert.FromBase64String(base64);
        // GDI+ needs the stream for the life of the image. A MemoryStream owns no unmanaged
        // resources, so it is simply collected along with the image once that is disposed.
        return Image.FromStream(new MemoryStream(bytes, writable: false), useEmbeddedColorManagement: true);
    }

    private static byte[] Encode(Image image, ImageFormat format)
    {
        using var ms = new MemoryStream();
        image.Save(ms, format);
        return ms.ToArray();
    }

    /// <summary>Return image file type (extension) from ImageFormat, or null if not a supported output format.</summary>
    private static string? GetImageType(ImageFormat imageFormat) => imageFormat.Guid switch
    {
        var g when g == ImageFormat.Bmp.Guid => "bmp",
        var g when g == ImageFormat.Jpeg.Guid => "jpg",
        var g when g == ImageFormat.Png.Guid => "png",
        var g when g == ImageFormat.Gif.Guid => "gif",
        var g when g == ImageFormat.Tiff.Guid => "tiff",
        var g when g == ImageFormat.Wmf.Guid => "wmf",
        _ => null,
    };

    /// <summary>Return MIME subtype for data URI, ex image/jpeg.</summary>
    private static string GetMimeSubtype(ImageFormat imageFormat) => GetImageType(imageFormat) switch
    {
        "jpg" => "jpeg",
        "wmf" => "x-wmf",
        null => "png",
        var t => t,
    };

    /// <summary>Formats GDI+ can encode; anything else (MemoryBmp, Icon, Emf, ...) saves as Png.</summary>
    private static ImageFormat ToSaveFormat(ImageFormat format) =>
        GetImageType(format) is null || format.Guid == ImageFormat.Wmf.Guid ? ImageFormat.Png : format;

    /// <summary>
    /// Compute image size which fits in max dimensions while keeping aspect ratio.
    /// </summary>
    private static Size ResizeKeepAspect(Size current, int maxWidth, int maxHeight)
    {
        double width = current.Width;
        double height = current.Height;
        if (maxWidth > 0 && width > maxWidth)
        {
            height *= maxWidth / width;
            width = maxWidth;
        }
        if (maxHeight > 0 && height > maxHeight)
        {
            width *= maxHeight / height;
            height = maxHeight;
        }
        return new Size(Math.Max(1, (int)Math.Round(width)), Math.Max(1, (int)Math.Round(height)));
    }

    /// <summary>
    /// Return true if any pixel has transparent alpha (!= 255).
    /// Uses LockBits and scans one row at a time (GetPixel is ~100x slower).
    /// </summary>
    private static bool HasTransparentPixel(Image image)
    {
        Bitmap? owned = image is Bitmap ? null : new Bitmap(image);
        Bitmap bmp = owned ?? (Bitmap)image;
        try
        {
            var rect = new Rectangle(0, 0, bmp.Width, bmp.Height);
            BitmapData data = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            int rowBytes = bmp.Width * 4;
            byte[] row = ArrayPool<byte>.Shared.Rent(rowBytes);
            try
            {
                for (int y = 0; y < data.Height; y++)
                {
                    Marshal.Copy(data.Scan0 + (nint)y * data.Stride, row, 0, rowBytes);
                    ReadOnlySpan<uint> pixels = MemoryMarshal.Cast<byte, uint>(row.AsSpan(0, rowBytes));
                    foreach (uint argb in pixels)
                    {
                        if (argb < 0xFF000000u)     // alpha is the high byte (BGRA little endian)
                            return true;
                    }
                }
            }
            finally
            {
                ArrayPool<byte>.Shared.Return(row);
                bmp.UnlockBits(data);
            }
            return false;
        }
        finally
        {
            owned?.Dispose();
        }
    }

    private static Bitmap ResizeImage(Image src, Size newSize)
    {
        var newImage = new Bitmap(newSize.Width, newSize.Height, PixelFormat.Format32bppArgb);
        try
        {
            using Graphics graphic = Graphics.FromImage(newImage);
            graphic.Clear(Color.Transparent);
            graphic.InterpolationMode = InterpolationMode.HighQualityBicubic;
            graphic.SmoothingMode = SmoothingMode.HighQuality;
            graphic.PixelOffsetMode = PixelOffsetMode.HighQuality;
            graphic.CompositingQuality = CompositingQuality.HighQuality;
            graphic.DrawImage(src, 0, 0, newSize.Width, newSize.Height);
            return newImage;
        }
        catch
        {
            newImage.Dispose();
            throw;
        }
    }

    private readonly record struct EncodeKey(string Path, int MaxWidth, int MaxHeight);

    private sealed record EncodedImage(string Base64, string FileType, string MimeSubtype, string DimStr);

    /// <summary>
    /// Load image, optionally resize it, and pick the smallest encoding (jpg, png, gif).
    /// Thread safe - every GDI+ object used is local to the call.
    /// </summary>
    private static EncodedImage EncodeImageFile(EncodeKey key, bool optimizeImage)
    {
        using Image src = LoadImage(key.Path);
        ImageFormat srcFmt = src.RawFormat;
        bool hasAlpha = HasAlphaFlag(src) && HasTransparentPixel(src);

        Bitmap? resized = null;
        if (key.MaxWidth + key.MaxHeight != 0)
        {
            Size newSize = ResizeKeepAspect(src.Size, key.MaxWidth, key.MaxHeight);
            if ((long)newSize.Width * newSize.Height < (long)src.Width * src.Height)
                resized = ResizeImage(src, newSize);
        }

        using (resized)
        {
            Image work = resized ?? src;
            ImageFormat bestFmt = ToSaveFormat(optimizeImage ? srcFmt : work.RawFormat);
            byte[] best = Encode(work, bestFmt);

            if (optimizeImage)
            {
                ImageFormat workFmt = work.RawFormat;
                List<ImageFormat> candidates = [];
                if (!hasAlpha && workFmt.Guid != ImageFormat.Jpeg.Guid)
                    candidates.Add(ImageFormat.Jpeg);
                if (workFmt.Guid != ImageFormat.Png.Guid)
                    candidates.Add(ImageFormat.Png);
                if (!hasAlpha && workFmt.Guid != ImageFormat.Gif.Guid)
                    candidates.Add(ImageFormat.Gif);

                foreach (ImageFormat fmt in candidates)
                {
                    if (fmt.Guid == bestFmt.Guid)
                        continue;
                    byte[] bytes = Encode(work, fmt);
                    if (Base64Length(bytes.Length) < Base64Length(best.Length))
                    {
                        best = bytes;
                        bestFmt = fmt;
                    }
                }
            }

            return new EncodedImage(Convert.ToBase64String(best), GetImageType(bestFmt) ?? "png",
                GetMimeSubtype(bestFmt), GetImageDimStr(work));
        }
    }

    #endregion

    #region ---- Title / misc ----

    /// <summary>
    /// Return build (compile) date from the BuildDate assembly metadata set in the csproj.
    /// </summary>
    private static DateTime? GetBuildDate()
    {
        string? value = Assembly.GetExecutingAssembly()
            .GetCustomAttributes<AssemblyMetadataAttribute>()
            .FirstOrDefault(a => a.Key == "BuildDate")?.Value;
        return DateTime.TryParseExact(value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var dt)
            ? dt : null;
    }

    private static readonly Lazy<string> Title = new(() =>
    {
        Assembly assembly = Assembly.GetExecutingAssembly();
        string version = assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion
            ?? assembly.GetName().Version?.ToString(3) ?? "?";
        string build = GetBuildDate() is { } dt ? dt.ToString("d") : "unknown";
        return $"%0eInlineHtmlImages v{version}\n Build:%0f  {build}\n %0eAuthor:%0f Dennis Lang\n %0eWeb:%0f    landenlabs.com";
    });

    /// <summary>
    /// Return Program Title banner.
    /// </summary>
    public static string GetTitle() => Title.Value;

    /// <summary>
    /// Return true if str matches any of the patterns in matchList.
    /// Patterns are file globs (* and ?), multiple patterns separated by '|'.
    /// A pattern matches either the full reference or its file name.
    /// </summary>
    private static bool Matches(string str, IReadOnlyList<Regex> matchList)
    {
        if (matchList.Count == 0)
            return false;
        string fileName = Path.GetFileName(str);
        return matchList.Any(re => re.IsMatch(str) || re.IsMatch(fileName));
    }

    private static List<Regex> BuildExcludeList(IEnumerable<string>? patterns) =>
        patterns is null ? [] :
        [
            .. patterns
                .SelectMany(p => p.Split('|', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
                .Select(glob => new Regex("^" + Regex.Escape(glob).Replace(@"\*", ".*").Replace(@"\?", ".") + "$",
                    RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
        ];

    private void ThrowIfExists(string outFile)
    {
        if (!OkayToOverwrite && File.Exists(outFile))
            throw new IOException($"{outFile} already exists");
    }

    /// <summary>
    /// Write output to a temp file next to outFile and move it into place only on success,
    /// so a failure never leaves a truncated output file (and in == out with -ok is safe).
    /// </summary>
    private void WriteOutput(string outFile, Action<TextWriter> write)
    {
        string fullOut = Path.GetFullPath(outFile);
        ThrowIfExists(fullOut);
        string tmpFile = fullOut + "." + Guid.NewGuid().ToString("N")[..8] + ".tmp";
        try
        {
            using (var writer = new StreamWriter(tmpFile, append: false))
            {
                write(writer);
            }
            File.Move(tmpFile, fullOut, overwrite: true);
        }
        finally
        {
            if (File.Exists(tmpFile))
                File.Delete(tmpFile);
        }
    }

    private static void ReportError(Exception ex) => ConWriter.ColorizeLine("%0c" + ConWriter.Esc(ex.Message) + "%0f");

    #endregion

    /// <summary>
    /// EncodeImagesInHTML - method to encode (embed) images in HTML.
    /// Change img and background-image from referencing an external image
    /// to using an encoded base64 data stream.
    ///
    /// Change:
    ///      &lt;img alt="Layout.png" src="Layout.png"&gt;
    ///      background-image: url("bg512.png");
    /// To:
    ///      &lt;img alt="Layout.png" src="data:image/png;base64,
    ///      iVBORw0KGgoAAAANSUhEUgAAAyoAAAItCAMAAADhZX75AAAAAXNSR0IArs4c6QAAAARnQU1BAACx
    ///      ...
    ///      Ay+c0HNURhcv/v/HlI9ftYoZ9wAAAABJRU5ErkJggg=="&gt;
    ///      background-image: url("data:image/png;base64,xxxxxxx==");
    ///
    /// Distinct images are loaded and optimized in parallel; an image referenced
    /// several times (same size) is only processed once.
    /// </summary>
    /// <returns>0 on success, 1 on any error.</returns>
    public int EncodeImagesInHTML(string inFile, string outFile, IEnumerable<string>? excludeList, bool addAlt, bool optimizeImage)
    {
        ConWriter.ColorizeLine("\n\n" + GetTitle() + "\n Encode\n");
        try
        {
            string text = File.ReadAllText(inFile);
            ThrowIfExists(outFile);     // fail fast, before doing any image work
            string baseDir = Path.GetDirectoryName(Path.GetFullPath(inFile))!;
            List<Regex> excludes = BuildExcludeList(excludeList);
            List<ImageRef> refs = [.. FindImageRefs(text).Where(r => !r.IsData)];

            // Pass 1 - classify each reference.
            var keys = new EncodeKey?[refs.Count];
            for (int idx = 0; idx < refs.Count; idx++)
            {
                ImageRef r = refs[idx];
                if (Matches(r.Data, excludes))
                    continue;
                if (ResolveImagePath(baseDir, r.Data) is { } path)
                    keys[idx] = new EncodeKey(path, r.Width, r.Height);
            }

            // Pass 2 - load / resize / optimize distinct images in parallel.
            // Failures are captured and reported in document order in pass 3.
            var results = new ConcurrentDictionary<EncodeKey, (EncodedImage? Image, Exception? Error)>();
            Parallel.ForEach(
                keys.OfType<EncodeKey>().Distinct(),
                new ParallelOptions { MaxDegreeOfParallelism = Math.Max(1, MaxThreads) },
                key =>
                {
                    try { results[key] = (EncodeImageFile(key, optimizeImage), null); }
                    catch (Exception ex) { results[key] = (null, ex); }
                });

            // Pass 3 - write the html, in document order.
            int imageB64SizeTotal = 0, imageCnt = 0, errorCnt = 0;
            WriteOutput(outFile, writer =>
            {
                int lastPos = 0;
                for (int idx = 0; idx < refs.Count; idx++)
                {
                    ImageRef r = refs[idx];
                    if (keys[idx] is not { } key)
                    {
                        Console.WriteLine((Matches(r.Data, excludes) ? "Image excluded:" : "Image missing:") + r.Data);
                        continue;
                    }

                    if (results[key] is not (EncodedImage img, _))
                    {
                        errorCnt++;
                        ConWriter.ColorizeLine($"%0c{ConWriter.Esc(r.Data)}: {ConWriter.Esc(results[key].Error?.Message)}%0f");
                        continue;
                    }

                    Console.WriteLine($"  {img.DimStr}  {img.Base64.Length,9:N0} {img.FileType} {r.Data}");
                    imageB64SizeTotal += img.Base64.Length;
                    imageCnt++;

                    writer.Write(text.AsSpan(lastPos, r.ValueStart - lastPos));
                    if (r.Kind == RefKind.Img)
                    {
                        writer.Write($"src=\"data:image/{img.MimeSubtype};base64,\n");
                        writer.Write(img.Base64);
                        writer.Write(addAlt && string.IsNullOrEmpty(r.Alt) ? $"\" alt='{Path.GetFileName(r.Data)}' " : "\" ");
                    }
                    else
                    {
                        writer.Write($"url(\"data:image/{img.MimeSubtype};base64,");
                        writer.Write(img.Base64);
                        writer.Write("\" ");
                    }
                    lastPos = r.ValueEnd;
                }
                writer.Write(text.AsSpan(lastPos));
            });

            ConWriter.ColorizeLine($"%0eEncoded #Images:{imageCnt:N0}   #Base64Bytes:{imageB64SizeTotal:N0} %0f");
            return errorCnt == 0 ? 0 : 1;
        }
        catch (Exception ex)
        {
            ReportError(ex);
            return 1;
        }
    }

    /// <summary>
    /// ExtractImagesInHTML - method to decode (extract) encoded images from HTML.
    /// Change img and background-image base64 data streams back to external
    /// image references. Images are written as cnvimageNNN.png next to the output html.
    ///
    /// Change:
    ///      &lt;img alt="Layout.png" src="data:image/png;base64,xxx...xxx=="&gt;
    ///  or  background-image: url("data:image/png;base64,xxxxxxx==");
    /// To:
    ///      &lt;img alt="Layout.png" src="cnvimage100.png"&gt;
    ///  or  background-image: url("cnvimage101.png");
    /// </summary>
    /// <returns>0 on success, 1 on any error.</returns>
    public int ExtractImagesInHTML(string inFile, string outFile)
    {
        ConWriter.ColorizeLine("\n\n" + GetTitle() + "\n Extract\n");
        try
        {
            string text = File.ReadAllText(inFile);
            ThrowIfExists(outFile);
            string outDir = Path.GetDirectoryName(Path.GetFullPath(outFile))!;
            int imageNum = 100;
            int imageB64SizeTotal = 0, imageCnt = 0, errorCnt = 0;

            WriteOutput(outFile, writer =>
            {
                int lastPos = 0;
                foreach (ImageRef r in FindImageRefs(text))
                {
                    // Ignore non-encoded images
                    if (!r.IsData)
                        continue;

                    string imageName = $"cnvimage{imageNum++}.png";
                    if (!TrySplitDataUri(r.Data, out _, out string imageBase64))
                    {
                        Console.WriteLine("Skipped non-base64 data uri: " + r.Data[..Math.Min(40, r.Data.Length)]);
                        continue;
                    }

                    try
                    {
                        string imagePath = Path.Combine(outDir, imageName);
                        ThrowIfExists(imagePath);
                        using Image image = Base64ToImage(imageBase64);
                        image.Save(imagePath, ImageFormat.Png);
                        Console.WriteLine($"  {GetImageDimStr(image)}  {imageBase64.Length,9:N0} {imageName}");

                        imageB64SizeTotal += imageBase64.Length;
                        imageCnt++;

                        writer.Write(text.AsSpan(lastPos, r.ValueStart - lastPos));
                        writer.Write(r.Kind == RefKind.Img ? "src=\"" : "url(\"");
                        writer.Write(imageName);
                        writer.Write("\" ");
                        lastPos = r.ValueEnd;
                    }
                    catch (Exception ex) when (ex is IOException or FormatException or ArgumentException or OutOfMemoryException or ExternalException)
                    {
                        errorCnt++;
                        ReportError(ex);
                    }
                }
                writer.Write(text.AsSpan(lastPos));
            });

            ConWriter.ColorizeLine($"%0eExtracted #Images:{imageCnt:N0}   #Base64Bytes:{imageB64SizeTotal:N0} %0f");
            return errorCnt == 0 ? 0 : 1;
        }
        catch (Exception ex)
        {
            ReportError(ex);
            return 1;
        }
    }

    private sealed record ImageInfo(string Name, string FType, string PType, int Width, int Height, int Depth, int ByteCnt)
    {
        public List<(int Width, int Height)> Uses { get; } = [];
    }

    /// <summary>
    /// Report summary of images (encoded or regular) in html file.
    /// </summary>
    /// <param name="inFile">Input html to examine for images. </param>
    /// <returns>0 on success, 1 on any error.</returns>
    public int SummaryOfImagesInHTML(string inFile)
    {
        ConWriter.ColorizeLine("\n\n" + GetTitle() + "\n Summary\n");
        try
        {
            string text = File.ReadAllText(inFile);
            string baseDir = Path.GetDirectoryName(Path.GetFullPath(inFile))!;
            Console.WriteLine(Path.GetFileName(inFile));

            int imageB64SizeTotal = 0, encodedImageCnt = 0, rawImageCnt = 0, errorCnt = 0;
            var imageInfos = new Dictionary<string, ImageInfo>();
            var imageOrder = new List<ImageInfo>();

            foreach (ImageRef r in FindImageRefs(text))
            {
                try
                {
                    if (r.IsData)
                    {
                        if (!TrySplitDataUri(r.Data, out string header, out string imageBase64))
                            continue;
                        using Image image = Base64ToImage(imageBase64);
                        Console.WriteLine($"  {++encodedImageCnt,3:N0}# Encoded {GetImageDimStr(image)}  Length(Base64):{imageBase64.Length,9:N0} {image.PixelFormat,20} {header}");
                        imageB64SizeTotal += imageBase64.Length;
                        continue;
                    }

                    if (!imageInfos.TryGetValue(r.Data, out ImageInfo? info))
                    {
                        string path = ResolveImagePath(baseDir, r.Data)
                            ?? throw new FileNotFoundException("Image missing:" + r.Data);
                        using Image bmp = LoadImage(path);
                        info = new ImageInfo(r.Data, GetImageType(bmp.RawFormat) ?? "unk", bmp.PixelFormat.ToString(),
                            bmp.Width, bmp.Height, Image.GetPixelFormatSize(bmp.PixelFormat),
                            Base64Length(new FileInfo(path).Length));
                        imageInfos.Add(r.Data, info);
                        imageOrder.Add(info);
                    }
                    info.Uses.Add((r.Width, r.Height));
                    rawImageCnt++;
                    imageB64SizeTotal += info.ByteCnt;
                }
                catch (Exception ex) when (ex is IOException or FormatException or ArgumentException or OutOfMemoryException or ExternalException)
                {
                    // GDI+ throws OutOfMemoryException for unsupported / corrupt image files.
                    errorCnt++;
                    ReportError(ex);
                }
            }

            if (encodedImageCnt != 0)
                Console.WriteLine();
            int imageCnt = 0;
            foreach (ImageInfo info in imageOrder)
            {
                Console.WriteLine($"  {++imageCnt,3:N0}#   Image {GetImageDimStr(info.Width, info.Height, info.Depth)}  Length(Base64):{info.ByteCnt,9:N0} {info.PType,20} {info.FType} {info.Name}");
                foreach (var (width, height) in info.Uses)
                {
                    if (width != 0 || height != 0)
                        Console.WriteLine($"       Use Width:{(width != 0 ? width.ToString("N0") : "na")}  Height:{(height != 0 ? height.ToString("N0") : "na")}");
                }
            }

            ConWriter.ColorizeLine($"%0eSummary Images #Native:{rawImageCnt:N0}   #Encoded:{encodedImageCnt:N0}   #Base64Bytes:{imageB64SizeTotal:N0} %0f");
            return errorCnt == 0 ? 0 : 1;
        }
        catch (Exception ex)
        {
            ConWriter.ColorizeLine("infile %0c" + ConWriter.Esc(ex.Message) + "%0f");
            return 1;
        }
    }
}
