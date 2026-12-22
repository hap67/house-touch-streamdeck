import XCTest
@testable import IndigoHomeCore

/// The alerts count and `DeviceFacts.make` stay cheap with a big house: the power-plug set and the
/// device-to-marker index are worked out once per change, not once per device (review, 18 November 2026).
@MainActor
final class PerformanceTests: XCTestCase {
    private func house(_ count: Int) -> (IndigoStore, LayoutStore) {
        var devices: [JSONValue] = []
        for id in 1...count {
            var d: [String: JSONValue] = [
                "id": .number(Double(id)), "name": .string("Device \(id)"), "class": .string("indigo.DimmerDevice"),
                "brightness": .number(0), "onState": .bool(false), "folderId": .number(0),
                "batteryLevel": .number(id % 7 == 0 ? 5 : 80),
            ]
            if id % 50 == 0 {
                // An IR device that reads its power from the plug before it.
                d["pluginId"] = .string(CompanionPlugin.pluginID)
                d["deviceTypeId"] = .string("irDevice")
                d["class"] = .string("indigo.RelayDevice")
                d["states"] = .object(["powerFrom": .number(Double(id - 1))])
            }
            devices.append(.object(d))
        }
        let indigo = IndigoStore(settings: ServerSettings())
        indigo.loadDemo(devices: devices, variables: [], actions: [], deviceFolders: [:], log: [])
        let layout = LayoutStore(demo: true)
        let placements = (1...count).filter { $0 % 3 == 0 }.map {
            Placement(kind: .device, objectId: $0, x: 0.5, y: 0.5)
        }
        layout.layout = FloorplanLayout(areas: [Area(name: "One", placements: placements),
                                                Area(name: "Two", placements: placements.reversed())])
        return (indigo, layout)
    }

    func testMakeDoesNotScanAllDevicesEachTime() {
        let (indigo, layout) = house(500)
        let scansBefore = indigo.powerPlugScans
        let buildsBefore = layout.placementIndexBuilds
        for id in 1...500 { _ = DeviceFacts.make(id, indigo: indigo, layout: layout) }
        XCTAssertLessThanOrEqual(indigo.powerPlugScans - scansBefore, 1, "power plugs scanned once, not per device")
        XCTAssertLessThanOrEqual(layout.placementIndexBuilds - buildsBefore, 1, "plans indexed once, not per device")
        XCTAssertTrue(DeviceFacts.make(50, indigo: indigo, layout: layout).map { !$0.powersAV } ?? false)
        XCTAssertTrue(DeviceFacts.make(49, indigo: indigo, layout: layout)?.powersAV ?? false)
        XCTAssertEqual(layout.anyPlacement(ofDevice: 3)?.objectId, 3)
        XCTAssertNil(layout.anyPlacement(ofDevice: 4))
    }

    func testCachesFollowChanges() {
        let (indigo, layout) = house(100)
        XCTAssertTrue(indigo.powerPlugIDs.contains(49))
        indigo.fake(50) { $0["states"] = .object(["powerFrom": .number(10)]) }
        XCTAssertTrue(indigo.powerPlugIDs.contains(10))
        XCTAssertFalse(indigo.powerPlugIDs.contains(49))

        XCTAssertNil(layout.anyPlacement(ofDevice: 4))
        layout.layout.areas[0].placements.append(Placement(kind: .device, objectId: 4, x: 0.1, y: 0.1))
        XCTAssertEqual(layout.anyPlacement(ofDevice: 4)?.objectId, 4)
    }

    func testAlertsWorkedOutOncePerChange() {
        let (indigo, layout) = house(500)
        let alerts = AlertsModel(indigo: indigo, layout: layout, plugin: nil)
        let start = Date()
        let first = alerts.count
        for _ in 0..<20 { XCTAssertEqual(alerts.count, first) }
        XCTAssertEqual(alerts.itemsComputed, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
        // A device change is seen at the next read.
        indigo.fake(1) { $0["batteryLevel"] = .number(3) }
        XCTAssertEqual(alerts.count, first + 1)
        XCTAssertEqual(alerts.itemsComputed, 2)
        alerts.tick += 1
        _ = alerts.items
        XCTAssertEqual(alerts.itemsComputed, 3)
    }
}

/// Plans are decoded at most 3000 pixels on the longer side, never scaled up, and keep their clear
/// background (the house's plain plans are lines on a clear background).
final class FloorplanDecodeTests: XCTestCase {
    private func png(width: Int, height: Int) -> Data {
        let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cg.clear(CGRect(x: 0, y: 0, width: width, height: height))
        cg.setFillColor(CGColor(red: 0, green: 0, blue: 0.5, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: width / 2, height: 4))
        return FloorplanImageLoader.encode(cg.makeImage()!, type: "public.png")!
    }

    func testBigImageScaledDown() throws {
        let cg = try XCTUnwrap(FloorplanImageLoader.downscaled(png(width: 6000, height: 4000)))
        XCTAssertEqual(cg.width, 3000)
        XCTAssertEqual(cg.height, 2000)
        XCTAssertNotEqual(cg.alphaInfo, .none)
        XCTAssertNotEqual(cg.alphaInfo, .noneSkipLast)
    }

    func testSmallImageKeepsItsSize() throws {
        let cg = try XCTUnwrap(FloorplanImageLoader.downscaled(png(width: 1200, height: 900)))
        XCTAssertEqual(cg.width, 1200)
        XCTAssertEqual(cg.height, 900)
    }
}

/// A ping that fails, or gets no pong in time, counts as a dead feed.
final class FeedPingTests: XCTestCase {
    func testPingToNothingIsNotAnswered() async {
        let task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:9")!)
        task.resume()
        let start = Date()
        let answered = await FeedSocket.ping(task, timeout: 1)
        XCTAssertFalse(answered)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        task.cancel()
    }
}
