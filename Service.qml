import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import "AerialModel.js" as AerialModel

Item {
  id: root

  property var shell: null

  readonly property string home: Quickshell.env("HOME")
  readonly property string pluginDir: {
    var u = String(Qt.resolvedUrl("."))
    if (u.indexOf("file://") === 0) u = decodeURIComponent(u.slice(7))
    return u.replace(/\/+$/, "")
  }
  readonly property string helperScript: pluginDir + "/bin/aerial-cache.py"
  readonly property string configDir: (Quickshell.env("XDG_CONFIG_HOME") || (home + "/.config")) + "/aerial-omarchy"
  readonly property string settingsPath: configDir + "/settings.json"
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (home + "/.local/state")) + "/aerial-omarchy"
  readonly property string statusPath: stateDir + "/status.json"
  readonly property string managedToggleMarker: stateDir + "/managed-screensaver-off"
  readonly property string omarchyScreensaverOffPath: (Quickshell.env("XDG_STATE_HOME") || (home + "/.local/state")) + "/omarchy/toggles/screensaver-off"
  readonly property string stayAwakeStateDir: (Quickshell.env("XDG_STATE_HOME") || (home + "/.local/state")) + "/omarchy/indicators"
  readonly property string shellConfigPath: (Quickshell.env("XDG_CONFIG_HOME") || (home + "/.config")) + "/omarchy/shell.json"

  property var settings: AerialModel.defaultSettings()
  property bool settingsLoaded: false
  property bool stayAwake: false
  property bool stayAwakeLoaded: false
  property int idleScreensaverSeconds: 150
  property bool shellConfigLoaded: false
  property bool rearmingIdleMonitor: false

  property var catalog: []
  property var cachedFiles: ({})
  property int cachedCount: 0
  property double cachedBytes: 0
  property int catalogCount: 0
  property int localCount: 0
  property bool syncingCatalog: false
  property bool prefetching: false
  property bool fillingCache: false
  property bool seedingInitialCache: false
  property int seedAttempts: 0
  property string prefetchFilename: ""
  property string activePrefetchUrl: ""
  property var fillSkippedUrls: ({})
  property int fillConsecutiveSkips: 0
  property string lastError: ""

  // Active playback state
  property bool active: false
  property bool overlayMounted: false
  property var screenAssignments: ({}) // screen.name -> { id, source, caption, filename, url }
  property var recentIds: ({})
  property int consecutiveErrors: 0
  property string currentCaption: ""

  readonly property bool onBattery: !!UPower.onBattery
  onOnBatteryChanged: if (settingsLoaded) publishStatus()
  readonly property bool cacheOnlyActive: AerialModel.isCacheOnlyActive(settings, onBattery)
  readonly property bool idleTriggerEnabled: settingsLoaded && stayAwakeLoaded && shellConfigLoaded && settings.enabled && !stayAwake && idleScreensaverSeconds > 0
  readonly property bool monitorIsIdle: !!(idleMonitorLoader.item && idleMonitorLoader.item.isIdle)

  function logEvent(event, details) {
    var msg = "aerial-omarchy " + event + (details ? ": " + details : "")
    console.log(msg)
  }

  function shellQuote(value) {
    return "'" + String(value).replace(/'/g, "'\\''") + "'"
  }

  function persistSettings() {
    var payload = JSON.stringify(root.settings, null, 2) + "\n"
    if (settingsWriter.running) {
      settingsWriter.dirty = true
      return
    }
    settingsWriter.command = [
      "python3", "-c",
      "import os, sys, tempfile; p, data = sys.argv[1], sys.argv[2]; d = os.path.dirname(p); os.makedirs(d, exist_ok=True); fd, t = tempfile.mkstemp(prefix='.settings.', dir=d); os.write(fd, data.encode('utf-8')); os.close(fd); os.replace(t, p)",
      root.settingsPath,
      payload
    ]
    settingsWriter.running = true
  }

  function publishStatus() {
    var payload = JSON.stringify({
      enabled: root.settings.enabled,
      active: root.active,
      idleSeconds: root.idleScreensaverSeconds,
      stayAwake: root.stayAwake,
      onBattery: root.onBattery,
      catalogCount: root.catalogCount,
      localCount: root.localCount,
      cachedCount: root.cachedCount,
      cachedBytes: root.cachedBytes,
      cachedFormatted: AerialModel.formatBytes(root.cachedBytes),
      syncingCatalog: root.syncingCatalog,
      prefetching: root.prefetching,
      fillingCache: root.fillingCache,
      cacheOnlyActive: root.cacheOnlyActive,
      prefetchFilename: root.prefetchFilename,
      currentCaption: root.currentCaption,
      lastError: root.lastError,
      settings: root.settings
    }, null, 2) + "\n"

    if (statusWriter.running) {
      statusWriter.dirty = true
      return
    }
    statusWriter.command = [
      "python3", "-c",
      "import os, sys, tempfile; p, data = sys.argv[1], sys.argv[2]; d = os.path.dirname(p); os.makedirs(d, exist_ok=True); fd, t = tempfile.mkstemp(prefix='.status.', dir=d); os.write(fd, data.encode('utf-8')); os.close(fd); os.replace(t, p)",
      root.statusPath,
      payload
    ]
    statusWriter.running = true
  }

  // Suppress Omarchy's built-in ASCII screensaver while Aerial is enabled,
  // and cleanly restore it if we were the ones who suppressed it.
  function syncBuiltinScreensaverToggle() {
    if (!root.settingsLoaded) return
    var cmd = root.settings.enabled
      ? "mkdir -p " + shellQuote(root.stateDir) + " $(dirname " + shellQuote(root.omarchyScreensaverOffPath) + "); "
        + "if [[ ! -f " + shellQuote(root.omarchyScreensaverOffPath) + " ]]; then "
        + "touch " + shellQuote(root.omarchyScreensaverOffPath) + " " + shellQuote(root.managedToggleMarker) + "; fi"
      : "if [[ -f " + shellQuote(root.managedToggleMarker) + " ]]; then "
        + "rm -f " + shellQuote(root.omarchyScreensaverOffPath) + " " + shellQuote(root.managedToggleMarker) + "; fi"

    toggleProcess.command = ["bash", "-c", cmd]
    if (!toggleProcess.running) toggleProcess.running = true
  }

  function applySettings(nextSettings, save) {
    root.settings = AerialModel.normalizeSettings(nextSettings)
    root.settingsLoaded = true
    if (save) persistSettings()
    syncBuiltinScreensaverToggle()
    publishStatus()
  }

  function setSetting(key, valueJson) {
    var next = Object.assign({}, root.settings)
    var parsed = valueJson
    if (typeof valueJson === "string") {
      try { parsed = JSON.parse(valueJson) } catch (e) { parsed = valueJson }
    }
    next[key] = parsed
    var dirChanged = key === "localVideoDir" && next.localVideoDir !== root.settings.localVideoDir
    applySettings(next, true)
    if (dirChanged) refreshCatalog(false)
    return JSON.stringify(root.settings)
  }

  function refreshCatalog(network) {
    if (catalogProcess.running) return
    root.syncingCatalog = true
    root.lastError = ""
    publishStatus()
    catalogProcess.command = [
      "python3",
      root.helperScript,
      network ? "sync-catalog" : "status",
      root.settings.localVideoDir || ""
    ]
    catalogProcess.running = true
  }

  function pickNextUncachedUrl(allowAnyTimeOfDay, skippedMap) {
    var screens = Quickshell.screens
    var maxW = 1920
    for (var i = 0; i < screens.length; i++) {
      if (screens[i] && screens[i].width * (screens[i].devicePixelRatio || 1) > maxW) {
        maxW = screens[i].width * (screens[i].devicePixelRatio || 1)
      }
    }
    var qKey = AerialModel.resolveQualityKey(root.settings.quality, maxW, root.onBattery, root.settings.playbackRate)
    var skipped = skippedMap || ({})

    function collectUncached(settingsObj) {
      var candidates = AerialModel.filterCatalog(root.catalog, settingsObj, new Date())
      var uncached = []
      for (var j = 0; j < candidates.length; j++) {
        var c = candidates[j]
        if (c.localPath) continue
        var u = AerialModel.pickUrlForClip(c, qKey)
        var fn = AerialModel.filenameFromUrl(u)
        if (u && fn && !root.cachedFiles[fn] && !skipped[u]) uncached.push(c)
      }
      return uncached
    }

    var pool = collectUncached(root.settings)
    if (pool.length === 0 && allowAnyTimeOfDay && root.settings.timeOfDay === "auto") {
      var relaxed = Object.assign({}, root.settings, { timeOfDay: "all" })
      pool = collectUncached(relaxed)
    }
    if (pool.length === 0) return ""
    var picked = AerialModel.pickNextClip(pool, root.cachedFiles, {}, qKey, false)
    return picked && picked.url ? picked.url : ""
  }

  function triggerPrefetch(explicitUrl, fillMode, manual) {
    if (prefetchProcess.running) return false
    if (root.settings.cacheLimitGb <= 0) return false
    if (!manual && !fillMode && (!root.settings.prefetchEnabled || root.cacheOnlyActive)) return false

    var url = explicitUrl || pickNextUncachedUrl(!!fillMode, fillMode ? root.fillSkippedUrls : null)
    if (!url) return false

    var fname = AerialModel.filenameFromUrl(url)
    if (!fname || root.cachedFiles[fname]) return false

    root.prefetching = true
    root.prefetchFilename = fname
    root.activePrefetchUrl = url
    publishStatus()
    var cmd = [
      "python3",
      root.helperScript,
      "prefetch",
      url,
      String(root.settings.cacheLimitGb)
    ]
    if (fillMode) cmd.push("--fill")
    prefetchProcess.command = cmd
    prefetchProcess.running = true
    return true
  }

  function continueFillCache() {
    if (!root.fillingCache || prefetchProcess.running) return
    var capBytes = root.settings.cacheLimitGb * 1000000000
    if (capBytes <= 0 || root.cachedBytes >= capBytes - 80000000 || root.fillConsecutiveSkips >= 5) {
      root.fillingCache = false
      root.fillSkippedUrls = ({})
      root.fillConsecutiveSkips = 0
      publishStatus()
      return
    }

    if (!triggerPrefetch("", true, true)) {
      root.fillingCache = false
      root.fillSkippedUrls = ({})
      root.fillConsecutiveSkips = 0
      publishStatus()
    }
  }

  function fillCache() {
    if (root.fillingCache) return "already-filling"
    if (root.settings.cacheLimitGb <= 0) {
      root.lastError = "Cache limit is set to 0 GB"
      publishStatus()
      return "cache-disabled"
    }
    if (root.catalog.length === 0) {
      refreshCatalog(true)
      return "loading-catalog"
    }
    var capBytes = root.settings.cacheLimitGb * 1000000000
    if (root.cachedBytes >= capBytes - 80000000) {
      root.lastError = ""
      publishStatus()
      return "cache-full"
    }

    root.seedingInitialCache = false
    root.fillingCache = true
    root.fillSkippedUrls = ({})
    root.fillConsecutiveSkips = 0
    root.lastError = ""
    publishStatus()
    if (!prefetchProcess.running) continueFillCache()
    return "filling"
  }

  function stopFillCache() {
    root.fillingCache = false
    root.fillSkippedUrls = ({})
    root.fillConsecutiveSkips = 0
    if (prefetchProcess.running) {
      prefetchProcess.running = false
      root.prefetching = false
      root.prefetchFilename = ""
      root.activePrefetchUrl = ""
    }
    publishStatus()
    return "stopped"
  }

  function clearCache() {
    startupPrefetchTimer.stop()
    root.seedingInitialCache = false
    if (root.fillingCache) stopFillCache()
    if (clearCacheProcess.running) return
    clearCacheProcess.command = ["python3", root.helperScript, "clear"]
    clearCacheProcess.running = true
  }

  function touchCachedFile(filename) {
    if (!filename || touchProcess.running) return
    touchProcess.command = ["python3", root.helperScript, "touch", filename]
    touchProcess.running = true
  }

  function buildAssignmentsForScreens(preferCached, strictCacheOnly) {
    var screens = Quickshell.screens
    var candidates = AerialModel.filterCatalog(root.catalog, root.settings, new Date())
    if (candidates.length === 0) return ({})

    var assignments = {}
    var exclude = Object.assign({}, root.recentIds)
    var sharedPick = null
    var firstCaption = ""

    for (var i = 0; i < screens.length; i++) {
      var scr = screens[i]
      if (!scr) continue
      var physW = scr.width * (scr.devicePixelRatio || 1)
      var qKey = AerialModel.resolveQualityKey(root.settings.quality, physW, root.onBattery, root.settings.playbackRate)
      var pick = null

      if (root.settings.multiMonitor === "same" && sharedPick) {
        pick = sharedPick
      } else {
        pick = AerialModel.pickNextClip(candidates, root.cachedFiles, exclude, qKey, preferCached)
        // If cache-only mode is active and no cached clips matched the current time/category slice,
        // fall back to any cached clip in the catalog before touching the network.
        if (strictCacheOnly && (!pick || !pick.isCached)) {
          var anyCached = AerialModel.pickNextClip(root.catalog, root.cachedFiles, exclude, qKey, true)
          if (anyCached && anyCached.isCached) pick = anyCached
        }
        if (pick) {
          exclude[pick.id] = true
          if (!sharedPick) sharedPick = pick
        }
      }

      if (pick) {
        var source = pick.isCached && pick.cachedPath ? ("file://" + pick.cachedPath) : pick.url
        assignments[scr.name] = {
          id: pick.id,
          source: source,
          caption: pick.caption,
          filename: pick.filename,
          url: pick.url,
          isCached: pick.isCached,
          sourceFpsHint: pick.sourceFpsHint || 0
        }
        if (!firstCaption && pick.caption) firstCaption = pick.caption
        if (pick.isCached && pick.filename) touchCachedFile(pick.filename)
      }
    }

    root.recentIds = exclude
    if (Object.keys(root.recentIds).length > Math.max(8, Math.floor(candidates.length / 2))) {
      root.recentIds = {}
    }
    root.currentCaption = firstCaption
    return assignments
  }

  function launch(reason) {
    if (root.active) return "already-active"
    if (root.catalog.length === 0) {
      refreshCatalog(true)
      root.lastError = "Loading Aerial catalog..."
      publishStatus()
      return "loading-catalog"
    }

    var cacheOnly = root.cacheOnlyActive
    // In cache-only mode, always prefer cached clips. Otherwise prefer cached clips
    // ~75% of the time once >= 3 are cached so starts are instant while fresh scenes rotate in.
    var preferCached = cacheOnly || (root.cachedCount >= 3 && Math.random() < 0.75)
    var assignments = buildAssignmentsForScreens(preferCached, cacheOnly)
    if (Object.keys(assignments).length === 0) {
      root.lastError = "No playable Aerial clips available"
      publishStatus()
      return "no-clips"
    }

    root.consecutiveErrors = 0
    root.lastError = ""
    root.screenAssignments = assignments
    overlayUnmountTimer.stop()
    root.active = true
    root.overlayMounted = true
    logEvent("launch", (reason || "manual") + " caption=" + root.currentCaption)
    publishStatus()

    // Quietly prefetch either the current uncached stream or the next clip when not in cache-only mode.
    if (!cacheOnly) {
      var firstKey = Object.keys(assignments)[0]
      var firstItem = firstKey ? assignments[firstKey] : null
      if (firstItem && !firstItem.isCached && firstItem.url) {
        triggerPrefetch(firstItem.url, false, false)
      } else {
        triggerPrefetch("", false, false)
      }
    }
    return "launched"
  }

  function stop(reason) {
    if (!root.active && !root.overlayMounted) return "inactive"
    root.active = false
    root.currentCaption = ""
    overlayUnmountTimer.restart()
    logEvent("stop", reason || "dismissed")
    publishStatus()
    return "stopped"
  }

  function nextClip(screenName) {
    if (!root.active) return "inactive"
    var cacheOnly = root.cacheOnlyActive
    var preferCached = cacheOnly || (root.cachedCount >= 3 && Math.random() < 0.75)
    var assignments = buildAssignmentsForScreens(preferCached, cacheOnly)
    if (Object.keys(assignments).length === 0) return "no-clips"

    if (screenName && root.settings.multiMonitor === "different" && assignments[screenName]) {
      var updated = Object.assign({}, root.screenAssignments)
      updated[screenName] = assignments[screenName]
      root.screenAssignments = updated
    } else {
      root.screenAssignments = assignments
    }

    publishStatus()
    if (!cacheOnly) triggerPrefetch("", false, false)
    return "next"
  }

  function handlePlaybackError(screenName, errText) {
    root.consecutiveErrors++
    root.lastError = String(errText || "playback error")
    logEvent("playback-error", screenName + " " + root.lastError)
    if (root.consecutiveErrors >= 4) {
      stop("too-many-errors")
      return
    }
    // Fall back to cached clips if network stream failed.
    var assignments = buildAssignmentsForScreens(true, true)
    if (Object.keys(assignments).length > 0) {
      root.screenAssignments = assignments
    } else {
      stop("no-fallback-clips")
    }
  }

  function checkLockedAndLaunch() {
    if (!root.idleTriggerEnabled || root.active) return
    if (lockProbe.running) return
    lockProbe.mode = "launch"
    lockProbe.running = true
  }

  function refreshStayAwake() {
    if (!stayAwakeProbe.running) stayAwakeProbe.running = true
  }

  function rearmIdleMonitor() {
    if (root.rearmingIdleMonitor) return
    root.rearmingIdleMonitor = true
    Qt.callLater(function() {
      root.rearmingIdleMonitor = false
    })
  }

  function readShellIdleConfig(text) {
    var prevSeconds = root.idleScreensaverSeconds
    try {
      var parsed = JSON.parse(String(text || "{}"))
      var sec = parsed && parsed.idle && parsed.idle.screensaver !== undefined
        ? Number(parsed.idle.screensaver) : 150
      if (isFinite(sec) && sec >= 0) root.idleScreensaverSeconds = Math.round(sec)
    } catch (e) {}
    var wasLoaded = root.shellConfigLoaded
    root.shellConfigLoaded = true
    if (wasLoaded && root.idleScreensaverSeconds !== prevSeconds) {
      rearmIdleMonitor()
    }
    publishStatus()
  }

  function readSettingsFile(text) {
    var parsed = null
    try {
      if (text && String(text).trim() !== "") parsed = JSON.parse(String(text))
    } catch (e) {}
    applySettings(parsed || AerialModel.defaultSettings(), !parsed)
  }

  function statusJson() {
    return JSON.stringify({
      enabled: root.settings.enabled,
      active: root.active,
      idleTriggerEnabled: root.idleTriggerEnabled,
      idleSeconds: root.idleScreensaverSeconds,
      stayAwake: root.stayAwake,
      onBattery: root.onBattery,
      catalogCount: root.catalogCount,
      localCount: root.localCount,
      cachedCount: root.cachedCount,
      cachedBytes: root.cachedBytes,
      cachedFormatted: AerialModel.formatBytes(root.cachedBytes),
      syncingCatalog: root.syncingCatalog,
      prefetching: root.prefetching,
      fillingCache: root.fillingCache,
      cacheOnlyActive: root.cacheOnlyActive,
      currentCaption: root.currentCaption,
      lastError: root.lastError,
      settings: root.settings
    })
  }

  // Unmount overlay completely after fade-out completes so 0 VRAM / 0 CPU is used while idle.
  Timer {
    id: overlayUnmountTimer
    interval: Math.max(180, Commons.Style.duration(180) + 40)
    repeat: false
    onTriggered: {
      if (!root.active) {
        root.overlayMounted = false
        root.screenAssignments = ({})
      }
    }
  }

  // Poll lock status only while actively playing so video stops immediately on session lock.
  Timer {
    id: activeLockGuard
    interval: 2500
    running: root.active
    repeat: true
    onTriggered: {
      if (!lockProbe.running) {
        lockProbe.mode = "guard"
        lockProbe.running = true
      }
    }
  }

  // Seed the first 3 clips shortly after shell startup (on AC or battery) so cache-only
  // mode always has at least 3 scenes to cycle between out of the box.
  Timer {
    id: startupPrefetchTimer
    interval: 8000
    repeat: false
    onTriggered: {
      if (root.settings.enabled && root.settings.cacheLimitGb > 0 && root.cachedCount < 3 && root.catalog.length > 0 && !root.fillingCache) {
        root.seedingInitialCache = true
        root.seedAttempts = 1
        if (!root.triggerPrefetch("", true, true)) {
          root.seedingInitialCache = false
        }
      }
    }
  }

  // Refresh the Apple Aerial catalog metadata once per day in the background.
  Timer {
    id: dailyCatalogRefreshTimer
    interval: 24 * 60 * 60 * 1000
    running: true
    repeat: true
    onTriggered: {
      if (!root.active && !root.onBattery) {
        root.refreshCatalog(true)
      }
    }
  }

  // Quickshell 0.3.x bug: mutating IdleMonitor.timeout after instantiation
  // breaks the underlying Wayland ext_idle_notification_v1 so isIdle never
  // fires. Mount via Loader only after shell.json loads, and recreate cleanly
  // whenever idleScreensaverSeconds changes (e.g. AC <-> battery transitions).
  Loader {
    id: idleMonitorLoader
    active: root.idleTriggerEnabled && !root.rearmingIdleMonitor
    sourceComponent: IdleMonitor {
      enabled: true
      timeout: Math.max(1, root.idleScreensaverSeconds)
      respectInhibitors: true
      onIsIdleChanged: {
        if (isIdle) {
          root.checkLockedAndLaunch()
        } else if (root.active) {
          root.stop("idle-activity")
        }
      }
    }
  }

  // Fullscreen hardware-accelerated overlay mounted across all screens ONLY while active.
  Loader {
    id: overlayLoader
    active: root.overlayMounted
    sourceComponent: Variants {
      model: Quickshell.screens

      AerialOverlay {
        required property var modelData
        readonly property var assigned: root.screenAssignments[modelData.name] || null

        screenModel: modelData
        showing: root.active
        videoSource: assigned ? assigned.source : ""
        captionText: assigned ? assigned.caption : ""
        playbackRate: root.settings.playbackRate
        sourceFpsHint: assigned ? (assigned.sourceFpsHint || 0) : 0
        showClock: root.settings.showClock
        showCaption: root.settings.showCaption
        grabKeyboard: true

        onDismissRequested: function(reason) { root.stop(reason) }
        onNextRequested: root.nextClip(modelData.name)
        onPlaybackFailed: function(err) { root.handlePlaybackError(modelData.name, err) }
      }
    }
  }

  FileView {
    id: settingsView
    path: root.settingsPath
    watchChanges: true
    printErrors: false
    onLoaded: root.readSettingsFile(text())
    onLoadFailed: root.readSettingsFile("")
    onFileChanged: reload()
  }

  FileView {
    id: shellConfigView
    path: root.shellConfigPath
    watchChanges: true
    printErrors: false
    onLoaded: root.readShellIdleConfig(text())
    onLoadFailed: {
      root.shellConfigLoaded = true
      root.publishStatus()
    }
    onFileChanged: reload()
  }

  FileView {
    id: stayAwakeWatcher
    path: root.stayAwakeStateDir
    watchChanges: true
    printErrors: false
    onFileChanged: root.refreshStayAwake()
  }

  Process {
    id: stayAwakeProbe
    command: ["bash", "-c", "mkdir -p \"$HOME/.local/state/omarchy/indicators\"; if [[ -f $HOME/.local/state/omarchy/indicators/stay-awake ]]; then echo yes; else echo no; fi"]
    stdout: SplitParser {
      onRead: function(line) {
        root.stayAwake = String(line).trim() === "yes"
        root.stayAwakeLoaded = true
      }
    }
    onExited: {
      stayAwakeWatcher.reload()
      root.publishStatus()
    }
  }

  Process {
    id: lockProbe
    property string mode: "launch"
    property string output: ""
    command: ["bash", "-lc", "omarchy-shell lock isLocked 2>/dev/null || echo false"]
    stdout: SplitParser {
      onRead: function(line) { lockProbe.output = String(line).trim() }
    }
    onStarted: output = ""
    onExited: {
      var locked = lockProbe.output === "true"
      if (lockProbe.mode === "launch") {
        if (!locked && root.monitorIsIdle && root.idleTriggerEnabled) {
          root.launch("idle")
        }
      } else if (lockProbe.mode === "guard" && locked && root.active) {
        root.stop("session-locked")
      }
    }
  }

  Process {
    id: catalogProcess
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.syncingCatalog = false
        try {
          var res = JSON.parse(text.trim() || "{}")
          if (Array.isArray(res.clips)) root.catalog = res.clips
          root.catalogCount = Number(res.catalogCount || 0)
          root.localCount = Number(res.localCount || 0)
          root.cachedCount = Number(res.cachedCount || 0)
          root.cachedBytes = Number(res.cachedBytes || 0)
          root.cachedFiles = res.cachedFiles || ({})
          if (!res.ok && res.error) root.lastError = String(res.error)
          else root.lastError = ""
        } catch (e) {
          root.lastError = "Failed to parse catalog"
        }
        root.publishStatus()
        if (root.cachedCount < 3 && root.catalog.length > 0 && !startupPrefetchTimer.running && !root.seedingInitialCache && !root.fillingCache) {
          startupPrefetchTimer.start()
        }
      }
    }
  }

  Process {
    id: prefetchProcess
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var finishedUrl = root.activePrefetchUrl
        root.prefetching = false
        root.prefetchFilename = ""
        root.activePrefetchUrl = ""
        var res = null
        try {
          var raw = text.trim()
          if (raw) res = JSON.parse(raw)
        } catch (e) {}

        if (res && res.ok) {
          root.cachedCount = Number(res.cachedCount !== undefined ? res.cachedCount : root.cachedCount)
          root.cachedBytes = Number(res.cachedBytes !== undefined ? res.cachedBytes : root.cachedBytes)
          if (res.cachedFiles) root.cachedFiles = res.cachedFiles
        }

        if (root.fillingCache) {
          if (!res || !res.ok) {
            if (res && res.error) root.lastError = String(res.error)
            root.fillingCache = false
            root.fillSkippedUrls = ({})
            root.fillConsecutiveSkips = 0
            root.publishStatus()
          } else if (res.cacheFull || Number(res.evicted || 0) > 0) {
            root.fillingCache = false
            root.fillSkippedUrls = ({})
            root.fillConsecutiveSkips = 0
            root.publishStatus()
          } else if (res.skippedTooLarge) {
            if (finishedUrl) {
              var nextSkipped = Object.assign({}, root.fillSkippedUrls)
              nextSkipped[finishedUrl] = true
              root.fillSkippedUrls = nextSkipped
            }
            root.fillConsecutiveSkips++
            root.publishStatus()
            root.continueFillCache()
          } else {
            root.fillConsecutiveSkips = 0
            root.publishStatus()
            root.continueFillCache()
          }
        } else if (root.seedingInitialCache) {
          if (!res || !res.ok || res.cacheFull || Number(res.evicted || 0) > 0 || root.cachedCount >= 3 || root.seedAttempts >= 5 || root.settings.cacheLimitGb <= 0) {
            root.seedingInitialCache = false
            root.publishStatus()
          } else {
            root.seedAttempts++
            root.publishStatus()
            if (!root.triggerPrefetch("", true, true)) {
              root.seedingInitialCache = false
              root.publishStatus()
            }
          }
        } else {
          root.publishStatus()
        }
      }
    }
  }

  Process {
    id: clearCacheProcess
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var res = JSON.parse(text.trim() || "{}")
          root.cachedCount = Number(res.cachedCount || 0)
          root.cachedBytes = Number(res.cachedBytes || 0)
          root.cachedFiles = res.cachedFiles || ({})
        } catch (e) {}
        root.publishStatus()
      }
    }
  }

  Process { id: touchProcess }
  Process { id: toggleProcess }

  Process {
    id: settingsWriter
    property bool dirty: false
    onExited: {
      if (dirty) {
        dirty = false
        root.persistSettings()
      }
    }
  }

  Process {
    id: statusWriter
    property bool dirty: false
    onExited: {
      if (dirty) {
        dirty = false
        root.publishStatus()
      }
    }
  }

  Component.onCompleted: {
    logEvent("service-ready")
    refreshStayAwake()
    refreshCatalog(true)
  }

  ShellIpc {
    target: "aerial-screensaver"

    function launch(): string { return root.launch("ipc") }
    function stop(): string { return root.stop("ipc") }
    function next(): string { return root.nextClip("") }
    function toggle(): string { return root.active ? root.stop("ipc-toggle") : root.launch("ipc-toggle") }
    function status(): string { return root.statusJson() }
    function setSetting(key: string, valueJson: string): string { return root.setSetting(key, valueJson) }
    function refreshCatalog(): string { root.refreshCatalog(true); return "syncing" }
    function prefetchNow(): string { return root.triggerPrefetch("", false, true) ? "prefetching" : "skipped" }
    function fillCache(): string { return root.fillCache() }
    function stopFillCache(): string { return root.stopFillCache() }
    function clearCache(): string { root.clearCache(); return "clearing" }
  }
}
