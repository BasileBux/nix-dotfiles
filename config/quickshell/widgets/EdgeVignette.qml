import QtQuick

// COD-style "low health" edge glow: four linear-gradient strips that hug the
// screen edges, plus a breathing pulse. Shared by the low-battery watchdog
// (slow heartbeat, danger red) and the timer alarm (three quick knocks, accent
// periwinkle), which is why the colour and the rhythm are parameters.
//
// Implemented as four gradient strips instead of one radial gradient: Qt 6.11's
// ShapePath.RadialGradient misapplies its centerX/centerY/centerRadius on this
// setup (uniform wash instead of a vignette), while Rectangle+Gradient is rock
// solid. The strips overlap at the corners, which naturally gives the stronger
// corner glow COD has.
Item {
    id: root

    property color color: "#FF0000"
    // Fraction of the screen each strip reaches inward. The falloff within a
    // strip is eased so the glow hugs the edge instead of fading linearly.
    property real edgeReach: 0.10
    // Fade applied to intensity changes only.
    property int fadeMs: 500
    // 0 hides the vignette, 1 is full strength (then scaled by maxOpacity).
    property real intensity: 0
    // Three quick knocks then a slow breath instead of the heartbeat.
    property bool knocking: false
    property real maxOpacity: 0.35
    readonly property bool active: root.intensity > 0
    // The fade is on the intensity, not on the final opacity: the pulse
    // multiplies in afterwards, so the quick knocks are not smoothed away by
    // the fade's easing.
    property real fadedIntensity: root.intensity

    function tint(alpha) {
        return Qt.rgba(root.color.r, root.color.g, root.color.b, alpha);
    }

    Behavior on fadedIntensity {
        NumberAnimation {
            duration: root.fadeMs
            easing.type: Easing.InOutQuad
        }
    }

    opacity: root.fadedIntensity * root.maxOpacity * (root.knocking ? knockPulse.scale : heartPulse.scale)

    Rectangle {
        anchors {
            left: parent.left
            right: parent.right
            top: parent.top
        }
        gradient: Gradient {
            GradientStop {
                color: root.tint(1)
                position: 0.00
            }
            GradientStop {
                color: root.tint(0.55)
                position: 0.30
            }
            GradientStop {
                color: root.tint(0.18)
                position: 0.65
            }
            GradientStop {
                color: root.tint(0)
                position: 1.00
            }
        }
        height: parent.height * root.edgeReach
    }
    Rectangle {
        anchors {
            bottom: parent.bottom
            left: parent.left
            right: parent.right
        }
        gradient: Gradient {
            GradientStop {
                color: root.tint(0)
                position: 0.00
            }
            GradientStop {
                color: root.tint(0.18)
                position: 0.35
            }
            GradientStop {
                color: root.tint(0.55)
                position: 0.70
            }
            GradientStop {
                color: root.tint(1)
                position: 1.00
            }
        }
        height: parent.height * root.edgeReach
    }
    Rectangle {
        anchors {
            bottom: parent.bottom
            left: parent.left
            top: parent.top
        }
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop {
                color: root.tint(1)
                position: 0.00
            }
            GradientStop {
                color: root.tint(0.55)
                position: 0.30
            }
            GradientStop {
                color: root.tint(0.18)
                position: 0.65
            }
            GradientStop {
                color: root.tint(0)
                position: 1.00
            }
        }
        width: parent.width * root.edgeReach
    }
    Rectangle {
        anchors {
            bottom: parent.bottom
            right: parent.right
            top: parent.top
        }
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop {
                color: root.tint(0)
                position: 0.00
            }
            GradientStop {
                color: root.tint(0.18)
                position: 0.35
            }
            GradientStop {
                color: root.tint(0.55)
                position: 0.70
            }
            GradientStop {
                color: root.tint(1)
                position: 1.00
            }
        }
        width: parent.width * root.edgeReach
    }

    // Heartbeat: eases down and back up while a low battery is showing.
    QtObject {
        id: heartPulse

        property real scale: 1
    }
    SequentialAnimation {
        loops: Animation.Infinite
        running: root.intensity > 0 && !root.knocking
        alwaysRunToEnd: true

        NumberAnimation {
            duration: 900
            easing.type: Easing.InOutSine
            property: "scale"
            target: heartPulse
            to: 0.7
        }
        NumberAnimation {
            duration: 900
            easing.type: Easing.InOutSine
            property: "scale"
            target: heartPulse
            to: 1
        }
    }

    // Knock: three hard flashes, then one long slow breath. Deliberately a
    // different rhythm from the heartbeat so the two are distinguishable out of
    // the corner of one's eye.
    QtObject {
        id: knockPulse

        property real scale: 1
    }
    SequentialAnimation {
        loops: Animation.Infinite
        running: root.intensity > 0 && root.knocking
        alwaysRunToEnd: true

        NumberAnimation {
            duration: 170
            easing.type: Easing.OutQuad
            property: "scale"
            target: knockPulse
            to: 0.2
        }
        NumberAnimation {
            duration: 280
            easing.type: Easing.InQuad
            property: "scale"
            target: knockPulse
            to: 1
        }
        NumberAnimation {
            duration: 170
            easing.type: Easing.OutQuad
            property: "scale"
            target: knockPulse
            to: 0.2
        }
        NumberAnimation {
            duration: 280
            easing.type: Easing.InQuad
            property: "scale"
            target: knockPulse
            to: 1
        }
        NumberAnimation {
            duration: 170
            easing.type: Easing.OutQuad
            property: "scale"
            target: knockPulse
            to: 0.2
        }
        NumberAnimation {
            duration: 280
            easing.type: Easing.InQuad
            property: "scale"
            target: knockPulse
            to: 1
        }
        NumberAnimation {
            duration: 1300
            easing.type: Easing.InOutSine
            property: "scale"
            target: knockPulse
            to: 0.5
        }
        NumberAnimation {
            duration: 1300
            easing.type: Easing.InOutSine
            property: "scale"
            target: knockPulse
            to: 1
        }
        PauseAnimation {
            duration: 500
        }
    }
}
