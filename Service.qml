import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import "MediaModel.js" as MediaModel

Item {
  id: root

  property var shell: null
  property string preferredPlayerKey: ""
  property string lastActivePlayerKey: ""
  property var playerStartedAt: ({})
  property var pendingTrackOsd: null
  property int playSerial: 0
  // Bumped by signal connections whenever any player's playback state changes.
  // This forces activePlayer (which reads this) to re-evaluate reactively.
  property int playbackVersion: 0

  readonly property var players: Mpris.players ? Mpris.players.values : []
  readonly property var nodes: Pipewire.nodes ? Pipewire.nodes.values : []

  readonly property var playbackStreams: {
    var list = []
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i]
      if (n && n.isStream && isPlaybackStream(n) && n.audio) list.push(n)
    }
    return list
  }

  // Any non-MPRIS PipeWire playback stream monitored dynamically by peak level
  // so Tide reacts to every audio/video app without app-specific hardcoding.
  readonly property var unmatchedPlaybackStreams: MediaModel.unmatchedPlaybackStreams(playbackStreams, players)
  readonly property var unmatchedPeakStreams: {
    var out = []
    for (var i = 0; i < unmatchedPlaybackStreams.length; i++) {
      var n = unmatchedPlaybackStreams[i]
      if (n && MediaModel.hasReadableChannels(n)) out.push(n)
    }
    return out
  }

  Instantiator {
    id: unmatchedMonitors
    model: root.unmatchedPeakStreams
    delegate: PwNodePeakMonitor {
      required property var modelData
      node: modelData
      enabled: true
      onPeakChanged: {
        if (peak > 0.002 && !(modelData && modelData.audio && modelData.audio.muted) && !root.mprisIsPlaying) {
          root.refreshLoudestUnmatchedStream()
        }
      }
    }
  }

  readonly property real unmatchedAudioLevel: {
    var maxPeak = 0
    for (var i = 0; i < unmatchedMonitors.count; i++) {
      var obj = unmatchedMonitors.objectAt(i)
      if (obj) maxPeak = Math.max(maxPeak, obj.peak)
    }
    return Math.max(0, Math.min(1, maxPeak))
  }

  property var activeStreamNode: null
  property var preferredStreamNode: null
  property bool activeStreamPlaying: false

  // Always pick the loudest active unmuted, uncorked non-MPRIS stream so a
  // paused, quiet, or muted stream cannot steal focus from an actively playing app.
  function refreshLoudestUnmatchedStream() {
    var bestNode = null
    var bestPeak = 0.002
    for (var i = 0; i < unmatchedMonitors.count; i++) {
      var obj = unmatchedMonitors.objectAt(i)
      if (!obj || !obj.node) continue
      if (obj.node.audio && obj.node.audio.muted) continue
      var props = MediaModel.nodeProps(obj.node)
      if (props["pulse.corked"] === "true" || props["pulse.corked"] === true) continue
      if (obj.peak > bestPeak) {
        bestPeak = obj.peak
        bestNode = obj.node
      }
    }
    if (!bestNode) return
    root.activeStreamNode = bestNode
    root.activeStreamPlaying = true
    unmatchedStreamHoldTimer.restart()
  }

  Timer {
    id: unmatchedStreamHoldTimer
    interval: 1800
    repeat: false
    onTriggered: root.activeStreamPlaying = false
  }

  onPlaybackStreamsChanged: {
    var activeAlive = false
    var prefAlive = false
    for (var i = 0; i < playbackStreams.length; i++) {
      if (root.activeStreamNode && playbackStreams[i] === root.activeStreamNode) activeAlive = true
      if (root.preferredStreamNode && playbackStreams[i] === root.preferredStreamNode) prefAlive = true
    }
    if (root.activeStreamNode && !activeAlive) {
      unmatchedStreamHoldTimer.stop()
      root.activeStreamPlaying = false
      root.activeStreamNode = null
    }
    if (root.preferredStreamNode && !prefAlive) {
      root.preferredStreamNode = null
    }
    sourcePlayersRefreshTimer.restart()
  }

  onUnmatchedPlaybackStreamsChanged: sourcePlayersRefreshTimer.restart()

  readonly property bool mprisIsPlaying: isPlayerActive(activePlayer)
  onMprisIsPlayingChanged: {
    if (mprisIsPlaying) {
      unmatchedStreamHoldTimer.stop()
      root.activeStreamPlaying = false
      root.activeStreamNode = null
      root.preferredStreamNode = null
    }
  }

  readonly property var shownStreamNode: {
    if (!mprisIsPlaying && activeStreamNode !== null && activeStreamPlaying) return activeStreamNode
    if (!mprisIsPlaying && preferredStreamNode !== null) return preferredStreamNode
    if (activePlayer === null && activeStreamNode !== null) return activeStreamNode
    return null
  }
  readonly property bool usingStreamFallback: shownStreamNode !== null
  readonly property int activeStreamId: shownStreamNode ? Number(shownStreamNode.id) : -1
  readonly property var activeStreamInfo: usingStreamFallback ? MediaModel.streamDisplayInfo(shownStreamNode) : null
  readonly property string streamIcon: activeStreamInfo ? activeStreamInfo.icon : ""
  readonly property string streamSourceName: activeStreamInfo ? activeStreamInfo.sourceName : ""
  readonly property string streamDesktopEntry: activeStreamInfo ? activeStreamInfo.desktopEntry : ""

  // Per-app volume: the PipeWire stream node correlated to the active player or stream.
  readonly property var activePlayerStream: usingStreamFallback
    ? shownStreamNode
    : (activePlayer ? MediaModel.findPlayerStream(activePlayer, playbackStreams) : null)
  readonly property bool hasVolumeControl: activePlayerStream !== null && activePlayerStream.audio !== null
  readonly property real volume: hasVolumeControl ? activePlayerStream.audio.volume : 1.0
  readonly property bool muted: hasVolumeControl ? activePlayerStream.audio.muted : false

  function setVolume(value) {
    if (!hasVolumeControl) return false
    if (typeof value !== "number" || !isFinite(value)) return false
    activePlayerStream.audio.volume = Math.max(0, Math.min(1, value))
    return true
  }

  function adjustVolume(delta) {
    if (!hasVolumeControl) return false
    return setVolume(activePlayerStream.audio.volume + delta)
  }

  function toggleMute() {
    if (!hasVolumeControl) return false
    var nextMuted = !activePlayerStream.audio.muted
    activePlayerStream.audio.muted = nextMuted
    if (usingStreamFallback && nextMuted) {
      unmatchedStreamHoldTimer.stop()
      root.activeStreamPlaying = false
    }
    return true
  }

  function streamNodeForId(streamId) {
    var targetId = Number(streamId)
    if (!isFinite(targetId)) return null
    for (var i = 0; i < playbackStreams.length; i++) {
      if (playbackStreams[i] && Number(playbackStreams[i].id) === targetId) return playbackStreams[i]
    }
    return null
  }

  function streamNodeForSource(isStream, player, streamId) {
    if (isStream) return streamNodeForId(streamId)
    return player ? MediaModel.findPlayerStream(player, playbackStreams) : null
  }

  function setNodeVolume(node, value) {
    if (!node || !node.audio) return false
    if (typeof value !== "number" || !isFinite(value)) return false
    var clamped = Math.max(0, Math.min(1, value))
    if (node.audio.muted && clamped > 0) node.audio.muted = false
    node.audio.volume = clamped
    return true
  }

  function adjustNodeVolume(node, delta) {
    if (!node || !node.audio) return false
    return setNodeVolume(node, node.audio.volume + delta)
  }

  function toggleNodeMute(node) {
    if (!node || !node.audio) return false
    var nextMuted = !node.audio.muted
    node.audio.muted = nextMuted
    if (nextMuted && root.activeStreamNode === node) {
      unmatchedStreamHoldTimer.stop()
      root.activeStreamPlaying = false
    }
    return true
  }

  Process {
    id: streamKeyProc
  }

  // Sends a real media key (XF86AudioPlay/Next/Prev) directly to a non-MPRIS
  // app's Hyprland window (resolved generically via PipeWire PID/client/class
  // without stealing focus or faking pause with mute).
  function sendWindowMediaKey(node, action) {
    if (!node) return false
    var key = ""
    if (action === "playPause" || action === "play" || action === "pause") key = "XF86AudioPlay"
    else if (action === "next") key = "XF86AudioNext"
    else if (action === "previous") key = "XF86AudioPrev"
    else return false

    var props = MediaModel.nodeProps(node)
    var pid = String(props["application.process.id"] || "").trim()
    var clientId = String(props["client.id"] || "").trim()
    var binary = String(props["application.process.binary"] || "").trim()
    var appName = String(props["application.name"] || node.description || "").trim()
    var mediaName = String(props["media.name"] || "").trim()

    streamKeyProc.running = false
    streamKeyProc.command = [
      "python3", "-c",
      "import json, re, subprocess, sys\n"
      + "key, pid_s, cid_s, binary, app_name, media_name = sys.argv[1:7]\n"
      + "if key not in ('XF86AudioPlay', 'XF86AudioPause', 'XF86AudioNext', 'XF86AudioPrev'):\n"
      + "    sys.exit(1)\n"
      + "def norm(s):\n"
      + "    return re.sub(r'[^a-z0-9]+', '', (s or '').lower())\n"
      + "def ancestors(p):\n"
      + "    out = set()\n"
      + "    cur = p\n"
      + "    for _ in range(4):\n"
      + "        if not cur or cur <= 1 or cur in out: break\n"
      + "        out.add(cur)\n"
      + "        try:\n"
      + "            stat = open(f'/proc/{cur}/stat').read()\n"
      + "            cur = int(stat[stat.rfind(')') + 2:].split()[1])\n"
      + "        except Exception:\n"
      + "            break\n"
      + "    return out\n"
      + "pid = int(pid_s) if pid_s.isdigit() else 0\n"
      + "if not pid and cid_s.isdigit():\n"
      + "    try:\n"
      + "        cid = int(cid_s)\n"
      + "        dump = json.loads(subprocess.check_output(['pw-dump'], stderr=subprocess.DEVNULL))\n"
      + "        for o in dump:\n"
      + "            if o.get('id') == cid and o.get('type') == 'PipeWire:Interface:Client':\n"
      + "                p = o.get('info', {}).get('props', {}).get('application.process.id')\n"
      + "                if p and str(p).isdigit(): pid = int(p)\n"
      + "                break\n"
      + "    except Exception:\n"
      + "        pass\n"
      + "try:\n"
      + "    clients = json.loads(subprocess.check_output(['hyprctl', 'clients', '-j'], stderr=subprocess.DEVNULL))\n"
      + "except Exception:\n"
      + "    sys.exit(1)\n"
      + "hints = [norm(x) for x in (binary, app_name) if len(norm(x)) >= 2]\n"
      + "m_norm = norm(media_name)\n"
      + "pid_anc = ancestors(pid)\n"
      + "best_addr, best_score = '', -1\n"
      + "for c in clients:\n"
      + "    addr = str(c.get('address') or '')\n"
      + "    if not re.fullmatch(r'0x[0-9a-fA-F]+', addr): continue\n"
      + "    wpid = int(c.get('pid') or 0)\n"
      + "    score = 0\n"
      + "    if pid and wpid == pid:\n"
      + "        score = 100\n"
      + "    elif pid and (wpid in pid_anc or pid in ancestors(wpid)):\n"
      + "        score = 80\n"
      + "    else:\n"
      + "        wkeys = [norm(c.get('class')), norm(c.get('initialClass'))]\n"
      + "        for h in hints:\n"
      + "            for wk in wkeys:\n"
      + "                if not wk: continue\n"
      + "                if h == wk: score = max(score, 60)\n"
      + "                elif len(h) >= 3 and len(wk) >= 3 and (h in wk or wk in h): score = max(score, 40)\n"
      + "    if score <= 0: continue\n"
      + "    t_norm = norm(c.get('title'))\n"
      + "    if m_norm and len(m_norm) >= 4 and t_norm and (m_norm in t_norm or t_norm in m_norm):\n"
      + "        score += 10\n"
      + "    if score > best_score:\n"
      + "        best_score, best_addr = score, addr\n"
      + "if not best_addr:\n"
      + "    sys.exit(1)\n"
      + "lua = (\n"
      + "    f'for _, w in ipairs(hl.get_windows()) do '\n"
      + "    f'if tostring(w.address) == \"{best_addr}\" then '\n"
      + "    f'hl.dispatch(hl.dsp.send_key_state({{ mods = \"\", key = \"{key}\", state = \"down\", window = w }})); '\n"
      + "    f'hl.timer(function() hl.dispatch(hl.dsp.send_key_state({{ mods = \"\", key = \"{key}\", state = \"up\", window = w }})) end, {{ timeout = 40, type = \"oneshot\" }}); '\n"
      + "    f'break end end'\n"
      + ")\n"
      + "subprocess.run(['hyprctl', 'eval', lua], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)\n",
      key, pid, clientId, binary, appName, mediaName
    ]
    streamKeyProc.running = true
    return true
  }

  function toggleSourcePlayPause(isStream, player, streamId) {
    if (isStream) {
      var node = streamNodeForId(streamId)
      return sendWindowMediaKey(node, "playPause")
    }
    if (!player) return false
    return runAction("playPause", false, playerKey(player))
  }

  // Live audio level for the active player, so the bar visualizer's amplitude
  // tracks real loudness instead of a synthetic pulse. Deliberately NOT the same
  // single correlated node volume control uses (activePlayerStream/findPlayerStream
  // just take the first match): a player like a browser can have several
  // simultaneous PipeWire streams (multiple tabs/windows playing audio at once),
  // all reporting as the same generic app name with no per-tab property to
  // distinguish them, so the first match isn't necessarily the one actually
  // producing sound. Reproduced live: audioLevel stayed exactly 0 across 10
  // samples over 3s while a video was audibly playing, because 5 simultaneous
  // Chromium streams existed and the monitored one wasn't the loud one. Monitor
  // every matching stream and take the loudest instead.
  readonly property var audioCandidateStreams: activePlayer ? MediaModel.matchingActiveStreams(activePlayer, playbackStreams) : []

  // Only streams whose channel map is known get a PwNodePeakMonitor. The others
  // (Spotify maps [Unknown, Unknown] on this system) make the monitor fail on
  // every single sample - one ERROR line per sample in the journal, with a flat
  // 0 peak - so the fallback meter below covers them instead.
  readonly property var peakCandidateStreams: {
    var out = []
    for (var i = 0; i < audioCandidateStreams.length; i++) {
      var n = audioCandidateStreams[i]
      if (n && MediaModel.hasReadableChannels(n)) out.push(n)
    }
    return out
  }

  Instantiator {
    id: audioCandidateMonitors
    model: root.peakCandidateStreams
    delegate: PwNodePeakMonitor {
      required property var modelData
      node: modelData
      enabled: true
    }
  }

  readonly property real builtinAudioLevel: {
    var maxPeak = 0
    if (root.usingStreamFallback) {
      maxPeak = root.unmatchedAudioLevel
    } else {
      for (var i = 0; i < audioCandidateMonitors.count; i++) {
        var obj = audioCandidateMonitors.objectAt(i)
        if (obj) maxPeak = Math.max(maxPeak, obj.peak)
      }
    }
    return Math.max(0, Math.min(1, maxPeak))
  }

  readonly property real audioLevel: fallbackPeakActive ? fallbackPeakLevel : builtinAudioLevel
  property real audioBass: 0
  property real audioMid: 0
  property real audioTreble: 0
  property real audioBeat: 0
  property var audioBands: [0, 0, 0, 0, 0, 0, 0, 0]
  readonly property bool hasAudioSpectrum: fallbackPeakActive

  // Quickshell's PwNodePeakMonitor cannot read streams whose channel map is
  // Unknown/NA (e.g. Spotify), and only exposes a single scalar peak even on
  // readable streams. Whenever playback is active on a non-Bluetooth sink, we
  // capture raw 16kHz mono PCM from the sink monitor via pw-record (--raw,
  // avoiding pw-record's default big-endian Sun .au container which caused
  // byte-swapped full-scale noise) and compute RMS loudness, 8 log-spaced FFT
  // frequency bands, bass/mid/treble energy, and onset beat punch in real time.
  // On Bluetooth sinks, pw-record stays off to avoid A2DP->HFP switching and
  // PwNodePeakMonitor provides the scalar fallback.
  readonly property bool audioLevelUnreliable: audioCandidateStreams.length > 0 && peakCandidateStreams.length === 0
  readonly property bool hasLiveAudioLevel: fallbackPeakActive || peakCandidateStreams.length > 0 || (usingStreamFallback && unmatchedPeakStreams.length > 0)

  readonly property var fallbackPeakTargetNode: {
    var sink = root.audioSink
    if (sink && sink.id !== undefined && sink.id !== null) return sink
    return audioCandidateStreams.length > 0 ? audioCandidateStreams[0] : null
  }
  property real fallbackPeakLevel: 0
  property bool fallbackPeakActive: false

  function resetAudioSpectrum() {
    root.fallbackPeakActive = false
    root.fallbackPeakLevel = 0
    root.audioBass = 0
    root.audioMid = 0
    root.audioTreble = 0
    root.audioBeat = 0
    root.audioBands = [0, 0, 0, 0, 0, 0, 0, 0]
  }

  function stopFallbackPeakMeter() {
    fallbackPeakProc.running = false
    root.resetAudioSpectrum()
  }

  function startFallbackPeakMeter() {
    var node = root.fallbackPeakTargetNode
    if (!node) return
    var nodeId = Number(node.id)
    if (!Number.isInteger(nodeId) || nodeId < 0) return

    fallbackPeakProc.running = false
    root.resetAudioSpectrum()
    // "set -m" gives the backgrounded pipeline its own process group, so a single
    // signal to the negative PID (-$JOB_PID) reaches both pw-record and python3.
    // --raw is essential: without it `pw-record -` writes big-endian Sun .au
    // (.snd header + BE16 samples), which byte-swaps quiet audio into full-scale
    // noise when unpacked as little-endian.
    fallbackPeakProc.command = [
      "bash", "-c",
      "set -uo pipefail; NODE_ID=\"$1\"; if ! [[ \"$NODE_ID\" =~ ^[0-9]+$ ]]; then exit 1; fi; set -m; pw-record --raw --latency=25ms --rate=16000 --channels=1 --format=s16 --target=\"$NODE_ID\" -P '{ stream.capture.sink=true }' - 2>/dev/null | python3 -u -c '\nimport math, struct, sys\nN, READ_N = 256, 512\ntry:\n    import numpy as np\n    USE_NP = True\n    WIN_NP = np.hanning(N)\nexcept Exception:\n    USE_NP = False\n    WIN = [0.5 * (1.0 - math.cos(2.0 * math.pi * i / (N - 1))) for i in range(N)]\n    BITREV = [int(format(i, \"08b\")[::-1], 2) for i in range(N)]\n    TW_R, TW_I = [], []\n    sz = 2\n    while sz <= N:\n        half = sz // 2\n        ang = -2.0 * math.pi / sz\n        TW_R.append([math.cos(ang * k) for k in range(half)])\n        TW_I.append([math.sin(ang * k) for k in range(half)])\n        sz *= 2\nBANDS = ((1, 3), (3, 5), (5, 9), (9, 16), (16, 28), (28, 48), (48, 80), (80, 128))\nWEIGHTS = (1.1, 1.25, 1.45, 1.7, 2.0, 2.4, 2.9, 3.4)\nref = 0.24\nprev_bands = [0.0] * 8\nread_bytes = READ_N * 2\ntry:\n    while True:\n        buf = bytearray()\n        while len(buf) < read_bytes:\n            chunk = sys.stdin.buffer.read(read_bytes - len(buf))\n            if not chunk:\n                break\n            buf.extend(chunk)\n        if len(buf) < read_bytes:\n            break\n        if USE_NP:\n            arr = np.frombuffer(buf, dtype=\"<i2\").astype(np.float64) * (1.0 / 32768.0)\n            rms = float(np.sqrt(np.mean(arr * arr)))\n            if rms < 0.0012:\n                prev_bands = [b * 0.5 for b in prev_bands]\n                ref = max(0.20, ref * 0.996)\n                print(\"0 0 0 0 0 0 0 0 0 0 0 0 0\", flush=True)\n                continue\n            spec = np.abs(np.fft.rfft(arr[-N:] * WIN_NP)) / (N * 0.25)\n            raw_bands = [float(np.sqrt(np.sum(spec[lo:hi] * spec[lo:hi]))) * w for (lo, hi), w in zip(BANDS, WEIGHTS)]\n        else:\n            samples = struct.unpack(\"<\" + str(READ_N) + \"h\", buf)\n            sq = 0.0\n            for s in samples:\n                sq += s * s\n            rms = math.sqrt(sq / READ_N) / 32768.0\n            if rms < 0.0012:\n                prev_bands = [b * 0.5 for b in prev_bands]\n                ref = max(0.20, ref * 0.996)\n                print(\"0 0 0 0 0 0 0 0 0 0 0 0 0\", flush=True)\n                continue\n            off = READ_N - N\n            re = [samples[off + BITREV[i]] * WIN[BITREV[i]] / 32768.0 for i in range(N)]\n            im = [0.0] * N\n            st, sz = 0, 2\n            while sz <= N:\n                half = sz // 2\n                tr, ti = TW_R[st], TW_I[st]\n                for start in range(0, N, sz):\n                    for k in range(half):\n                        i1 = start + k\n                        i2 = i1 + half\n                        vr = re[i2] * tr[k] - im[i2] * ti[k]\n                        vi = re[i2] * ti[k] + im[i2] * tr[k]\n                        re[i2] = re[i1] - vr\n                        im[i2] = im[i1] - vi\n                        re[i1] += vr\n                        im[i1] += vi\n                st += 1\n                sz *= 2\n            raw_bands = []\n            for (lo, hi), w in zip(BANDS, WEIGHTS):\n                acc = 0.0\n                for b in range(lo, hi):\n                    acc += re[b] * re[b] + im[b] * im[b]\n                raw_bands.append(math.sqrt(acc) / (N * 0.25) * w)\n        ref = min(0.45, max(0.20, ref * 0.996, rms * 1.35))\n        scale = 1.0 / ref\n        lvl = min(1.0, (rms * scale) ** 0.78)\n        nb = [min(1.0, (b * scale * 0.92) ** 0.8) for b in raw_bands]\n        flux = sum(max(0.0, b - pb) for b, pb in zip(raw_bands[:6], prev_bands[:6])) / 6.0\n        prev_bands = raw_bands\n        beat = min(1.0, (flux / max(0.018, ref * 0.22)) ** 0.85)\n        bass = max(nb[0], nb[1])\n        mid = max(nb[2], nb[3], nb[4]) * 0.65 + ((nb[2] + nb[3] + nb[4]) / 3.0) * 0.35\n        treble = max(nb[5], nb[6], nb[7]) * 0.6 + ((nb[5] + nb[6] + nb[7]) / 3.0) * 0.4\n        vals = [lvl, bass, mid, treble, beat] + nb\n        print(\" \".join(\"%.3f\" % v for v in vals), flush=True)\nexcept (BrokenPipeError, KeyboardInterrupt):\n    pass\n' & JOB_PID=$!; trap 'kill -TERM -- \"-$JOB_PID\" 2>/dev/null' EXIT TERM INT; wait \"$JOB_PID\"",
      "--",
      String(nodeId)
    ]
    fallbackPeakProc.running = true
  }

  // Capturing a playback stream with pw-record can make a Bluetooth sink switch
  // from A2DP music mode to the mono HFP hands-free profile, so the analyzer is
  // never used while audio is going out over Bluetooth. The pipewire sink name
  // (e.g. "bluez_output.88_C9_E8_...") is the reliable signal.
  readonly property var audioSink: Pipewire.defaultAudioSink
  readonly property real sinkVolume: (audioSink && audioSink.audio && isFinite(audioSink.audio.volume))
    ? Math.max(0, Math.min(1.5, audioSink.audio.volume)) : 1.0
  readonly property bool sinkMuted: Boolean(audioSink && audioSink.audio && audioSink.audio.muted)
  readonly property real effectiveVolume: {
    if (sinkMuted || (hasVolumeControl && muted)) return 0
    var s = Math.max(0, Math.min(1, sinkVolume))
    var a = hasVolumeControl ? Math.max(0, Math.min(1, volume)) : 1.0
    return Math.max(0, Math.min(1, s * a))
  }
  readonly property string audioSinkName: {
    var sink = root.audioSink
    if (!sink) return ""
    var props = sink.properties || {}
    return String(sink.name || props["node.name"] || props["node.description"] || "").toLowerCase()
  }
  readonly property bool bluetoothOutput: audioSinkName.indexOf("bluez") !== -1

  readonly property bool fallbackWanted: isPlaying
    && !bluetoothOutput
    && fallbackPeakTargetNode !== null

  // Single place deciding whether the pw-record analyzer should be running.
  function updateFallbackPeakMeter() {
    if (root.fallbackWanted) {
      if (!fallbackPeakProc.running) root.startFallbackPeakMeter()
    } else if (fallbackPeakProc.running || root.fallbackPeakActive) {
      root.stopFallbackPeakMeter()
    }
  }

  onFallbackWantedChanged: updateFallbackPeakMeter()

  // A different sink means a different monitor node, so the running capture has
  // to be replaced. The short delay lets the killed pw-record exit before the
  // replacement starts (Quickshell starts a queued command only after `exited`).
  onFallbackPeakTargetNodeChanged: {
    if (!root.fallbackWanted) return
    root.stopFallbackPeakMeter()
    fallbackTargetRestartTimer.restart()
  }

  Timer {
    id: fallbackTargetRestartTimer
    interval: 250
    repeat: false
    onTriggered: if (root.fallbackWanted) root.startFallbackPeakMeter()
  }

  Process {
    id: fallbackPeakProc
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: function(data) {
        var parts = String(data || "").trim().split(" ")
        if (parts.length < 13) return
        var lvl = parseFloat(parts[0])
        var bass = parseFloat(parts[1])
        var mid = parseFloat(parts[2])
        var treble = parseFloat(parts[3])
        var beat = parseFloat(parts[4])
        if (!isFinite(lvl)) return
        var bands = []
        for (var i = 0; i < 8; i++) {
          var b = parseFloat(parts[5 + i])
          bands.push(isFinite(b) ? Math.max(0, Math.min(1, b)) : 0)
        }
        root.fallbackPeakActive = true
        root.fallbackPeakLevel = Math.max(0, Math.min(1, lvl))
        root.audioBass = isFinite(bass) ? Math.max(0, Math.min(1, bass)) : 0
        root.audioMid = isFinite(mid) ? Math.max(0, Math.min(1, mid)) : 0
        root.audioTreble = isFinite(treble) ? Math.max(0, Math.min(1, treble)) : 0
        root.audioBeat = isFinite(beat) ? Math.max(0, Math.min(1, beat)) : 0
        root.audioBands = bands
      }
    }
    onExited: {
      root.resetAudioSpectrum()
    }
  }

  // Do not feed a live MPRIS model directly into a Repeater. A player can
  // disappear while Quickshell is incubating the delegate, which has produced
  // repeatable crashes in Qt6QmlModels. Keep the UI model one event-loop turn
  // behind the service mutation instead.
  property var displaySourcePlayers: []
  property var displayStreamSources: []
  readonly property var sourcePlayers: displaySourcePlayers
  readonly property var streamSources: displayStreamSources
  readonly property var sourceCyclePlayers: orderedCycleSourcePlayers()
  // playerStartedAt changes every time syncPlayingOrder() runs (it writes playerStartedAt = next).
  // syncPlayingOrder() is called on every onIsPlayingChanged (via Instantiator below) and on
  // onPlayersChanged. So activePlayer re-evaluates automatically on every pause/resume/switch.
  // playbackVersion and preferredPlayerKey are also read. lastActivePlayerKey
  // is updated by selectActivePlayer(), so reading it here would create a
  // binding loop.
  readonly property var activePlayer: {
    var _ps = playerStartedAt  // re-evaluate when any player's playing state changes
    var _pv = playbackVersion
    var _pk = preferredPlayerKey
    return selectActivePlayer()
  }

  // isPlaying reads activePlayer.isPlaying directly — a real QML property access.
  // When activePlayer switches (e.g. Spotify→YouTube), this re-evaluates immediately.
  // When the current player pauses/resumes, activePlayer.isPlaying notifies this binding.
  // An explicit MPRIS "Paused" wins over any still-live PipeWire stream (Chromium
  // pauses the video instantly but leaves its tab stream open for a while); the
  // stream fallback only applies while MPRIS reports Stopped, never Paused.
  readonly property bool isPlaying: mprisIsPlaying || (usingStreamFallback && activeStreamPlaying)

  // Per-player signal connections — use Mpris.players (UntypedObjectModel) directly
  // as the Instantiator model so Qt creates one Connections delegate per player.
  // Wire all relevant MprisPlayer notify signals so any change in state, track, or
  // metadata causes immediate UI updates.
  Instantiator {
    model: Mpris.players
    delegate: Connections {
      required property var modelData
      target: modelData
      function onIsPlayingChanged() {
        root.syncPlayingOrder()
        root.playbackVersion++
      }
      function onPlaybackStateChanged() {
        root.syncPlayingOrder()
        root.playbackVersion++
      }
      function onMetadataChanged() {
        root.playbackVersion++
      }
      function onTrackTitleChanged() {
        root.playbackVersion++
      }
      function onTrackArtistChanged() {
        root.playbackVersion++
      }
      function onTrackAlbumChanged() {
        root.playbackVersion++
      }
      function onTrackArtUrlChanged() {
        root.playbackVersion++
      }
    }
  }

  readonly property bool hasMedia: usingStreamFallback || (activePlayer !== null && (Boolean(title) || Boolean(artist) || isPlaying))
  
  readonly property string title: {
    if (activeStreamInfo) return activeStreamInfo.title
    if (!activePlayer) return ""
    var t = activePlayer.trackTitle || (activePlayer.metadata && activePlayer.metadata["xesam:title"]) || ""
    var a = activePlayer.trackArtist || (activePlayer.metadata && activePlayer.metadata["xesam:artist"]) || ""
    var cleaned = MediaModel.cleanTitle(t, a, MediaModel.sourceName(activePlayer))
    if (cleaned) return cleaned
    return MediaModel.sanitizeText(activePlayer.identity || activePlayer.desktopEntry || "Media Playing")
  }

  readonly property string artist: {
    if (activeStreamInfo) return activeStreamInfo.artist
    if (!activePlayer) return ""
    var t = activePlayer.trackTitle || (activePlayer.metadata && activePlayer.metadata["xesam:title"]) || ""
    var a = activePlayer.trackArtist || (activePlayer.metadata && activePlayer.metadata["xesam:artist"]) || ""
    return MediaModel.cleanArtist(a, t, activePlayer)
  }

  readonly property string album: usingStreamFallback ? "" : (activePlayer && activePlayer.trackAlbum ? MediaModel.cleanAlbum(activePlayer.trackAlbum) : (activePlayer && activePlayer.metadata && activePlayer.metadata["xesam:album"] ? MediaModel.cleanAlbum(activePlayer.metadata["xesam:album"]) : ""))
  property string verifiedArtUrl: ""
  property int artGeneration: 0
  property int artFetchGeneration: 0
  readonly property string rawCandidateArtUrl: usingStreamFallback ? "" : (activePlayer ? MediaModel.extractArtUrl(activePlayer) : "")
  readonly property string artUrl: verifiedArtUrl
  readonly property string artworkCachePath: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) + "/omarchy/tide/artwork.cache"

  onRawCandidateArtUrlChanged: {
    var raw = root.rawCandidateArtUrl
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

    root.verifiedArtUrl = ""
    artFetchProc.running = false
    artFetchProc.command = [
      "bash", "-c",
      "set -euo pipefail; URL=\"$1\"; CACHE_FILE=\"$2\"; CACHE_DIR=\"$(dirname \"$CACHE_FILE\")\"; mkdir -p -m 0700 \"$CACHE_DIR\"; TMP_FILE=$(mktemp -p \"$CACHE_DIR\" artwork.XXXXXX); trap 'rm -f \"${TMP_FILE:-}\"' EXIT; if [[ \"$URL\" =~ ^https:// ]]; then HTTP_CODE=$(curl -sS --max-redirs 0 --max-time 3 --max-filesize 2097152 --proto \"=https\" -w \"%{http_code}\" \"$URL\" -o \"$TMP_FILE\" 2>/dev/null || echo \"000\"); if [[ \"$HTTP_CODE\" != \"200\" ]]; then exit 1; fi; elif [[ \"$URL\" =~ ^file://(/.*) ]] || [[ \"$URL\" =~ ^(/.*) ]]; then FILE_PATH=\"${BASH_REMATCH[1]}\"; FILE_PATH=\"${FILE_PATH%%[?#]*}\"; python3 -c '\nimport os,stat,sys\np=sys.argv[1]\nfd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC)\nst=os.fstat(fd)\nif not(stat.S_ISREG(st.st_mode) and 4<=st.st_size<=2097152):\n os.close(fd)\n sys.exit(1)\nd=os.read(fd,2097152)\nos.close(fd)\nsys.stdout.buffer.write(d)\n' \"$FILE_PATH\" > \"$TMP_FILE\" 2>/dev/null; else exit 1; fi; MAGIC=$(od -N 12 -A n -t x1 \"$TMP_FILE\" 2>/dev/null | tr -d \" \\n\"); if [[ \"$MAGIC\" =~ ^89504e470d0a1a0a ]] || [[ \"$MAGIC\" =~ ^ffd8 ]] || [[ \"$MAGIC\" =~ ^47494638 ]] || [[ \"$MAGIC\" =~ ^424d ]] || [[ \"$MAGIC\" =~ ^52494646.{8}57454250 ]]; then mv -f \"$TMP_FILE\" \"$CACHE_FILE\"; exit 0; else exit 1; fi",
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
      if (root.artFetchGeneration !== root.artGeneration) return
      if (exitCode === 0) {
        root.verifiedArtUrl = "file://" + root.artworkCachePath + "?t=" + Date.now()
      } else {
        root.verifiedArtUrl = ""
      }
    }
  }

  readonly property string identity: activeStreamInfo ? activeStreamInfo.identity : (activePlayer ? MediaModel.sanitizeText(activePlayer.identity || activePlayer.desktopEntry || "") : "")

  function isProxyPlayer(player) {
    return MediaModel.isProxyPlayer(player)
  }

  function hasMetadata(player) {
    return MediaModel.hasMetadata(player)
  }

  function hasTrackMetadata(player) {
    return MediaModel.hasTrackMetadata(player)
  }

  function playerCanControl(player) {
    return MediaModel.playerCanControl(player)
  }

  function canHandleAction(player, action) {
    return MediaModel.canHandleAction(player, action)
  }

  function canCycleSource(player) {
    return MediaModel.canCycleSource(player)
  }

  function nodeProps(node) {
    return MediaModel.nodeProps(node)
  }

  function isPlaybackStream(node) {
    return MediaModel.isPlaybackStream(node)
  }

  function streamLabelKey(label) {
    return MediaModel.streamLabelKey(label)
  }

  function rawStreamLabel(node) {
    return MediaModel.rawStreamLabel(node)
  }

  function playerAppLabel(player) {
    return MediaModel.playerAppLabel(player)
  }

  function playerHasPlaybackStream(player) {
    return MediaModel.playerHasPlaybackStream(player, playbackStreams)
  }

  function playerHasActiveStream(player) {
    return MediaModel.playerHasActiveStream(player, playbackStreams)
  }

  // MPRIS PlaybackStatus can go stale while a player is actually producing audio -
  // Chromium in particular can report "Stopped" while one of its tabs still has an
  // unmuted, uncorked PipeWire stream flowing (observed live: 3 active Chromium
  // audio nodes with MPRIS PlaybackStatus == "Stopped"). But an uncorked stream
  // alone doesn't mean much - a browser can sit with several idle/silent tabs'
  // audio contexts open and uncorked with nothing actually playing. Reproduced
  // live: with Chromium's stale-Stopped tabs treated as equally "active" as a
  // genuinely-confirmed-playing Spotify, Chromium kept winning selection over
  // Spotify even while Spotify's own MPRIS said "Playing". Rank real MPRIS
  // confirmation above the stream fallback so it can never be outranked by it -
  // the fallback only matters when nothing is genuinely confirmed playing.
  // 2 = MPRIS-confirmed playing, 1 = active only via the PipeWire-stream
  // fallback, 0 = not active.
  function playerActivityRank(player) {
    if (!player) return 0
    if (player.isPlaying) return 2
    if (playerHasActiveStream(player)) return 1
    return 0
  }

  // Quickshell ships MPRIS playback state as the playbackState enum with
  // values Stopped=0, Playing=1, Paused=2 (see the service's .qmltypes).
  // There is no textual `playbackStatus` property and no Mpris.PlaybackState
  // namespace reachable from QML, so read the raw enum defensively.
  function playerStateIndex(player) {
    if (!player) return 0
    if (typeof player.playbackState === "number") return player.playbackState
    return player.isPlaying ? 1 : 0
  }

  function isPlayerActive(player) {
    if (!player) return false
    // An explicit MPRIS "Paused" is authoritative, even while the tab's
    // PipeWire stream lingers: Chromium keeps a paused video's stream
    // uncorked (silent) for a while, and the stream fallback reading that
    // as "active" is exactly what made the pause button lag behind.
    if (playerStateIndex(player) === 2) return false
    return playerActivityRank(player) > 0
  }

  function playerKey(player) {
    return MediaModel.playerKey(player)
  }

  function playerCanonicalKey(player) {
    return MediaModel.playerCanonicalKey(player)
  }

  function playerForKey(key) {
    if (!key) return null
    var cKey = key.toLowerCase().replace(/[^a-z0-9]/g, "")
    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (playerKey(p) === key || playerCanonicalKey(p) === cKey) return p
    }
    return null
  }

  function playerOrder(player, fallback) {
    var key = playerCanonicalKey(player)
    var value = key ? playerStartedAt[key] : undefined
    return value === undefined ? fallback : value
  }

  function syncPlayingOrder() {
    var next = {}
    var alive = {}
    var serial = playSerial

    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (!p || isProxyPlayer(p)) continue
      var key = playerCanonicalKey(p)
      if (!key) continue

      alive[key] = true
      if (!isPlayerActive(p)) continue

      if (playerStartedAt[key] === undefined) {
        serial += 1
        next[key] = serial
      } else {
        next[key] = playerStartedAt[key]
      }
    }

    if (preferredPlayerKey && !alive[preferredPlayerKey]) preferredPlayerKey = ""
    if (lastActivePlayerKey && !alive[lastActivePlayerKey]) lastActivePlayerKey = ""

    playSerial = serial
    playerStartedAt = next
  }

  function orderedSourcePlayers() {
    var list = []
    var seen = {}

    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (!p || isProxyPlayer(p)) continue
      var cKey = playerCanonicalKey(p)
      if (!cKey || seen[cKey]) continue
      seen[cKey] = true
      if (hasMetadata(p)) {
        // Chromium-family ghost session: closing the last browser window
        // leaves the browser process (and its MPRIS session) running in
        // background mode - "Stopped", no track metadata, and no PipeWire
        // stream left to back it. A real app that is merely stopped keeps
        // its stream or its track data, so only browser ghosts are dropped
        // here; Spotify/Stremio-style stopped apps stay listed.
        var l = playerAppLabel(p)
        if (!hasTrackMetadata(p)
            && playerStateIndex(p) === 0
            && MediaModel.matchingActiveStreams(p, playbackStreams).length === 0
            && MediaModel.areAppsInSameFamily(l, "chromium"))
          continue
        list.push(p)
      }
    }

    list.sort(function(a, b) {
      var aRank = playerActivityRank(a)
      var bRank = playerActivityRank(b)
      if (aRank !== bRank) return bRank - aRank
      if (aRank > 0) {
        var orderDelta = playerOrder(b, 0) - playerOrder(a, 0)
        if (orderDelta !== 0) return orderDelta
      }
      return labelFor(a).localeCompare(labelFor(b))
    })

    return list
  }

  function orderedCycleSourcePlayers() {
    var list = []
    var seen = {}

    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (!p || isProxyPlayer(p)) continue
      var cKey = playerCanonicalKey(p)
      if (!cKey || seen[cKey]) continue
      seen[cKey] = true
      if (canCycleSource(p)) {
        list.push(p)
      }
    }

    return list
  }

  function mostRecentPlayingPlayer() {
    var newest = null
    var newestRank = 0
    var newestOrder = -1

    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (!p || isProxyPlayer(p)) continue

      var rank = playerActivityRank(p)
      if (rank === 0) continue

      var order = playerOrder(p, i + 1)
      if (!newest || rank > newestRank || (rank === newestRank && order > newestOrder)) {
        newest = p
        newestRank = rank
        newestOrder = order
      }
    }

    return newest || null
  }

  function selectActivePlayer() {
    // 1. User explicitly selected a preferred player — stick with it until
    // they switch sources themselves. Pausing it does NOT hand the view off
    // to another playing source; it stays the displayed source while paused.
    if (preferredPlayerKey) {
      var preferred = playerForKey(preferredPlayerKey)
      if (preferred && hasMetadata(preferred)) {
        return preferred
      }
    }

    // 2. Currently playing player (picks most recently started)
    var playingPlayer = mostRecentPlayingPlayer()
    if (playingPlayer) {
      return playingPlayer
    }

    // 3. Nothing is currently playing: stick to last active player if still available
    if (lastActivePlayerKey) {
      var last = playerForKey(lastActivePlayerKey)
      if (last && hasMetadata(last)) {
        return last
      }
    }

    // 4. Fallback: first available non-proxy player with metadata
    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (p && !isProxyPlayer(p) && hasMetadata(p)) {
        return p
      }
    }

    return null
  }

  function cycleSource() {
    var list = orderedSourcePlayers()
    if (list.length <= 1) return false
    var currentKey = activePlayer ? playerCanonicalKey(activePlayer) : ""
    var currentIndex = -1
    for (var i = 0; i < list.length; i++) {
      if (playerCanonicalKey(list[i]) === currentKey) {
        currentIndex = i
        break
      }
    }
    var nextIndex = (currentIndex + 1) % list.length
    return selectPlayer(playerKey(list[nextIndex]))
  }

  function labelFor(player) {
    return MediaModel.labelFor(player)
  }

  function osdMessage(player, fallback) {
    return MediaModel.osdMessage(player, fallback)
  }

  function trackSignature(player) {
    return MediaModel.trackSignature(player)
  }

  function showOsd(actionLabel, iconName, player) {
    if (!shell) return
    shell.summon("omarchy.osd", JSON.stringify({
      icon: iconName || "media",
      message: MediaModel.sanitizeText(osdMessage(player || activePlayer, actionLabel))
    }))
  }

  function scheduleOsd(actionLabel, iconName, player, waitForTrackChange, beforeTrackSignature) {
    if (waitForTrackChange) {
      pendingTrackOsd = {
        actionLabel: actionLabel,
        iconName: iconName,
        player: player,
        playerKey: playerKey(player),
        before: beforeTrackSignature,
        attempts: 0
      }
      trackOsdTimer.restart()
    } else {
      Qt.callLater(function() { root.showOsd(actionLabel, iconName, player) })
    }
  }

  function flushPendingTrackOsd(force) {
    var pending = pendingTrackOsd
    if (!pending) return

    var player = playerForKey(pending.playerKey) || pending.player
    if (force || MediaModel.trackChanged(pending.before, player) || pending.attempts >= 10) {
      pendingTrackOsd = null
      trackOsdTimer.stop()
      root.showOsd(pending.actionLabel, pending.iconName, player)
      return
    }

    pending.attempts = pending.attempts + 1
    pendingTrackOsd = pending
    trackOsdTimer.restart()
  }

  function selectPlayer(key) {
    var player = playerForKey(key)
    if (!player || !hasMetadata(player)) return false

    unmatchedStreamHoldTimer.stop()
    root.activeStreamPlaying = false
    root.activeStreamNode = null
    root.preferredStreamNode = null

    // Switching sources hands playback over: pause whatever else is currently
    // playing so two players never run at once, then start the chosen source
    // if it can play.
    var targetKey = playerCanonicalKey(player)
    var playing = []
    for (var i = 0; i < players.length; i++) {
      var p = players[i]
      if (p && p.isPlaying && playerCanonicalKey(p) !== targetKey) playing.push(p)
    }
    for (var j = 0; j < playing.length; j++) pausePlayer(playing[j])

    preferredPlayerKey = targetKey
    if (!player.isPlaying && (player.canPlay || player.canTogglePlaying)) {
      playPlayer(player)
    }
    return true
  }

  function selectStream(streamId) {
    var targetId = Number(streamId)
    if (!isFinite(targetId)) return false
    var targetNode = null
    for (var i = 0; i < playbackStreams.length; i++) {
      if (playbackStreams[i] && Number(playbackStreams[i].id) === targetId) {
        targetNode = playbackStreams[i]
        break
      }
    }
    if (!targetNode) return false

    // Pause any playing MPRIS sources so focus hands cleanly to the selected stream.
    for (var j = 0; j < players.length; j++) {
      var p = players[j]
      if (p && p.isPlaying) pausePlayer(p)
    }

    root.preferredStreamNode = targetNode
    root.activeStreamNode = targetNode
    return true
  }

  function playPlayer(player) {
    if (!player) return false
    if (player.canPlay) {
      player.play()
      return true
    }
    if (player.canTogglePlaying && !player.isPlaying) {
      player.togglePlaying()
      return true
    }
    return false
  }

  function pausePlayer(player) {
    if (!player) return false
    if (player.canPause) {
      player.pause()
      return true
    }
    if (player.canTogglePlaying && player.isPlaying) {
      player.togglePlaying()
      return true
    }
    return false
  }

  function switchSource(delta, transferPlayback, showFeedback) {
    var list = sourceCyclePlayers
    if (!list || list.length === 0) return false

    var activeKey = playerCanonicalKey(activePlayer)
    var index = 0
    for (var i = 0; i < list.length; i++) {
      if (playerCanonicalKey(list[i]) === activeKey) {
        index = i
        break
      }
    }

    index = (index + delta + list.length) % list.length
    var current = activePlayer
    var next = list[index]
    var currentWasPlaying = current && Boolean(current.isPlaying)
    var currentKey = playerCanonicalKey(current)
    var nextKey = playerCanonicalKey(next)

    preferredPlayerKey = nextKey
    lastActivePlayerKey = nextKey

    if (transferPlayback && currentWasPlaying && next && nextKey !== currentKey) {
      var nextWasPlaying = Boolean(next.isPlaying)
      var nextStarted = nextWasPlaying || playPlayer(next)
      if (nextStarted) pausePlayer(current)
    }

    if (showFeedback !== false) Qt.callLater(function() {
      root.showOsd("Source", "media-source", next)
    })

    return true
  }

  function playerForAction(action, targetKey) {
    var targeted = playerForKey(targetKey)
    if (targeted) return targeted

    if (canHandleAction(activePlayer, action)) return activePlayer

    var list = sourcePlayers
    for (var i = 0; i < list.length; i++) {
      if (canHandleAction(list[i], action)) return list[i]
    }

    return activePlayer
  }

  function runAction(action, showFeedback, targetKey) {
    // Non-MPRIS PipeWire stream active and no explicit MPRIS target:
    // send real media keys directly to the owning app's Hyprland window
    // instead of muting the stream.
    if (!targetKey && root.usingStreamFallback && root.activePlayerStream) {
      if (action === "pause" && !root.activeStreamPlaying) return true
      if (action === "play" && root.activeStreamPlaying) return true
      if (action === "playPause" || action === "pause" || action === "play"
          || action === "next" || action === "previous") {
        return root.sendWindowMediaKey(root.activePlayerStream, action)
      }
      return false
    }

    var player = playerForAction(action, targetKey)
    var key = playerKey(player)
    var actionLabel = "Play/pause"
    var iconName = "media"
    var beforeTrackSignature = trackSignature(player)
    var handled = false

    if (action === "next") {
      actionLabel = "Next"
      iconName = "media-next"
      if (player && player.canGoNext) {
        player.next()
        handled = true
      }
    } else if (action === "previous") {
      actionLabel = "Previous"
      iconName = "media-previous"
      if (player && player.canGoPrevious) {
        player.previous()
        handled = true
      }
    } else if (action === "play") {
      actionLabel = "Play"
      iconName = "media-play"
      if (player && player.canPlay) {
        player.play()
        handled = true
      } else if (player && player.canTogglePlaying && !player.isPlaying) {
        player.togglePlaying()
        handled = true
      }
    } else if (action === "pause") {
      actionLabel = "Pause"
      iconName = "media-pause"
      if (player && player.canPause) {
        player.pause()
        handled = true
      } else if (player && player.canTogglePlaying && player.isPlaying) {
        player.togglePlaying()
        handled = true
      }
    } else if (action === "playPause") {
      var isCurrentlyPlaying = player && Boolean(player.isPlaying)
      actionLabel = isCurrentlyPlaying ? "Pause" : "Play"
      iconName = isCurrentlyPlaying ? "media-pause" : "media-play"
      if (player && typeof player.togglePlaying === "function") {
        player.togglePlaying()
        handled = true
      } else if (player && player.isPlaying && player.canPause) {
        player.pause()
        handled = true
      } else if (player && !player.isPlaying && player.canPlay) {
        player.play()
        handled = true
      }
    }

    if (handled && key) {
      var cKey = playerCanonicalKey(player)
      preferredPlayerKey = cKey
      lastActivePlayerKey = cKey
    }
    if (showFeedback !== false)
      scheduleOsd(actionLabel, iconName, player, handled && (action === "next" || action === "previous"), beforeTrackSignature)
    return handled
  }

  Component.onCompleted: {
    root.syncPlayingOrder()
    root.updateFallbackPeakMeter()
  }
  onPlayersChanged: {
    // Deferred: a live Mpris.players model materializes player objects on first
    // access, and this handler writes playerStartedAt/preferredPlayerKey - both
    // read by the activePlayer binding. Running it synchronously inside that
    // binding's evaluation produced a "Binding loop detected for property
    // activePlayer" warning on every shell start.
    Qt.callLater(root.syncPlayingOrder)
    sourcePlayersRefreshTimer.restart()
  }

  function refreshSourcePlayers() {
    displaySourcePlayers = orderedSourcePlayers().slice()
    var streams = []
    var streamRanks = []
    var seen = {}
    var activeId = shownStreamNode ? Number(shownStreamNode.id) : -1
    var raw = unmatchedPlaybackStreams || []
    for (var i = 0; i < raw.length; i++) {
      var n = raw[i]
      if (!n) continue
      var info = MediaModel.streamDisplayInfo(n)
      if (!info) continue
      var p = MediaModel.nodeProps(n)
      var isCorked = p["pulse.corked"] === "true" || p["pulse.corked"] === true
      var isMuted = Boolean(n.audio && n.audio.muted)
      var rank = Number(n.id) === activeId ? 3 : ((!isCorked && !isMuted) ? 2 : (!isCorked ? 1 : 0))
      var canonical = String(info.sourceName || info.identity || "").toLowerCase().replace(/[^a-z0-9]+/g, "")
      if (!canonical) canonical = "pw" + Number(n.id)
      var entry = {
        isStream: true,
        streamId: Number(n.id),
        key: "pw:" + Number(n.id),
        name: info.sourceName,
        title: info.title,
        artist: info.artist,
        icon: info.icon,
        desktopEntry: info.desktopEntry
      }
      if (seen[canonical] !== undefined) {
        var idx = seen[canonical]
        if (rank > streamRanks[idx]) {
          streams[idx] = entry
          streamRanks[idx] = rank
        }
        continue
      }
      seen[canonical] = streams.length
      streams.push(entry)
      streamRanks.push(rank)
    }
    displayStreamSources = streams
  }

  Timer {
    id: trackOsdTimer
    interval: 120
    repeat: false
    onTriggered: root.flushPendingTrackOsd(false)
  }

  Timer {
    id: sourcePlayersRefreshTimer
    interval: 75
    repeat: false
    triggeredOnStart: true
    onTriggered: root.refreshSourcePlayers()
  }

  PwObjectTracker { objects: root.playbackStreams }
  PwObjectTracker { objects: root.audioSink ? [root.audioSink] : [] }

  function statusJson() {
    if (root.usingStreamFallback && root.activeStreamInfo) {
      return JSON.stringify({
        hasPlayer: false,
        hasMedia: true,
        usingStreamFallback: true,
        playing: root.activeStreamPlaying,
        playingViaStream: root.activeStreamPlaying,
        serviceIsPlaying: root.isPlaying,
        audioLevel: root.audioLevel,
        audioBass: root.audioBass,
        audioMid: root.audioMid,
        audioTreble: root.audioTreble,
        audioBeat: root.audioBeat,
        hasAudioSpectrum: root.hasAudioSpectrum,
        activePlayerStreamFound: root.activePlayerStream !== null,
        audioCandidateStreamCount: root.unmatchedPlaybackStreams.length,
        peakMonitorStreamCount: root.unmatchedPeakStreams.length,
        audioLevelUnreliable: false,
        fallbackWanted: root.fallbackWanted,
        bluetoothOutput: root.bluetoothOutput,
        audioSinkName: root.audioSinkName,
        fallbackPeakActive: root.fallbackPeakActive,
        identity: root.activeStreamInfo.identity,
        desktopEntry: root.activeStreamInfo.desktopEntry,
        title: root.activeStreamInfo.title,
        artist: root.activeStreamInfo.artist,
        album: "",
        artUrl: "",
        hasVolumeControl: root.hasVolumeControl,
        volume: root.volume,
        muted: root.muted,
        sinkVolume: root.sinkVolume,
        sinkMuted: root.sinkMuted,
        effectiveVolume: root.effectiveVolume,
        canGoNext: root.activePlayerStream !== null,
        canGoPrevious: root.activePlayerStream !== null,
        canTogglePlaying: root.activePlayerStream !== null,
        position: -1,
        length: -1,
        mprisPlaying: false
      })
    }

    var p = selectActivePlayer()
    var playing = p ? (p.isPlaying === true) : false
    var playingViaStream = isPlayerActive(p)
    var t = p ? (p.trackTitle || (p.metadata && p.metadata["xesam:title"]) || "") : ""
    var a = p ? (p.trackArtist || (p.metadata && p.metadata["xesam:artist"]) || "") : ""
    var cleanedTitle = MediaModel.cleanTitle(t, a, p ? MediaModel.sourceName(p) : "")
    var finalTitle = cleanedTitle || (p ? MediaModel.sanitizeText(p.identity || p.desktopEntry || "Media Playing") : "")
    var finalArtist = p ? MediaModel.cleanArtist(a, t, p) : ""
    var finalAlbum = p ? (p.trackAlbum ? MediaModel.cleanAlbum(p.trackAlbum) : (p.metadata && p.metadata["xesam:album"] ? MediaModel.cleanAlbum(p.metadata["xesam:album"]) : "")) : ""
    var finalIdentity = p ? MediaModel.sanitizeText(p.identity || "") : ""
    var finalDesktop = p ? MediaModel.sanitizeText(p.desktopEntry || "") : ""

    return JSON.stringify({
      hasPlayer: p !== null,
      hasMedia: p !== null && (Boolean(finalTitle) || Boolean(finalArtist) || playing),
      playing: playing,
      playingViaStream: playingViaStream,
      serviceIsPlaying: root.isPlaying,
      audioLevel: root.audioLevel,
      audioBass: root.audioBass,
      audioMid: root.audioMid,
      audioTreble: root.audioTreble,
      audioBeat: root.audioBeat,
      hasAudioSpectrum: root.hasAudioSpectrum,
      activePlayerStreamFound: root.activePlayerStream !== null,
      audioCandidateStreamCount: root.audioCandidateStreams.length,
      peakMonitorStreamCount: root.peakCandidateStreams.length,
      audioLevelUnreliable: root.audioLevelUnreliable,
      fallbackWanted: root.fallbackWanted,
      bluetoothOutput: root.bluetoothOutput,
      audioSinkName: root.audioSinkName,
      fallbackPeakActive: root.fallbackPeakActive,
      identity: finalIdentity,
      desktopEntry: finalDesktop,
      title: finalTitle,
      artist: finalArtist,
      album: finalAlbum,
      artUrl: root.artUrl,
      hasVolumeControl: root.hasVolumeControl,
      volume: root.volume,
      muted: root.muted,
      sinkVolume: root.sinkVolume,
      sinkMuted: root.sinkMuted,
      effectiveVolume: root.effectiveVolume,
      canGoNext: p ? !!p.canGoNext : false,
      canGoPrevious: p ? !!p.canGoPrevious : false,
      canTogglePlaying: p ? (!!p.canTogglePlaying || !!p.canPlay || !!p.canPause) : false,
      // Debug/diagnostic fields: raw cached MPRIS values, seconds-ish as stored.
      position: p ? Number(p.position) : -1,
      length: p ? Number(p.length) : -1,
      mprisPlaying: p ? Boolean(p.isPlaying) : false
    })
  }


  IpcHandler {
    target: "media"

    function status(): string {
      return root.statusJson()
    }

    function sources(): string {
      var out = []
      for (var i = 0; i < displaySourcePlayers.length; i++) {
        var p = displaySourcePlayers[i]
        if (!p) continue
        out.push({
          kind: "mpris",
          key: playerKey(p),
          label: playerAppLabel(p),
          state: playerStateIndex(p),
          streams: MediaModel.matchingActiveStreams(p, playbackStreams).length
        })
      }
      for (var j = 0; j < displayStreamSources.length; j++) {
        var s = displayStreamSources[j]
        if (!s) continue
        out.push({
          kind: "stream",
          key: s.key,
          streamId: s.streamId,
          label: s.name,
          title: s.title,
          active: root.usingStreamFallback && root.activeStreamId === s.streamId
        })
      }
      return JSON.stringify(out)
    }

    function playPause(): string {
      return root.runAction("playPause", true) ? "ok" : "unhandled"
    }

    function next(): string {
      return root.runAction("next", true) ? "ok" : "unhandled"
    }

    function previous(): string {
      return root.runAction("previous", true) ? "ok" : "unhandled"
    }

    function play(): string {
      return root.runAction("play", true) ? "ok" : "unhandled"
    }

    function pause(): string {
      return root.runAction("pause", true) ? "ok" : "unhandled"
    }

    function sourceNext(): string {
      return root.switchSource(1, false, true) ? "ok" : "unhandled"
    }

    function sourcePrevious(): string {
      return root.switchSource(-1, false, true) ? "ok" : "unhandled"
    }

    function sourceSwitch(): string {
      return root.switchSource(1, true, true) ? "ok" : "unhandled"
    }

    function sourceSwitchPrevious(): string {
      return root.switchSource(-1, true, true) ? "ok" : "unhandled"
    }

    function volumeUp(): string {
      return root.adjustVolume(0.05) ? "ok" : "unhandled"
    }

    function volumeDown(): string {
      return root.adjustVolume(-0.05) ? "ok" : "unhandled"
    }

    function setVolume(value: real): string {
      return root.setVolume(value) ? "ok" : "unhandled"
    }

    function toggleMute(): string {
      return root.toggleMute() ? "ok" : "unhandled"
    }

    function ping(): string {
      return "ok"
    }
  }
}
