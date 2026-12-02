import QtQuick
import QtMultimedia
import Quickshell
import Quickshell.Wayland
import qs.Commons as Commons
import "AerialModel.js" as AerialModel

PanelWindow {
  id: overlay

  required property var screenModel
  required property bool showing
  required property string videoSource
  required property string captionText
  required property real playbackRate
  property real sourceFpsHint: 0
  required property bool showClock
  required property bool showCaption
  required property bool grabKeyboard

  signal dismissRequested(string reason)
  signal nextRequested()
  signal playbackFailed(string errorText)

  screen: screenModel
  color: "#000000"
  visible: true

  WlrLayershell.namespace: "aerial-omarchy-screensaver"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.exclusionMode: ExclusionMode.Ignore
  WlrLayershell.keyboardFocus: grabKeyboard && showing ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

  anchors {
    top: true
    bottom: true
    left: true
    right: true
  }

  property double openedAtMs: Date.now()
  property bool pointerPrimed: false
  property real anchorMouseX: -1
  property real anchorMouseY: -1
  property bool videoReady: false
  property real detectedFps: 0
  readonly property real effectiveRate: AerialModel.effectivePlaybackRate(
    overlay.playbackRate,
    overlay.detectedFps > 0 ? overlay.detectedFps : overlay.sourceFpsHint
  )
  property string clockTime: ""
  property string clockDate: ""

  function syncDetectedFps() {
    var fps = Number(player.metaData.value(MediaMetaData.VideoFrameRate) || 0)
    if (isFinite(fps) && fps > 0) {
      overlay.detectedFps = fps
    }
  }

  function refreshClock() {
    var now = new Date()
    var loc = Qt.locale(Commons.I18n.formatLocale)
    overlay.clockTime = now.toLocaleTimeString(loc, "HH:mm")
    overlay.clockDate = now.toLocaleDateString(loc, "dddd, d MMMM")
  }

  onShowingChanged: {
    if (showing) {
      openedAtMs = Date.now()
      pointerPrimed = false
      anchorMouseX = -1
      anchorMouseY = -1
      detectedFps = 0
      refreshClock()
      if (videoSource !== "") {
        player.source = videoSource
        player.play()
      }
    } else {
      player.stop()
    }
  }

  onVideoSourceChanged: {
    videoReady = false
    detectedFps = 0
    if (showing && videoSource !== "") {
      player.source = videoSource
      player.play()
    }
  }

  Component.onCompleted: {
    openedAtMs = Date.now()
    refreshClock()
    if (showing && videoSource !== "") {
      player.source = videoSource
      player.play()
    }
  }

  Component.onDestruction: {
    player.stop()
  }

  Timer {
    interval: 15000
    running: overlay.showing && overlay.showClock
    repeat: true
    onTriggered: overlay.refreshClock()
  }

  MediaPlayer {
    id: player
    audioOutput: null
    videoOutput: videoOut
    loops: 1
    playbackRate: overlay.effectiveRate

    onMetaDataChanged: overlay.syncDetectedFps()

    onMediaStatusChanged: {
      if (mediaStatus === MediaPlayer.BufferedMedia || mediaStatus === MediaPlayer.LoadedMedia) {
        overlay.syncDetectedFps()
        if (overlay.showing && playbackState !== MediaPlayer.PlayingState) {
          player.play()
        }
        overlay.videoReady = true
      } else if (mediaStatus === MediaPlayer.EndOfMedia) {
        if (overlay.showing) overlay.nextRequested()
      }
    }

    onPlaybackStateChanged: {
      if (playbackState === MediaPlayer.PlayingState && (hasVideo || position > 0)) {
        overlay.videoReady = true
      }
    }

    onPositionChanged: {
      if (!overlay.videoReady && position > 0) {
        overlay.videoReady = true
      }
    }

    onHasVideoChanged: {
      if (hasVideo && playbackState === MediaPlayer.PlayingState) {
        overlay.videoReady = true
      }
    }

    onErrorOccurred: function(error, errorString) {
      console.log("aerial-omarchy media-error=" + error + " " + errorString)
      if (overlay.showing) {
        overlay.playbackFailed(String(errorString || error))
      }
    }
  }

  Item {
    id: stage
    anchors.fill: parent
    opacity: overlay.showing ? 1.0 : 0.0
    focus: overlay.grabKeyboard && overlay.showing

    Behavior on opacity {
      NumberAnimation {
        duration: overlay.showing ? Commons.Style.duration(260) : Commons.Style.duration(150)
        easing.type: Easing.OutCubic
      }
    }

    Keys.onPressed: function(event) {
      var elapsed = Date.now() - overlay.openedAtMs
      if (elapsed < 220) {
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Right || event.key === Qt.Key_N || event.key === Qt.Key_Space) {
        event.accepted = true
        overlay.nextRequested()
        return
      }
      event.accepted = true
      overlay.dismissRequested("key")
    }

    Rectangle {
      anchors.fill: parent
      color: "#000000"
    }

    VideoOutput {
      id: videoOut
      anchors.fill: parent
      fillMode: VideoOutput.PreserveAspectCrop
      opacity: overlay.videoReady ? 1.0 : 0.0

      Behavior on opacity {
        NumberAnimation {
          duration: Commons.Style.duration(280)
          easing.type: Easing.OutCubic
        }
      }
    }

    // Subtle bottom gradient so white Apple TV-style HUD text stays legible over snow/clouds.
    Rectangle {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      height: Math.min(220, parent.height * 0.22)
      visible: overlay.showClock || overlay.showCaption
      gradient: Gradient {
        GradientStop { position: 0.0; color: "transparent" }
        GradientStop { position: 1.0; color: "#70000000" }
      }
    }

    // Subtle loading indicator only while an uncached stream is buffering.
    Text {
      anchors.centerIn: parent
      visible: overlay.showing && !overlay.videoReady
      text: "Loading Aerial…"
      textFormat: Text.PlainText
      color: "#88ffffff"
      font.family: Commons.Style.font.family
      font.pixelSize: Math.max(14, Math.round(parent.height * 0.015))
      font.weight: Font.Medium
    }

    // Apple TV / macOS-style location caption (bottom-left).
    Text {
      anchors.left: parent.left
      anchors.bottom: parent.bottom
      anchors.leftMargin: Math.round(parent.width * 0.032)
      anchors.bottomMargin: Math.round(parent.height * 0.04)
      visible: overlay.showCaption && overlay.captionText !== ""
      text: overlay.captionText
      textFormat: Text.PlainText
      color: "#e6ffffff"
      font.family: Commons.Style.font.family
      font.pixelSize: Math.max(15, Math.min(26, Math.round(parent.height * 0.017)))
      font.weight: Font.Medium
      opacity: overlay.videoReady ? 0.92 : 0.0

      Behavior on opacity {
        NumberAnimation {
          duration: Commons.Style.duration(260)
          easing.type: Easing.OutCubic
        }
      }
    }

    // Subtle clock HUD (bottom-right).
    Column {
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.rightMargin: Math.round(parent.width * 0.032)
      anchors.bottomMargin: Math.round(parent.height * 0.036)
      spacing: 2
      visible: overlay.showClock && overlay.clockTime !== ""

      Text {
        anchors.right: parent.right
        text: overlay.clockTime
        textFormat: Text.PlainText
        color: "#f2ffffff"
        font.family: Commons.Style.font.family
        font.pixelSize: Math.max(36, Math.min(72, Math.round(overlay.height * 0.052)))
        font.weight: Font.Light
      }

      Text {
        anchors.right: parent.right
        text: overlay.clockDate
        textFormat: Text.PlainText
        color: "#ccffffff"
        font.family: Commons.Style.font.family
        font.pixelSize: Math.max(13, Math.min(20, Math.round(overlay.height * 0.014)))
        font.weight: Font.Normal
      }
    }

    MouseArea {
      anchors.fill: parent
      enabled: overlay.showing
      hoverEnabled: overlay.showing
      cursorShape: Qt.BlankCursor
      acceptedButtons: Qt.AllButtons

      onPressed: function(mouse) {
        if (Date.now() - overlay.openedAtMs < 350) return
        overlay.dismissRequested("mouse-click")
      }

      onPositionChanged: function(mouse) {
        if (Date.now() - overlay.openedAtMs < 700) {
          overlay.anchorMouseX = mouse.x
          overlay.anchorMouseY = mouse.y
          overlay.pointerPrimed = true
          return
        }
        if (!overlay.pointerPrimed) {
          overlay.anchorMouseX = mouse.x
          overlay.anchorMouseY = mouse.y
          overlay.pointerPrimed = true
          return
        }
        var dx = mouse.x - overlay.anchorMouseX
        var dy = mouse.y - overlay.anchorMouseY
        if ((dx * dx + dy * dy) > 256) {
          overlay.dismissRequested("mouse-move")
        }
      }
    }
  }
}
