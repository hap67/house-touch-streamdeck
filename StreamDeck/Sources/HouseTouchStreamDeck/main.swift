import AppKit
import HouseTouchDeck
import IndigoHomeCore

// Started by the Stream Deck app, which says where to connect. No window, no Dock icon, no questions on screen.
guard let arguments = LaunchArguments(CommandLine.arguments) else {
    FileHandle.standardError.write(Data("House Touch for Stream Deck is started by the Stream Deck app.\n".utf8))
    exit(64)
}
// The Stream Deck app going away while something is written to it must not count as a crash.
signal(SIGPIPE, SIG_IGN)
PluginKeychain.neverAsk()

let (socket, engine): (DeckSocket, Engine) = MainActor.assumeIsolated {
    let socket = DeckSocket(port: arguments.port)
    let engine = Engine(line: socket, arguments: arguments, settings: ServerSettings(keyPlace: PluginKeychain.place))
    socket.onText = { engine.take($0) }
    socket.onClose = { exit(0) }
    socket.open()
    socket.send(["event": arguments.registerEvent, "uuid": arguments.pluginUUID])
    engine.start()
    return (socket, engine)
}
let watchdog = Watchdog {
    FileHandle.standardError.write(Data("House Touch for Stream Deck stood still and ends, to be started again.\n".utf8))
    _exit(70)
}
RunLoop.main.run()
