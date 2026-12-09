import XCTest
#if canImport(XCUIAutomation)
import XCUIAutomation   // Xcode 26 moved the XCUI* types into this module
#endif

// Full exploration of the stock iOS Maps app in the Simulator (plan approved 2026-12-05, RUN_PLAN.md):
//   A search sheet (resting / dragged up / focused / typing / cancel)   B weather + every button in its sheet
//   C profile sheet, every button, one level deeper                     D Preferences + Settings app Maps page + sub-pages
//   E map buttons (3D, map modes, location, Look Around)                F place cards: restaurant, landmark, airport, park
//   G per place: slow small-step scroll (header blur over content), photo tap animation, Directions at every sheet height
// Every rest state: lossless full-res PNG (shadows) + accessibility tree. Pauses around taps give clean video segments
// for frame-by-frame review (animations, bounce/overshoot). Nothing fails on a missing element; it is logged (probe.log).
final class MapsExploreTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    var step = 0
    lazy var tag: String = ProcessInfo.processInfo.environment["RUN_TAG"] ?? "run"
    lazy var outDir: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    // Map chrome that is not part of any sheet; never treated as "a button in the sheet".
    let chrome: Set<String> = ["userProfileButton", "WeatherStackView", "ModeButton3D", "SettingsButton.Explore",
                               "UserLocationButton", "LookAroundButton", "Dictate", "Card grabber", "MapsSearchTextField"]

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        // System alerts (e.g. "Allow widgets from Maps to use your location?") are answered "Don't Allow".
        addUIInterruptionMonitor(withDescription: "system alerts") { alert in
            for l in ["Don’t Allow", "Don't Allow", "Not Now", "OK"] {
                let b = alert.buttons[l]
                if b.exists { b.tap(); return true }
            }
            return false
        }
    }

    // MARK: helpers
    func log(_ s: String) {
        print("PROBE: " + s)
        let f = outDir.appendingPathComponent("probe.log"), line = ("[\(tag)] " + s + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line); h.closeFile() } else { try? line.write(to: f) }
    }
    func front() -> XCUIApplication { settings.state == .runningForeground ? settings : maps }
    func clean(_ s: String) -> String { s.replacingOccurrences(of: "0x[0-9a-f]+", with: "", options: .regularExpression) }
    func slug(_ s: String) -> String { String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(28)) }
    func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }

    func snap(_ name: String) {
        step += 1
        let app = front(), base = String(format: "%03d_%@", step, name), shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outDir.appendingPathComponent(base + ".png"))
        try? app.debugDescription.write(to: outDir.appendingPathComponent(base + "_tree.txt"), atomically: true, encoding: .utf8)
        let a = XCTAttachment(screenshot: shot); a.name = base; a.lifetime = .keepAlways; add(a)
        log("snap \(base) app=\(app == settings ? "Settings" : "Maps")")
    }
    func texts(_ name: String) { for t in front().staticTexts.allElementsBoundByIndex where !t.label.isEmpty { log("[\(name)] text '\(t.label)'") } }

    func dismissPrompts() {
        let labels = ["Continue", "Allow While Using App", "Allow Once", "Don’t Allow", "Don't Allow", "Not Now", "OK", "Later", "Dismiss"]
        for _ in 0..<6 {
            var tapped = false
            for l in labels { let b = maps.buttons[l]; if visible(b) { tapCenter(b); log("dismissed '\(l)'"); tapped = true; pause(2) } }
            if !tapped { break }
        }
        // Harmless touch on the status bar so a pending system alert reaches the interruption monitor.
        maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.015)).tap(); pause(1)
    }
    func relaunch() {
        settings.terminate(); maps.terminate(); pause(1)
        maps.launch(); _ = maps.wait(for: .runningForeground, timeout: 30); pause(7); dismissPrompts(); pause(1)
    }
    /// Drags 75% -> 30% of the screen until the accessibility tree stops changing; snaps each new state.
    func scrollAll(_ name: String, max: Int = 8) {
        var last = clean(front().debugDescription)
        for k in 1...max {
            let app = front()
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30)))
            pause(2.5)
            let now = clean(front().debugDescription)
            if now == last { log("\(name): end of scroll after \(k - 1) swipes"); return }
            last = now; snap("\(name)_scroll\(k)")
        }
    }
    /// Small slow drags (10% of the screen) so the pinned header is captured over photos, text and boxes.
    func slowScroll(_ name: String, steps: Int = 14) {
        for k in 1...steps {
            maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
                .press(forDuration: 0.3, thenDragTo: maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60)),
                       withVelocity: .slow, thenHoldForDuration: 0.4)
            pause(1.5); snap("\(name)_slow\(k)")
        }
    }
    /// On-screen check from the frame only: isHittable can fail the whole test ("Activation point invalid").
    func visible(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        let f = e.frame, w = maps.frame
        return !f.isEmpty && f.width > 1 && f.height > 1 && w.intersects(f)
    }
    func tapCenter(_ e: XCUIElement) {
        let f = e.frame
        maps.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
    }
    func keyOf(_ e: XCUIElement) -> String { e.identifier + "|" + e.label }
    func newButtons(_ app: XCUIApplication, before: Set<String>) -> [(String, String)] {
        var out: [(String, String)] = [], seen = Set<String>()
        for q in [app.buttons, app.cells] {
            for e in q.allElementsBoundByIndex where e.exists && !e.frame.isEmpty && e.frame.width > 1 {
                let k = keyOf(e)
                if (e.identifier.isEmpty && e.label.isEmpty) || chrome.contains(e.identifier) || before.contains(k) || seen.contains(k) { continue }
                seen.insert(k); out.append((e.identifier, e.label))
            }
        }
        return out
    }
    func allKeys(_ app: XCUIApplication) -> Set<String> {
        Set((app.buttons.allElementsBoundByIndex + app.cells.allElementsBoundByIndex).map(keyOf))
    }
    func find(_ app: XCUIApplication, _ id: String, _ label: String) -> XCUIElement? {
        let p = id.isEmpty ? NSPredicate(format: "label == %@", label) : NSPredicate(format: "identifier == %@ AND label == %@", id, label)
        for q in [app.buttons, app.cells] { let e = q.matching(p).firstMatch; if e.exists && !e.frame.isEmpty { return e } }
        return nil
    }
    /// Opens a sheet with `open`, lists every new button in it, then for each: reopen, tap, snap, scroll to the end.
    /// depth 2 also taps every new button on each screen reached (reopening the whole path each time).
    func exploreEveryButton(_ name: String, depth: Int = 1, cap: Int = 14, open: () -> Bool) {
        relaunch()
        let before = allKeys(maps)
        guard open() else { log("\(name): could not open"); return }
        pause(2); snap("\(name)_open"); texts(name); scrollAll("\(name)_open", max: 4)
        let targets = Array(newButtons(maps, before: before).prefix(cap))
        log("\(name): \(targets.count) buttons: " + targets.map { "\($0.0)|\($0.1)" }.joined(separator: " ; "))
        for (i, t) in targets.enumerated() {
            relaunch()
            guard open() else { log("\(name): reopen failed"); continue }
            guard let e = find(maps, t.0, t.1) else { log("\(name): button not found again \(t.0)|\(t.1)"); continue }
            let inner = allKeys(maps)
            log("\(name): tap #\(i) id='\(t.0)' label='\(t.1)'")
            tapCenter(e); pause(4)
            let sub = "\(name)_b\(i)_\(slug(t.1.isEmpty ? t.0 : t.1))"
            snap(sub); texts(sub); scrollAll(sub, max: 6)
            guard depth > 1 else { continue }
            if front() == settings { log("\(sub): opened the Settings app; level-2 skipped"); continue }
            let level2 = Array(newButtons(front(), before: inner).prefix(5))
            log("\(sub): level-2 \(level2.count) buttons: " + level2.map { "\($0.0)|\($0.1)" }.joined(separator: " ; "))
            for (j, u) in level2.enumerated() {
                relaunch()
                guard open(), let e1 = find(maps, t.0, t.1) else { continue }
                tapCenter(e1); pause(4)
                guard let e2 = find(front(), u.0, u.1) else { log("\(sub): level-2 not found \(u.0)|\(u.1)"); continue }
                tapCenter(e2); pause(4)
                let sub2 = "\(sub)_c\(j)_\(slug(u.1.isEmpty ? u.0 : u.1))"
                snap(sub2); texts(sub2); scrollAll(sub2, max: 4)
            }
        }
    }
    func openProfile() -> Bool {
        let p = maps.buttons["userProfileButton"]; guard p.waitForExistence(timeout: 15) else { return false }
        p.tap(); pause(4); return true
    }
    func waitCard(_ t: Double) -> Bool { maps.buttons["CardButtonTypeClose"].waitForExistence(timeout: t) }
    func openPlace(_ q: String, _ ll: String) -> Bool {
        relaunch()
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        XCUIDevice.shared.system.open(URL(string: "maps://?q=\(enc)&sll=\(ll)")!)
        _ = maps.wait(for: .runningForeground, timeout: 20)
        for _ in 0..<3 { dismissPrompts(); if waitCard(10) { break } }
        if !waitCard(2) { let c = maps.cells.firstMatch; if c.exists && c.isHittable { c.tap(); pause(4) } }
        let ok = waitCard(10); log("openPlace '\(q)' card=\(ok)"); pause(3); return ok
    }
    func dragGrabber(toY y: Double, _ name: String) {
        let g = maps.buttons["Card grabber"]
        guard g.exists else { log("\(name): no Card grabber"); return }
        g.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)))
        pause(3); log("\(name): grabber value='\(g.value as? String ?? "")'"); snap(name)
    }

    // MARK: A. search sheet
    func testA_Search() {
        relaunch(); snap("A_search_resting"); texts("A_search_resting")
        dragGrabber(toY: 0.05, "A_search_dragged_up"); texts("A_search_dragged_up"); scrollAll("A_search_dragged_up", max: 6)
        let field = maps.searchFields.firstMatch
        if field.waitForExistence(timeout: 5) { field.tap(); pause(3); snap("A_search_focused_from_full"); texts("A_focused"); scrollAll("A_focused", max: 4) }
        relaunch()
        let f2 = maps.searchFields.firstMatch
        guard f2.waitForExistence(timeout: 5) else { log("A: no search field"); return }
        f2.tap(); pause(3); snap("A_search_focused_from_resting")
        guard maps.keyboards.firstMatch.waitForExistence(timeout: 6) else { log("A: no on-screen keyboard after tapping the field; typing skipped"); return }
        snap("A_keyboard_up")
        f2.typeText("cof"); pause(1); snap("A_typing_cof_1s"); pause(3); snap("A_typing_cof_4s"); texts("A_typing")
        if let c = [maps.buttons["Cancel"], maps.buttons["Close"]].first(where: { visible($0) }) {
            tapCenter(c); pause(3); snap("A_after_cancel")
        } else { log("A: no Cancel/Close button") }
    }

    // MARK: B. weather
    func testB_Weather() {
        exploreEveryButton("B_weather") {
            let w = maps.buttons["WeatherStackView"]
            guard w.waitForExistence(timeout: 15) else { return false }
            w.tap(); pause(5); return true
        }
    }

    // MARK: C. profile sheet, one level deeper
    func testC_Profile() { exploreEveryButton("C_profile", depth: 2) { openProfile() } }

    // MARK: D. Preferences + Settings app Maps page + every sub-page
    func testD_Settings() {
        relaunch()
        guard openProfile() else { log("D: no profile button"); return }
        let pref = maps.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Preferences'")).firstMatch
        guard pref.exists else { log("D: Preferences row not found"); return }
        pref.tap(); pause(4); snap("D_prefs"); scrollAll("D_prefs", max: 8)
        let ms = maps.descendants(matching: .any).matching(NSPredicate(format: "label == 'Maps Settings'")).firstMatch
        guard ms.exists && ms.isHittable else { log("D: Maps Settings link not hittable"); return }
        ms.tap(); pause(6)
        guard settings.wait(for: .runningForeground, timeout: 10) else { log("D: Settings app did not open"); return }
        snap("D_maps_settings"); texts("D_maps_settings")
        var rows: [String] = [], seen = Set<String>()
        for _ in 0..<6 {
            for c in settings.cells.allElementsBoundByIndex where c.isHittable && !c.label.isEmpty && !seen.contains(c.label) {
                seen.insert(c.label); rows.append(c.label)
            }
            settings.swipeUp(); pause(2)
        }
        log("D: Settings rows: " + rows.joined(separator: " ; "))
        settings.terminate(); settings.activate(); pause(3)
        scrollAll("D_maps_settings", max: 12)
        for (i, r) in rows.prefix(16).enumerated() {
            let c = settings.cells.matching(NSPredicate(format: "label == %@", r)).firstMatch
            if !c.exists { for _ in 0..<4 where !c.exists { settings.swipeUp(); pause(1) } }
            guard c.exists && c.isHittable else { log("D: row not reachable '\(r)'"); continue }
            c.tap(); pause(3)
            let name = "D_settings_r\(i)_\(slug(r))"
            snap(name); texts(name); scrollAll(name, max: 4)
            let back = settings.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap(); pause(2) }
            for _ in 0..<6 { settings.swipeDown(); pause(0.5) }
        }
    }

    // MARK: E. map buttons
    func testE_MapButtons() {
        relaunch(); snap("E_start")
        for prefix in ["ModeButton", "UserLocationButton"] {
            let q = maps.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            guard q.firstMatch.waitForExistence(timeout: 10), visible(q.firstMatch) else { log("E: \(prefix) not visible"); continue }
            log("E: tap \(q.firstMatch.identifier)"); tapCenter(q.firstMatch); pause(5); snap("E_\(prefix)_on")
            guard q.firstMatch.waitForExistence(timeout: 5) else { log("E: \(prefix) gone after tap"); continue }
            log("E: tap again \(q.firstMatch.identifier)"); tapCenter(q.firstMatch); pause(4); snap("E_\(prefix)_again")
        }
        exploreEveryButton("E_mapmodes") {
            let b = maps.buttons["SettingsButton.Explore"]; guard b.waitForExistence(timeout: 15) else { return false }
            b.tap(); pause(4); return true
        }
        relaunch()
        let la = maps.buttons["LookAroundButton"]
        if la.waitForExistence(timeout: 10) && visible(la) {
            tapCenter(la); pause(3); snap("E_lookaround_3s"); pause(5); snap("E_lookaround_8s"); texts("E_lookaround")
            if let c = [maps.buttons["Close"], maps.buttons["Done"]].first(where: { visible($0) }) { tapCenter(c); pause(3); snap("E_lookaround_closed") }
        } else { log("E: LookAroundButton not hittable") }
    }

    // MARK: F + G. place cards
    func placeDeepDive(_ key: String, _ q: String, _ ll: String) {
        // card, opened fully, slow scroll (header blur), then fast scroll to the end
        guard openPlace(q, ll) else { snap("F_\(key)_nocard"); return }
        snap("F_\(key)_card"); texts("F_\(key)")
        dragGrabber(toY: 0.05, "F_\(key)_full")
        slowScroll("G_\(key)_header")
        scrollAll("F_\(key)_rest", max: 10)
        // photo tap animation
        if openPlace(q, ll) {
            let p = maps.buttons.matching(identifier: "PhotoTile").firstMatch
            if p.waitForExistence(timeout: 10) && p.isHittable {
                p.tap(); pause(0.4); snap("G_\(key)_photo_0_4s"); pause(3); snap("G_\(key)_photo_open"); texts("G_\(key)_photo")
                maps.swipeLeft(); pause(2); snap("G_\(key)_photo_next")
                if let c = [maps.buttons["Close"], maps.buttons["Done"], maps.buttons["CardButtonTypeClose"]].first(where: { $0.exists && $0.isHittable }) {
                    c.tap(); pause(0.4); snap("G_\(key)_photo_closing"); pause(3); snap("G_\(key)_photo_closed")
                } else { maps.swipeDown(); pause(3); snap("G_\(key)_photo_swiped_down") }
            } else { log("G \(key): no PhotoTile") }
        }
        // Directions at every sheet height
        if openPlace(q, ll) {
            let d = maps.buttons["ActionRowItemTypeDirections"]
            if d.waitForExistence(timeout: 10) {
                log("G \(key): Directions label='\(d.label)'")
                d.tap(); pause(7); snap("G_\(key)_dir_open"); texts("G_\(key)_dir")
                dragGrabber(toY: 0.95, "G_\(key)_dir_small")
                dragGrabber(toY: 0.55, "G_\(key)_dir_medium")
                dragGrabber(toY: 0.05, "G_\(key)_dir_full"); scrollAll("G_\(key)_dir_full", max: 6)
            } else { log("G \(key): no Directions button") }
        }
    }
    func testF_Places() {
        placeDeepDive("tartine", "Tartine Bakery", "37.7614,-122.4241")
        placeDeepDive("ggbridge", "Golden Gate Bridge", "37.8199,-122.4783")
        placeDeepDive("sfo", "San Francisco International Airport", "37.6213,-122.3790")
        placeDeepDive("ggpark", "Golden Gate Park", "37.7694,-122.4862")
    }

    // MARK: H. selected-address building look (user 2026-12-08: Google tints the selected building; does iOS?)
    // Per place: card at rest, card lowered (map visible), 3D on, pinch in; plus two addresses of one building
    // (Empire State: 350 5th Ave / 20 W 34th St) and a business inside it, to see if each gets its own footprint.
    func testH_BuildingHighlight() {
        let places = [("gates", "1024 Gates Ave, Brooklyn, NY 11221", "40.6892,-73.9226"),
                      ("esb350", "350 5th Ave, New York, NY 10118", "40.7484,-73.9857"),
                      ("esb20w34", "20 W 34th St, New York, NY 10001", "40.7484,-73.9857"),
                      ("starbucks_reserve_esb", "Starbucks Reserve 350 5th Ave", "40.7484,-73.9857")]
        for (key, q, ll) in places {
            guard openPlace(q, ll) else { snap("H_\(key)_nocard"); continue }
            snap("H_\(key)_card"); texts("H_\(key)")
            dragGrabber(toY: 0.9, "H_\(key)_card_low")
            let m = maps.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ModeButton")).firstMatch
            if m.waitForExistence(timeout: 8) && visible(m) {
                log("H \(key): tap \(m.identifier)"); tapCenter(m); pause(8); snap("H_\(key)_3d")
                maps.pinch(withScale: 2.0, velocity: 1.0); pause(6); snap("H_\(key)_3d_zoomed")
            } else { log("H \(key): ModeButton not visible") }
        }
    }
}
