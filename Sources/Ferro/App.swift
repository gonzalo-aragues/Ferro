import AppKit
import ServiceManagement

@main
enum FerroMain {
    static let delegate = AppDelegate()
    static func main() {
        let app = NSApplication.shared
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshot.run(dir: CommandLine.arguments[i + 1])
            return
        }
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notch: NotchController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        notch = NotchController()
        notch.start()
        // Dev flag: `--open <tab>` opens the island on a tab at launch (handy for checking the real glass).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open") {
            let tab = i + 1 < args.count ? IslandTab(rawValue: args[i + 1]) : nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if let tab { self?.notch.model.tab = tab }
                self?.notch.setExpanded(true, sticky: true)
            }
        }
    }

    /// No menu bar icon: opening Ferro again (Finder, Spotlight, Dock) opens the island instead.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        notch.setExpanded(true, sticky: true)
        return false
    }
}

/// Launch at Login, toggled from the island's right-click menu.
enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { NSSound.beep() }
    }
}
