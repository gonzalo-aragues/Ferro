import SwiftUI

struct MusicPanel: View {
    @EnvironmentObject var media: MediaController

    var body: some View {
        if media.hasTrack { player } else { empty }
    }

    private var player: some View {
        HStack(alignment: .top, spacing: 18) {
            Artwork(image: media.artwork, accent: media.accent, playing: media.isPlaying)
                .frame(width: 128, height: 128)
                .background {
                    // The cover's colour glowing out through the glass.
                    RadialGradient(colors: [media.accent.opacity(media.isPlaying ? 0.5 : 0.28),
                                            media.accent.opacity(media.isPlaying ? 0.18 : 0.1), .clear],
                                   center: .center, startRadius: 50, endRadius: 135)
                        .frame(width: 280, height: 280)
                        .blendMode(.plusLighter)
                        .allowsHitTesting(false)
                        .animation(.easeInOut(duration: 0.6), value: media.isPlaying)
                }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.title)
                            .font(.system(size: 17, weight: .semibold))
                            .lineLimit(1)
                        Text(media.artist)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    OpenPlayerButton(source: media.source)
                }
                LyricLineView()
                    .padding(.top, 8)
                Spacer(minLength: 6)
                Scrubber()
                HStack(spacing: 10) {
                    // One container so the buttons' glass melts together like a single liquid piece.
                    GlassEffectContainer(spacing: 14) {
                        HStack(spacing: 10) {
                            GlassIconButton(symbol: "backward.fill", size: 34) { media.previous() }
                            GlassIconButton(symbol: media.isPlaying ? "pause.fill" : "play.fill", size: 42, prominent: true) {
                                media.togglePlay()
                            }
                            GlassIconButton(symbol: "forward.fill", size: 34) { media.next() }
                            FavoriteButton()
                        }
                    }
                    Spacer(minLength: 12)
                    VolumeControl()
                }
                .padding(.top, 4)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            EmptyState(symbol: "waveform", title: "Nothing playing", subtitle: "Start something and it shows up here")
                .frame(maxHeight: 90)
            HStack(spacing: 8) {
                PillButton(title: "Music", symbol: "music.note") { media.openPlayer("com.apple.Music") }
                if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil {
                    PillButton(title: "Spotify", symbol: "dot.radiowaves.left.and.right") { media.openPlayer("com.spotify.client") }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Artwork: View {
    let image: NSImage?
    let accent: Color
    let playing: Bool

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [Color(white: 0.18), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note").font(.system(size: 34, weight: .light)).foregroundStyle(.white.opacity(0.5))
            }
            // Glass sheen
            LinearGradient(colors: [.white.opacity(0.22), .clear, .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                .blendMode(.plusLighter)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .shadow(color: accent.opacity(playing ? 0.55 : 0.2), radius: playing ? 22 : 10, y: 6)
        .scaleEffect(playing ? 1 : 0.93)
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: playing)
        .animation(.easeInOut(duration: 0.4), value: image)
    }
}

/// Opens the app that's playing (Apple Music or Spotify), from the Music tab.
struct OpenPlayerButton: View {
    @EnvironmentObject var media: MediaController
    let source: PlayerSource
    @State private var hover = false

    var body: some View {
        if let id = source.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Button { media.openPlayer(id) } label: {
                HStack(spacing: 5) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 16, height: 16)
                    Text(source == .spotify ? "Spotify" : "Music")
                        .font(.system(size: 11, weight: .semibold))
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9, weight: .bold))
                        .opacity(hover ? 1 : 0.6)
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(.leading, 5).padding(.trailing, 9).padding(.vertical, 4)
                .contentShape(Capsule())
            }
            .buttonStyle(PressScale())
            .ferroGlass(Capsule(), tint: 0.35, interactive: true)
            .scaleEffect(hover ? 1.05 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hover)
            .onHover { hover = $0 }
            .help(source == .spotify ? "Open Spotify" : "Open Apple Music on Now Playing")
        }
    }
}

struct LyricLineView: View {
    @EnvironmentObject var media: MediaController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { tl in
            let idx = media.lyricIndex(at: tl.date)
            Group {
                if let idx, media.lyrics.indices.contains(idx) {
                    Text(media.lyrics[idx].text)
                        .id(idx)
                        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                removal: .move(edge: .top).combined(with: .opacity)))
                } else if !media.album.isEmpty {
                    Text(media.album).foregroundStyle(.white.opacity(0.35)).id(-1)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(LinearGradient(colors: [.white, media.accent], startPoint: .leading, endPoint: .trailing))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: idx)
        }
        .frame(height: 34, alignment: .top)
        .clipped()
    }
}

struct Scrubber: View {
    @EnvironmentObject var media: MediaController
    @State private var scrub: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { tl in
            let el = scrub ?? media.elapsed(at: tl.date)
            let dur = max(media.duration, 0.001)
            VStack(spacing: 2) {
                GlassSlider(value: el / dur, tint: media.accent,
                            onChange: { scrub = $0 * dur },
                            onCommit: { media.seek(to: $0 * dur); scrub = nil })
                HStack {
                    Text(Self.fmt(el))
                    Spacer()
                    Text("-" + Self.fmt(max(0, media.duration - el)))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.45))
            }
        }
    }

    static func fmt(_ t: Double) -> String {
        guard t.isFinite else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct VolumeControl: View {
    @EnvironmentObject var media: MediaController

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: media.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                  variableValue: media.volume)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 18)
            GlassSlider(value: media.volume, tint: .white, onChange: { media.setVolume($0) })
                .frame(width: 92)
        }
    }
}

/// ★ for the current song. Apple Music: sets the track's real Favorite (syncs with your library).
/// Spotify and other players don't let apps like songs, so those are saved in Ferro (right-click for the list).
struct FavoriteButton: View {
    @EnvironmentObject var media: MediaController
    @State private var bounce = 0
    @State private var hover = false
    static let blue = Color(red: 0.25, green: 0.6, blue: 1)

    var body: some View {
        Button {
            media.toggleFavorite()
            bounce += 1
        } label: {
            Image(systemName: media.isFavorite ? "star.fill" : "star")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(media.isFavorite ? Self.blue : .white)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: bounce)
                .shadow(color: media.isFavorite ? Self.blue.opacity(0.8) : .clear, radius: 6)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .ferroGlass(Circle(), tint: 0.4, interactive: true)
        .scaleEffect(hover ? 1.06 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hover)
        .onHover { hover = $0 }
        .help(media.favoritesSyncToPlayer
              ? (media.isFavorite ? "Remove from Favorites in Apple Music" : "Favorite in Apple Music")
              : "Save to Ferro's favorites (Spotify doesn't let apps like songs). Right-click for the list.")
        .contextMenu {
            if media.savedFavorites.isEmpty {
                Text("No songs saved in Ferro yet")
            } else {
                Section("Saved in Ferro: click to play") {
                    ForEach(media.savedFavorites.prefix(20)) { song in
                        Button("\(song.title) — \(song.artist)") { media.play(song) }
                    }
                }
                Menu("Remove") {
                    ForEach(media.savedFavorites.prefix(20)) { song in
                        Button("\(song.title) — \(song.artist)") { media.removeSavedFavorite(song) }
                    }
                }
            }
        }
    }
}
