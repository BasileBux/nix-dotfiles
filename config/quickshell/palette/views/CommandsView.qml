import Quickshell
import Quickshell.Bluetooth
import Quickshell.Hyprland
import Quickshell.Io
import QtQuick
import "../widgets" as PWidgets
import "../../services" as Services
import "../.."

// Default search: palette views + quick actions. Shown when the query has no prefix.
Item {
    id: root

    // Everything the Hyprland config reaches with a keybind, in one searchable
    // list. Entries are matched on title + keywords; typing a time, `vol <n>`
    // or a host name adds a dynamic action on top (see quickActions()).
    readonly property var actions: {
        const list = [
            {
                title: "Lock screen",
                icon: "lock",
                keywords: "lock screen session sleep",
                exec: () => {
                    if (PaletteState.lockRef)
                        PaletteState.lockRef.locked = true;
                    Globals.playSound(Globals.sounds.lock);
                    PaletteState.close();
                }
            },
            {
                title: "Log out",
                icon: "logout",
                keywords: "logout session exit leave",
                exec: () => {
                    Quickshell.execDetached({
                        command: ["loginctl", "terminate-user", Quickshell.env("USER")]
                    });
                    PaletteState.close();
                }
            },
            {
                title: "Reboot",
                icon: "reboot",
                keywords: "reboot restart system",
                exec: () => {
                    Quickshell.execDetached({
                        command: ["systemctl", "reboot"]
                    });
                    PaletteState.close();
                }
            },
            {
                title: "Shut down",
                icon: "shutdown",
                keywords: "shutdown poweroff power off halt",
                exec: () => {
                    Quickshell.execDetached({
                        command: ["systemctl", "poweroff"]
                    });
                    PaletteState.close();
                }
            },
            {
                title: "Play or pause",
                icon: "play",
                caption: "Player",
                keywords: "play pause music media player resume",
                exec: () => {
                    Services.Mpris.togglePlay();
                    PaletteState.close();
                }
            },
            {
                title: "Next track",
                icon: "next",
                caption: "Player",
                keywords: "next track skip music media player",
                exec: () => {
                    Services.Mpris.next();
                    PaletteState.close();
                }
            },
            {
                title: "Previous track",
                icon: "previous",
                caption: "Player",
                keywords: "previous back track music media player",
                exec: () => {
                    Services.Mpris.previous();
                    PaletteState.close();
                }
            },
            {
                title: "Volume up",
                icon: "speaker",
                caption: "Output",
                keywords: "volume up louder sound audio raise",
                exec: () => {
                    root.triggerGlobal("quickshell:volume-up");
                    PaletteState.close();
                }
            },
            {
                title: "Volume down",
                icon: "speaker",
                caption: "Output",
                keywords: "volume down quieter sound audio lower",
                exec: () => {
                    root.triggerGlobal("quickshell:volume-down");
                    PaletteState.close();
                }
            },
            {
                title: "Mute audio",
                icon: "muted",
                keywords: "mute volume sound audio",
                exec: () => {
                    root.triggerGlobal("quickshell:volume-mute");
                    PaletteState.close();
                }
            },
            {
                title: "Screenshot the full screen",
                icon: "camera",
                caption: "Copy to clipboard",
                keywords: "screenshot capture grab screen full copy clipboard grim",
                exec: () => {
                    PaletteState.close();
                    Quickshell.execDetached({
                        command: ["sh", "-c", "grim - | wl-copy"]
                    });
                }
            },
            {
                title: "Screenshot a region",
                icon: "camera",
                caption: "Copy to clipboard",
                keywords: "screenshot capture grab region area select slurp copy clipboard",
                exec: () => {
                    PaletteState.close();
                    Quickshell.execDetached({
                        command: ["sh", "-c", 'grim -g "$(slurp -d)" - | wl-copy']
                    });
                }
            },
            {
                title: "Open terminal",
                icon: "terminal",
                caption: Globals.terminal,
                keywords: "terminal shell kitty console",
                exec: () => {
                    Quickshell.execDetached({
                        command: [Globals.terminal]
                    });
                    PaletteState.close();
                }
            },
            {
                title: "Open browser",
                icon: "globe",
                caption: Globals.browser,
                keywords: "browser web internet navigate",
                exec: () => {
                    Quickshell.execDetached({
                        command: [Globals.browser]
                    });
                    PaletteState.close();
                }
            },
            {
                title: "Open files",
                icon: "drive",
                caption: "nemo",
                keywords: "files file manager explorer nemo folder",
                exec: () => {
                    Quickshell.execDetached({
                        command: ["nemo"]
                    });
                    PaletteState.close();
                }
            },
            {
                title: "Open today's note",
                icon: "calendar",
                caption: "nvim, floating",
                keywords: "notes daily journal markdown nvim today",
                exec: () => root.openDailyNote()
            },
            {
                title: "Toggle Do Not Disturb",
                icon: "moon",
                keywords: "dnd do not disturb notifications silent",
                exec: () => {
                    Services.Notifications.doNotDisturb = !Services.Notifications.doNotDisturb;
                    PaletteState.close();
                }
            },
            {
                title: "Dismiss all notifications",
                icon: "xmarked-list",
                keywords: "notifications dismiss clear close all alerts center",
                exec: () => {
                    Services.Notifications.dismissAll();
                    PaletteState.close();
                }
            },
            {
                title: "Toggle Wi-Fi",
                icon: "wifi-on",
                keywords: "wifi wi-fi wireless toggle network",
                exec: () => {
                    Services.Network.toggleWifi();
                    PaletteState.close();
                }
            },
            {
                title: "Toggle Bluetooth",
                icon: "bluetooth",
                keywords: "bluetooth toggle wireless devices headset",
                exec: () => root.toggleBluetooth()
            },
            {
                title: "Toggle Tailscale",
                icon: "tailscale",
                caption: "VPN",
                keywords: "tailscale vpn tailnet wireguard connect disconnect",
                exec: () => {
                    Services.Tailscale.toggle();
                    PaletteState.close();
                }
            },
            {
                title: "Receive Tailscale files",
                icon: "drive",
                caption: "Taildrop",
                keywords: "tailscale taildrop receive files inbox download transfer",
                exec: () => root.receiveTaildrop()
            },
            {
                title: "Toggle PiP follow",
                icon: "computer",
                caption: "Picture-in-picture follows the active workspace",
                keywords: "pip picture in picture follow window workspace video",
                exec: () => {
                    Services.HyprActions.togglePipFollow();
                    PaletteState.close();
                }
            },
            {
                title: "Toggle Helium HDR",
                icon: "bolt",
                caption: "Focused Helium window",
                keywords: "hdr helium display color fullscreen brightness",
                exec: () => {
                    Services.HyprActions.toggleHeliumHdr();
                    PaletteState.close();
                }
            },
            {
                title: "Power profile: Eco",
                icon: "leaf",
                keywords: "power profile eco quiet battery saver",
                exec: () => root.setProfile(Machines.current.ecoCommand)
            },
            {
                title: "Power profile: Balanced",
                icon: "balance",
                keywords: "power profile balanced",
                exec: () => root.setProfile(Machines.current.balancedCommand)
            },
            {
                title: "Power profile: Performance",
                icon: "rocket",
                keywords: "power profile performance boost",
                exec: () => root.setProfile(Machines.current.performanceCommand)
            },
            {
                title: "Web search",
                icon: "globe",
                keywords: "web search browser internet duckduckgo",
                exec: () => PaletteState.setQuery("?")
            },
            {
                title: "Shell command",
                icon: "terminal",
                keywords: "shell command run execute terminal",
                exec: () => PaletteState.setQuery("!")
            }
        ];

        // Brightness actions only exist on hosts that declare the devices.
        if (Services.Hardware.hasBrightness) {
            list.push({
                title: "Brightness up",
                icon: "brightness",
                caption: "Panel",
                keywords: "brightness up brighter screen panel display",
                exec: () => Services.Hardware.brightnessUp()
            });
            list.push({
                title: "Brightness down",
                icon: "brightness",
                caption: "Panel",
                keywords: "brightness down dim darker screen panel display",
                exec: () => Services.Hardware.brightnessDown()
            });
        }
        if (Services.Hardware.hasBacklight) {
            list.push({
                title: "Keyboard backlight up",
                icon: "keyboard",
                caption: "Keyboard",
                keywords: "keyboard backlight up brighter keys",
                exec: () => Services.Hardware.backlightUp()
            });
            list.push({
                title: "Keyboard backlight down",
                icon: "keyboard",
                caption: "Keyboard",
                keywords: "keyboard backlight down dim keys",
                exec: () => Services.Hardware.backlightDown()
            });
        }
        for (let i = 0; i < root.specialWorkspaces.length; ++i) {
            const ws = root.specialWorkspaces[i];
            list.push({
                title: "Toggle special workspace: " + ws.name,
                icon: ws.icon,
                caption: "Special workspace",
                keywords: "special workspace toggle " + ws.keywords,
                exec: () => root.toggleSpecialWorkspace(ws.name)
            });
        }
        return list;
    }

    // Search keys precomputed once: rebuild() then only scores + sorts.
    readonly property var base: {
        const views = PaletteState.views.map(v => ({
                    kind: "view",
                    id: v.id,
                    title: v.title,
                    icon: v.icon,
                    name: v.title.toLowerCase(),
                    words: v.keywords.toLowerCase().split(" ").filter(w => w.length > 0)
                }));
        const actions = root.actions.map(a => ({
                    kind: "action",
                    exec: a.exec,
                    title: a.title,
                    icon: a.icon,
                    caption: a.caption,
                    name: a.title.toLowerCase(),
                    words: a.keywords.toLowerCase().split(" ").filter(w => w.length > 0)
                }));
        return views.concat(actions);
    }
    property var entries: []
    // Special workspaces declared in the Hyprland config (Super + key toggles
    // them there); the palette offers the same toggles.
    readonly property var specialWorkspaces: [
        {
            name: "calcpopup",
            icon: "terminal",
            keywords: "calculator qalc calc"
        },
        {
            name: "scratch",
            icon: "xmarked-list",
            keywords: "scratch notes markdown"
        },
        {
            name: "quick-ai",
            icon: "computer",
            keywords: "ai assistant pi quick"
        },
        {
            name: "todo",
            icon: "xmarked-list",
            keywords: "todo task list"
        },
        {
            name: "notes",
            icon: "xmarked-list",
            keywords: "org notes refile journal"
        },
        {
            name: "junk_1",
            icon: "drive",
            keywords: "junk scratchpad temporary"
        },
        {
            name: "junk_2",
            icon: "drive",
            keywords: "junk scratchpad temporary"
        }
    ]

    function activate(index) {
        const entry = root.entries[index];
        if (!entry)
            return;
        if (entry.kind === "view")
            PaletteState.navigate(entry.id);
        else
            entry.exec();
    }
    function handleKey(event) {
        list.handleKey(event);
    }
    // Typed inputs that become the top action, like quickTimer(): each returns
    // null or an entry, so nothing is added when the query doesn't match.
    function quickActions() {
        return [root.quickTimer(), root.quickVolume(), root.quickRemote()].filter(e => e !== null);
    }
    // "kamina", "ssh kamina", "remote kam" -> open the same tmux session the
    // Remote view opens.
    function quickRemote() {
        let query = PaletteState.searchText.toLowerCase();
        const prefixes = ["ssh ", "remote "];
        for (let i = 0; i < prefixes.length; ++i) {
            if (query.startsWith(prefixes[i])) {
                query = query.substring(prefixes[i].length).trim();
                break;
            }
        }
        if (query.length < 2)
            return null;
        const hosts = Services.RemoteHosts.hosts;
        const host = hosts.find(h => h.name === query) ?? hosts.find(h => h.name.startsWith(query));
        if (!host)
            return null;
        return {
            caption: "Remote",
            exec: () => {
                Services.RemoteHosts.connect(host, Services.RemoteHosts.defaultSessionOf(host));
                PaletteState.close();
            },
            icon: "remote",
            kind: "action",
            title: "SSH to " + host.name
        };
    }
    // "25m", "7:30" (7m30s), "alarm 7:30" typed as the query becomes the top
    // action, so creating a timer is Super+D, 25m, Enter. Same grammar as the
    // timers view; services/Timers.qml owns it.
    function quickTimer() {
        const parsed = Services.Timers.parseInput(PaletteState.searchText);
        if (!parsed)
            return null;
        let what;
        if (parsed.kind !== "alarm") {
            what = Services.Timers.formatMs(parsed.ms) + " timer";
        } else if (parsed.ms !== undefined) {
            what = "alarm in " + Services.Timers.formatMs(parsed.ms);
        } else {
            const now = new Date();
            const at = new Date();
            at.setHours(parsed.hour, parsed.minute, parsed.second, 0);
            if (at.getTime() <= now.getTime())
                at.setDate(at.getDate() + 1);
            what = Qt.formatDateTime(at, "HH:mm") + " alarm" + (at.getDate() !== now.getDate() ? " tomorrow" : "");
        }
        return {
            caption: parsed.kind === "alarm" ? "Alarm" : "Timer",
            exec: () => {
                Services.Timers.create(parsed);
                PaletteState.close();
            },
            icon: "timer",
            kind: "action",
            title: "Start " + what + (parsed.label !== "" ? " · " + parsed.label : "")
        };
    }
    // "vol 40" sets the output volume, "vol +5" / "vol -5" step it. A bare
    // number stays a timer, so the keyword is required.
    function quickVolume() {
        const match = /^(?:vol|volume)\s+([+-]?\d{1,3})\s*%?$/.exec(PaletteState.searchText.toLowerCase());
        if (!match)
            return null;
        const step = parseInt(match[1], 10);
        const relative = match[1].startsWith("+") || match[1].startsWith("-");
        // Audio.volume is NaN until the sink appears.
        const current = isNaN(Services.Audio.volume) ? 0 : Services.Audio.volume;
        const volume = Math.max(0, Math.min(1, relative ? current + step / 100 : step / 100));
        return {
            caption: "Output",
            exec: () => {
                Services.Audio.setVolume(volume);
                PaletteState.close();
            },
            icon: "speaker",
            kind: "action",
            title: "Set the output volume to " + Globals.percent(volume)
        };
    }
    function rebuild() {
        const s = PaletteState.searchText.toLowerCase();
        const matches = root.base.map(e => ({
                    e: e,
                    score: PaletteState.getPreparedScore(e.name, e.words, s)
                })).filter(x => x.score > 0).sort((a, b) => b.score - a.score || a.e.title.localeCompare(b.e.title)).map(x => x.e);
        root.entries = root.quickActions().concat(matches);
    }
    function receiveTaildrop() {
        PaletteState.close();
        Services.Tailscale.receiveFiles(Services.Tailscale.downloadDir, output => {
            Quickshell.execDetached(["notify-send", "-a", "Quickshell", "Taildrop", output.length > 0 ? output : "Inbox empty"]);
        });
    }
    function setProfile(command) {
        profileProc.command = command;
        profileProc.running = true;
        PaletteState.close();
    }
    function toggleBluetooth() {
        const adapter = Bluetooth.defaultAdapter;
        if (adapter) {
            // Same trio the Bluetooth view sets, so a re-enabled radio comes
            // back scan-ready instead of silently idle.
            const enabled = !adapter.enabled;
            adapter.enabled = enabled;
            adapter.pairable = enabled;
            adapter.discovering = enabled;
        }
        PaletteState.close();
    }
    function toggleSpecialWorkspace(name) {
        Hyprland.dispatch(`hl.dsp.workspace.toggle_special("${name}")`);
        PaletteState.close();
    }
    // The volume keys go through a Hyprland global shortcut that also raises the
    // volume OSD, so the palette entry triggers the same shortcut instead of
    // touching the sink directly: identical behaviour, including the feedback.
    function triggerGlobal(name) {
        Hyprland.dispatch(`hl.dsp.global("${name}")`);
    }
    // The Hyprland bind floats this window through an exec rule, so mirror that
    // instead of letting dwindle tile it.
    function openDailyNote() {
        PaletteState.close();
        const stamp = Qt.formatDateTime(new Date(), "dd-MMM-yyyy");
        Hyprland.dispatch(`hl.dsp.exec_cmd("kitty -e sh nvim ~/tmp/notes/daily-${stamp}.md", {float = true})`);
    }

    Component.onCompleted: rebuild()

    Connections {
        function onSearchTextChanged() {
            root.rebuild();
        }

        target: PaletteState
    }
    // The device list backing the brightness actions arrives with
    // MachineOverrides, i.e. after the first rebuild.
    Connections {
        function onBaseChanged() {
            root.rebuild();
        }

        target: root
    }
    Process {
        id: profileProc

        running: false
    }
    PWidgets.Surface {
        anchors.fill: parent

        PWidgets.ResultList {
            id: list

            anchors.fill: parent
            emptyCaption: "Try : for apps, ? for the web, ! for the shell"
            emptyIcon: "search"
            emptyTitle: "No matching widgets"
            // ResultList drops non-primitive roles (exec, id, ...); the row only
            // shows title/icon/caption.
            entries: root.entries.map(e => ({
                        title: e.title,
                        icon: e.icon,
                        caption: e.caption || (e.kind === "view" ? "Panel" : "Action")
                    }))

            delegate: PWidgets.Row {
                caption: model.caption
                icon: model.icon
                selected: ListView.view.hovered === index
                title: model.title

                onClicked: ListView.view.activated(index)
                onHover: ListView.view.hovered = index
            }

            onActivated: index => root.activate(index)
        }
    }
}
