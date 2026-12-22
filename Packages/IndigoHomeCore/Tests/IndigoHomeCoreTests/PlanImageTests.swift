import XCTest
import CoreGraphics
@testable import IndigoHomeCore

/// Plan drawings decoded the same way on every platform (Mac app step 2): a PDF plan's first page drawn the
/// right way up on white, and a PNG drawing kept as it is. `swift test` runs these on the Mac, so they check
/// the macOS drawing path; the iOS one is the same Core Graphics drawing through UIKit's renderer.
final class PlanImageTests: XCTestCase {
    /// A one-page PDF, 400 x 200 points, with a black square in its top left corner.
    private func pdfWithSquareTopLeft() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 150, width: 50, height: 50))     // PDF space: y up, so this is the top
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// The gray level (0 to 255) of one pixel, counted from the top left.
    private func gray(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        return pixels[y * image.width + x]
    }

    func testPDFPlanDrawsUprightOnWhite() throws {
        let decoded = try XCTUnwrap(FloorplanImageLoader.decode(pdfWithSquareTopLeft(), isPDF: true))
        XCTAssertEqual(decoded.cg.width, 2400)
        XCTAssertEqual(decoded.cg.height, 1200)
        XCTAssertLessThan(gray(decoded.cg, x: 20, y: 20), 40, "the square belongs in the top left")
        XCTAssertGreaterThan(gray(decoded.cg, x: 20, y: 1180), 220, "the bottom left is white paper")
        XCTAssertGreaterThan(gray(decoded.cg, x: 2380, y: 20), 220, "the top right is white paper")
        XCTAssertEqual(decoded.image.size.width, 2400, accuracy: 1)
    }

    func testPNGPlanKeepsItsSize() throws {
        let context = CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
        let png = try XCTUnwrap(FloorplanImageLoader.encode(context.makeImage()!, type: "public.png"))
        let decoded = try XCTUnwrap(FloorplanImageLoader.decode(png, isPDF: false))
        XCTAssertEqual(decoded.cg.width, 300)
        XCTAssertEqual(decoded.cg.height, 100)
    }
}
