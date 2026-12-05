import XCTest
#if canImport(XCUIAutomation)
import XCUIAutomation   // Xcode 26 moved the XCUI* types into this module
#endif

// Second probe (2026-12-05): search sheet dragged up + focused search, the weather button, every button in the
// profile sheet and the weather sheet, and a full scroll of Maps Preferences + the Settings app's Maps page.
// Every step saves a screenshot + accessibility tree of whichever app is in front; nothing fails the run on a
// missing element, it is logged instead (probe.log).
final class MapsExploreTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    var step = 0
    lazy var outDir: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    // Map chrome that is not part of any sheet; never treated as a "button in the sheet".
    let chrome: Set<String> = ["userProfileButton", "WeatherStackView", "ModeButton3D", "SettingsButton.Explore",
                               "UserLocationButton", "LookAroundButton", "Dictate", "Card grabber", "MapsSearchTextField"]

    override func setUp() { super.setUp(); continueAfterFailure = true }

    func log(_ s: String) {
        print("PROBE: " + s)
        let f = outDir.appendingPathComponent("probe.log"), line = (s + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line); h.closeFile() } else { try? line.write(to: f) }
    }
    func front() -> XCUIApplication { settings.state == .runningForeground ? settings : maps }
    func clean(_ s: String) -> String { s.replacingOccurrences(of: "0x[0-9a-f]+", with: "", options: .regularExpression) }
    func slug(_ s: String) -> String { String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(28)) }

    func snap(_ name: String) {
        step += 1
        let app = front(), base = String(format: "%03d_%@", step, name), shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outDir.appendingPathComponent(base + ".png"))
        try? app.debugDescription.write(to: outDir.appendingPathComponent(base + "_tree.txt"), atomically: true, encoding: .utf8)
        let a = XCTAttachment(screenshot: shot); a.name = base; a.lifetime = .keepAlways; add(a)
        log("snap \(base) app=\(app == settings ? "Settings" : "Maps")")
    }
    func texts(_ tag: String) { for t in front().staticTexts.allElementsBoundByIndex where !t.label.isEmpty { log("[\(tag)] text '\(t.label)'") } }

    func dismissPrompts() {
        let labels = ["Continue", "Allow While Using App", "Allow Once", "Don’t Allow", "Don't Allow", "Not Now", "OK", "Later", "Dismiss"]
        for _ in 0..<6 {
            var tapped = false
            for l in labels { let b = maps.buttons[l]; if b.exists && b.isHittable { b.tap(); log("dismissed '\(l)'"); tapped = true; sleep(2) } }
            if !tapped { return }
        }
    }
    func relaunch() {
        settings.terminate(); maps.terminate(); sleep(1)
        maps.launch(); _ = maps.wait(for: .runningForeground, timeout: 30); sleep(7); dismissPrompts(); sleep(1)
    }
    /// Drags from 75% to 30% of the screen until the accessibility tree stops changing; snaps each new state.
    func scrollAll(_ name: String, max: Int = 8) {
        var last = clean(front().debugDescription)
        for k in 1...max {
            let app = front()
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30)))
            sleep(2)
            let now = clean(front().debugDescription)
            if now == last { log("\(name): end of scroll after \(k - 1) swipes"); return }
            last = now; snap("\(name)_scroll\(k)")
        }
    }
    func keyOf(_ e: XCUIElement) -> String { e.identifier.isEmpty ? e.label : e.identifier }
    func sheetButtons(before: Set<String>) -> [(String, String)] {
        var out: [(String, String)] = [], seen = Set<String>()
        for q in [maps.buttons, maps.cells] {
            for e in q.allElementsBoundByIndex where e.isHittable {
                let k = keyOf(e)
                if k.isEmpty || chrome.contains(k) || before.contains(k) || seen.contains(k) { continue }
                seen.insert(k); out.append((e.identifier, e.label))
            }
        }
        return out
    }
    func find(_ id: String, _ label: String) -> XCUIElement? {
        let p = id.isEmpty ? NSPredicate(format: "label == %@", label) : NSPredicate(format: "identifier == %@", id)
        for q in [maps.buttons, maps.cells] { let e = q.matching(p).firstMatch; if e.exists && e.isHittable { return e } }
        return nil
    }
    /// Opens a sheet with `open`, lists every new button/cell in it, then for each: reopen, tap, snap, scroll all.
    func exploreEveryButton(_ tag: String, open: () -> Bool) {
        relaunch()
        let before = Set((maps.buttons.allElementsBoundByIndex + maps.cells.allElementsBoundByIndex).map(keyOf))
        guard open() else { log("\(tag): could not open"); return }
        snap("\(tag)_open"); texts(tag); scrollAll("\(tag)_open", max: 4)
        let targets = Array(sheetButtons(before: before).prefix(14))
        log("\(tag): \(targets.count) buttons: " + targets.map { "\($0.0)|\($0.1)" }.joined(separator: " ; "))
        for (i, t) in targets.enumerated() {
            relaunch()
            guard open() else { log("\(tag): reopen failed"); continue }
            guard let e = find(t.0, t.1) else { log("\(tag): button not found again \(t.0)|\(t.1)"); continue }
            log("\(tag): tap #\(i) id='\(t.0)' label='\(t.1)'")
            e.tap(); sleep(4)
            let name = "\(tag)_btn\(i)_\(slug(t.1.isEmpty ? t.0 : t.1))"
            snap(name); texts(name); scrollAll(name, max: 6)
        }
    }

    func testExplore() throws {
        // 1. Search sheet: resting, dragged fully up, then the search field tapped (both from full and from resting).
        relaunch(); snap("search_resting")
        let grab = maps.buttons["Card grabber"]
        if grab.waitForExistence(timeout: 10) {
            grab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
            sleep(3); snap("search_dragged_up"); texts("search_dragged_up"); scrollAll("search_dragged_up", max: 6)
        } else { log("no Card grabber") }
        let field = maps.searchFields.firstMatch
        if field.waitForExistence(timeout: 5) { field.tap(); sleep(3); snap("search_focused_from_full"); texts("search_focused"); scrollAll("search_focused", max: 4) }
        relaunch()
        if maps.searchFields.firstMatch.waitForExistence(timeout: 5) { maps.searchFields.firstMatch.tap(); sleep(3); snap("search_focused_from_resting") }

        // 2. Weather button, then every button in the weather sheet.
        exploreEveryButton("weather") {
            let w = maps.buttons["WeatherStackView"]
            guard w.waitForExistence(timeout: 15) else { return false }
            w.tap(); sleep(5); return true
        }

        // 3. Every button in the profile sheet.
        exploreEveryButton("profile") {
            let p = maps.buttons["userProfileButton"]
            guard p.waitForExistence(timeout: 15) else { return false }
            p.tap(); sleep(4); return true
        }

        // 4. Preferences scrolled to the end, then "Maps Settings" (Settings app) scrolled to the end.
        relaunch()
        if maps.buttons["userProfileButton"].waitForExistence(timeout: 15) {
            maps.buttons["userProfileButton"].tap(); sleep(4)
            let pref = maps.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Preferences'")).firstMatch
            if pref.exists { pref.tap(); sleep(4); snap("prefs"); scrollAll("prefs", max: 8)
                let ms = maps.descendants(matching: .any).matching(NSPredicate(format: "label == 'Maps Settings'")).firstMatch
                if ms.exists && ms.isHittable { ms.tap(); sleep(6); snap("maps_settings"); texts("maps_settings"); scrollAll("maps_settings", max: 12) }
                else { log("Maps Settings link not hittable") }
            } else { log("Preferences row not found") }
        }
    }
}
