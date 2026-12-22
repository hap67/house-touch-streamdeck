import Foundation

/// The line to the Stream Deck app on this Mac.
@MainActor
public protocol DeckLine: AnyObject {
    func send(_ message: [String: Any])
}

@MainActor
public final class DeckSocket: DeckLine {
    private let session = URLSession(configuration: .ephemeral)
    private let task: URLSessionWebSocketTask
    public var onText: (String) -> Void = { _ in }
    /// The Stream Deck app closed the line: it is quitting, or stopping this plugin.
    public var onClose: () -> Void = {}

    public init(port: Int) {
        var address = URLComponents()
        address.scheme = "ws"
        address.host = "127.0.0.1"
        address.port = port
        task = session.webSocketTask(with: address.url!)
        task.maximumMessageSize = 16 * 1024 * 1024
    }

    public func open() {
        task.resume()
        Task { [weak self] in
            while let message = try? await self?.task.receive() {
                if case .string(let text) = message { self?.onText(text) }
            }
            self?.onClose()
        }
    }

    public func send(_ message: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(message), let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        task.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }
}
