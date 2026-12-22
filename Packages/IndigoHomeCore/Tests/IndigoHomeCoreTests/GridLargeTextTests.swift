import XCTest
@testable import IndigoHomeCore

/// At the accessibility text sizes a phone's dashboard uses fewer, larger cells (accessibility review,
/// 27 November 2026), and nothing changes at the usual sizes.
final class GridLargeTextTests: XCTestCase {
    func testPhoneKeepsFourColumnsAtUsualSizes() {
        XCTAssertEqual(GridMetrics(width: 402, authored: 12).columns, 4)
    }

    func testPhoneGoesToTwoColumnsAtTheLargestTextSize() {
        let metrics = GridMetrics(width: 402, authored: 12, smallest: GridMetrics.minimumCell * 1.6)
        XCTAssertEqual(metrics.columns, 2)
        XCTAssertGreaterThanOrEqual(metrics.cell, GridMetrics.minimumCell * 1.6)
    }

    func testIPadOnlyLosesColumnsItNeedsTo() {
        // 13-inch portrait: 12 columns at 76 need about 1,050 points, so 8 columns of larger cells.
        XCTAssertEqual(GridMetrics(width: 1032, authored: 12, smallest: GridMetrics.minimumCell * 1.4).columns, 8)
    }
}
