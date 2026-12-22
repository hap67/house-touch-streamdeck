import XCTest
@testable import IndigoHomeCore

final class WidgetLabelTests: XCTestCase {
    func testShortNameAfterTheLastDash() {
        XCTAssertEqual(WidgetLabel.shortName("Ecobee Main Floor Remote - Craft Room", siblings: []), "Craft Room")
        XCTAssertEqual(WidgetLabel.shortName("Study Outlet - East wall {White Tree}", siblings: []), "East wall {White Tree}")
    }

    func testShortNameAfterWhatSiblingsShare() {
        let names = ["Office East Shade", "Office West Shade", "Kitchen Cans"]
        XCTAssertEqual(WidgetLabel.shortName("Office East Shade", siblings: names), "East Shade")
        XCTAssertNil(WidgetLabel.shortName("Kitchen Cans", siblings: names))
        // A name that is all shared ("Office" beside "Office Lamp") has nothing left: no short name.
        XCTAssertNil(WidgetLabel.shortName("Office", siblings: ["Office Lamp"]))
        XCTAssertNil(WidgetLabel.shortName("Lamp", siblings: []))
    }

    func testTitleOrder() {
        var widget = ScreenWidget(type: "device")
        XCTAssertEqual(WidgetLabel.title(widget, name: "Ecobee Main Floor Remote - Craft Room", siblings: []),
                       "Ecobee Main Floor Remote - Craft Room")
        widget.settings["shortName"] = .bool(true)
        XCTAssertEqual(WidgetLabel.title(widget, name: "Ecobee Main Floor Remote - Craft Room", siblings: []), "Craft Room")
        // The short name follows the device: another one gives its own.
        XCTAssertEqual(WidgetLabel.title(widget, name: "Ecobee Main Floor Remote - Office", siblings: []), "Office")
        widget.label = "Sewing"
        XCTAssertEqual(WidgetLabel.title(widget, name: "Ecobee Main Floor Remote - Craft Room", siblings: []), "Sewing")
    }

    func testPlacesDefaultToTodaysLook() {
        var widget = ScreenWidget(type: "device")
        XCTAssertEqual(WidgetLabel.place(widget), .top)
        XCTAssertNil(WidgetLabel.valuePlace(widget))
        widget.settings["labelAt"] = .string("hidden")
        widget.settings["valueAt"] = .string("middle")
        XCTAssertEqual(WidgetLabel.place(widget), .hidden)
        XCTAssertEqual(WidgetLabel.valuePlace(widget), .middle)
        widget.settings["labelAt"] = .string("sideways")      // a later build's choice: the default here
        XCTAssertEqual(WidgetLabel.place(widget), .top)
    }

    /// A stand-in for real fonts: every letter is 0.6 of the size wide, a line 1.2 of it tall, wrapped at spaces.
    private func measure(_ text: String, width: Double) -> (Double) -> TextFit.Measure {
        { size in
            let letter = size * 0.6
            let words = text.split(separator: " ").map { Double($0.count) * letter }
            var lines = 1, used = 0.0
            for word in words {
                if used == 0 {
                    used = word
                } else if used + letter + word <= width {
                    used += letter + word
                } else {
                    lines += 1
                    used = word
                }
                // A word wider than the line breaks across lines of its own.
                if word > width { lines += Int((word / width).rounded(.up)) - 1; used = word.truncatingRemainder(dividingBy: width) }
            }
            return TextFit.Measure(height: Double(lines) * size * 1.2, lineHeight: size * 1.2, widestWord: words.max() ?? 0)
        }
    }

    func testWrapsBeforeShrinking() {
        // "Big Heading Words" at 20 is 204 points on one line; 120 wide it takes three lines, 72 points,
        // which 80 holds: three lines at full size, not one shrunk line.
        let fit = TextFit.choose(largest: 20, smallest: 11, width: 120, height: 80, measure: measure("Big Heading Words", width: 120))
        XCTAssertEqual(fit, TextFit(size: 20, lines: 3))
    }

    func testOneLineWhereThereIsNoSpareHeight() {
        let fit = TextFit.choose(largest: 20, smallest: 11, width: 120, height: 60, maxLines: 1,
                                 measure: measure("Big Heading Words", width: 120))
        XCTAssertEqual(fit.lines, 1)
        XCTAssertLessThan(fit.size, 20)
        XCTAssertFalse(fit.truncated)
    }

    func testShrinksRatherThanBreakAWord() {
        // "Thermostats" is 11 letters: 132 points at 20, wider than 100; at 15 it is 99 and fits.
        let fit = TextFit.choose(largest: 20, smallest: 11, width: 100, height: 200, measure: measure("Thermostats", width: 100))
        XCTAssertEqual(fit.size, 15)
        XCTAssertFalse(fit.breaksWord)
    }

    func testNeverBelowTheReadableSizeThenCutShort() {
        let long = Array(repeating: "word", count: 40).joined(separator: " ")
        let fit = TextFit.choose(largest: 16, smallest: 11, width: 80, height: 30, measure: measure(long, width: 80))
        XCTAssertEqual(fit.size, 11)
        XCTAssertEqual(fit.lines, 2)          // 30 points hold two lines of 13.2
        XCTAssertTrue(fit.truncated)
    }

    func testAWordWiderThanTheLineAtTheReadableSizeIsBroken() {
        let fit = TextFit.choose(largest: 16, smallest: 11, width: 40, height: 200, measure: measure("Supercalifragilistic", width: 40))
        XCTAssertEqual(fit.size, 11)
        XCTAssertTrue(fit.breaksWord)
        XCTAssertFalse(fit.truncated)
    }
}
