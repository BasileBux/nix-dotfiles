import Quickshell
import Quickshell.Wayland
import QtQuick
import "services" as Services
import "widgets" as Widgets

// COD-style "low health" vignette for low battery: a fullscreen, click-through
// red vignette that appears at `triggerAt`% while discharging and ramps up to
// full strength at `maxAt`%, with a slow heartbeat pulse.
//
// The glow itself lives in widgets/EdgeVignette.qml, shared with the timer
// alarm. This file only owns the battery logic.
//
// `step` quantizes the battery percentage before the intensity is computed:
// 1 = smooth ramp per percent, 5 = one step every 5%, etc.
PanelWindow {
    id: root

    readonly property int fadeMs: 500
    readonly property real maxAt: 5
    readonly property real maxOpacity: 0.35
    readonly property int step: 1
    readonly property real triggerAt: 20

    // Test hook: launch with BATTERY_TEST_PCT=<0-100> to force a fake battery
    // level and pretend it is discharging, e.g.
    //   BATTERY_TEST_PCT=12 qs -p vignette-test.qml
    // Unset or invalid = real battery. Can also be assigned directly (it is
    // not readonly) by a test config that animates it.
    property real testPct: {
        var v = parseFloat(Quickshell.env("BATTERY_TEST_PCT"));
        return isNaN(v) ? -1 : Math.min(100, Math.max(0, v));
    }

    // 0 when pct >= triggerAt, 1 when pct <= maxAt, linear in between.
    readonly property real intensity: {
        var pct = testPct >= 0 ? testPct : Services.Battery.pct;
        if (step > 1)
            pct = Math.floor(pct / step) * step;
        return Math.min(1, Math.max(0, (triggerAt - pct) / (triggerAt - maxAt)));
    }
    readonly property bool active: (testPct >= 0 || Services.Battery.discharging) && intensity > 0

    // Keep the window mapped briefly after deactivating so the fade-out can
    // play before the layer surface goes away.
    visible: active || fadeTimer.running

    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "shell:battery-vignette"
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

        color: Globals.colors.danger
        edgeReach: 0.10
        fadeMs: root.fadeMs
        intensity: root.active ? root.intensity : 0
        maxOpacity: root.maxOpacity
    }

    Timer {
        id: fadeTimer

        interval: root.fadeMs + 100
    }
    onActiveChanged: {
        if (!root.active)
            fadeTimer.restart();
    }
}
