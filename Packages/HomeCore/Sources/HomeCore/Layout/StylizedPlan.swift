import Foundation
import CoreGraphics
import Observation

/// What the Indigo Mac made for an area's stylized plan (`manifest.json` from the plugin's renderer).
public struct StylizedManifest: Codable, Equatable {
    public struct View: Codable, Equatable {
        public var size: [Double]
        /// Daytime, night with every light off, and the plan fully lit by warm light.
        public var day: String
        public var night: String
        public var lit: String
        /// Tilted view only: maps plan fractions (0–1) to fractions of the tilted image (3×3, row by row).
        public var transform: [Double]?

        public init(size: [Double], day: String, night: String, lit: String, transform: [Double]? = nil) {
            self.size = size
            self.day = day
            self.night = night
            self.lit = lit
            self.transform = transform
        }
    }

    public struct Light: Codable, Equatable {
        /// The placement's ID.
        public var id: String
        /// Where the light reaches (greyscale), for each view.
        public var flat: String
        public var tilt: String

        public init(id: String, flat: String, tilt: String) {

            self.id = id

            self.flat = flat

            self.tilt = tilt

        }

    }

    public var format: Int
    public var signature: String?
    public var flat: View
    public var tilt: View
    public var lights: [Light]

    public var allFiles: [String] {
        [flat.day, flat.night, flat.lit, tilt.day, tilt.night, tilt.lit] + lights.flatMap { [$0.flat, $0.tilt] }
    }

    public init(format: Int, signature: String? = nil, flat: View, tilt: View, lights: [Light]) {
        self.format = format
        self.signature = signature
        self.flat = flat
        self.tilt = tilt
        self.lights = lights
    }
}

/// A perspective mapping between the flat plan and the tilted view, in fractions of each image.
public struct TiltTransform: Equatable {
    public let m: [Double]

    public init?(_ values: [Double]?) {
        guard let values, values.count == 9 else { return nil }
        m = values
    }

    private init(matrix: [Double]) { m = matrix }

    public func apply(_ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let w = m[6] * x + m[7] * y + m[8]
        guard abs(w) > 1e-9 else { return p }
        return CGPoint(x: (m[0] * x + m[1] * y + m[2]) / w, y: (m[3] * x + m[4] * y + m[5]) / w)
    }

    public var inverted: TiltTransform {
        let (a, b, c, d, e, f, g, h, i) = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
        let A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g
        let det = a * A + b * B + c * C
        guard abs(det) > 1e-12 else { return self }
        let inv = [A, -(b * i - c * h), b * f - c * e,
                   B, a * i - c * g, -(a * f - c * d),
                   C, -(a * h - b * g), a * e - b * d].map { $0 / det }
        return TiltTransform(matrix: inv)
    }
}

/// One view (flat or tilted) of an area's stylized plan, decoded and ready to draw.
public struct StylizedLayers {
    public let size: CGSize
    public let day: PlatformImage
    public let night: PlatformImage
    public let lit: PlatformImage
    /// Each light's reach, by placement ID.
    public let lights: [UUID: PlatformImage]
    /// Plan fractions to this view's fractions; nil for the flat view.
    public let transform: TiltTransform?

    public init(size: CGSize, day: PlatformImage, night: PlatformImage, lit: PlatformImage, lights: [UUID: PlatformImage], transform: TiltTransform?) {
        self.size = size
        self.day = day
        self.night = night
        self.lit = lit
        self.lights = lights
        self.transform = transform
    }
}

/// Downloads stylized plans from the companion plugin and keeps them on disk, so they still show
/// offline. Only the view on screen is kept decoded in memory.
@MainActor
@Observable
public final class StylizedPlanLoader {
    public static let shared = StylizedPlanLoader()

    /// The companion plugin (set at launch).
    @ObservationIgnored public var plugin: CompanionPlugin?

    private var decoded: [String: StylizedLayers] = [:]
    @ObservationIgnored private var decodedVersions: [String: Int] = [:]
    /// One download per area, shared by every caller and not cancelled when a view goes away.
    @ObservationIgnored private var downloads: [UUID: Task<Void, Never>] = [:]
    /// The area most recently asked for; only its views are kept in memory.
    @ObservationIgnored private var currentArea: UUID?

    /// The decoded view, if it has been loaded (call `load` first).
    public func layers(for areaID: UUID, tilted: Bool) -> StylizedLayers? {
        decoded[Self.key(areaID, tilted)]
    }

    /// Fetches a newer plan from the Indigo Mac if there is one, then decodes the view wanted.
    public func load(_ areaID: UUID, tilted: Bool) async {
        currentArea = areaID
        if let plugin {
            // Twice at most: the plan may be remade again while it downloads.
            for _ in 0..<2 {
                guard plugin.isAvailable else { break }
                let wanted = plugin.stylizedVersion(areaID)
                guard wanted > 0, wanted != Self.diskVersion(areaID) else { break }
                let task = downloads[areaID] ?? Task { [weak self] in
                    await self?.download(areaID, using: plugin)
                    self?.downloads[areaID] = nil
                }
                downloads[areaID] = task
                await task.value
            }
        }
        guard !Task.isCancelled, currentArea == areaID else { return }
        let key = Self.key(areaID, tilted)
        let version = Self.diskVersion(areaID)
        if decoded[key] != nil, decodedVersions[key] == version { return }
        guard let dir = Self.folder(areaID), version > 0 else { return }
        let layers = await Task.detached(priority: .userInitiated) {
            Self.decode(dir: dir, tilted: tilted)
        }.value
        // Another area may have been opened meanwhile; don't evict it.
        guard let layers, currentArea == areaID else { return }
        decoded = decoded.filter { $0.key.hasPrefix(areaID.uuidString) }
        decodedVersions = decodedVersions.filter { $0.key.hasPrefix(areaID.uuidString) }
        decoded[key] = layers
        decodedVersions[key] = version
    }

    /// Downloads the current plan, trying a few times (the plan may be mid-remake, or the network may drop).
    private func download(_ areaID: UUID, using plugin: CompanionPlugin) async {
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(attempt * 3)) }
            if await downloadOnce(areaID, using: plugin) { return }
        }
    }

    private func downloadOnce(_ areaID: UUID, using plugin: CompanionPlugin) async -> Bool {
        guard let final = Self.folder(areaID) else { return false }
        let temp = final.deletingLastPathComponent().appending(path: final.lastPathComponent + ".download")
        do {
            let (version, manifest) = try await plugin.stylizedManifest(areaID)
            guard let manifest, version > 0, manifest.format == 1 else { return false }
            // Every file name must be a plain name that lands inside the download folder; one that isn't
            // ("../…", a path, "manifest.json") refuses the whole plan (security review, 18 November 2026).
            var destinations: [(name: String, url: URL)] = []
            for name in manifest.allFiles {
                guard let url = Self.destination(for: name, in: temp) else { return false }
                destinations.append((name, url))
            }
            // Files are written off the main thread (review, 18 November 2026).
            try await Self.onDisk {
                try? FileManager.default.removeItem(at: temp)
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            }
            for (name, url) in destinations {
                // The signature makes the plugin refuse files from a newer render than this manifest.
                let data = try await plugin.stylizedFile(areaID, name: name, signature: manifest.signature)
                try await Self.onDisk { try data.write(to: url) }
            }
            let manifestData = try JSONEncoder().encode(manifest)
            try await Self.onDisk {
                try manifestData.write(to: temp.appending(path: "manifest.json"))
                try Data(String(version).utf8).write(to: temp.appending(path: "version"))
                try? FileManager.default.removeItem(at: final)
                try FileManager.default.moveItem(at: temp, to: final)
            }
            return true
        } catch {
            // Away from Indigo, or the plan is being remade: keep the copy on disk.
            try? await Self.onDisk { try? FileManager.default.removeItem(at: temp) }
            return false
        }
    }

    /// Runs file work on the shared pool instead of the main thread.
    nonisolated private static func onDisk(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await Task.detached(priority: .utility) { try work() }.value
    }

    /// Names the app writes itself in a plan's folder, which a manifest may not use.
    nonisolated private static let reservedNames: Set<String> = ["manifest.json", "version"]

    /// A file name from a manifest is safe when it is 1 to 128 of letters, digits, ".", "_" and "-",
    /// and not "." or "..".
    nonisolated public static func isSafeFileName(_ name: String) -> Bool {
        guard (1...128).contains(name.utf8.count), name != ".", name != ".." else { return false }
        return name.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2E || byte == 0x5F || byte == 0x2D
        }
    }

    /// Where a manifest's file goes in `folder`, or nil when its name isn't safe, is one the app writes
    /// itself, or would land anywhere but directly inside the folder.
    nonisolated public static func destination(for name: String, in folder: URL) -> URL? {
        guard isSafeFileName(name), !reservedNames.contains(name.lowercased()) else { return nil }
        let base = folder.standardizedFileURL
        let url = base.appending(path: name).standardizedFileURL
        guard url.deletingLastPathComponent().path == base.path,
              url.path.hasPrefix(base.path.hasSuffix("/") ? base.path : base.path + "/") else { return nil }
        return url
    }

    nonisolated private static func decode(dir: URL, tilted: Bool) -> StylizedLayers? {
        guard let data = try? Data(contentsOf: dir.appending(path: "manifest.json")),
              let manifest = try? JSONDecoder().decode(StylizedManifest.self, from: data) else { return nil }
        let view = tilted ? manifest.tilt : manifest.flat
        func image(_ name: String) -> PlatformImage? {
            // A copy kept from before names were checked is read only if its names are safe.
            guard let url = destination(for: name, in: dir) else { return nil }
            return PlatformImage.preparedForDisplay(contentsOfFile: url.path)
        }
        guard view.size.count == 2,
              let day = image(view.day), let night = image(view.night), let lit = image(view.lit) else { return nil }
        var lights: [UUID: PlatformImage] = [:]
        for light in manifest.lights {
            if let id = UUID(uuidString: light.id), let map = image(tilted ? light.tilt : light.flat) {
                lights[id] = map
            }
        }
        return StylizedLayers(
            size: CGSize(width: view.size[0], height: view.size[1]),
            day: day, night: night, lit: lit, lights: lights,
            transform: tilted ? TiltTransform(view.transform) : nil
        )
    }

    // MARK: - Disk

    /// "Reset This Device's Connection" (round 5, security L4): the old house's stylized plans go, from
    /// memory and from the cache folder.
    public func forgetCached() {
        for task in downloads.values { task.cancel() }
        downloads = [:]
        decoded = [:]
        decodedVersions = [:]
        currentArea = nil
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: caches.appending(path: "stylized", directoryHint: .isDirectory))
    }

    private static func key(_ areaID: UUID, _ tilted: Bool) -> String {
        areaID.uuidString + (tilted ? "|tilt" : "|flat")
    }

    nonisolated private static func folder(_ areaID: UUID) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appending(path: "stylized", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: areaID.uuidString, directoryHint: .isDirectory)
    }

    private static func diskVersion(_ areaID: UUID) -> Int {
        guard let dir = folder(areaID),
              let data = try? Data(contentsOf: dir.appending(path: "version")),
              let text = String(data: data, encoding: .utf8) else { return 0 }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }
}
