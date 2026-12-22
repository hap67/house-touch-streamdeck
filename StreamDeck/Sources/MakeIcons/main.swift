import Foundation
import HouseTouchDeck

guard CommandLine.arguments.count == 2 else {
    print("usage: MakeIcons <the .sdPlugin folder, with images and panel in it>")
    exit(64)
}
let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try PluginIcons.write(to: folder.appending(path: "images"))
try PluginIcons.writeLibrary(to: folder.appending(path: "panel"))
