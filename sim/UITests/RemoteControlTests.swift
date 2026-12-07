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
///   activate (bring Maps forward) | home | shot | quit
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

    /// GET on the local step ledger; returns the HTTP status, or -1 if the ledger could not be reached.
    func ledger(_ path: String) -> Int {
        guard let u = URL(string: ledgerURL + path) else { return -1 }
        var code = -1
        let sem = DispatchSemaphore(value: 0)
        let t = ctl.dataTask(with: u) { _, r, _ in code = (r as? HTTPURLResponse)?.statusCode ?? -1; sem.signal() }
        t.resume()
        if sem.wait(timeout: .now() + 5) == .timedOut { t.cancel(); return -1 }
        return code
    }

    /// Waits until the shell loop has finished "sh" step `seq` (up to 180 s). If the ledger is unreachable it falls
    /// back to a fixed 20 s wait, so the session keeps going either way.
    func waitShell(_ seq: Int) -> String {
        let start = Date()
        while Date().timeIntervalSince(start) < 180 {
            let c = ledger("/done/\(seq)")
            if c == 200 { return "sh \(seq) done after \(Int(Date().timeIntervalSince(start))) s" }
            if c == -1 && Date().timeIntervalSince(start) > 20 { return "sh \(seq): ledger unreachable, waited 20 s" }
            Thread.sleep(forTimeInterval: 1)
        }
        return "sh \(seq): timed out after 180 s"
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

    func report(_ seq: Int, _ result: String) {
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
        case "tap" where d.count >= 2: point(d[0], d[1]).tap(); return "tapped \(d[0]),\(d[1])"
        case "longpress" where d.count >= 2: point(d[0], d[1]).press(forDuration: d.count > 2 ? d[2] : 1.0); return "long-pressed"
        case "swipe" where d.count >= 4:
            point(d[0], d[1]).press(forDuration: 0.05, thenDragTo: point(d[2], d[3]), withVelocity: .default, thenHoldForDuration: 0.05)
            return "swiped"
        case "pinch" where d.count >= 1:  // pinch SCALE [VELOCITY]: >1 zooms in, <1 zooms out (continuous, like a finger)
            let v = d.count >= 2 ? d[1] : (d[0] > 1 ? 1.0 : -1.0)
            front().pinch(withScale: CGFloat(d[0]), velocity: CGFloat(v)); return "pinched \(d[0]) v\(v)"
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
                    // Wait for the shell loop to finish this step, then screenshot the result in order.
                    let r = waitShell(seq)
                    lastSeq = seq
                    report(seq, r)
                    continue
                }
                if verb == "quit" { lastSeq = seq; _ = ledger("/ack/\(seq)"); report(seq, "quit"); return }
                print("NAVEV \(now()) CMD \(line)")
                let r = run(verb, Array(parts.dropFirst(2)))
                Thread.sleep(forTimeInterval: 0.8)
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
