import Foundation

/// Everything a key or a dial's part of the strip shows, as words and numbers. Two faces that are equal draw the same
/// picture, so a picture is only made and sent when its face changed.
struct KeyFace: Hashable {
    enum Symbol: Hashable {
        /// One of Apple's symbols or of the app's own, by name.
        case system(String)
        /// Windows with their blinds, one for each height (0 closed to 100 open); at most eight are drawn.
        case windows([Int])
        /// A fan at one of its speeds: 0 is off.
        case fan(speed: Int, of: Int)
        /// A switch, its knob to the right and filled, or to the left and hollow.
        case toggle(Bool)
        /// A reading, in large figures.
        case reading(String, unit: String)
    }

    enum Tone: Hashable { case off, lit, on, problem }

    enum Link: Hashable {
        case live
        /// The last known state, dimmed, while the connection is being made again.
        case reconnecting
        /// No connection, for longer than a reconnection takes.
        case offline
    }

    enum Banner: Hashable {
        case waiting, sent, notSent
        /// Indigo turned something down and didn't say what: this may or may not have arrived.
        case unsure
        /// The second press that a door, garage door or lock needs: "unlock".
        case confirm(String)
    }

    var symbol: Symbol
    /// With a reading: the icon the person chose, small above the figures.
    var icon: String?
    var tone: Tone = .off
    var name: String
    var state: String
    /// What the next press does, where the key can do one of two things: "Press: Down".
    var hint: String?
    /// 0 to 100, for the bar under a dimmed light, and on the strip.
    var level: Int?
    var link = Link.live
    var banner: Banner?
    /// Whether things are as this key makes them: the whole key is blue, with a white border, or dark gray. Nil for a key
    /// without such a light.
    var lit: Bool?
    /// The person typed a title in Stream Deck, which is written over the picture: the name is left out.
    var ownTitle = false

    static func message(_ symbol: String, _ state: String, name: String = "") -> KeyFace {
        KeyFace(symbol: .system(symbol), name: name, state: state)
    }
}
