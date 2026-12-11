import AppKit
import SwiftUI

enum PlayerSource: String {
    case none, music, spotify, system
    var bundleID: String? {
        switch self {
        case .music: "com.apple.Music"
        case .spotify: "com.spotify.client"
        default: nil
        }
    }
}

struct NowPlayingSnapshot {
    var source: PlayerSource
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var elapsed: Double
    var playing: Bool
    var artworkData: Data?
    var artworkURL: URL?
    var favorited: Bool? = nil   // Music only: the track's real "favorited" flag
    var trackURI: String? = nil  // Spotify only: spotify:track:…, so saved favorites can be replayed
}

/// A song favorited in Ferro (for players that don't let apps like songs, e.g. Spotify).
struct FavoriteSong: Codable, Identifiable, Equatable {
    var title: String
    var artist: String
    var album: String
    var source: String
    var uri: String?
    var added: Date
    var id: String { "\(title)|\(artist)" }
}

/// Now-playing state. Uses AppleScript for Music/Spotify (reliable on current macOS) and
/// falls back to the private MediaRemote framework for everything else.
final class MediaController: ObservableObject {
    @Published private(set) var source: PlayerSource = .none
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    @Published private(set) var duration: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent: Color = Color(white: 0.85)
    @Published private(set) var lyrics: [LyricLine] = []
    @Published var volume: Double = 0.5
    @Published private(set) var isFavorite = false
    /// Songs favorited in Ferro itself, newest first.
    @Published private(set) var savedFavorites: [FavoriteSong] = []

    /// Music syncs favorites with your library; other players keep them in Ferro.
    var favoritesSyncToPlayer: Bool { source == .music }

    private var elapsedAnchor: Double = 0
    private var anchorDate = Date()
    private var trackKey = ""
    private let queue = DispatchQueue(label: "ferro.media", qos: .userInitiated)
    private let remote = MediaRemoteBridge()
    private var pollTimer: Timer?
    private var scriptCache: [String: NSAppleScript] = [:]
    private var trackURI: String?
    private var demo = false
    private var favoriteGeneration = 0
    /// After a tap, polls that still report the old value are ignored until this time (or until they agree).
    private var favoriteHoldUntil = Date.distantPast
    private static let favoritesFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ferro/favorites.json")

    var hasTrack: Bool { !title.isEmpty }

    init() {
        loadSavedFavorites()
        schedule(1.5)
        refresh()
        refreshVolume()
    }

    func setFastPolling(_ fast: Bool) {
        schedule(fast ? 0.75 : 1.5)
        if fast { refresh(); refreshVolume() }
    }

    private func schedule(_ interval: TimeInterval) {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func elapsed(at date: Date = Date()) -> Double {
        guard isPlaying else { return elapsedAnchor }
        let e = elapsedAnchor + date.timeIntervalSince(anchorDate)
        return duration > 0 ? min(e, duration) : e
    }

    func lyricIndex(at date: Date) -> Int? {
        let t = elapsed(at: date) + 0.3
        return lyrics.lastIndex { $0.time <= t }
    }

    // MARK: Polling

    func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let snap = self.fetchSnapshot()
            DispatchQueue.main.async { self.apply(snap) }
        }
    }

    private func isRunning(_ id: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    private func fetchSnapshot() -> NowPlayingSnapshot? {
        var candidates: [NowPlayingSnapshot] = []
        if isRunning("com.spotify.client"), let d = run(Self.spotifyScript), let s = parse(d, .spotify) {
            candidates.append(s)
        }
        if isRunning("com.apple.Music"), let d = run(Self.musicScript), let s = parse(d, .music) {
            candidates.append(s)
        }
        if let playing = candidates.first(where: { $0.playing }) { return playing }
        if let mr = remote.snapshot(), !mr.title.isEmpty, mr.playing || candidates.isEmpty { return mr }
        return candidates.first
    }

    private func parse(_ d: NSAppleEventDescriptor, _ src: PlayerSource) -> NowPlayingSnapshot? {
        guard d.numberOfItems >= 6, let state = d.atIndex(1)?.stringValue, state != "stopped" else { return nil }
        var dur = d.atIndex(5)?.doubleValue ?? 0
        if src == .spotify { dur /= 1000 }
        var art: URL?
        var fav: Bool?
        var uri: String?
        if src == .spotify {
            if d.numberOfItems >= 7, let s = d.atIndex(7)?.stringValue { art = URL(string: s) }
            if d.numberOfItems >= 8 { uri = d.atIndex(8)?.stringValue }
        } else if src == .music, d.numberOfItems >= 7 {
            fav = d.atIndex(7)?.booleanValue
        }
        return NowPlayingSnapshot(
            source: src,
            title: d.atIndex(2)?.stringValue ?? "",
            artist: d.atIndex(3)?.stringValue ?? "",
            album: d.atIndex(4)?.stringValue ?? "",
            duration: dur,
            elapsed: d.atIndex(6)?.doubleValue ?? 0,
            playing: state == "playing",
            artworkData: nil, artworkURL: art, favorited: fav, trackURI: uri)
    }

    private func apply(_ s: NowPlayingSnapshot?) {
        if demo { return }
        guard let s, !s.title.isEmpty else {
            if hasTrack { clear() }
            return
        }
        if source != s.source { source = s.source }
        if isPlaying != s.playing { isPlaying = s.playing }
        elapsedAnchor = s.elapsed
        anchorDate = Date()
        let key = "\(s.title)|\(s.artist)"
        if key != trackKey {
            trackKey = key
            favoriteHoldUntil = .distantPast
            title = s.title
            artist = s.artist
            album = s.album
            lyrics = []
            loadArtwork(s)
            loadLyrics(s)
        }
        if duration != s.duration { duration = s.duration }
        trackURI = s.trackURI
        let fav = s.source == .music ? (s.favorited ?? false) : savedFavorites.contains { $0.id == key }
        if fav != isFavorite, Date() >= favoriteHoldUntil { isFavorite = fav }
        if fav == isFavorite { favoriteHoldUntil = .distantPast }
    }

    private func clear() {
        trackKey = ""; title = ""; artist = ""; album = ""
        isPlaying = false; duration = 0; artwork = nil; lyrics = []; isFavorite = false; trackURI = nil
        source = .none; accent = Color(white: 0.85)
    }

    private func loadArtwork(_ s: NowPlayingSnapshot) {
        let key = trackKey
        if let d = s.artworkData, let img = NSImage(data: d) { setArtwork(img); return }
        queue.async { [weak self] in
            guard let self else { return }
            var data: Data?
            if let url = s.artworkURL { data = try? Data(contentsOf: url) }
            else if s.source == .music { data = self.run(Self.musicArtScript)?.data }
            let img = data.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async { if self.trackKey == key { self.setArtwork(img) } }
        }
    }

    private func setArtwork(_ img: NSImage?) {
        artwork = img
        accent = img?.accentColor ?? Color(white: 0.85)
    }

    private func loadLyrics(_ s: NowPlayingSnapshot) {
        let key = trackKey
        Task { [weak self] in
            let lines = await LyricsService.fetch(title: s.title, artist: s.artist, album: s.album, duration: s.duration)
            await MainActor.run {
                guard let self, self.trackKey == key else { return }
                self.lyrics = lines
            }
        }
    }

    // MARK: Commands

    func togglePlay() {
        let e = elapsed()
        isPlaying.toggle()
        elapsedAnchor = e; anchorDate = Date()
        command("playpause", mr: 2)
    }
    func next() { command("next track", mr: 4) }
    func previous() { command("previous track", mr: 5) }

    func seek(to t: Double) {
        elapsedAnchor = t; anchorDate = Date()
        let src = source
        queue.async { [weak self] in
            if let id = src.bundleID {
                _ = self?.run("tell application id \"\(id)\" to set player position to \(t)", cache: false)
            } else {
                self?.remote.setElapsed(t)
            }
        }
    }

    private func command(_ verb: String, mr: UInt32) {
        let src = source
        queue.async { [weak self] in
            guard let self else { return }
            if let id = src.bundleID { _ = self.run("tell application id \"\(id)\" to \(verb)") }
            else { self.remote.send(mr) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
        }
    }

    /// Sample track for `--snapshot`: freezes the controller on it so live polls don't replace it.
    func loadDemo() {
        demo = true
        pollTimer?.invalidate()
        source = .spotify; title = "Midnight Glass"; artist = "Ferro Sessions"; album = "Liquid"
        duration = 214; elapsedAnchor = 81; isPlaying = false; trackKey = "demo"; isFavorite = true
        let img = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { r in
            NSGradient(colors: [NSColor(srgbRed: 0.95, green: 0.35, blue: 0.55, alpha: 1),
                                NSColor(srgbRed: 0.25, green: 0.2, blue: 0.75, alpha: 1)])?.draw(in: r, angle: -45)
            return true
        }
        setArtwork(img)
    }

    // MARK: Favorites

    func toggleFavorite() {
        guard hasTrack else { return }
        let on = !isFavorite
        isFavorite = on
        // Music applies "favorite on" ~4 s late (off is instant), so a quick on→off could be overwritten
        // by the late "on". Remember the latest tap, then re-check once Music settles and write it again if needed.
        favoriteHoldUntil = Date().addingTimeInterval(8)
        favoriteGeneration += 1
        let gen = favoriteGeneration, key = trackKey
        if source == .music {
            let write = "tell application id \"com.apple.Music\" to set favorited of current track to \(on)"
            queue.async { [weak self] in
                guard let self else { return }
                if self.run(write, cache: false) == nil {
                    DispatchQueue.main.async {
                        guard gen == self.favoriteGeneration else { return }
                        self.favoriteHoldUntil = .distantPast
                        self.isFavorite = !on
                        NSSound.beep()
                    }
                    return
                }
                self.queue.asyncAfter(deadline: .now() + 6) { [weak self] in
                    guard let self else { return }
                    let latest = DispatchQueue.main.sync { gen == self.favoriteGeneration && key == self.trackKey }
                    guard latest else { return }
                    let now = self.run("tell application id \"com.apple.Music\" to return favorited of current track",
                                       cache: false)?.booleanValue
                    if now != on { _ = self.run(write, cache: false) }
                }
            }
        } else {
            let song = FavoriteSong(title: title, artist: artist, album: album, source: source.rawValue,
                                    uri: trackURI, added: Date())
            if on { savedFavorites.removeAll { $0.id == song.id }; savedFavorites.insert(song, at: 0) }
            else { savedFavorites.removeAll { $0.id == song.id } }
            storeSavedFavorites()
        }
    }

    func removeSavedFavorite(_ song: FavoriteSong) {
        savedFavorites.removeAll { $0.id == song.id }
        storeSavedFavorites()
        if song.id == trackKey { isFavorite = false }
    }

    /// Plays a song saved in Ferro: Spotify tracks by their URI, anything else by searching Music.
    func play(_ song: FavoriteSong) {
        if let uri = song.uri, uri.hasPrefix("spotify:") {
            queue.async { [weak self] in
                _ = self?.run("tell application id \"com.spotify.client\" to play track \"\(uri)\"", cache: false)
            }
        } else {
            let q = "\(song.title) \(song.artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let url = URL(string: "music://music.apple.com/search?term=\(q)") { NSWorkspace.shared.open(url) }
        }
    }

    private func loadSavedFavorites() {
        guard let data = try? Data(contentsOf: Self.favoritesFile) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        savedFavorites = (try? dec.decode([FavoriteSong].self, from: data)) ?? []
    }

    private func storeSavedFavorites() {
        let list = savedFavorites
        queue.async {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.prettyPrinted]
            guard let data = try? enc.encode(list) else { return }
            try? FileManager.default.createDirectory(at: Self.favoritesFile.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: Self.favoritesFile, options: .atomic)
        }
    }

    func setVolume(_ v: Double) {
        volume = v
        let n = Int((v * 100).rounded())
        queue.async { [weak self] in _ = self?.run("set volume output volume \(n)", cache: false) }
    }

    private func refreshVolume() {
        queue.async { [weak self] in
            guard let self, let d = self.run("output volume of (get volume settings)") else { return }
            let v = Double(d.int32Value) / 100
            DispatchQueue.main.async { self.volume = v }
        }
    }

    func openPlayer(_ id: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        // Apple Music with a song on: go straight to its Now Playing view.
        if id == PlayerSource.music.bundleID, hasTrack {
            queue.async { [weak self] in _ = self?.run(Self.musicNowPlayingScript, cache: false) }
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    /// Opens Music on Window ▸ Now Playing. Clicking that menu needs Accessibility for Ferro (macOS asks once);
    /// without it, Music still opens with the current song selected.
    private static let musicNowPlayingScript = """
    tell application id "com.apple.Music" to activate
    delay 0.3
    try
        tell application "System Events" to tell process "Music"
            click menu item "Now Playing" of menu "Window" of menu bar 1
        end tell
        return "now playing"
    on error
        try
            tell application id "com.apple.Music" to reveal current track
        end try
        return "revealed"
    end try
    """

    // MARK: AppleScript

    /// Must be called on `queue`.
    private func run(_ source: String, cache: Bool = true) -> NSAppleEventDescriptor? {
        let script: NSAppleScript
        if cache, let s = scriptCache[source] { script = s }
        else {
            guard let s = NSAppleScript(source: source) else { return nil }
            var err: NSDictionary?
            s.compileAndReturnError(&err)
            if err != nil { return nil }
            if cache { scriptCache[source] = s }
            script = s
        }
        var err: NSDictionary?
        let r = script.executeAndReturnError(&err)
        return err == nil ? r : nil
    }

    private static let spotifyScript = """
    tell application id "com.spotify.client"
        set ps to player state as string
        if ps is "stopped" then return {ps}
        set t to current track
        -- Ads, podcasts and local files may not report an id; don't let that hide the track.
        try
            set tid to id of t
        on error
            set tid to ""
        end try
        return {ps, name of t, artist of t, album of t, duration of t, player position, artwork url of t, tid}
    end tell
    """

    private static let musicScript = """
    tell application id "com.apple.Music"
        set ps to player state as string
        if ps is "stopped" then return {ps}
        set t to current track
        -- Radio and some streamed tracks can't report "favorited"; don't let that hide the track.
        try
            set fav to favorited of t
        on error
            set fav to false
        end try
        return {ps, name of t, artist of t, album of t, duration of t, player position, fav}
    end tell
    """

    private static let musicArtScript = """
    tell application id "com.apple.Music" to get raw data of artwork 1 of current track
    """
}

// MARK: - MediaRemote (private framework)

final class MediaRemoteBridge {
    private typealias GetInfoFn = @convention(c) (DispatchQueue, @escaping @convention(block) (NSDictionary?) -> Void) -> Void
    private typealias SendFn = @convention(c) (UInt32, NSDictionary?) -> Bool
    private typealias SetElapsedFn = @convention(c) (Double) -> Void

    private var getInfo: GetInfoFn?
    private var sendFn: SendFn?
    private var setElapsedFn: SetElapsedFn?

    init() {
        let url = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/MediaRemote.framework") as CFURL
        guard let b = CFBundleCreate(kCFAllocatorDefault, url) else { return }
        if let p = CFBundleGetFunctionPointerForName(b, "MRMediaRemoteGetNowPlayingInfo" as CFString) {
            getInfo = unsafeBitCast(p, to: GetInfoFn.self)
        }
        if let p = CFBundleGetFunctionPointerForName(b, "MRMediaRemoteSendCommand" as CFString) {
            sendFn = unsafeBitCast(p, to: SendFn.self)
        }
        if let p = CFBundleGetFunctionPointerForName(b, "MRMediaRemoteSetElapsedTime" as CFString) {
            setElapsedFn = unsafeBitCast(p, to: SetElapsedFn.self)
        }
    }

    func send(_ cmd: UInt32) { _ = sendFn?(cmd, nil) }
    func setElapsed(_ t: Double) { setElapsedFn?(t) }

    func snapshot() -> NowPlayingSnapshot? {
        guard let getInfo else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var result: NowPlayingSnapshot?
        getInfo(DispatchQueue.global(qos: .userInitiated)) { info in
            defer { sem.signal() }
            guard let d = info as? [String: Any],
                  let title = d["kMRMediaRemoteNowPlayingInfoTitle"] as? String else { return }
            let rate = d["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double ?? 0
            var el = d["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double ?? 0
            if rate > 0, let ts = d["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date {
                el += Date().timeIntervalSince(ts) * rate
            }
            result = NowPlayingSnapshot(
                source: .system, title: title,
                artist: d["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? "",
                album: d["kMRMediaRemoteNowPlayingInfoAlbum"] as? String ?? "",
                duration: d["kMRMediaRemoteNowPlayingInfoDuration"] as? Double ?? 0,
                elapsed: el, playing: rate > 0,
                artworkData: d["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data, artworkURL: nil)
        }
        _ = sem.wait(timeout: .now() + 0.6)
        return result
    }
}

extension NSImage {
    /// Average colour, pushed brighter/more saturated so it reads on black.
    var accentColor: Color? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = 8
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard ok else { return nil }
        var r = 0.0, g = 0.0, b = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            r += Double(px[i]); g += Double(px[i + 1]); b += Double(px[i + 2])
        }
        let n = Double(side * side) * 255
        let c = NSColor(srgbRed: r / n, green: g / n, blue: b / n, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return Color(hue: h, saturation: min(1, s * 1.35 + 0.08), brightness: max(0.78, v))
    }
}
