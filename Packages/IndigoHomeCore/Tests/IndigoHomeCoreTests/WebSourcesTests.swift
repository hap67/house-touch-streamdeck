import Foundation
import XCTest
@testable import IndigoHomeCore

/// The Web Page widget's sources: their addresses, how a choice is stored, and that nothing is lost on a device without
/// the choice. Without the network; the place is made up (40, -100).
final class WebSourcesTests: XCTestCase {
    private func source(_ id: String) throws -> WebSource { try XCTUnwrap(WebSource.all.first { $0.id == id }) }

    private func chosen(_ id: String, _ settings: [String: JSONValue] = [:]) throws -> ScreenWidget {
        var widget = ScreenWidget(type: "web")
        WebSource.choose(try source(id), for: &widget)
        widget.settings.merge(settings) { $1 }
        WebSource.refresh(&widget)
        return widget
    }

    private func url(_ widget: ScreenWidget) throws -> String {
        try XCTUnwrap(try XCTUnwrap(WebSource.of(widget)).url(widget, latitude: 40, longitude: -100)).absoluteString
    }

    /// What build 85, and a device with the feature off, makes of a Web Page: the address alone, filled in.
    private func elsewhere(_ widget: ScreenWidget) -> String {
        WebSource.fill(widget.string("address", default: ""), latitude: 40, longitude: -100)
    }

    // MARK: The table

    func testTheTable() throws {
        XCTAssertEqual(WebSource.all.map(\.id), ["nwsForecast", "windyForecast", "yr", "nwsRadar", "rainviewer", "windyMap"])
        XCTAssertEqual(WebSource.all.map(\.name), WebSource.all.map(\.name).sorted(), "by name: none comes first for being ours")
        for source in WebSource.all {
            let widget = try chosen(source.id)
            let address = source.template(widget)
            XCTAssertTrue(address.contains("{lat}") && address.contains("{lon}"), source.id)
            let url = try XCTUnwrap(source.url(widget, latitude: 40, longitude: -100))
            XCTAssertEqual(url.scheme, "https")
            XCTAssertFalse(url.absoluteString.contains("{") || url.absoluteString.contains("%7B"), source.id)
            XCTAssertTrue(["auto", "inline"].contains(source.shown))
            XCTAssertEqual(source.needs(widget) == nil, source.shown == "inline", source.id)
            XCTAssertFalse(source.about.isEmpty || source.symbol.isEmpty || source.title.isEmpty)
            XCTAssertNil(EmbedCode.problem(address, houseHosts: []), source.id)
        }
    }

    /// Exactly what the two Windy widgets asked for before there were sources (made with build 87's code).
    func testWindysAddressesAreUnchanged() throws {
        XCTAssertEqual(try url(ScreenWidget(type: "windy")), "https://embed.windy.com/embed2.html?lat=40.00&lon=-100.00&detailLat=40.00&detailLon=-100.00&zoom=7&level=surface&overlay=radar&product=radar&menu=&message=true&marker=true&calendar=now&pressure=&type=map&location=coordinates&detail=&metricWind=mph&metricTemp=%C2%B0F&radarRange=-1")
        XCTAssertEqual(try url(ScreenWidget(type: "windy", settings: ["overlay": .string("satellite"), "zoom": .number(4), "units": .string("metric")])), "https://embed.windy.com/embed2.html?lat=40.00&lon=-100.00&detailLat=40.00&detailLon=-100.00&zoom=4&level=surface&overlay=satellite&product=satellite&menu=&message=true&marker=true&calendar=now&pressure=&type=map&location=coordinates&detail=&metricWind=km/h&metricTemp=%C2%B0C&radarRange=-1")
        XCTAssertEqual(try url(ScreenWidget(type: "windy", settings: ["overlay": .string("wind"), "zoom": .number(11)])), "https://embed.windy.com/embed2.html?lat=40.00&lon=-100.00&detailLat=40.00&detailLon=-100.00&zoom=11&level=surface&overlay=wind&product=ecmwf&menu=&message=true&marker=true&calendar=now&pressure=&type=map&location=coordinates&detail=&metricWind=mph&metricTemp=%C2%B0F&radarRange=-1")
        XCTAssertEqual(try url(ScreenWidget(type: "windyForecast")), "https://embed.windy.com/embed2.html?type=forecast&location=coordinates&lat=40.00&lon=-100.00&detailLat=40.00&detailLon=-100.00&detail=true&zoom=8&metricWind=mph&metricTemp=%C2%B0F&metricRain=in")
        XCTAssertEqual(try url(ScreenWidget(type: "windyForecast", settings: ["units": .string("metric")])), "https://embed.windy.com/embed2.html?type=forecast&location=coordinates&lat=40.00&lon=-100.00&detailLat=40.00&detailLon=-100.00&detail=true&zoom=8&metricWind=km/h&metricTemp=%C2%B0C&metricRain=mm")
    }

    func testTheOthersAddresses() throws {
        XCTAssertEqual(try url(chosen("nwsForecast")), "https://forecast.weather.gov/MapClick.php?lat=40.00&lon=-100.00&unit=0&lg=english")
        XCTAssertEqual(try url(chosen("nwsForecast", ["units": .string("metric")])), "https://forecast.weather.gov/MapClick.php?lat=40.00&lon=-100.00&unit=1&lg=english")
        XCTAssertEqual(try url(chosen("nwsRadar")), "https://radar.weather.gov/location?lat=40.00&lon=-100.00")
        XCTAssertEqual(try url(chosen("rainviewer")), "https://www.rainviewer.com/map.html?loc=40.00,-100.00,6&oF=0&oAP=1&oC=1&oCS=1&c=1&o=83&sm=1&sn=1")
        XCTAssertTrue(try url(chosen("rainviewer", ["zoom": .number(40)])).contains("-100.00,9&"), "kept in range")
        XCTAssertEqual(try url(chosen("yr")), "https://www.yr.no/en/content/40.00,-100.00/table.html")
        XCTAssertEqual(try url(chosen("yr", ["days": .string("day"), "mode": .string("dark")])), "https://www.yr.no/en/content/40.00,-100.00/card.html?mode=dark")
    }

    /// No more than two decimals ever leave, whatever the place has.
    func testCoordinatesAreRounded() throws {
        for source in WebSource.all {
            let sent = try XCTUnwrap(source.url(ScreenWidget(type: source.type), latitude: 40.123456, longitude: -100.98765)).absoluteString
            XCTAssertTrue(sent.contains("40.12") && sent.contains("-100.99"), sent)
            XCTAssertFalse(sent.contains("40.123") || sent.contains("100.98"), sent)
        }
    }

    // MARK: Older apps, and devices with the feature off

    /// The other device shows the same page for every source but Windy's two, which are the widgets it always had.
    func testOtherDevicesShowTheSamePage() throws {
        for source in WebSource.all {
            let widget = try chosen(source.id)
            XCTAssertEqual(widget.type, source.type)
            if source.type == "web" {
                XCTAssertEqual(elsewhere(widget), try url(widget), source.id)
            } else {
                XCTAssertNil(widget.settings["address"])
                XCTAssertNil(widget.settings["source"])
            }
        }
    }

    /// Through a file, with another widget changed and saved there: it comes back exactly as it went.
    func testAChoiceSurvivesAnotherDevicesSave() throws {
        for source in WebSource.all {
            var screen = ScreenDocument(name: "Home")
            var widget = try chosen(source.id, ["where": .string("40.000, -100.000"), "whereName": .string("Lake"), "later": .object(["a": .bool(true)])])
            widget.label = "Weather"
            screen.widgets = [widget, ScreenWidget(type: "clock", x: 4)]
            var there = try XCTUnwrap(ScreenDocument(data: try screen.encoded()))
            there.widgets.removeLast()
            there.name = "Home 2"
            let back = try XCTUnwrap(ScreenDocument(data: try there.encoded()))
            XCTAssertEqual(back.widgets, [widget])
            XCTAssertEqual(WebSource.of(back.widgets[0])?.id, source.id)
        }
    }

    /// An address typed over a source's on such a device is what everybody sees from then on.
    func testAnAddressChangedElsewhereWins() throws {
        var widget = try chosen("yr")
        widget.settings["address"] = .string("https://example.com/mine")
        XCTAssertNil(WebSource.of(widget))
        let before = widget
        WebSource.refresh(&widget)
        XCTAssertEqual(widget, before, "nothing written over it")
        // A source of a newer build: its page, and its settings stay.
        widget.settings["source"] = .string("newer")
        widget.settings["sourceAddress"] = widget.settings["address"]
        let newer = widget
        XCTAssertNil(WebSource.of(widget))
        WebSource.refresh(&widget)
        XCTAssertEqual(widget, newer)
    }

    // MARK: Choosing

    func testASettingTakesTheAddressAlong() throws {
        var widget = try chosen("rainviewer")
        widget.settings["zoom"] = .number(8)
        WebSource.refresh(&widget)
        XCTAssertTrue(widget.string("address", default: "").contains("{lat},{lon},8&"))
        XCTAssertEqual(WebSource.of(widget)?.id, "rainviewer")
    }

    /// From every source to every other: place, name and how it is shown stay, the source's own settings stay only
    /// where they mean something, and the widget is what it would be if made new.
    func testEverySwitch() throws {
        for from in WebSource.all {
            for to in WebSource.all where to.id != from.id {
                var widget = try chosen(from.id, ["where": .string("40.000, -100.000"), "show": .string("popup"), "wifi": .bool(false),
                                                  "units": .string("metric"), "zoom": .number(10), "overlay": .string("wind"), "days": .string("day")])
                widget.label = "Weather"
                let id = widget.id
                WebSource.choose(to, for: &widget)
                XCTAssertEqual(WebSource.of(widget)?.id, to.id, "\(from.id) to \(to.id)")
                XCTAssertEqual(widget.type, to.type)
                XCTAssertEqual(widget.id, id)
                XCTAssertEqual(widget.label, "Weather")
                XCTAssertEqual(widget.string("where", default: ""), "40.000, -100.000")
                XCTAssertEqual(widget.string("show", default: ""), "popup")
                XCTAssertEqual(widget.bool("wifi", default: true), false)
                XCTAssertNil(widget.settings["typedAddress"])
                XCTAssertEqual(widget.settings["sourceAddress"], widget.settings["address"])
                XCTAssertFalse(try url(widget).contains(",10&"))
            }
        }
        var widget = try chosen("windyMap", ["units": .string("metric"), "zoom": .number(10)])
        WebSource.choose(try source("rainviewer"), for: &widget)
        XCTAssertNil(widget.settings["zoom"], "outside the other's range")
        WebSource.choose(try source("windyForecast"), for: &widget)
        XCTAssertNil(widget.settings["units"])
        widget.settings["units"] = .string("metric")
        WebSource.choose(try source("nwsForecast"), for: &widget)
        XCTAssertEqual(widget.string("units", default: ""), "metric")
    }

    func testATypedAddressComesBackWithOther() throws {
        var widget = ScreenWidget(type: "web", settings: ["address": .string("https://example.com/cam?x={lat}")])
        XCTAssertNil(WebSource.of(widget), "a Web Page from before is Other")
        let before = widget
        WebSource.choose(nil, for: &widget)
        XCTAssertEqual(widget, before)
        WebSource.choose(try source("windyMap"), for: &widget)
        WebSource.choose(try source("yr"), for: &widget)
        XCTAssertEqual(WebSource.of(widget)?.id, "yr")
        WebSource.choose(nil, for: &widget)
        XCTAssertEqual(widget, before)
    }

    func testOtherKindsAreLeftAlone() throws {
        var widget = ScreenWidget(type: "clock", settings: ["zoom": .number(1)])
        let before = widget
        WebSource.choose(try source("yr"), for: &widget)
        WebSource.refresh(&widget)
        XCTAssertEqual(widget, before)
        XCTAssertFalse(WebSource.applies(to: widget))
    }

    func testAnEmbedCodesSizeGoesWithItsAddress() throws {
        var widget = try chosen("yr")
        let code = try EmbedCode.read(#"<iframe src="https://example.com/a" width="650" height="450"></iframe>"#, houseHosts: []).get()
        WebSource.take(code, for: &widget)
        XCTAssertNil(WebSource.of(widget))
        XCTAssertEqual(widget.string("address", default: ""), "https://example.com/a")
        XCTAssertEqual(WebSource.embedSize(widget), CGSize(width: 650, height: 450))
        WebSource.setAddress("https://example.com/b", for: &widget)
        XCTAssertNil(WebSource.embedSize(widget))
    }

    /// The address field is several lines high, and a line break in an address is sent as %0A, which no site knows.
    func testAnAddressHasNoLineBreaks() {
        var widget = ScreenWidget(type: "web")
        for typed in ["https://example.com/a\n", "\r\n https://example.com/a\t", "https://exam\nple.com/\r\na", "https://example.com/\u{2028}a\u{2029}"] {
            WebSource.setAddress(typed, for: &widget)
            XCTAssertEqual(widget.string("address", default: ""), "https://example.com/a")
            XCTAssertEqual(WebSource.clean(typed), "https://example.com/a", "one saved before this")
        }
        XCTAssertEqual(WebSource.clean("https://example.com/a?b={lat}%20c"), "https://example.com/a?b={lat}%20c")
    }

    /// A page too large for its widget becomes a button, unless somebody chose how it is shown.
    func testACodesSizeMakesItAutomatic() throws {
        let sized = try EmbedCode.read(#"<iframe src="https://example.com/a" width="650" height="450"></iframe>"#, houseHosts: []).get()
        let plain = try EmbedCode.read(#"<iframe src="https://example.com/a"></iframe>"#, houseHosts: []).get()
        var widget = ScreenWidget(type: "web")
        XCTAssertFalse(WebSource.take(plain, for: &widget))
        XCTAssertNil(widget.settings["show"])
        XCTAssertTrue(WebSource.take(sized, for: &widget))
        XCTAssertEqual(widget.string("show", default: ""), "auto")
        for chosen in ["inline", "popup", "auto"] {
            var widget = ScreenWidget(type: "web", settings: ["show": .string(chosen)])
            XCTAssertFalse(WebSource.take(sized, for: &widget))
            XCTAssertEqual(widget.string("show", default: ""), chosen)
        }
        XCTAssertTrue(sized.words(automatic: true).hasSuffix("Shown is now Automatic: a button that opens the page while the widget is smaller than that."))
        XCTAssertFalse(sized.words(automatic: false).contains("Automatic"))
    }

    // MARK: What is sent, in words

    func testSentPlace() {
        XCTAssertEqual(SentPlace.words("x{lat}y{lon}", latitude: 40.126, longitude: -100, name: "Lake", from: .widget), "40.13, -100.00, from this widget\u{2019}s place, Lake.")
        XCTAssertEqual(SentPlace.words("{lat},{lon}", latitude: 40, longitude: -100, name: "", from: .device), "40.00, -100.00, from where this device was last found.")
        XCTAssertEqual(SentPlace.words("{lat}", latitude: 40, longitude: -100, name: "", from: .typed), "40.00, from the place typed for this device in Settings.")
        XCTAssertEqual(SentPlace.words("https://example.com", latitude: 40, longitude: -100, name: "Lake", from: .widget), SentPlace.none)
    }
}

/// Embed code somebody copied from a site, or was given to paste.
final class EmbedCodeTests: XCTestCase {
    private let house = ["indigo-mac.example.com", "10.0.0.5"]

    private func read(_ code: String) -> Result<EmbedCode, EmbedCode.Refusal> { EmbedCode.read(code, houseHosts: house) }

    private func refused(_ code: String, _ words: String, file: StaticString = #filePath, line: UInt = #line) {
        switch read(code) {
        case .success(let taken): XCTFail("took \(taken.address) from \(code)", file: file, line: line)
        case .failure(let refusal):
            XCTAssertTrue(refusal.words.contains(words), refusal.words, file: file, line: line)
        }
    }

    private func taken(_ code: String, _ address: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(try? read(code).get().address, address, file: file, line: line)
    }

    func testWhatSitesOffer() throws {
        let code = try read("""
            <iframe width="650" height="450" src="https://embed.windy.com/embed2.html?lat=40.0&amp;lon=-100.0&amp;zoom=5" frameborder="0"></iframe>
            """).get()
        XCTAssertEqual(code.address, "https://embed.windy.com/embed2.html?lat=40.0&lon=-100.0&zoom=5")
        XCTAssertEqual([code.width, code.height], [650, 450])
        XCTAssertEqual(code.words(automatic: false), "Taken from the code: the address, on embed.windy.com, and its size, 650 by 450 points. Nothing else in it is used.")
        XCTAssertEqual(try read("<iframe src='https://WWW.Example.com:8443/a?b=https://other.example'></iframe>").get().words(automatic: false),
                       "Taken from the code: the address, on www.example.com. Nothing else in it is used.")
        taken("<IFRAME SRC='HTTPS://www.rainviewer.com/map.html?loc=40.0,-100.0,6&oCS=1' style='height:50vh' allowfullscreen></IFRAME>",
              "https://www.rainviewer.com/map.html?loc=40.0,-100.0,6&oCS=1")
        taken("<div class=w><iframe src=https://example.com/a width=100% height=300px></iframe><a href='https://example.com'>by example</a></div>", "https://example.com/a")
        taken(#"<iframe src="https://example.com:8443/a?lat={lat}&lon={lon}"/>"#, "https://example.com:8443/a?lat={lat}&lon={lon}")
        taken("<iframe\n src = \"  https://example.com/a&#x3F;b&#61;1 \"\n></iframe>", "https://example.com/a?b=1")
        taken("<!-- <iframe src='http://bad'> --><iframe src='https://example.com/a'></iframe>", "https://example.com/a")
    }

    func testOnlyAWholeSizeInPointsIsTaken() throws {
        for size in ["width=100% height=400", "width=400", "width=0 height=0", "width=-5 height=5", "width=99999 height=5", "width=٣٠٠ height=300", "width='1e3' height=400"] {
            let code = try read("<iframe src=https://example.com/a \(size)></iframe>").get()
            XCTAssertNil(code.width, size)
            XCTAssertNil(code.height, size)
        }
    }

    func testScriptsAreNeverTaken() throws {
        refused("<div id=w></div><script src='https://example.com/widget.js'></script>", "works with a script")
        refused("<script>document.write('<iframe src=\"https://example.com/a\"></iframe>')</script>", "works with a script")
        let code = try read("<script>alert(1)</script><iframe src='https://example.com/a' onload='alert(1)'></iframe><script src=//x.example></script>").get()
        XCTAssertEqual(code.address, "https://example.com/a")
        XCTAssertTrue(code.words(automatic: false).contains("also not its 2 scripts"), code.words(automatic: false))
    }

    func testOtherSchemes() {
        for address in ["javascript:alert(1)", "JaVaScRiPt:alert(1)", "java\nscript:alert(1)", "&#106;avascript:alert(1)", "java&Tab;script:alert(1)",
                        "data:text/html,<script>alert(1)</script>", "data:text/html;base64,PHNjcmlwdD4=", "file:///etc/passwd", "blob:https://example.com/1",
                        "about:blank", "ftp://example.com/a", "//example.com/a", "/a", "", "https:example.com", "https:/example.com", "view-source:https://example.com"] {
            refused("<iframe src=\"\(address)\"></iframe>", "doesn\u{2019}t start with https://")
        }
        refused("<iframe src='http://example.com/a'></iframe>", "isn\u{2019}t encrypted")
        refused("<iframe src='HTTP://example.com/a'></iframe>", "isn\u{2019}t encrypted")
    }

    func testNamesPasswordsAndOddCharacters() {
        refused("<iframe src='https://user:secret@example.com/a'></iframe>", "name or password")
        refused("<iframe src='https://example.com@evil.example/a'></iframe>", "name or password")
        refused("<iframe src='https://example.com&#64;evil.example/a'></iframe>", "name or password")
        for address in ["https://example.com\\@evil.example/", "https://exa mple.com/", "https://example.com/\u{200B}a", "https://ex\u{0430}mple.com/",
                        "https://example.com%2eevil.example/", "https://example\u{3002}com/", "https:///example.com/", "https://", "https://example.com:0/",
                        "https://example.com:port/", "https://example.com:1:2/", "https://example.com:99999/", "https://exa..mple.com/", "https://.example.com/",
                        "https://{lat}.example.com/", "https://example.com/&#0;a", "https://example.com/&#10;a", "https://example.com/a&#x202e;b", "https://example.com/&quot;x"] {
            refused("<iframe src=\"\(address)\"></iframe>", "characters that don\u{2019}t belong")
        }
    }

    /// No form of a number a browser would read as a network address, and no name of a home network.
    func testHomeNetworks() {
        for host in ["10.0.0.9", "192.168.1.1:8176", "127.0.0.1", "127.1", "2130706433", "0x7f000001", "0x7f.1", "0177.0.0.1", "1.2.3.4", "[::1]", "[fe80::1]:8176",
                     "localhost", "indigo", "indigo.local", "indigo.local.", "nas.lan", "router.home.arpa", "x.localhost", "camera.internal",
                     "nas.intra", "nas.homenet", "nas.localnet", "nas.workgroup", "nas.domain", "nas.test", "nas.onion", "fritz.box", "nas.fritz.box.",
                     "localtest.me", "a.LocalTest.me", "10.0.0.9.nip.io", "app-10-0-0-9.sslip.io", "nip.io", "10.0.0.9.xip.io", "lvh.me"] {
            refused("<iframe src='https://\(host)/a'></iframe>", "home network")
        }
        for host in ["notnip.io", "box.example.com", "my-fritz.box", "test.example.com"] {
            taken("<iframe src='https://\(host)/a'></iframe>", "https://\(host)/a")
        }
    }

    func testTheHousesOwnHosts() {
        for host in ["indigo-mac.example.com", "INDIGO-MAC.example.com", "indigo-mac.example.com.", "indigo-mac.example.com:8176", "indigo-mac.example.com:443",
                     "10.0.0.5:8176", "myhouse.indigodomo.net", "indigodomo.net", "other.IndigoDomo.net."] {
            refused("<iframe src='https://\(host)/v2/api'></iframe>", "Indigo Mac")
        }
        taken("<iframe src='https://notindigodomo.net/a'></iframe>", "https://notindigodomo.net/a")
        taken("<iframe src='https://www.indigo-mac.example.com.evil.example/a'></iframe>", "https://www.indigo-mac.example.com.evil.example/a")
    }

    func testExactlyOneIframeWithOneAddress() {
        refused("", "Paste the site")
        refused("  \n ", "Paste the site")
        refused("https://example.com/a", "no iframe")
        refused("<a href='https://example.com'>a</a>", "no iframe")
        refused("<p title=\"<iframe src='https://example.com/a'></iframe>\">", "no iframe")
        refused("<textarea><iframe src='https://example.com/a'></iframe></textarea>", "no iframe")
        for element in ["noembed", "noscript", "noframes", "template", "title", "style", "xmp"] {
            refused("<\(element)><iframe src='https://example.com/a'></iframe></\(element)>", "no iframe")
        }
        refused("<!-- <iframe src='https://example.com/a'></iframe> -->", "no iframe")
        refused("<iframes src='https://example.com/a'></iframes>", "no iframe")
        refused("<iframe src='https://example.com/a'></iframe><iframe src='https://example.com/b'></iframe>", "2 iframes")
        refused("<iframe src='https://example.com/a'><iframe src='https://example.com/b'></iframe></iframe>", "2 iframes")
        refused("<iframe></iframe>", "no address")
        refused("<iframe data-src='https://example.com/a'></iframe>", "no address")
        refused("<iframe src='https://example.com/a' src='https://example.com/b'></iframe>", "more than one address")
        refused("<iframe srcdoc='<script>alert(1)</script>' src='https://example.com/a'></iframe>", "a page of its own")
    }

    func testCutOffAndHuge() {
        refused("<iframe src='https://example.com/a", "cut off")
        refused("<iframe src='https://example.com/a'", "cut off")
        refused("<iframe src", "cut off")
        refused("<iframe src=", "cut off")
        refused("<!-- <iframe src='https://example.com/a'></iframe>", "cut off")
        refused("<iframe src='https://example.com/\(String(repeating: "a", count: 3000))'></iframe>", "too long")
        refused(String(repeating: "<", count: 20_001), "too long for an embed code")
        refused(String(repeating: "<", count: 20_000), "no iframe")
        refused(String(repeating: "<script>", count: 2_500), "script")
    }

    /// Whatever is pasted, what comes out is an https address of a name with a dot in it, and the same host to the
    /// system's own reader of addresses.
    func testScrambledCode() {
        let pieces = ["<", ">", "\"", "'", "=", " ", "/", "iframe", "src", "script", "</", "<!--", "-->", "https://", "example.com", "@", ":", "\\", "&#", ";", "&amp;",
                      "javascript:", "10.0.0.5", "\n", "\t", "\0", "é", "{lat}", "#", "?", "%40", "[", "]", ".", "srcdoc"]
        var random = Seeded(state: 7)
        for _ in 0..<20_000 {
            let inner = (0..<Int.random(in: 0...6, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            let outer = (0..<Int.random(in: 0...3, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            guard case .success(let code) = read("\(outer)<iframe src=\"https://example.com\(inner)\"></iframe>") else { continue }
            let url = URL(string: WebSource.fill(code.address, latitude: 0, longitude: 0))
            XCTAssertEqual(url?.scheme, "https", code.address)
            XCTAssertNil(url?.user, code.address)
            XCTAssertTrue(url?.host()?.contains(".") == true && url?.host() != "10.0.0.5", code.address)
        }
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }
}
