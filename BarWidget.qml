import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "MediaModel.js" as MediaModel

BarWidget {
  id: root
  moduleName: "io.github.elliotalien.tide"

  property var service: null

  // Circular transport control used by the player popup.
  component TransportButton: BorderSurface {
    id: transportButton
    required property string glyph
    // Optional SVG artwork (file:// url) rendered instead of the font glyph,
    // e.g. Spotify's lyrics-mic icon. Colorized to follow the text colour.
    property string glyphIcon: ""
    // iconExtent must match the paired FONT glyph's ink size (e.g. the
    // volume button next to the lyrics one) or the two read at different
    // sizes on the same row.
    property real iconExtent: primary ? Style.space(18) : Math.round(Style.font.body * 0.9)
    property bool primary: false
    // Secondary buttons can opt out of the outline (e.g. prev/next are shown
    // as bare glyphs); primary is always borderless.
    property bool bordered: true
    // Latched "on" state, e.g. the lyrics mic while its panel is showing.
    property bool active: false
    signal activated()

    // Icon state tokens. Colour alone is not enough to carry on/off: several
    // Omarchy themes set accent == foreground (the shipped default does), so
    // the two states would be pixel-identical. Opacity does the heavy lifting
    // and the accent is the bonus signal on themes that have a distinct one.
    readonly property bool hasIcon: glyphIcon.length > 0 && transportIcon.status === Image.Ready
    readonly property color iconColor: transportButton.active ? Commons.Color.accent : popup.fg
    readonly property real iconOpacity: transportButton.active ? 1.0
      : (transportHover.containsMouse ? 0.75 : 0.4)

    width: primary ? Style.space(42) : Style.space(32)
    height: width
    // Row only aligns children's tops; anchor so mixed sizes (42px primary
    // vs 32px secondary) share one vertical centre line.
    anchors.verticalCenter: parent.verticalCenter
    radius: width / 2
    color: !enabled ? "transparent"
      : primary ? (transportHover.containsMouse ? Qt.lighter(Commons.Color.accent, 1.12) : Commons.Color.accent)
      : (transportHover.containsMouse ? Style.hoverFillFor(popup.fg, Commons.Color.accent) : "transparent")
    borderSpec: primary || !enabled || !bordered ? Border.none() : Border.controlSpec("normal", popup.fg, Commons.Color.accent)
    opacity: enabled ? 1.0 : 0.35

    Behavior on color { ColorAnimation { duration: Style.duration(140) } }

    // SVG icon when provided; the font glyph only renders when the image
    // can't load. The artwork is drawn only as an alpha mask and every pixel
    // of colour comes from iconColor. It used to be rendered directly - the
    // old comment here claimed it was "tinted to the button's text colour",
    // but nothing tinted it, so lyrics-mic.svg's hard-coded fill="#ffffff"
    // reached the screen as-is: invisible on a light theme and incapable of
    // showing any state.
    Image {
      id: transportIcon
      anchors.centerIn: parent
      source: transportButton.glyphIcon
      // Hidden as a texture source only; the masked Rectangle below is what
      // actually gets painted.
      visible: false
      fillMode: Image.PreserveAspectFit
      sourceSize.width: Math.round(width * Screen.devicePixelRatio)
      sourceSize.height: Math.round(height * Screen.devicePixelRatio)
      width: transportButton.iconExtent
      height: width
      layer.enabled: transportButton.hasIcon
    }

    // Paint iconColor through the artwork's alpha - the same approach the
    // shell's tray uses for symbolic icons. MultiEffect's `colorization`
    // would be the obvious alternative but it preserves source lightness,
    // which keeps a white mic white however it is tinted.
    Rectangle {
      anchors.fill: transportIcon
      visible: transportButton.hasIcon
      color: transportButton.iconColor
      opacity: transportButton.iconOpacity
      Behavior on color { ColorAnimation { duration: Style.duration(160) } }
      Behavior on opacity { NumberAnimation { duration: Style.duration(160) } }
      layer.enabled: transportButton.hasIcon
      layer.effect: MultiEffect {
        maskEnabled: true
        maskSource: transportIcon
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1.0
      }
    }

    Text {
      anchors.centerIn: parent
      visible: !transportButton.hasIcon
      text: transportButton.glyph
      textFormat: Text.PlainText
      color: transportButton.primary ? Commons.Color.background : popup.fg
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: transportButton.primary ? Style.font.iconLarge : Style.font.body
      font.bold: true
    }

    MouseArea {
      id: transportHover
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: transportButton.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: transportButton.activated()
    }
  }

  // ------------------------------------------------------------------
  // Persisted visualizer preferences.
  //
  // These must survive shell restarts and widget repositioning, so they are
  // round-tripped through this widget's inline bar-layout entry in
  // ~/.config/omarchy/shell.json - the same per-widget settings mechanism the
  // bar host already uses for e.g. clock formats (base BarWidget.setting(),
  // Bar.qml injects/patched on config reload, PluginShellApi.updateEntryInline
  // persists). Explicit write gates below mark each binding as user-owned so
  // a shell.json reload mid-session applies changed values without clobbering
  // ones the user just clicked in an unwatched instance.
  // ------------------------------------------------------------------

  // "wave", "bars", "dots", "particles", "pulse"
  property string visualizerMode: "wave"

  // Toggle track title / artist text in bar capsule
  property bool showText: true

  // Ordered palette for the flow canvas: a hue-rotation-ish loop whose last
  // entry blends smoothly back into the first, so the scrollable gradient the
  // visualizer paints through is seamless and reads as a color music flow.
  readonly property var flowPalette: ["#4fc3f7", "#ba68c8", "#f06292", "#ffb74d", "#4ade80"]

  function flowPaletteColor(u, alpha) {
    // u drifts in cycle units, so negative positions still wrap forward.
    var n = root.flowPalette.length
    var i = Math.floor(u)
    var f = u - i
    var t = f * f * (3 - 2 * f) // smoothstep blend between neighbor colors
    var a = Qt.color(root.flowPalette[((i % n) + n) % n])
    var b = Qt.color(root.flowPalette[(((i + 1) % n) + n) % n])
    return Qt.rgba(
      a.r + (b.r - a.r) * t,
      a.g + (b.g - a.g) * t,
      a.b + (b.b - a.b) * t,
      alpha === undefined ? 1.0 : alpha)
  }

  // Both flow settings have no visible controls (the picker and "Words ON /
  // Pure Flow" pills were removed): they are configured via terminal -
  // the inline settings in shell.json, read back by applyVisualizerSettings -
  // OR via the plugin's IpcHandler (target "flow", one call to the running
  // shell, same persistence as the removed picker tiles had). The gates hold
  // the settings watcher's readback off while an interaction persists a value.
  property bool _writeModeGate: false
  property bool _writeTextGate: false
  property bool _persistingSetting: false

  onVisualizerModeChanged: {
    if (!_writeModeGate) return
    _writeModeGate = false
    persistVisualizerSetting("visualizerMode", visualizerMode)
  }

  onShowTextChanged: {
    if (!_writeTextGate) return
    _writeTextGate = false
    persistVisualizerSetting("showText", showText)
  }

  // Re-apply persisted preferences whenever the bar pushes this widget's
  // inline settings (initial injection, a shell.json reload, or the live
  // settings-delta patch after our own write). Tolerates "wave"/"true" string
  // values for robustness; anything invalid falls through to the defaults.
  function applyVisualizerSettings() {
    if (_persistingSetting) return
    var rawMode = root.setting("visualizerMode", null)
    var mode = (rawMode === "wave" || rawMode === "bars" || rawMode === "dots"
      || rawMode === "particles" || rawMode === "pulse") ? rawMode : "wave"
    var rawText = root.setting("showText", null)
    var text = rawText === true || rawText === "true" ? true
      : (rawText === false || rawText === "false" ? false : true)
    if (mode !== root.visualizerMode) visualizerMode = mode
    if (text !== root.showText) showText = text
  }

  onSettingsChanged: applyVisualizerSettings()

  Component.onCompleted: applyVisualizerSettings()

  // Round-trip one preference into shell.json. `_persistingSetting` suppresses
  // any synchronous re-entrant settings push emitted while `updateEntryInline`
  // writes and reloads shell.json, without leaving the write gates stuck armed.
  function persistVisualizerSetting(key, value) {
    var shellObj = root.bar ? root.bar.shell : null
    if (!shellObj || typeof shellObj.updateEntryInline !== "function") return

    var current = root.setting(key, key === "showText" ? true : "wave")
    if (current === value) return

    // updateEntryInline REPLACES the layout entry with {id} + the settings it
    // is handed, so forward every current settings key (not just our two) to
    // avoid clobbering anything else the entry carries.
    var payload = {}
    var src = root.settings
    if (src && typeof src === "object") {
      for (var k in src) if (k !== "id") payload[k] = src[k]
    }
    payload[key] = value
    _persistingSetting = true
    try {
      shellObj.updateEntryInline(root.moduleName, payload)
    } finally {
      _persistingSetting = false
    }
  }

  // Validate and apply a flow mode change, then persist it.
  function setFlowMode(desired) {
    var m = String(desired || "").toLowerCase()
    if (m === "sparks") m = "particles"
    if (m !== "wave" && m !== "bars" && m !== "dots" && m !== "particles" && m !== "pulse") return false
    // No-op assignments fire no change signal, so arming the gate first would
    // leave it stuck and make the next external settings push look like user
    // input (and get written back to shell.json).
    if (m === root.visualizerMode) return true
    _writeModeGate = true
    root.visualizerMode = m
    waveCanvas.requestPaint()
    return true
  }

  // Terminal command surface for Tide:
  //   omarchy-shell flow setMode bars         (wave|bars|dots|particles|sparks|pulse)
  //   omarchy-shell flow getMode
  //   omarchy-shell flow setShowText off      (on|off)
  //   omarchy-shell flow toggleLyrics
  //   omarchy-shell flow lyricsState
  IpcHandler {
    id: flowIpc
    target: "flow"

    function ping(): string { return "ok" }

    function toggleLyrics(): string {
      root.broadcast("toggleLyrics")
      return "ok"
    }

    function lyricsState(): string {
      return JSON.stringify({
        open: root.lyricsOpen,
        hasPlayer: !!root.activePlayer,
        player: root.activePlayer ? (root.activePlayer.identity || root.activePlayer.desktopEntry || "") : "",
        title: root.title,
        artist: root.artist,
        position: root.trackPosition,
        length: root.trackLength,
        isPlaying: root.isPlaying,
        lineCount: root.lyricLines.length,
        timed: root.lyricTimes.length === root.lyricLines.length && root.lyricLines.length > 0,
        firstLineTime: root.lyricTimes.length > 0 ? root.lyricTimes[0] : -1,
        index: root.currentLyricIndex,
        status: root.lyricsStatus
      })
    }

    function getMode(): string { return root.visualizerMode }

    function setMode(desired: string): string {
      return root.setFlowMode(desired) ? "ok" : "invalid"
    }

    function getShowText(): string { return root.showText ? "true" : "false" }

    function setShowText(desired: string): string {
      if (desired === "true" || desired === "1" || desired === "on") {
        if (root.showText === true) return "ok"
        _writeTextGate = true
        root.showText = true
        return "ok"
      }
      if (desired === "false" || desired === "0" || desired === "off") {
        if (root.showText === false) return "ok"
        _writeTextGate = true
        root.showText = false
        return "ok"
      }
      return "invalid"
    }
  }

  // Tide was forked from a plugin that registered itself under a per-user id
  // (${USER_NAME}.media). Keep resolving that id as a fallback so an existing
  // install of the ancestor plugin still supplies the service while the user
  // migrates. Derived from the account running the shell, not hardcoded.
  readonly property string legacyUserPluginId: {
    var u = Quickshell.env("USER") || Quickshell.env("LOGNAME") || ""
    return u ? (u + ".media") : ""
  }

  readonly property var mediaService: {
    if (service) return service
    if (!root.bar || !root.bar.shell) return null
    if (root.moduleName && root.bar.shell.serviceFor(root.moduleName))
      return root.bar.shell.serviceFor(root.moduleName)
    if (root.legacyUserPluginId && root.bar.shell.serviceFor(root.legacyUserPluginId))
      return root.bar.shell.serviceFor(root.legacyUserPluginId)
    if (root.bar.shell.serviceFor("omarchy.media"))
      return root.bar.shell.serviceFor("omarchy.media")
    if (root.bar.shell.firstPartyServiceFor("omarchy.media"))
      return root.bar.shell.firstPartyServiceFor("omarchy.media")
    return null
  }

  function deduplicatePlayers(players) {
    var list = []
    var seen = {}
    var raw = players || []
    for (var i = 0; i < raw.length; i++) {
      var p = raw[i]
      if (!p || MediaModel.isProxyPlayer(p)) continue
      var cKey = MediaModel.playerCanonicalKey(p)
      if (!cKey || seen[cKey]) continue
      seen[cKey] = true
      if (MediaModel.hasMetadata(p)) list.push(p)
    }
    return list
  }

  readonly property var fallbackPlayers: deduplicatePlayers(Mpris.players ? Mpris.players.values : [])

  function findFallbackActivePlayer() {
    var list = fallbackPlayers || []
    var fallback = null
    for (var i = 0; i < list.length; i++) {
      var p = list[i]
      if (!p) continue
      if (p.isPlaying) return p
      if (!fallback && (p.trackTitle || p.trackArtist || p.canPlay)) fallback = p
    }
    return fallback
  }

  readonly property bool usingStreamFallback: Boolean(mediaService && mediaService.usingStreamFallback)

  // Reading mediaService.activePlayer is a direct QML property access — QML tracks
  // it as a dependency and re-evaluates when the service's activePlayer changes.
  // While a non-MPRIS PipeWire stream is active (usingStreamFallback), activePlayer
  // is null so MPRIS-only controls (seek, transport, cover art) stay clear while
  // title, volume, and the live FFT visualizer follow the active stream.
  readonly property var activePlayer: {
    if (usingStreamFallback) return null
    if (mediaService && mediaService.activePlayer) return mediaService.activePlayer
    return findFallbackActivePlayer()
  }
  readonly property var sourcePlayers: mediaService && mediaService.sourcePlayers && mediaService.sourcePlayers.length > 0 ? mediaService.sourcePlayers : fallbackPlayers
  readonly property var allSources: {
    var out = []
    var mprisList = root.sourcePlayers || []
    for (var i = 0; i < mprisList.length; i++) {
      if (mprisList[i]) out.push({ isStream: false, player: mprisList[i] })
    }
    var streamList = (mediaService && mediaService.streamSources) ? mediaService.streamSources : []
    for (var j = 0; j < streamList.length; j++) {
      if (streamList[j]) out.push(streamList[j])
    }
    return out
  }
  // Prefer mediaService.isPlaying when the service is present: it covers both
  // MPRIS players and any active non-MPRIS PipeWire playback stream.
  readonly property bool isPlaying: {
    if (mediaService) return Boolean(mediaService.isPlaying)
    return (activePlayer && activePlayer.isPlaying) || false
  }

  // Per-app volume mirrors mediaService only — the standalone fallback path (no service)
  // has no PipeWire stream correlation available, so volume control is simply unavailable then.
  readonly property bool hasVolumeControl: Boolean(mediaService && mediaService.hasVolumeControl)
  readonly property real volume: hasVolumeControl ? mediaService.volume : 1.0
  readonly property bool muted: Boolean(mediaService && mediaService.muted)

  function setVolume(value) {
    if (mediaService && typeof mediaService.setVolume === "function") mediaService.setVolume(value)
  }

  function toggleMute() {
    if (mediaService && typeof mediaService.toggleMute === "function") mediaService.toggleMute()
  }

  // Real-time audio levels from Service.qml (raw 16kHz PipeWire FFT spectrum
  // on wired/speaker sinks, scalar PwNodePeakMonitor on Bluetooth). No fake
  // floor or fabricated 1.0 fallback: true silence settles flat, and beats,
  // vocals, and hi-hats drive the visualizer directly.
  readonly property real liveAudioLevel: (mediaService && mediaService.audioLevel) || 0
  readonly property real liveAudioBass: (mediaService && mediaService.audioBass) || 0
  readonly property real liveAudioMid: (mediaService && mediaService.audioMid) || 0
  readonly property real liveAudioTreble: (mediaService && mediaService.audioTreble) || 0
  readonly property real liveAudioBeat: (mediaService && mediaService.audioBeat) || 0
  readonly property var liveAudioBands: (mediaService && mediaService.audioBands && mediaService.audioBands.length === 8)
    ? mediaService.audioBands : [0, 0, 0, 0, 0, 0, 0, 0]
  readonly property bool hasLiveAudioLevel: Boolean(mediaService && mediaService.hasLiveAudioLevel)
  readonly property bool hasAudioSpectrum: Boolean(mediaService && mediaService.hasAudioSpectrum)
  readonly property real effectiveVolume: {
    if (!mediaService || mediaService.effectiveVolume === undefined) return 1.0
    var v = Number(mediaService.effectiveVolume)
    return isFinite(v) ? Math.max(0, Math.min(1, v)) : 1.0
  }
  readonly property real volumeScale: effectiveVolume > 0 ? Math.pow(effectiveVolume, 0.85) : 0

  // Fast-attack / smooth-decay envelopes updated at display refresh rate inside
  // phaseDriver so drum transients snap up immediately (~35ms) and decay
  // smoothly (~110ms) to 0 in silence or pause.
  property real currentEnergy: 0
  property real smoothBass: 0
  property real smoothMid: 0
  property real smoothTreble: 0
  property real smoothBeat: 0
  property real scalarLevelAvg: 0
  property var smoothBands: [0, 0, 0, 0, 0, 0, 0, 0]

  readonly property color visualizerColor: {
    var foreground = root.bar ? root.bar.barForeground : Commons.Color.foreground
    if (root.currentEnergy > 0.78 || root.smoothBeat > 0.55) return Qt.lighter(foreground, 1.35)
    if (root.currentEnergy > 0.45) return Qt.lighter(foreground, 1.15)
    return foreground
  }

  readonly property bool timelineSeekable: Boolean(activePlayer && activePlayer.canSeek)

  readonly property real trackLength: {
    var value = activePlayer && Number(activePlayer.length)
    if (!isFinite(value) || value <= 0) return 0
    return value > 1000000 ? value / 1000000 : value
  }
  property real trackPosition: 0
  readonly property real trackProgress: trackLength > 0 ? Math.max(0, Math.min(1, trackPosition / trackLength)) : 0

  // Local position estimate, fed by MediaModel.samplePosition: the raw MPRIS
  // sample is frozen for players that never announce Position changes (Chrome,
  // verified), so a stale sample must not be copied straight into trackPosition.
  property var positionSync: ({ position: 0, reported: -1, sampleMs: 0 })
  property string positionSyncSignature: ""

  function readMprisPosition() {
    var raw = Number(activePlayer && activePlayer.position)
    if (!isFinite(raw) || raw < 0) return -1
    return raw > 1000000 ? raw / 1000000 : raw
  }

  // Reseed the estimator: `at` is the position to keep estimating from, and the
  // current raw sample is recorded as the comparison baseline (not as the
  // position) so a value frozen from a previous track or a long-closed popup
  // can never be trusted as authoritative on the next tick.
  function reseedPositionSync(at) {
    positionSync = { position: at || 0, reported: readMprisPosition(), sampleMs: Date.now() }
  }

  function syncTrackPosition() {
    if (!activePlayer) {
      trackPosition = 0
      positionSyncSignature = ""
      positionSync = { position: 0, reported: -1, sampleMs: 0 }
      return
    }
    // Track switch: start over from zero instead of seeding from the previous
    // track's frozen end position, which would park the bar at 100%.
    var signature = MediaModel.trackSignature(activePlayer)
    if (signature !== positionSyncSignature) {
      positionSyncSignature = signature
      trackPosition = 0
      reseedPositionSync(0)
      return
    }
    var value = MediaModel.samplePosition(positionSync, readMprisPosition(), isPlaying, Date.now())
    if (!isFinite(value) || value < 0) return
    if (trackLength > 0) value = Math.min(value, trackLength)
    trackPosition = value
    positionSync.position = value
  }

  function seekTrack(progress) {
    if (!root.timelineSeekable || !activePlayer || trackLength <= 0) return
    var position = Math.max(0, Math.min(trackLength, progress * trackLength))
    // The local trackPosition is only an estimate, and it does not advance while
    // the popup is closed - for players that never announce Position changes
    // (Chrome) it can be far behind. A relative seek computed from it therefore
    // lands in the wrong place, so set the absolute position instead; MPRIS
    // players expose `position` as writable. `seek()` takes a *relative* offset,
    // so the fallback anchors it to the player's own reading.
    var realPosition = Number(activePlayer.position)
    if (typeof activePlayer.position === "number") {
      activePlayer.position = position
    } else if (typeof activePlayer.seek === "function") {
      var base = isFinite(realPosition) && realPosition >= 0 ? realPosition : root.trackPosition
      activePlayer.seek(position - base)
    }
    root.trackPosition = position
    root.reseedPositionSync(position)
    if (root.lyricsOpen) root.updateLyricIndex()
  }

  function formatTime(seconds) {
    var total = Math.max(0, Math.floor(Number(seconds) || 0))
    return Math.floor(total / 60) + ":" + (total % 60 < 10 ? "0" : "") + (total % 60)
  }

  // 250ms keeps both the sine-wave seek bar and synced lyrics stepping
  // smoothly. Gated on the popup or lyrics strip plus an active player only -
  // not on isPlaying, which some players report stale (Chromium "Stopped"
  // while audio still flows) and which would stall the timeline.
  Timer {
    interval: 250
    running: (root.popupOpen || root.lyricsOpen) && root.activePlayer
    repeat: true
    onTriggered: {
      root.syncTrackPosition()
      if (root.lyricsOpen) root.updateLyricIndex()
    }
  }

  function sourceBadgeColor(player) {
    var source = sourceName(player).toLowerCase()
    if (source.indexOf("spotify") !== -1) return Qt.lighter(root.visualizerColor, 1.15)
    if (source.indexOf("youtube") !== -1) return Qt.darker(root.visualizerColor, 1.15)
    if (source.indexOf("vlc") !== -1) return Qt.lighter(root.visualizerColor, 1.3)
    return root.visualizerColor
  }

  // ------------------------------------------------------------------
  // Built-in Synced Lyrics (LRCLIB, fetched only when explicitly opened)
  // ------------------------------------------------------------------
  property bool lyricsOpen: false
  readonly property bool lyricsPanelOpen: root.lyricsOpen
  readonly property bool lyricsShown: root.lyricsOpen && (!root.bar || !root.bar.vertical)
  readonly property color lyricColor: root.bar ? root.bar.barForeground : Commons.Color.foreground
  readonly property string lyricsTrackKey: root.artist + "\n" + root.title

  property string lyricsRequestKey: ""
  property bool lyricsIgnoreNextExit: false
  property string lyricsStatus: ""
  property string lookupStage: ""
  property var searchCandidates: []
  property var fallbackRecord: null
  property var lyricLines: []
  property var lyricTimes: []
  property var currentLyricWords: []
  property int currentLyricIndex: -1
  property real lyricWordProgress: 0

  function toggleLyrics() {
    if (!lyricsOpen) {
      if (!root.title || !root.activePlayer) return
      noLyricsAutoClose.stop()
    }
    lyricsOpen = !lyricsOpen
  }

  function openLyrics() {
    if (!root.lyricsOpen && (!root.title || !root.activePlayer)) return
    root.broadcast("toggleLyrics")
  }

  Process {
    id: lyricsProcess
    stdout: StdioCollector {
      id: lyricsOutput
      waitForEnd: true
    }
  }

  function beginLyricsCurl(url) {
    if (lyricsProcess.running) {
      root.lyricsIgnoreNextExit = true
      lyricsProcess.running = false
    }
    lyricsProcess.command = [
      "curl", "-fsSL", "--max-time", "8", "--proto", "=https",
      "--max-filesize", "2097152",
      "-A", "Tide-lyrics/1.0 (Omarchy shell bar widget)",
      "--retry", "2", "--retry-delay", "1", "--retry-max-time", "12",
      url
    ]
    lyricsProcess.running = true
  }

  function beginExactLyricsLookup() {
    root.lookupStage = "get"
    beginLyricsCurl("https://lrclib.net/api/get?artist_name=" + encodeURIComponent(root.artist)
      + "&track_name=" + encodeURIComponent(root.title))
  }

  function beginSearchLyricsLookup() {
    var next = root.searchCandidates.length > 0 ? root.searchCandidates.shift() : ""
    if (next) {
      root.lookupStage = "search"
      beginLyricsCurl("https://lrclib.net/api/search?track_name=" + encodeURIComponent(next))
      return
    }
    if (root.fallbackRecord) {
      var record = root.fallbackRecord
      root.fallbackRecord = null
      root.applyLyricRecord(record)
      return
    }
    root.lyricsStatus = "Lyrics are unavailable for this track."
    noLyricsAutoClose.restart()
  }

  function bestLyricRecord(records) {
    if (!records || records.length === 0) return null
    var best = null
    var bestScore = null
    for (var i = 0; i < records.length; i++) {
      var record = records[i]
      if (!record) continue
      var hasSynced = String(record.syncedLyrics || "").trim() !== ""
      var hasPlain = String(record.plainLyrics || "").trim() !== ""
      if (!hasSynced && !hasPlain) continue
      var duration = Number(record.duration)
      var delta = (root.trackLength > 0 && isFinite(duration) && duration > 0)
        ? Math.abs(duration - root.trackLength) : 600
      var score
      if (delta <= 15) score = hasSynced ? delta : 500 + delta
      else score = (hasSynced ? 1000 : 1500) + Math.min(delta, 600)
      if (MediaModel.artistNamesMatch(record.artistName, root.artist)) score -= 250
      if (bestScore === null || score < bestScore) {
        bestScore = score
        best = record
      }
    }
    return best
  }

  function applyLyricRecord(record) {
    var MAX_LYRIC_LINES = 2000
    var synced = String(record.syncedLyrics || "").trim()
    root.lyricLines = []
    root.lyricTimes = []
    root.currentLyricWords = []
    root.currentLyricIndex = -1
    root.lyricWordProgress = 0
    if (synced) {
      var timestampPattern = /^\s*\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]/
      var entries = []
      synced.split(/\r?\n/).forEach(function(line) {
        if (entries.length >= MAX_LYRIC_LINES) return
        var rest = line
        var times = []
        var match = rest.match(timestampPattern)
        while (match) {
          var fraction = match[3] ? Number("0." + match[3]) : 0
          times.push(Number(match[1]) * 60 + Number(match[2]) + fraction)
          rest = rest.substring(match[0].length)
          match = rest.match(timestampPattern)
        }
        var text = MediaModel.capText(rest.trim(), 512)
        if (times.length === 0 || !text) return
        for (var i = 0; i < times.length && entries.length < MAX_LYRIC_LINES; i++) {
          entries.push({ time: times[i], text: text })
        }
      })
      entries.sort(function(a, b) { return a.time - b.time })
      for (var e = 0; e < entries.length; e++) {
        root.lyricTimes.push(entries[e].time)
        root.lyricLines.push(entries[e].text)
      }
    }
    if (root.lyricLines.length === 0) {
      var plain = String(record.plainLyrics || "").trim()
      root.lyricLines = plain
        ? plain.split(/\r?\n/)
            .map(function(line) { return MediaModel.capText(line.trim(), 512) })
            .filter(function(line) { return line !== "" })
            .slice(0, MAX_LYRIC_LINES)
        : []
    }
    root.lyricsStatus = root.lyricLines.length > 0 ? "" : "Lyrics are unavailable for this track."
    if (root.lyricLines.length === 0) noLyricsAutoClose.restart()
    root.updateLyricIndex()
  }

  function loadLyrics(isTrackChange) {
    if (!root.title || !root.activePlayer) {
      root.lyricLines = []
      root.lyricTimes = []
      root.currentLyricWords = []
      root.currentLyricIndex = -1
      root.lyricWordProgress = 0
      root.lyricsStatus = ""
      noLyricsAutoClose.stop()
      root.lyricsOpen = false
      return
    }
    root.lyricsRequestKey = root.lyricsTrackKey
    noLyricsAutoClose.stop()
    root.lyricsStatus = "Loading lyrics..."
    var signature = MediaModel.trackSignature(root.activePlayer)
    var sameTrack = signature === root.positionSyncSignature
    var reading = root.readMprisPosition()
    var seed = sameTrack ? (reading >= 0 ? reading : root.trackPosition)
      : (isTrackChange ? 0 : (reading >= 0 ? reading : 0))
    root.positionSyncSignature = signature
    root.reseedPositionSync(seed)
    root.trackPosition = root.positionSync.position
    root.lyricLines = []
    root.lyricTimes = []
    root.currentLyricWords = []
    root.currentLyricIndex = -1
    root.lyricWordProgress = 0
    root.fallbackRecord = null
    root.searchCandidates = MediaModel.lyricsQueryCandidates(root.title)
    root.beginExactLyricsLookup()
  }

  onLyricsOpenChanged: {
    if (lyricsOpen) {
      loadLyrics(false)
    } else {
      noLyricsAutoClose.stop()
      if (lyricsProcess.running) {
        root.lyricsIgnoreNextExit = true
        lyricsProcess.running = false
      }
    }
  }
  onLyricsTrackKeyChanged: if (lyricsOpen) loadLyrics(true)

  function updateLyricIndex() {
    if (lyricLines.length === 0) return
    var timed = lyricTimes.length === lyricLines.length && lyricTimes.length > 0
    if (!timed && !(trackLength > 0)) {
      if (currentLyricIndex !== 0) {
        currentLyricIndex = 0
        currentLyricWords = String(lyricLines[0] || "").trim().split(/\s+/).filter(function(word) { return word !== "" })
      }
      lyricWordProgress = 0
      return
    }
    var nextIndex = -1
    var progress = 0
    if (timed) {
      for (var i = 0; i < lyricTimes.length; i++) {
        if (trackPosition >= lyricTimes[i]) nextIndex = i
        else break
      }
      nextIndex = Math.max(0, nextIndex)
      var start = lyricTimes[nextIndex]
      var end = nextIndex + 1 < lyricTimes.length ? lyricTimes[nextIndex + 1]
        : (trackLength > start ? trackLength : start + 10)
      progress = end > start ? Math.max(0, Math.min(1, (trackPosition - start) / (end - start))) : 0
    } else {
      nextIndex = Math.min(lyricLines.length - 1, Math.floor((trackPosition / trackLength) * lyricLines.length))
      var lineDuration = trackLength / lyricLines.length
      progress = lineDuration > 0 ? (trackPosition % lineDuration) / lineDuration : 0
    }
    if (nextIndex !== currentLyricIndex) {
      currentLyricIndex = nextIndex
      currentLyricWords = String(lyricLines[nextIndex] || "").trim().split(/\s+/).filter(function(word) { return word !== "" })
    }
    lyricWordProgress = progress
  }

  Timer {
    id: noLyricsAutoClose
    interval: 1600
    onTriggered: root.lyricsOpen = false
  }

  onCurrentLyricIndexChanged: {
    lyricText.x = 0
    if (lyricScroll.running) lyricScroll.restart()
  }

  Connections {
    target: lyricsProcess
    function onExited(exitCode) {
      if (root.lyricsIgnoreNextExit) {
        root.lyricsIgnoreNextExit = false
        return
      }
      if (!root.lyricsOpen || root.lyricsRequestKey !== root.lyricsTrackKey) return

      var payload = null
      if (exitCode === 0) {
        try { payload = JSON.parse(lyricsOutput.text || "") }
        catch (error) { payload = null }
      }

      if (root.lookupStage === "get") {
        var record = (payload && typeof payload === "object" && !Array.isArray(payload)) ? payload : null
        var duration = record ? Number(record.duration) : NaN
        var hasText = record && (String(record.syncedLyrics || "").trim() !== ""
          || String(record.plainLyrics || "").trim() !== "")
        var aligned = hasText && (root.trackLength <= 0 || !isFinite(duration) || duration <= 0
          || Math.abs(duration - root.trackLength) <= 5)
        if (aligned) { root.applyLyricRecord(record); return }
        if (hasText) root.fallbackRecord = record
        root.beginSearchLyricsLookup()
        return
      }

      var records = Array.isArray(payload) ? payload : []
      var best = root.bestLyricRecord(records)
      if (best) { root.applyLyricRecord(best); return }
      root.beginSearchLyricsLookup()
    }
  }

  function lyricMarkup() {
    var words = currentLyricWords || []
    var completed = lyricWordProgress * words.length
    return words.map(function(word, index) {
      var safeWord = String(word).replace(/&/g, "&amp;").replace(/</g, "&lt;")
        .replace(/>/g, "&gt;").replace(/\"/g, "&quot;")
      var color = index < completed ? Util.alpha(Commons.Color.accent, 0.3) : Commons.Color.accent
      return "<font color=\"" + color + "\">" + safeWord + "</font>"
    }).join(" ")
  }

  readonly property bool hasMedia: usingStreamFallback || (activePlayer !== null && (Boolean(title) || Boolean(isPlaying) || Boolean(activePlayer.trackTitle || activePlayer.trackArtist)))
  readonly property string playIcon: isPlaying ? "󰏤" : "󰐊"
  
  readonly property string title: {
    if (mediaService && mediaService.title) return MediaModel.sanitizeText(mediaService.title)
    if (!activePlayer) return ""
    var t = activePlayer.trackTitle || (activePlayer.metadata && activePlayer.metadata["xesam:title"]) || ""
    var a = activePlayer.trackArtist || (activePlayer.metadata && activePlayer.metadata["xesam:artist"]) || ""
    if (t) return MediaModel.cleanTitle(t, a)
    if (activePlayer.identity) return MediaModel.sanitizeText(activePlayer.identity)
    if (activePlayer.desktopEntry) return MediaModel.sanitizeText(activePlayer.desktopEntry)
    return "Playing"
  }

  readonly property string artist: {
    if (mediaService && mediaService.artist) return MediaModel.sanitizeText(mediaService.artist)
    if (!activePlayer) return ""
    var t = activePlayer.trackTitle || (activePlayer.metadata && activePlayer.metadata["xesam:title"]) || ""
    var a = activePlayer.trackArtist || (activePlayer.metadata && activePlayer.metadata["xesam:artist"]) || ""
    return MediaModel.cleanArtist(a, t, activePlayer)
  }

  readonly property string album: {
    if (mediaService && mediaService.album) return MediaModel.cleanAlbum(mediaService.album)
    if (!activePlayer) return ""
    if (activePlayer.trackAlbum) return MediaModel.cleanAlbum(activePlayer.trackAlbum)
    if (activePlayer.metadata && activePlayer.metadata["xesam:album"]) return MediaModel.cleanAlbum(activePlayer.metadata["xesam:album"])
    return ""
  }

  property string verifiedArtUrl: ""
  // Bumped for every new artwork candidate; artFetchGeneration records the value
  // the in-flight fetch was started for, so an exit from a superseded fetch can
  // be ignored (see onExited).
  property int artGeneration: 0
  property int artFetchGeneration: 0
  readonly property string rawCandidateArtUrl: {
    // When Tide's own service owns artwork resolution (exposes artUrl), mirror
    // it exclusively so a track-change fetch in Service.qml never races with a
    // duplicate per-monitor fetch here on the shared artwork.cache file.
    if (mediaService && typeof mediaService.artUrl === "string") {
      return mediaService.artUrl ? MediaModel.sanitizeArtUrl(mediaService.artUrl) : ""
    }
    if (!activePlayer) return ""
    return MediaModel.extractArtUrl(activePlayer)
  }

  readonly property string artUrl: verifiedArtUrl
  readonly property string artworkCachePath: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) + "/omarchy/tide/artwork.cache"

  onRawCandidateArtUrlChanged: {
    var raw = root.rawCandidateArtUrl
    // Invalidate any fetch already in flight: Process.running = false only sends
    // SIGTERM, and the handler below still fires for it, so without this a
    // superseded or cancelled fetch would write its (older) result over the
    // value the current candidate just set.
    root.artGeneration++
    if (!raw) {
      artFetchProc.running = false
      root.verifiedArtUrl = ""
      return
    }

    if (MediaModel.isRasterDataUri(raw)) {
      artFetchProc.running = false
      root.verifiedArtUrl = raw
      return
    }

    // The service hands over its own validated cache-busted artwork.cache URL;
    // trust exactly that copy directly (a second fetch would duplicate work,
    // and the `?t=` buster must reach the popup Images intact or a track
    // change would never repaint the cover art). Any other file:// candidate -
    // e.g. a player's own temp art file like /tmp/.com.google.Chrome.* - still
    // goes through the validating fetch below: Chrome deletes those temps as
    // playback moves on, so displaying them raw flashes "Cannot open" errors.
    if (raw.indexOf("file://" + root.artworkCachePath) === 0) {
      artFetchProc.running = false
      root.verifiedArtUrl = raw
      return
    }

    // Keep the last good cover visible while validating a new track's artwork.
    // Remote HTTPS or local file: validate & cache with strict byte limits, no
    // redirects, secure mktemp, and magic byte check.
    artFetchProc.running = false
    artFetchProc.command = [
      "bash", "-c",
      "set -euo pipefail; URL=\"$1\"; CACHE_FILE=\"$2\"; CACHE_DIR=\"$(dirname \"$CACHE_FILE\")\"; mkdir -p -m 0700 \"$CACHE_DIR\"; TMP_FILE=$(mktemp -p \"$CACHE_DIR\" artwork.XXXXXX); trap 'rm -f \"${TMP_FILE:-}\"' EXIT; if [[ \"$URL\" =~ ^https:// ]]; then HTTP_CODE=$(curl -sS --max-time 3 --max-filesize 2097152 --proto \"=https\" -w \"%{http_code}\" \"$URL\" -o \"$TMP_FILE\" 2>/dev/null || echo \"000\"); if [[ \"$HTTP_CODE\" != \"200\" ]]; then exit 1; fi; elif [[ \"$URL\" =~ ^file://(/.*) ]] || [[ \"$URL\" =~ ^(/.*) ]]; then FILE_PATH=\"${BASH_REMATCH[1]}\"; FILE_PATH=\"${FILE_PATH%%[?#]*}\"; python3 -c '\nimport os,stat,sys\np=sys.argv[1]\nfd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC)\nst=os.fstat(fd)\nif not(stat.S_ISREG(st.st_mode) and 4<=st.st_size<=2097152):\n os.close(fd)\n sys.exit(1)\nd=os.read(fd,2097152)\nos.close(fd)\nsys.stdout.buffer.write(d)\n' \"$FILE_PATH\" > \"$TMP_FILE\" 2>/dev/null; else exit 1; fi; MAGIC=$(od -N 12 -A n -t x1 \"$TMP_FILE\" 2>/dev/null | tr -d \" \\n\"); if [[ \"$MAGIC\" =~ ^89504e470d0a1a0a ]] || [[ \"$MAGIC\" =~ ^ffd8 ]] || [[ \"$MAGIC\" =~ ^47494638 ]] || [[ \"$MAGIC\" =~ ^424d ]] || [[ \"$MAGIC\" =~ ^52494646.{8}57454250 ]]; then mv -f \"$TMP_FILE\" \"$CACHE_FILE\"; exit 0; else exit 1; fi",
      "--",
      raw,
      root.artworkCachePath
    ]
    root.artFetchGeneration = root.artGeneration
    artFetchProc.running = true
  }

  Process {
    id: artFetchProc
    onExited: function(exitCode) {
      // Superseded or cancelled while running: this result is stale.
      if (root.artFetchGeneration !== root.artGeneration) return
      if (exitCode === 0) {
        root.verifiedArtUrl = "file://" + root.artworkCachePath + "?t=" + Date.now()
      }
      // On failure, leave the currently shown cover alone instead of pointing at
      // the shared cache file with a fresh buster (which made a failed fetch
      // indistinguishable from a successful one and re-showed the old track).
    }
  }

  readonly property string artworkSource: root.artUrl !== ""
    ? root.artUrl
    : (root.usingStreamFallback ? "" : "file://" + root.artworkCachePath)
  property string displayedArtworkSource: ""
  property string previousArtworkSource: ""

  onUsingStreamFallbackChanged: {
    if (root.usingStreamFallback) {
      root.displayedArtworkSource = ""
      root.previousArtworkSource = ""
    }
  }

  onArtUrlChanged: {
    if (root.artUrl === "" || root.artUrl === root.displayedArtworkSource) return
    root.previousArtworkSource = root.displayedArtworkSource || root.artworkSource
    root.displayedArtworkSource = root.artUrl
  }

  property bool popupOpen: false
  // The timer stops while the popup is closed, so the estimator's clock is
  // stale on reopen: reseed from the last known position, otherwise the whole
  // closed interval would be added back in one jump.
  onPopupOpenChanged: {
    if (!popupOpen) return
    if (!root.lyricsOpen) reseedPositionSync(trackPosition)
  }
  property bool isMinimized: false
  function close() { popupOpen = false }
  property real maxLabelWidth: 220

  function playerKey(player) {
    if (!player) return ""
    if (mediaService && typeof mediaService.playerKey === "function") return mediaService.playerKey(player)
    return MediaModel.playerKey(player)
  }

  function playerCanonicalKey(player) {
    if (!player) return ""
    return MediaModel.playerCanonicalKey(player)
  }

  function runAction(action, targetPlayer) {
    if (!targetPlayer && root.usingStreamFallback && mediaService && typeof mediaService.runAction === "function") {
      mediaService.runAction(action, false, "")
      return
    }
    var p = targetPlayer || activePlayer
    if (!p) return
    if (mediaService && typeof mediaService.runAction === "function") {
      mediaService.runAction(action, false, playerKey(p))
      return
    }
    if (action === "playPause") {
      if (typeof p.togglePlaying === "function") p.togglePlaying()
      else if (typeof p.playPause === "function") p.playPause()
      else if (p.isPlaying && typeof p.pause === "function") p.pause()
      else if (typeof p.play === "function") p.play()
    } else if (action === "next" && typeof p.next === "function") {
      p.next()
    } else if (action === "previous" && typeof p.previous === "function") {
      p.previous()
    }
  }

  function selectPlayer(targetPlayer) {
    if (!targetPlayer) return
    var key = playerKey(targetPlayer)
    if (mediaService && typeof mediaService.selectPlayer === "function") {
      mediaService.selectPlayer(key)
    } else {
      if (typeof targetPlayer.play === "function") {
        targetPlayer.play()
      } else if (typeof targetPlayer.togglePlaying === "function") {
        targetPlayer.togglePlaying()
      }
    }
  }

  function sourceName(player) {
    if (!player && root.usingStreamFallback && mediaService && mediaService.streamSourceName)
      return mediaService.streamSourceName
    return MediaModel.sourceName(player)
  }

  function sourceIcon(player) {
    if (!player && root.usingStreamFallback && mediaService && mediaService.streamIcon)
      return mediaService.streamIcon
    return MediaModel.sourceIcon(player)
  }

  function resolveAppIcon(desktopEntry, displayName) {
    var candidates = []
    var entry = String(desktopEntry || "").trim()
    if (entry.length > 0) {
      candidates.push(entry)
      candidates.push(entry.toLowerCase())
    }
    var name = String(displayName || "").trim()
    if (name.length > 0) {
      var lower = name.toLowerCase()
      candidates.push(lower)
      candidates.push(lower.replace(/\s+/g, "-"))
      candidates.push(lower.replace(/[^a-z0-9]+/g, ""))
    }
    var guesses = {
      "Spotify": ["spotify"],
      "YouTube": ["youtube", "google-youtube"],
      "Twitch": ["twitch"],
      "VLC": ["vlc"],
      "Firefox": ["firefox", "firefox-esr"],
      "Chrome": ["google-chrome", "google-chrome-stable", "chromium"],
      "Brave": ["brave-desktop", "brave-browser", "brave"],
      "Edge": ["microsoft-edge", "microsoft-edge-stable"],
      "SoundCloud": ["soundcloud"],
      "Netflix": ["netflix"],
      "MPV": ["mpv", "io.mpv.Mpv"]
    }
    var extra = guesses[name] || []
    for (var g = 0; g < extra.length; g++) candidates.push(extra[g])

    var tried = {}
    for (var i = 0; i < candidates.length; i++) {
      var c = candidates[i]
      if (!c || tried[c]) continue
      tried[c] = true
      var p = Quickshell.iconPath(c, true)
      if (p.length > 0) return p
    }
    return ""
  }

  function appIconSource(player) {
    if (!player) return ""
    return resolveAppIcon(player.desktopEntry, MediaModel.sourceName(player))
  }

  readonly property string activeAppIcon: {
    if (root.usingStreamFallback && mediaService) {
      return resolveAppIcon(mediaService.streamDesktopEntry, mediaService.streamSourceName)
    }
    return appIconSource(root.activePlayer)
  }

  visible: true
  implicitWidth: pill.width + Style.space(8) + (root.lyricsShown ? Style.space(306) : 0)
  implicitHeight: barSize

  Behavior on implicitWidth {
    NumberAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic }
  }

  // Bar Pill Capsule - Dynamic Continuous Flow Audio Visualizer
  BorderSurface {
    id: pill
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    height: Math.min(Math.max(parent.height - Style.space(2), Style.space(18)), Style.space(28))
    width: root.isMinimized
      ? height
      : (root.showText ? (flowRow.implicitWidth + Style.space(16)) : Style.space(110))
    radius: height / 2
    clip: true
    color: clickArea.containsMouse ? Util.alpha(root.bar ? root.bar.barForeground : Commons.Color.foreground, 0.05) : "transparent"
    borderSpec: Border.none()

    Behavior on width {
      NumberAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic }
    }
    Behavior on color {
      ColorAnimation { duration: Style.duration(180) }
    }

    // Dynamic Multi-Mode Continuous Audio Visualizer Canvas
    Canvas {
      id: waveCanvas
      anchors.fill: parent
      anchors.leftMargin: Style.space(2)
      anchors.rightMargin: Style.space(2)
      anchors.topMargin: 1
      anchors.bottomMargin: 1
      visible: !root.isMinimized

      property real phase: 0

      // Real-time audio envelope & phase driver. Runs while playing and briefly
      // after pause/silence until the wave gracefully settles to flat, then
      // stops completely (0% CPU while idle).
      FrameAnimation {
        id: phaseDriver
        running: (root.isPlaying || root.currentEnergy > 0.002 || root.smoothBass > 0.002 || root.smoothMid > 0.002 || root.smoothTreble > 0.002)
          && root.visible && !root.isMinimized && !Style.reduceMotion
          && !root.underFullscreen && (!root.bar || (!root.bar.barHidden && !root.bar.sessionLocked))
        readonly property real baseRate: (Math.PI * 2) / 2.0

        onTriggered: {
          if (frameTime <= 0 || frameTime > 1) return
          var atk = 1.0 - Math.exp(-frameTime * 30.0)
          var rel = 1.0 - Math.exp(-frameTime * 9.5)
          var beatRel = 1.0 - Math.exp(-frameTime * 14.0)

          function stepEnv(cur, target, releaseAlpha) {
            var next = cur + (target - cur) * (target > cur ? atk : releaseAlpha)
            return next < 0.001 ? 0 : next
          }

          var tLvl = 0, tBass = 0, tMid = 0, tTreble = 0, tBeat = 0
          var tBands = [0, 0, 0, 0, 0, 0, 0, 0]

          var volScale = root.volumeScale
          if (root.isPlaying && root.hasLiveAudioLevel && volScale > 0) {
            tLvl = root.liveAudioLevel * volScale
            if (root.hasAudioSpectrum) {
              tBass = root.liveAudioBass * volScale
              tMid = root.liveAudioMid * volScale
              tTreble = root.liveAudioTreble * volScale
              tBeat = root.liveAudioBeat * volScale
              var srcBands = root.liveAudioBands
              for (var si = 0; si < 8; si++) tBands[si] = (srcBands[si] || 0) * volScale
            } else {
              // Scalar peak fallback (e.g. Bluetooth): derive real onset punch
              // from liveAudioLevel vs its slow average without faking motion.
              var avgAlpha = 1.0 - Math.exp(-frameTime * 3.5)
              root.scalarLevelAvg = root.scalarLevelAvg + (root.liveAudioLevel - root.scalarLevelAvg) * avgAlpha
              var rawBeat = Math.max(0, Math.min(1, (root.liveAudioLevel - root.scalarLevelAvg * 1.08) * 3.2))
              tBeat = rawBeat * volScale
              tBass = Math.min(1, root.liveAudioLevel * 0.9 + rawBeat * 0.4) * volScale
              tMid = root.liveAudioLevel * 0.85 * volScale
              tTreble = root.liveAudioLevel * 0.65 * volScale
              for (var bi = 0; bi < 8; bi++) {
                var shape = 0.7 + 0.3 * Math.sin(waveCanvas.phase * 1.4 + bi * 0.8)
                tBands[bi] = Math.min(1, (bi < 2 ? tBass : (bi < 5 ? tMid : tTreble)) * shape)
              }
            }
          } else {
            root.scalarLevelAvg = root.scalarLevelAvg * (1.0 - rel)
          }

          root.currentEnergy = stepEnv(root.currentEnergy, tLvl, rel)
          root.smoothBass = stepEnv(root.smoothBass, tBass, rel)
          root.smoothMid = stepEnv(root.smoothMid, tMid, rel)
          root.smoothTreble = stepEnv(root.smoothTreble, tTreble, rel)
          root.smoothBeat = stepEnv(root.smoothBeat, tBeat, beatRel)

          var sb = root.smoothBands
          var nextBands = new Array(8)
          for (var i = 0; i < 8; i++) {
            nextBands[i] = stepEnv(sb[i] || 0, tBands[i] || 0, rel)
          }
          root.smoothBands = nextBands

          // Advance phase strictly with real sound: stills in silence, surges on beats.
          var motion = root.currentEnergy * 1.9 + root.smoothBeat * 2.4
          if (motion > 0.005) {
            var nextPhase = waveCanvas.phase + baseRate * motion * frameTime
            waveCanvas.phase = nextPhase >= Math.PI * 2 ? nextPhase - Math.PI * 2 : nextPhase
          }
          waveCanvas.requestPaint()
        }
      }

      onPaint: {
        var ctx = getContext("2d")
        ctx.clearRect(0, 0, width, height)
        if (width <= 0 || height <= 0) return

        var midY = height / 2
        var maxAmp = Math.max(2, midY - 1.2)
        var energy = root.currentEnergy
        var bass = root.smoothBass
        var mid = root.smoothMid
        var treble = root.smoothTreble
        var beat = root.smoothBeat
        var bands = root.smoothBands
        var mode = root.visualizerMode

        var flowPhase = phase * 0.35
        var dimAlpha = Math.max(0.3, Math.min(1.0, 0.3 + energy * 0.7 + beat * 0.25))
        function buildFlow(offset, alpha) {
          var g = ctx.createLinearGradient(0, 0, width, 0)
          for (var k = 0; k <= 12; k++)
            g.addColorStop(k / 12, root.flowPaletteColor(k / 12 * 2 - flowPhase + (offset || 0), alpha))
          return g
        }
        // Smooth edge taper only on the outer 12% so waves fill the pill width cleanly.
        function edgeTaper(u) {
          var e = Math.min(1.0, Math.min(u, 1.0 - u) / 0.12)
          return e * e * (3.0 - 2.0 * e)
        }
        // Sample the 8 real FFT bands symmetrically from center (low bass) to edges (treble).
        function localBand(u) {
          var dist = Math.abs(u * 2.0 - 1.0)
          var pos = dist * 7.0
          var lo = Math.floor(pos)
          var hi = Math.min(7, lo + 1)
          var f = pos - lo
          return (bands[lo] || 0) * (1.0 - f) + (bands[hi] || 0) * f
        }

        if (mode === "wave") {
          // 1. REAL-SOUND 3-BAND REACTIVE RIBBON WAVES
          // Wave 1 (main): Bass + spectral-flux beat punch, shaped by live spectrum
          var ampBass = maxAmp * Math.min(1.0, bass * 0.75 + energy * 0.25 + beat * 0.35)
          ctx.lineWidth = 1.3 + beat * 1.1 + bass * 0.4
          ctx.lineCap = "round"
          ctx.strokeStyle = buildFlow(0, dimAlpha)
          ctx.beginPath()
          for (var x = 0; x <= width; x += 2) {
            var u = x / width
            var taper = edgeTaper(u)
            var specMod = 0.55 + 0.45 * localBand(u)
            var y = midY + Math.sin(u * Math.PI * 3.5 + phase * 1.35) * ampBass * specMod * taper
            if (x === 0) ctx.moveTo(x, y)
            else ctx.lineTo(x, y)
          }
          ctx.stroke()

          // Wave 2 (mids): Vocals, guitars, synths flowing in opposite direction
          var ampMid = maxAmp * 0.88 * Math.min(1.0, mid * 0.9 + energy * 0.15)
          if (ampMid > 0.35) {
            ctx.lineWidth = 1.05 + mid * 0.6
            ctx.strokeStyle = buildFlow(-2.5, Math.min(1.0, dimAlpha * 0.92))
            ctx.beginPath()
            for (var x2 = 0; x2 <= width; x2 += 2) {
              var u2 = x2 / width
              var taper2 = edgeTaper(u2)
              var y2 = midY + Math.sin(u2 * Math.PI * 2.8 - phase * 1.6) * ampMid * taper2
              if (x2 === 0) ctx.moveTo(x2, y2)
              else ctx.lineTo(x2, y2)
            }
            ctx.stroke()
          }

          // Wave 3 (treble): Hi-hats, snares, upper shimmer
          var ampTreble = maxAmp * 0.74 * Math.min(1.0, treble * 0.95)
          if (ampTreble > 0.35) {
            ctx.lineWidth = 0.9 + treble * 0.45
            ctx.strokeStyle = buildFlow(1.25, Math.min(1.0, dimAlpha * 0.85))
            ctx.beginPath()
            for (var x3 = 0; x3 <= width; x3 += 2) {
              var u3 = x3 / width
              var taper3 = edgeTaper(u3)
              var y3 = midY + Math.sin(u3 * Math.PI * 5.2 + phase * 2.1) * ampTreble * taper3
              if (x3 === 0) ctx.moveTo(x3, y3)
              else ctx.lineTo(x3, y3)
            }
            ctx.stroke()
          }
        } else if (mode === "bars") {
          // 2. REAL 8-BAND FFT EQUALIZER BARS (low bass left -> treble right)
          var numBars = root.showText ? 16 : 22
          var barW = (width / numBars) * 0.48
          var gap = (width / numBars) * 0.52
          ctx.fillStyle = buildFlow(0, dimAlpha)
          for (var b = 0; b < numBars; b++) {
            var pos = (b / Math.max(1, numBars - 1)) * 7.0
            var bLo = Math.floor(pos)
            var bHi = Math.min(7, bLo + 1)
            var frac = pos - bLo
            var bandVal = (bands[bLo] || 0) * (1.0 - frac) + (bands[bHi] || 0) * frac
            var bh = Math.max(1.5, Math.min(height * 0.9, bandVal * height * 0.85 + (bLo < 2 ? beat * height * 0.14 : 0)))
            var bx = b * (barW + gap) + gap / 2
            var by = midY - bh / 2
            ctx.fillRect(bx, by, barW, bh)
          }
        } else if (mode === "dots") {
          // 3. REAL SPECTRUM WAVE MATRIX BEADS
          var numDots = root.showText ? 14 : 18
          var step = width / (numDots + 1)
          ctx.fillStyle = buildFlow(1.5, dimAlpha)
          for (var d = 1; d <= numDots; d++) {
            var dx = d * step
            var dPos = ((d - 1) / Math.max(1, numDots - 1)) * 7.0
            var dLo = Math.floor(dPos)
            var dHi = Math.min(7, dLo + 1)
            var dFrac = dPos - dLo
            var dBand = (bands[dLo] || 0) * (1.0 - dFrac) + (bands[dHi] || 0) * dFrac
            var dotOsc = Math.sin(phase * 2.0 + d * 0.65)
            var dy = midY + dotOsc * dBand * (height * 0.4)
            var r = 1.2 + dBand * 1.4 + beat * 0.8
            ctx.beginPath()
            ctx.arc(dx, dy, r, 0, Math.PI * 2)
            ctx.fill()
          }
        } else if (mode === "particles") {
          // 4. REAL-ENERGY SOUND DUST / SPARKS
          var numParts = root.showText ? 12 : 16
          ctx.fillStyle = buildFlow(0.8, dimAlpha)
          for (var pIdx = 0; pIdx < numParts; pIdx++) {
            var pBand = bands[pIdx % 8] || energy
            var px = ((pIdx * (width / numParts) + (phase / (Math.PI * 2)) * width * (0.5 + energy * 0.7)) % width)
            var py = midY + Math.sin(px * 0.08 + phase + pIdx) * pBand * (height * 0.42)
            ctx.beginPath()
            ctx.arc(px, py, 1.0 + pBand * 1.3 + beat * 0.7, 0, Math.PI * 2)
            ctx.fill()
          }
        } else if (mode === "pulse") {
          // 5. REAL BASS & BEAT AUDIO HEARTBEAT
          var pulseScale = 0.12 + bass * 0.58 + beat * 0.3
          var grad = ctx.createRadialGradient(width / 2, midY, 1, width / 2, midY, Math.max(2, (width / 2) * pulseScale))
          grad.addColorStop(0, root.flowPaletteColor(phase * 0.35 + 1.0, dimAlpha))
          grad.addColorStop(0.55, root.flowPaletteColor(phase * 0.35 + 2.2, dimAlpha * 0.55))
          grad.addColorStop(1, "transparent")
          ctx.fillStyle = grad
          ctx.fillRect(0, 0, width, height)
        }
      }
    }

    // Minimized Mode (Single icon)
    Item {
      anchors.fill: parent
      visible: root.isMinimized

      Text {
        anchors.centerIn: parent
        text: "󰝚"
        textFormat: Text.PlainText
        color: root.isPlaying ? root.visualizerColor : (clickArea.containsMouse ? root.visualizerColor : (root.bar ? root.bar.barForeground : Commons.Color.foreground))
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
        Behavior on color { ColorAnimation { duration: Style.duration(140) } }
      }
    }

    // Pure Minimalist Visualizer Mode (Source Glyph centered over flow)
    Item {
      anchors.fill: parent
      visible: !root.isMinimized && !root.showText

      Text {
        anchors.centerIn: parent
        text: root.hasMedia ? root.sourceIcon(root.activePlayer) : "󰝚"
        textFormat: Text.PlainText
        color: root.isPlaying ? root.visualizerColor : (root.hasMedia ? (root.bar ? root.bar.barForeground : Commons.Color.foreground) : Qt.darker(root.bar ? root.bar.barForeground : Commons.Color.foreground, 1.4))
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true
        Behavior on color { ColorAnimation { duration: Style.duration(140) } }
      }
    }

    // Full Expanded Mode (Music icon + Scrolling song name over flow)
    Row {
      id: flowRow
      anchors.centerIn: parent
      spacing: Style.space(7)
      visible: !root.isMinimized && root.showText

      // Music Icon / Source Glyph
      Text {
        id: glyph
        anchors.verticalCenter: parent.verticalCenter
        text: root.hasMedia ? root.sourceIcon(root.activePlayer) : "󰝚"
        textFormat: Text.PlainText
        color: root.isPlaying ? root.visualizerColor : (root.hasMedia ? (root.bar ? root.bar.barForeground : Commons.Color.foreground) : Qt.darker(root.bar ? root.bar.barForeground : Commons.Color.foreground, 1.4))
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.body
        font.bold: true

        Behavior on color {
          enabled: !root.bar || root.bar.foregroundAnimationEnabled
          ColorAnimation { duration: Style.duration(160) }
        }
      }

      // Track Title & Artist with smooth marquee scroll, or idle placeholder
      Item {
        id: scrollClip
        width: root.hasMedia ? Math.min(root.maxLabelWidth, titleRow.implicitWidth) : idleLabel.implicitWidth
        height: Math.max(glyph.implicitHeight, Style.space(16))
        clip: true
        anchors.verticalCenter: parent.verticalCenter
        visible: !root.bar || !root.bar.vertical

        Text {
          id: idleLabel
          visible: !root.hasMedia
          text: "Music"
          textFormat: Text.PlainText
          color: Qt.darker(root.bar ? root.bar.foreground : Commons.Color.foreground, 1.4)
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.bodySmall
          font.bold: true
          anchors.verticalCenter: parent.verticalCenter
        }

        Row {
          id: titleRow
          visible: root.hasMedia
          spacing: Style.space(5)
          anchors.verticalCenter: parent.verticalCenter

          property bool needsScroll: titleRow.implicitWidth > root.maxLabelWidth

          Text {
            id: titleText
            text: root.title
            textFormat: Text.PlainText
            color: root.bar ? root.bar.barForeground : Commons.Color.foreground
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            id: sepText
            visible: root.artist !== ""
            text: "·"
            textFormat: Text.PlainText
            color: Qt.darker(root.bar ? root.bar.barForeground : Commons.Color.foreground, 1.5)
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            id: artistText
            visible: root.artist !== ""
            text: root.artist
            textFormat: Text.PlainText
            color: Qt.darker(root.bar ? root.bar.foreground : Commons.Color.foreground, 1.3)
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
            anchors.verticalCenter: parent.verticalCenter
          }

          SequentialAnimation on x {
            id: scrollAnim
            running: titleRow.needsScroll && !root.popupOpen && root.visible && !root.underFullscreen
              && !Style.reduceMotion && (!root.bar || (!root.bar.vertical && !root.bar.barHidden && !root.bar.sessionLocked))
              && root.hasMedia && !root.isMinimized && root.showText
            loops: Animation.Infinite
            // A stopped animation leaves x at its last animated value. Without
            // this reset, a long title that scrolled and is then replaced by a
            // short one stays shifted left inside the clipping Item and loses
            // its beginning until another long title starts scrolling.
            onRunningChanged: if (!running) titleRow.x = 0

            PauseAnimation { duration: Style.duration(2500) }
            NumberAnimation {
              to: -(titleRow.implicitWidth - scrollClip.width)
              duration: Style.duration(Math.max(3000, (titleRow.implicitWidth - scrollClip.width) * 35))
              easing.type: Easing.Linear
            }
            PauseAnimation { duration: Style.duration(2000) }
            NumberAnimation {
              to: 0
              duration: Style.duration(Math.max(1500, (titleRow.implicitWidth - scrollClip.width) * 15))
              easing.type: Easing.InOutQuad
            }
          }
        }

      }
    }
  }

  // Interactive Bar Click Area
  MouseArea {
    id: clickArea
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    width: pill.width
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

    onClicked: function(mouse) {
      if (mouse.button === Qt.MiddleButton) {
        root.runAction("playPause", root.activePlayer)
      } else if (mouse.button === Qt.RightButton) {
        _writeTextGate = true
        root.showText = !root.showText
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
    onWheel: function(wheel) {
      if (!root.activePlayer) return
      if (wheel.angleDelta.y > 0) {
        root.runAction("previous", root.activePlayer)
      } else if (wheel.angleDelta.y < 0) {
        root.runAction("next", root.activePlayer)
      }
    }
    onEntered: if (root.bar) root.bar.showTooltip(root, root.hasMedia ? MediaModel.sanitizeText(root.title + (root.artist ? " — " + root.artist : "")) : "Music Player (Right-click: Toggle Text)")
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  // Built-in Synced Lyrics Strip beside the media capsule
  Item {
    id: lyricsStrip
    anchors.left: pill.right
    anchors.leftMargin: root.lyricsShown ? Style.space(6) : 0
    anchors.verticalCenter: parent.verticalCenter
    width: root.lyricsShown ? Style.space(300) : 0
    height: parent.height
    visible: width > 0
    clip: true

    Behavior on width {
      NumberAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic }
    }

    Item {
      anchors.fill: parent
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      clip: true

      Item {
        id: lyricViewport
        anchors.fill: parent
        visible: root.lyricsStatus === "" && root.currentLyricIndex >= 0
        opacity: visible ? 1 : 0
        scale: visible ? 1 : 0.96
        Behavior on opacity { NumberAnimation { duration: Style.duration(260); easing.type: Easing.InOutQuad } }
        Behavior on scale { NumberAnimation { duration: Style.duration(260); easing.type: Easing.InOutQuad } }

        Text {
          id: lyricText
          x: 0
          height: parent.height
          width: Math.max(parent.width, implicitWidth)
          anchors.verticalCenter: parent.verticalCenter
          text: root.lyricMarkup()
          textFormat: Text.RichText
          horizontalAlignment: Text.AlignLeft
          verticalAlignment: Text.AlignVCenter
          wrapMode: Text.NoWrap
          color: root.lyricColor
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.bodySmall
          font.bold: true
        }

        SequentialAnimation {
          id: lyricScroll
          running: root.lyricsShown && root.visible && !root.underFullscreen && !Style.reduceMotion
            && (!root.bar || (!root.bar.barHidden && !root.bar.sessionLocked))
            && lyricText.width > lyricViewport.width
          loops: Animation.Infinite
          onRunningChanged: if (!running) lyricText.x = 0

          PauseAnimation { duration: Style.duration(1100) }
          NumberAnimation {
            target: lyricText
            property: "x"
            to: -(lyricText.width - lyricViewport.width)
            duration: Style.duration(Math.max(1800, (lyricText.width - lyricViewport.width) * 28))
            easing.type: Easing.Linear
          }
          PauseAnimation { duration: Style.duration(800) }
          NumberAnimation {
            target: lyricText
            property: "x"
            to: 0
            duration: Style.duration(450)
            easing.type: Easing.OutQuad
          }
        }
      }

      Text {
        anchors.fill: parent
        visible: root.lyricsStatus !== ""
        textFormat: Text.PlainText
        text: root.lyricsStatus.indexOf("unavailable") !== -1
          ? "No lyrics"
          : (root.lyricsStatus || "Loading lyrics...")
        color: Qt.darker(root.lyricColor, 1.2)
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.bodySmall
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
      }
    }
  }

  // Dedicated Floating Player & Source Selection Window
  PopupCard {
    id: popup
    anchorItem: pill
    bar: root.bar
    owner: root
    open: root.popupOpen
    padding: 0
    contentWidth: popup.fittedContentWidth(Style.space(340))
    contentHeight: popup.fittedContentHeight(column.implicitHeight + popup.contentPadding * 2)

    readonly property real contentPadding: Style.spacing.popupPadding
    readonly property real innerRadius: Math.max(0, Style.cornerRadius - Math.max(
      Border.top(borderSpec) || 0, Border.right(borderSpec) || 0,
      Border.bottom(borderSpec) || 0, Border.left(borderSpec) || 0))
    readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
    readonly property color mutedFg: Qt.darker(fg, 1.35)
    readonly property color dimFg: Qt.darker(fg, 1.6)

    // Full-card album-art backdrop, behind every section.
    Rectangle {
      id: popupBackdropFrame
      anchors.fill: parent
      radius: popup.innerRadius
      clip: true
      color: Util.alpha(popup.fg, 0.04)
      z: -1

      Image {
        id: popupBackdrop
        anchors.fill: parent
        source: root.displayedArtworkSource || root.artworkSource
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
        sourceSize.width: Math.round(width * Screen.devicePixelRatio)
        sourceSize.height: Math.round(height * Screen.devicePixelRatio)
        opacity: status === Image.Ready ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Style.duration(300); easing.type: Easing.InOutQuad } }
      }

      MultiEffect {
        anchors.fill: popupBackdrop
        source: popupBackdrop
        autoPaddingEnabled: false
        blurEnabled: popupBackdrop.status === Image.Ready
        blur: 1.0
        blurMax: 96
        blurMultiplier: 1.15
        saturation: -0.15
        brightness: -0.1
      }

      // Scrim keeps every section readable over bright cover art.
      Rectangle {
        anchors.fill: parent
        gradient: Gradient {
          GradientStop { position: 0.0; color: Util.alpha(Commons.Color.background, 0.28) }
          GradientStop { position: 0.45; color: Util.alpha(Commons.Color.background, 0.62) }
          GradientStop { position: 1.0; color: Util.alpha(Commons.Color.background, 0.9) }
        }
      }
    }

    Column {
      id: column
      anchors.fill: parent
      anchors.margins: popup.contentPadding
      spacing: Style.space(12)

      // Hero section: large centered artwork and metadata over the backdrop.
      BorderSurface {
        id: hero
        width: parent.width
        height: heroColumn.implicitHeight + Style.space(16)
        color: "transparent"
        borderSpec: Border.none()

        Column {
          id: heroColumn
          anchors.centerIn: parent
          width: parent.width - Style.space(24)
          spacing: Style.space(6)

          // Former source badge, kept invisible so the gap above the cover
          // art stays exactly as before.
          Row {
            anchors.horizontalCenter: parent.horizontalCenter
            opacity: 0
            spacing: Style.space(4)

            Text {
              text: root.hasMedia ? root.sourceIcon(root.activePlayer) : "󰝚"
              textFormat: Text.PlainText
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.caption
              anchors.verticalCenter: parent.verticalCenter
            }

            Text {
              text: root.hasMedia ? root.sourceName(root.activePlayer).toUpperCase() : "MUSIC"
              textFormat: Text.PlainText
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.caption
              font.bold: true
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          // Large centered cover art with crossfade between tracks.
          BorderSurface {
            anchors.horizontalCenter: parent.horizontalCenter
            width: Style.space(112)
            height: width
            radius: 0
            clip: true
            color: Util.alpha(popup.fg, 0.08)
            borderSpec: Border.none()

            Image {
              id: previousArtwork
              anchors.fill: parent
              anchors.margins: Style.space(1)
              fillMode: Image.PreserveAspectCrop
              asynchronous: true
              autoTransform: true
              sourceSize.width: Style.space(224)
              sourceSize.height: Style.space(224)
              source: root.previousArtworkSource
              visible: source !== "" && artwork.opacity < 1
            }

            Image {
              id: artwork
              anchors.fill: parent
              anchors.margins: Style.space(1)
              fillMode: Image.PreserveAspectCrop
              asynchronous: true
              autoTransform: true
              sourceSize.width: Style.space(224)
              sourceSize.height: Style.space(224)
              source: root.displayedArtworkSource || root.artworkSource
              opacity: status === Image.Ready ? 1 : 0
              visible: source !== "" && status === Image.Ready
              Behavior on opacity { NumberAnimation { duration: Style.duration(350); easing.type: Easing.InOutQuad } }
            }

            Image {
              id: heroAppIcon
              anchors.centerIn: parent
              width: Style.space(56)
              height: width
              fillMode: Image.PreserveAspectFit
              sourceSize.width: Math.round(width * Screen.devicePixelRatio)
              sourceSize.height: Math.round(height * Screen.devicePixelRatio)
              source: artwork.status !== Image.Ready ? root.activeAppIcon : ""
              visible: artwork.status !== Image.Ready && status === Image.Ready
            }

            Text {
              anchors.centerIn: parent
              visible: artwork.status !== Image.Ready && heroAppIcon.status !== Image.Ready
              text: root.hasMedia ? root.sourceIcon(root.activePlayer) : "󰝚"
              textFormat: Text.PlainText
              color: root.sourceBadgeColor(root.activePlayer)
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.displayLarge
            }
          }

          Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.title || "Nothing playing"
            textFormat: Text.PlainText
            color: popup.fg
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.subtitle
            font.bold: true
            elide: Text.ElideRight
            topPadding: Style.space(2)
          }

          Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.artist
            textFormat: Text.PlainText
            color: popup.mutedFg
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
            visible: text !== ""
          }

          Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.album
            textFormat: Text.PlainText
            color: popup.dimFg
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
            visible: text !== ""
          }
        }
      }

      // Clickable sine-wave track progress and seek control.
      Column {
        width: parent.width
        spacing: Style.space(3)
        visible: root.trackLength > 0

        Item {
          width: parent.width
          height: Style.space(16)
          Text {
            id: elapsedTime
            text: root.formatTime(root.trackPosition)
            textFormat: Text.PlainText
            anchors.left: parent.left
            color: popup.mutedFg
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.caption
          }
          Text {
            text: "-" + root.formatTime(root.trackLength - root.trackPosition)
            textFormat: Text.PlainText
            anchors.right: parent.right
            color: popup.dimFg
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: Style.font.caption
          }
        }

        Canvas {
          id: seekWaveform
          width: parent.width
          height: Style.space(22)
          onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            var midY = height / 2
            var amp = Math.max(2, height / 2 - 2)
            var cycles = 3
            var steps = Math.max(64, Math.round(width / 2))
            var progressX = width * root.trackProgress

            // One full sine path across the canvas, stroked from the
            // current origin so the same curve can be drawn twice.
            function traceWave() {
              ctx.beginPath()
              for (var i = 0; i <= steps; i++) {
                var x = width * i / steps
                var y = midY - amp * Math.sin((i / steps) * cycles * 2 * Math.PI)
                if (i === 0) ctx.moveTo(x, y)
                else ctx.lineTo(x, y)
              }
              ctx.stroke()
            }

            ctx.lineWidth = 2
            ctx.lineCap = "round"
            ctx.lineJoin = "round"

            // Unplayed remainder.
            ctx.strokeStyle = Util.alpha(popup.fg, 0.18)
            traceWave()

            // Played portion, clipped to the progress point.
            ctx.save()
            ctx.beginPath()
            ctx.rect(0, 0, progressX, height)
            ctx.clip()
            ctx.strokeStyle = root.visualizerColor
            traceWave()
            ctx.restore()

            // Playhead dot riding the wave.
            var playheadY = midY - amp * Math.sin(root.trackProgress * cycles * 2 * Math.PI)
            ctx.beginPath()
            ctx.arc(progressX, playheadY, 3, 0, 2 * Math.PI)
            ctx.fillStyle = root.visualizerColor
            ctx.fill()
          }

          MouseArea {
            anchors.fill: parent
            cursorShape: root.timelineSeekable ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: function(mouse) {
              if (!root.timelineSeekable) return
              root.seekTrack(Math.max(0, Math.min(1, mouse.x / width)))
            }
          }
        }

        Connections {
          target: root
          function onTrackProgressChanged() { seekWaveform.requestPaint() }
        }
      }

      // Transport controls centered in the row; volume is pinned to the left
      // edge (slider popover on hover) and the lyrics button to the right.
      Item {
        id: transportHost
        width: parent.width
        height: transportRow.height

        Row {
          id: transportRow
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.space(10)

          TransportButton {
            glyph: "󰒮"
            bordered: false
            enabled: Boolean(root.activePlayer && root.activePlayer.canGoPrevious)
            onActivated: root.runAction("previous", root.activePlayer)
          }

          TransportButton {
            glyph: (root.usingStreamFallback ? !root.muted : root.isPlaying) ? "󰏤" : "󰐊"
            primary: true
            enabled: Boolean((root.activePlayer && (root.activePlayer.canTogglePlaying || root.activePlayer.canPlay || root.activePlayer.canPause || root.isPlaying))
              || (root.usingStreamFallback && root.hasVolumeControl))
            onActivated: root.runAction("playPause", root.activePlayer)
          }

          TransportButton {
            glyph: "󰒭"
            bordered: false
            enabled: Boolean(root.activePlayer && root.activePlayer.canGoNext)
            onActivated: root.runAction("next", root.activePlayer)
          }
        }

        // Lyrics opens the synced-lyrics panel; pinned to the right edge
        // to mirror the volume button on the left. Borderless like the
        // other secondary controls. LRCLIB is only queried after an explicit
        // click (the companion auto-closes if no lyrics are found).
        TransportButton {
          anchors.right: parent.right
          glyph: ""
          glyphIcon: Qt.resolvedUrl("lyrics-mic.svg")
          bordered: false
          active: root.lyricsPanelOpen
          enabled: Boolean(root.activePlayer && root.title)
          onActivated: root.openLyrics()
        }

        // Per-source volume: click toggles mute; hover opens a popover with
        // a liquid-fill capsule - colour rises from the bottom like a vial,
        // the whole capsule is the drag target.
        Item {
          id: volumeButton
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(32)
          height: width
          visible: root.hasVolumeControl

          property bool popoverOpen: false

          // Closing the panel must never leave the popover stuck open.
          Connections {
            target: root
            function onPopupOpenChanged() {
              if (!root.popupOpen) volumeButton.popoverOpen = false
            }
          }

          BorderSurface {
            anchors.fill: parent
            radius: width / 2
            color: volumeMouse.containsMouse ? Style.hoverFillFor(popup.fg, Commons.Color.accent) : "transparent"
            borderSpec: Border.none()

            Text {
              anchors.centerIn: parent
              text: root.muted ? "󰝟" : (root.volume > 0.5 ? "󰕾" : (root.volume > 0 ? "󰖀" : "󰕿"))
              textFormat: Text.PlainText
              color: volumeMouse.containsMouse ? Commons.Color.accent : popup.fg
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: Style.font.body
              font.bold: true
              opacity: root.muted ? 0.6 : 1.0

              Behavior on color { ColorAnimation { duration: Style.duration(140) } }
            }
          }

          MouseArea {
            id: volumeMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onEntered: { volumeHideTimer.stop(); volumeButton.popoverOpen = true }
            onExited: volumeHideTimer.start()
            onClicked: root.toggleMute()
          }

          // Liquid level capsule, only on hover. The hide timer bridges the
          // gap crossing between button and popover so it can't flicker shut.
          BorderSurface {
            id: volumePopover
            anchors.bottom: parent.top
            anchors.bottomMargin: Style.space(8)
            // Centre above the button, then pulled slightly left per
            // preference so the vial leans away from the lyric column.
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.horizontalCenterOffset: -Style.space(6)
            width: Style.space(50)
            height: Style.space(150)
            radius: Style.space(10)
            visible: volumeButton.popoverOpen && root.popupOpen
            // No card behind the control - just the floating % + vial.
            color: "transparent"
            borderSpec: Border.none()

            Column {
              anchors.fill: parent
              anchors.margins: Style.space(8)
              spacing: Style.space(6)

              Text {
                id: volumePercent
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: Math.round((root.muted ? 0 : root.volume) * 100) + "%"
                textFormat: Text.PlainText
                color: popup.fg
                font.family: root.bar ? root.bar.fontFamily : Style.font.family
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }

              Item {
                id: volumeSliderWrap
                width: parent.width
                height: parent.height - volumePercent.implicitHeight - parent.spacing

                // Liquid-only vial: the capsule carries no rim, sheen or
                // secondary level - the moving liquid is the only indicator.
                // The whole capsule stays the drag target (bottom = 0%, top =
                // 100%), and the surface ripples so volume reads as fluid.
                Item {
                  id: liquidCapsule
                  anchors.fill: parent

                  // Sub-1% collapses to a true empty state - otherwise a
                  // sliver + wave linger at "zero" and break the look.
                  readonly property real level: {
                    var v = root.muted ? 0 : Math.max(0, Math.min(1, root.volume))
                    return v < 0.01 ? 0 : v
                  }
                  readonly property color liquidColor: root.visualizerColor || Commons.Color.accent

                  // The surface is drawn from a smoothed level, so volume
                  // changes pour into place instead of jumping.
                  property real drawnLevel: level

                  Behavior on drawnLevel {
                    enabled: !liquidMouse.draggingVolume
                    NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                  }

                  // Idle ripple phase, plus a short-lived "slosh" that swells
                  // the wave while the level is pouring fast and settles after.
                  property real wavePhase: 0
                  property real slosh: 0

                  Timer {
                    interval: 34
                    repeat: true
                    running: volumePopover.visible && liquidCapsule.drawnLevel > 0.001
                    onTriggered: {
                      liquidCapsule.wavePhase += 0.115
                      liquidCapsule.slosh = Math.max(0, liquidCapsule.slosh * 0.92)
                      liquidBody.requestPaint()
                    }
                  }

                  Connections {
                    target: liquidCapsule
                    function onDrawnLevelChanged() { liquidBody.requestPaint() }
                    function onLiquidColorChanged() { liquidBody.requestPaint() }
                  }

                  Connections {
                    target: liquidCapsule
                    function onLevelChanged() {
                      liquidCapsule.slosh = Math.min(1, liquidCapsule.slosh + Math.abs(liquidCapsule.level - liquidCapsule.drawnLevel) * 26)
                      liquidBody.requestPaint()
                    }
                  }

                  // The empty-vial hint: a bare capsule fill, no rim on top.
                  // It exists so an empty vial still reads as a bar.
                  Rectangle {
                    id: vialSpace
                    anchors.fill: parent
                    radius: width / 2
                    color: liquidMouse.containsMouse ? Util.alpha(popup.fg, 0.14) : Util.alpha(popup.fg, 0.08)

                    Behavior on color { ColorAnimation { duration: Style.duration(140) } }
                  }

                  // The liquid itself: a canvas so the wave surface can be
                  // clipped to the capsule's curvature - a QML `clip` clamps
                  // to the bounding box and would square the corners off.
                  Canvas {
                    id: liquidBody
                    anchors.fill: parent
                    antialiasing: true

                    onWidthChanged: if (visible) requestPaint()
                    onHeightChanged: if (visible) requestPaint()
                    onVisibleChanged: if (visible) requestPaint()
                    Component.onCompleted: requestPaint()

                    onPaint: {
                      var ctx = getContext("2d")
                      var w = width, h = height
                      if (w < 2 || h < 2) return
                      var r = w / 2

                      ctx.reset()
                      ctx.clearRect(0, 0, w, h)

                      if (liquidCapsule.drawnLevel <= 0.001) return

                      // Round-glass clip: two arcs joined by the straight
                      // sides trace the capsule exactly.
                      ctx.beginPath()
                      ctx.arc(r, r, r, Math.PI, Math.PI * 2)
                      ctx.arc(w - r, h - r, r, 0, Math.PI)
                      ctx.closePath()
                      ctx.clip()

                      // Keep a visible surface at tiny non-zero volumes.
                      var pool = Math.min(Math.max(h * liquidCapsule.drawnLevel, 6), h)
                      var surface = h - pool

                      var amp = 1 + liquidCapsule.slosh * 1.5
                      var phase = liquidCapsule.wavePhase
                      var waveY = function(x) {
                        return surface
                          + amp * 1.2 * Math.sin((x / w) * Math.PI * 2.1 + phase * 2.0)
                          + amp * 0.6 * Math.sin((x / w) * Math.PI * 4.7 + phase * 3.2 + 1.3)
                          + amp * 0.8 * Math.sin(phase * 1.6)
                      }

                      // One continuous body of liquid, no surface line drawn
                      // over it: the silhouette is the level itself.
                      ctx.beginPath()
                      ctx.moveTo(0, waveY(0))
                      var step = Math.max(1.5, w / 24)
                      for (var x = step; x < w; x += step) ctx.lineTo(x, waveY(x))
                      ctx.lineTo(w, waveY(w))
                      ctx.lineTo(w, h)
                      ctx.lineTo(0, h)
                      ctx.closePath()

                      var c = liquidCapsule.liquidColor
                      ctx.fillStyle = "rgba(" + Math.round(c.r * 255) + ","
                        + Math.round(c.g * 255) + ","
                        + Math.round(c.b * 255) + "," + c.a + ")"
                      ctx.fill()
                    }
                  }

                  MouseArea {
                    id: liquidMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    property bool draggingVolume: false

                    // Bottom = 0%, top = 100%. Dragging while muted lifts the
                    // mute first so the fill visibly tracks the pointer.
                    function setFromY(py) {
                      var v = 1 - Math.max(0, Math.min(1, py / height))
                      if (root.muted && v > 0) root.toggleMute()
                      root.setVolume(v)
                    }

                    onPressed: function(mouse) {
                      if (mouse.button !== Qt.LeftButton) return
                      draggingVolume = true
                      setFromY(mouse.y)
                    }
                    onPositionChanged: function(mouse) {
                      if (draggingVolume) setFromY(mouse.y)
                    }
                    onReleased: function(mouse) {
                      if (mouse.button !== Qt.LeftButton) return
                      draggingVolume = false
                      setFromY(mouse.y)
                    }
                    onExited: draggingVolume = false
                    onClicked: function(mouse) {
                      if (mouse.button === Qt.RightButton) root.toggleMute()
                    }
                  }
                }
              }
            }

            // Hover keeper on top: NoButton so slider presses/wheel pass
            // through, but hover anywhere on the popover holds it open.
            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.NoButton
              cursorShape: Qt.PointingHandCursor
              onEntered: volumeHideTimer.stop()
              onExited: volumeHideTimer.start()
              onWheel: function(wheel) { wheel.accepted = false }
            }
          }

          Timer {
            id: volumeHideTimer
            interval: 160
            onTriggered: volumeButton.popoverOpen = false
          }
        }
      }

      PanelSeparator {
        foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
      }

      // Source / Player Switcher Section
      Column {
        width: parent.width
        spacing: Style.space(6)

        // Empty state when no players or audio streams are active
        Text {
          visible: root.allSources.length === 0
          text: "No active media players found."
          textFormat: Text.PlainText
          color: Qt.darker(root.bar ? root.bar.foreground : Commons.Color.foreground, 1.6)
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Style.font.bodySmall
          anchors.horizontalCenter: parent.horizontalCenter
          topPadding: Style.space(6)
          bottomPadding: Style.space(6)
        }

        // Per-App Mixer & Source Switcher Rows — click to switch, drag/scroll
        // volume bar, mute, or play/pause any running app directly.
        Column {
          id: sourceList
          width: parent.width
          spacing: Style.space(4)

          Repeater {
            model: root.allSources

            BorderSurface {
              id: sourceRow
              required property var modelData

              readonly property bool isStream: Boolean(modelData && modelData.isStream)
              readonly property var player: isStream ? null : (modelData ? modelData.player : null)
              readonly property bool selected: isStream
                ? (root.usingStreamFallback && mediaService && mediaService.activeStreamId === modelData.streamId)
                : (!root.usingStreamFallback && root.activePlayer && player
                    && root.playerCanonicalKey(root.activePlayer) === root.playerCanonicalKey(player))
              readonly property string name: isStream
                ? String(modelData.name || "Audio")
                : root.sourceName(player)
              readonly property string icon: isStream
                ? String(modelData.icon || "󰝚")
                : root.sourceIcon(player)
              readonly property string appIcon: isStream
                ? root.resolveAppIcon(modelData.desktopEntry, modelData.name)
                : root.appIconSource(player)
              readonly property var streamNode: {
                var _ps = mediaService ? mediaService.playbackStreams : []
                if (!mediaService || typeof mediaService.streamNodeForSource !== "function") return null
                return mediaService.streamNodeForSource(isStream, player, isStream ? modelData.streamId : -1)
              }
              readonly property bool hasRowVolume: Boolean(streamNode && streamNode.audio)
              readonly property real rowVolume: hasRowVolume ? Math.max(0, Math.min(1, streamNode.audio.volume)) : 1.0
              readonly property bool rowMuted: hasRowVolume ? Boolean(streamNode.audio.muted) : false
              readonly property bool rowPlaying: isStream
                ? (!rowMuted && hasRowVolume)
                : Boolean(player && player.isPlaying)
              readonly property bool canRowPause: isStream
                ? hasRowVolume
                : Boolean(player && (player.canTogglePlaying || player.canPlay || player.canPause || player.isPlaying))
              readonly property color iconColor: {
                var brand = player ? MediaModel.sourceColor(player) : ""
                if (brand && (selected || rowHovered)) return brand
                if (selected) return Commons.Color.accent
                var fg = root.bar ? root.bar.foreground : Commons.Color.foreground
                return Qt.darker(fg, 1.45)
              }
              readonly property string track: {
                if (isStream) return String(modelData.title || modelData.name || "")
                if (!player) return ""
                var t = player.trackTitle || (player.metadata && player.metadata["xesam:title"]) || ""
                var a = player.trackArtist || (player.metadata && player.metadata["xesam:artist"]) || ""
                if (t) return MediaModel.cleanTitle(t, a)
                return MediaModel.sanitizeText(player.identity || "")
              }
              readonly property bool rowHovered: rowSelectMouse.containsMouse || rowVolMouse.containsMouse || rowMuteMouse.containsMouse || rowPauseMouse.containsMouse

              width: sourceList.width
              height: Style.space(32)
              radius: Style.space(8)
              color: selected
                ? Util.alpha(Commons.Color.accent, 0.14)
                : (rowHovered ? Util.alpha(popup.fg, 0.06) : "transparent")
              borderSpec: Border.none()
              Behavior on color { ColorAnimation { duration: Style.duration(140) } }

              // Scroll anywhere on the row to adjust this app's volume by 5%.
              MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.NoButton
                onWheel: function(wheel) {
                  if (!sourceRow.hasRowVolume || !mediaService) return
                  var delta = wheel.angleDelta.y > 0 ? 0.05 : -0.05
                  mediaService.adjustNodeVolume(sourceRow.streamNode, delta)
                }
              }

              // Left clickable area: App icon + App name (selects/switches source)
              Item {
                id: rowInfoArea
                anchors.left: parent.left
                anchors.leftMargin: Style.space(6)
                anchors.right: rowControls.left
                anchors.rightMargin: Style.space(6)
                anchors.top: parent.top
                anchors.bottom: parent.bottom

                Row {
                  anchors.fill: parent
                  spacing: Style.space(7)

                  Item {
                    width: Style.space(20)
                    height: parent.height

                    Image {
                      id: sourceRowAppIcon
                      anchors.centerIn: parent
                      visible: status === Image.Ready
                      source: sourceRow.appIcon
                      sourceSize.width: Math.round(width * Screen.devicePixelRatio)
                      sourceSize.height: Math.round(height * Screen.devicePixelRatio)
                      fillMode: Image.PreserveAspectFit
                      width: Style.space(18)
                      height: width

                      layer.enabled: !sourceRow.selected
                      layer.effect: MultiEffect {
                        saturation: (sourceRow.selected || sourceRow.rowHovered) ? 0.0 : -1.0
                        Behavior on saturation {
                          NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
                        }
                      }
                    }

                    Text {
                      anchors.centerIn: parent
                      visible: sourceRowAppIcon.status !== Image.Ready
                      text: sourceRow.icon
                      textFormat: Text.PlainText
                      color: sourceRow.iconColor
                      Behavior on color { ColorAnimation { duration: Style.duration(140) } }
                      font.family: root.bar ? root.bar.fontFamily : Style.font.family
                      font.pixelSize: Style.font.body
                    }
                  }

                  Text {
                    width: Math.max(0, parent.width - Style.space(27))
                    anchors.verticalCenter: parent.verticalCenter
                    text: sourceRow.name
                    textFormat: Text.PlainText
                    color: sourceRow.selected ? popup.fg : popup.mutedFg
                    font.family: root.bar ? root.bar.fontFamily : Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    font.bold: sourceRow.selected
                    elide: Text.ElideRight
                  }
                }

                MouseArea {
                  id: rowSelectMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onEntered: {
                    if (root.bar) root.bar.showTooltip(root, sourceRow.name
                      + (sourceRow.track && sourceRow.track !== sourceRow.name ? " — " + sourceRow.track : ""))
                  }
                  onExited: if (root.bar) root.bar.hideTooltip(root)
                  onClicked: {
                    if (sourceRow.isStream) {
                      if (mediaService && typeof mediaService.selectStream === "function")
                        mediaService.selectStream(sourceRow.modelData.streamId)
                    } else {
                      root.selectPlayer(sourceRow.player)
                    }
                  }
                }
              }

              // Right per-app mixer controls: inline volume bar + mute + pause/play
              Row {
                id: rowControls
                anchors.right: parent.right
                anchors.rightMargin: Style.space(4)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(4)

                // Compact draggable per-app volume slider
                Item {
                  width: Style.space(68)
                  height: Style.space(22)
                  anchors.verticalCenter: parent.verticalCenter

                  Rectangle {
                    visible: sourceRow.hasRowVolume
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: Style.space(5)
                    radius: height / 2
                    color: Util.alpha(popup.fg, 0.16)

                    Rectangle {
                      height: parent.height
                      width: parent.width * (sourceRow.rowMuted ? 0 : sourceRow.rowVolume)
                      radius: height / 2
                      color: sourceRow.selected ? Commons.Color.accent : Util.alpha(popup.fg, 0.7)
                      Behavior on width {
                        enabled: !rowVolMouse.dragging
                        NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic }
                      }
                    }
                  }

                  MouseArea {
                    id: rowVolMouse
                    anchors.fill: parent
                    enabled: sourceRow.hasRowVolume
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    property bool dragging: false

                    function applyX(px) {
                      if (!sourceRow.hasRowVolume || !mediaService) return
                      var v = Math.max(0, Math.min(1, px / width))
                      mediaService.setNodeVolume(sourceRow.streamNode, v)
                    }

                    onEntered: {
                      if (enabled && root.bar) {
                        var pct = Math.round((sourceRow.rowMuted ? 0 : sourceRow.rowVolume) * 100)
                        root.bar.showTooltip(root, sourceRow.name + " volume: " + pct + "%")
                      }
                    }
                    onExited: {
                      dragging = false
                      if (root.bar) root.bar.hideTooltip(root)
                    }
                    onPressed: function(mouse) {
                      dragging = true
                      applyX(mouse.x)
                    }
                    onPositionChanged: function(mouse) {
                      if (dragging) applyX(mouse.x)
                    }
                    onReleased: function(mouse) {
                      dragging = false
                      applyX(mouse.x)
                    }
                  }
                }

                // Per-app mute toggle button
                Rectangle {
                  width: Style.space(24)
                  height: width
                  radius: width / 2
                  anchors.verticalCenter: parent.verticalCenter
                  color: sourceRow.hasRowVolume && rowMuteMouse.containsMouse
                    ? Style.hoverFillFor(popup.fg, Commons.Color.accent) : "transparent"
                  opacity: sourceRow.hasRowVolume ? 1.0 : 0.25

                  Text {
                    anchors.centerIn: parent
                    text: sourceRow.rowMuted ? "󰝟" : (sourceRow.rowVolume > 0.5 ? "󰕾" : (sourceRow.rowVolume > 0 ? "󰖀" : "󰕿"))
                    textFormat: Text.PlainText
                    color: sourceRow.rowMuted ? popup.dimFg : (rowMuteMouse.containsMouse ? Commons.Color.accent : popup.mutedFg)
                    font.family: root.bar ? root.bar.fontFamily : Style.font.family
                    font.pixelSize: Style.font.bodySmall
                  }

                  MouseArea {
                    id: rowMuteMouse
                    anchors.fill: parent
                    enabled: sourceRow.hasRowVolume
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onEntered: if (enabled && root.bar) root.bar.showTooltip(root, (sourceRow.rowMuted ? "Unmute " : "Mute ") + sourceRow.name)
                    onExited: if (root.bar) root.bar.hideTooltip(root)
                    onClicked: if (mediaService) mediaService.toggleNodeMute(sourceRow.streamNode)
                  }
                }

                // Per-app play/pause button (MPRIS play/pause, or stream mute/unmute for non-MPRIS apps)
                Rectangle {
                  width: Style.space(24)
                  height: width
                  radius: width / 2
                  anchors.verticalCenter: parent.verticalCenter
                  color: sourceRow.canRowPause && rowPauseMouse.containsMouse
                    ? Style.hoverFillFor(popup.fg, Commons.Color.accent) : "transparent"
                  opacity: sourceRow.canRowPause ? 1.0 : 0.25

                  Text {
                    anchors.centerIn: parent
                    text: sourceRow.rowPlaying ? "󰏤" : "󰐊"
                    textFormat: Text.PlainText
                    color: rowPauseMouse.containsMouse ? Commons.Color.accent : (sourceRow.rowPlaying ? popup.fg : popup.mutedFg)
                    font.family: root.bar ? root.bar.fontFamily : Style.font.family
                    font.pixelSize: Style.font.bodySmall
                  }

                  MouseArea {
                    id: rowPauseMouse
                    anchors.fill: parent
                    enabled: sourceRow.canRowPause
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onEntered: if (enabled && root.bar) root.bar.showTooltip(root, (sourceRow.rowPlaying ? "Pause " : "Play ") + sourceRow.name)
                    onExited: if (root.bar) root.bar.hideTooltip(root)
                    onClicked: {
                      if (mediaService && typeof mediaService.toggleSourcePlayPause === "function") {
                        mediaService.toggleSourcePlayPause(sourceRow.isStream, sourceRow.player, sourceRow.isStream ? sourceRow.modelData.streamId : -1)
                      } else if (!sourceRow.isStream) {
                        root.runAction("playPause", sourceRow.player)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
