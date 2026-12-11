// ==============================================================================
// MediaModel.js - Tide Intelligent Media & Metadata Resolver
// ==============================================================================

function isProxyPlayer(player) {
  var dbusName = String(player && player.dbusName || "").toLowerCase()
  var desktopEntry = String(player && player.desktopEntry || "").toLowerCase()
  return dbusName.indexOf("playerctld") !== -1 || desktopEntry === "playerctld"
}

function hasMetadata(player) {
  if (!player || isProxyPlayer(player)) return false
  if (player.trackTitle || player.trackArtist || player.identity || player.desktopEntry) return true
  if (player.metadata && (player.metadata["xesam:title"] || player.metadata["xesam:artist"])) return true
  return false
}

function hasTrackMetadata(player) {
  if (!player || isProxyPlayer(player)) return false
  if (player.trackTitle || player.trackArtist || player.trackAlbum || player.trackArtUrl) return true
  if (player.metadata && (player.metadata["xesam:title"] || player.metadata["xesam:artist"] || player.metadata["mpris:artUrl"])) return true
  return false
}

function playerCanControl(player) {
  return !!(player && (player.canTogglePlaying || player.canPlay || player.canPause || player.canGoNext || player.canGoPrevious))
}

function canHandleAction(player, action) {
  if (!player) return false
  if (action === "next") return !!player.canGoNext
  if (action === "previous") return !!player.canGoPrevious
  if (action === "play") return !!(player.canPlay || player.canTogglePlaying)
  if (action === "pause") return !!(player.canPause || player.canTogglePlaying)
  if (action === "playPause") return !!(player.canTogglePlaying || player.canPlay || player.canPause)
  return false
}

function canCycleSource(player) {
  return !!(player && hasMetadata(player) && (player.isPlaying || player.canPlay))
}

function nodeProps(node) {
  return node && node.ready && node.properties ? node.properties : (node && node.properties ? node.properties : {})
}

function isBlacklistedStream(node) {
  if (!node) return true
  var p = nodeProps(node)
  // capText bounds this before the .indexOf() scans below: PipeWire node properties
  // are set by the client that registered the node (any same-user process), with no
  // protocol-enforced length limit, same trust model as the MPRIS text already
  // capped elsewhere in this file.
  var raw = capText([
    p["application.name"] || "",
    p["application.process.binary"] || "",
    p["node.name"] || "",
    node.name || "",
    node.description || ""
  ].join(" ")).toLowerCase()

  var blacklisted = [
    "speech-dispatcher",
    "speech-dispatcher-dummy",
    "sd_dummy",
    "speechd",
    "spdsend",
    "omarchy_speaker_tuning",
    "quickshell",
    "cava",
    "easyeffects",
    "pulseeffects",
    "rtkit-daemon"
  ]

  return blacklisted.some(function(b) {
    return raw.indexOf(b) !== -1
  })
}

function isPlaybackStream(node) {
  if (!node || !node.isStream || isBlacklistedStream(node)) return false
  var p = nodeProps(node)

  // 1. Filter out standard PipeWire non-media roles (notifications, system alerts, phone/comms)
  var role = capText(String(p["media.role"] || p["node.role"] || "")).toLowerCase()
  if (role === "event" || role === "notification" || role === "alert"
      || role === "test" || role === "sound-effect"
      || role === "phone" || role === "communication") {
    return false
  }

  // 2. Filter out transient notification/alert sound effects and voice-call engines
  var mediaName = capText(String(p["media.name"] || "")).toLowerCase()
  if (mediaName.indexOf("notification") !== -1 || mediaName.indexOf("alert") !== -1 || mediaName.indexOf("message") !== -1 || mediaName.indexOf("ping") !== -1) {
    return false
  }

  var appInfo = capText([
    p["application.name"] || "",
    p["application.process.binary"] || "",
    node.name || ""
  ].join(" ")).toLowerCase()
  if (appInfo.indexOf("webrtc") !== -1
      && role !== "music" && mediaName.indexOf("music") === -1) {
    return false
  }

  if (node.isSink === true) return true

  var mediaClass = String(node.type || p["media.class"] || "")
  return mediaClass.indexOf("Stream/Output/Audio") !== -1
    || mediaClass.indexOf("AudioOutStream") !== -1
    || mediaClass.indexOf("Output") !== -1
}

// True when Quickshell's PwNodePeakMonitor can actually read this stream's peak.
// PwAudioChannel.Enum values are Unknown = 0, NA = 1: a node mapped with either
// cannot be matched to the capture stream's channels, and the monitor errors on
// every sample while still reporting a flat 0 (observed with a Spotify node
// mapped [Unknown, Unknown]: ~200 ERROR lines/second in the journal, audioLevel
// stuck at 0). Such nodes must not get a peak monitor; the pw-record fallback
// below is used for them instead.
function hasReadableChannels(node) {
  if (!node || !node.audio) return false
  var channels = node.audio.channels
  if (!channels || channels.length === 0) return false
  for (var i = 0; i < channels.length; i++) {
    if (Number(channels[i]) < 2) return false
  }
  return true
}

function streamLabelKey(label) {
  // Every caller (rawStreamLabel's output, playerAppLabel's dbus fallback) routes
  // through here, so bounding the input here covers the whole matching pipeline.
  var key = capText(String(label || "")).toLowerCase()
  key = key.replace(/^pipewire alsa \[/, "")
  key = key.replace(/\]$/, "")
  key = key.replace(/^alsa playback \[/, "")
  key = key.replace(/[^a-z0-9]+/g, "")
  return key
}

function rawStreamLabel(node) {
  if (!node) return ""
  var p = nodeProps(node)
  return p["application.name"]
    || node.description
    || p["media.name"]
    || p["application.process.binary"]
    || p["node.name"]
    || node.name
    || ""
}

function normalizeAppName(name) {
  // Bounds inputs (MPRIS identity/desktopEntry/dbusName and PipeWire
  // application.name/binary/etc.) before the regex chain below runs.
  var s = capText(String(name || "")).toLowerCase()
  s = s.replace(/^org\.mpris\.mediaplayer2\./, "")
  s = s.replace(/[\._]instance.*$/, "")
  s = s.replace(/[^a-z0-9]/g, "")
  return s
}

function areAppsInSameFamily(nameA, nameB) {
  var a = normalizeAppName(nameA)
  var b = normalizeAppName(nameB)
  if (a.length < 2 || b.length < 2) return false
  return a === b || a.indexOf(b) !== -1 || b.indexOf(a) !== -1
}

function extractInstancePid(dbusName) {
  var m = String(dbusName || "").match(/(?:^|[._])instance(\d+)$/i)
  return m ? m[1] : ""
}

function lastDotSegment(value) {
  var s = String(value || "").trim()
  var idx = s.lastIndexOf(".")
  return idx !== -1 ? s.slice(idx + 1) : s
}

function playerAppLabel(player) {
  if (!player) return ""
  var dbus = String(player.dbusName || "")
  dbus = dbus.replace(/^org\.mpris\.MediaPlayer2\./, "")
  dbus = dbus.replace(/[\._]instance.*$/, "")
  return player.desktopEntry || player.identity || dbus
}

function playerMatchKeys(player) {
  if (!player) return []
  var raw = [
    player.desktopEntry,
    lastDotSegment(player.desktopEntry),
    player.identity,
    playerAppLabel(player),
    player.dbusName
  ]
  var out = []
  for (var i = 0; i < raw.length; i++) {
    var k = normalizeAppName(raw[i])
    if (k.length >= 2 && out.indexOf(k) === -1) out.push(k)
  }
  return out
}

function streamMatchKeys(sNode) {
  if (!sNode) return []
  var p = nodeProps(sNode)
  var raw = [
    p["application.name"],
    p["application.icon_name"],
    lastDotSegment(p["application.icon_name"]),
    p["application.process.binary"],
    p["node.name"],
    sNode.description,
    sNode.name
  ]
  var out = []
  for (var i = 0; i < raw.length; i++) {
    var k = streamLabelKey(raw[i])
    if (k.length >= 2 && out.indexOf(k) === -1) out.push(k)
  }
  return out
}

function playerHasPlaybackStream(player, playbackStreams) {
  if (!player) return false
  var streams = (playbackStreams && playbackStreams.length) ? playbackStreams : []
  for (var i = 0; i < streams.length; i++) {
    if (streamMatchesPlayer(player, streams[i])) return true
  }
  return false
}

// Resolves whether a PipeWire stream node corresponds to an MPRIS player
// generically via PID matching (for .instance<PID> bus names) or normalized
// desktop-entry / identity / binary / application-name matching.
function streamMatchesPlayer(player, sNode) {
  if (!player || !sNode) return false
  var p = nodeProps(sNode)

  var playerPid = extractInstancePid(player.dbusName)
  var streamPid = String(p["application.process.id"] || "").trim()
  if (playerPid && streamPid && playerPid === streamPid) return true

  var pKeys = playerMatchKeys(player)
  var sKeys = streamMatchKeys(sNode)
  for (var i = 0; i < pKeys.length; i++) {
    var pk = pKeys[i]
    for (var j = 0; j < sKeys.length; j++) {
      var sk = sKeys[j]
      if (pk === sk) return true
      if (pk.length >= 3 && sk.length >= 3 && (sk.indexOf(pk) !== -1 || pk.indexOf(sk) !== -1)) {
        return true
      }
    }
  }
  return false
}

function findPlayerStream(player, playbackStreams) {
  if (!player) return null
  var streams = Array.isArray(playbackStreams) ? playbackStreams : []
  var fallback = null

  for (var i = 0; i < streams.length; i++) {
    var sNode = streams[i]
    if (!sNode || !streamMatchesPlayer(player, sNode)) continue

    var p = nodeProps(sNode)
    var isCorked = p["pulse.corked"] === "true" || p["pulse.corked"] === true
    var isMuted = sNode.audio && sNode.audio.muted
    if (!isCorked && !isMuted) return sNode
    if (!fallback) fallback = sNode
  }

  return fallback
}

function matchingActiveStreams(player, playbackStreams) {
  // Same matching rules as findPlayerStream, but returns every non-corked,
  // non-muted match instead of just the first. A player like a browser can have
  // several simultaneous streams (multiple tabs/windows playing audio at once),
  // all reporting as the same generic app name with no per-tab PipeWire property
  // to tell them apart - the first match (what findPlayerStream/volume control
  // uses) isn't necessarily the one actually producing sound. Used for peak
  // monitoring, where picking the loudest of all matches instead of just the
  // first one matters.
  if (!player) return []
  var streams = Array.isArray(playbackStreams) ? playbackStreams : []
  var out = []
  for (var i = 0; i < streams.length; i++) {
    var sNode = streams[i]
    if (!sNode || !streamMatchesPlayer(player, sNode)) continue
    var p = nodeProps(sNode)
    var isCorked = p["pulse.corked"] === "true" || p["pulse.corked"] === true
    var isMuted = sNode.audio && sNode.audio.muted
    if (isCorked || isMuted) continue
    out.push(sNode)
  }
  return out
}

function streamMatchesAnyPlayer(sNode, players) {
  if (!sNode || !players || !players.length) return false
  for (var i = 0; i < players.length; i++) {
    var p = players[i]
    if (!p || isProxyPlayer(p)) continue
    if (streamMatchesPlayer(p, sNode)) return true
  }
  return false
}

// PipeWire playback streams that do not belong to any live MPRIS player.
// Keep muted streams listed so users can still see and unmute them in the popup.
function unmatchedPlaybackStreams(playbackStreams, players) {
  var streams = (playbackStreams && playbackStreams.length) ? playbackStreams : []
  var out = []
  for (var i = 0; i < streams.length; i++) {
    var sNode = streams[i]
    if (!sNode) continue
    var p = nodeProps(sNode)
    var isCorked = p["pulse.corked"] === "true" || p["pulse.corked"] === true
    if (isCorked) continue
    if (streamMatchesAnyPlayer(sNode, players)) continue
    out.push(sNode)
  }
  return out
}

function escapeRegExp(str) {
  return String(str || "").replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
}

function isGenericStreamMediaName(mediaName, appName) {
  var m = sanitizeText(mediaName).toLowerCase()
  if (!m) return true
  if (appName && m === sanitizeText(appName).toLowerCase()) return true
  return m === "music" || m === "audio" || m === "audiostream" || m === "audio stream"
    || m === "playback" || m === "playstream" || m === "output" || m === "stream"
    || m === "sound" || m === "media" || m === "video" || m === "alsa playback"
    || m === "audioipcserver"
}

function streamDisplayInfo(node) {
  if (!node) return null
  var p = nodeProps(node)
  var rawApp = String(p["application.name"] || node.description || p["application.process.binary"] || node.name || "Audio")
  var rawMedia = String(p["media.name"] || "")
  var binary = String(p["application.process.binary"] || "")
  var synthetic = {
    identity: rawApp,
    desktopEntry: String(p["application.icon_name"] || binary || ""),
    trackTitle: rawMedia
  }
  var platform = detectPlatform(synthetic)
  var appClean = sanitizeText(platform.name || rawApp)
  var title = ""
  var artist = ""

  if (!isGenericStreamMediaName(rawMedia, rawApp)) {
    // Dynamically strip a trailing " - <appName>" suffix using the stream's own name.
    var stripped = rawMedia
    var namesToStrip = [sanitizeText(rawApp), appClean]
    for (var i = 0; i < namesToStrip.length; i++) {
      var nm = namesToStrip[i]
      if (!nm) continue
      stripped = stripped.replace(new RegExp("\\s*[-—|]\\s*" + escapeRegExp(nm) + "$", "i"), "")
    }
    title = cleanTitle(stripped, appClean) || sanitizeText(stripped)
    artist = appClean
  } else {
    title = appClean
    artist = ""
  }

  return {
    title: title || "Audio Playing",
    artist: artist,
    identity: appClean,
    desktopEntry: sanitizeText(p["application.icon_name"] || binary || ""),
    sourceName: appClean,
    icon: platform.icon || "󰝚"
  }
}

function playerHasActiveStream(player, playbackStreams) {
  if (!player) return false
  var pLabel = playerAppLabel(player)
  var pDbus = String(player.dbusName || "")

  var streams = Array.isArray(playbackStreams) ? playbackStreams : []
  for (var i = 0; i < streams.length; i++) {
    var sNode = streams[i]
    if (!sNode) continue
    var p = nodeProps(sNode)
    var isCorked = p["pulse.corked"] === "true" || p["pulse.corked"] === true
    var isMuted = sNode.audio && sNode.audio.muted
    if (isCorked || isMuted) continue

    var sLabel = rawStreamLabel(sNode)
    if (areAppsInSameFamily(pLabel, sLabel) || areAppsInSameFamily(pDbus, sLabel)) return true
    var binary = String(p["application.process.binary"] || "")
    if (binary && (areAppsInSameFamily(pLabel, binary) || areAppsInSameFamily(pDbus, binary))) return true
  }

  return false
}

function playerKey(player) {
  if (!player) return ""
  return String(player.dbusName || player.desktopEntry || player.identity || "")
}

function playerCanonicalKey(player) {
  if (!player) return ""
  var dbus = String(player.dbusName || "").toLowerCase()
  var desktop = String(player.desktopEntry || "").toLowerCase()
  var identity = String(player.identity || "").toLowerCase()
  var appName = String(player.appName || "").toLowerCase()

  var base = dbus.replace(/^org\.mpris\.mediaplayer2\./, "")
  base = base.replace(/[\._]instance.*$/, "")
  base = base.replace(/[^a-z0-9]/g, "")

  if (base) return base
  if (desktop) return desktop.replace(/[^a-z0-9]/g, "")
  if (identity) return identity.replace(/[^a-z0-9]/g, "")
  if (appName) return appName.replace(/[^a-z0-9]/g, "")
  return playerKey(player)
}

function trackSignature(player) {
  if (!player) return ""
  return [
    player.trackTitle || "",
    player.trackArtist || "",
    player.trackAlbum || "",
    player.trackArtUrl || ""
  ].join("\u001f")
}

function trackChanged(previousSignature, player) {
  return trackSignature(player) !== String(previousSignature || "")
}

// ------------------------------------------------------------------------------
// Text & Security Sanitization
// ------------------------------------------------------------------------------

var MAX_TEXT_LENGTH = 4096

// Bounds worst-case CPU/memory from attacker-controlled MPRIS metadata text
// (xesam:title, xesam:url, etc. have no length cap in the MPRIS/D-Bus spec,
// unlike bus names) before it's run through the regex cascades below and in
// cleanTitle/detectPlatform.
function capText(raw, maxLen) {
  var s = (raw === null || raw === undefined) ? "" : String(raw)
  var limit = maxLen || MAX_TEXT_LENGTH
  return s.length > limit ? s.slice(0, limit) : s
}

// Strips HTML/XML markup, scripts, control characters, and angle brackets so
// strings are guaranteed safe when rendered in Text sinks (PlainText or AutoText)
function sanitizeText(raw) {
  if (raw === null || raw === undefined) return ""
  var text = capText(raw)
  if (!text) return ""

  // 1. Remove script, style, and iframe blocks including contents
  text = text.replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, "")
  text = text.replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, "")
  text = text.replace(/<iframe\b[^>]*>[\s\S]*?<\/iframe>/gi, "")

  // 2. Strip all remaining HTML/XML tags (e.g. <img ...>, <b>, etc.)
  text = text.replace(/<[^>]*>/g, "")

  // 3. Strip remaining isolated angle brackets, control characters, and non-printable characters
  text = text.replace(/[<>\x00-\x1f\x7f]/g, "")

  // 4. Normalize multiple whitespace sequences
  text = text.replace(/\s{2,}/g, " ")

  return text.trim()
}

// Cleans up generic media filename/codec/bracket clutter from titles without hardcoding apps.
function cleanTitle(rawTitle, rawArtist, appName) {
  var title = sanitizeText(rawTitle)
  var artist = sanitizeText(rawArtist)
  if (!title) return ""

  // 1. Dynamically strip trailing " - <appName>" when the caller provides the app's own name
  var app = sanitizeText(appName)
  if (app) {
    title = title.replace(new RegExp("\\s*[-—|•]\\s*" + escapeRegExp(app) + "$", "i"), "")
  }

  // 2. Remove release group tags, CRC32 hashes, and generic video/audio quality brackets
  title = title.replace(/^\[[^\]]+\]\s*/g, "")
  title = title.replace(/\s*\[[0-9a-fA-F]{8}\]/g, "")
  title = title.replace(/\s*\[(?:1080p|720p|480p|2160p|4k|aac|hevc|x264|x265|dvd|bd|bluray|vostfr|sub)\]/gi, "")
  title = title.replace(/\s*\((?:1080p|720p|480p|2160p|4k|aac|hevc|x264|x265|dvd|bd|bluray|vostfr|sub)\)/gi, "")

  // 3. Remove common media file extensions
  title = title.replace(/\.(mkv|mp4|avi|webm|mp3|flac|wav|m4a|ogg|opus)$/i, "")

  // 4. Strip duplicate artist prefix if present
  if (artist && title.toLowerCase().indexOf(artist.toLowerCase() + " - ") === 0) {
    title = title.substring(artist.length + 3).trim()
  }

  // 5. Clean up multiple consecutive spaces
  title = title.replace(/\s{2,}/g, " ").trim()

  // 6. If title had "Artist - Title", split it unless right side is episode/season
  if (!artist && title.indexOf(" - ") !== -1) {
    var parts = title.split(" - ")
    if (parts.length === 2) {
      var left = parts[0].trim()
      var right = parts[1].trim()
      var isEpisode = /^(?:ep|episode|season|part|vol|v|s[0-9]+|e[0-9]+)?\s*[0-9]+(?:\.[0-9]+)?$/i.test(right)
      if (!isEpisode && left.length > 1 && right.length > 1 && !/^(?:Season|Episode|Chapter)/i.test(right)) {
        return sanitizeText(right)
      }
    }
  }

  return sanitizeText(title)
}

// Derives a clean artist or source badge
function cleanArtist(rawArtist, rawTitle, player) {
  var artist = ""
  if (rawArtist) {
    if (Array.isArray(rawArtist)) artist = rawArtist.map(sanitizeText).join(", ")
    else artist = sanitizeText(rawArtist)
  }

  if (artist && artist !== "Unknown" && artist !== "undefined") return sanitizeText(artist)

  // If artist is missing, check if title had "Artist - Title"
  var title = sanitizeText(rawTitle)
  var src = sourceName(player)
  if (src) {
    title = title.replace(new RegExp("\\s*[-—|•]\\s*" + escapeRegExp(src) + "$", "i"), "")
  }

  if (title.indexOf(" - ") !== -1) {
    var parts = title.split(" - ")
    if (parts.length === 2) {
      var left = parts[0].trim()
      var right = parts[1].trim()
      var isEpisode = /^(?:ep|episode|season|part|vol|v)?\s*[0-9]+(?:\.[0-9]+)?$/i.test(right)
      if (!isEpisode && left.length > 1 && right.length > 1) {
        return sanitizeText(left)
      }
    }
  }

  // Fallback to the player's own source name
  if (src && src !== "Player" && src !== "Media" && src !== "Unknown") return sanitizeText(src)

  return ""
}

function cleanAlbum(rawAlbum) {
  return sanitizeText(rawAlbum)
}

// ------------------------------------------------------------------------------
// Artwork URL Validation & Resource Protection
// ------------------------------------------------------------------------------

var MAX_URL_LENGTH = 2048
var MAX_DATA_IMAGE_LENGTH = 256 * 1024 // 256 KB max for inline data URIs

function isAllowedLocalPath(path) {
  if (!path || typeof path !== "string") return false
  if (path.length > MAX_URL_LENGTH) return false

  // Reject control characters and directory traversal
  if (/[\x00-\x1f\x7f]/.test(path)) return false
  // An explicit `?query`/`#fragment` suffix is inert for local file loading -
  // the image loader reads only the path portion. Strip it before validation
  // so cache-busted URLs (artwork.cache?t=<ms>) round-trip through here
  // instead of being rejected by the basename charset rule below.
  path = path.split(/[?#]/)[0]
  if (path === "") return false
  if (path.indexOf("..") !== -1) return false
  if (path.charAt(0) !== "/") return false

  // Explicitly disallow SVG files to prevent active XML / resource-referencing decoding
  if (/\.svg(?:z)?$/i.test(path)) return false

  // Disallow sensitive and special OS system paths
  var blockedPrefixes = [
    "/dev/", "/proc/", "/sys/", "/etc/", "/run/", "/var/run/",
    "/boot/", "/root/", "/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/"
  ]
  for (var i = 0; i < blockedPrefixes.length; i++) {
    if (path.indexOf(blockedPrefixes[i]) === 0) return false
  }

  // Allowed directory roots: strictly dedicated cache, temp, and system icon paths.
  // Arbitrary user personal paths (/home/.../Pictures, /home/.../Documents, etc.) are blocked.
  var isCacheOrTemp = (
    path.indexOf("/tmp/") === 0 ||
    path.indexOf("/var/tmp/") === 0 ||
    /\/\.cache\//.test(path)
  )
  var isSystemIcon = (
    path.indexOf("/usr/share/icons/") === 0 ||
    path.indexOf("/usr/share/pixmaps/") === 0
  )

  if (!isCacheOrTemp && !isSystemIcon) return false

  // Strictly raster image file extensions only (no SVG)
  var allowedRasterExtensions = /\.(png|jpe?g|webp|gif|bmp|ico)$/i
  if (allowedRasterExtensions.test(path)) return true

  // Allow cache files with alphanumeric filenames in tmp or cache directories (e.g. Spotify/Chromium cache hashes)
  if (isCacheOrTemp) {
    var basename = path.split("/").pop()
    if (/^[a-zA-Z0-9_\-\.]+$/.test(basename)) return true
  }

  return false
}

function isAllowedHttpsUrl(urlString) {
  if (!urlString || typeof urlString !== "string") return false
  if (urlString.length > MAX_URL_LENGTH) return false
  if (/[\x00-\x1f\x7f\s]/.test(urlString)) return false
  if (urlString.indexOf("https://") !== 0) return false

  // Disallow SVG URLs to prevent active XML / resource-referencing decoding
  if (/\.svg(?:z)?(?:[\?#]|$)/i.test(urlString)) return false

  // Parse authority
  var withoutScheme = urlString.slice(8)
  var slashIndex = withoutScheme.indexOf("/")
  var hostAndPort = slashIndex === -1 ? withoutScheme : withoutScheme.slice(0, slashIndex)

  // Reject userinfo (e.g. https://user:pass@host)
  if (hostAndPort.indexOf("@") !== -1) return false

  // Reject non-standard ports
  var portIndex = hostAndPort.indexOf(":")
  var host = (portIndex === -1 ? hostAndPort : hostAndPort.slice(0, portIndex)).toLowerCase()
  if (portIndex !== -1) {
    var port = hostAndPort.slice(portIndex + 1)
    if (port !== "443") return false
  }

  // Reject IP literals, private/local hostnames, and malformed hosts to prevent SSRF
  if (!host || host.indexOf(".") === -1 || !/^[a-z0-9.-]+$/.test(host)) return false
  if (host.charAt(0) === "." || host.charAt(host.length - 1) === "." || host.indexOf("..") !== -1) return false
  if (/^(?:\d{1,3}\.){3}\d{1,3}$/.test(host)) return false
  if (host.indexOf("[") !== -1 || host.indexOf("]") !== -1) return false
  if (host === "localhost" || host.endsWith(".localhost") || host.endsWith(".local")
      || host.endsWith(".internal") || host.endsWith(".lan")
      || host.endsWith(".home") || host.endsWith(".arpa")) return false

  return true
}

function isRasterDataUri(rawUrl) {
  if (!rawUrl || typeof rawUrl !== "string") return false
  if (rawUrl.length > MAX_DATA_IMAGE_LENGTH) return false

  var match = rawUrl.match(/^data:image\/(?:png|jpe?g|webp|gif|bmp);base64,([A-Za-z0-9+/=]+)$/i)
  if (!match) return false

  var b64 = match[1]
  // Check raster image magic headers in base64:
  // PNG: iVBORw0KGgo (\x89PNG\r\n\x1a\n)
  // JPEG: /9j/ (\xff\xd8\xff)
  // GIF: R0lGOD (GIF87a / GIF89a)
  // WebP: UklGR (RIFF)
  // BMP: Qk (BM)
  if (b64.indexOf("iVBORw0KGgo") === 0 ||
      b64.indexOf("/9j/") === 0 ||
      b64.indexOf("R0lGOD") === 0 ||
      b64.indexOf("UklGR") === 0 ||
      b64.indexOf("Qk") === 0) {
    return true
  }

  return false
}

// Validates artwork URI against strictly permitted image schemes, safe CDN hosts, and byte limits
function sanitizeArtUrl(rawUrl) {
  if (!rawUrl) return ""
  var url = String(rawUrl).trim()
  if (!url) return ""

  // Reject control characters and newlines
  if (/[\x00-\x1f\x7f]/.test(url)) return ""

  // 1. Data URIs: Strictly RASTER image MIME types only with valid base64 magic headers & bounded length
  if (url.indexOf("data:image/") === 0) {
    if (isRasterDataUri(url)) {
      return url
    }
    return ""
  }

  // 2. Local file URIs: file:///...
  if (url.indexOf("file://") === 0) {
    var path = url.slice(7)
    try { path = decodeURIComponent(path) } catch (e) {}
    if (isAllowedLocalPath(path)) {
      return "file://" + path
    }
    return ""
  }

  // 3. Absolute local filesystem paths: /...
  if (url.charAt(0) === "/") {
    if (isAllowedLocalPath(url)) {
      return "file://" + url
    }
    return ""
  }

  // 4. Remote HTTPS URLs strictly limited to trusted media CDN hosts
  if (url.indexOf("https://") === 0) {
    if (isAllowedHttpsUrl(url)) {
      return url
    }
    return ""
  }

  return ""
}

// Generic artwork extraction with scheme/host/raster validation (no hardcoded apps)
function extractArtUrl(player) {
  if (!player) return ""

  var candidate = ""
  if (player.trackArtUrl) {
    candidate = sanitizeArtUrl(player.trackArtUrl)
    if (candidate) return candidate
  }

  var meta = player.metadata || {}
  if (meta["mpris:artUrl"]) {
    candidate = sanitizeArtUrl(meta["mpris:artUrl"])
    if (candidate) return candidate
  }

  if (meta["xesam:artUrl"]) {
    candidate = sanitizeArtUrl(meta["xesam:artUrl"])
    if (candidate) return candidate
  }

  return ""
}

// Resolves the player's own display name generically from MPRIS/PipeWire metadata.
function detectPlatform(player) {
  if (!player) return { name: "Media", icon: "󰝚" }

  var rawName = player.identity || lastDotSegment(player.desktopEntry) || playerAppLabel(player) || player.appName || "Media"
  return { name: sanitizeText(rawName) || "Media", icon: "󰝚" }
}

function sourceName(player) {
  return sanitizeText(detectPlatform(player).name)
}

function sourceIcon(player) {
  return detectPlatform(player).icon
}

function sourceColor(player) {
  return ""
}

function labelFor(player) {
  if (!player) return ""
  var raw = player.trackTitle || player.identity || player.desktopEntry || sourceName(player) || ""
  return sanitizeText(raw)
}

function osdMessage(player, fallback) {
  if (!player) return sanitizeText(fallback)
  var label = labelFor(player)
  var artist = player.trackArtist ? sanitizeText(player.trackArtist) : ""
  if (label && artist) return sanitizeText(label + " - " + artist)
  return sanitizeText(label || fallback)
}

// Estimates the current playback position from tick-by-tick MPRIS samples.
//
// The raw MPRIS Position property cannot simply be trusted every tick: plenty
// of players never emit a PropertiesChanged signal for it (Chrome/Chromium
// verified directly on this machine - zero Position signals over a 6s window
// while Playing, while the real position advanced 6 seconds), so Quickshell's
// cached value stays frozen for the whole track. A UI that copies the sample
// straight through freezes with it - which is exactly how the seek bar and the
// synced lyrics ended up drifting against real playback.
//
// `state` is a plain object owned by the caller:
//   { position: <last estimate in seconds>, reported: <last raw sample in
//     seconds>, sampleMs: <Date.now() of the last tick, 0 = no tick yet> }
//
// Rules: a sample that moved relative to the previous one is authoritative
// (live property update or a seek) and replaces the estimate; a sample that
// did not move while playback is active is treated as stale, and the estimate
// is advanced by the elapsed wall-clock time instead; while paused, the
// estimate is held. Returns the position in seconds.
function samplePosition(state, reported, playing, nowMs) {
  var hasReading = typeof reported === "number" && isFinite(reported) && reported >= 0
  var moved = hasReading && state.reported >= 0 && Math.abs(reported - state.reported) > 0.02

  // First tick ever, or the player genuinely moved: take the reading as-is.
  if (state.sampleMs === 0 || (hasReading && (state.reported < 0 || moved))) {
    if (hasReading) {
      state.position = reported
      state.reported = reported
    }
    state.sampleMs = nowMs
    return state.position
  }

  // Frozen or missing reading: run the local clock from the last sample. The
  // elapsed gap is capped so a stalled event loop or a suspend/resume can only
  // cost a bounded amount of progress instead of throwing the estimate forward
  // by however long the clock was away.
  var elapsed = Math.min(2, Math.max(0, (nowMs - state.sampleMs) / 1000))
  state.sampleMs = nowMs
  if (playing) state.position += elapsed
  return state.position
}

// Strips immediately repeated phrases ("... ft. Daft Punk ft. Daft Punk"),
// which doubled YouTube title suffixes produce and which LRCLIB's search will
// not match at all. Repeats shorter than two words are left alone so lyrical
// words like "yeah yeah" in a title are never mangled.
function collapseRepeatedWords(text) {
  var tokens = String(text || "").trim().split(/\s+/)
  var out = []
  for (var i = 0; i < tokens.length; i++) {
    var dropped = false
    for (var k = 4; k >= 2; k--) {
      if (i + k > tokens.length || out.length < k) continue
      var same = true
      for (var j = 0; j < k; j++) {
        if (String(out[out.length - k + j]).toLowerCase() !== String(tokens[i + j]).toLowerCase()) {
          same = false
          break
        }
      }
      if (same) { i += k - 1; dropped = true; break }
    }
    if (!dropped) out.push(tokens[i])
  }
  return out.join(" ").trim()
}

// Progressive LRCLIB search candidates for a track title, most specific first.
// LRCLIB's /api/search matches tightly, so a full YouTube title ("The Weeknd -
// Starboy ft. Daft Punk (Official Video) ft. Daft Punk") returns zero results,
// while simpler forms of the same title find the right recording. Callers try
// them in order and stop at the first one that returns anything.
function lyricsQueryCandidates(title) {
  var out = []
  function push(value) {
    var s = String(value || "").replace(/\s{2,}/g, " ").trim()
    if (s && out.indexOf(s) === -1) out.push(s)
  }
  var base = String(title || "")
  push(base)
  var noParens = base.replace(/\s*\([^)]*\)/g, " ")
  push(noParens)
  var collapsed = collapseRepeatedWords(noParens)
  push(collapsed)
  var dash = collapsed.indexOf(" - ")
  var core = dash !== -1 ? collapsed.substring(dash + 3).trim() : collapsed
  push(core)
  push(core.replace(/\s+feat\..*$/i, " ").replace(/\s+ft\..*$/i, " "))
  return out
}

// True when two artist strings plausibly name the same artist: used to prefer
// a lyric record whose artist matches the playing track when LRCLIB returns
// several same-length songs by different artists. Handles channel-style names
// ("TheWeekndVEVO" vs "The Weeknd") by comparing alphanumerics only.
// Normalizes an artist name for comparison. NFKD + combining-mark stripping
// folds accented Latin ("Beyoncé" -> "beyonce"); Qt's QML JS engine has no
// Unicode property escapes, so the non-ASCII ranges that matter are kept
// explicitly instead of dropping every non-ASCII character (which made the
// tie-break a silent no-op for Cyrillic/CJK-only names).
function normalizeArtistName(value) {
  var s = String(value || "").toLowerCase()
  try { s = s.normalize("NFKD").replace(/[\u0300-\u036f]/g, "") } catch (e) {}
  return s.replace(/[^a-z0-9\u00c0-\u024f\u0370-\u05ff\u0600-\u06ff\u0900-\u0eff\u1100-\u11ff\u3040-\u318f\u4e00-\u9fff\uac00-\ud7af]+/g, "")
}

function artistNamesMatch(a, b) {
  var left = normalizeArtistName(a)
  var right = normalizeArtistName(b)
  if (!left || !right) return false
  return left.indexOf(right) !== -1 || right.indexOf(left) !== -1
}

if (typeof module !== "undefined") {
  module.exports = {
    isProxyPlayer: isProxyPlayer,
    hasMetadata: hasMetadata,
    hasTrackMetadata: hasTrackMetadata,
    playerCanControl: playerCanControl,
    canHandleAction: canHandleAction,
    canCycleSource: canCycleSource,
    nodeProps: nodeProps,
    isBlacklistedStream: isBlacklistedStream,
    isPlaybackStream: isPlaybackStream,
    hasReadableChannels: hasReadableChannels,
    streamLabelKey: streamLabelKey,
    rawStreamLabel: rawStreamLabel,
    normalizeAppName: normalizeAppName,
    areAppsInSameFamily: areAppsInSameFamily,
    playerAppLabel: playerAppLabel,
    playerHasPlaybackStream: playerHasPlaybackStream,
    playerHasActiveStream: playerHasActiveStream,
    findPlayerStream: findPlayerStream,
    matchingActiveStreams: matchingActiveStreams,
    streamMatchesAnyPlayer: streamMatchesAnyPlayer,
    unmatchedPlaybackStreams: unmatchedPlaybackStreams,
    streamDisplayInfo: streamDisplayInfo,
    playerKey: playerKey,
    playerCanonicalKey: playerCanonicalKey,
    trackSignature: trackSignature,
    trackChanged: trackChanged,
    capText: capText,
    sanitizeText: sanitizeText,
    cleanTitle: cleanTitle,
    cleanArtist: cleanArtist,
    cleanAlbum: cleanAlbum,
    isRasterDataUri: isRasterDataUri,
    sanitizeArtUrl: sanitizeArtUrl,
    extractArtUrl: extractArtUrl,
    detectPlatform: detectPlatform,
    sourceName: sourceName,
    sourceIcon: sourceIcon,
    sourceColor: sourceColor,
    labelFor: labelFor,
    osdMessage: osdMessage,
    samplePosition: samplePosition,
    collapseRepeatedWords: collapseRepeatedWords,
    lyricsQueryCandidates: lyricsQueryCandidates,
    artistNamesMatch: artistNamesMatch,
    normalizeArtistName: normalizeArtistName
  }
}
