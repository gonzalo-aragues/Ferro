import AppKit
import AVFoundation
import IOKit.ps
import SwiftUI

// MARK: - Battery / charging

final class BatteryMonitor: ObservableObject {
    @Published private(set) var level = 100
    @Published private(set) var charging = false
    @Published private(set) var onAC = false
    @Published private(set) var hasBattery = false
    var onPlug: ((Int) -> Void)?

    private var timer: Timer?
    private var primed = false

    init() {
        read()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.read() }
    }

    private func read() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            hasBattery = true
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let lvl = max > 0 ? cur * 100 / max : cur
            if lvl != level { level = lvl }
            let ch = d[kIOPSIsChargingKey] as? Bool ?? false
            if ch != charging { charging = ch }
            let ac = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            if ac && !onAC && primed { onPlug?(lvl) }
            if ac != onAC { onAC = ac }
        }
        primed = true
    }

    var symbol: String {
        if onAC { return "battery.100percent.bolt" }
        let bucket = [0, 25, 50, 75, 100].min { abs($0 - level) < abs($1 - level) } ?? 100
        return "battery.\(bucket)percent"
    }
}

// MARK: - Focus timer

final class FocusTimer: ObservableObject {
    @Published private(set) var total: TimeInterval
    @Published private(set) var remaining: TimeInterval
    @Published private(set) var running = false
    var onFinish: (() -> Void)?

    private var ticker: Timer?
    private var endDate: Date?

    var progress: Double { total > 0 ? 1 - remaining / total : 0 }

    init() {
        // Remember the last duration you picked, presets and custom alike.
        let saved = UserDefaults.standard.double(forKey: "ferro.timer.total")
        let t = saved > 0 ? saved : 25 * 60
        total = t
        remaining = t
    }

    func start() {
        guard !running else { return }
        if remaining <= 0 { remaining = total }
        endDate = Date().addingTimeInterval(remaining)
        running = true
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    }

    func pause() {
        tick()
        running = false
        ticker?.invalidate()
    }

    func toggle() { running ? pause() : start() }

    func set(minutes: Double) { set(seconds: minutes * 60) }

    func set(seconds: TimeInterval) {
        pause()
        total = min(max(1, seconds.rounded()), 24 * 3600)
        remaining = total
        UserDefaults.standard.set(total, forKey: "ferro.timer.total")
    }

    func reset() { pause(); remaining = total }

    private func tick() {
        guard running, let e = endDate else { return }
        let r = max(0, e.timeIntervalSinceNow)
        if Int(r) != Int(remaining) || r == 0 { remaining = r }
        if r == 0 {
            running = false
            ticker?.invalidate()
            remaining = total
            NSSound(named: "Glass")?.play()
            onFinish?()
        }
    }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Reads a typed duration. A plain number is minutes ("45", "7.5"); clock style follows the display
    /// ("2:30" is 2 min 30 s, "1:30:00" is 1 h 30 min); units work too ("1h30", "1h 30m", "90s", "2 hours").
    static func parse(_ raw: String) -> TimeInterval? {
        let s = raw.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !s.isEmpty else { return nil }
        if let minutes = Double(s) { return minutes > 0 ? minutes * 60 : nil }
        if s.contains(":") {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.allSatisfy({ $0 != nil }) else { return nil }
            let n = parts.map { $0! }
            switch n.count {
            case 2: return n[0] * 60 + n[1]
            case 3: return n[0] * 3600 + n[1] * 60 + n[2]
            default: return nil
            }
        }
        let re = try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*(hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)?\s*"#)
        let ns = s as NSString
        var total: TimeInterval = 0
        var consumed = 0
        var lastUnit: Character?
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            guard m.range.location == consumed else { return nil }   // only numbers and units allowed
            consumed = m.range.location + m.range.length
            let value = Double(ns.substring(with: m.range(at: 1))) ?? 0
            var unit = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)).first : nil
            // A bare number after "1h" means minutes, after "5m" means seconds.
            if unit == nil { unit = lastUnit == "h" ? "m" : (lastUnit == "m" ? "s" : "m") }
            switch unit {
            case "h": total += value * 3600
            case "s": total += value
            default: total += value * 60
            }
            lastUnit = unit
        }
        return consumed == ns.length && total > 0 ? total : nil
    }
}

// MARK: - Camera mirror

final class CameraView: NSView {
    private let session = AVCaptureSession()
    private let preview = AVCaptureVideoPreviewLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        preview.session = session
        preview.videoGravity = .resizeAspectFill
        layer?.addSublayer(preview)
        AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
            if ok { DispatchQueue.main.async { self?.configure() } }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func configure() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.beginConfiguration()
        session.sessionPreset = .medium
        session.addInput(input)
        session.commitConfiguration()
        if let c = preview.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
    }

    override func layout() {
        super.layout()
        preview.frame = bounds
    }

    func stop() {
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
    }
}

struct MirrorView: NSViewRepresentable {
    func makeNSView(context: Context) -> CameraView { CameraView(frame: .zero) }
    func updateNSView(_ nsView: CameraView, context: Context) {}
    static func dismantleNSView(_ nsView: CameraView, coordinator: ()) { nsView.stop() }
}
