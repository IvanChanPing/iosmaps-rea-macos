import XCTest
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
    func testE_ZoomOutToGlobe() {
        openAt("40.7681,-73.9819", 17); snap("E_start")
        for k in 1...16 { pinch(0.45, wait: 4); snap(String(format: "E_zoomout_%02d", k)) }
        mapView.swipeLeft(); pause(4); snap("E_globe_spin")
    }
}
