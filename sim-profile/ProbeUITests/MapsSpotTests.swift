import XCTest
#if canImport(XCUIAutomation)
import XCUIAutomation
#endif

// Claude 2026-12-09 (user: render one real tile next to iOS). Opens the stock Apple Maps at one spot and zoom and
// screenshots the map, for a side-by-side with the Android app (iosmaps-native-test, workflow tile-compare-emulator).
// Spot: z17 tile 38596/49267 centre, Manhattan (Flatiron/Chelsea). Env SPOT_URL overrides the maps:// link.
final class MapsSpotTests: XCTestCase {
    let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
    lazy var outDir: URL = {
        let u = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OUT_DIR"] ?? NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    func snap(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outDir.appendingPathComponent(name + ".png"))
        try? maps.debugDescription.write(to: outDir.appendingPathComponent(name + "_tree.txt"), atomically: true, encoding: .utf8)
        let a = XCTAttachment(screenshot: shot); a.name = name; a.lifetime = .keepAlways; add(a)
        print("PROBE: snap \(name)")
    }

    func dismissPrompts() {
        let labels = ["Continue", "Allow While Using App", "Allow Once", "Don't Allow", "Not Now", "OK", "Later", "Dismiss"]
        for _ in 0..<6 {
            var tapped = false
            for l in labels {
                let b = maps.buttons[l]
                if b.exists && b.isHittable { b.tap(); print("PROBE: dismissed '\(l)'"); tapped = true; sleep(2) }
            }
            if !tapped { return }
        }
    }

    func testSpot() throws {
        let url = ProcessInfo.processInfo.environment["SPOT_URL"] ?? "maps://?ll=40.739974,-73.991547&z=17&t=m"
        XCUIDevice.shared.system.open(URL(string: url)!)
        XCTAssertTrue(maps.wait(for: .runningForeground, timeout: 60), "Maps did not start")
        sleep(10); dismissPrompts()
        XCUIDevice.shared.system.open(URL(string: url)!)   // again, in case a prompt ate the first open
        sleep(20); dismissPrompts()
        snap("spot_30s")
        sleep(30)
        snap("spot_60s")
    }
}
