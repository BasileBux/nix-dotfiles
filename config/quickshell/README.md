# Quickshell config

This is my personal Quickshell configuration. It is integrated with my NixOS configuration
and home-manager. However, it can be used independently of nix or any other package manager.

## Architecture

Everything lives in a single command palette (`palette/Palette.qml`): a blurred,
center-screen layer surface with a search bar on top and one view loaded at a time
(`palette/views/`). The Home view is a bento dashboard (clock, battery, volume,
notifications, bluetooth, network, workspaces); every tile opens its own view.

Search prefixes route the query: bare text searches widgets/commands, `:` apps,
`?` web, `!` shell commands. `Esc` backs out, `Ctrl+letter` on Home
opens the matching panel.

Bare text also searches every system action the Hyprland keybinds reach:
lock/logout/reboot/shutdown, media transport, volume, panel brightness and
keyboard backlight, screenshots (copied to the clipboard, like Super+S), app
launchers, the special workspaces, Do Not Disturb, Wi-Fi, Bluetooth, Tailscale
(including Taildrop receive), PiP follow, the Helium HDR opt-in, notification
dismissal and the power profiles. Brightness entries only exist on hosts that
declare `my.hyprland.brightness` (rendered into `MachineOverrides.qml`), so the
palette drives the same devices as the XF86 keys.

Three typed inputs add an action on top of the matches:

| typed | result |
|---|---|
| `25m pizza` | create a timer or alarm (see below) |
| `vol 40`, `volume +5` | set the output volume (absolute, or relative with `+`/`-`) |
| `kamina`, `ssh kam`, `remote kam` | SSH into the fleet host, tmux session attached |

Global shortcuts: `quickshell:palette` (toggle), `quickshell:lock` (Power view),
`quickshell:remote`, `quickshell:timers`, `quickshell:volume-up/down/mute`,
`quickshell:pip-follow`, `quickshell:helium-hdr`. Extra direct menus:
`quickshell ipc call palette openView <id>`.
The Remote view lists the fleet (hosts defined in `modules/quickshell.mod.nix`,
rendered into `MachineOverrides.qml`): online status from tailscale peers
(ssh probe for hosts outside the tailnet), and tmux-only sessions per host
(default session `main`, attach-or-create). Hosts with `tmux = false`
(buxtorf-synology) open a plain `kitten ssh` session in the regular kitty
config instead.
Hyprland blurs the palette via a `hl.layer_rule` matching the
`quickshell:palette` layer namespace.

Notification toasts still appear top-right on their own; the persistent
notification center is a palette view.

### Desktop toggles

Two toggles are stateful, so they live in `services/HyprActions.qml` rather than
in the Hyprland config: the Hyprland keybinds (Super+Alt+P, Super+Alt+H) forward
to the `quickshell:pip-follow` / `quickshell:helium-hdr` global shortcuts, which
means the keybind and the palette entry flip the same state. PiP follow moves
the picture-in-picture window onto whichever regular workspace becomes active;
the HDR opt-in reads the focused window's tags with `hyprctl -j activewindow`
and flips the `hdr-enabled` tag, so the tag stays the single source of truth.
Both report the result through a notification.

The volume entries reuse the `quickshell:volume-*` global shortcuts, so changing
the volume from the palette raises the same OSD as the media keys.

### Timers and alarms

The Timers view (Super+Alt+T, or `Ctrl+M` on Home) creates countdowns and
one-shot alarms. The palette search field is the input. A countdown is the
default; only the leading keyword makes an alarm, the time format never
decides:

| typed | result |
|---|---|
| `25m`, `25` | 25 minutes |
| `90s` | 1m30s |
| `1h30`, `7h30` | 1h30m / 7h30m (`h`/`m`/`s` suffixes, or `1h 30m`) |
| `7:8`, `7:30` | 7m08s, 7m30s (stopwatch reading: M:S) |
| `7:30:30` | 7h30m30s (H:M:S) |
| `25m pizza` | 25 minutes, labeled "pizza" |
| `alarm 7:30`, `alarm 7h30`, `alarm 7` | alarm at 07:30 / 07:00, next occurrence |
| `alarm 25m`, `alarm in 1h30` | alarm 25 minutes / 90 minutes from now |

Nothing plays a sound. A finished timer colours the screen edges with the
accent periwinkle (`widgets/EdgeVignette.qml`, the same glow the low-battery
vignette uses, with a knocks-then-breath rhythm instead of a heartbeat) and
posts a silent notification that never expires; clicking it opens the view,
where the ringing timer has Stop and Snooze 5m. It rings until dismissed.

`quickshell ipc call timers list` (or `start 1500`, `startNamed 1500 Pizza`,
`alarm 7 30`, `pause`/`resume`/`extend`/`cancel`/`snooze`/`dismiss` with an id)
drives the same service from a shell.

## Credits

This configuration was made from scratch but highliy inspired by the [celestia-shell](https://github.com/caelestia-dots/shell)
configuration. I used the latter as a reference to learn quickshell and some more
obscure ways to use it.

A lot of the icons used in this configuration come from https://www.svgrepo.com/collection/framework7-line-icons/

### Wallpapers

This repo also contains some wallpapers I took from various sources which I will
credit here (I am missing some, if you know the source of a wallpaper, please let
me know):

- aqua-eterna.png: [Helvatten](https://x.com/helvatten)
- commandprompt.png: [Sci](https://x.com/scidsgn)
- astralinsang.jpg: [astralinsang](https://x.com/astralinsang)
- antidote.png: [ntt](https://x.com/ntt__art)
- neotoxin.png: [ntt](https://x.com/ntt__art)
- taka-zero.png: [TAKADA](https://x.com/takada_dot)
- Xxd1mensionxX.png: [Xxd1mensionxX](https://x.com/Xxd1mensionxX)
- submerged.png: [nitzu](https://x.com/nitzukai)
- copland-os.png: [KANPEKI](https://www.newgrounds.com/art/view/kanpeki/copland-os-tachibana-wallpaper-neo-y2k-remake)
- shooting-star.png: [Ibon](https://x.com/birdfrogdraws)
- megalinee.png: unknown
- game-anime-forest.jpg: unknown
- meet-in-the-stars.jpeg: unknown
- rodeur-bleu-upscaled-4x.jpg: unknown
- rodeur-rouge-upscaled-4x.jpg: unknown
- snowy-mountain.jpeg: unknown

I got some of these from: [Desktop generation](https://x.com/dsktpGeneration/status/1838629270349815861)

- `./sounds/fancy-select.wav`: UIEnter/Advance by mrickey13 -- https://freesound.org/s/515627/ -- License: Creative Commons 0
- `./sounds/cute-confirm.wav`: sfx_rpg_ui_confirm by MATUSTRM -- https://freesound.org/s/848974/ -- License: Creative Commons 0
- `./sounds/starry-confirm.wav`: UI Confirmation Alert, C1.wav by InspectorJ -- https://freesound.org/s/403016/ -- License: Attribution 4.0
- `./sounds/startup.wav`: UI Startup Chime by mikiko850 -- https://freesound.org/s/857700/ -- License: Attribution 4.0
- `./sounds/low-robotic-wave.ogg`: Enter Button - Low Robotic by steaq -- https://freesound.org/s/442161/ -- License: Creative Commons 0
- https://mixkit.co/free-sound-effects/interface/
