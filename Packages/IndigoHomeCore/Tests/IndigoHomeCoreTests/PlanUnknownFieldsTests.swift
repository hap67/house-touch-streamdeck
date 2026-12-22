import XCTest
@testable import IndigoHomeCore

/// Plan items and areas keep fields this build doesn't know, and write the known ones exactly as before.
final class PlanUnknownFieldsTests: XCTestCase {
    /// The fields and coding the synthesized encoder gave `Placement` before `extra` (declaration order,
    /// optionals left out when nil), to hold the hand-written encoder to the same output.
    private struct SynthesizedPlacement: Encodable {
        var id: UUID; var kind: Placement.Kind; var objectId: Int; var x: Double; var y: Double
        var style: DeviceStyle; var invert: Bool; var label: String?; var controlledBy: Int?; var lightDevice: Int?
        var treeSize: TreeSize; var treeLights: TreeLights; var textSize: TextSize
        var endX: Double?; var endY: Double?; var shades: [Int]?; var path: [[Double]]?; var confirm: Bool?
        var stateImages: StateImageSet?

        init(_ p: Placement) {
            id = p.id; kind = p.kind; objectId = p.objectId; x = p.x; y = p.y; style = p.style; invert = p.invert
            label = p.label; controlledBy = p.controlledBy; lightDevice = p.lightDevice; treeSize = p.treeSize
            treeLights = p.treeLights; textSize = p.textSize; endX = p.endX; endY = p.endY; shades = p.shades
            path = p.path; confirm = p.confirm; stateImages = p.stateImages
        }
    }

    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private let everyField =
        Placement(kind: .shadeGroup, objectId: 12, x: 0.25, y: 0.75, style: .shade, invert: true, label: "Bay",
                  controlledBy: 3, lightDevice: 4, treeSize: .large, treeLights: .white, textSize: .small,
                  endX: 0.5, endY: 0.6, shades: [7, 8], path: [[0.1, 0.2], [0.3, 0.4]], confirm: false,
                  stateImages: StateImageSet(otherwise: StateImageLook(symbol: "lightbulb", tint: nil, opacity: nil)))

    func testPlacementWritesKnownFieldsAsTheSynthesizedEncoderDid() throws {
        for placement in [everyField, Placement(kind: .device, objectId: 1, x: 0.5, y: 0.5)] {
            XCTAssertEqual(try json(placement), try json(SynthesizedPlacement(placement)))
            let back = try JSONDecoder().decode(Placement.self, from: JSONEncoder().encode(placement))
            XCTAssertEqual(back, placement)
        }
    }

    func testPlacementKeepsUnknownFields() throws {
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(everyField)) as? [String: Any])
        raw["futureField"] = ["glow": 3, "on": true]
        let decoded = try JSONDecoder().decode(Placement.self, from: JSONSerialization.data(withJSONObject: raw))
        XCTAssertEqual(decoded.extra["futureField"], .object(["glow": .number(3), "on": .bool(true)]))
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? NSDictionary)
        XCTAssertEqual(again, raw as NSDictionary)
    }

    func testAreaKeepsUnknownFields() throws {
        let area = Area(name: "Main Floor", imageName: "Main.png", serverImage: "Main.png", darkMode: .invert,
                        stylized: true, showInfo: true, placements: [everyField])
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(area)) as? [String: Any])
        XCTAssertEqual(Set(raw.keys), ["id", "name", "imageName", "serverImage", "darkMode", "stylized", "showInfo", "placements"])
        raw["season"] = "winter"
        let decoded = try JSONDecoder().decode(Area.self, from: JSONSerialization.data(withJSONObject: raw))
        XCTAssertEqual(decoded.extra, ["season": .string("winter")])
        XCTAssertEqual(decoded.placements.first, everyField)
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? NSDictionary)
        XCTAssertEqual(again, raw as NSDictionary)
    }
}
