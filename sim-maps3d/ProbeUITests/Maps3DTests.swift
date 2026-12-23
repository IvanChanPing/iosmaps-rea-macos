import XCTest
import CoreLocation
#if canImport(XCUIAutomation)
import XCUIAutomation   // Xcode 26 moved the XCUI* types into this module
#endif

// iOS Maps 3D look reference + zoom-out-to-globe capture (RUN_PLAN coord/iosmaps/ios-sim-3d-20261205, user go 2026-12-05).
// Every step: lossless PNG + accessibility tree + probe.log line; the whole run is screen-recorded by the workflow.
// Nothing fails on a missing element; it is logged.
final class Maps3DTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    var step = 0
    lazy var tag: String = ProcessInfo.processInfo.environment["RUN_TAG"] ?? "run"
    lazy var outDir: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        addUIInterruptionMonitor(withDescription: "system alerts") { alert in
            for l in ["Don’t Allow", "Don't Allow", "Not Now", "OK", "Allow While Using App"] {
                let b = alert.buttons[l]; if b.exists { b.tap(); return true }
            }
            return false
        }
    }
    func log(_ s: String) {
        print("PROBE: " + s)
        let f = outDir.appendingPathComponent("probe.log"), line = ("[\(tag)] " + s + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line); h.closeFile() } else { try? line.write(to: f) }
    }
    func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }
    func snap(_ name: String) {
        step += 1
        let base = String(format: "%03d_%@", step, name), shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outDir.appendingPathComponent(base + ".png"))
        try? maps.debugDescription.write(to: outDir.appendingPathComponent(base + "_tree.txt"), atomically: true, encoding: .utf8)
        let a = XCTAttachment(screenshot: shot); a.name = base; a.lifetime = .keepAlways; add(a)
        log("snap \(base)")
    }
    func dismissPrompts() {
        let labels = ["Continue", "Allow While Using App", "Allow Once", "Don’t Allow", "Don't Allow", "Not Now", "OK", "Later", "Dismiss"]
        for _ in 0..<6 {
            var tapped = false
            for l in labels { let b = maps.buttons[l]; if b.exists && b.isHittable { b.tap(); log("dismissed '\(l)'"); tapped = true; pause(2) } }
            if !tapped { break }
        }
        maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.015)).tap(); pause(1)
    }
    /// Opens maps:// at a coordinate/zoom, collapses the search sheet so the map fills the screen.
    func openAt(_ ll: String, _ z: Int) {
        maps.terminate(); pause(1)
        XCUIDevice.shared.system.open(URL(string: "maps://?ll=\(ll)&z=\(z)&t=m")!)
        _ = maps.wait(for: .runningForeground, timeout: 30); pause(6)
        for _ in 0..<2 { dismissPrompts() }
        let g = maps.buttons["Card grabber"]
        if g.exists { g.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))); pause(2) }
        log("openAt \(ll) z\(z)"); pause(18)  // tiles + 3D data
    }
    func set3D() {
        let b = maps.buttons["ModeButton3D"]
        if b.waitForExistence(timeout: 10) && b.isHittable { log("3D button label='\(b.label)' value='\(b.value as? String ?? "")'"); b.tap(); pause(15) }
        else { log("ModeButton3D not hittable") }
    }
    var mapView: XCUIElement { maps.maps.firstMatch.exists ? maps.maps.firstMatch : maps.windows.firstMatch }
    func pinch(_ scale: CGFloat, wait: Double = 12) { mapView.pinch(withScale: scale, velocity: scale > 1 ? 1.0 : -1.0); pause(wait) }

    func testA_ColumbusCircle3D() {
        openAt("40.7681,-73.9819", 17); snap("A_flat_z17")
        set3D(); snap("B_3d_z17")
        pinch(1.6); snap("B_3d_zin1")
        pinch(1.6); snap("B_3d_zin2")
        mapView.rotate(CGFloat.pi / 4, withVelocity: 1.0); pause(10); snap("D_3d_rot45")
    }
    func testC_OtherSpots3D() {
        openAt("40.7580,-73.9855", 18); set3D(); snap("C_timessq_3d")
        pinch(1.5); snap("C_timessq_3d_zin")
        openAt("40.7660,-73.9760", 17); set3D(); snap("C_cps_3d")
        pinch(1.5); snap("C_cps_3d_zin")
    }
    // 2026-12-14 look check (owner phone report): The Lake (Central Park) water label/shape + Queens GCP/Northern Blvd
    // road colours. One fresh Maps launch per test (a second maps:// open in one test timed out in run 49328136708).
    func testL1_Lake15() { openAt("40.7766,-73.9707", 15); snap("L_lake_z15") }
    func testL2_Lake14() { openAt("40.7790,-73.9650", 14); snap("L_lake_z14") }
    func testL3_Gcp18() { openAt("40.7535,-73.8528", 18); snap("L_gcp_z18") }
    func testL4_Gcp19() { openAt("40.7535,-73.8528", 19); snap("L_gcp_z19") }
    // 2026-12-21 owner: "zoomed in on buildings to see if it had their numbers and outline". Standard (2D) map close-ups
    // of buildings: Midtown towers and Park Slope brownstones (small houses with street numbers), zoom 17-20, one fresh Maps
    // launch per test. The box checks each shot for building outlines and house/address numbers on the buildings.
    func bldgShot(_ ll: String, _ name: String, _ z: Int) { openAt(ll, z); snap(String(format: "N_%@_z%02d", name, z)) }
    func testN1() { bldgShot("40.7580,-73.9855", "midtown", 17) }
    func testN2() { bldgShot("40.7580,-73.9855", "midtown", 18) }
    func testN3() { bldgShot("40.7580,-73.9855", "midtown", 19) }
    func testN4() { bldgShot("40.7580,-73.9855", "midtown", 20) }
    func testN5() { bldgShot("40.6745,-73.9790", "parkslope", 17) }
    func testN6() { bldgShot("40.6745,-73.9790", "parkslope", 18) }
    func testN7() { bldgShot("40.6745,-73.9790", "parkslope", 19) }
    func testN8() { bldgShot("40.6745,-73.9790", "parkslope", 20) }
    // Owner 2026-12-21 "highway icons wrong and too many": same view as the owner phone shot (Jersey City / Upper Bay).
    func testS1() { bldgShot("40.7000,-74.0700", "shields", 10) }
    func testS2() { bldgShot("40.7000,-74.0700", "shields", 11) }
    // Run just Maps3DTests/testGlobeRoundTrip. Keep the existing location-based
    // tests independent of this launch and never steer its camera with a URL.
    func testGlobeRoundTrip() {
        guard ProcessInfo.processInfo.environment["GLOBE_CAPTURE"] == "1" else { return }
        continueAfterFailure = false
        let grabber = maps.buttons["Card grabber"].firstMatch
        let overlay = maps.otherElements["ControlContainerViewController.OverlayView"].firstMatch
        let monitor = addUIInterruptionMonitor(withDescription: "Maps launch prompts") { [weak self] alert in
            guard let self else { return false }
            self.log("system alert \(alert.label)")
            for title in ["Allow While Using App", "Don’t Allow", "Don't Allow", "Not Now", "OK"] {
                let button = alert.buttons[title].firstMatch
                if button.exists {
                    button.tap()
                    self.snap("dismissed_alert")
                    return true
                }
            }
            return false
        }
        defer { removeUIInterruptionMonitor(monitor) }

        func record(_ name: String) {
            log("\(Date().timeIntervalSince1970) \(name)")
            snap(name)
        }
        maps.launch()
        XCTAssertTrue(maps.wait(for: .runningForeground, timeout: 30))
        record("launch")
        // A neutral tap lets XCTest deliver an interrupting system prompt to the monitor.
        maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.11)).tap()
        record("after_launch_tap")
        for _ in 0..<6 {
            let prompt = maps.buttons.matching(NSPredicate(format: "label IN %@",
                ["Not Now", "Continue", "Allow While Using App", "Don’t Allow", "Don't Allow", "Later", "Dismiss", "OK"] as NSArray)).firstMatch
            guard prompt.waitForExistence(timeout: 2), prompt.isHittable else { break }
            log("dismiss \(prompt.label)")
            prompt.tap()
            record("prompt")
        }
        XCTAssertTrue(grabber.waitForExistence(timeout: 15))
        let lowerEdge = maps.frame.height * 0.8
        for _ in 0..<3 {
            if grabber.frame.minY >= lowerEdge { break }
            grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            record("lower_sheet")
        }
        XCTAssertGreaterThanOrEqual(grabber.frame.minY, lowerEdge)
        XCTAssertTrue(overlay.waitForExistence(timeout: 10))
        record("start")

        func zoom(_ name: String, _ scale: CGFloat) {
            XCTAssertEqual(maps.state, .runningForeground)
            let frame = overlay.frame
            XCTAssertGreaterThan(frame.height, maps.frame.height * 0.6)
            XCTAssertGreaterThan(frame.width, 100)
            if grabber.exists { XCTAssertLessThan(frame.maxY - 50, grabber.frame.minY) }
            log("begin \(name) scale=\(scale) rect=\(frame) time=\(Date().timeIntervalSince1970)")
            overlay.pinch(withScale: scale, velocity: scale < 1 ? -1 : 1)
            record(name)
        }

        // Include repeated attempts beyond the first stationary frame. The image
        // sequence and video establish the observed limit.
        for i in 1...19 { zoom(String(format: "out_%02d", i), 0.45) }
        record("out_settled")
        func drag(_ from: CGFloat, _ to: CGFloat, _ name: String) {
            let a = overlay.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
            let b = overlay.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
            a.press(forDuration: 0.1, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.6)
            record(name)
        }
        drag(0.65, 0.35, "pan_left")
        drag(0.35, 0.65, "pan_back")
        // Small ratios sample the limb leaving the viewport, then cover street scale.
        for i in 1...22 { zoom(String(format: "in_%02d", i), i <= 6 ? 1.3 : 2) }
        record("in_settled")
        log("capture complete")
    }

    // Run just Maps3DTests/testGlobeFling (2026-12-17, iosmaps-core fling + drag-down question).
    // Purpose: film how iOS Maps slows a fling (flat map and globe) at a known lift-off speed, and whether a slow
    // downward drag on the globe changes its size. The workflow records the screen; probe.log has the times.
    // Speeds are XCUIGestureVelocity pixels per second (Apple docs); hold 0 so the finger lifts while moving.
    func testGlobeFling() {
        guard ProcessInfo.processInfo.environment["GLOBE_CAPTURE"] == "1" else { return }
        continueAfterFailure = false
        let grabber = maps.buttons["Card grabber"].firstMatch
        let overlay = maps.otherElements["ControlContainerViewController.OverlayView"].firstMatch
        // Owner 2026-12-17: one recording only - no screenshots in this test, the workflow's screen recording is the
        // only capture. Steps are marked in probe.log with their times.
        func record(_ name: String) {
            log("\(Date().timeIntervalSince1970) \(name)")
        }
        maps.launch()
        XCTAssertTrue(maps.wait(for: .runningForeground, timeout: 30))
        maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.11)).tap()
        for _ in 0..<6 {
            let prompt = maps.buttons.matching(NSPredicate(format: "label IN %@",
                ["Not Now", "Continue", "Allow While Using App", "Don’t Allow", "Don't Allow", "Later", "Dismiss", "OK"] as NSArray)).firstMatch
            guard prompt.waitForExistence(timeout: 2), prompt.isHittable else { break }
            prompt.tap()
        }
        XCTAssertTrue(grabber.waitForExistence(timeout: 15))
        let lowerEdge = maps.frame.height * 0.8
        for _ in 0..<3 {
            if grabber.frame.minY >= lowerEdge { break }
            grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        }
        XCTAssertTrue(overlay.waitForExistence(timeout: 10))
        pause(4)
        record("fling_start")
        // One motion: log begin/end times (video sync), let the slide finish, then a still frame.
        func move(_ name: String, _ from: CGVector, _ to: CGVector, _ speed: XCUIGestureVelocity, hold: Double, settle: Double) {
            let a = overlay.coordinate(withNormalizedOffset: from), b = overlay.coordinate(withNormalizedOffset: to)
            log("begin \(name) time=\(Date().timeIntervalSince1970) from=\(a.screenPoint) to=\(b.screenPoint) speed=\(speed.rawValue)")
            a.press(forDuration: 0.05, thenDragTo: b, withVelocity: speed, thenHoldForDuration: hold)
            log("lift \(name) time=\(Date().timeIntervalSince1970)")
            pause(settle)
            record(name)
        }
        move("fling_flat_left", CGVector(dx: 0.75, dy: 0.5), CGVector(dx: 0.45, dy: 0.5), XCUIGestureVelocity(1500), hold: 0, settle: 5)
        move("fling_flat_down", CGVector(dx: 0.5, dy: 0.35), CGVector(dx: 0.5, dy: 0.55), XCUIGestureVelocity(1500), hold: 0, settle: 5)
        for i in 1...19 {
            overlay.pinch(withScale: 0.45, velocity: -1)
            if i == 19 { record("globe_stop") }
        }
        pause(3)
        record("globe_before_drag")
        move("globe_drag_down_slow", CGVector(dx: 0.5, dy: 0.35), CGVector(dx: 0.5, dy: 0.65), .slow, hold: 0.6, settle: 3)
        move("globe_fling_left", CGVector(dx: 0.75, dy: 0.5), CGVector(dx: 0.45, dy: 0.5), XCUIGestureVelocity(1500), hold: 0, settle: 6)
        move("globe_fling_down", CGVector(dx: 0.5, dy: 0.35), CGVector(dx: 0.5, dy: 0.55), XCUIGestureVelocity(1500), hold: 0, settle: 6)
        log("fling complete")
    }

    // Run just Maps3DTests/testLocationDot (2026-12-23, owner: "use the location dot exactly as iOS"). Films the browse map's own
    // location dot: at rest (pulse), four accuracies, moving with a course, panned away, zoomed out, tilted. The workflow's screen
    // recording is the capture; probe.log has the times. Two stills at the very end give exact colours.
    func testLocationDot() {
        let lat = 40.7711, lon = -73.9742   // Central Park: plain ground around the dot
        func fix(_ dLat: Double, _ dLon: Double, _ acc: Double, course: Double = -1, speed: Double = -1) {
            XCUIDevice.shared.location = XCUILocation(location: CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat + dLat, longitude: lon + dLon),
                altitude: 20, horizontalAccuracy: acc, verticalAccuracy: 5, course: course, speed: speed, timestamp: Date()))
        }
        func mark(_ name: String) { log("\(Date().timeIntervalSince1970) \(name)") }
        fix(0, 0, 5)
        maps.launch()
        _ = maps.wait(for: .runningForeground, timeout: 30); pause(5)
        for _ in 0..<2 { dismissPrompts() }
        let g = maps.buttons["Card grabber"].firstMatch
        for _ in 0..<3 where g.exists && g.frame.minY < maps.frame.height * 0.8 {
            g.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: maps.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))); pause(2)
        }
        for b in maps.buttons.allElementsBoundByIndex.prefix(40) { log("button id='\(b.identifier)' label='\(b.label)' value='\(b.value as? String ?? "")' \(b.frame)") }
        let track = maps.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] 'track' OR identifier CONTAINS[c] 'location' OR label CONTAINS[c] 'tracking' OR label CONTAINS[c] 'my location'")).firstMatch
        mark("track button exists=\(track.exists)")
        if track.exists { track.tap() }
        pause(6); mark("rest acc5"); pause(14)
        for acc in [30.0, 65.0, 200.0, 1000.0] { fix(0, 0, acc); mark("acc \(Int(acc))"); pause(8) }
        fix(0, 0, 5); mark("acc 5 again"); pause(8)
        for i in 1...10 { fix(Double(i) * 0.00009, 0, 5, course: 0, speed: 10); mark("move \(i)"); pause(1) }
        pause(4)
        if track.exists { track.tap(); mark("track second tap value='\(track.value as? String ?? "")'"); pause(8)
            track.tap(); mark("track third tap value='\(track.value as? String ?? "")'"); pause(5) }
        let v = mapView
        v.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: v.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4)))
        mark("panned"); pause(5)
        for i in 1...4 { v.pinch(withScale: 0.4, velocity: -1); mark("zoom out \(i)"); pause(4) }
        if track.exists { track.tap() }; mark("recentre"); pause(8)
        let three = maps.buttons["ModeButton3D"].firstMatch
        if three.exists { three.tap(); mark("3d"); pause(10); snap("dot_3d")
            let two = maps.buttons["ModeButton2D"].firstMatch; if two.exists { two.tap(); mark("2d"); pause(6) } }
        snap("dot_rest")
        mark("dot complete")
    }

    func testE_ZoomOutToGlobe() {
        openAt("40.7681,-73.9819", 17); snap("E_start")
        for k in 1...16 { pinch(0.45, wait: 4); snap(String(format: "E_zoomout_%02d", k)) }
        mapView.swipeLeft(); pause(4); snap("E_globe_spin")
    }
}
