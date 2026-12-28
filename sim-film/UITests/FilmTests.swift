import XCTest

/// FilmTests: Apple Maps in the simulator, driven by hand from the box, one command at a time, each step filmed on its own.
/// The box writes one line into trackers/static/homeiconcmd.txt: "<seq> <film name or -> <seconds to keep filming> <verb> <args>".
/// The answer is TEXT only (film-<seq>.txt: result and the list of what is on the screen). Never a screenshot: they make the film drop pictures.
/// Verbs (x, y = 0..1 of the screen): look | tap x y | press x y secs | drag x1 y1 x2 y2 secs | type text | open url | activate | slow | pinch scale velocity | shot name | quit
final class FilmTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let box = "https://204-168-163-118.sslip.io"

    override class func setUp() {   // XCTest's own pictures and its own screen recording off (as RemoteControlTests.swift)
        UserDefaults.standard.set(true, forKey: "DisableScreenshots")
        UserDefaults.standard.set(true, forKey: "DisableDiagnosticScreenRecordings")
    }

    func get(_ url: String, _ wait: TimeInterval) -> (Int, String) {
        var r = URLRequest(url: URL(string: url)!); r.timeoutInterval = wait; r.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        var out = (-1, ""); let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: r) { d, a, _ in
            out = ((a as? HTTPURLResponse)?.statusCode ?? -1, d.flatMap { String(data: $0, encoding: .utf8) } ?? ""); done.signal() }.resume()
        _ = done.wait(timeout: .now() + wait + 2)
        return out
    }
    func mac(_ path: String) -> (Int, String) { get("http://127.0.0.1:8765/" + path, 170) }

    func send(_ name: String, _ text: String) {
        let b = "film\(UUID().uuidString)"
        var r = URLRequest(url: URL(string: box + "/vol-upload/upload")!); r.httpMethod = "POST"; r.timeoutInterval = 20
        r.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
        let body = "--\(b)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: text/plain\r\n\r\n\(text)\r\n--\(b)--\r\n"
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.uploadTask(with: r, from: body.data(using: .utf8)!) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + 25)
    }

    /// An alert or sheet Maps shows. Touches are measured from it while it is open: XCTest presses Cancel on an alert that is in the way of any other element (log of run 51839195031).
    func popup(in app: XCUIApplication) -> XCUIElement? { [app.alerts.firstMatch, app.sheets.firstMatch].first { $0.exists } }
    func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        guard let b = popup(in: maps) else { return springboard.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        let s = springboard.frame, f = b.frame
        return b.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x * s.width - f.minX, dy: y * s.height - f.minY))
    }

    func run(_ verb: String, _ a: [String]) -> String {
        let d = a.compactMap { Double($0) }
        switch verb {
        case "look": return "looked; HELPER\n" + mac("helper").1
        case "tap" where d.count == 2: point(d[0], d[1]).tap()
        case "press" where d.count == 3: point(d[0], d[1]).press(forDuration: d[2])
        case "drag" where d.count == 5:
            let wide = Double(springboard.frame.width), high = Double(springboard.frame.height)
            let way = hypot((d[2] - d[0]) * wide, (d[3] - d[1]) * high), speed = CGFloat(max(50.0, way / max(0.1, d[4])))
            point(d[0], d[1]).press(forDuration: 0.1, thenDragTo: point(d[2], d[3]), withVelocity: XCUIGestureVelocity(rawValue: speed), thenHoldForDuration: 0.1)
        case "type":   // without a keyboard typeText fails the whole test
            guard maps.keyboards.firstMatch.exists else { return "no keyboard, nothing typed" }
            let field = popup(in: maps)?.textFields.firstMatch
            (field?.exists == true ? field! : maps).typeText(a.joined(separator: " "))
        case "open": if let u = URL(string: a.joined()) { XCUIDevice.shared.system.open(u) }
        case "activate": maps.activate()
        case "slow": return mac("slow").1
        case "pinch" where d.count == 2: maps.pinch(withScale: CGFloat(d[0]), velocity: CGFloat(d[1]))   // scale < 1 = zoom out
        case "shot" where a.count == 1: return mac("shot/" + a[0]).1   // one still picture, never while filming
        default: return "unknown: \(verb) \(a)"
        }
        return "done \(verb)"
    }

    func screen() -> String {
        let alert = springboard.alerts.firstMatch.exists ? "== ALERT\n" + springboard.alerts.firstMatch.debugDescription : ""
        return "size \(springboard.frame.width) \(springboard.frame.height)\n" + alert + (maps.state == .runningForeground ? "== MAPS\n" + maps.debugDescription : "== HOME\n" + springboard.debugDescription)
    }

    func testFilm() {
        continueAfterFailure = true
        maps.activate(); Thread.sleep(forTimeInterval: 3)
        var last = Int(mac("seq").1) ?? 0
        send("homeicon-ready-\(Int(Date().timeIntervalSince1970)).txt", "ready after \(last)\nHELPER \(mac("helper").1)\n" + screen())
        var quiet = Date()
        while Date().timeIntervalSince(quiet) < 20 * 60 {
            let line = get(box + "/trackers/static/homeiconcmd.txt?t=\(Date().timeIntervalSince1970)", 8).1.split(separator: "\n").first.map(String.init) ?? ""
            let p = line.split(separator: " ").map(String.init)
            guard p.count >= 4, let seq = Int(p[0]), seq > last else { Thread.sleep(forTimeInterval: 1); continue }
            last = seq; quiet = Date(); _ = mac("seq/\(seq)")
            if p[3] == "quit" { send("homeicon-\(seq).txt", "quit"); _ = mac("seq/quit"); return }
            let film = p[1] != "-"
            var said = film ? "start: \(mac("start/" + p[1]).1); " : ""
            if film { Thread.sleep(forTimeInterval: 1) }
            said += run(p[3], Array(p.dropFirst(4)))
            Thread.sleep(forTimeInterval: Double(p[2]) ?? 1)
            if film { said += "; stop: " + mac("stop/" + p[1]).1 }
            send("homeicon-\(seq).txt", "result: \(said)\n" + screen())
        }
        _ = mac("seq/quit")
    }
}
