import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "AerialModel.js" as AerialModel

Panel {
  id: root
  moduleName: "rmbusch.aerial-screensaver"
  ipcTarget: "rmbusch.aerial-screensaver"

  readonly property string home: Quickshell.env("HOME")
  readonly property string statusPath: (Quickshell.env("XDG_STATE_HOME") || (home + "/.local/state")) + "/aerial-omarchy/status.json"
  readonly property bool showBarIcon: root.setting("showBarIcon", true) !== false

  property var state: ({
    enabled: true,
    active: false,
    idleSeconds: 150,
    stayAwake: false,
    onBattery: false,
    catalogCount: 0,
    localCount: 0,
    cachedCount: 0,
    cachedBytes: 0,
    cachedFormatted: "0 MB",
    syncingCatalog: false,
    prefetching: false,
    fillingCache: false,
    cacheOnlyActive: false,
    prefetchFilename: "",
    currentCaption: "",
    lastError: "",
    settings: AerialModel.defaultSettings()
  })

  readonly property var cfg: state && state.settings ? AerialModel.normalizeSettings(state.settings) : AerialModel.defaultSettings()
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  implicitWidth: root.showBarIcon ? button.implicitWidth : 0
  implicitHeight: root.showBarIcon ? button.implicitHeight : 0
  readonly property real openPanelIndicatorWidth: root.showBarIcon ? 0 : 0.4
  readonly property real openPanelIndicatorHeight: root.showBarIcon ? 0 : 0.4

  function readStatus(text) {
    try {
      var parsed = JSON.parse(String(text || "{}"))
      if (parsed && typeof parsed === "object") {
        root.state = parsed
      }
    } catch (e) {}
  }

  function ipcCall(args) {
    ipcProc.command = ["omarchy-shell", "aerial-screensaver"].concat(args)
    if (!ipcProc.running) ipcProc.running = true
    else {
      ipcProc.queued = args
    }
  }

  function setSetting(key, value) {
    // Optimistically update local view for instant UI feedback.
    var nextCfg = Object.assign({}, root.cfg)
    nextCfg[key] = value
    var nextState = Object.assign({}, root.state)
    nextState.settings = nextCfg
    if (key === "enabled") nextState.enabled = !!value
    root.state = nextState
    ipcCall(["setSetting", key, JSON.stringify(value)])
  }

  function toggleCategory(cat) {
    var list = root.cfg.categories.slice()
    var idx = list.indexOf(cat)
    if (idx !== -1) {
      if (list.length <= 1) return
      list.splice(idx, 1)
    } else {
      list.push(cat)
    }
    setSetting("categories", list)
  }

  function formatIdle(seconds) {
    var s = Number(seconds || 0)
    if (s <= 0) return "Idle off"
    if (s >= 60 && s % 60 === 0) return "Idle " + Math.round(s / 60) + "m"
    return "Idle " + s + "s"
  }

  function launchPreview() {
    root.close()
    previewDelay.restart()
  }

  Timer {
    id: previewDelay
    interval: 120
    repeat: false
    onTriggered: root.ipcCall(["launch"])
  }

  FileView {
    id: statusView
    path: root.statusPath
    watchChanges: true
    printErrors: false
    onLoaded: root.readStatus(text())
    onFileChanged: reload()
  }

  Process {
    id: ipcProc
    property var queued: null
    onExited: {
      if (queued) {
        var next = queued
        queued = null
        root.ipcCall(next)
      }
    }
  }

  WidgetButton {
    id: button
    opacity: root.showBarIcon ? 1 : 0
    anchors.fill: parent
    bar: root.bar
    text: "󰿎"
    fontSize: Style.bar.iconFont
    fixedWidth: vertical ? -1 : Style.bar.iconSlot
    fixedHeight: vertical ? Style.bar.iconSlot : -1
    dimmed: !root.cfg.enabled
    active: root.opened || !!root.state.active
    tooltipText: root.cfg.enabled
      ? ("Aerial Screensaver · " + root.state.cachedCount + " cached (" + root.state.cachedFormatted + ")")
      : "Aerial Screensaver · Off"
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) root.launchPreview()
      else if (mouseButton === Qt.RightButton) root.setSetting("enabled", !root.cfg.enabled)
      else root.toggle()
    }
  }

  component PillButton: Rectangle {
    id: pill
    property string label: ""
    property bool selected: false
    property bool danger: false
    signal clicked()

    implicitHeight: Style.space(26)
    implicitWidth: pillText.implicitWidth + Style.space(16)
    radius: Style.space(4)
    color: selected
      ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.22)
      : (pillArea.containsMouse ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12) : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05))
    border.width: 1
    border.color: selected
      ? root.accent
      : (danger && pillArea.containsMouse ? root.urgent : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.16))

    Text {
      id: pillText
      anchors.centerIn: parent
      text: pill.label
      textFormat: Text.PlainText
      color: pill.selected ? root.foreground : (pill.danger ? root.urgent : root.dim)
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.weight: pill.selected ? Font.DemiBold : Font.Normal
    }

    MouseArea {
      id: pillArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: pill.clicked()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(600))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "p" || t === "P") root.launchPreview()
        else if (t === "e" || t === "E") root.setSetting("enabled", !root.cfg.enabled)
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          // Header
          RowLayout {
            width: parent.width
            spacing: Style.space(8)

            Column {
              Layout.fillWidth: true
              spacing: Style.space(2)

              Text {
                text: "Aerial Screensaver"
                textFormat: Text.PlainText
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.weight: Font.DemiBold
              }

              Text {
                text: {
                  var parts = []
                  parts.push(root.formatIdle(root.state.idleSeconds))
                  parts.push(root.state.catalogCount + " aerials")
                  if (root.state.stayAwake) parts.push("Stay Awake")
                  return parts.join(" · ")
                }
                textFormat: Text.PlainText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            PillButton {
              label: "Preview"
              selected: true
              onClicked: root.launchPreview()
            }

            PillButton {
              label: root.cfg.enabled ? "On" : "Off"
              selected: root.cfg.enabled
              onClicked: root.setSetting("enabled", !root.cfg.enabled)
            }
          }

          Text {
            visible: !!root.state.lastError
            width: parent.width
            text: String(root.state.lastError || "")
            textFormat: Text.PlainText
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          PanelSeparator { foreground: root.foreground }

          // Playback Quality
          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: "QUALITY"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: [
                  { key: "auto", label: "Auto" },
                  { key: "4k", label: "4K HEVC" },
                  { key: "4k-240", label: "4K 240fps (heavy power usage)" },
                  { key: "1080p", label: "1080p HEVC" },
                  { key: "1080p-h264", label: "1080p H.264" }
                ]
                PillButton {
                  required property var modelData
                  label: modelData.label
                  selected: root.cfg.quality === modelData.key
                  onClicked: root.setSetting("quality", modelData.key)
                }
              }
            }
          }

          // Playback Speed
          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: "SPEED"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: [
                  { key: 0.25, label: "0.25×" },
                  { key: 0.5, label: "0.5×" },
                  { key: 0.8, label: "0.8×" },
                  { key: 1, label: "1×" }
                ]
                PillButton {
                  required property var modelData
                  label: modelData.label
                  selected: Math.abs(root.cfg.playbackRate - modelData.key) < 0.01
                  onClicked: root.setSetting("playbackRate", modelData.key)
                }
              }
            }

            Text {
              visible: root.cfg.playbackRate < 0.79 && root.cfg.quality !== "4k-240"
              width: parent.width
              text: "30 fps streams clamp to 0.8× (24 fps) to stay smooth — choose 4K 240fps for slower speeds."
              textFormat: Text.PlainText
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }
          }

          // Time of Day
          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: "TIME OF DAY"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: [
                  { key: "auto", label: "Auto" },
                  { key: "all", label: "All" },
                  { key: "day", label: "Day" },
                  { key: "night", label: "Night" }
                ]
                PillButton {
                  required property var modelData
                  label: modelData.label
                  selected: root.cfg.timeOfDay === modelData.key
                  onClicked: root.setSetting("timeOfDay", modelData.key)
                }
              }
            }
          }

          // Categories
          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: "CATEGORIES"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: [
                  { key: "landscape", label: "Landscape" },
                  { key: "cityscape", label: "Cityscape" },
                  { key: "underwater", label: "Underwater" },
                  { key: "space", label: "Space" }
                ]
                PillButton {
                  required property var modelData
                  label: modelData.label
                  selected: root.cfg.categories.indexOf(modelData.key) !== -1
                  onClicked: root.toggleCategory(modelData.key)
                }
              }
            }
          }

          // Display & Overlay HUD
          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: "OVERLAY & DISPLAYS"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              PillButton {
                label: "Clock"
                selected: root.cfg.showClock
                onClicked: root.setSetting("showClock", !root.cfg.showClock)
              }

              PillButton {
                label: "Location"
                selected: root.cfg.showCaption
                onClicked: root.setSetting("showCaption", !root.cfg.showCaption)
              }

              PillButton {
                label: root.cfg.multiMonitor === "different" ? "Displays: Different" : "Displays: Synced"
                selected: root.cfg.multiMonitor === "same"
                onClicked: root.setSetting("multiMonitor", root.cfg.multiMonitor === "different" ? "same" : "different")
              }
            }
          }

          PanelSeparator { foreground: root.foreground }

          // Cache Management
          Column {
            width: parent.width
            spacing: Style.space(6)

            RowLayout {
              width: parent.width
              PanelSectionHeader {
                text: "CACHE"
                foreground: root.foreground
                fontFamily: root.fontFamily
                Layout.fillWidth: true
              }

              Text {
                text: root.state.fillingCache
                  ? ("Filling… " + root.state.cachedFormatted + " / " + root.cfg.cacheLimitGb + " GB")
                  : (root.state.prefetching
                    ? "Prefetching…"
                    : (root.state.cachedCount + " clips · " + root.state.cachedFormatted + " / " + root.cfg.cacheLimitGb + " GB"))
                textFormat: Text.PlainText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: [2, 5, 10, 20]
                PillButton {
                  required property int modelData
                  label: modelData + " GB"
                  selected: root.cfg.cacheLimitGb === modelData
                  onClicked: root.setSetting("cacheLimitGb", modelData)
                }
              }
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              PillButton {
                label: root.state.fillingCache ? "Stop Fill" : "Fill Cache Now"
                selected: !!root.state.fillingCache
                onClicked: root.ipcCall([root.state.fillingCache ? "stopFillCache" : "fillCache"])
              }

              PillButton {
                label: "Clear Cache"
                danger: true
                onClicked: root.ipcCall(["clearCache"])
              }
            }
          }

          // Cycle through cached scenes only
          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: "Cycle through cached scenes only?"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Flow {
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: [
                  { key: "always", label: "Always" },
                  { key: "battery", label: "On battery" },
                  { key: "never", label: "Never (uses more battery)" }
                ]
                PillButton {
                  required property var modelData
                  label: modelData.label
                  selected: root.cfg.cacheOnlyMode === modelData.key
                  onClicked: root.setSetting("cacheOnlyMode", modelData.key)
                }
              }
            }
          }
        }
      }
    }
  }
}
