import SwiftUI

/// HostApp — empty test host for SafariProbe (UI tests need a host target; the tests drive com.apple.mobilesafari).
@main struct HostApp: App {
    var body: some Scene { WindowGroup { Text("Safari probe host") } }
}
