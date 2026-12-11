<div align="center">

# 🌊 Tide

**An audio-reactive media visualizer for the Omarchy bar — playback, artwork and synced lyrics in one capsule.**

[![License](https://img.shields.io/badge/license-MIT-2ea44f?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Omarchy-6aa6f8?style=flat-square)](https://omarchy.org/)
[![Quickshell](https://img.shields.io/badge/Quickshell-0.3.x-1f6feb?style=flat-square)](https://quickshell.org/)
[![PipeWire](https://img.shields.io/badge/audio-PipeWire-e5484d?style=flat-square)](https://pipewire.org/)

</div>

Tide lives in your bar as a small, living waveform: it reacts to real audio and volume in real time, opens into a full player when you click it, and expands a synced-lyrics strip beside the capsule on demand. It works generically with any MPRIS media player as well as non-MPRIS PipeWire audio and video apps — with zero hardcoded app lists.

<div align="center">
  <img src="preview.webp" alt="Tide player popup open over the Omarchy desktop, with the bar capsule showing the current track" width="860">
</div>

## ✨ Features

| | |
|---|---|
| 🌊 **Five visualizer modes** | `wave`, `bars`, `dots`, `particles` and `pulse`, driven by a live 8-band PipeWire FFT spectrum and scaled by real system + per-app volume. |
| 🎛 **Floating player** | Album-art backdrop, seekable waveform, transport controls, per-app volume vial and an icon-tile source switcher for every active MPRIS and PipeWire app. |
| 🎤 **Built-in synced lyrics** | Collapsible bar strip fetching from LRCLIB only when you open it: duration-ranked matching, per-word highlighting, multi-timestamp LRC support, automatic fold-away when no lyrics exist. |
| 💾 **Persistent settings** | Visualizer mode and text visibility are stored per widget in `~/.config/omarchy/shell.json` and survive restarts. |
| 🔌 **Scriptable** | Every action is reachable over `omarchy-shell` IPC — transport, volume, source switching, visualizer mode, and lyrics toggle. |
| 🩹 **Honest audio levels** | Captures real 16 kHz PCM via `pw-record --raw` when playing on wired/speaker outputs, settles completely flat on silence or mute, and falls back to `PwNodePeakMonitor` on Bluetooth to avoid A2DP→HFP profile switching. |

## 🚀 Install

```bash
omarchy plugin add https://github.com/elliotalien/tide --enable
```

No post-install script is needed. Omarchy clones Tide, validates its manifest, places it in your bar, and automatically replaces the stock `omarchy.media` widget (because `manifest.json` declares `"clonedFrom": "omarchy.media"`).

### Update

```bash
omarchy plugin update io.github.elliotalien.tide
```

### Uninstall

```bash
omarchy plugin remove io.github.elliotalien.tide
```

Omarchy automatically removes Tide from the bar and restores the stock `omarchy.media` widget. The artwork cache (`~/.cache/omarchy/tide/`) is left behind and can be removed anytime.

## 📋 Requirements

| Dependency | Needed for |
|---|---|
| **Omarchy** with Quickshell 0.3.x | The shell plugin API Tide is built against |
| **PipeWire** (`pw-record`, `pw-dump`) | Per-app volume, stream detection, and live FFT audio visualization |
| **Hyprland** (`hyprctl`) | Targeted background media keys (`XF86AudioPlay`/`Next`/`Prev`) for non-MPRIS apps |
| `curl` | Fetching cover art and on-demand LRCLIB lyrics |
| `python3` | Real-time FFT audio analysis, local cover-art validation, and window lookup |
| Network access to `lrclib.net` | Synced lyrics (only contacted after you click the lyrics button or toggle lyrics via IPC) |

## 🎛 Usage

| Gesture | Action |
|---|---|
| **Left click** | Open the player popup |
| **Right click** | Toggle the track text on the bar |
| **Middle click** | Play / pause |
| **Scroll** | Previous / next track |

The popup carries artwork, a click-to-seek waveform, transport controls, a hover volume vial and one icon tile per detected app. On any source tile: **left-click** switches to it, **middle-click** plays/pauses it, **right-click** mutes/unmutes it, and **scroll** adjusts its volume. Clicking the mic button expands the built-in synced-lyrics strip beside the bar capsule.

### Terminal

Change the visualizer or toggle lyrics over Omarchy's built-in IPC — changes apply instantly and persist in `~/.config/omarchy/shell.json`:

```bash
omarchy-shell flow getMode              # print current visualizer mode
omarchy-shell flow setMode bars         # wave | bars | dots | particles | pulse (sparks = particles)
omarchy-shell flow setShowText off      # on | off
omarchy-shell flow toggleLyrics         # toggle the synced-lyrics strip
```

## 📦 Project layout

```
io.github.elliotalien.tide/
├── BarWidget.qml     bar capsule, built-in synced-lyrics strip, popup and visualizer canvases
├── Service.qml       MPRIS + PipeWire service (single source of truth)
├── MediaModel.js     pure helpers: matching, cleaning, artwork, lyrics queries
├── manifest.json     plugin manifest (service + bar widget)
└── lyrics-mic.svg    lyrics button glyph
```

## 📄 License

[MIT](LICENSE) — the original copyright notices are retained.

Playback controls use each player's standard MPRIS interface (or targeted Hyprland media keys for non-MPRIS apps).
