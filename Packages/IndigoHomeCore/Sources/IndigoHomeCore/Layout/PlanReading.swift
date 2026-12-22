import Foundation
import CoreGraphics
import Vision

/// The words in a picture of a floorplan, read on this device with Apple's Vision: rooms' names, offered as names, and
/// rooms' sizes, offered as the plan's scale. Never applied without being asked about.
struct PlanWord: Equatable, Sendable {
    var text: String
    /// A share of the picture, from its top left.
    var box: CGRect
    var sure: Double

    var middle: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    /// Reading takes a second or two, the first time on a device half a minute (seen in the tests, on a Mac). After
    /// `seconds` the plan goes without names rather than keep anyone waiting.
    static func read(_ picture: Data, atMost seconds: Double = 45) async -> [PlanWord] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            // Corrected, "BR" and "14'" turn into words that aren't there.
            request.usesLanguageCorrection = false
            nonisolated(unsafe) let late = request
            let end = DispatchWorkItem { late.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: end)
            defer { end.cancel() }
            try? VNImageRequestHandler(data: picture).perform([request])
            return (request.results ?? []).prefix(400).compactMap { found in
                guard let best = found.topCandidates(1).first else { return nil }
                // Vision measures from the bottom left.
                let box = CGRect(x: found.boundingBox.minX, y: 1 - found.boundingBox.maxY, width: found.boundingBox.width, height: found.boundingBox.height)
                return PlanWord(text: best.string, box: box, sure: Double(best.confidence))
            }
        }.value
    }

    // MARK: Names

    /// Marks for stairs and fixtures, and what a sheet says of itself.
    private static let notNames: Set<String> = ["up", "dn", "down", "ref", "dw", "wh", "scale", "floor plan", "first floor", "second floor",
                                                "ground floor", "first floor plan", "second floor plan", "ground floor plan", "north"]

    /// The rooms' names among the words: lines under one another are one name ("LIVING" over "ROOM").
    static func names(in words: [PlanWord]) -> [PlanWord] {
        var left = words.filter { looksLikeAName($0.text) }.sorted { $0.box.minY < $1.box.minY }
        var names: [PlanWord] = []
        while !left.isEmpty {
            var name = left.removeFirst()
            while let next = left.firstIndex(where: { goesUnder($0.box, name.box) }) {
                let line = left.remove(at: next)
                name = PlanWord(text: name.text + " " + line.text, box: name.box.union(line.box), sure: min(name.sure, line.sure))
            }
            name.text = tidy(name.text)
            if !notNames.contains(name.text.lowercased()) { names.append(name) }
        }
        return names
    }

    private static func looksLikeAName(_ text: String) -> Bool {
        let marks = text.filter { !$0.isWhitespace }, letters = marks.filter(\.isLetter)
        guard letters.count >= 3 || ["br", "ba", "wc"].contains(String(letters).lowercased()) else { return false }
        return Double(letters.count) >= 0.6 * Double(marks.count) && text.count <= DrawnPlan.mostName && sizes(in: text).isEmpty
    }

    private static func goesUnder(_ line: CGRect, _ name: CGRect) -> Bool {
        // The last line of a name of several is about as tall as this one.
        let gap = line.minY - name.maxY
        return gap > -line.height * 0.4 && gap < line.height * 0.8 && abs(line.midX - name.midX) < max(line.width, name.width) * 0.3
            && name.height < line.height * 4
    }

    /// "LIVING ROOM" as people write it; what isn't a word ("BR", "WIC") is left as it is.
    private static func tidy(_ text: String) -> String {
        let text = text.trimmingCharacters(in: CharacterSet(charactersIn: " .,:;-_|/\\'\"*"))
        guard text == text.uppercased() else { return DrawnPlan.cleanName(text) }
        return DrawnPlan.cleanName(text.split(separator: " ").map { word in
            word.count > 2 && word != "WIC" && word.contains(where: { "AEIOUY".contains($0) }) ? word.capitalized : String(word)
        }.joined(separator: " "))
    }

    // MARK: Sizes

    /// "12' 6\" x 14'", "3.50 x 4.20": the two lengths in meters. Without a unit it could be feet or meters, so both.
    static func sizes(in text: String) -> [(Double, Double)] {
        var text = text.lowercased()
        // The last three are what Vision makes of a times sign and of a small inch mark.
        for (found, plain) in [(" by ", "x"), ("\u{00D7}", "x"), ("\u{0445}", "x"), ("*", "\""), ("\u{00B0}", "\"")] { text = text.replacingOccurrences(of: found, with: plain) }
        let parts = text.split(separator: "x", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .,;()")) }
        guard parts.count == 2, parts.allSatisfy({ $0.first?.isNumber == true }) else { return [] }
        let real = 1.0...30.0
        func both(_ read: (String) -> Double?) -> [(Double, Double)] {
            guard let one = read(parts[0]), let other = read(parts[1]), real.contains(one), real.contains(other) else { return [] }
            return [(one, other)]
        }
        // "3.5 x 4.2 m": the unit of the last is the first's too.
        let unit = parts[1].hasSuffix("m") && Double(parts[0]) != nil ? " m" : ""
        let bare = parts.allSatisfy { Double($0) != nil }
        return both { PlanLength.read($0 == parts[0] ? $0 + unit : $0) } + (bare ? both { Double($0) } : [])
    }
}

/// What the sizes written in rooms say about the plan's scale.
public struct PlanScaleHint: Equatable, Sendable {
    /// Real meters for each meter as the plan has it.
    var by: Double
    /// How many rooms say so.
    public var rooms: Int

    /// Compares each size with the room it is written in: the walls to its left and right, above and below.
    static func read(_ words: [PlanWord], on plan: DrawnPlan, at place: (CGPoint) -> CGPoint) -> PlanScaleHint? {
        let said = words.compactMap { scale(of: $0, on: plan, at: place) }.sorted()
        guard !said.isEmpty else { return nil }
        let middle = said[said.count / 2], alike = said.filter { abs($0 / middle - 1) < 0.06 }
        // One against one says nothing.
        guard alike.count * 2 > said.count else { return nil }
        return PlanScaleHint(by: alike.reduce(0, +) / Double(alike.count), rooms: alike.count)
    }

    private static func scale(of word: PlanWord, on plan: DrawnPlan, at place: (CGPoint) -> CGPoint) -> Double? {
        let sizes = PlanWord.sizes(in: word.text)
        guard !sizes.isEmpty else { return nil }
        let room = plan.room(around: place(word.middle))
        guard let left = room.left, let right = room.right, let up = room.up, let down = room.down else { return nil }
        let width = left + right, height = up + down
        guard width > 0, height > 0 else { return nil }
        var best: (by: Double, apart: Double)?
        // Either can be written first. The two sides have to agree on one scale, and it can't be far from the guess.
        for (one, other) in sizes {
            for (across, down) in [(one / width, other / height), (other / width, one / height)] {
                let apart = abs(across / down - 1)
                if apart < 0.1, (0.4...2.5).contains(across), apart < best?.apart ?? 1 { best = ((across + down) / 2, apart) }
            }
        }
        return best?.by
    }

    /// How long a wall of the plan is by this.
    public func length(of wall: DrawnPlan.Wall) -> Double { wall.length * by }
}

extension DrawnPlan {
    /// How far the faces of the nearest walls are from a point, each way.
    func room(around point: CGPoint) -> (left: Double?, right: Double?, up: Double?, down: Double?) {
        var left: Double?, right: Double?, up: Double?, down: Double?
        func nearer(_ old: Double?, _ new: Double) -> Double { min(old ?? .infinity, new) }
        for wall in walls {
            let half = wall.thickness / 2
            func crossing(_ a: Double, _ b: Double, _ at: Double, _ from: Double, _ to: Double) -> Double? {
                guard abs(b - a) > 1e-9, at >= min(a, b), at <= max(a, b) else { return nil }
                return from + (to - from) * (at - a) / (b - a)
            }
            if let x = crossing(wall.a.y, wall.b.y, point.y, wall.a.x, wall.b.x) {
                if x <= point.x { left = nearer(left, max(point.x - x - half, 0)) } else { right = nearer(right, max(x - point.x - half, 0)) }
            }
            if let y = crossing(wall.a.x, wall.b.x, point.x, wall.a.y, wall.b.y) {
                if y <= point.y { up = nearer(up, max(point.y - y - half, 0)) } else { down = nearer(down, max(y - point.y - half, 0)) }
            }
        }
        return (left, right, up, down)
    }
}
