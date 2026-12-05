import XCTest
import CoreLocation
#if canImport(XCUIAutomation)
import XCUIAutomation   // Xcode 26 moved the XCUI* types into this module
#endif

/// Drives Apple's own Maps app (com.apple.Maps) in the iOS Simulator through a turn-by-turn trip and saves a screenshot
/// plus the accessibility tree (every element's type, label and frame) at each nav screen, so the Android port can be
/// compared screen by screen. The workflow opens the directions URL before this runs; GPS is moved along the route with
/// XCUIDevice.shared.location. Nothing here fails the run on a missing button: it records what it found instead.
/// Attachment names: <mode>-<nn>-<screen>.png / .tree.txt (mode = light | dark, from TEST_RUNNER_NAVSHOTS_MODE).
final class MapsNavTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let mode = ProcessInfo.processInfo.environment["NAVSHOTS_MODE"] ?? "light"
    var shot = 0
    var course = 0.0

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    // MARK: helpers

    func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }

    func capture(_ name: String) {
        shot += 1
        let tag = String(format: "%@-%02d-%@", mode, shot, name)
        let png = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        png.name = tag + ".png"
        png.lifetime = .keepAlways
        add(png)
        let tree = XCTAttachment(string: maps.debugDescription)
        tree.name = tag + ".tree.txt"
        tree.lifetime = .keepAlways
        add(tree)
        print("NAVSHOT \(tag)")
    }

    func bearing(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let p1 = a.0 * .pi / 180, p2 = b.0 * .pi / 180, dl = (b.1 - a.1) * .pi / 180
        let y = sin(dl) * cos(p2), x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        let d = atan2(y, x) * 180 / .pi
        return d < 0 ? d + 360 : d
    }

    func move(_ p: (Double, Double), speed: Double = 12) {
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(latitude: p.0, longitude: p.1), altitude: 10,
                             horizontalAccuracy: 5, verticalAccuracy: 5, course: course, speed: speed, timestamp: Date())
        XCUIDevice.shared.location = XCUILocation(location: loc)
    }

    /// Walks the route from index a to b (exclusive), one fix a second, screenshot every `every` points.
    func drive(_ a: Int, _ b: Int, every: Int, label: String) {
        let end = min(b, routePoints.count)
        var i = a
        while i < end {
            if i + 1 < routePoints.count { course = bearing(routePoints[i], routePoints[i + 1]) }
            move(routePoints[i])
            pause(1.0)
            if (i - a) % every == every - 1 { capture("\(label)-pt\(i)") }
            i += 1
        }
    }

    /// Taps the first hittable button whose label contains (or equals) one of the words. Returns the label tapped.
    @discardableResult
    func tapButton(_ words: [String], exact: Bool = false, in app: XCUIApplication? = nil) -> String? {
        let target = app ?? maps
        for w in words {
            let pred = exact ? NSPredicate(format: "label ==[c] %@", w) : NSPredicate(format: "label CONTAINS[c] %@", w)
            let q = target.buttons.matching(pred)
            for k in 0..<min(q.count, 6) {
                let e = q.element(boundBy: k)
                if e.exists && e.isHittable { let l = e.label; e.tap(); print("NAVTAP \(l)"); return l }
            }
        }
        print("NAVTAP none of \(words)")
        return nil
    }

    func tapAt(_ x: Double, _ y: Double) {
        maps.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    func clearPrompts() {
        for _ in 0..<3 {
            if tapButton(["Allow While Using App", "Allow Once"], in: springboard) == nil
                && tapButton(["Continue", "Not Now", "OK"], exact: true) == nil { break }
            pause(1.5)
        }
    }

    /// Labels of every button currently on screen (for the log and for exploring panels).
    func buttonLabels() -> [String] {
        let all = maps.buttons.allElementsBoundByIndex
        var out: [String] = []
        for e in all where e.exists && !e.label.isEmpty { out.append(e.label) }
        print("NAVBUTTONS \(out)")
        return out
    }

    func closePanel() {
        if tapButton(["Close", "Done", "Cancel", "Back"], exact: true) == nil {
            maps.swipeDown()
        }
        pause(1.5)
    }

    // MARK: the trip

    func testNavigationScreens() {
        course = bearing(routePoints[0], routePoints[1])
        move(routePoints[0], speed: 0)
        maps.activate()
        pause(8)
        clearPrompts()
        capture("route-preview")
        buttonLabels()

        if tapButton(["Go"], exact: true) == nil { tapButton(["Go", "Start"]) }
        pause(5)
        clearPrompts()
        capture("nav-start")
        buttonLabels()

        drive(1, 16, every: 5, label: "drive-a")

        // the maneuver sign: tap opens the step list (iOS 26 ManeuverList)
        tapAt(0.5, 0.13); pause(2.5)
        capture("sign-tapped")
        buttonLabels()
        tapAt(0.5, 0.13); pause(2)
        capture("sign-tapped-again")

        // the ETA tray: tap / drag up to expand, then every action in it
        tapAt(0.5, 0.94); pause(2.5)
        capture("tray-expanded")
        let tray = buttonLabels()
        let interesting = ["Add Stop", "Share", "Report", "Audio", "Voice", "Sound", "Details", "Settings", "Overview"]
        for word in interesting {
            guard let label = tray.first(where: { $0.localizedCaseInsensitiveContains(word) }) else { continue }
            if tapButton([label], exact: true) == nil { continue }
            pause(2.5)
            capture("tray-" + word.replacingOccurrences(of: " ", with: ""))
            buttonLabels()
            closePanel()
            capture("tray-" + word.replacingOccurrences(of: " ", with: "") + "-closed")
            if !maps.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "End")).firstMatch.exists {
                tapAt(0.5, 0.94); pause(2)
            }
        }
        maps.swipeDown(); pause(2)
        capture("tray-collapsed")

        // right-hand floating buttons (audio, overview, report ...)
        let w = maps.frame.width, h = maps.frame.height
        let side = maps.buttons.allElementsBoundByIndex.filter { $0.exists && $0.frame.minX > w * 0.7 && $0.frame.midY > h * 0.15 && $0.frame.midY < h * 0.75 }
        let sideLabels = side.map { $0.label }
        print("NAVSIDE \(sideLabels)")
        for label in sideLabels where !label.isEmpty {
            if tapButton([label], exact: true) == nil { continue }
            pause(2.5)
            capture("side-" + label.prefix(20).replacingOccurrences(of: " ", with: ""))
            buttonLabels()
            closePanel()
        }

        // pan the map away -> Recenter
        maps.swipeLeft(); pause(2)
        capture("panned")
        buttonLabels()
        tapButton(["Recenter", "Resume"]); pause(2.5)
        capture("recentered")

        drive(16, 60, every: 8, label: "drive-b")

        // leave the route: ~150 m to the right for 12 s -> rerouting
        let p = routePoints[60], q = routePoints[61]
        let b = bearing(p, q) + 90
        for k in 1...12 {
            let d = Double(k) * 15
            let lat = p.0 + d * cos(b * .pi / 180) / 111_320
            let lng = p.1 + d * sin(b * .pi / 180) / (111_320 * cos(p.0 * .pi / 180))
            course = b
            move((lat, lng))
            pause(1)
            if k % 3 == 0 { capture("offroute-\(k)") }
        }
        pause(4)
        capture("after-reroute")

        drive(60, routePoints.count, every: 10, label: "drive-c")
        let last = routePoints[routePoints.count - 1]
        for _ in 0..<6 { move(last, speed: 0); pause(1) }
        capture("arrived")
        buttonLabels()
        pause(5)
        capture("arrived-later")

        if tapButton(["End Route", "End"]) != nil {
            pause(2)
            capture("end-tapped")
            buttonLabels()
            tapButton(["End Route", "End"])
            pause(2)
            capture("ended")
        }
    }
}
