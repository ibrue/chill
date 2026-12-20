import AppKit

@main
@MainActor
enum ChillApp {
    static func main() {
        // Chill owns its windows explicitly through AppDelegate. A SwiftUI App
        // requires at least one permanent Scene; even `Settings { EmptyView() }`
        // leaves an NSHostingView participating in display cycles forever.
        // Starting with AppKit keeps SwiftUI completely absent while the menu
        // popover/settings windows are closed.
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }
}
