import XCTest
@testable import IndigoHomeCore

/// A NaN or Infinity in a feed message (as Python writes them) no longer drops the whole message, and a
/// "\u0000" escape, which JSON5 mode refuses, still decodes (scrub C1).
final class FeedNaNTests: XCTestCase {
    func testMessageWithNaNStillDecodes() throws {
        let message = #"{"devices":[{"id":1,"states":{"t":NaN,"u":-Infinity}},{"id":2,"name":"Lamp"}]}"#
        let value = try XCTUnwrap(FeedSocket.decodeMessage(Data(message.utf8)))
        let devices = try XCTUnwrap(value["devices"]?.array)
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices[0]["states"]?["t"], .null)
        XCTAssertEqual(devices[0]["states"]?["u"], .null)
        XCTAssertEqual(devices[1]["name"]?.string, "Lamp")
        XCTAssertNoThrow(try JSONEncoder().encode(value))
    }

    func testMessageWithEscapedNulStillDecodes() throws {
        let message = #"{"devices":[{"id":1,"states":{"reply":"ab\u0000"}},{"id":2,"name":"Lamp"}]}"#
        let value = try XCTUnwrap(FeedSocket.decodeMessage(Data(message.utf8)))
        let devices = try XCTUnwrap(value["devices"]?.array)
        XCTAssertEqual(devices[0]["states"]?["reply"]?.string, "ab\u{0}")
        XCTAssertEqual(devices[1]["name"]?.string, "Lamp")
    }

    func testNonFiniteNumberIsWrittenAsNull() throws {
        let data = try JSONEncoder().encode(JSONValue.array([.number(.nan), .number(.infinity), .number(2)]))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[null,null,2]")
    }
}
