import XCTest
@testable import IndigoHomeCore

/// Round-2 review: a feed's liveness from its pings (threading M1), refused shares (correctness M3), the
/// plugin's refusals told from failures on the way, and the "Indigo Mac checks permissions" key (startup L2).
@MainActor
final class ConnectionLivenessTests: XCTestCase {
    // MARK: Liveness

    func testOneLatePongIsNotDeath() {
        let monitor = FeedLiveness(interval: .seconds(1), ping: { true }, lastReceived: { nil }, dead: {})
        XCTAssertFalse(monitor.record(answered: false, heardSince: false))
        XCTAssertFalse(monitor.record(answered: true, heardSince: false))
        XCTAssertFalse(monitor.record(answered: false, heardSince: false))
        XCTAssertEqual(monitor.missed, 1)
    }

    func testAnythingReceivedProvesTheFeedAlive() {
        let monitor = FeedLiveness(interval: .seconds(1), ping: { false }, lastReceived: { nil }, dead: {})
        for _ in 0..<5 { XCTAssertFalse(monitor.record(answered: false, heardSince: true)) }
        XCTAssertEqual(monitor.missed, 0)
    }

    func testTwoSilentMissesInARowAreDeath() {
        let monitor = FeedLiveness(interval: .seconds(1), ping: { false }, lastReceived: { nil }, dead: {})
        XCTAssertFalse(monitor.record(answered: false, heardSince: false))
        XCTAssertTrue(monitor.record(answered: false, heardSince: false))
    }

    /// With a stand-in ping that never answers: while messages keep arriving (a slow refresh), the feed
    /// stays up; once they stop, two pings later it is closed.
    func testRunningMonitorWithAFakeLink() async throws {
        var received: Date? = Date()
        var pings = 0
        var died = false
        let monitor = FeedLiveness(interval: .milliseconds(20),
                                   ping: { pings += 1; return false },
                                   lastReceived: { received },
                                   dead: { died = true })
        monitor.start()
        defer { monitor.stop() }
        // Messages keep arriving: alive however many pings go unanswered.
        for _ in 0..<15 {
            received = Date()
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(pings, 2)
        XCTAssertFalse(died)
        // Silence: dead after two more pings.
        received = nil
        for _ in 0..<50 where !died { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(died)
    }

    func testAnsweredPingsKeepItAlive() async throws {
        var died = false
        let monitor = FeedLiveness(interval: .milliseconds(10), ping: { true }, lastReceived: { nil },
                                   dead: { died = true })
        monitor.start()
        try await Task.sleep(for: .milliseconds(120))
        monitor.stop()
        XCTAssertFalse(died)
    }

    // MARK: Refused shares

    func testShareGateRetriesTransportOnlyAndARefusalWaits() {
        var gate = ShareGate()
        XCTAssertEqual(gate.step(dirty: true, theirs: 3, synced: 3), .send)
        XCTAssertEqual(gate.step(dirty: false, theirs: 4, synced: 3), .fetch)
        XCTAssertEqual(gate.step(dirty: false, theirs: 3, synced: 3), .none)
        // Refused: nothing by itself while their version stays.
        XCTAssertFalse(gate.refused("Not allowed.", theirs: 3))
        XCTAssertEqual(gate.step(dirty: true, theirs: 3, synced: 3), .none)
        // Their version moved: one more send.
        XCTAssertEqual(gate.step(dirty: true, theirs: 4, synced: 3), .send)
        // Refused again then: the caller takes theirs.
        XCTAssertTrue(gate.refused("Not allowed.", theirs: 4))
        // A new change here clears it.
        gate.clear()
        XCTAssertEqual(gate.step(dirty: true, theirs: 4, synced: 3), .send)
        XCTAssertFalse(gate.isRefused)
    }

    func testRefusalTextsEndProperly() {
        XCTAssertTrue(ShareGate.refusedText("Not allowed", what: "names").contains("Not allowed. It is kept"))
        XCTAssertTrue(ShareGate.refusedText("Not allowed.", what: "names").contains("Not allowed. It is kept"))
    }

    func testPluginRefusalsAreFinalAndFailuresAreNot() throws {
        let plugin = CompanionPlugin(indigo: IndigoStore(settings: ServerSettings()))
        func thrown(_ status: Int, _ body: String) -> Error? {
            do { try plugin.check(Data(body.utf8), status) } catch { return error }
            return nil
        }
        let notAllowed = thrown(403, #"{"error": "This profile may not change names.", "notAllowed": true}"#)
        XCTAssertEqual(notAllowed.flatMap(CompanionPlugin.finalRefusal), "This profile may not change names.")
        XCTAssertNotNil(thrown(413, #"{"error": "The document is larger than 1 MB."}"#).flatMap(CompanionPlugin.finalRefusal))
        XCTAssertNotNil(thrown(401, #"{"error": "Type the PIN again.", "pinNeeded": true}"#).flatMap(CompanionPlugin.finalRefusal))
        // Indigo's own refusal of the key (no plugin reason), server errors and the plugin missing aren't final.
        XCTAssertNil(thrown(401, "").flatMap(CompanionPlugin.finalRefusal))
        XCTAssertNil(thrown(500, #"{"error": "boom"}"#).flatMap(CompanionPlugin.finalRefusal))
        XCTAssertNil(thrown(503, "").flatMap(CompanionPlugin.finalRefusal))
        XCTAssertNil(CompanionPlugin.finalRefusal(URLError(.timedOut)))
        XCTAssertFalse(CompanionPlugin.neverReached(notAllowed!))
    }

    // MARK: People

    func testEnforcePermissionsSwitchOnlyWhenThePluginSendsIt() throws {
        let older = try JSONDecoder().decode(PeopleCopy.self, from: Data(#"{"version": 1, "adminPinSet": false}"#.utf8))
        XCTAssertFalse(older.hasEnforcePermissions)
        // Read back from the cache the same way: still unknown.
        let cached = try JSONDecoder().decode(PeopleCopy.self, from: JSONEncoder().encode(older))
        XCTAssertFalse(cached.hasEnforcePermissions)
        let newer = try JSONDecoder().decode(PeopleCopy.self,
                                             from: Data(#"{"version": 1, "adminPinSet": false, "enforcePermissions": false}"#.utf8))
        XCTAssertTrue(newer.hasEnforcePermissions)
        XCTAssertTrue(try JSONDecoder().decode(PeopleCopy.self, from: JSONEncoder().encode(newer)).hasEnforcePermissions)
    }

    func testAdminRenewalsFollowAnyActiveWindow() {
        let profiles = ProfileStore(plugin: CompanionPlugin(indigo: IndigoStore(settings: ServerSettings())),
                                    settings: ServerSettings(), demo: true)
        XCTAssertTrue(profiles.appActive)
        profiles.sceneChanged("a", active: true)
        profiles.sceneChanged("b", active: true)
        profiles.sceneChanged("b", active: false)
        XCTAssertTrue(profiles.appActive)
        profiles.sceneChanged("a", active: false)
        XCTAssertFalse(profiles.appActive)
    }

    // MARK: The store

    func testStoreWaitsForEditedSettingsAndTrustNeedsPermission() {
        let store = IndigoStore(settings: ServerSettings())
        XCTAssertEqual(store.retryDelay, 2)
        XCTAssertEqual(IndigoStore.keyRefusedRetry, 600)
        XCTAssertEqual(IndigoStore.extraFeeds, [.log, .schedule, .trigger])
        // Without permission, "Trust the New Certificate" does nothing (security M2).
        store.mayTrustCertificate = { false }
        store.trustNewCertificate()
        XCTAssertNil(store.certificateMismatch)
    }

    // MARK: Round 3

    /// Threading L3: an extra feed refused at the handshake isn't opened again; one that was working, or
    /// that the liveness rule closed, is.
    func testOnlyAWorkingExtraFeedIsReopened() {
        XCTAssertFalse(IndigoStore.reopensExtraFeed(closedByLiveness: false, receivedAnything: false))
        XCTAssertTrue(IndigoStore.reopensExtraFeed(closedByLiveness: false, receivedAnything: true))
        XCTAssertTrue(IndigoStore.reopensExtraFeed(closedByLiveness: true, receivedAnything: false))
    }

    /// Threading L4: a connection the liveness rule ended never really stayed up, so its wait carries on
    /// from where it was before the stable minute reset it.
    func testALivenessDropDoesNotCountAsStable() {
        XCTAssertEqual(IndigoStore.delayAfterDrop(current: 2, beforeStable: 16, byLiveness: true), 16)
        XCTAssertEqual(IndigoStore.delayAfterDrop(current: 2, beforeStable: 16, byLiveness: false), 2)
        XCTAssertEqual(IndigoStore.delayAfterDrop(current: 4, beforeStable: nil, byLiveness: true), 4)
    }

    /// Threading L4: the probe waits 5 seconds of silence, longer while bytes arrive, 30 at most.
    func testProbeDeadlineFollowsProgress() {
        let start = Date(timeIntervalSince1970: 1000)
        func at(_ s: Double) -> Date { start.addingTimeInterval(s) }
        XCTAssertFalse(FeedSocket.probeGivesUp(started: start, quietSince: start, now: at(4), timeout: 5, longest: 30))
        XCTAssertTrue(FeedSocket.probeGivesUp(started: start, quietSince: start, now: at(5), timeout: 5, longest: 30))
        // Bytes arrived at 12 s: still waiting at 15 s.
        XCTAssertFalse(FeedSocket.probeGivesUp(started: start, quietSince: at(12), now: at(15), timeout: 5, longest: 30))
        XCTAssertTrue(FeedSocket.probeGivesUp(started: start, quietSince: at(29), now: at(30), timeout: 5, longest: 30))
    }

    /// Correctness L2: a commit clears a waiting retry at once, so ending the edit doesn't start a second
    /// attempt beside the commit's own reconnect.
    func testACommitClearsTheWaitingRetry() {
        let settings = ServerSettings()
        let store = IndigoStore(settings: settings)
        store.connectionBeingEdited = true
        store.markRetryWaitingForTests()
        settings.connectionChanged?()
        XCTAssertFalse(store.retryIsWaiting)
        store.connectionBeingEdited = false
    }
}
