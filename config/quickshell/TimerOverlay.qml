import Quickshell
import Quickshell.Wayland
import QtQuick
import "services" as Services
import "widgets" as Widgets

// Finished-timer alarm: the same edge glow as the low-battery vignette, in the
// periwinkle accent (this is an answer to something you asked for, not a
// warning) and with a knocks-then-breath rhythm instead of a heartbeat.
//
// Click-through and silent on purpose: it never steals a click from whatever
// you are doing, and it makes no sound. Stop it from the "timer done"
// notification, from the timers view (Super+Alt+T) or with
// `qs ipc call timers dismissAll`. It rings until it is dismissed.
//
// shell.qml spawns one of these per screen.
PanelWindow {
    id: root

    readonly property int fadeMs: 400
    readonly property bool ringing: Services.Timers.anyRinging

    // Keep the window mapped briefly after dismissing so the fade-out can play
    // before the layer surface goes away.
    visible: ringing || fadeTimer.running

    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "shell:timer-vignette"
    aboveWindows: true
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    focusable: false

    // Empty region = no input anywhere: pure overlay, clicks pass through.
    mask: Region {}

    anchors {
        bottom: true
        left: true
        right: true
        top: true
    }

    Widgets.EdgeVignette {
        anchors.fill: parent

        color: Globals.accent
        edgeReach: 0.10
        fadeMs: root.fadeMs
        intensity: root.ringing ? 1 : 0
        knocking: true
        maxOpacity: 0.30
    }

    Timer {
        id: fadeTimer

        interval: root.fadeMs + 100
    }
    onRingingChanged: {
        if (!root.ringing)
            fadeTimer.restart();
    }
}
