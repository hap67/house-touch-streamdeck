import Foundation

/// The demo house's examples for turning a tag on or off, a feature in testing: a "Tags" dashboard with the widget
/// in several sizes, and a smart dashboard of everything tagged "light". Only there while the feature is switched
/// on for this device, so nobody else is shown it.
@MainActor
enum DemoTags {
    static let dashboard = UUID(uuidString: "5A7E1A6E-0000-4000-8000-000000000021")!
    static let smart = "demo-tag-lights"

    static func install(indigo: IndigoStore, screens: ScreenStore, on: Bool) {
        guard indigo.isDemo, screens.isDemo else { return }
        let tags = TagStore.shared
        guard on else {
            if screens.screen(dashboard) != nil { screens.delete(dashboard) }
            if tags.smartDashboard(smart) != nil { tags.deleteSmart(smart) }
            return
        }
        if screens.screen(dashboard) == nil {
            var screen = ScreenDocument(name: "Tags", symbol: "tag")
            screen.id = dashboard
            func widget(_ tag: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, _ label: String? = nil,
                        except: [String] = []) -> ScreenWidget {
                var settings: [String: JSONValue] = ["tags": .array([.string(tag)])]
                if !except.isEmpty { settings["except"] = .array(except.map { .string($0) }) }
                return ScreenWidget(type: TagSelection.widgetType, x: x, y: y, w: w, h: h, label: label, settings: settings)
            }
            screen.widgets = [
                widget("light", 0, 0, 3, 2, "All Lights"),
                widget("light", 3, 0, 3, 2, "Indoor Lights", except: ["outdoor"]),
                widget("evening", 6, 0, 3, 2, "Evening"),
                widget("outdoor", 9, 0, 2, 1, "Outdoor"),
                widget("outdoor", 11, 0, 1, 1, "Outdoor"),
                widget("security", 9, 1, 3, 1, "Security"),
            ]
            screens.save(screen)
        }
        if tags.smartDashboard(smart) == nil {
            var board = SmartDashboard()
            board.id = smart
            board.name = "Lights"
            board.symbol = "lightbulb"
            board.rule.tags = [TagStore.indigoPrefix + "light"]
            tags.save(board)
        }
    }
}
