import AppKit
import IndigoHomeCore

/// The plugin's icons in the Stream Deck app, by the names in manifest.json.
public enum PluginIcons {
    private static let white = CGColor(gray: 1, alpha: 1)
    public static func write(to folder: URL) throws {
        func save(_ name: String, _ size: Int, _ draw: (CGContext, CGFloat) -> Void) throws {
            for (suffix, scale) in [("", 1), ("@2x", 2)] {
                guard let data = FaceDrawing.picture(width: size * scale, height: size * scale, scale: CGFloat(scale), { draw($0, CGFloat(size)) }) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: folder.appending(path: name + suffix + ".png"))
            }
        }
        func centered(_ symbol: String, _ share: CGFloat) -> (CGContext, CGFloat) -> Void {
            { context, size in
                FaceDrawing.symbol(symbol, in: CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: size * (1 - share) / 2, dy: size * (1 - share) / 2), color: white, context)
            }
        }
        try save("plugin", 256) { context, size in
            context.setFillColor(CGColor(srgbRed: 0.16, green: 0.42, blue: 0.90, alpha: 1))
            context.addPath(CGPath(roundedRect: CGRect(x: 12, y: 12, width: size - 24, height: size - 24), cornerWidth: 54, cornerHeight: 54, transform: nil))
            context.fillPath()
            centered("house.fill", 0.60)(context, size)
        }
        try save("category", 28, centered("house.fill", 0.9))
        try save("control", 20, centered("switch.2", 0.95))
        try save("control-key", 72, centered("switch.2", 0.5))
    }

    /// The panel's grid of icons: one picture with all of them, off in gray and on in white, and the list that says what
    /// is where. Made once, with the plugin, so the panel only loads a file.
    public static func writeLibrary(to folder: URL) throws {
        let cell = 28, columns = 24
        let shapes = IconLibrary.groups.flatMap(\.icons).flatMap { $0.hasTwoShapes ? [($0.name, false), ($0.active, true)] : [($0.name, false)] }
        var at: [String: Int] = [:]
        for (index, shape) in shapes.enumerated() { at[shape.0 + (shape.1 ? " on" : "")] = index }
        let rows = (shapes.count + columns - 1) / columns
        guard let picture = FaceDrawing.picture(width: columns * cell * 2, height: rows * cell * 2, scale: 2, { context in
            for (index, shape) in shapes.enumerated() {
                let place = CGRect(x: index % columns * cell, y: index / columns * cell, width: cell, height: cell)
                FaceDrawing.symbol(shape.0, in: place.insetBy(dx: 3, dy: 3), color: CGColor(gray: shape.1 ? 1 : 0.72, alpha: 1), context)
            }
        }) else { throw CocoaError(.fileWriteUnknown) }
        try picture.write(to: folder.appending(path: "icons.png"))
        let groups = IconLibrary.groups.map { group in
            ["name": group.name, "icons": group.icons.map { icon -> [String: Any] in
                var out: [String: Any] = ["name": icon.name, "words": icon.words, "search": [icon.searchWords, ReadyIcons.words[icon.name]].compactMap { $0 }.joined(separator: " ").lowercased(), "off": at[icon.name] ?? 0]
                if let plain = ReadyIcons.words[icon.name] { out["plain"] = plain }
                if icon.hasTwoShapes { out["on"] = at[icon.active + " on"] }
                return out
            }] as [String: Any]
        }
        let list = try JSONSerialization.data(withJSONObject: ["cell": cell, "columns": columns, "rows": rows, "groups": groups] as [String: Any], options: .sortedKeys)
        try Data(("window.library = " + String(decoding: list, as: UTF8.self) + ";\n").utf8).write(to: folder.appending(path: "icons.js"))
    }
}
