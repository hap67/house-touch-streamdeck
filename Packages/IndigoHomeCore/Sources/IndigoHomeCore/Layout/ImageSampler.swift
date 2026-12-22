import CoreGraphics

/// How light an image is around a point, so words on the plan can pick a readable colour.
@MainActor
public enum ImageSampler {
    /// A measured spot, with the image it was measured on (weakly), so a different image under the same
    /// name is measured again.
    private struct Entry {
        weak var image: PlatformImage?
        let value: Double
    }

    private static var cache: [String: Entry] = [:]

    /// Average brightness (0 dark – 1 light) of the patch around `point` (fractions of the image).
    /// `name` says which image it is (the area or image name plus a version): the cache was keyed by the
    /// image object's address, which a new image can be given once the old one is freed, so it could
    /// answer for the wrong drawing (review, 18 November 2026).
    public static func luminance(of image: PlatformImage, named name: String, at given: CGPoint) -> Double {
        // Held to the image, so a damaged position (1e300, NaN) can't crash `Int(_:)` below.
        let point = CGPoint(x: Double(given.x).unitClamped(), y: Double(given.y).unitClamped())
        let key = "\(name)|\(Int(point.x * 400))|\(Int(point.y * 400))"
        if let cached = cache[key], cached.image === image { return cached.value }
        let value = measure(image, at: point) ?? 1
        if cache.count > 2000 { cache.removeAll() }
        cache[key] = Entry(image: image, value: value)
        return value
    }

    private static func measure(_ image: PlatformImage, at point: CGPoint) -> Double? {
        guard let cg = image.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        // A patch about the size of a short word: 8% wide, 3% tall.
        let rect = CGRect(x: point.x * w - w * 0.04, y: point.y * h - h * 0.015, width: w * 0.08, height: h * 0.03)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard !rect.isEmpty, let patch = cg.cropping(to: rect) else { return nil }
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        // Clear parts of a drawing show the paper behind them, which is light: count them as white,
        // not as black.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(patch, in: CGRect(x: 0, y: 0, width: side, height: side))
        var total = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
            total += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
        }
        return total / Double(side * side)
    }
}
