import XCTest
@testable import IndigoHomeCore

/// The automatic remote for each A/V device (owner, 26 November 2026): grouped buttons, hidden ones left out.
final class DeviceRemoteTests: XCTestCase {
    func testGroups() {
        XCTAssertEqual(DeviceRemote.group(of: "power:on"), .power)
        XCTAssertEqual(DeviceRemote.group(of: "send:Power Off"), .power)
        XCTAssertEqual(DeviceRemote.group(of: "input:HDMI_1"), .inputs)
        XCTAssertEqual(DeviceRemote.group(of: "send:HDMI 2"), .inputs)
        XCTAssertEqual(DeviceRemote.group(of: "send:Source"), .inputs)
        XCTAssertEqual(DeviceRemote.group(of: "send:INPUT_HUB"), .inputs)
        XCTAssertEqual(DeviceRemote.group(of: "send:Volume Up"), .volume)
        XCTAssertEqual(DeviceRemote.group(of: "send:VOLUME_DOWN"), .volume)
        XCTAssertEqual(DeviceRemote.group(of: "mute"), .volume)
        XCTAssertEqual(DeviceRemote.group(of: "send:ENTER"), .navigation)
        XCTAssertEqual(DeviceRemote.group(of: "send:SWIPE_UP"), .navigation)
        XCTAssertEqual(DeviceRemote.group(of: "send:PLAY_PAUSE"), .playback)
        XCTAssertEqual(DeviceRemote.group(of: "send:SKIP_FORWARD"), .playback)
        XCTAssertEqual(DeviceRemote.group(of: "send:7"), .channels)
        XCTAssertEqual(DeviceRemote.group(of: "send:CHANNELUP"), .channels)
        XCTAssertEqual(DeviceRemote.group(of: "send:BLUE"), .colors)
        XCTAssertEqual(DeviceRemote.group(of: "send:CC"), .picture)
        XCTAssertEqual(DeviceRemote.group(of: "send:NETFLIX"), .apps)
        XCTAssertEqual(DeviceRemote.group(of: "send:Karaoke"), .other)
    }

    func testArrangeKeepsOrderAndGroupOrder() {
        let groups = DeviceRemote.arrange(["send:Volume Up", "input:HDMI_2", "power", "input:HDMI_1", "send:Volume Up"])
        XCTAssertEqual(groups.map(\.group), [.power, .inputs, .volume])
        XCTAssertEqual(groups[1].commands, ["input:HDMI_2", "input:HDMI_1"])
        XCTAssertEqual(groups[2].commands, ["send:Volume Up"])
    }

    func testUsualOrderWithinAGroup() {
        let groups = DeviceRemote.arrange(["send:Mute", "send:Power Off", "send:Power On", "send:Volume Down", "send:Volume Up"])
        XCTAssertEqual(groups[0].commands, ["send:Power On", "send:Power Off"])
        XCTAssertEqual(groups[1].commands, ["send:Volume Down", "send:Volume Up", "send:Mute"])
    }

    func testScreenLaysOutGroupsWithoutOverlap() {
        let commands = ["power", "send:UP", "send:DOWN", "send:LEFT", "send:RIGHT", "send:OK", "send:Back", "send:Home",
                        "send:Settings", "send:Info"] + (1...8).map { "input:HDMI_\($0)" } + ["send:Volume Up", "mute"]
        let screen = DeviceRemote.screen(device: 42, name: "Office TV", commands: commands, hidden: ["mute"])
        XCTAssertTrue(screen.remote)
        XCTAssertEqual(screen.id, DeviceRemote.screenID(for: 42))
        XCTAssertEqual(screen.name, "Office TV Remote")
        let buttons = screen.widgets.filter { $0.type == "remoteButton" }
        XCTAssertEqual(buttons.count, commands.count - 1)
        XCTAssertFalse(buttons.contains { $0.string("command", default: "") == "mute" })
        XCTAssertTrue(buttons.allSatisfy { $0.targetID == 42 && $0.x >= 0 && $0.x < DeviceRemote.columns })
        // No two buttons in one cell.
        let cells = buttons.map { "\($0.x),\($0.y)" }
        XCTAssertEqual(Set(cells).count, cells.count)
        // Each button sits inside its group's panel, under the title row.
        let groups = screen.widgets.filter { $0.type == "group" }
        XCTAssertEqual(groups.compactMap(\.label), ["Power", "Inputs", "Navigation", "Volume"])
        for button in buttons {
            XCTAssertTrue(groups.contains { button.y > $0.y && button.y < $0.y + $0.h && button.x >= $0.x && button.x < $0.x + $0.w },
                          "\(button.string("command", default: ""))")
        }
        // The arrows round OK.
        func at(_ command: String) -> (Int, Int)? {
            buttons.first { $0.string("command", default: "") == command }.map { ($0.x, $0.y) }
        }
        let nav = groups.first { $0.label == "Navigation" }!
        XCTAssertEqual(at("send:UP")?.0, 1)
        XCTAssertEqual(at("send:OK")?.0, 1)
        XCTAssertEqual(at("send:OK")?.1, nav.y + 2)
        XCTAssertEqual(at("send:LEFT")?.0, 0)
        XCTAssertEqual(at("send:RIGHT")?.0, 2)
        XCTAssertEqual(at("send:DOWN")?.1, nav.y + 3)
        XCTAssertGreaterThanOrEqual(at("send:Back")?.0 ?? 0, 3)
    }

    func testSmallGroupsShareARow() {
        let screen = DeviceRemote.screen(device: 7, name: "Projector", commands: ["power", "input:HDMI_1", "volumeUp", "volumeDown", "mute"])
        let groups = screen.widgets.filter { $0.type == "group" }
        XCTAssertEqual(groups.map(\.label), ["Power", "Inputs", "Volume"])
        XCTAssertEqual(groups[0].y, groups[1].y)           // Power and Inputs side by side
        XCTAssertEqual(groups[1].x, groups[0].x + groups[0].w)
        XCTAssertTrue(groups.allSatisfy { $0.x + $0.w <= DeviceRemote.columns })
        // Panels never overlap.
        for (i, a) in groups.enumerated() { for b in groups[(i + 1)...] {
            XCTAssertFalse(a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h)
        } }
    }
}
