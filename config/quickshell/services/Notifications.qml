pragma Singleton

import Quickshell
import Quickshell.Services.Notifications
import QtQuick
import ".."

Singleton {
    id: root

    property bool audioEnabled: true
    readonly property int count: server.trackedNotifications.values.length
    property bool doNotDisturb: false
    readonly property alias server: server
    readonly property var tracked: server.trackedNotifications.values

    signal received(var notification)
    // A toast or notification-center card was clicked. The default action (if
    // any) still runs; this lets the shell react to its own notifications, e.g.
    // the timer alarm opening the timers view.
    signal activated(var notification)
    // The shell wants a notification gone (the timer that raised it was
    // dismissed, so leaving its alarm in the toast stack would be a lie).
    // Untracking alone does not remove a popup: the toast stack is driven by its
    // own close timer, which never fires when the sender asked for
    // expire-time 0.
    signal closeRequested(var notification)

    function clearAll() {
        for (let i = root.tracked.length - 1; i >= 0; i--)
            root.tracked[i].tracked = false;
    }
    // Close a notification outright: out of the notification center and out of
    // the toast stack. Safe on notifications the user already closed.
    function close(notification) {
        if (!notification)
            return;
        notification.tracked = false;
        root.closeRequested(notification);
    }
    // Clear the center and any live toast: what "dismiss everything" means
    // from the palette. Untracking alone would leave the toasts on screen.
    function dismissAll() {
        const list = root.tracked.slice();
        for (let i = 0; i < list.length; i++)
            root.close(list[i]);
    }
    // True when the sender asked for a toast without the usual ping and even
    // under DND (`--hint=boolean:quickshell-silent:1`).
    function isSilent(notification) {
        return root.hintSet(notification, "quickshell-silent");
    }
    function bypassesDnd(notification) {
        return root.hintSet(notification, "quickshell-always-show");
    }
    // Hint values arrive as QVariants through the D-Bus a{sv} map; accept the
    // shapes a boolean hint can take instead of trusting `=== true` alone.
    function hintSet(notification, name) {
        if (!notification || !notification.hints)
            return false;
        const value = notification.hints[name];
        return value === true || value === 1 || value === "true";
    }

    NotificationServer {
        id: server

        actionIconsSupported: true
        actionsSupported: true
        bodyHyperlinksSupported: true
        bodyImagesSupported: true
        bodyMarkupSupported: true
        bodySupported: true
        imageSupported: true
        inlineReplySupported: true
        persistenceSupported: true

        onNotification: notification => {
            notification.tracked = true;
            root.received(notification);
        }
    }
}
