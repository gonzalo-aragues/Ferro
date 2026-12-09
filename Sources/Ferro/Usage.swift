import Foundation

// Claude plan usage: the 5-hour session limit and the weekly limit.
//
// Two sources, freshest wins:
//  1. Live: the same endpoint Claude Code's /usage uses, signed in with the Claude Code login that
//     Claude Code keeps in the Keychain. Ferro only reads the login; it never refreshes or stores it,
//     so it can't sign Claude Code out. If the login has expired it waits until Claude Code renews it.
//  2. Status line: scripts/ferro-statusline.sh saves the `rate_limits` Claude Code passes to its
//     status line to ~/Library/Application Support/Ferro/claude-status.json.

struct UsageWindow: Equatable {
    var used: Double          // percent, 0...100 (can exceed 100 when over the limit)
    var resetsAt: Date?
    var left: Double { max(0, 100 - used) }
}

struct PlanUsage: Equatable {
    enum Source: Equatable { case live, statusLine, demo }
    var session: UsageWindow?
    var weekly: UsageWindow?
    var updated: Date
    var source: Source
}

final class UsageMonitor: ObservableObject {
    @Published private(set) var usage: PlanUsage?
    /// Why live numbers aren't available, shown dimmed under the bars.
    @Published private(set) var note: String?

    private let queue = DispatchQueue(label: "ferro.usage", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var live: PlanUsage?
    private var lastLiveAttempt = Date.distantPast
    private var backoffUntil = Date.distantPast
    private let liveInterval: TimeInterval = 5 * 60
    private var lastNote: String?

    static let statusFile: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ferro/claude-status.json")

    private let demo: Bool

    init(demo: Bool = false) {
        self.demo = demo
        guard demo else { return }
        let now = Date()
        usage = PlanUsage(session: UsageWindow(used: 37, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
                          weekly: UsageWindow(used: 62, resetsAt: now.addingTimeInterval(3 * 86400 + 5 * 3600)),
                          updated: now.addingTimeInterval(-90), source: .demo)
    }

    func start() {
        guard !demo else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 20, leeway: .seconds(2))
        t.setEventHandler { [weak self] in self?.poll(force: false) }
        t.resume()
        timer = t
    }

    /// Called when the Claude tab opens, so the numbers are fresh when you look.
    func refreshSoon() {
        guard !demo else { return }
        queue.async { [weak self] in
            guard let self, Date().timeIntervalSince(self.lastLiveAttempt) > 60 else { return }
            self.poll(force: true)
        }
    }

    private func poll(force: Bool) {
        let now = Date()
        if force || now.timeIntervalSince(lastLiveAttempt) >= liveInterval, now >= backoffUntil {
            lastLiveAttempt = now
            switch fetchLive() {
            case .success(let u): live = u; lastNote = nil
            case .failure(let f): lastNote = f.message
            }
        }
        let note = lastNote
        let fromFile = readStatusFile()
        let best = [live, fromFile].compactMap { $0 }.max { $0.updated < $1.updated }
        DispatchQueue.main.async {
            if self.usage != best { self.usage = best }
            if self.note != note { self.note = note }
        }
    }

    // MARK: Live endpoint

    private func fetchLive() -> Result<PlanUsage, Failure> {
        guard let login = Self.readLogin() else { return .failure(Failure("No Claude Code login found")) }
        if let exp = login.expires, exp < Date() {
            return .failure(Failure("Claude Code login expired · open claude to renew it"))
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 15)
        req.setValue("Bearer \(login.token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("Ferro", forHTTPHeaderField: "User-Agent")

        let sem = DispatchSemaphore(value: 0)
        var result: Result<PlanUsage, Failure> = .failure(Failure("Couldn't reach Claude"))
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            defer { sem.signal() }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200:
                if let data, let u = Self.parseLive(data) { result = .success(u) }
                else { result = .failure(Failure("Unexpected usage response")) }
            case 401, 403:
                result = .failure(Failure("Claude Code login expired · open claude to renew it"))
            case 429:
                self.backoffUntil = Date().addingTimeInterval(15 * 60)
                result = .failure(Failure("Usage check rate-limited, retrying later"))
            default:
                result = .failure(Failure(code == 0 ? "Offline" : "Usage check failed (\(code))"))
            }
        }.resume()
        _ = sem.wait(timeout: .now() + 20)
        return result
    }

    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    private static func readLogin() -> (token: String, expires: Date?)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = obj["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        let expires = (oauth["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        return (token, expires)
    }

    static func parseLive(_ data: Data) -> PlanUsage? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func window(_ key: String) -> UsageWindow? {
            guard let w = obj[key] as? [String: Any], let used = (w["utilization"] as? NSNumber)?.doubleValue else { return nil }
            return UsageWindow(used: used, resetsAt: (w["resets_at"] as? String).flatMap(parseDate))
        }
        let u = PlanUsage(session: window("five_hour"), weekly: window("seven_day"), updated: Date(), source: .live)
        return u.session == nil && u.weekly == nil ? nil : u
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: Status line file

    private func readStatusFile() -> PlanUsage? {
        let url = Self.statusFile
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date,
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rl = obj["rate_limits"] as? [String: Any] else { return nil }
        let now = Date()
        func window(_ key: String) -> UsageWindow? {
            guard let w = rl[key] as? [String: Any], let used = (w["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
            let resets = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            // A window whose reset time has passed no longer says anything about now.
            if let resets, resets < now { return UsageWindow(used: 0, resetsAt: nil) }
            return UsageWindow(used: used, resetsAt: resets)
        }
        let u = PlanUsage(session: window("five_hour"), weekly: window("seven_day"), updated: mtime, source: .statusLine)
        return u.session == nil && u.weekly == nil ? nil : u
    }
}
