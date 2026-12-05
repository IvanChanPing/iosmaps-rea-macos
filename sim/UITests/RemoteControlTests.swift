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
    var lastSeq = 0
    var course = 0.0

    func now() -> String { String(format: "%.3f", Date().timeIntervalSince1970) }

    func front() -> XCUIApplication { maps.state == .runningForeground ? maps : springboard }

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
        let jpg = shot.image.jpegData(compressionQuality: 0.75) ?? shot.pngRepresentation
        let app = front()
        let text = "seq \(seq) at \(now())\nresult: \(result)\nfront: \(app == maps ? "maps" : "springboard")\n\n" + app.debugDescription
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
        report(0, "session start")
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
                print("NAVEV \(now()) CMD \(line)")
                let r = run(verb, Array(parts.dropFirst(2)))
                Thread.sleep(forTimeInterval: 0.8)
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
