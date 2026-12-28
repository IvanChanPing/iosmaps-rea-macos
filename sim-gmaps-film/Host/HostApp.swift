import SwiftUI

// Host app required by Xcode for a UI test bundle. The tests never use it: they drive com.google.Maps.
@main
struct HostApp: App {
    var body: some Scene { WindowGroup { Text("NavShots host") } }
}
