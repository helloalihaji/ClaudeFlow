import AppKit
import Foundation

@main
@MainActor
struct ClaudeFlowMain {
    static func main() {
        if CommandLine.arguments.contains("--inspect") {
            let bridge = ClaudeBridge()
            print(bridge.inspectDiagnosticReport())
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
