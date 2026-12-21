import XCTest
import UIKit
import CoreLocation
#if canImport(XCUIAutomation)
import XCUIAutomation
#endif

/// RemoteControlTests — lets a person (or Claude on the box) drive Apple Maps in the iOS Simulator by hand, one action
/// at a time, instead of a pre-written trip. Every ~1 s the test reads a command file from the box
/// (https://204-168-163-118.sslip.io/trackers/static/simcmd.txt, lines "<seq> <verb> <args>"), runs each new line in
/// order, then uploads a JPEG screenshot (simrc-<seq>.jpg) and a text reply with the on-screen element tree
/// (simrc-<seq>.txt) to the box's /vol-upload/upload. A heartbeat (simrc-heartbeat.txt) goes up every ~15 s.
/// Verbs (x/y are 0..1 fractions of the screen, top-left origin):
///   tap x y | longpress x y secs | swipe x1 y1 x2 y2 [secs] | label <text> (tap element by its label) | type <text>
///   gps lat lng [course speed] | drive a b [speed] (route points a..b, one per second) | wait secs | open <url>
///   activate (bring Maps forward) | home | shot | quit | id <identifier> [only-if-label] | measure on|off | mark <text>
/// Lines whose verb is "sh" are for the workflow's shell loop (simctl appearance / location), not for this test.
/// Status: compiles only in CI; driven live from the box.
final class RemoteControlTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let cmdURL = "https://204-168-163-118.sslip.io/trackers/static/simcmd.txt"
    let upURL = URL(string: "https://204-168-163-118.sslip.io/vol-upload/upload")!
    // Resume point after a restart: the workflow passes the last finished seq (TEST_RUNNER_START_SEQ -> START_SEQ)
    // so a restarted test does not replay taps that already ran.
    var lastSeq = Int(ProcessInfo.processInfo.environment["START_SEQ"] ?? "") ?? 0
    var course = 0.0
    var measuring = false
    var ledgerBody = ""
    var shellOK = true
    // Step ledger served by the workflow on the Mac (127.0.0.1:8765): GET /ack/<seq> marks a UI step finished,
    // GET /done/<seq> answers 200 once the shell loop finished that "sh" step. Keeps UI and shell steps in order.
    let ledgerURL = "http://127.0.0.1:8765"
    // Control connection that never goes through the system proxy (the workflow may switch a capture proxy on;
    // commands and uploads must keep working even if that proxy dies). Second path: the workflow also adds this
    // host to the proxy bypass list.
    lazy var ctl: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0]
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    func now() -> String { String(format: "%.3f", Date().timeIntervalSince1970) }

    /// Purpose/Invocation: GET the workflow ledger from UI commands; retain its rc response for waitShell.
    /// Contract: measure-on can wait for an in-flight screenshot to finish; cancelled callbacks cannot
    /// overwrite the next reply. Verification: read against the workflow's threaded handler.
    func ledger(_ path: String) -> Int {
        guard let u = URL(string: ledgerURL + path) else { return -1 }
        var code = -1
        var reply = ""
        let sem = DispatchSemaphore(value: 0)
        var req = URLRequest(url: u); req.timeoutInterval = 30
        let t = ctl.dataTask(with: req) { data, r, _ in
            code = (r as? HTTPURLResponse)?.statusCode ?? -1
            reply = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            sem.signal()
        }
        t.resume()
        if sem.wait(timeout: .now() + 35) == .timedOut { t.cancel(); return -1 }
        ledgerBody = reply
        return code
    }

    /// Purpose: gate UI work on shell success, including recording readiness and export completion.
    /// Invocation: testRemote for each sh step. Contract: read the actual rc body; no fixed-delay success
    /// fallback. Capture finish can drain exports for 20 minutes. Verification: CI ledger integration.
    func waitShell(_ seq: Int) -> String {
        let start = Date()
        shellOK = false
        while Date().timeIntervalSince(start) < 2700 {   // > trace save (900) + export (1500)
            let c = ledger("/done/\(seq)")
            if c == 200 {
                shellOK = ledgerBody.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
                return "sh \(seq) rc=\(ledgerBody.trimmingCharacters(in: .whitespacesAndNewlines)) after \(Int(Date().timeIntervalSince(start))) s"
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return "sh \(seq): ledger timed out after 2700 s"
    }

    func front() -> XCUIApplication { maps.state == .runningForeground ? maps : springboard }

    func fetchCommands() -> [String] {
        guard let u = URL(string: cmdURL + "?t=\(Date().timeIntervalSince1970)") else { return [] }
        var out = ""
        let sem = DispatchSemaphore(value: 0)
        var req = URLRequest(url: u); req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData; req.timeoutInterval = 8
        let t = ctl.dataTask(with: req) { d, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200 { out = d.flatMap { String(data: $0, encoding: .utf8) } ?? "" }
            sem.signal()
        }
        t.resume()
        if sem.wait(timeout: .now() + 10) == .timedOut { t.cancel() }
        return out.split(separator: "\n").map { String($0) }
    }

    func upload(_ name: String, _ data: Data, _ type: String) {
        let b = "rc\(UUID().uuidString)"
        var body = Data()
        body.append("--\(b)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(type)\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(b)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: upURL); req.httpMethod = "POST"; req.timeoutInterval = 20
        req.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
        let sem = DispatchSemaphore(value: 0)
        var code = -1
        let t = ctl.uploadTask(with: req, from: body) { _, r, _ in code = (r as? HTTPURLResponse)?.statusCode ?? -1; sem.signal() }
        t.resume()
        if sem.wait(timeout: .now() + 25) == .timedOut { t.cancel() }
        if code != 200 { print("NAVEV \(now()) UPLOADFAIL \(name) code=\(code)") }
    }

    /// Purpose: measured commands publish only small text markers; other commands retain screenshots/trees.
    /// Invocation: testRemote after each action. Contract: no UI query in measured branch; local XCTest stdout
    /// plus automatic box upload retain wall time and uptime. Verification: review branch and CI artifacts.
    func report(_ seq: Int, _ result: String) {
        if measuring {
            let text = "seq \(seq) at \(now()) uptime \(ProcessInfo.processInfo.systemUptime)\nresult: \(result)\nmeasured: true\n"
            print("NAVEV \(now()) RC \(seq) \(result)")
            upload("simrc-\(String(format: "%04d", seq)).txt", text.data(using: .utf8)!, "text/plain")
            return
        }
        let shot = XCUIScreen.main.screenshot()
        let jpg = shot.image.jpegData(compressionQuality: 0.75) ?? shot.pngRepresentation
        let app = front()
        let text = "seq \(seq) at \(now())\nresult: \(result)\nfront: \(app == maps ? "maps" : "springboard")\n\n" + app.debugDescription
        // Local copy first (kept in the xcresult even if every upload fails), then the upload.
        let att = XCTAttachment(screenshot: shot); att.name = "simrc-\(seq)"; att.lifetime = .keepAlways; add(att)
        upload("simrc-\(String(format: "%04d", seq)).jpg", jpg, "image/jpeg")
        upload("simrc-\(String(format: "%04d", seq)).txt", text.data(using: .utf8)!, "text/plain")
        print("NAVEV \(now()) RC \(seq) \(result)")
    }

    func bearing(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let p1 = a.0 * .pi / 180, p2 = b.0 * .pi / 180, dl = (b.1 - a.1) * .pi / 180
        let d = atan2(sin(dl) * cos(p2), cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)) * 180 / .pi
        return d < 0 ? d + 360 : d
    }

    func gps(_ lat: Double, _ lng: Double, speed: Double) {
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng), altitude: 10, horizontalAccuracy: 5,
                             verticalAccuracy: 5, course: course, speed: speed, timestamp: Date())
        XCUIDevice.shared.location = XCUILocation(location: loc)
    }

    func point(_ x: Double, _ y: Double) -> XCUICoordinate { front().coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    /// Runs one command line; returns a short result for the reply file.
    func run(_ verb: String, _ a: [String]) -> String {
        let d = a.compactMap { Double($0) }
        switch verb {
        // Purpose/Invocation: id ModeButton3D taps the native Maps pitch control outside a measured window.
        // Contract: exact identifier predicate, require visibility; optional current-label guard avoids toggling
        // a control twice when a previous URL retained its selection. Absent control fails before the trace.
        // Visual: map-side 3D control labelled "3D mode", visible only at close zoom. Verification: saved UI trees.
        case "id":
            let identifier = a.first ?? ""
            let e = front().descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", identifier)).firstMatch
            guard e.waitForExistence(timeout: 10), e.isHittable else {
                return "ERROR no hittable identifier '\(identifier)'"
            }
            let label = e.label
            let onlyLabel = a.dropFirst().joined(separator: " ")
            if !onlyLabel.isEmpty && label != onlyLabel { return "kept id '\(identifier)' current label '\(label)'" }
            e.tap()
            return "tapped id '\(identifier)' label '\(label)'"
        case "measure" where a.first == "on" || a.first == "off":
            let on = a.first == "on"
            guard ledger("/measure/\(on ? "on" : "off")") == 200 else { return "ERROR measure ledger unavailable" }
            measuring = on
            return "measure \(on ? "on" : "off")"
        case "mark": return "marker \(a.joined(separator: " "))"
        case "tap" where d.count >= 2: point(d[0], d[1]).tap(); return "tapped \(d[0]),\(d[1])"
        case "longpress" where d.count >= 2: point(d[0], d[1]).press(forDuration: d.count > 2 ? d[2] : 1.0); return "long-pressed"
        case "swipe" where d.count >= 4:
            point(d[0], d[1]).press(forDuration: 0.05, thenDragTo: point(d[2], d[3]), withVelocity: .default, thenHoldForDuration: 0.05)
            return "swiped"
        case "pinch" where d.count >= 1:  // pinch SCALE [VELOCITY]: >1 zooms in, <1 zooms out (continuous, like a finger)
            let v = d.count >= 2 ? d[1] : (d[0] > 1 ? 1.0 : -1.0)
            front().pinch(withScale: CGFloat(d[0]), velocity: CGFloat(v)); return "pinched \(d[0]) v\(v)"
        // rotate RADIANS [VELOCITY] (2026-12-21, owner "drive it yourself"): one two-finger rotate gesture on the map
        // overlay (falls back to the window), like a person turning the map. Positive = clockwise finger rotation.
        case "rotate" where d.count >= 1:
            let v = d.count >= 2 ? d[1] : (d[0] > 0 ? 1.0 : -1.0)
            let o = front().descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "ControlContainerViewController.OverlayView")).firstMatch
            (o.exists ? o : front()).rotate(CGFloat(d[0]), withVelocity: CGFloat(v)); return "rotated \(d[0]) v\(v) on \(o.exists ? "overlay" : "window")"
        // Purpose (2026-12-08, run 47982549461): "pinch" targets the whole Maps window, so the fingers (XCTest log:
        // "Pinching with rect {{50,50},{302,774}}" = app frame inset 50 pt) reached the bottom card and opened a guide
        // ([com.apple.Maps:ProactiveTray] itemTapped) mid-trace. pinchon pinches ONE named element instead, so the touches
        // stay inside that element's frame (Apple: pinch values depend on "the size of the element's frame").
        // Usage: pinchon IDENTIFIER SCALE [VELOCITY], e.g. pinchon ControlContainerViewController.OverlayView 2 1.
        // The reply carries the element frame so the driver can confirm the touch area cleared the card.
        case "pinchon" where a.count >= 2:
            // Inputs are checked before any touch (Apple: values impossible for the element frame fail the test).
            // Problems return REJECTED (not ERROR) so a bad command does not end the UI test; nothing is touched.
            let ident = a[0]
            guard let scale = Double(a[1]), scale.isFinite, scale > 0, scale != 1 else { return "REJECTED bad scale '\(a[1])'" }
            let v: Double
            if a.count >= 3 {
                guard let given = Double(a[2]), given.isFinite, given != 0, (given > 0) == (scale > 1) else {
                    return "REJECTED bad velocity '\(a[2])' for scale \(scale)"
                }
                v = given
            } else { v = scale > 1 ? 1.0 : -1.0 }
            let e = front().descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", ident)).firstMatch
            guard e.exists else { return "REJECTED no element '\(ident)'" }
            let f = e.frame
            guard f.width > 100, f.height > 100 else { return "REJECTED frame too small \(f) for '\(ident)'" }
            let hit = e.isHittable   // single hit point only; does not prove the whole finger rectangle is clear
            e.pinch(withScale: CGFloat(scale), velocity: CGFloat(v))
            return "pinched \(scale) v\(v) on '\(ident)' frame \(f) inset50 \(f.insetBy(dx: 50, dy: 50)) hittable=\(hit)"
        // Purpose (2026-12-08): lower the bottom card through its own control before measuring. The card exposes a
        // button identifier 'Card grabber' whose value names its height ("Half screen" in every tree so far). Swipes
        // down on it (up to 3 times) and stops once the value differs from the starting value and the grabber moved
        // lower. The reply reports before/after value and frame; the collapsed value's name is read, never assumed.
        case "card" where a.first == "down":
            let g = front().descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "Card grabber")).firstMatch
            guard g.waitForExistence(timeout: 5) else { return "REJECTED no 'Card grabber'" }
            let v0 = (g.value as? String) ?? "", y0 = g.frame.minY, f0 = g.frame
            var tries = 0
            while tries < 3 {
                g.swipeDown(); tries += 1
                Thread.sleep(forTimeInterval: 1.0)
                if !g.exists { break }
                if ((g.value as? String) ?? "") != v0 && g.frame.minY > y0 { break }
            }
            let v1 = g.exists ? ((g.value as? String) ?? "") : "(gone)", y1 = g.exists ? g.frame.minY : -1
            let moved = v1 != v0 || y1 != y0
            return "card \(moved ? "moved" : "UNCHANGED") swipes=\(tries) before='\(v0)' \(f0) after='\(v1)' \(g.exists ? "\(g.frame)" : "-")"
        case "label":
            let text = a.joined(separator: " ")
            let app = front()
            let exact = app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", text))
            let loose = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text))
            for q in [exact, loose] {
                for k in 0..<min(q.count, 8) {
                    let e = q.element(boundBy: k)
                    if e.exists && e.isHittable { let l = e.label; e.tap(); return "tapped label '\(l)'" }
                }
            }
            return "no hittable element labelled '\(text)'"
        case "type": front().typeText(a.joined(separator: " ")); return "typed"
        case "gps" where d.count >= 2:
            if d.count >= 3 { course = d[2] }
            gps(d[0], d[1], speed: d.count >= 4 ? d[3] : 0); return "gps set"
        case "drive" where d.count >= 2:
            let from = max(0, Int(d[0])), to = min(Int(d[1]), routePoints.count - 1), sp = d.count >= 3 ? d[2] : 12
            if from > to { return "bad range" }
            for i in from...to {
                if i + 1 < routePoints.count { course = bearing(routePoints[i], routePoints[i + 1]) }
                gps(routePoints[i].0, routePoints[i].1, speed: sp)
                print("NAVEV \(now()) DRIVE pt\(i)")
                Thread.sleep(forTimeInterval: 1.0)
            }
            return "drove \(from)..\(to)"
        case "wait" where d.count >= 1: Thread.sleep(forTimeInterval: d[0]); return "waited"
        case "open":
            if let u = URL(string: a.joined(separator: " ")) { XCUIDevice.shared.system.open(u); return "opened url" }
            return "bad url"
        case "activate": maps.activate(); return "maps activated"
        case "home": XCUIDevice.shared.press(.home); return "home pressed"
        case "shot": return "screenshot"
        default: return "unknown or bad args: \(verb) \(a)"
        }
    }

    func testRemote() {
        // Purpose: avoid our extra screenshots during gestures and retain independent start/end clocks.
        // Contract: measured reports skip screenshots/trees; measure on gates the host live JPEG loop too.
        // Shell failures stop this attempt, rather than running gestures against a failed/idle recording.
        // Purpose: suppress XCTest's own per-interaction captures as well as our report/live captures.
        // Invocation: before the first Maps action. Contract: use the same test-runner defaults as Appium's
        // FBConfiguration disableScreenshots/disableScreenRecordings; restore their original values on exit.
        // Explicit XCUIScreen shots and the independent simctl video remain the between-trace/fallback channels.
        // Verification: signatures/source reviewed; confirm manual shot and absence of automatic captures in CI.
        let captureDefaults = UserDefaults.standard
        let captureKeys = ["DisableScreenshots", "DisableDiagnosticScreenRecordings"]
        let previousCaptureValues = captureKeys.map { captureDefaults.object(forKey: $0) }
        for key in captureKeys { captureDefaults.set(true, forKey: key) }
        defer {
            for (key, value) in zip(captureKeys, previousCaptureValues) {
                if let value = value { captureDefaults.set(value, forKey: key) }
                else { captureDefaults.removeObject(forKey: key) }
            }
        }
        maps.activate()
        Thread.sleep(forTimeInterval: 4)
        report(0, "session start (start seq \(lastSeq))")
        // Built-in baseline: runs before any live command and needs no command download, so the run keeps some
        // screenshots even if live control breaks. Lines come from TEST_RUNNER_BASELINE, separated by "|", and
        // report as seq 9001, 9002, ...
        let baseline = (ProcessInfo.processInfo.environment["BASELINE"] ?? "").split(separator: "|").map { String($0) }
        for (i, line) in baseline.enumerated() {
            let parts = line.split(separator: " ").map { String($0) }
            guard let verb = parts.first else { continue }
            print("NAVEV \(now()) BASE \(line)")
            let r = run(verb, Array(parts.dropFirst()))
            Thread.sleep(forTimeInterval: 0.8)
            report(9001 + i, "baseline: \(r)")
        }
        let started = Date()
        let minutes = Double(ProcessInfo.processInfo.environment["SESSION_MIN"] ?? "") ?? 150
        var lastBeat = Date.distantPast
        while Date().timeIntervalSince(started) < minutes * 60 {
            for line in fetchCommands() {
                let parts = line.split(separator: " ").map { String($0) }
                guard parts.count >= 2, let seq = Int(parts[0]), seq > lastSeq else { continue }
                let verb = parts[1]
                if verb == "sh" {
                    let r = waitShell(seq)
                    if !shellOK { report(seq, r); XCTFail(r); return }
                    lastSeq = seq
                    _ = ledger("/ack/\(seq)")
                    report(seq, r)
                    // The workflow reboots only AFTER this test has returned, then resumes at the next seq.
                    if parts.count > 2 && parts[2] == "tilephase" { return }
                    continue
                }
                if verb == "quit" { lastSeq = seq; _ = ledger("/ack/\(seq)"); report(seq, "quit"); return }
                print("NAVEV \(now()) CMD \(line) uptime=\(ProcessInfo.processInfo.systemUptime)")
                let r = run(verb, Array(parts.dropFirst(2)))
                print("NAVEV \(now()) END \(seq) \(r) uptime=\(ProcessInfo.processInfo.systemUptime)")
                if r.hasPrefix("ERROR") { report(seq, r); XCTFail(r); return }
                if !measuring { Thread.sleep(forTimeInterval: 0.8) }
                lastSeq = seq
                _ = ledger("/ack/\(seq)")
                report(seq, r)
            }
            if Date().timeIntervalSince(lastBeat) > 15 {
                upload("simrc-heartbeat.txt", "last \(lastSeq) at \(now())".data(using: .utf8)!, "text/plain")
                lastBeat = Date()
            }
            Thread.sleep(forTimeInterval: 1.0)
        }
    }
}
