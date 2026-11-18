pragma Singleton

import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import QtQuick

// Desktop toggles whose state has to live in the shell: PiP follow keeps the
// picture-in-picture window on whichever workspace becomes active, and the
// Helium HDR opt-in flips a Hyprland window tag. The Hyprland config binds both
// through the quickshell:pip-follow / quickshell:helium-hdr global shortcuts,
// so the keybinds and the palette act on the same state.
Singleton {
    id: root

    property bool pipFollow: false
    // Window titles browsers give to a picture-in-picture surface. The
    // pip-float window rule in the Hyprland config matches the same pair.
    readonly property var pipTitles: ["Picture in picture", "Picture-in-Picture"]

    function notify(summary: string, body: string): void {
        Quickshell.execDetached(["notify-send", "-a", "Quickshell", "-t", "4000", summary, body]);
    }
    function movePip(): void {
        if (!root.pipFollow)
            return;
        const workspace = Hyprland.focusedWorkspace;
        // Special workspaces float above the regular one: never a home for the
        // PiP window.
        if (!workspace || workspace.name.startsWith("special:"))
            return;
        const pip = root.pipWindow();
        if (!pip || !pip.workspace || pip.workspace.id === workspace.id)
            return;
        Hyprland.dispatch(`hl.dsp.window.move({window = "address:0x${pip.address}", workspace = ${workspace.id}, follow = false})`);
    }
    function pipWindow() {
        const toplevels = Hyprland.toplevels.values;
        for (let i = 0; i < toplevels.length; ++i) {
            if (root.pipTitles.includes(toplevels[i].title))
                return toplevels[i];
        }
        return null;
    }
    function toggleHeliumHdr(): void {
        hdrProcess.running = true;
    }
    function togglePipFollow(): void {
        root.pipFollow = !root.pipFollow;
        if (root.pipFollow)
            root.movePip();
        root.notify("PiP follow", root.pipFollow ? "on" : "off");
    }

    // Hyprland's tags are the authoritative HDR state, so read the focused
    // window back before flipping it.
    function applyToplevel(text: string): void {
        let window = null;
        try {
            window = JSON.parse(text);
        } catch (e) {
            // Nothing focused: hyprctl prints an empty object or nothing.
        }
        if (!window || window.class !== "helium") {
            root.notify("HDR", "Focus a Helium window first.");
            return;
        }
        const enabled = (window.tags ?? []).includes("hdr-enabled");
        Hyprland.dispatch(`hl.dsp.window.tag({tag = "${enabled ? "-" : "+"}hdr-enabled"})`);
        root.notify("HDR", enabled ? "Helium HDR: off" : "Helium HDR: allowed. Re-enter fullscreen to apply.");
    }

    Connections {
        function onFocusedWorkspaceChanged(): void {
            root.movePip();
        }

        target: Hyprland
    }
    Process {
        id: hdrProcess

        command: ["hyprctl", "-j", "activewindow"]

        stdout: StdioCollector {
            onStreamFinished: root.applyToplevel(this.text)
        }
    }
}
