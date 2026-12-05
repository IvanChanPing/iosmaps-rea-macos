import XCTest
#if canImport(XCUIAutomation)
import XCUIAutomation   // Xcode 26 moved the XCUI* types into this module
#endif

// Drives the stock Apple Maps app (com.apple.Maps) inside the iOS Simulator and saves, for every step,
// a screenshot + the full accessibility tree, so the UI can be compared with our Android port.
final class MapsProbeTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    var step = 0
    lazy var outDir: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    func log(_ s: String) {
        print("PROBE: " + s)
        let f = outDir.appendingPathComponent("probe.log")
        let line = (s + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line); h.closeFile() }
        else { try? line.write(to: f) }
    }

    func snap(_ name: String) {
        step += 1
        let base = String(format: "%02d_%@", step, name)
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outDir.appendingPathComponent(base + ".png"))
        try? maps.debugDescription.write(to: outDir.appendingPathComponent(base + "_tree.txt"), atomically: true, encoding: .utf8)
        let a = XCTAttachment(screenshot: shot); a.name = base; a.lifetime = .keepAlways; add(a)
        log("snap \(base)")
    }

    func dumpButtons(_ tag: String) {
        for b in maps.buttons.allElementsBoundByIndex {
            log("[\(tag)] button label='\(b.label)' id='\(b.identifier)' frame=\(b.frame)")
        }
    }

    func dismissPrompts() {
        let labels = ["Continue", "Allow While Using App", "Allow Once", "Not Now", "OK", "Later", "Dismiss"]
        for _ in 0..<6 {
            var tapped = false
            for l in labels {
                let b = maps.buttons[l]
                if b.exists && b.isHittable { b.tap(); log("dismissed '\(l)'"); tapped = true; sleep(2) }
            }
            if !tapped { return }
        }
    }

    func firstMatch(_ keys: [String], in query: XCUIElementQuery) -> XCUIElement? {
        for e in query.allElementsBoundByIndex {
            let hay = (e.label + " " + e.identifier).lowercased()
            if keys.contains(where: { hay.contains($0) }) && e.isHittable { return e }
        }
        return nil
    }

    func swipeSheetUp(_ name: String) {
        let start = maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
        let end = maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        start.press(forDuration: 0.1, thenDragTo: end)
        sleep(3); snap(name)
    }

    func testProfileAndPlaceCard() throws {
        maps.launch()
        XCTAssertTrue(maps.wait(for: .runningForeground, timeout: 60), "Maps did not start")
        sleep(10)
        snap("launch")
        dismissPrompts()
        sleep(3)
        snap("main")
        dumpButtons("main")

        // --- Profile / account button -> settings sheet ---
        let profileKeys = ["account", "profile", "avatar", "sign in", "user"]
        if let p = firstMatch(profileKeys, in: maps.buttons) ?? firstMatch(profileKeys, in: maps.images) {
            log("tapping profile element label='\(p.label)' id='\(p.identifier)' frame=\(p.frame)")
            p.tap(); sleep(4)
            snap("profile_sheet")
            dumpButtons("profile")
            for t in maps.staticTexts.allElementsBoundByIndex { log("[profile] text '\(t.label)'") }
            swipeSheetUp("profile_sheet_scrolled")
            if let pref = firstMatch(["preferences", "settings"], in: maps.buttons)
                ?? firstMatch(["preferences", "settings"], in: maps.cells)
                ?? firstMatch(["preferences", "settings"], in: maps.staticTexts) {
                log("tapping '\(pref.label)'")
                pref.tap(); sleep(4)
                snap("preferences")
                for t in maps.staticTexts.allElementsBoundByIndex { log("[preferences] text '\(t.label)'") }
                swipeSheetUp("preferences_scrolled")
                swipeSheetUp("preferences_scrolled2")
            } else { log("no Preferences/Settings entry found in profile sheet") }
        } else {
            log("NO profile button matched \(profileKeys)")
        }

        // --- Place cards ---
        let places = [
            ("tartine", "maps://?q=Tartine%20Bakery&sll=37.7614,-122.4241"),
            ("ggbridge", "maps://?q=Golden%20Gate%20Bridge&sll=37.8199,-122.4783"),
        ]
        for (name, url) in places {
            maps.terminate(); sleep(2)
            XCUIDevice.shared.system.open(URL(string: url)!)
            XCTAssertTrue(maps.wait(for: .runningForeground, timeout: 30))
            sleep(10); dismissPrompts()
            snap("place_\(name)_card")
            for t in maps.staticTexts.allElementsBoundByIndex { log("[place_\(name)] text '\(t.label)'") }
            dumpButtons("place_\(name)")
            swipeSheetUp("place_\(name)_expanded")
            swipeSheetUp("place_\(name)_expanded2")
            swipeSheetUp("place_\(name)_expanded3")
        }
    }
}
