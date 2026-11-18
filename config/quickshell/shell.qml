import Quickshell
import Quickshell.Services.Polkit
import QtQuick
import "lock"
import "notification"
import "palette"
import "services" as Services

ShellRoot {
    id: shellRoot

    // Keep the low-battery watchdog alive for the whole session; singletons
    // are lazily instantiated on first access, so it needs one reference here.
    readonly property bool _batteryWatchdog: Services.Battery.pct >= 0
    // Same for the timer service: it owns the deadline ticker, the notification
    // plumbing and the `timers` IPC target, none of which need a visible view.
    readonly property bool _timerWatchdog: Services.Timers.revision >= 0

    Wallpaper {
    }
    Palette {
    }
    VolumeOsd {
    }
    LowBatteryOverlay {
    }
    Notification {
    }
    Lock {
        id: lock
    }
    // One finished-timer vignette per monitor: whichever screen you are looking
    // at flashes.
    Variants {
        model: Quickshell.screens

        TimerOverlay {
            required property var modelData
            screen: modelData
        }
    }
    PolkitAgent {
        id: polkitAgent
        // path defaults to /org/quickshell/Polkit
    }
    AuthDialog {
        id: authDialog

        agent: polkitAgent
    }
}
