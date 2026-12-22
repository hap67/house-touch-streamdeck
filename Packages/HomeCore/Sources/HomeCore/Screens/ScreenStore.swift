import SwiftUI
import Observation

/// Where screen files are kept. Today that is this device only (`LocalScreenFiles`); "also keep them on
/// the Indigo Mac, with a version check" can be added later as a second store behind the same four
/// calls, without touching the views.
public protocol ScreenStorage {
    /// Every readable screen, in the owner's order.
    func loadAll() -> [ScreenDocument]
    func save(_ screen: ScreenDocument) throws
    func delete(_ id: UUID) throws
    func saveOrder(_ ids: [UUID]) throws
    /// Screens whose file is there but can't be read (damaged, or cut short), by the ID in the file's name.
    func damaged() -> [UUID]
}

public extension ScreenStorage {
    func damaged() -> [UUID] { [] }
}

/// Screens as files on this device: `Application Support/<folder>/<uuid>.json`, plus `order.json`.
/// No plugin and no network: creating, editing and deleting all work offline.
public struct LocalScreenFiles: ScreenStorage {
    public let folder: URL

    public init(folderName: String = "Screens") {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        folder = base.appendingPathComponent(folderName, isDirectory: true)
    }

    private var orderFile: URL { folder.appendingPathComponent("order.json") }
    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    public func loadAll() -> [ScreenDocument] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found: [ScreenDocument] = []
        for url in files where url.pathExtension == "json" && url.lastPathComponent != "order.json" {
            // A file that can't be read is left alone on disk, not deleted.
            guard let data = try? Data(contentsOf: url), var screen = ScreenDocument(data: data) else { continue }
            // The file's name is the screen's ID.
            if let named = UUID(uuidString: url.deletingPathExtension().lastPathComponent) { screen.id = named }
            found.append(screen)
        }
        let order = (try? Data(contentsOf: orderFile)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return found.sorted {
            let a = rank[$0.id.uuidString] ?? Int.max, b = rank[$1.id.uuidString] ?? Int.max
            if a != b { return a < b }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public func save(_ screen: ScreenDocument) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try screen.encoded().write(to: file(screen.id), options: .atomic)
    }

    public func delete(_ id: UUID) throws {
        try FileManager.default.removeItem(at: file(id))
    }

    public func saveOrder(_ ids: [UUID]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(ids.map(\.uuidString)).write(to: orderFile, options: .atomic)
    }

    public func damaged() -> [UUID] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard url.pathExtension == "json", url.lastPathComponent != "order.json",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            guard let data = try? Data(contentsOf: url), ScreenDocument(data: data) != nil else { return id }
            return nil
        }
    }
}

/// The owner's screens. Views read `screens`; every change goes through here and is written straight away.
@MainActor
@Observable
public final class ScreenStore {
    public private(set) var screens: [ScreenDocument] = []
    /// The last save or delete that failed, in words.
    public var problem: String?
    /// A screen that should open in the editor as soon as it is shown (one just created).
    public var editOnOpen: UUID?

    @ObservationIgnored private let storage: ScreenStorage
    /// Told about every change made on this device (a save or a delete), so it can be shared.
    @ObservationIgnored public var onLocalChange: ((UUID, _ deleted: Bool) -> Void)?
    /// One dashboard page with its editor open. An edit belongs to its page and window, never to the whole app: on an
    /// iPad or Mac several windows can each have one, also of the same dashboard.
    struct OpenEdit {
        let screen: UUID
        let window: String?
        /// Ends the edit as Done does.
        var end: () -> Void
        /// Carries on from another copy (Use Theirs).
        let replace: (ScreenDocument) -> Void
    }
    /// By the page's own ID.
    @ObservationIgnored var openEdits: [UUID: OpenEdit] = [:] {
        didSet {
            if !Set(oldValue.values.map(\.screen)).isSubset(of: editing) { onEditingEnded?() }
            if !openEdits.isEmpty, !editorOpen {
                editorOpen = true
            } else if openEdits.isEmpty, editorOpen {
                // A moment later, not at once: an edit also ends when the page goes away, and changing
                // the frame (band, tab bar, sidebar) while the next page's toolbar is being built is what
                // crashed SwiftUI on a Mac (see `ScreenView.onDisappear`).
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.openEdits.isEmpty { self.editorOpen = false }
                }
            }
        }
    }
    /// Dashboards open in an editor on this device, in any window. Sharing doesn't replace one of these with a newer
    /// copy from another device while it is being edited: the editor would save over it without asking.
    /// The next save raises "Changed on another device" instead (stability review, 16 November 2026).
    public var editing: Set<UUID> { Set(openEdits.values.map(\.screen)) }

    /// A page opened its editor.
    public func beganEditing(_ screen: UUID, page: UUID, window: String?, end: @escaping () -> Void,
                             replace: @escaping (ScreenDocument) -> Void) {
        openEdits[page] = OpenEdit(screen: screen, window: window, end: end, replace: replace)
    }

    /// A page closed its editor, or went away. Nothing happens for a page that had none.
    public func endedEditing(page: UUID) {
        if openEdits[page] != nil { openEdits[page] = nil }
    }

    /// Ends the edit in one window as Done does; false when it has none. The sidebar calls it before going
    /// elsewhere, so leaving an editor is two steps (Done, then go), never one.
    public func endEditing(in window: String?) -> Bool {
        let here = openEdits.filter { $0.value.window == window }
        for (page, edit) in here {
            edit.end()
            endedEditing(page: page)
        }
        return !here.isEmpty
    }

    /// The owner chose Use Theirs for a dashboard: every editor open on it starts again from this copy instead of
    /// saving its own over it.
    func replaceInEditors(_ screen: ScreenDocument) {
        for edit in openEdits.values where edit.screen == screen.id { edit.replace(screen) }
    }

    /// True while a dashboard is open in its editor on this device: the frame makes room for the canvas
    /// (no status band, no tab bar, the sidebar folded away; polish audit 2.1, 17 November 2026).
    public private(set) var editorOpen = false
    /// Told when a dashboard is no longer open in any editor, so a copy held back meanwhile can be fetched.
    @ObservationIgnored public var onEditingEnded: (() -> Void)?
    /// True for the demo house's screens, which are never shared.
    public let isDemo: Bool
    /// Where the screen files are (the sharing record is kept beside them).
    public let folderName: String
    /// Dashboards whose file couldn't be read at launch: sharing forgets it ever matched them, so the
    /// Indigo Mac's copy is fetched again over the damaged file (round-1 review, startup L5).
    public let damaged: Set<UUID>

    /// The demo house keeps its screens in a folder of their own, so they never mix with real ones.
    public init(demo: Bool = false) {
        isDemo = demo
        folderName = demo ? "Screens Demo" : "Screens"
        storage = LocalScreenFiles(folderName: folderName)
        screens = storage.loadAll()
        damaged = Set(storage.damaged())
    }

    public init(storage: ScreenStorage) {
        self.storage = storage
        isDemo = true
        folderName = "Screens"
        screens = storage.loadAll()
        damaged = Set(storage.damaged())
    }

    public func screen(_ id: UUID) -> ScreenDocument? { screens.first { $0.id == id } }

    /// Adds a screen, or replaces the one with the same ID. Each save raises the screen's version.
    public func save(_ screen: ScreenDocument) {
        // A newer format is never saved back from here, nor over one (it is only ever taken as it comes: `adopt`).
        if screen.isNewer || self.screen(screen.id)?.isNewer == true {
            problem = ScreenDocument.newerMessage
            return
        }
        var saved = screen
        saved.version += 1
        if let index = screens.firstIndex(where: { $0.id == saved.id }) {
            screens[index] = saved
        } else {
            screens.append(saved)
            attempt { try storage.saveOrder(screens.map(\.id)) }
        }
        attempt { try storage.save(saved) }
        onLocalChange?(saved.id, false)
    }

    public func delete(_ id: UUID) {
        remove(id)
        onLocalChange?(id, true)
    }

    /// Takes a screen that arrived from the Indigo Mac, exactly as it is (no new version, not re-shared).
    public func adopt(_ screen: ScreenDocument) {
        if let index = screens.firstIndex(where: { $0.id == screen.id }) {
            screens[index] = screen
        } else {
            screens.append(screen)
            attempt { try storage.saveOrder(screens.map(\.id)) }
        }
        attempt { try storage.save(screen) }
    }

    /// Removes a screen from this device without telling anyone (it was deleted elsewhere).
    public func remove(_ id: UUID) {
        guard screens.contains(where: { $0.id == id }) else { return }
        screens.removeAll { $0.id == id }
        attempt { try storage.delete(id) }
        attempt { try storage.saveOrder(screens.map(\.id)) }
    }

    public func move(from source: IndexSet, to destination: Int) {
        screens.move(fromOffsets: source, toOffset: destination)
        attempt { try storage.saveOrder(screens.map(\.id)) }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = error.localizedDescription }
    }

    /// A name no other screen has: "Evening", "Evening 2"…
    public func freeName(_ wanted: String) -> String {
        let names = Set(screens.map(\.name))
        if !names.contains(wanted) { return wanted }
        var n = 2
        while names.contains("\(wanted) \(n)") { n += 1 }
        return "\(wanted) \(n)"
    }
}
