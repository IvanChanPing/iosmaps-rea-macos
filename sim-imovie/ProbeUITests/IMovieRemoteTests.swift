import XCTest
import UIKit
#if canImport(XCUIAutomation)
import XCUIAutomation
#endif

/// IMovieRemoteTests — drive iPhone iMovie 2.3.2 (com.apple.iMovie, unlocked copy from archive.org, converted for the
/// Simulator by sim-imovie/convert.py) from the box, one action at a time. Copy of sim-safari SafariRemoteTests with its
/// own command file and reply names, and WITHOUT burst/tapburst (one recorder only, no screenshot bursts — user 2026-12-09).
///   commands: https://204-168-163-118.sslip.io/trackers/static/simimovie.txt
///             (box: coord/imovie-ios-sim-20261209/cmd/simimovie.txt, symlinked into tracker-bridge/static)
///   replies:  imrc-<seq>.jpg + imrc-<seq>.txt (element tree) -> /vol-upload/upload (box: HC volume uploads/)
/// Lines "<seq> <verb> <args>" (x/y are 0..1 fractions of the screen, top-left origin):
///   tap x y | longpress x y secs | swipe x1 y1 x2 y2 [holdsecs] | label <text> | id <identifier> | type <text>
///   wait secs | open <url> | pinch scale velocity | rotate landscape|portrait | imovie | settings | home | shot | quit
/// Status: compiles only in CI; driven live from the box (tools/im.sh).
final class IMovieRemoteTests: XCTestCase {
    let imovie = XCUIApplication(bundleIdentifier: "com.apple.iMovie")
    let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let cmdURL = "https://204-168-163-118.sslip.io/trackers/static/simimovie.txt"
    let upURL = URL(string: "https://204-168-163-118.sslip.io/vol-upload/upload")!
    var lastSeq = 0

    // Messages run 1 (2026-12-05): a typeText with no keyboard focus failed the test and ended the session.
    override func setUp() { super.setUp(); continueAfterFailure = true }

    func now() -> String { String(format: "%.3f", Date().timeIntervalSince1970) }
    func front() -> XCUIApplication {
        if imovie.state == .runningForeground { return imovie }
        if settings.state == .runningForeground { return settings }
        return springboard
    }
    func frontName() -> String { let f = front(); return f == imovie ? "imovie" : (f == settings ? "settings" : "springboard") }

    func fetchCommands() -> [String] {
        guard let u = URL(string: cmdURL + "?t=\(Date().timeIntervalSince1970)") else { return [] }
        var out = ""
        let sem = DispatchSemaphore(value: 0)
        var req = URLRequest(url: u); req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData; req.timeoutInterval = 8
        URLSession.shared.dataTask(with: req) { d, _, _ in out = d.flatMap { String(data: $0, encoding: .utf8) } ?? ""; sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 10)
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
        URLSession.shared.uploadTask(with: req, from: body) { _, _, _ in sem.signal() }.resume()
        _ = sem.wait(timeout: .now() + 25)
    }

    func report(_ seq: Int, _ result: String) {
        let shot = XCUIScreen.main.screenshot()
        let jpg = shot.image.jpegData(compressionQuality: 0.8) ?? shot.pngRepresentation
        let app = front()
        let text = "seq \(seq) at \(now())\nresult: \(result)\nfront: \(frontName())\n\n" + app.debugDescription
        upload("imrc-\(String(format: "%04d", seq)).jpg", jpg, "image/jpeg")
        upload("imrc-\(String(format: "%04d", seq)).txt", text.data(using: .utf8)!, "text/plain")
        print("IMEV \(now()) RC \(seq) \(result)")
    }

    func point(_ x: Double, _ y: Double) -> XCUICoordinate { front().coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    func run(_ verb: String, _ a: [String]) -> String {
        let d = a.compactMap { Double($0) }
        switch verb {
        case "tap" where d.count >= 2: point(d[0], d[1]).tap(); return "tapped \(d[0]),\(d[1])"
        case "longpress" where d.count >= 2: point(d[0], d[1]).press(forDuration: d.count > 2 ? d[2] : 1.0); return "long-pressed"
        case "swipe" where d.count >= 4:
            point(d[0], d[1]).press(forDuration: 0.05, thenDragTo: point(d[2], d[3]), withVelocity: .default,
                                    thenHoldForDuration: d.count > 4 ? d[4] : 0.05)
            return "swiped"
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
        case "type":
            if front().keyboards.count == 0 { return "not typed: no keyboard on screen (tap a field first)" }
            front().typeText(a.joined(separator: " ")); return "typed"
        case "id" where a.count >= 1:
            let e = front().descendants(matching: .any).matching(identifier: a[0]).firstMatch
            if e.exists && e.isHittable { e.tap(); return "tapped id '\(a[0])'" }
            return "no hittable element with id '\(a[0])'"
        case "wait" where d.count >= 1: Thread.sleep(forTimeInterval: d[0]); return "waited"
        case "open":
            if let u = URL(string: a.joined(separator: " ")) { XCUIDevice.shared.system.open(u); return "opened url" }
            return "bad url"
        case "imovie": imovie.activate(); return "imovie activated"
        case "settings": settings.activate(); return "settings activated"
        case "home": XCUIDevice.shared.press(.home); return "home pressed"
        case "pinch" where d.count >= 1:
            front().pinch(withScale: CGFloat(d[0]), velocity: CGFloat(d.count > 1 ? d[1] : (d[0] >= 1 ? 1 : -1)))
            return "pinched \(d[0])"
        case "rotate" where a.count >= 1:
            XCUIDevice.shared.orientation = a[0].hasPrefix("land") ? .landscapeLeft : .portrait
            return "rotated \(a[0])"
        case "shot": return "screenshot"
        default: return "unknown or bad args: \(verb) \(a)"
        }
    }

    func testRemote() {
        // Resume after a crash: the workflow re-runs this test and passes the last command it saw started
        // (TEST_RUNNER_IM_RESUME_AFTER -> IM_RESUME_AFTER), so later commands still run and the one that crashed is skipped.
        // Fresh start: skip commands left over from earlier sessions (the command file keeps growing; seq stays unique).
        let resume = Int(ProcessInfo.processInfo.environment["IM_RESUME_AFTER"] ?? "")
        lastSeq = resume ?? (fetchCommands().compactMap { Int($0.split(separator: " ").first ?? "") }.max() ?? 0)
        // activate(), not launch(): launch() terminates a running iMovie (Apple docs), which would throw away the screen
        // iMovie was on when the previous test run died. activate() launches it when it is not running.
        imovie.activate()
        Thread.sleep(forTimeInterval: 4)
        report(lastSeq, resume == nil ? "session start" : "session resumed after \(lastSeq)")
        let started = Date()
        var lastBeat = Date.distantPast
        while Date().timeIntervalSince(started) < 170 * 60 {
            for line in fetchCommands() {
                let parts = line.split(separator: " ").map { String($0) }
                guard parts.count >= 2, let seq = Int(parts[0]), seq > lastSeq else { continue }
                lastSeq = seq
                let verb = parts[1]
                if verb == "sh" { continue }
                if verb == "quit" { report(seq, "quit"); return }
                print("IMEV \(now()) CMD \(line)")
                let r = run(verb, Array(parts.dropFirst(2)))
                // let the animation finish before the screenshot + accessibility dump (they load the sim and cost frames)
                Thread.sleep(forTimeInterval: 1.5)
                report(seq, r)
            }
            if Date().timeIntervalSince(lastBeat) > 15 {
                upload("imrc-heartbeat.txt", "last \(lastSeq) at \(now()) front \(frontName())".data(using: .utf8)!, "text/plain")
                lastBeat = Date()
            }
            Thread.sleep(forTimeInterval: 1.0)
        }
    }
}
