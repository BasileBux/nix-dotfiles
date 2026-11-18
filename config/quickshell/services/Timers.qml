pragma Singleton

import Quickshell
import Quickshell.Io
import QtQuick
import ".."

// Countdown timers and one-shot alarms.
//
// Deadlines are absolute wall-clock epochs, not tick counters: a suspend, a
// clock jump or a stalled event loop cannot make a timer drift. Nothing here
// plays a sound — a finished timer moves to `ringing` (TimerOverlay flashes the
// screen edges, a silent notification appears) and stays there until it is
// dismissed, snoozed or cancelled.
//
// Timers live in memory only: restarting quickshell drops them.
Singleton {
    id: root

    // The shell reacts to clicks on notifications carrying this app name.
    readonly property string notifAppName: "Timers"
    readonly property int snoozeMs: 5 * 60000
    // 500ms keeps the mm:ss display honest without a visible lag on the last
    // second.
    readonly property int tickMs: 500
    // A duration beyond this is almost certainly a typo.
    readonly property int maxDurationMs: 24 * 3600000

    // The "timer done" notifications still up, oldest first. Closed as soon as
    // the last ringing timer is dismissed: an alarm popup that outlives the
    // alarm it announced has to be dismissed by hand.
    property var notifications: []
    readonly property bool anyRinging: ringing.length > 0
    readonly property int count: timers.length + ringing.length
    // Bumped on every mutation and on every tick. Views that display a live
    // countdown bind to it so their `remaining` recomputes; the model objects
    // themselves are never mutated in a way bindings would notice.
    property int revision: 0
    // Finished and not yet dismissed, oldest fire first.
    property var ringing: []
    // Running + paused, soonest deadline first.
    property var timers: []

    property int _nextId: 1

    signal fired(var timer)

    // One grammar, two kinds. The leading keyword ("alarm ") is the ONLY thing
    // that decides timer vs alarm; the payload only ever says how much time.
    //
    //   countdown:  { kind: "countdown", ms, label }
    //   alarm at a clock time: { kind: "alarm", hour, minute, second, label }
    //   alarm relative to now:  { kind: "alarm", ms, label }
    //
    // Returns null when the text is neither.
    function parseInput(text) {
        let s = (text || "").trim();
        if (s.length === 0)
            return null;
        let kind = "countdown";
        const keyword = s.match(/^(alarm|timers?|reminders?|remind)\b\s*/i);
        if (keyword) {
            kind = keyword[1].toLowerCase() === "alarm" ? "alarm" : "countdown";
            s = s.substring(keyword[0].length).trim();
            if (s.length === 0)
                return null;
        }
        if (kind === "alarm") {
            // "alarm in 25m": the explicit relative form, so a duration after
            // "in" is never read as a clock time ("alarm 1h30" is 01:30,
            // "alarm in 1h30" is 90 minutes from now).
            const relative = s.match(/^in\s+/i);
            if (relative) {
                s = s.substring(relative[0].length);
            } else {
                const clock = root.parseClockTime(s);
                if (clock)
                    return {
                        hour: clock.hour,
                        kind: "alarm",
                        label: clock.label,
                        minute: clock.minute,
                        second: clock.second
                    };
            }
        }
        // Everything else is a duration, including "alarm 25m" (an alarm 25
        // minutes from now).
        const duration = root.parseDuration(s);
        if (!duration)
            return null;
        return {
            kind: kind,
            label: duration.label,
            ms: Math.min(root.maxDurationMs, duration.ms)
        };
    }
    // Stopwatch and unit forms:
    //   "7:8"  -> 7m08s      (M:S, read like a timer display)
    //   "7:30:30" -> 7h30m30s (H:M:S)
    //   "25"   -> 25m        (a bare number opening the string is minutes)
    //   "7h30" -> 7h30m      (a unitless field glued to the previous one continues it)
    //   "25m 2 eggs" -> 25m, label "2 eggs" (after a gap, digits are prose)
    //   "pizza 25m"  -> null (the duration must open the string)
    function parseDuration(text) {
        const s = (text || "").trim();
        if (s.length === 0)
            return null;
        const display = s.match(/^(\d{1,3})\s*:\s*(\d{1,2})(?:\s*:\s*(\d{1,2}))?(?:\s+(.*))?$/);
        if (display) {
            const first = parseInt(display[1], 10);
            const second = parseInt(display[2], 10);
            const label = (display[4] || "").replace(/\s+/g, " ").trim();
            if (display[3] === undefined) {
                if (second > 59)
                    return null;
                return {
                    label: label,
                    ms: (first * 60 + second) * 1000
                };
            }
            const third = parseInt(display[3], 10);
            if (second > 59 || third > 59)
                return null;
            return {
                label: label,
                ms: ((first * 60 + second) * 60 + third) * 1000
            };
        }
        const token = /(\d+(?:[.,]\d+)?)\s*(hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)?/gi;
        let end = 0;
        let ms = 0;
        let started = false;
        let tokenEnd = 0;
        let next;
        while ((next = token.exec(s)) !== null) {
            if (!started && next.index !== 0)
                return null;
            const unit = (next[2] || "").toLowerCase();
            if (started && unit.length === 0 && next.index !== tokenEnd)
                break;
            const value = parseFloat(next[1].replace(",", "."));
            ms += value * (unit.charAt(0) === "h" ? 3600000 : unit.charAt(0) === "s" ? 1000 : 60000);
            started = true;
            tokenEnd = token.lastIndex;
            end = tokenEnd;
            while (s[end] === " " || s[end] === ",")
                end++;
            token.lastIndex = end;
        }
        if (!started || ms <= 0)
            return null;
        return {
            label: s.substring(end).replace(/\s+/g, " ").trim(),
            ms: Math.round(ms)
        };
    }
    // Clock times for alarms: "7:30", "7h30", "07:30:15", or a bare hour ("7"
    // = 07:00). Only ever consulted after an "alarm" keyword, so the format
    // itself never decides anything.
    function parseClockTime(text) {
        const s = (text || "").trim();
        const full = s.match(/^(\d{1,2})\s*[:h]\s*([0-5]\d)(?:\s*:\s*([0-5]\d))?(?:\s+(.*))?$/i);
        if (full) {
            const hour = parseInt(full[1], 10);
            if (hour > 23)
                return null;
            return {
                hour: hour,
                label: (full[4] || "").replace(/\s+/g, " ").trim(),
                minute: parseInt(full[2], 10),
                second: full[3] === undefined ? 0 : parseInt(full[3], 10)
            };
        }
        const bare = s.match(/^(\d{1,2})(?:\s+(.*))?$/);
        if (bare && parseInt(bare[1], 10) <= 23)
            return {
                hour: parseInt(bare[1], 10),
                label: (bare[2] || "").replace(/\s+/g, " ").trim(),
                minute: 0,
                second: 0
            };
        return null;
    }

    // Entry point shared by the view and the palette's inline "25m ↵" action.
    function create(parsed) {
        if (!parsed)
            return 0;
        if (parsed.kind !== "alarm")
            return root.start(parsed.ms, parsed.label);
        // An alarm with a clock time, or one N minutes from now.
        if (parsed.hour !== undefined)
            return root.scheduleAlarm(parsed.hour, parsed.minute, parsed.second, parsed.label);
        return root.alarmIn(parsed.ms, parsed.label);
    }
    function start(durationMs, label) {
        const ms = Math.min(root.maxDurationMs, Math.max(1000, Math.round(durationMs)));
        return root._push({
            durationMs: ms,
            endsAt: Date.now() + ms,
            id: root._nextId++,
            kind: "countdown",
            label: (label || "").trim() || "Timer",
            paused: false,
            remainingMs: ms,
            state: "running"
        });
    }
    function alarmAt(hour, minute, label) {
        return root.scheduleAlarm(hour, minute, 0, label);
    }
    // "alarm 25m": the same keyword, but the payload is a duration.
    function alarmIn(ms, label) {
        const at = Date.now() + Math.max(1000, Math.round(ms));
        return root._createAlarm(at, label);
    }
    function scheduleAlarm(hour, minute, second, label) {
        const at = new Date();
        at.setHours(hour, minute, second || 0, 0);
        // An alarm set for a time that already passed fires tomorrow.
        if (at.getTime() <= Date.now() + 1000)
            at.setDate(at.getDate() + 1);
        return root._createAlarm(at.getTime(), label);
    }
    function _createAlarm(endsAt, label) {
        return root._push({
            durationMs: endsAt - Date.now(),
            endsAt: endsAt,
            id: root._nextId++,
            kind: "alarm",
            label: (label || "").trim() || "Alarm",
            paused: false,
            remainingMs: endsAt - Date.now(),
            state: "running"
        });
    }
    function pause(id) {
        const t = root.find(id);
        if (!t || t.paused)
            return;
        t.remainingMs = root.remainingMs(t);
        t.paused = true;
        root._commit();
    }
    function resume(id) {
        const t = root.find(id);
        if (!t || !t.paused)
            return;
        t.endsAt = Date.now() + t.remainingMs;
        t.paused = false;
        root._commit();
    }
    // "+1m" on a running or paused timer.
    function extend(id, ms) {
        const t = root.find(id);
        if (!t)
            return;
        if (t.paused)
            t.remainingMs += ms;
        else
            t.endsAt += ms;
        root._commit();
    }
    function cancel(id) {
        root.timers = root.timers.filter(t => t.id !== id);
        root.revision++;
    }
    function cancelAll() {
        root.timers = [];
        root.revision++;
    }
    function dismiss(id) {
        root.ringing = root.ringing.filter(t => t.id !== id);
        if (root.ringing.length === 0)
            root._closeNotifications();
        root.revision++;
    }
    function dismissAll() {
        root.ringing = [];
        root._closeNotifications();
        root.revision++;
    }
    function snooze(id, ms) {
        const t = root.find(id);
        if (!t || t.state !== "ringing")
            return;
        root.dismiss(id);
        root.start(ms, t.label);
    }
    function find(id) {
        for (let i = 0; i < root.timers.length; i++) {
            if (root.timers[i].id === id)
                return root.timers[i];
        }
        for (let j = 0; j < root.ringing.length; j++) {
            if (root.ringing[j].id === id)
                return root.ringing[j];
        }
        return null;
    }
    function remainingMs(timer) {
        if (!timer)
            return 0;
        return timer.paused ? timer.remainingMs : Math.max(0, timer.endsAt - Date.now());
    }
    // "24:12", or "1:02:12" past the hour.
    function formatMs(ms) {
        const total = Math.max(0, Math.ceil(ms / 1000));
        const h = Math.floor(total / 3600);
        const m = Math.floor((total % 3600) / 60);
        const s = total % 60;
        return h > 0 ? h + ":" + String(m).padStart(2, "0") + ":" + String(s).padStart(2, "0") : m + ":" + String(s).padStart(2, "0");
    }
    // One-line description used by the rows and by `qs ipc call timers list`.
    function describe(timer) {
        if (!timer)
            return "";
        if (timer.state === "ringing")
            return "ringing";
        if (timer.paused)
            return root.formatMs(timer.remainingMs) + " paused";
        if (timer.kind === "alarm")
            return "alarm " + Qt.formatDateTime(new Date(timer.endsAt), "HH:mm");
        return root.formatMs(root.remainingMs(timer));
    }
    function summary() {
        const rows = [];
        for (let i = 0; i < root.ringing.length; i++)
            rows.push("#" + root.ringing[i].id + " " + root.ringing[i].label + " · ringing");
        for (let j = 0; j < root.timers.length; j++)
            rows.push("#" + root.timers[j].id + " " + root.timers[j].label + " · " + root.describe(root.timers[j]));
        return rows.length === 0 ? "no timers" : rows.join("\n");
    }

    function _commit() {
        root.timers = root.timers.slice().sort((a, b) => a.endsAt - b.endsAt);
        root.revision++;
    }
    function _push(timer) {
        root.timers = root.timers.concat([timer]).sort((a, b) => a.endsAt - b.endsAt);
        root.revision++;
        return timer.id;
    }
    function _check() {
        root.revision++;
        if (root.timers.length === 0)
            return;
        const now = Date.now();
        const due = root.timers.filter(t => !t.paused && t.endsAt <= now);
        if (due.length === 0)
            return;
        root.timers = root.timers.filter(t => due.indexOf(t) === -1);
        for (let i = 0; i < due.length; i++) {
            due[i].state = "ringing";
            root.ringing = root.ringing.concat([due[i]]);
            root.fired(due[i]);
        }
        root._notify(due);
    }
    function _notify(due) {
        const first = due[0];
        const summary = due.length > 1 ? due.length + " timers done" : first.kind === "alarm" ? "Alarm" : "Timer done";
        const body = due.length > 1 ? "Click to open timers" : first.label + " · click to open timers";
        // Plain argv list: quickshell 0.3.1 cannot convert a JS object
        // ({command: ...}) to ProcessContext and silently drops it.
        //
        // expire-time 0 = stays until clicked or cleared. With the vignette
        // ringing until dismissed, the notification is the stop affordance.
        // The two hints make the toast silent and let it through DND
        // (notification/Notification.qml reads them).
        Quickshell.execDetached([
            "notify-send",
            "--app-name=" + root.notifAppName,
            "--icon=" + Qt.resolvedUrl("../icons/timer-notification.svg"),
            "--urgency=normal",
            "--expire-time=0",
            "--hint=boolean:quickshell-silent:1",
            "--hint=boolean:quickshell-always-show:1",
            summary,
            body
        ]);
    }
    function _closeNotifications() {
        const pending = root.notifications;
        root.notifications = [];
        for (let i = 0; i < pending.length; i++)
            Notifications.close(pending[i]);
    }

    // A click on the "timer done" notification opens the timers view, where the
    // ringing timer has Stop and Snooze. Emitted by the toast and the
    // notification-center card.
    Connections {
        function onActivated(notification) {
            if (notification && notification.appName === root.notifAppName)
                PaletteState.open("timers");
        }
        function onReceived(notification) {
            if (notification && notification.appName === root.notifAppName)
                root.notifications = root.notifications.concat([notification]);
        }

        target: Notifications
    }

    Timer {
        interval: root.tickMs
        repeat: true
        running: root.timers.length > 0

        onTriggered: root._check()
    }

    IpcHandler {
        target: "timers"

        // qs ipc call timers start 1500
        function start(seconds: int): int {
            return root.start(seconds * 1000, "Timer");
        }
        function startNamed(seconds: int, label: string): int {
            return root.start(seconds * 1000, label);
        }
        function alarm(hour: int, minute: int): int {
            return root.alarmAt(hour, minute, "Alarm");
        }
        function alarmNamed(hour: int, minute: int, label: string): int {
            return root.alarmAt(hour, minute, label);
        }
        function pause(id: int): void {
            root.pause(id);
        }
        function resume(id: int): void {
            root.resume(id);
        }
        function extend(id: int, minutes: int): void {
            root.extend(id, minutes * 60000);
        }
        function cancel(id: int): void {
            root.cancel(id);
        }
        function cancelAll(): void {
            root.cancelAll();
        }
        function snooze(id: int, minutes: int): void {
            root.snooze(id, minutes * 60000);
        }
        function dismiss(id: int): void {
            root.dismiss(id);
        }
        function dismissAll(): void {
            root.dismissAll();
        }
        function list(): string {
            return root.summary();
        }
        function remaining(id: int): string {
            return root.formatMs(root.remainingMs(root.find(id)));
        }
    }
}
