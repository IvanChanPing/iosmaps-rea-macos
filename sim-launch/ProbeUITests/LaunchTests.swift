import XCTest
#if canImport(XCUIAutomation)
import XCUIAutomation   // Xcode 26 moved the XCUI* types into this module
#endif

// Records the stock iOS app-open and app-close animations from the home screen (SpringBoard) for frame-by-frame study.
// For each app: tap its home-screen icon, let it settle, close with the home button; tap again, close with a
// swipe up from the bottom edge. Every step is logged with an epoch time so it lines up with the screen recording.
// Missing icons are logged and skipped; nothing fails the run.
final class LaunchTests: XCTestCase {
    let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    lazy var tag: String = ProcessInfo.processInfo.environment["RUN_TAG"] ?? "run"
    lazy var outDir: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    let wanted = ["Settings", "Calendar", "Photos", "Maps", "Files", "Notes", "Reminders", "Clock", "Safari", "Messages"]

    func log(_ s: String) {
        let t = String(format: "%.3f", Date().timeIntervalSince1970)
        print("PROBE: " + s)
        let f = outDir.appendingPathComponent("probe.log"), line = ("[\(tag)] \(t) " + s + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line); h.closeFile() } else { try? line.write(to: f) }
    }
    func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }
    func snap(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: outDir.appendingPathComponent(name + ".png"))
    }
    func home() { XCUIDevice.shared.press(.home); pause(2.5) }

    func testOpenClose() {
        continueAfterFailure = true
        home(); home()                      // twice: lands on page 1 of the home screen
        for i in sb.icons.allElementsBoundByIndex { log("icon '\(i.label)' frame=\(i.frame) hittable=\(i.isHittable)") }
        snap("000_home")
        var n = 0
        for name in wanted {
            let icon = sb.icons[name]
            guard icon.exists, icon.isHittable else { log("skip '\(name)' (not on this page)"); continue }
            n += 1
            for close in ["fling", "fling", "homebutton"] {   // fling first: the recording has ended early before
                log("OPEN \(name) icon=\(icon.frame) close=\(close)")
                icon.tap()
                pause(3.0)
                snap(String(format: "%02d_%@_%@_open", n, name, close))
                if close == "homebutton" {
                    log("CLOSE \(name) via home button")
                    XCUIDevice.shared.press(.home)
                } else {
                    // A quick upward fling with no hold goes Home (card shrinks into the icon); a slow drag that
                    // stops mid-screen opens the app switcher instead (seen in run 47923886204).
                    log("CLOSE \(name) via fling up")
                    let w = sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.995))
                    w.press(forDuration: 0.01, thenDragTo: sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)),
                            withVelocity: .fast, thenHoldForDuration: 0)
                }
                pause(3.0)
                log("CLOSED \(name)")
            }
        }
        log("done apps=\(n)")
    }
}
