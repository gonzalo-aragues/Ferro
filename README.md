# Ferro

A macOS app that turns the notch into an interactive "dynamic island" with a ferrofluid animation.

## Features

- **Ferrofluid**: a pool of realistic ferrofluid along the bottom of the open island, rendered on the GPU. Spikes rise on a hexagonal lattice once the field passes a threshold, like real ferrofluid; your cursor is the magnet (spikes grow and lean toward it), and music, Claude working or a file drag raise the field. The liquid is glossy black, lit by reflecting a studio light setup, and the pool mirrors the spikes.

- **Music**: shows what's playing in Music or Spotify, with playback controls and lyrics, on clear dark-grey Liquid Glass that lets your desktop blur through and the cover's colour glow out. **★ Favorite**: in Apple Music it sets the song's real Favorite (synced with your library); Spotify doesn't let apps like songs, so those are saved in Ferro instead. Right-click the star to play or remove them. The **Music / Spotify** button opens the app that's playing; for Apple Music it goes straight to Now Playing (needs Accessibility permission for Ferro the first time).
- **Shelf**: drag files onto the notch to keep them close at hand.
- **Clipboard**: clipboard history (skips items that password managers mark as concealed).
- **Claude**: a live view of Claude Code while it works, styled like its terminal: the current prompt, each tool call and its result, the task list, and the spinner with elapsed time and tokens. The collapsed notch shows a live activity while Claude is working and flashes "Done" when it finishes. It reads the session logs Claude Code already keeps in `~/.claude/projects`, so it needs no setup.
- **Claude usage**: under the Claude tab, your plan's 5-hour session and weekly limits, with % used, % left and when each resets. Ferro asks Claude for these numbers using the Claude Code login already in your Keychain (it only reads it, never renews it). As a backup, [`scripts/ferro-statusline.sh`](scripts/ferro-statusline.sh) can be your Claude Code status line: it saves the official usage numbers Claude Code reports, and Ferro shows whichever is newer. Setup instructions are at the top of the script. While Claude works, the usage also appears on the spinner line in the Claude tab and in the closed notch, which cycles between task progress, session % and weekly %.
- **Tools**: a focus timer (5, 15 or 25 minutes, or click the time and type any duration: `45`, `1h30`, `2:30`, `90s`), a camera mirror (active only while it's open) and a scratchpad.
- No menu bar icon: right-click the island for **Launch at Login** and **Quit Ferro**. Opening Ferro again while it runs opens the island.

## Requirements

- macOS 26 or later
- Swift 6.2

## Build

```bash
./build.sh
```

This produces `build/Ferro.app` (ad-hoc signed). Double-click it to open, or run:

```bash
open build/Ferro.app
```

## Developer flags

```bash
build/Ferro.app/Contents/MacOS/Ferro --snapshot <dir>   # render every tab to PNGs offscreen
open build/Ferro.app --args --open claude              # launch with the island open on a tab
```
