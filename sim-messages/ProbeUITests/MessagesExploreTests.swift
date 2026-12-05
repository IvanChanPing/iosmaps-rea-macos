import XCTest
#if canImport(XCUIAutomation)
import XCUIAutomation   // Xcode 26 moved the XCUI* types into this module
#endif

// Full exploration of the stock iOS Messages app (com.apple.MobileSMS) in the Simulator, for a 1:1 rebuild.
//   A conversation list, scroll, pull-down search, typing, cancel
//   B new message: compose sheet, To field, contact pick, typing, 4 sends (short / short / big emoji / long),
//     long-press bubble menu + every item in it, swipe-left timestamps
//   C every button in the conversation screen, one level deeper
//   D every button on the list screen, one level deeper
//   E list row: swipe left / right, long-press menu + every item
//   F Settings app > Messages page + every row
// Every rest state: lossless PNG + accessibility tree (element frames). Short extra snaps right after taps catch
// animations mid-flight; the job also records the whole run as video for frame-by-frame review. Log lines carry
// epoch times so snaps line up with the video. Nothing fails on a missing element; it is logged (probe.log).
// Destructive items (Delete, Block, Report, ...) are never tapped.
final class MessagesExploreTests: XCTestCase {
    let msgs = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    var step = 0
    lazy var tag: String = ProcessInfo.processInfo.environment["RUN_TAG"] ?? "run"
    lazy var outDir: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    let deny = ["delete", "block", "report", "remove", "erase", "sign out", "leave"]

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        addUIInterruptionMonitor(withDescription: "system alerts") { alert in
            for l in ["Don’t Allow", "Don't Allow", "Not Now", "OK", "Continue"] {
                let b = alert.buttons[l]
                if b.exists { b.tap(); return true }
            }
            return false
        }
    }

    // MARK: helpers
    func log(_ s: String) {
        let t = String(format: "%.3f", Date().timeIntervalSince1970)
        print("PROBE: " + s)
        let f = outDir.appendingPathComponent("probe.log"), line = ("[\(tag)] \(t) " + s + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line); h.closeFile() } else { try? line.write(to: f) }
    }
    func front() -> XCUIApplication { settings.state == .runningForeground ? settings : msgs }
    func clean(_ s: String) -> String { s.replacingOccurrences(of: "0x[0-9a-f]+", with: "", options: .regularExpression) }
    func slug(_ s: String) -> String { String(s.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }.prefix(28)) }
    func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }
    func at(_ app: XCUIApplication, _ x: Double, _ y: Double) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    func snap(_ name: String) {
        step += 1
        let app = front(), base = String(format: "%03d_%@", step, name), shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outDir.appendingPathComponent(base + ".png"))
        try? app.debugDescription.write(to: outDir.appendingPathComponent(base + "_tree.txt"), atomically: true, encoding: .utf8)
        let a = XCTAttachment(screenshot: shot); a.name = base; a.lifetime = .keepAlways; add(a)
        log("snap \(base) app=\(app == settings ? "Settings" : "Messages")")
    }
    func texts(_ name: String) { for t in front().staticTexts.allElementsBoundByIndex where !t.label.isEmpty { log("[\(name)] text '\(t.label)'") } }
    func logButtons(_ name: String) {
        for e in front().buttons.allElementsBoundByIndex {
            log("[\(name)] button id='\(e.identifier)' label='\(e.label)' frame=\(e.frame) hittable=\(e.isHittable)")
        }
    }
    func logKeyboard(_ name: String) { log("\(name): keyboards=\(msgs.keyboards.count)") }

    func dismissPrompts() {
        let labels = ["Continue", "Not Now", "OK", "Later", "Dismiss", "Don’t Allow", "Don't Allow"]
        for _ in 0..<6 {
            var tapped = false
            for l in labels { let b = msgs.buttons[l]; if b.exists && b.isHittable { b.tap(); log("dismissed '\(l)'"); tapped = true; pause(2) } }
            if !tapped { break }
        }
        at(msgs, 0.5, 0.015).tap(); pause(1)
    }
    /// Run 2: a "Speed up your typing by sliding..." tip covers the keyboard; its Continue is a StaticText.
    func dismissKeyboardTip() {
        for q in [msgs.buttons, msgs.staticTexts] {
            let c = q["Continue"]
            if c.exists && c.isHittable { snap("tip_keyboard_slide_to_type"); c.tap(); log("dismissed keyboard tip"); pause(2); return }
        }
    }
    func entryField() -> XCUIElement? {
        let p = NSPredicate(format: "label CONTAINS[c] 'message' OR placeholderValue CONTAINS[c] 'message' OR identifier CONTAINS[c] 'messageBody'")
        for q in [msgs.textViews, msgs.textFields] { let e = q.matching(p).firstMatch; if e.exists { return e } }
        return nil
    }
    func button(_ formats: [String]) -> XCUIElement? {
        for f in formats {
            let p = NSPredicate(format: f)
            for q in [msgs.buttons, msgs.otherElements] { let e = q.matching(p).firstMatch; if e.exists && e.isHittable { return e } }
        }
        return nil
    }
    func composeButton() -> XCUIElement? {
        button(["identifier CONTAINS[c] 'compose'", "label CONTAINS[c] 'compose'", "label == 'New Message'"])
    }
    func sendButton() -> XCUIElement? {
        button(["identifier CONTAINS[c] 'sendButton'", "label == 'Send'", "label BEGINSWITH[c] 'send'"])
    }
    /// Back to the conversation list from compose / a conversation.
    func toList() {
        for _ in 0..<4 {
            let cancel = msgs.buttons["Cancel"]
            if cancel.exists && cancel.isHittable { cancel.tap(); pause(1.5); continue }
            if entryField() != nil {
                let back = msgs.navigationBars.buttons.element(boundBy: 0)
                if back.exists && back.isHittable { back.tap(); pause(1.5); continue }
                at(msgs, 0.01, 0.5).press(forDuration: 0.05, thenDragTo: at(msgs, 0.8, 0.5)); pause(1.5); continue
            }
            break
        }
    }
    func relaunch() {
        settings.terminate(); msgs.terminate(); pause(1)
        msgs.launch(); _ = msgs.wait(for: .runningForeground, timeout: 30); pause(5); dismissPrompts(); toList(); pause(1)
    }
    func openConvo() -> Bool {
        let c = msgs.cells.firstMatch
        guard c.waitForExistence(timeout: 10) else { log("openConvo: no conversation row"); return false }
        c.tap(); pause(3)
        let ok = entryField() != nil
        log("openConvo ok=\(ok)"); return ok
    }
    /// Drags 75% -> 30% of the screen until the accessibility tree stops changing; snaps each new state.
    func scrollAll(_ name: String, max: Int = 8) {
        var last = clean(front().debugDescription)
        for k in 1...max {
            let app = front()
            at(app, 0.5, 0.75).press(forDuration: 0.05, thenDragTo: at(app, 0.5, 0.30))
            pause(2.5)
            let now = clean(front().debugDescription)
            if now == last { log("\(name): end of scroll after \(k - 1) swipes"); return }
            last = now; snap("\(name)_scroll\(k)")
        }
    }
    func keyOf(_ e: XCUIElement) -> String { e.identifier.isEmpty ? e.label : e.identifier }
    func denied(_ e: XCUIElement) -> Bool {
        let s = (e.label + " " + e.identifier).lowercased()
        return deny.contains { s.contains($0) }
    }
    func newButtons(_ app: XCUIApplication, before: Set<String>) -> [(String, String)] {
        var out: [(String, String)] = [], seen = Set<String>()
        for q in [app.buttons, app.cells] {
            for e in q.allElementsBoundByIndex where e.isHittable {
                let k = keyOf(e)
                if k.isEmpty || before.contains(k) || seen.contains(k) { continue }
                if denied(e) { log("skip destructive '\(k)'"); continue }
                seen.insert(k); out.append((e.identifier, e.label))
            }
        }
        return out
    }
    func allKeys(_ app: XCUIApplication) -> Set<String> {
        Set((app.buttons.allElementsBoundByIndex + app.cells.allElementsBoundByIndex).map(keyOf))
    }
    func find(_ app: XCUIApplication, _ id: String, _ label: String) -> XCUIElement? {
        let p = id.isEmpty ? NSPredicate(format: "label == %@", label) : NSPredicate(format: "identifier == %@", id)
        for q in [app.buttons, app.cells] { let e = q.matching(p).firstMatch; if e.exists && e.isHittable { return e } }
        return nil
    }
    /// Opens a screen with `open`, lists every new button on it, then for each: relaunch, reopen, tap, snap (0.35 s
    /// mid-animation + rest), scroll to the end. depth 2 also taps every new button on each screen reached.
    /// baseline=false treats every button on the opened screen as a target (for the list screen itself).
    func exploreEveryButton(_ name: String, depth: Int = 1, cap: Int = 14, baseline: Bool = true, open: () -> Bool) {
        relaunch()
        let before: Set<String> = baseline ? allKeys(msgs) : []
        guard open() else { log("\(name): could not open"); return }
        pause(1); snap("\(name)_open"); texts(name); logButtons(name); scrollAll("\(name)_open", max: 4)
        let targets = Array(newButtons(msgs, before: before).prefix(cap))
        log("\(name): \(targets.count) buttons: " + targets.map { "\($0.0)|\($0.1)" }.joined(separator: " ; "))
        for (i, t) in targets.enumerated() {
            relaunch()
            guard open() else { log("\(name): reopen failed"); continue }
            guard let e = find(msgs, t.0, t.1) else { log("\(name): button not found again \(t.0)|\(t.1)"); continue }
            let inner = allKeys(front())
            log("\(name): tap #\(i) id='\(t.0)' label='\(t.1)'")
            let sub = "\(name)_b\(i)_\(slug(t.1.isEmpty ? t.0 : t.1))"
            e.tap(); pause(0.35); snap(sub + "_0_35s"); pause(3.5)
            snap(sub); texts(sub); logButtons(sub); logKeyboard(sub); scrollAll(sub, max: 6)
            guard depth > 1 else { continue }
            let level2 = Array(newButtons(front(), before: inner).prefix(5))
            log("\(sub): level-2 \(level2.count) buttons: " + level2.map { "\($0.0)|\($0.1)" }.joined(separator: " ; "))
            for (j, u) in level2.enumerated() {
                relaunch()
                guard open(), let e1 = find(msgs, t.0, t.1) else { continue }
                e1.tap(); pause(4)
                guard let e2 = find(front(), u.0, u.1) else { log("\(sub): level-2 not found \(u.0)|\(u.1)"); continue }
                e2.tap(); pause(0.35)
                let sub2 = "\(sub)_c\(j)_\(slug(u.1.isEmpty ? u.0 : u.1))"
                snap(sub2 + "_0_35s"); pause(3.5)
                snap(sub2); texts(sub2); logButtons(sub2); scrollAll(sub2, max: 4)
            }
        }
    }

    // MARK: A. conversation list + search
    func testA_List() {
        relaunch(); snap("A_list"); texts("A_list"); logButtons("A_list"); scrollAll("A_list", max: 6)
        relaunch()
        at(msgs, 0.5, 0.25).press(forDuration: 0.05, thenDragTo: at(msgs, 0.5, 0.55)); pause(2); snap("A_list_pulled")
        let s = msgs.searchFields.firstMatch
        guard s.waitForExistence(timeout: 5) else { log("A: no search field"); return }
        s.tap(); pause(0.35); snap("A_search_focus_0_35s"); pause(2.5); snap("A_search_focused"); logKeyboard("A_search"); logButtons("A_search")
        s.typeText("Ka"); pause(1); snap("A_search_typing_1s"); pause(3); snap("A_search_typing_4s"); texts("A_search_typing")
        if let c = button(["label == 'Cancel'", "label == 'Close'"]) {
            c.tap(); pause(0.35); snap("A_search_cancel_0_35s"); pause(2.5); snap("A_search_cancelled")
        } else { log("A: no Cancel/Close") }
    }

    // MARK: B. new message, sends, bubble menu
    func testB_Compose() {
        relaunch(); snap("B_list")
        if let c = composeButton() {
            log("B: compose id='\(c.identifier)' label='\(c.label)'")
            c.tap(); pause(0.35); snap("B_compose_0_35s"); pause(3); snap("B_compose_open"); texts("B_compose"); logButtons("B_compose"); logKeyboard("B_compose")
            msgs.typeText("Kate"); pause(1); snap("B_to_typing_1s"); pause(2); snap("B_to_typing_3s"); texts("B_to_typing")
            let sug = msgs.cells.matching(NSPredicate(format: "label CONTAINS[c] 'kate'")).firstMatch
            if sug.waitForExistence(timeout: 3) && sug.isHittable { log("B: picked contact '\(sug.label)'"); sug.tap() }
            else {
                log("B: no Kate suggestion, using a number")
                msgs.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4)); msgs.typeText("4155550123\n")
            }
        } else {
            // Run 1 (2026-12-05): the iOS 26.5 sim list shows no compose button (nav bar has only the title).
            // The sms: URL opens the new-message screen with the recipient filled in.
            log("B: no compose button, opening sms: URL")
            XCUIDevice.shared.system.open(URL(string: "sms:+18885551212")!)
            _ = msgs.wait(for: .runningForeground, timeout: 20); pause(0.35); snap("B_smsurl_0_35s"); pause(3)
            snap("B_smsurl_open"); texts("B_smsurl"); logButtons("B_smsurl"); logKeyboard("B_smsurl")
        }
        pause(2); snap("B_recipient_set"); logButtons("B_recipient_set")
        if entryField() == nil { log("B: no field after compose, using first conversation"); relaunch(); _ = openConvo() }
        // Types and sends each line; returns false if the send arrow is disabled (run 2: greyed in sms: compose).
        func sendAll(_ tag: String) -> Bool {
            guard let f = entryField() else { log("B\(tag): no message field"); return false }
            f.tap(); pause(1.5); dismissKeyboardTip(); snap("B\(tag)_field_focused"); logKeyboard("B\(tag)_field")
            let lines = ["Hello there", "Hi!", "😀",
                         "This is a longer message to see how a bubble wraps across several lines in the conversation, with enough words to need three lines."]
            for (i, m) in lines.enumerated() {
                f.typeText(m); pause(1); snap("B\(tag)_m\(i)_typed")
                guard let s = sendButton() else { log("B\(tag): no send button"); logButtons("B\(tag)_m\(i)"); return false }
                log("B\(tag): send id='\(s.identifier)' label='\(s.label)' enabled=\(s.isEnabled)")
                if !s.isEnabled { log("B\(tag): send disabled"); return false }
                s.tap(); pause(0.15); snap("B\(tag)_m\(i)_sent_0_15s"); pause(0.5); snap("B\(tag)_m\(i)_sent_0_65s"); pause(3); snap("B\(tag)_m\(i)_sent_rest")
                // Run 3: in the sms: compose the arrow reported enabled but tapping kept the text in the field.
                let left = (f.value as? String) ?? ""
                if left.contains(m) { log("B\(tag): send had no effect (field still holds the text)"); return false }
            }
            return true
        }
        if !sendAll("") {
            let close = msgs.buttons["Close"]; if close.exists && close.isHittable { close.tap(); pause(1.5) }
            log("B: falling back to the first conversation"); relaunch()
            if openConvo() { _ = sendAll("_convo") }
        }
        texts("B_convo"); logButtons("B_convo"); pause(5); snap("B_convo_after_5s"); texts("B_convo_5s")

        // long-press bubble menu: open once to list items, then each item from a fresh conversation
        func bubble() -> XCUIElement { msgs.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Hello there'")).firstMatch }
        relaunch()
        guard openConvo() else { return }
        let before = allKeys(msgs)
        guard bubble().waitForExistence(timeout: 5) else { log("B: bubble not found"); return }
        bubble().press(forDuration: 1.0); pause(0.3); snap("B_longpress_0_3s"); pause(1.5); snap("B_longpress_menu")
        texts("B_longpress"); logButtons("B_longpress")
        let items = Array(newButtons(msgs, before: before).prefix(14))
        log("B: bubble menu \(items.count): " + items.map { "\($0.0)|\($0.1)" }.joined(separator: " ; "))
        for (i, t) in items.enumerated() {
            relaunch()
            guard openConvo(), bubble().waitForExistence(timeout: 5) else { continue }
            bubble().press(forDuration: 1.0); pause(1.5)
            guard let e = find(msgs, t.0, t.1) else { log("B: menu item not found \(t.0)|\(t.1)"); continue }
            let n = "B_menu\(i)_\(slug(t.1.isEmpty ? t.0 : t.1))"
            e.tap(); pause(0.35); snap(n + "_0_35s"); pause(3); snap(n); texts(n); logButtons(n); logKeyboard(n)
        }
        // swipe left on the conversation reveals timestamps (held 2 s; the video shows it)
        relaunch()
        if openConvo() {
            at(msgs, 0.9, 0.5).press(forDuration: 0.05, thenDragTo: at(msgs, 0.45, 0.5), withVelocity: .slow, thenHoldForDuration: 2.0)
            pause(1.5); snap("B_timestamps_released")
        }
    }

    // MARK: C. every button in a conversation
    func testC_Conversation() { exploreEveryButton("C_convo", depth: 2) { openConvo() } }

    // MARK: D. every button on the list screen
    func testD_ListButtons() { exploreEveryButton("D_list", depth: 2, baseline: false) { true } }

    // MARK: E. list row gestures + long-press menu
    func testE_RowGestures() {
        relaunch()
        guard msgs.cells.firstMatch.waitForExistence(timeout: 10) else { log("E: no conversation row"); return }
        msgs.cells.firstMatch.swipeLeft(); pause(0.3); snap("E_swipe_left_0_3s"); pause(2); snap("E_swipe_left"); logButtons("E_swipe_left")
        relaunch()
        msgs.cells.firstMatch.swipeRight(); pause(0.3); snap("E_swipe_right_0_3s"); pause(2); snap("E_swipe_right"); logButtons("E_swipe_right")
        exploreEveryButton("E_rowmenu") {
            let r = msgs.cells.firstMatch
            guard r.waitForExistence(timeout: 10) else { return false }
            r.press(forDuration: 1.2); pause(2); return true
        }
    }

    // MARK: F. Settings app > Messages
    func testF_Settings() {
        msgs.terminate(); settings.terminate(); pause(1)
        settings.launch(); _ = settings.wait(for: .runningForeground, timeout: 20); pause(3); snap("F_settings_root")
        func findCell(_ l: String, swipes: Int = 10) -> XCUIElement? {
            // Settings cells carry no label of their own (run 1); the row name is a StaticText inside the cell.
            let c = settings.cells.containing(NSPredicate(format: "label == %@", l)).firstMatch
            for _ in 0..<swipes { if c.exists && c.isHittable { return c }; settings.swipeUp(); pause(1) }
            return c.exists && c.isHittable ? c : nil
        }
        func toTop() { for _ in 0..<8 { settings.swipeDown(); pause(0.4) } }
        if let apps = findCell("Apps") { apps.tap(); pause(3); snap("F_apps") } else { log("F: no Apps row"); toTop() }
        guard let m = findCell("Messages", swipes: 14) else { log("F: Messages row not found"); return }
        m.tap(); pause(0.35); snap("F_messages_0_35s"); pause(3); snap("F_messages_3s"); pause(6); snap("F_messages")
        log("F: settings state=\(settings.state.rawValue) cells=\(settings.cells.count)"); texts("F_messages")
        var rows: [String] = [], seen = Set<String>()
        for _ in 0..<8 {
            for c in settings.cells.allElementsBoundByIndex where c.isHittable {
                let t = c.staticTexts.firstMatch
                let l = !c.label.isEmpty ? c.label : (t.exists ? t.label : "")
                if l.isEmpty || seen.contains(l) { continue }
                seen.insert(l); rows.append(l)
            }
            settings.swipeUp(); pause(1.5)
        }
        log("F: Messages settings rows: " + rows.joined(separator: " ; "))
        toTop(); scrollAll("F_messages", max: 12); toTop()
        for (i, r) in rows.prefix(24).enumerated() {
            guard let c = findCell(r, swipes: 8) else { log("F: row not reachable '\(r)'"); toTop(); continue }
            if deny.contains(where: { r.lowercased().contains($0) }) { log("F: skip '\(r)'"); continue }
            c.tap(); pause(0.35)
            let name = "F_r\(i)_\(slug(r))"
            snap(name + "_0_35s"); pause(3); snap(name); texts(name); scrollAll(name, max: 4)
            let back = settings.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap(); pause(2) }
            toTop()
        }
    }
}
