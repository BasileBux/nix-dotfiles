import QtQuick
import QtQuick.Layouts
import "../widgets" as PWidgets
import "../../services" as Services
import "../../widgets" as Widgets
import "../.."

// Timers and one-shot alarms.
//
// The palette's own search field is the input: typing while this view is open
// stays here instead of routing to the command search (see
// PaletteState.setQuery), so the search bar *is* the duration field. Enter
// creates whatever the query parses to (services/Timers.qml owns the grammar).
Item {
    id: root

    // Ringing first: those are the ones waiting for an answer.
    readonly property var rows: Services.Timers.ringing.concat(Services.Timers.timers)
    readonly property var parsed: Services.Timers.parseInput(PaletteState.searchText)
    // One-line confirmation of what Enter would create. The only affordance
    // that survives from the old action card: it shows up while you type and
    // disappears with the query.
    readonly property string preview: {
        const p = root.parsed;
        if (!p)
            return "";
        if (p.kind !== "alarm")
            return "timer " + Services.Timers.formatMs(p.ms) + " ↵";
        if (p.ms !== undefined)
            return "alarm in " + Services.Timers.formatMs(p.ms) + " ↵";
        const now = new Date();
        const at = new Date();
        at.setHours(p.hour, p.minute, p.second, 0);
        if (at.getTime() <= now.getTime())
            at.setDate(at.getDate() + 1);
        return "alarm " + Qt.formatDateTime(at, "HH:mm") + (at.getDate() !== now.getDate() ? " tomorrow" : "") + " ↵";
    }
    property int selected: 0

    function activate(index) {
        const timer = root.rows[index];
        if (!timer)
            return;
        if (timer.state === "ringing")
            Services.Timers.dismiss(timer.id);
        else if (timer.paused)
            Services.Timers.resume(timer.id);
        else
            Services.Timers.pause(timer.id);
    }
    function handleKey(event) {
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.submit();
            event.accepted = true;
        } else if (event.key === Qt.Key_Up) {
            root.selected = Math.max(0, root.selected - 1);
            list.positionViewAtIndex(root.selected, ListView.Visible);
            event.accepted = true;
        } else if (event.key === Qt.Key_Down) {
            root.selected = Math.min(root.rows.length - 1, root.selected + 1);
            list.positionViewAtIndex(root.selected, ListView.Visible);
            event.accepted = true;
        }
    }
    // Enter: create whatever the query parses to, else act on the selection.
    function submit() {
        if (root.parsed) {
            Services.Timers.create(root.parsed);
            // Straight assignment, not setQuery: an empty query would route the
            // palette back home, and the view should stay put after creating one.
            PaletteState.query = "";
            root.selected = 0;
            return;
        }
        root.activate(root.selected);
    }

    onVisibleChanged: {
        if (visible) {
            root.selected = 0;
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: Globals.space2

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 20
            spacing: Globals.space2
            visible: root.rows.length > 0 || root.parsed !== null

            PWidgets.SectionLabel {
                label: Services.Timers.anyRinging ? "Ringing" : "Active"
                visible: root.rows.length > 0
            }
            Item {
                Layout.fillWidth: true
            }
            Text {
                color: Globals.accent
                font.family: Globals.theme.fontFamily
                font.features: {
                    "tnum": 1
                }
                font.pixelSize: Globals.fonts.caption
                visible: root.parsed !== null
                text: root.preview
            }
        }

        ListView {
            id: list

            Layout.fillHeight: true
            Layout.fillWidth: true
            clip: true
            model: root.rows
            spacing: Globals.space2
            visible: root.rows.length > 0

            delegate: Item {
                id: rowDelegate

                required property int index
                required property var modelData
                // The ringing/running split lives in the service; the delegate
                // only renders it. Revision is read so the countdown text
                // re-renders every tick.
                readonly property string remainingText: {
                    Services.Timers.revision;
                    return Services.Timers.describe(rowDelegate.modelData);
                }
                readonly property bool ringing: rowDelegate.modelData.state === "ringing"
                readonly property bool paused: rowDelegate.modelData.paused === true

                height: 48
                width: ListView.view.width

                PWidgets.Surface {
                    id: row

                    anchors.fill: parent
                    interactive: true
                    level: rowDelegate.ringing ? 2 : 1
                    nested: true

                    onClicked: {
                        root.selected = rowDelegate.index;
                        root.activate(rowDelegate.index);
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Globals.space2
                        anchors.rightMargin: Globals.space2
                        spacing: Globals.space2

                        Item {
                            Layout.preferredHeight: 24
                            Layout.preferredWidth: 24

                            Widgets.TintIcon {
                                anchors.centerIn: parent
                                color: rowDelegate.ringing ? Globals.accent : Globals.theme.muted
                                height: 18
                                name: rowDelegate.ringing ? "bell" : rowDelegate.paused ? "pause" : "timer"
                                width: 18
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0

                            Text {
                                Layout.fillWidth: true
                                color: Globals.theme.foreground
                                elide: Text.ElideRight
                                font.family: Globals.theme.fontFamily
                                font.pixelSize: Globals.fonts.body
                                font.weight: Font.DemiBold
                                text: rowDelegate.modelData.label
                            }
                            Text {
                                Layout.fillWidth: true
                                color: rowDelegate.ringing ? Globals.accent : Globals.theme.muted
                                elide: Text.ElideRight
                                font.family: Globals.theme.fontFamily
                                font.pixelSize: Globals.fonts.caption
                                text: rowDelegate.ringing ? "Done" : rowDelegate.modelData.kind === "alarm" ? "Alarm" : "Timer"
                            }
                        }
                        Text {
                            color: Globals.theme.foreground
                            font.family: Globals.theme.fontFamily
                            font.features: {
                                "tnum": 1
                            }
                            font.pixelSize: Globals.fonts.body
                            font.weight: Font.DemiBold
                            text: rowDelegate.remainingText
                            visible: !rowDelegate.ringing
                        }
                        // One way to stop a ringing timer: the Stop pill. The
                        // cross belongs to running timers (cancel) only.
                        Widgets.PillButton {
                            highlighted: true
                            text: "Stop"
                            visible: rowDelegate.ringing

                            onClicked: Services.Timers.dismiss(rowDelegate.modelData.id)
                        }
                        Widgets.PillButton {
                            text: "Snooze 5m"
                            visible: rowDelegate.ringing

                            onClicked: Services.Timers.snooze(rowDelegate.modelData.id, Services.Timers.snoozeMs)
                        }
                        PWidgets.IconButton {
                            icon: rowDelegate.paused ? "play" : "pause"
                            size: 28
                            tooltip: rowDelegate.paused ? "Resume" : "Pause"
                            visible: !rowDelegate.ringing

                            onClicked: rowDelegate.paused ? Services.Timers.resume(rowDelegate.modelData.id) : Services.Timers.pause(rowDelegate.modelData.id)
                        }
                        PWidgets.IconButton {
                            danger: true
                            icon: "cross"
                            size: 28
                            tooltip: "Cancel"
                            visible: !rowDelegate.ringing

                            onClicked: Services.Timers.cancel(rowDelegate.modelData.id)
                        }
                    }
                }
                // Selection marker, same language as the search result rows.
                Rectangle {
                    anchors.left: parent.left
                    anchors.leftMargin: Globals.space2
                    anchors.verticalCenter: parent.verticalCenter
                    color: Globals.accent
                    height: 20
                    radius: 1
                    visible: root.selected === rowDelegate.index
                    width: 2
                }
            }
        }
        Item {
            Layout.fillHeight: true
            Layout.fillWidth: true
            visible: root.rows.length === 0

            PWidgets.EmptyState {
                anchors.centerIn: parent
                caption: "25m · 90s · 1h30 · 7:30 (7m30s) · 7:30:30 (7h30m30s). Prefix with \"alarm\" for a clock time: alarm 7:30."
                icon: "timer"
                title: "No timers"
            }
        }
    }
}
