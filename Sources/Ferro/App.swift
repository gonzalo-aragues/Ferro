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
        if let i = CommandLine.arguments.firstIndex(of: "--ferro-test"), i + 1 < CommandLine.arguments.count {
            FerroTest.run(dir: CommandLine.arguments[i + 1])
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
        // Compile the ferrofluid shader now, off the main thread, so the first open doesn't stutter.
        DispatchQueue.global(qos: .utility).async { _ = FerroRenderer.shared }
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
            func ferros(_ v: NSView) -> [FerroMTKView] { ((v as? FerroMTKView).map { [$0] } ?? []) + v.subviews.flatMap(ferros) }
            for f in NSApp.windows.compactMap(\.contentView).flatMap(ferros) {
                print("glass: [\(label)] ferrofluid metal view renderer=\(FerroRenderer.shared != nil) size=\(Int(f.bounds.width))x\(Int(f.bounds.height)) " +
                      "drawable=\(Int(f.drawableSize.width))x\(Int(f.drawableSize.height)) frames=\(f.framesDrawn) paused=\(f.isPaused) opaque=\(f.layer?.isOpaque == true)")
            }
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

/// `Ferro --ferro-test <dir>`: renders the ferrofluid in a few states, large, over a grey backdrop.
enum FerroTest {
    static func run(dir: String) {
        guard let r = FerroRenderer.shared else { print("ferro-test: no Metal renderer"); return }
        let states: [(String, Float, Float, Float, SIMD4<Float>)] = [
            ("calm", 0.22, 0, 0, SIMD4(1, 1, 1, 1)),
            ("music", 0.75, 0, 0, SIMD4(0.95, 0.35, 0.55, 1)),
            ("magnet", 0.22, 1, 320, SIMD4(0.85, 0.5, 0.3, 1)),
            ("music-magnet", 0.75, 1, 200, SIMD4(0.3, 0.5, 1, 1)),
        ]
        // Motion check: a filmstrip of 8 frames, 0.08 s apart, while the magnet sweeps right.
        var strip: [CGImage] = []
        for f in 0..<8 {
            let u = FerroUniforms(size: SIMD2(640, 84), scale: 2, time: 12 + Float(f) * 0.08, energy: 0.75,
                                  magnetX: 220 + Float(f) * 9, magnet: 1, corner: 36, accent: SIMD4(0.3, 0.5, 1, 1))
            if let img = r.image(u) { strip.append(img) }
        }
        if let first = strip.first {
            let w = first.width, h = first.height
            let ctx = CGContext(data: nil, width: w, height: h * strip.count, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 0.32, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h * strip.count))
            for (i, img) in strip.enumerated() { ctx.draw(img, in: CGRect(x: 0, y: h * (strip.count - 1 - i), width: w, height: h)) }
            let url = URL(fileURLWithPath: dir).appendingPathComponent("ferro-filmstrip.png")
            if let out = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, out, nil); CGImageDestinationFinalize(dest)
                print("ferro-test: wrote", url.path)
            }
        }
        for (name, energy, magnet, mx, accent) in states {
            let u = FerroUniforms(size: SIMD2(640, 84), scale: 3, time: 12, energy: energy,
                                  magnetX: mx, magnet: magnet, corner: 36, accent: accent)
            guard let img = r.image(u) else { continue }
            let w = img.width, h = img.height
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 0.32, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            let url = URL(fileURLWithPath: dir).appendingPathComponent("ferro-\(name).png")
            if let out = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, out, nil)
                CGImageDestinationFinalize(dest)
                print("ferro-test: wrote", url.path)
            }
        }
    }
}
