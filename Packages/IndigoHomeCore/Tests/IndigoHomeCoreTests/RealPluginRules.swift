#if os(macOS)
import XCTest
@testable import IndigoHomeCore

/// The companion plugin's own storage and clash rules (`home_store.py`, `clash_rules.py`), run as they are in
/// the repo by the Mac's Python, in a scratch folder. No Indigo, no network: for testing what the app's saves
/// really lead to.
@MainActor
final class RealPluginRules {
    struct Who {
        let id: String, name: String, rank: Int
        static let owner = Who(id: "O", name: "Jordan", rank: 2)
        static let admin = Who(id: "A", name: "Robin", rank: 1)
        static let kid = Who(id: "K", name: "Kid", rank: 0)
        static let guest = Who(id: "G", name: "Guest", rank: 0)
    }

    private let process = Process()
    private let toPython = Pipe(), fromPython = Pipe()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "plugin-\(UUID())")

    private static let script = """
    import json, logging, sys
    logging.disable(logging.CRITICAL)
    sys.dont_write_bytecode = True
    sys.path.insert(0, sys.argv[1])
    from home_store import HomeStore, StoreError
    store = HomeStore(sys.argv[2])
    for line in sys.stdin:
        ask = json.loads(line)
        try:
            if ask["do"] == "save":
                reply = store.save_layout(ask["name"], ask["json"], ask["base"], force=ask["force"], who=ask.get("who"))
            elif ask["do"] == "get":
                version, text = store.get_layout(ask["name"])
                reply = {"version": version, "json": text or ""}
            else:
                item = store.referee._item(ask["name"])
                reply = {"locked": item.get("lock") is not None,
                         "undos": len([e for e in item.get("events", []) if e.get("kind") == "undo"])}
        except StoreError as err:
            reply = {"refused": err.status, "message": str(err)}
        print(json.dumps(reply), flush=True)
    """

    init() throws {
        let python = URL(fileURLWithPath: "/usr/bin/python3")
        let plugin = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appending(path: "../../../../Server/Indigo Home.indigoPlugin/Contents/Server Plugin")
            .standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: plugin.appending(path: "home_store.py").path) else {
            throw XCTSkip("Needs the Mac's Python and the plugin's source.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        process.executableURL = python
        process.arguments = ["-c", Self.script, plugin.path, folder.path]
        process.standardInput = toPython
        process.standardOutput = fromPython
        try process.run()
    }

    func stop() {
        try? toPython.fileHandleForWriting.close()
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: folder)
    }

    private func ask(_ question: [String: Any]) throws -> [String: Any] {
        var line = try JSONSerialization.data(withJSONObject: question)
        line.append(0x0A)
        try toPython.fileHandleForWriting.write(contentsOf: line)
        var answer = Data()
        while answer.last != 0x0A {
            let more = fromPython.fileHandleForReading.availableData
            guard !more.isEmpty else { throw CocoaError(.fileReadUnknown) }
            answer.append(more)
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: answer) as? [String: Any])
    }

    /// A save as the plugin's web request answers it (409 and 423 included).
    func save(_ layer: String, _ json: String, base: Int, force: Bool = false, who: Who?) throws -> CompanionPlugin.SaveResult {
        var question: [String: Any] = ["do": "save", "name": layer, "json": json, "base": base, "force": force]
        if let who { question["who"] = ["id": who.id, "name": who.name, "rank": who.rank] }
        let reply = try ask(question)
        if let status = reply["refused"] as? Int {
            throw CompanionPlugin.PluginError.refused(status: status, message: reply["message"] as? String ?? "")
        }
        return .from(saved: reply["saved"] as? Bool ?? false, version: reply["version"] as? Int ?? 0,
                     json: reply["json"] as? String, decided: reply["decided"] as? Bool, reason: reply["reason"] as? String)
    }

    func stored(_ layer: String) throws -> (version: Int, json: String) {
        let reply = try ask(["do": "get", "name": layer])
        return (reply["version"] as? Int ?? 0, reply["json"] as? String ?? "")
    }

    /// Whether the layer is locked, and how many saves in the last half hour put back what another person's
    /// last change had replaced.
    func clashes(_ layer: String) throws -> (locked: Bool, undos: Int) {
        let reply = try ask(["do": "clashes", "name": layer])
        return (reply["locked"] as? Bool ?? false, reply["undos"] as? Int ?? 0)
    }
}

/// One device with the app's real plan store, the plugin's real rules, and other people saving straight into
/// the plugin. What the plugin mirrors into Indigo's variables reaches the device when `deliver` is called.
@MainActor
class SharedHouseTestCase: XCTestCase {
    private(set) var rules: RealPluginRules!
    private var settings: ServerSettings!
    private(set) var indigo: IndigoStore!
    private(set) var layout: LayoutStore!
    private var plugin: CompanionPlugin!
    /// Who this device is to the plugin (nil: a house without Profiles).
    var me: RealPluginRules.Who?
    /// Copies the plugin has mirrored that haven't reached this device, oldest first.
    var undelivered: [(layer: String, json: String, version: Int)] = []
    private var held: [String: String] = [:]
    private var versions: [String: Int] = [:]
    private(set) var saves: [(layer: String, json: String, base: Int, force: Bool)] = []
    /// What happens to the next save: goes through, never reaches the plugin, or is taken (or not) with the answer lost.
    enum Line { case up, down, answerLost, requestLost }
    var line = Line.up
    var holdAnswers = false
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var unsent: Any?

    let shared = LayoutStore.variableName
    let robin = "floorplan_user_robin"
    let areaID = UUID(), lampID = UUID(), fanID = UUID(), runID = UUID(), stringID = UUID(), wordsID = UUID()

    static let unsentKeys = ["layoutUnsentLayers", "layoutUnsentBases"]

    override func setUp() async throws {
        unsent = Self.unsentKeys.map { UserDefaults.standard.object(forKey: $0) }
        Self.unsentKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        LayoutStore.cacheFolderForTests = FileManager.default.temporaryDirectory.appending(path: "plans-\(UUID())")
        rules = try RealPluginRules()
        settings = ServerSettings()
        me = nil; undelivered = []; held = [:]; versions = [:]; saves = []; line = .up; holdAnswers = false; gates = []
        launch()
    }

    override func tearDown() async throws {
        rules?.stop()
        LayoutStore.cacheFolderForTests.map { try? FileManager.default.removeItem(at: $0) }
        LayoutStore.cacheFolderForTests = nil
        for (key, value) in zip(Self.unsentKeys, unsent as? [Any?] ?? []) { UserDefaults.standard.set(value, forKey: key) }
    }

    /// The app opened: nothing heard from Indigo yet.
    func launch() {
        indigo = IndigoStore(settings: settings)
        plugin = CompanionPlugin(indigo: indigo)
        layout = LayoutStore()
        layout.plugin = plugin
        layout.variableSendForTests = { _, _, _ in false }          // not connected
        layout.pluginSaveForTests = { [unowned self] layer, json, base, force in
            let line = self.line
            if line == .down { throw CompanionPlugin.PluginError.notConnected }
            self.saves.append((layer, json, base, force))
            var result: CompanionPlugin.SaveResult?
            if line != .requestLost {
                result = try self.rules.save(layer, json, base: base, force: force, who: self.me)
                if case .saved(let version)? = result { self.undelivered.append((layer, json, version)) }
            }
            if self.holdAnswers { await withCheckedContinuation { self.gates.append($0) } }
            guard line == .up, let result else { throw URLError(.timedOut) }
            return result
        }
    }

    /// Someone else saves, on the copy stored now; the copy is on its way to this device.
    @discardableResult
    func someoneSaves(_ layer: String? = nil, as who: RealPluginRules.Who?, _ change: (String) throws -> String) throws -> String {
        let layer = layer ?? shared
        let now = try rules.stored(layer)
        let json = try change(now.json)
        guard case .saved(let version) = try rules.save(layer, json, base: now.version, who: who) else {
            throw CocoaError(.fileWriteUnknown)
        }
        undelivered.append((layer, json, version))
        return json
    }

    /// What was mirrored reaches this device, each copy in turn (or only the first `count`).
    func deliver(_ count: Int? = nil) async {
        for _ in 0..<(count ?? undelivered.count) {
            let next = undelivered.removeFirst()
            held[next.layer] = next.json
            versions[next.layer] = next.version
            hear()
        }
        await settle()
    }

    /// Indigo's variables as they were last delivered, told to the store as the app's shell does.
    func hear() {
        var list = [variable(1, "isDaylight", "true")]
        let counts = versions.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ", ")
        list.append(variable(2, "indigo_home_changes", "{\"plugin\": \"0.20.4\", \"versions\": {\(counts)}}"))
        if let plan = held[shared] { list.append(variable(3, shared, plan)) }
        if let items = held[robin] { list.append(variable(4, robin, items)) }
        indigo.setForTests(.connected(.local), variables: list)
        if let items = held[robin] { layout.applyRemotePeople([robin: items]) }
        layout.applyRemote(held[shared], indigo: indigo)
    }

    func variable(_ id: Int, _ name: String, _ value: String) -> JSONValue {
        let data = try! JSONSerialization.data(withJSONObject: ["id": id, "name": name, "value": value])
        return try! JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// The connection is lost, and this device's saves go nowhere.
    func drop() {
        line = .down
        indigo.setForTests(.offline("Connection lost."))
    }

    /// Connected again: Indigo's variables are read afresh, as they are now, and the shell tells the store.
    func reconnect(allowed: Bool = true, _ line: Line = .up) async {
        self.line = line
        while !undelivered.isEmpty {
            let next = undelivered.removeFirst()
            held[next.layer] = next.json
            versions[next.layer] = next.version
        }
        hear()
        layout.sendWaiting(using: indigo, allowed: allowed)
        await settle()
    }

    /// The app closed and opened again, not connected yet.
    func relaunch() {
        launch()
        drop()
    }

    func settle() async { for _ in 0..<60 { await Task.yield() } }

    /// Lets the answers held back through, one save after another.
    func release() async {
        holdAnswers = false
        while !gates.isEmpty {
            gates.removeFirst().resume()
            await settle()
        }
    }

    /// Lets one answer through; the next save's answer is held back again.
    func releaseOne() async {
        if !gates.isEmpty { gates.removeFirst().resume() }
        await settle()
    }

    /// A plan and Robin's items, stored by `who`, and known here.
    func begin(by who: RealPluginRules.Who?) async throws {
        try someoneSaves(as: who) { _ in self.plan }
        try someoneSaves(robin, as: who) { _ in self.robinsItems }
        await deliver()
    }

    /// From a newer build: fields, an item and an area this one doesn't know.
    var plan: String {
        """
        {"version":1,"areas":[
          {"id":"\(areaID)","name":"Main Floor","darkMode":"dim","stylized":false,"season":"winter","placements":[
            {"id":"\(lampID)","kind":"device","objectId":5,"x":0.25,"y":0.5,"glow":{"depth":3}},
            {"id":"\(fanID)","kind":"device","objectId":6,"x":0.5,"y":0.5,"style":"fan","hum":true},
            {"id":"\(runID)","kind":"shadeGroup","objectId":0,"x":0.1,"y":0.1,"label":"Bay","shades":[7,8],
             "path":[[0.1,0.1],[0.2,0.1],[0.3,0.1]],"slats":2},
            {"id":"\(stringID)","kind":"device","objectId":9,"x":0.5,"y":0.75,"style":"string","endX":0.75,"endY":0.75},
            {"id":"\(wordsID)","kind":"text","objectId":0,"x":0.75,"y":0.25,"label":"Kitchen","font":"new"},
            {"id":"\(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)","kind":"hologram","objectId":9,"beam":"blue"}]},
          ["not an area"]]}
        """
    }

    var robinsItems: String {
        #"{"version":1,"placements":{"\#(areaID)":[{"id":"\#(robinsLamp)","kind":"device","objectId":5,"x":0.5,"y":0.5,"new":1},{"kind":"hologram","beam":2}]},"hidden":[]}"#
    }
    let robinsLamp = UUID()

    /// The same plan with one more item, as another person's change.
    func adding(_ words: String, to layer: String) -> (String) throws -> String {
        { json in
            let item = Placement(kind: .text, objectId: 0, x: 0.9, y: 0.9, label: words)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if layer == self.shared {
                var plan = try JSONDecoder().decode(FloorplanLayout.self, from: Data(json.utf8))
                plan.areas[0].placements.append(item)
                return String(decoding: try encoder.encode(plan), as: UTF8.self)
            }
            var items = try JSONDecoder().decode(PersonalLayout.self, from: Data(json.utf8))
            items.placements[self.areaID.uuidString, default: []].append(item)
            return String(decoding: try encoder.encode(items), as: UTF8.self)
        }
    }

    func edit(_ layer: String) { layout.beginEditing(layer == shared ? .shared : .person(robin)) }

    /// A change of this device's own: moves the layer's lamp, and saves as the editor does.
    func move(_ layer: String, to x: Double) {
        layout.movePlacement(layer == shared ? lampID : robinsLamp, in: areaID, to: CGPoint(x: x, y: 0.5))
        layout.save(using: indigo)
    }

    /// Where the layer's lamp is here, and in the plugin.
    func lamp(_ layer: String) -> Double? {
        (layer == shared ? layout.area(areaID)?.placements : layout.people[robin]?.placements[areaID.uuidString])?
            .first { $0.id == (layer == shared ? lampID : robinsLamp) }?.x
    }

    func storedItems(_ layer: String) throws -> [Placement] {
        let data = Data(try rules.stored(layer).json.utf8)
        if layer == shared { return try JSONDecoder().decode(FloorplanLayout.self, from: data).areas[0].placements }
        return try JSONDecoder().decode(PersonalLayout.self, from: data).placements[areaID.uuidString] ?? []
    }

    func storedLamp(_ layer: String) throws -> Double? {
        try storedItems(layer).first { $0.id == (layer == shared ? lampID : robinsLamp) }?.x
    }

    func storedWords(_ layer: String) throws -> [String] {
        try storedItems(layer).filter { $0.kind == .text }.compactMap(\.label).filter { $0 != "Kitchen" }
    }
}
#endif
