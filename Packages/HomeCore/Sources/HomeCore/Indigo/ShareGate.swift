import Foundation

/// When a small shared file (names, tags, activities, systems) is sent to the plugin or fetched from it,
/// and what a refusal means (round-2 review, correctness M3 and threading L5).
///
/// A failure on the way (no connection, a timeout, a server error) is tried again by itself: every 30
/// seconds while something is unsent, and when the app comes back to the front (`HouseSyncRetry`). A
/// refusal from the plugin itself (`CompanionPlugin.finalRefusal`: not allowed, a PIN needed, an app too old,
/// too large) is final: the change stays on this device marked unsent with the plugin's words, nothing is
/// retried by itself, and it is sent again only after the next change made here or when the plugin's
/// version of the file moves (someone else saved). Refused again then, the newer shared copy is taken in
/// instead, so other devices' changes keep arriving. "Discard My Change" drops it at any time.
public struct ShareGate: Equatable {
    /// The plugin's words when it refused the change waiting here, or nil.
    public private(set) var refusal: String?
    /// The plugin's version of the file when it refused.
    public private(set) var refusedAtVersion = 0

    public init() {}

    public var isRefused: Bool { refusal != nil }

    public enum Step: Equatable {
        /// Nothing to do now.
        case none
        /// Send this device's change.
        case send
        /// Fetch the shared copy.
        case fetch
    }

    /// What a sync should do now: `dirty`, there is a change here not yet shared; `theirs`, the plugin's
    /// version of the file; `synced`, the version this device last agreed with.
    public func step(dirty: Bool, theirs: Int, synced: Int) -> Step {
        if isRefused, dirty { return theirs > refusedAtVersion ? .send : .none }
        if dirty { return .send }
        return theirs > synced ? .fetch : .none
    }

    /// The plugin refused the change; `theirs` is its version of the file then. Returns true when this
    /// was already a retry after their version moved: the caller then takes the shared copy instead.
    public mutating func refused(_ message: String, theirs: Int) -> Bool {
        let again = isRefused
        refusal = message
        refusedAtVersion = theirs
        return again
    }

    /// A new change here, a successful send, a clash settled, or the change discarded.
    public mutating func clear() {
        refusal = nil
        refusedAtVersion = 0
    }

    /// What to show while a change waits refused.
    public static func refusedText(_ message: String, what: String) -> String {
        let sentence = message.hasSuffix(".") || message.hasSuffix("!") ? message : message + "."
        return "The Indigo Mac didn\u{2019}t accept this change to \(what): \(sentence) It is kept on this device only. Change it again to try once more, or discard it."
    }

    /// What to show after "Discard My Change" when the Indigo Mac has no shared copy to go back to (round-3
    /// review, correctness L4): the change can't be undone from a shared copy, so it stays here, no longer
    /// marked as waiting, and goes out with the next change made here.
    public static func noSharedCopyText(what: String) -> String {
        "Nothing has been shared on the Indigo Mac yet, so there is no shared copy of \(what) to go back to. The change stays on this device only and is sent with the next change made here."
    }

    /// What to show after a change refused twice gave way to another device's newer copy.
    public static func replacedText(_ message: String, what: String) -> String {
        "The Indigo Mac didn\u{2019}t accept this device\u{2019}s change to \(what) (\(message)), so the newer copy from another device was taken in."
    }
}
