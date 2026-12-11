<div align="center">

# 🌊 Tide

**An audio-reactive media visualizer for the Omarchy bar — playback, artwork and synced lyrics in one capsule.**

[![License](https://img.shields.io/badge/license-MIT-2ea44f?style=flat-square)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Omarchy-6aa6f8?style=flat-square)](https://omarchy.org/)
[![Quickshell](https://img.shields.io/badge/Quickshell-0.3.x-1f6feb?style=flat-square)](https://quickshell.org/)
[![PipeWire](https://img.shields.io/badge/audio-PipeWire-e5484d?style=flat-square)](https://pipewire.org/)

</div>

Tide lives in your bar as a small, living waveform: it breathes with the music, opens into a full player when you click it, and can hand the current track's lyrics to a second, independently positioned widget. It talks to any MPRIS player and reads real PipeWire peak levels, so the animation follows what you actually hear rather than a fixed loop.

<div align="center">
  <img src="preview.webp" alt="Tide player popup open over the Omarchy desktop, with the bar capsule showing the current track" width="860">
</div>

## ✨ Features

| | |
|---|---|
| 🌊 **Five visualizer modes** | `wave`, `bars`, `dots`, `particles` and `pulse`, all driven by the active player's live audio level. |
| 🎛 **Floating player** | Album-art backdrop, seekable waveform, transport controls, per-app volume vial and a source switcher that hands playback over when you change players. |
| 🎤 **Synced lyrics** | A companion bar widget fetching from LRCLIB: duration-ranked matching, per-word highlighting, multi-timestamp LRC support, automatic fold-away when no lyrics exist. |
| 💾 **Persistent settings** | Visualizer mode and text visibility are stored per widget in `~/.config/omarchy/shell.json` and survive restarts. |
| 🔌 **Scriptable** | Every action is reachable over IPC — transport, volume, source switching, visualizer mode. |
| 🩹 **Honest audio levels** | When a stream exposes no usable channel map (Spotify), the meter falls back to the default sink monitor instead of freezing at zero — and stays off on Bluetooth to avoid A2DP→HFP profile switching. |

## 🚀 Install

```bash
# 1. Clone and enable the plugin
omarchy plugin add https://github.com/elliotalien/tide --enable

# 2. Install the Tide Lyrics companion (the plugin manager only clones)
~/.config/omarchy/plugins/io.github.elliotalien.tide/install.sh
```

The installer validates both manifests, places **Tide** and **Tide Lyrics** in your bar, installs the `omarchy-flow` terminal helper and disables the stock `omarchy.media` widget so the two services don't compete.

## 📋 Requirements

| Dependency | Needed for |
|---|---|
| **Omarchy** with Quickshell 0.3.x | The shell plugin API Tide is built against |
| **PipeWire** | Per-app volume and the audio-level meter |
| `curl` | Fetching and validating cover art |
| `python3` | Artwork validation and the `pw-record` peak fallback |
| Network access to `lrclib.net` | The Tide Lyrics widget |
| `mpv` *(optional)* | The installer enables mpv's MPRIS script when mpv is present |

## 🗑 Uninstall

```bash
~/.config/omarchy/plugins/io.github.elliotalien.tide/uninstall.sh
```

What it does, in order:

1. Moves both plugin folders to hidden, timestamped siblings (`.io.github.elliotalien.tide.bak.<timestamp>`) instead of deleting them — your edits and git history survive.
2. Removes `~/.local/bin/omarchy-flow`, but only if that file is Tide's helper.
3. Removes both widgets from the bar, re-adds the stock `omarchy.media` widget, and re-enables it in `disabledPlugins`. It also drops Tide's dangling `cloneSourceRestores` entry.
4. Restarts the shell.

It deliberately leaves the artwork cache (`~/.cache/omarchy/tide/`) and the `.bak.*` plugin folders behind; delete those once you're satisfied. The stock media widget is re-inserted in the `left` section (after `omarchy.workspaces`, or appended when that anchor is missing), so you may want to move it back to where it used to sit.

If you already deleted the plugin folder by hand, the same result is one edit of `~/.config/omarchy/shell.json`: remove `io.github.elliotalien.tide` and `io.github.elliotalien.tide-lyrics` from `bar.layout`, re-add `{"id": "omarchy.media"}` and drop `omarchy.media` from `disabledPlugins`.

## 🎛 Usage

| Gesture | Action |
|---|---|
| **Left click** | Open the player popup |
| **Right click** | Toggle the track text on the bar |
| **Middle click** | Play / pause |
| **Scroll** | Previous / next track |

The popup carries artwork, a click-to-seek waveform, transport buttons, a hover volume vial and one tile per detected source. The lyrics button opens **Tide Lyrics** beside it.

### Terminal

Change the visualizer without touching a file — the helper talks to the running shell over IPC, so it applies instantly and persists:

```bash
omarchy-flow                  # show the current mode and text setting
omarchy-flow bars             # wave | bars | dots | particles | pulse
omarchy-flow text off         # hide the track text, leave only the wave
```

`sparks` is accepted as an alias for `particles`.

## 📦 Project layout

```
io.github.elliotalien.tide/
├── BarWidget.qml          bar capsule, popup and visualizer canvases
├── Service.qml            MPRIS + PipeWire service (single source of truth)
├── MediaModel.js          pure helpers: matching, cleaning, artwork, lyrics queries
├── manifest.json          plugin manifest (service + bar widget)
├── bin/omarchy-flow       terminal helper for changing the visualizer
├── lyrics-mic.svg         lyrics button glyph
├── install.sh             installer, also drops the lyrics companion
├── update.sh              syncs local checkout changes into ~/.config/omarchy/plugins/
├── uninstall.sh           removes both plugins and restores the stock widget
├── scripts/configure_bar.py   shared shell.json layout editor
└── companions/synced-lyrics/  Tide Lyrics widget + manifest template
```

## 📄 License

[MIT](LICENSE) — the original copyright notices are retained.

Spotify controls use the running player's standard MPRIS interface; no subscription features are involved.
