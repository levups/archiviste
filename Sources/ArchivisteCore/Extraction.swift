import CoreServices
import Darwin
import Foundation
import ImageIO
import OSLog
import PDFKit
import Synchronization
import UniformTypeIdentifiers
import Vision

/// What we can read from a file: its text, page 1 as PNG for the model, and (images) the shot date.
public struct Extracted: Sendable {
    public var text: String?
    public var imagePNG: Data?
    public var captureDate: String?
    public var isEmpty: Bool { text == nil && imagePNG == nil }
}

public enum ExtractionError: LocalizedError {
    case unreadable(String)
    public var errorDescription: String? {
        switch self { case .unreadable(let name): String(localized: "Couldn’t open \(name)") }
    }
}

public enum Extractor {
    /// PDF: native text (Vision OCR for scans) + page 1. Image: OCR + downscaled image + shot date.
    /// Rendering and OCR are CPU-heavy, so this always runs off the caller's actor.
    /// The same file is read up to three times in a row (content rules, the issue date, the name),
    /// and a scan's OCR takes seconds: the last few results are kept while the file is unchanged.
    @concurrent
    public static func extract(_ url: URL) async throws -> Extracted {
        try Task.checkCancellation()
        let key = CacheKey(url)
        if let key, let hit = recent.withLock({ $0.first { $0.key == key }?.value }) { return hit }
        let ex = Config.isImage(url) ? try await extractImage(url) : try await extractPDF(url)
        // Vision can return no text when the user selects another file.
        // A later request still needs the full OCR.
        try Task.checkCancellation()
        if let key {
            recent.withLock { entries in
                entries.removeAll { $0.key == key }
                entries.insert((key, ex), at: 0)
                if entries.count > 4 { entries.removeLast() }
            }
        }
        return ex
    }

    /// Sync tools can replace a document with one of the same size and date.
    /// Read the identity and times in one stat, following links as PDFKit does.
    struct CacheKey: Hashable {
        let path: String
        let device: dev_t, inode: ino_t, size: off_t
        let modified: Int, nanoseconds: Int

        init?(_ url: URL) {
            path = url.standardizedFileURL.path
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private static let recent = Mutex<[(key: CacheKey, value: Extracted)]>([])

    static func limit(_ text: String) -> String? {
        let t = text.pyStrip.pySlice(nil, Config.maxChars)
        return t.isEmpty ? nil : t
    }

    static func extractPDF(_ url: URL) async throws -> Extracted {
        guard let doc = PDFDocument(url: url) else { throw ExtractionError.unreadable(url.lastPathComponent) }
        let pages = (0..<min(doc.pageCount, Config.maxPages)).compactMap { doc.page(at: $0) }
        let image = pages.first.flatMap { render($0, dpi: Config.imageDPI) }
        var text = pages.map { $0.string ?? "" }.joined(separator: "\n").pyStrip
        if text.isEmpty {  // scan: OCR each page at 144 dpi
            var parts: [String] = []
            for page in pages {
                try Task.checkCancellation()
                if let img = render(page, dpi: Config.ocrDPI), let t = await ocr(img), !t.isEmpty { parts.append(t) }
            }
            text = parts.joined(separator: "\n").pyStrip
        }
        return Extracted(text: limit(text), imagePNG: image.flatMap(png), captureDate: nil)
    }

    static func extractImage(_ url: URL) async throws -> Extracted {
        let only = [kCGImageSourceAllowableTypes: Config.imageUTIs] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, only) else {
            throw ExtractionError.unreadable(url.lastPathComponent)
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Config.imageMaxPx,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw ExtractionError.unreadable(url.lastPathComponent)
        }
        let date = captureDate(url, src)
        return Extracted(text: limit(await ocr(image) ?? ""), imagePNG: png(image), captureDate: date)
    }

    /// Longest side of a rendered page, whatever its declared size: a crafted PDF
    /// (a watched Downloads folder takes anything) must not make us allocate gigabytes.
    static let maxRenderSide: CGFloat = 4000

    /// Page rendered on white at `dpi` (capped at maxRenderSide), rotation applied.
    static func render(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let side = max(box.width, box.height)
        guard side.isFinite, side > 0 else { return nil }
        let rotated = page.rotation % 180 != 0
        let scale = min(dpi / 72, maxRenderSide / side)
        let w = Int(((rotated ? box.height : box.width) * scale).rounded())
        let h = Int(((rotated ? box.width : box.height) * scale).rounded())
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    /// Vision OCR on one image, accurate mode (the Python script used fast: far more misread digits).
    public static func ocr(_ image: CGImage) async -> String? {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["fr-FR", "en-US", "de-DE", "es-ES", "it-IT"].map { Locale.Language(identifier: $0) }
        request.usesLanguageCorrection = true
        let observations: [RecognizedTextObservation]
        do {
            observations = try await request.perform(on: image)
        } catch {
            guard !Task.isCancelled else { return nil }
            // The accurate model can fail to load where the Neural Engine is out of reach (a
            // virtual Mac: "e5rt_e5_compiler_compile call failed"). The fast one still reads.
            Logger(subsystem: "com.github.czj.archiviste", category: "ocr")
                .error("Accurate OCR unavailable, fast OCR: \(error.localizedDescription, privacy: .public)")
            request.recognitionLevel = .fast
            guard let fast = try? await request.perform(on: image) else { return nil }
            observations = fast
        }
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    static let exifDate = Rx(#"^(\d{4}):(\d{2}):(\d{2})"#)

    /// Shot date (YYYY-MM-DD): EXIF, then Spotlight (screenshots), then file creation date.
    static func captureDate(_ url: URL, _ src: CGImageSource) -> String {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        for raw in [exif[kCGImagePropertyExifDateTimeOriginal], tiff[kCGImagePropertyTIFFDateTime]] {
            // "0000:00:00 00:00:00": a camera whose clock was never set. Not a date.
            if let s = raw as? String, let m = exifDate.first(s),
               case let n = (1...3).map({ Int(m.group($0, in: s)!) ?? 0 }), let day = Day(n[0], n[1], n[2]), day.y >= 1900 {
                return day.iso
            }
        }
        if let item = MDItemCreateWithURL(nil, url as CFURL),
           let date = MDItemCopyAttribute(item, kMDItemContentCreationDate) as? Date {
            return Day(date).iso
        }
        return Rules.fileDate(url)
    }

    /// PNG bytes: compact while cached, decoded for the model when asked.
    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
