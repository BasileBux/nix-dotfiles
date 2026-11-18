pragma Singleton

import Quickshell
import QtQuick
import ".."

// Panel brightness and keyboard backlight. The device names come from
// MachineOverrides.qml (my.hyprland.brightness), i.e. the same devices the
// XF86 keybinds drive, and the steps match those keybinds exactly.
Singleton {
    readonly property string monitorDevice: Machines.current.brightnessMonitor || ""
    readonly property string keyboardDevice: Machines.current.brightnessKeyboard || ""
    readonly property bool hasBacklight: keyboardDevice !== ""
    readonly property bool hasBrightness: monitorDevice !== ""

    function backlightDown(): void {
        setBacklight(false);
    }
    function backlightUp(): void {
        setBacklight(true);
    }
    function brightnessDown(): void {
        setBrightness(false);
    }
    function brightnessUp(): void {
        setBrightness(true);
    }
    function setBacklight(up: bool): void {
        if (!hasBacklight)
            return;
        // Backlights report a handful of steps, not percentages.
        Quickshell.execDetached({
            command: ["brightnessctl", "-d", keyboardDevice, "set", up ? "+1" : "1-"]
        });
    }
    function setBrightness(up: bool): void {
        if (!hasBrightness)
            return;
        Quickshell.execDetached({
            command: ["brightnessctl", "-d", monitorDevice, "set", up ? "+10%" : "10%-"]
        });
    }
}
