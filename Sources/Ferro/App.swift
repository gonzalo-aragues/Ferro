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
        if CommandLine.arguments.contains("--favorite-selftest") {
            FavoriteSelfTest.run()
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
        if args.contains("--glass-selftest") { glassSelfTest() }
    }

    /// Dev flag `--glass-selftest` (with `--open music`): inspects the live window's behind-window blur.
    private func glassSelfTest() {
        func blurs() -> [BehindWindowBlur.MaskedEffectView] {
            func walk(_ v: NSView) -> [BehindWindowBlur.MaskedEffectView] {
                ((v as? BehindWindowBlur.MaskedEffectView).map { [$0] } ?? []) + v.subviews.flatMap(walk)
            }
            return NSApp.windows.compactMap(\.contentView).flatMap(walk)
        }
        func report(_ label: String) {
            let found = blurs()
            print("glass: [\(label)] tab=\(notch.model.tab.rawValue) blur views=\(found.count)")
            for v in found {
                let w = v.window
                var corner = "-", middle = "-"
                if let img = v.maskImage, let rep = img.representations.first,
                   let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   let bmp = Optional(NSBitmapImageRep(cgImage: cg)) {
                    _ = rep
                    let a = { (x: Int, y: Int) in String(format: "%.2f", bmp.colorAt(x: x, y: y)?.alphaComponent ?? -1) }
                    corner = a(bmp.pixelsWide - 2, bmp.pixelsHigh - 2)       // bottom-right corner: should be clear
                    middle = a(bmp.pixelsWide / 2, bmp.pixelsHigh / 2)        // centre: should be solid
                }
                print("glass:   behindWindow=\(v.blendingMode == .behindWindow) material=fullScreenUI:\(v.material == .fullScreenUI) " +
                      "active=\(v.state == .active) alpha=\(String(format: "%.2f", v.alphaValue)) size=\(Int(v.bounds.width))x\(Int(v.bounds.height)) " +
                      "mask corner=\(corner) centre=\(middle) windowVisible=\(w?.isVisible == true) onScreen=\(w?.occlusionState.contains(.visible) == true)")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
            report("music open")
            notch.model.tab = .tools
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                report("switched to tools")
                notch.model.tab = .music
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                    report("back to music")
                    print("glass: done"); fflush(stdout)
                }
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

/// `Ferro --favorite-selftest`: runs the ♥ button's code on the song playing in Music
/// (favorite → check → unfavorite → check) and prints what Music reports. Leaves the song as it was.
enum FavoriteSelfTest {
    static func run() {
        let media = MediaController()
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func musicSays() -> String {
            let src = "tell application id \"com.apple.Music\" to return favorited of current track"
            var err: NSDictionary?
            return NSAppleScript(source: src)?.executeAndReturnError(&err).booleanValue == true ? "true" : "false"
        }
        wait(3)
        guard media.hasTrack, media.source == .music else { print("selftest: no Music track playing"); return }
        let start = media.isFavorite
        print("selftest: \(media.title) | heart=\(start) music=\(musicSays())")
        media.toggleFavorite(); wait(1.5)
        print("selftest: after quick tap 1 | heart=\(media.isFavorite) music=\(musicSays())")
        media.toggleFavorite(); wait(10)
        print("selftest: after tap 2 + settle | heart=\(media.isFavorite) music=\(musicSays())")
        media.toggleFavorite(); wait(10)
        print("selftest: slow tap 3 | heart=\(media.isFavorite) music=\(musicSays())  (expect \(!start))")
        media.toggleFavorite(); wait(4)
        print("selftest: slow tap 4 | heart=\(media.isFavorite) music=\(musicSays())")
        print(media.isFavorite == start && musicSays() == String(start) ? "selftest: PASS, restored" : "selftest: FAIL")
    }
}
