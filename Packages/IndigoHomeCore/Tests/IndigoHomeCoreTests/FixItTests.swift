import XCTest
@testable import IndigoHomeCore

/// The guided "Something not on?" (`FixIt`): the first question's choices, which equipment is checked in
/// what order, equipment that reports checked without a question, IR equipment asked about and pressed
/// once with the person's answer, and the log at the end.
final class FixItTests: XCTestCase {
    private let tv = 1, receiver = 2, appleTV = 3, projector = 4, cable = 5

    /// The demo house's projector system: one IR projector with a Power toggle, no activity on.
    private func projectorSystem(believedOn: Bool = false, shouldBeOn: Bool = false) -> FixIt {
        FixIt(systemName: "Great Room Projector", devices: [
            .init(id: projector, name: "Great Room Projector", role: .display, reportsState: false,
                  isOn: believedOn, shouldBeOn: shouldBeOn),
        ])
    }

    /// A TV system watching the Apple TV: TV and receiver report; the cable box is IR.
    private func tvSystem(tvOn: Bool = true, receiverOn: Bool = true, receiverInput: String = "MPLAY",
                          cableBelieved: Bool = false) -> FixIt {
        FixIt(systemName: "Great Room TV", devices: [
            .init(id: tv, name: "Great Room TV", role: .display, reportsState: true, isOn: tvOn, shouldBeOn: true,
                  input: "HDMI_1", wantedInput: "HDMI_1", wantedInputName: "Apple TV"),
            .init(id: receiver, name: "Great Room Receiver", role: .audio, reportsState: true, isOn: receiverOn,
                  shouldBeOn: true, input: receiverInput, wantedInput: "MPLAY", wantedInputName: "Media Player"),
            .init(id: appleTV, name: "Apple TV", role: .source, reportsState: true, isOn: true, shouldBeOn: true),
            .init(id: cable, name: "Cable Box", role: .source, reportsState: false, isOn: cableBelieved, shouldBeOn: false),
        ])
    }

    func testTheFirstQuestionFollowsTheEquipment() {
        XCTAssertEqual(projectorSystem().problems, [.noPicture, .noSound, .somethingOn])   // no input chosen
        XCTAssertEqual(tvSystem().problems, [.noPicture, .noSound, .wrongInput, .somethingOn])
        let music = FixIt(systemName: "Office Music", devices: [
            .init(id: receiver, name: "Receiver", role: .audio, reportsState: true, isOn: true, shouldBeOn: true)])
        XCTAssertEqual(music.problems, [.noSound, .somethingOn])                            // no display
        XCTAssertEqual(tvSystem().screen, .problems)
    }

    func testSuspectsAreInTheLikelyOrder() {
        let fix = tvSystem()
        XCTAssertEqual(fix.checks(for: .noPicture), [.power(tv, on: true), .input(tv), .power(receiver, on: true),
                                                     .input(receiver), .power(appleTV, on: true), .power(cable, on: true)])
        XCTAssertEqual(fix.checks(for: .noSound), [.power(receiver, on: true), .input(receiver),
                                                   .power(appleTV, on: true), .power(cable, on: true)])
        XCTAssertEqual(fix.checks(for: .wrongInput), [.input(tv), .input(receiver)])
        XCTAssertEqual(fix.checks(for: .somethingOn), [.power(cable, on: false)])
    }

    func testAnIRDeviceThatMissedAPressIsPressedOnceWithThePersonsAnswer() {
        // The plugin believes the projector is on (the activity pressed Power), but it is off.
        var fix = projectorSystem(believedOn: true, shouldBeOn: true)
        XCTAssertEqual(fix.choose(.noPicture), [])
        XCTAssertEqual(fix.screen, .askPower(projector, wanted: true))
        XCTAssertEqual(fix.answer(.no), [.press(projector, actual: false)])
        XCTAssertEqual(fix.screen, .confirm(projector))
        XCTAssertTrue(fix.steps.last!.contains("missed a press"), fix.steps.last!)
        XCTAssertEqual(fix.answer(.yes), [])
        XCTAssertEqual(fix.screen, .fixedYet)
        guard case .log(true, let steps)? = fix.answer(.yes).first else { return XCTFail("not logged as fixed") }
        XCTAssertEqual(fix.screen, .fixed)
        XCTAssertEqual(steps.first, "No picture")
        XCTAssertEqual(fix.close(), [])                                     // logged once
    }

    func testAnIRDeviceAlreadyRightMovesOnAndTheEndSaysUseItsRemote() {
        var fix = projectorSystem()
        _ = fix.choose(.noPicture)
        let effects = fix.answer(.yes)                                      // it is on: nothing to fix there
        XCTAssertEqual(fix.screen, .giveUp)
        guard case .log(false, let steps)? = effects.first else { return XCTFail("no log at the end") }
        XCTAssertEqual(steps, ["No picture", "Great Room Projector: on, as it should be"])
    }

    func testNotSureSkipsToTheNextDevice() {
        var fix = tvSystem()
        _ = fix.choose(.noPicture)                    // TV, receiver, Apple TV report and are fine
        XCTAssertEqual(fix.screen, .askPower(cable, wanted: true))
        _ = fix.answer(.notSure)
        XCTAssertEqual(fix.screen, .giveUp)
    }

    func testAPressThatDidntLandPutsTheBeliefBack() {
        var fix = projectorSystem(believedOn: false, shouldBeOn: false)
        _ = fix.choose(.noSound)
        XCTAssertEqual(fix.answer(.no), [.press(projector, actual: false)])
        let effects = fix.answer(.no)                                       // still off
        XCTAssertEqual(effects.first, .believe(projector, on: false))
        XCTAssertEqual(fix.screen, .giveUp)
    }

    func testEquipmentThatReportsIsCheckedWithoutAQuestionAndOfferedTurnItOn() {
        var fix = tvSystem(tvOn: false)
        XCTAssertEqual(fix.choose(.noPicture), [])
        XCTAssertEqual(fix.screen, .offerPower(tv, on: true))
        XCTAssertEqual(fix.accept(), [.power(tv, on: true)])
        XCTAssertEqual(fix.screen, .fixedYet)
        // Didn't fix it: on to the next suspect. The TV's input isn't checked while it was off.
        _ = fix.answer(.no)
        XCTAssertEqual(fix.screen, .askPower(cable, wanted: true))
    }

    func testTurningTheDisplayOnStillChecksItsInput() {
        // The TV was off and last reported the wrong input. Once it is turned on, the next step must see it
        // on and offer the input, not skip the input check as if it were still off (review, 18 November 2026).
        var fix = FixIt(systemName: "Great Room TV", devices: [
            .init(id: tv, name: "Great Room TV", role: .display, reportsState: true, isOn: false, shouldBeOn: true,
                  input: "HDMI_2", wantedInput: "HDMI_1", wantedInputName: "Apple TV"),
        ])
        _ = fix.choose(.noPicture)
        XCTAssertEqual(fix.accept(), [.power(tv, on: true)])
        XCTAssertEqual(fix.device(tv)?.isOn, true)
        _ = fix.answer(.no)
        XCTAssertEqual(fix.screen, .offerInput(tv))
        XCTAssertEqual(fix.accept(), [.input(tv, code: "HDMI_1")])
        XCTAssertEqual(fix.device(tv)?.input, "HDMI_1")
    }

    func testAnIRPressThatLandedIsRemembered() {
        var fix = projectorSystem(believedOn: true, shouldBeOn: true)
        _ = fix.choose(.noPicture)
        _ = fix.answer(.no)                                                 // the person says it's off
        XCTAssertEqual(fix.device(projector)?.isOn, false)
        _ = fix.answer(.yes)                                                // the press switched it on
        XCTAssertEqual(fix.device(projector)?.isOn, true)
    }

    func testAWrongInputIsSwitchedBack() {
        var fix = tvSystem(receiverInput: "TV")
        _ = fix.choose(.wrongInput)                                         // the TV is right, the receiver isn't
        XCTAssertEqual(fix.screen, .offerInput(receiver))
        XCTAssertEqual(fix.accept(), [.input(receiver, code: "MPLAY")])
        XCTAssertEqual(fix.screen, .fixedYet)
    }

    func testAnIRInputIsAskedAboutAndPressed() {
        var fix = FixIt(systemName: "Bedroom", devices: [
            .init(id: tv, name: "Bedroom TV", role: .display, reportsState: false, isOn: true, shouldBeOn: true,
                  wantedInput: "HDMI 1", wantedInputName: "HDMI 1")])
        _ = fix.choose(.wrongInput)
        XCTAssertEqual(fix.screen, .askInput(tv))
        XCTAssertEqual(fix.answer(.no), [.send(tv, button: "HDMI 1")])
        XCTAssertEqual(fix.screen, .confirm(tv))
        XCTAssertEqual(fix.answer(.no), [.log(fixed: false, steps: fix.steps)])  // no belief to put back
    }

    func testSomethingOnThatShouldBeOff() {
        var fix = tvSystem()
        _ = fix.choose(.somethingOn)
        XCTAssertEqual(fix.screen, .askPower(cable, wanted: false))
        XCTAssertEqual(fix.answer(.yes), [.press(cable, actual: true)])     // believed off, but it's on
        _ = fix.answer(.yes)
        XCTAssertEqual(fix.screen, .fixedYet)
    }

    func testClosingHalfwayLogsWhatWasTried() {
        var fix = projectorSystem()
        XCTAssertEqual(fix.close(), [])                                     // nothing tried: nothing logged
        _ = fix.choose(.noPicture)
        _ = fix.answer(.no)
        guard case .log(false, let steps)? = fix.close().first else { return XCTFail("not logged") }
        XCTAssertEqual(steps.last, "closed before the end")
    }

    // MARK: Built from a system

    private func device(_ id: Int, _ type: String, on: Bool = false, states: [String: JSONValue] = [:]) -> AVDevice {
        AVDevice(IndigoDevice(raw: .object([
            "id": .number(Double(id)), "name": .string("Device \(id)"), "onState": .bool(on),
            "pluginId": .string(CompanionPlugin.pluginID), "deviceTypeId": .string(type),
            "states": .object(states),
        ])))!
    }

    private func step(_ device: Int, _ command: String) -> ActivityStep {
        var step = ActivityStep(kind: "command")
        step.device = device
        step.command = command
        return step
    }

    @MainActor
    func testWhatAnActivityWantsOn() {
        var system = AVSystem(name: "Great Room TV")
        system.display = tv
        system.audio = receiver
        system.sources = [appleTV, cable]
        var music = Activity()
        music.video = 0
        music.steps = [step(receiver, "power:on"), step(receiver, "input:MPLAY"), step(tv, "power:off")]
        XCTAssertTrue(SystemStore.shouldBeOn(receiver, in: music, of: system))
        XCTAssertFalse(SystemStore.shouldBeOn(tv, in: music, of: system))
        XCTAssertFalse(SystemStore.shouldBeOn(cable, in: music, of: system))     // not mentioned
        XCTAssertFalse(SystemStore.shouldBeOn(receiver, in: nil, of: system))    // nothing on
        var film = Activity()
        film.steps = [step(projector, "send:Power")]
        system.display = projector
        XCTAssertTrue(SystemStore.shouldBeOn(projector, in: film, of: system))

        let denon = device(receiver, "receiver", on: true, states: [
            "inputs": .string("[{\"code\":\"MPLAY\",\"name\":\"Media Player\"}]")])
        XCTAssertEqual(SystemStore.wantedInput(denon, in: music)?.name, "Media Player")
        let bedroom = device(tv, "irDevice", states: ["buttons": .string("[\"Power\",\"HDMI 1\",\"Vol Up\"]")])
        var watch = Activity()
        watch.steps = [step(tv, "send:Power"), step(tv, "send:HDMI 1"), step(tv, "send:Vol Up")]
        XCTAssertEqual(SystemStore.wantedInput(bedroom, in: watch)?.code, "HDMI 1")
        XCTAssertNil(SystemStore.wantedInput(bedroom, in: film))
        XCTAssertEqual(SystemStore.pressButton(bedroom, toward: true), "Power")
    }
}

/// A sync clash in `SystemStore`, merged by id.
final class SystemsMergeTests: XCTestCase {
    private func system(_ id: String, _ name: String) -> AVSystem {
        var system = AVSystem(name: name)
        system.id = id
        return system
    }

    @MainActor
    func testEditsAndDeletionsHereSurviveAClash() {
        let a = system("a", "Great Room TV"), b = system("b", "Office"), c = system("c", "Bedroom")
        let base = [a, b, c]
        var renamed = a
        renamed.name = "Family Room TV"
        let made = system("d", "Basement")
        // Here: A renamed, C deleted, D made. There: a new system E, nothing else changed.
        let mine = [renamed, b, made]
        let theirs = base + [system("e", "Patio")]
        let merged = SystemStore.merge(mine: mine, theirs: theirs, base: base, edited: ["a", "d"], deleted: ["c"])
        XCTAssertEqual(merged.systems.map(\.name), ["Family Room TV", "Office", "Patio", "Basement"])
        XCTAssertFalse(merged.clashed)
    }

    @MainActor
    func testTheirDeletionOfSomethingNotTouchedHereStays() {
        let a = system("a", "Great Room TV"), b = system("b", "Office")
        let merged = SystemStore.merge(mine: [a, b], theirs: [a], base: [a, b], edited: [], deleted: [])
        XCTAssertEqual(merged.systems.map(\.id), ["a"])
        XCTAssertFalse(merged.clashed)
    }

    @MainActor
    func testBothChangingOneSystemKeepsMineAndSaysSo() {
        let a = system("a", "Great Room TV")
        var mine = a, theirs = a
        mine.name = "Mine"
        theirs.name = "Theirs"
        let merged = SystemStore.merge(mine: [mine], theirs: [theirs], base: [a], edited: ["a"], deleted: [])
        XCTAssertEqual(merged.systems.map(\.name), ["Mine"])
        XCTAssertTrue(merged.clashed)
        // They deleted one changed here: it is kept, and the person is asked to check.
        let kept = SystemStore.merge(mine: [mine], theirs: [], base: [a], edited: ["a"], deleted: [])
        XCTAssertEqual(kept.systems.map(\.name), ["Mine"])
        XCTAssertTrue(kept.clashed)
    }
}
