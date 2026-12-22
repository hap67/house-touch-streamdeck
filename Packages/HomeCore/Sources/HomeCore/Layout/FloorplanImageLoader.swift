import Foundation
import CoreGraphics
import ImageIO
#if canImport(UIKit)
import UIKit
#endif
import Observation
import CryptoKit

/// Loads floorplan backgrounds: kept on the Indigo Mac by the companion plugin, bundled with the app
/// (Floorplans folder), or from a URL on the home network. Downloaded images are cached to disk,
/// so they still show offline.
///
/// Decoding, PDF drawing and the disk copy all happen off the main thread, at most `maxPixels` on the
/// longer side, and only a few decoded images are kept in memory (review, 18 November 2026).
@MainActor
@Observable
public final class FloorplanImageLoader {
    public static let shared = FloorplanImageLoader()
    /// For a plan image at a web address: an ephemeral session (no cookies, cache or credentials kept, and
    /// none of the app's shared state; round-2 review, security L6). The disk copy is the app's own.
    private static let urlSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    /// The longest side, in pixels, a plan is decoded at. Bigger drawings and photos are scaled down to it
    /// as they are decoded (a 12-megapixel phone photo used to be kept at full size for every plan opened).
    public nonisolated static let maxPixels = 3000

    /// Bumped whenever an image arrives, so the plan showing it is redrawn.
    private var generation = 0
    /// Decoded images, by key ("server:", "url:" or "bundle:" and the name). The system may empty it
    /// when memory runs short; a plan whose image went that way loads it again.
    @ObservationIgnored private let cache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 4
        return cache
    }()
    /// The image of the area loaded last (the one on screen), held so the cache can't drop it.
    @ObservationIgnored private var current: (key: String, image: PlatformImage)?
    /// Keys loaded at least once, so one dropped from the cache is loaded again when asked for.
    @ObservationIgnored private var loaded: Set<String> = []
    /// Reloads under way, so a dropped image is asked for once, not on every redraw.
    @ObservationIgnored private var reloading: Set<String> = []
    /// When a reload last came back without an image: not tried again for `retryAfter` seconds (threading
    /// review round 2, L2: a failing reload was started again on every redraw).
    @ObservationIgnored private var failedAt: [String: Date] = [:]
    public nonisolated static let retryAfter: TimeInterval = 60
    /// The image of the area asked for last (`load(for:)`), so a slow load of a plan no longer on screen
    /// doesn't take the "current" hold from the one that is (threading review round 2, L3).
    @ObservationIgnored private var wanted: String?
    /// Names not built into the app, so the bundle isn't searched on every redraw.
    @ObservationIgnored private var notBundled: Set<String> = []

    /// The companion plugin, when the app has one (set at launch).
    @ObservationIgnored public var plugin: CompanionPlugin?

    public func image(for area: Area) -> PlatformImage? {
        _ = generation
        guard let key = key(for: area) else { return nil }
        if key.hasPrefix("bundle:") { return bundledImage(String(key.dropFirst(7))) }
        if let image = stored(key) { return image }
        if loaded.contains(key), !reloading.contains(key), mayRetry(key) {
            // Dropped from the cache while memory was short: load it again (from the disk copy).
            reloading.insert(key)
            Task { [weak self] in
                await self?.load(for: area)
                guard let self else { return }
                self.reloading.remove(key)
                self.failedAt[key] = self.stored(key) == nil ? Date() : nil
            }
        }
        return nil
    }

    /// False for a minute after a reload of this image failed.
    private func mayRetry(_ key: String, now: Date = Date()) -> Bool {
        guard let failed = failedAt[key] else { return true }
        return now.timeIntervalSince(failed) >= Self.retryAfter
    }

    /// Which image an area shows, or nil when it has none.
    private func key(for area: Area) -> String? {
        if let name = area.serverImage?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            return "server:" + name
        }
        if let name = area.imageName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            // A plan that names a drawing once built into the app, which no longer carries the house's own
            // floorplans (17 November 2026: the app is to go to testers outside the family), finds the
            // Indigo Mac's copy of the same name instead.
            return bundledImage(name) != nil ? "bundle:" + name : "server:" + name
        }
        if let url = area.imageURL?.trimmingCharacters(in: .whitespaces), !url.isEmpty {
            return "url:" + url
        }
        return nil
    }

    private func stored(_ key: String) -> PlatformImage? {
        if let current, current.key == key { return current.image }
        return cache.object(forKey: key as NSString)
    }

    private func store(_ key: String, _ image: PlatformImage) {
        cache.setObject(image, forKey: key as NSString)
        // Held only when it is still the plan asked for last; a late one is just cached.
        if wanted == nil || wanted == key { current = (key, image) }
        failedAt[key] = nil
        loaded.insert(key)
        generation &+= 1
    }

    /// Makes an image already in memory the one held (the area on screen changed back to it).
    private func hold(_ key: String) -> Bool {
        guard let image = stored(key) else { return false }
        current = (key, image)
        return true
    }

    public func load(for area: Area) async {
        wanted = key(for: area)
        if let name = area.serverImage?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            await loadFromServer(name)
            return
        }
        if let name = area.imageName?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
           bundledImage(name) == nil {
            await loadFromServer(name)
            return
        }
        guard let string = area.imageURL?.trimmingCharacters(in: .whitespaces), !string.isEmpty,
              (area.imageName ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
              let url = URL(string: string), Self.addressProblem(string) == nil else { return }

        let key = "url:" + string
        if !hold(key), let cached = await Self.readDisk(string) {
            store(key, cached.image)
        }
        do {
            let (data, response) = try await Self.urlSession.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard status < 300 else { return }
            let isPDF = url.pathExtension.lowercased() == "pdf"
            if let decoded = await Self.decodeDetached(data, isPDF: isPDF) {
                store(key, decoded.image)
                Self.writeDisk(string, decoded.cg)
            }
        } catch {
            // Offline or server down: keep the cached copy.
        }
    }

    /// Why a plan's image address won't be loaded, or nil when it may: it must be https, or on the home
    /// network (a private address, `.local`, or a name without dots). A shared plan's address is fetched by
    /// every device that shows it, so it can't point them at anywhere on the internet (review L7).
    nonisolated public static func addressProblem(_ string: String) -> String? {
        let text = string.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host() else {
            return "This isn\u{2019}t a web address the app can load."
        }
        if scheme == "https" { return nil }
        if scheme == "http", LocalNetwork.isLocalAddress(host) { return nil }
        return "This image address isn\u{2019}t on your home network. Use an https:// address, or one on your home network."
    }

    // MARK: - Indigo Mac (companion plugin)

    /// Shows the cached copy at once, then fetches a fresh one if the plugin's images have changed
    /// since it was cached.
    private func loadFromServer(_ name: String) async {
        let key = "server:" + name
        let versionKey = "floorplanImageVersion." + name
        if !hold(key), let cached = await Self.readDisk(key) {
            store(key, cached.image)
        }
        guard let plugin, plugin.isAvailable else { return }
        let version = plugin.imagesVersion
        if stored(key) != nil, UserDefaults.standard.integer(forKey: versionKey) == version {
            return
        }
        do {
            let data = try await plugin.imageData(name)
            let isPDF = (name as NSString).pathExtension.lowercased() == "pdf"
            if let decoded = await Self.decodeDetached(data, isPDF: isPDF) {
                store(key, decoded.image)
                Self.writeDisk(key, decoded.cg)
                UserDefaults.standard.set(version, forKey: versionKey)
            }
        } catch {
            // Away from Indigo or the plugin is off: keep the cached copy.
        }
    }

    /// Forgets a downloaded image so the next load fetches it again (e.g. after replacing it).
    public func forgetServerImage(_ name: String) {
        UserDefaults.standard.removeObject(forKey: "floorplanImageVersion." + name)
    }

    // MARK: - Bundle

    /// Floorplan files built into the app (from the Floorplans folder), sorted by name.
    public static let bundledFiles: [String] = {
        ["png", "jpg", "jpeg", "pdf"]
            .flatMap { Bundle.main.urls(forResourcesWithExtension: $0, subdirectory: nil) ?? [] }
            .map(\.lastPathComponent)
            .filter { !$0.hasPrefix("AppIcon") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    /// A drawing built into the app (none of the house's own any more), decoded once and kept in the cache.
    private func bundledImage(_ name: String) -> PlatformImage? {
        if notBundled.contains(name) { return nil }
        let key = "bundle:" + name
        if let cached = cache.object(forKey: key as NSString) { return cached }
        var image: PlatformImage?
        let ext = (name as NSString).pathExtension.lowercased()
        let base = (name as NSString).deletingPathExtension
        if let url = Bundle.main.url(forResource: base, withExtension: ext.isEmpty ? "png" : ext),
           let data = try? Data(contentsOf: url) {
            image = Self.decode(data, isPDF: ext == "pdf")?.image
        } else if ext != "pdf" {
            image = PlatformImage(named: name)      // an asset catalog image
        }
        if let image { cache.setObject(image, forKey: key as NSString) } else { notBundled.insert(name) }
        return image
    }

    // MARK: - Decoding (thread-safe)

    /// A decoded image with the Core Graphics image it was made from (for writing the disk copy).
    struct Decoded: @unchecked Sendable {
        let image: PlatformImage
        let cg: CGImage
    }

    private nonisolated static func decodeDetached(_ data: Data, isPDF: Bool) async -> Decoded? {
        await Task.detached(priority: .userInitiated) { decode(data, isPDF: isPDF) }.value
    }

    /// Decodes a drawing or photo at most `maxPixels` on its longer side (a PDF's first page is drawn
    /// at 2400, as before).
    nonisolated static func decode(_ data: Data, isPDF: Bool) -> Decoded? {
        guard let cg = isPDF ? renderPDF(data: data) : downscaled(data) else { return nil }
        return Decoded(image: platformImage(cg), cg: cg)
    }

    /// The image in the data, scaled down so neither side is over `maxPixels` (never scaled up), turned
    /// the right way up, and decoded now rather than when first drawn.
    nonisolated static func downscaled(_ data: Data, maxPixels: Int = maxPixels) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func platformImage(_ cg: CGImage) -> PlatformImage {
        #if canImport(UIKit)
        UIImage(cgImage: cg)
        #else
        PlatformImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
        #endif
    }

    /// A photo for a plan's background: scaled down to `maxPixels` and made a JPEG, off the main thread.
    public nonisolated static func photoForUpload(_ data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let cg = downscaled(data) else { return nil }
            return encode(cg, type: "public.jpeg", quality: 0.9)
        }.value
    }

    nonisolated static func encode(_ cg: CGImage, type: String, quality: Double? = nil) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
        let properties = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, cg, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// Renders the first page of a PDF (e.g. an architect's plan) at a sharp size.
    nonisolated private static func renderPDF(data: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = 2400 / max(box.width, box.height)
        let size = CGSize(width: box.width * scale, height: box.height * scale)
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: -box.minX, y: -box.minY)
            cg.drawPDFPage(page)
        }.cgImage
        #else
        // macOS: the same drawing through a bitmap context, as AppKit has no UIGraphicsImageRenderer.
        guard let cg = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        cg.fill(CGRect(origin: .zero, size: size))
        cg.scaleBy(x: scale, y: scale)
        cg.translateBy(x: -box.minX, y: -box.minY)
        cg.drawPDFPage(page)
        return cg.makeImage()
        #endif
    }

    // MARK: - Disk cache

    /// "Reset This Device's Connection" (round 5, security L4): every plan image kept in memory or in the
    /// cache folder goes, so another house's plan with the same name never shows the old one. Images built
    /// into the app aren't cached there, so they stay.
    public func forgetCachedImages() {
        cache.removeAllObjects()
        current = nil
        loaded = []
        reloading = []
        failedAt = [:]
        wanted = nil
        generation += 1
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix("floorplan-") && name.hasSuffix(".png") {
            try? FileManager.default.removeItem(at: dir.appending(path: name))
        }
    }

    nonisolated private static func cacheFile(_ key: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        // A digest of the whole key: the end of its base64 text, used before 16 November 2026, was the
        // same for two images whose names ended alike, so they shared one cache file.
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appending(path: "floorplan-\(digest).png")
    }

    /// The disk copy, read and decoded off the main thread.
    nonisolated private static func readDisk(_ key: String) async -> Decoded? {
        await Task.detached(priority: .userInitiated) {
            guard let url = cacheFile(key), let data = try? Data(contentsOf: url) else { return nil }
            return decode(data, isPDF: false)
        }.value
    }

    /// Encodes and writes the disk copy off the main thread.
    nonisolated private static func writeDisk(_ key: String, _ cg: CGImage) {
        Task.detached(priority: .utility) {
            guard let url = cacheFile(key), let data = encode(cg, type: "public.png") else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
