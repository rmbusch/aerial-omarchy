.pragma library

var ALL_CATEGORIES = ["landscape", "cityscape", "underwater", "space"]
var VALID_QUALITIES = ["auto", "4k", "1080p", "1080p-h264"]
var VALID_TIME_MODES = ["auto", "all", "day", "night"]
var VALID_MULTI_MONITOR = ["different", "same"]
var VALID_CACHE_ONLY_MODES = ["always", "battery", "never"]
var DEFAULT_PLAYBACK_RATE = 0.5
var MIN_PLAYBACK_RATE = 0.25
var MAX_PLAYBACK_RATE = 2.0
var MIN_SMOOTH_FPS = 23.976

function defaultSettings() {
  return {
    enabled: true,
    quality: "auto",
    playbackRate: DEFAULT_PLAYBACK_RATE,
    timeOfDay: "auto",
    categories: ["landscape", "cityscape", "underwater", "space"],
    multiMonitor: "same",
    showClock: true,
    showCaption: true,
    cacheLimitGb: 5,
    cacheOnlyMode: "battery",
    prefetchEnabled: true,
    localVideoDir: ""
  }
}

function cleanText(value, maxLen) {
  var s = String(value === undefined || value === null ? "" : value)
  s = s.replace(/[\r\n\t]+/g, " ").replace(/<[^>]*>/g, "").trim()
  var limit = maxLen && maxLen > 0 ? maxLen : 120
  return s.length > limit ? s.slice(0, limit - 1) + "…" : s
}

function normalizeSettings(raw) {
  var d = defaultSettings()
  if (!raw || typeof raw !== "object") return d

  var out = {
    enabled: typeof raw.enabled === "boolean" ? raw.enabled : d.enabled,
    quality: VALID_QUALITIES.indexOf(raw.quality) !== -1 ? raw.quality : d.quality,
    playbackRate: Number(raw.playbackRate),
    timeOfDay: VALID_TIME_MODES.indexOf(raw.timeOfDay) !== -1 ? raw.timeOfDay : d.timeOfDay,
    categories: [],
    multiMonitor: VALID_MULTI_MONITOR.indexOf(raw.multiMonitor) !== -1 ? raw.multiMonitor : d.multiMonitor,
    showClock: typeof raw.showClock === "boolean" ? raw.showClock : d.showClock,
    showCaption: typeof raw.showCaption === "boolean" ? raw.showCaption : d.showCaption,
    cacheLimitGb: Number(raw.cacheLimitGb),
    cacheOnlyMode: VALID_CACHE_ONLY_MODES.indexOf(raw.cacheOnlyMode) !== -1 ? raw.cacheOnlyMode : d.cacheOnlyMode,
    prefetchEnabled: typeof raw.prefetchEnabled === "boolean" ? raw.prefetchEnabled : d.prefetchEnabled,
    localVideoDir: cleanText(raw.localVideoDir || "", 260)
  }

  if (!isFinite(out.playbackRate) || out.playbackRate < MIN_PLAYBACK_RATE || out.playbackRate > MAX_PLAYBACK_RATE) {
    out.playbackRate = d.playbackRate
  } else {
    out.playbackRate = Math.round(out.playbackRate * 100) / 100
  }

  if (!isFinite(out.cacheLimitGb) || out.cacheLimitGb < 0 || out.cacheLimitGb > 100) {
    out.cacheLimitGb = d.cacheLimitGb
  } else {
    out.cacheLimitGb = Math.round(out.cacheLimitGb)
  }

  if (Array.isArray(raw.categories)) {
    for (var i = 0; i < raw.categories.length; i++) {
      var c = String(raw.categories[i] || "").toLowerCase()
      if (ALL_CATEGORIES.indexOf(c) !== -1 && out.categories.indexOf(c) === -1) {
        out.categories.push(c)
      }
    }
  }
  if (out.categories.length === 0) out.categories = d.categories.slice()

  return out
}

// Apple's sylvan.apple.com serves Aerial videos over HTTP (its HTTPS endpoint
// uses Apple's private CA, which fails standard system TLS verification).
function normalizeAppleUrl(url) {
  var s = String(url || "").trim()
  if (!s) return ""
  var m = s.match(/^https?:\/\/(sylvan\.apple\.com\/[^\s"'<>]+)$/i)
  if (!m) return ""
  return "http://" + m[1]
}

function filenameFromUrl(url) {
  var s = String(url || "")
  var idx = s.lastIndexOf("/")
  if (idx === -1) return ""
  var name = s.slice(idx + 1).split("?")[0]
  if (!/^[A-Za-z0-9._-]+\.(mov|mp4|mkv|webm)$/i.test(name)) return ""
  return name
}

function sourceFpsForVariant(variantKey) {
  if (variantKey === "H2654k240") return 239.76
  if (variantKey === "H2654k" || variantKey === "H2651080p" || variantKey === "H2641080p") return 29.97
  return 0
}

// Keep slowed-down playback at or above the 23.976 fps cinema smoothness floor so 29.97 fps
// clips never look choppy (playing at 0.8x = 24 fps), while 240 fps Apple FRC clips and 60 fps
// local clips play smoothly at full half-speed (0.5x) or quarter-speed (0.25x).
function effectivePlaybackRate(requestedRate, sourceFps) {
  var rate = Number(requestedRate)
  if (!isFinite(rate) || rate < MIN_PLAYBACK_RATE || rate > MAX_PLAYBACK_RATE) {
    rate = DEFAULT_PLAYBACK_RATE
  }
  if (rate >= 1.0) return rate

  var fps = Number(sourceFps)
  if (!isFinite(fps) || fps <= 0) {
    fps = 29.97
  }
  var minRate = Math.min(1.0, MIN_SMOOTH_FPS / fps)
  var eff = Math.max(rate, minRate)
  return Math.round(eff * 1000) / 1000
}

function resolveQualityKey(settingQuality, screenWidth, onBattery, playbackRate) {
  var rate = Number(playbackRate)
  var wantHighFps = isFinite(rate) && rate > 0 && rate < 0.8
  if (settingQuality === "4k") return wantHighFps ? "H2654k240" : "H2654k"
  if (settingQuality === "1080p") return "H2651080p"
  if (settingQuality === "1080p-h264") return "H2641080p"

  // Auto: 4K HEVC on AC + high-res (>= 2560px) screens; 1080p HEVC on battery or <= 1920px panels.
  // When slow-motion playback (< 0.8x) is active in 4K, prefer Apple's 240 fps FRC masters
  // (available for all 152 clips at ~1.07x file size) for silky-smooth half-speed playback.
  if (!onBattery && Number(screenWidth || 0) >= 2560) return wantHighFps ? "H2654k240" : "H2654k"
  return "H2651080p"
}

function isCacheOnlyActive(settings, onBattery) {
  var s = normalizeSettings(settings)
  if (s.cacheOnlyMode === "always") return true
  if (s.cacheOnlyMode === "battery") return !!onBattery
  return false
}

function qualityOrderForKey(qualityKey) {
  if (qualityKey === "H2654k240") return ["H2654k240", "H2654k", "H2651080p", "H2641080p"]
  if (qualityKey === "H2654k") return ["H2654k", "H2654k240", "H2651080p", "H2641080p"]
  if (qualityKey === "H2641080p") return ["H2641080p", "H2651080p", "H2654k", "H2654k240"]
  return ["H2651080p", "H2641080p", "H2654k", "H2654k240"]
}

function pickVariantForClip(clip, qualityKey) {
  if (!clip) return null
  if (clip.localPath) {
    return {
      url: "file://" + clip.localPath,
      variantKey: "local",
      sourceFpsHint: 0
    }
  }
  var src = clip.src || {}
  var order = qualityOrderForKey(qualityKey)

  for (var i = 0; i < order.length; i++) {
    var normalized = normalizeAppleUrl(src[order[i]])
    if (normalized) {
      return {
        url: normalized,
        variantKey: order[i],
        sourceFpsHint: sourceFpsForVariant(order[i])
      }
    }
  }
  return null
}

function pickUrlForClip(clip, qualityKey) {
  var v = pickVariantForClip(clip, qualityKey)
  return v ? v.url : ""
}

function findCachedVariantForClip(clip, cachedFilesMap, qualityKey) {
  if (!clip || !cachedFilesMap) return null
  var src = clip.src || {}
  var order = qualityOrderForKey(qualityKey)
  for (var i = 0; i < order.length; i++) {
    var u = normalizeAppleUrl(src[order[i]])
    if (!u) continue
    var fn = filenameFromUrl(u)
    if (fn && cachedFilesMap[fn]) {
      return {
        url: u,
        filename: fn,
        cachedPath: cachedFilesMap[fn],
        variantKey: order[i],
        sourceFpsHint: sourceFpsForVariant(order[i])
      }
    }
  }
  return null
}

function currentTimeBucket(dateObj) {
  var d = dateObj || new Date()
  var hour = d.getHours()
  return (hour >= 6 && hour < 19) ? "day" : "night"
}

function matchesTimeOfDay(clip, timeMode, dateObj) {
  if (!clip || timeMode === "all" || clip.localPath) return true
  var tod = String(clip.timeOfDay || "").toLowerCase()
  if (!tod) return true

  var want = timeMode === "auto" ? currentTimeBucket(dateObj) : timeMode
  if (want === "day") return tod === "day" || tod === "twilight"
  if (want === "night") return tod === "night" || tod === "twilight"
  return true
}

function filterCatalog(catalog, settings, dateObj) {
  if (!Array.isArray(catalog) || catalog.length === 0) return []
  var s = normalizeSettings(settings)
  var filtered = []

  for (var i = 0; i < catalog.length; i++) {
    var clip = catalog[i]
    if (!clip) continue
    if (clip.localPath) {
      filtered.push(clip)
      continue
    }
    var cat = String(clip.type || "").toLowerCase()
    if (cat && s.categories.indexOf(cat) === -1) continue
    if (!matchesTimeOfDay(clip, s.timeOfDay, dateObj)) continue
    filtered.push(clip)
  }

  // If time-of-day filter yields nothing (e.g. only underwater/space selected at night),
  // relax time-of-day while preserving category filter.
  if (filtered.length === 0) {
    for (var j = 0; j < catalog.length; j++) {
      var c2 = catalog[j]
      if (!c2) continue
      var cat2 = String(c2.type || "").toLowerCase()
      if (!cat2 || s.categories.indexOf(cat2) !== -1) filtered.push(c2)
    }
  }

  return filtered.length > 0 ? filtered : catalog.slice()
}

function clipCaption(clip) {
  if (!clip) return ""
  var name = cleanText(clip.name || "", 80)
  var loc = cleanText(clip.accessibilityLabel || "", 80)
  if (name && loc && name.toLowerCase() !== loc.toLowerCase()) {
    return name + " — " + loc
  }
  return name || loc || ""
}

function pickNextClip(candidates, cachedFilesMap, excludeIds, qualityKey, preferCached, randFn) {
  if (!Array.isArray(candidates) || candidates.length === 0) return null
  var rng = typeof randFn === "function" ? randFn : Math.random
  var excluded = excludeIds || {}
  var cached = cachedFilesMap || {}

  var pool = []
  var cachedPool = []

  for (var i = 0; i < candidates.length; i++) {
    var clip = candidates[i]
    var id = String(clip.id || clip.localPath || i)
    if (excluded[id]) continue

    var variant = pickVariantForClip(clip, qualityKey)
    if (!variant || !variant.url) continue
    var url = variant.url
    var sourceFpsHint = variant.sourceFpsHint || 0

    var fname = clip.localPath ? "" : filenameFromUrl(url)
    var cachedPath = clip.localPath ? clip.localPath : (fname !== "" && cached[fname] ? cached[fname] : "")
    var isCached = cachedPath !== ""

    // If preferred quality isn't cached, reuse another cached resolution of the same clip
    // when preferring cached playback (e.g. switching to battery after caching 4K on AC).
    if (!isCached && preferCached && !clip.localPath) {
      var alt = findCachedVariantForClip(clip, cached, qualityKey)
      if (alt) {
        url = alt.url
        fname = alt.filename
        cachedPath = alt.cachedPath
        sourceFpsHint = alt.sourceFpsHint || 0
        isCached = true
      }
    }

    var item = {
      id: id,
      clip: clip,
      url: url,
      filename: fname,
      cachedPath: cachedPath,
      isCached: isCached,
      sourceFpsHint: sourceFpsHint,
      caption: clipCaption(clip)
    }
    pool.push(item)
    if (isCached) cachedPool.push(item)
  }

  if (pool.length === 0 && Object.keys(excluded).length > 0) {
    return pickNextClip(candidates, cachedFilesMap, {}, qualityKey, preferCached, rng)
  }
  if (pool.length === 0) return null

  var activePool = (preferCached && cachedPool.length > 0) ? cachedPool : pool
  var idx = Math.floor(rng() * activePool.length)
  if (idx >= activePool.length) idx = activePool.length - 1
  return activePool[idx]
}

function formatBytes(bytes) {
  var n = Number(bytes || 0)
  if (!isFinite(n) || n <= 0) return "0 MB"
  if (n >= 1000 * 1000 * 1000) return (n / (1000 * 1000 * 1000)).toFixed(1) + " GB"
  return Math.max(1, Math.round(n / (1000 * 1000))) + " MB"
}
