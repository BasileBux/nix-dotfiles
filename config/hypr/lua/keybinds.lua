local terminal = "kitty"
local input = require("lua.input")
local config = require("config")
local settings = require("lua.settings")

local mainMod = config.mainMod
local file_explorer = settings.file_explorer

local toggle_file_explorer = function()
	local wins = hl.get_windows({ class = file_explorer.class })
	local active = hl.get_active_window()

	if #wins == 0 then
		hl.exec_cmd(file_explorer.cmd)
		return
	end

	local win = wins[1]

	if active ~= nil and active.address == win.address then
		hl.dispatch(hl.dsp.window.move({
			window = win,
			workspace = "special:shadowrealm",
			follow = false,
		}))
		return
	end

	local ws = hl.get_active_workspace()

	if ws ~= nil then
		hl.dispatch(hl.dsp.window.move({
			window = win,
			workspace = ws,
			follow = false,
		}))
	end

	hl.dispatch(hl.dsp.focus({ window = win }))
end

local close_win = function()
	local active = hl.get_active_window()

	if active ~= nil and active.class == file_explorer.class then
		toggle_file_explorer()
	else
		hl.dispatch(hl.dsp.window.close())
	end
end

-- ----------------
-- PIP FOLLOW
-- ----------------
-- Move the PiP window to whatever regular workspace is active, so it follows
-- you around. Never moves it onto special workspaces. Off by default; toggled
-- with a keybind (resets to off on every config reload).

local on_workspace_active = function(ws)
	if ws == nil or ws.special then
		return
	end

	local pips = hl.get_windows({ title = "Picture in picture", mapped = true }) -- helium
	if #pips == 0 then
		pips = hl.get_windows({ title = "Picture-in-Picture", mapped = true }) -- chrome/firefox
	end
	if #pips == 0 then
		return
	end

	local pip = pips[1]
	if pip.workspace ~= nil and pip.workspace.name == ws.name then
		return
	end

	hl.dispatch(hl.dsp.window.move({ window = pip, workspace = ws, follow = false }))
end

local pip_follow_sub = nil

local toggle_pip_follow = function()
	if pip_follow_sub ~= nil and pip_follow_sub:is_active() then
		pip_follow_sub:remove()
		pip_follow_sub = nil
		hl.notification.create({ text = "PiP follow: off", timeout = 1500 })
	else
		pip_follow_sub = hl.on("workspace.active", on_workspace_active)
		on_workspace_active(hl.get_active_workspace())
		hl.notification.create({ text = "PiP follow: on", timeout = 1500 })
	end
end

hl.bind(mainMod .. " + ALT + P", toggle_pip_follow)

-- Global shortcuts
hl.bind(mainMod .. " + ALT + L", hl.dsp.global("quickshell:lock"))
hl.bind(mainMod .. " + D", hl.dsp.global("quickshell:palette"))
hl.bind(mainMod .. " + SHIFT + R", hl.dsp.global("quickshell:remote"))
hl.bind(mainMod .. " + ALT + T", hl.dsp.global("quickshell:timers"))
-- Quick timer from a shell instead of the UI:
-- hl.bind(mainMod .. " + ALT + SHIFT + T", hl.dsp.exec_cmd("quickshell ipc call timers start 1500"))
-- Direct palette menus without a dedicated global shortcut, example:
-- hl.bind(mainMod .. " + ALT + U", hl.dsp.exec_cmd("quickshell ipc call palette openView battery"))

-- Media controls
hl.bind(mainMod .. " + SPACE", hl.dsp.exec_cmd("playerctl play-pause"))
hl.bind(mainMod .. " + X", hl.dsp.exec_cmd("playerctl previous"))
hl.bind(mainMod .. " + C", hl.dsp.exec_cmd("playerctl next"))

-- Screenshots
hl.bind(mainMod .. " + S", hl.dsp.exec_cmd("grim - | wl-copy"))
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.exec_cmd([[grim -g "$(slurp -d)" - | wl-copy]]))

-- Apps
hl.bind(mainMod .. " + T", hl.dsp.exec_cmd(terminal))
hl.bind(mainMod .. " + Q", close_win)
hl.bind(mainMod .. " + ALT + N", hl.dsp.exec_cmd(settings.browser))
hl.bind(mainMod .. " + E", toggle_file_explorer)
hl.bind(
	mainMod .. " + ALT + D",
	hl.dsp.exec_cmd(terminal .. " -e sh nvim ~/tmp/notes/daily-$(date +%d-%b-%Y).md", { float = true })
)
hl.bind(mainMod .. " + ALT + G", input.swap_lalt_lwin)

-- Special workspaces
local special_workspaces = {
	{ key = "semicolon", name = "calcpopup" },
	{ key = "apostrophe", name = "scratch" },
	{ key = "Return", name = "quick-ai" },
	{ key = "slash", name = "todo" },
	{ key = "period", name = "junk_1" },
	{ key = "comma", name = "junk_2" },
}
for _, ws in ipairs(special_workspaces) do
	hl.bind(mainMod .. " + " .. ws.key, hl.dsp.workspace.toggle_special(ws.name))
	hl.bind(mainMod .. " + CTRL + " .. ws.key, hl.dsp.window.move({ workspace = "special:" .. ws.name, silent = true }))
end

-- HDR opt-in lasts for this Helium window; re-enter fullscreen to refresh color feedback.
hl.bind(mainMod .. " + ALT + H", function()
	local win = hl.get_active_window()
	if win == nil or win.class ~= "helium" then
		return
	end

	local enabled = false
	for _, tag in ipairs(win.tags) do
		if tag == "hdr-enabled" then
			enabled = true
			break
		end
	end

	hl.dispatch(hl.dsp.window.tag({ window = win, tag = enabled and "-hdr-enabled" or "+hdr-enabled" }))
	hl.notification.create({
		text = (enabled and "Helium HDR: off" or "Helium HDR: allowed") .. ". Re-enter fullscreen to apply.",
		timeout = 4000,
	})
end)

-- Window management
hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen())
hl.bind(mainMod .. " + SHIFT + F", hl.dsp.window.float({ action = "toggle" }))
hl.bind(mainMod .. " + Z", hl.dsp.layout("togglesplit"))

-- Focus movement
hl.bind(mainMod .. " + left", hl.dsp.focus({ direction = "l" }))
hl.bind(mainMod .. " + right", hl.dsp.focus({ direction = "r" }))
hl.bind(mainMod .. " + up", hl.dsp.focus({ direction = "u" }))
hl.bind(mainMod .. " + down", hl.dsp.focus({ direction = "d" }))
hl.bind(mainMod .. " + SHIFT + H", hl.dsp.focus({ direction = "l" }))
hl.bind(mainMod .. " + SHIFT + L", hl.dsp.focus({ direction = "r" }))
hl.bind(mainMod .. " + SHIFT + K", hl.dsp.focus({ direction = "u" }))
hl.bind(mainMod .. " + SHIFT + J", hl.dsp.focus({ direction = "d" }))

-- Workspace switching
hl.bind(mainMod .. " + H", hl.dsp.focus({ workspace = "e-1" }))
hl.bind(mainMod .. " + L", hl.dsp.focus({ workspace = "e+1" }))

for i = 1, 10 do
	local key = i % 10
	hl.bind(mainMod .. " + " .. key, hl.dsp.focus({ workspace = i }))
	hl.bind(mainMod .. " + CTRL + " .. key, hl.dsp.window.move({ workspace = i }))
end

hl.bind(mainMod .. " + U", hl.dsp.focus({ workspace = 1 }))
hl.bind(mainMod .. " + I", hl.dsp.focus({ workspace = 2 }))
hl.bind(mainMod .. " + O", hl.dsp.focus({ workspace = 3 }))
hl.bind(mainMod .. " + P", hl.dsp.focus({ workspace = 4 }))

hl.bind(mainMod .. " + CTRL + U", hl.dsp.focus({ workspace = 1 }))
hl.bind(mainMod .. " + CTRL + I", hl.dsp.focus({ workspace = 2 }))
hl.bind(mainMod .. " + CTRL + O", hl.dsp.focus({ workspace = 3 }))
hl.bind(mainMod .. " + CTRL + P", hl.dsp.focus({ workspace = 4 }))

-- Move window by direction
hl.bind(mainMod .. " + CTRL + left", hl.dsp.window.move({ direction = "l" }))
hl.bind(mainMod .. " + CTRL + right", hl.dsp.window.move({ direction = "r" }))
hl.bind(mainMod .. " + CTRL + up", hl.dsp.window.move({ direction = "u" }))
hl.bind(mainMod .. " + CTRL + down", hl.dsp.window.move({ direction = "d" }))
hl.bind(mainMod .. " + CTRL + H", hl.dsp.window.move({ direction = "l" }))
hl.bind(mainMod .. " + CTRL + J", hl.dsp.window.move({ direction = "d" }))
hl.bind(mainMod .. " + CTRL + K", hl.dsp.window.move({ direction = "u" }))
hl.bind(mainMod .. " + CTRL + L", hl.dsp.window.move({ direction = "r" }))

-- Move window to relative workspace
hl.bind(mainMod .. " + CTRL + SHIFT + H", hl.dsp.window.move({ workspace = "-1" }))
hl.bind(mainMod .. " + CTRL + SHIFT + L", hl.dsp.window.move({ workspace = "+1" }))

-- Mouse workspace scrolling
hl.bind(mainMod .. " + mouse_up", hl.dsp.focus({ workspace = "e+1" }))
hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ workspace = "e-1" }))

-- Mouse window manipulation
hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- Media keys (locked + repeating)
-- Volume via quickshell global shortcuts (shows the OSD)
hl.bind("XF86AudioMute", hl.dsp.global("quickshell:volume-mute"), { locked = true })
hl.bind(
	"XF86AudioLowerVolume",
	hl.dsp.global("quickshell:volume-down"),
	{ locked = true, repeating = true }
)
hl.bind(
	"XF86AudioRaiseVolume",
	hl.dsp.global("quickshell:volume-up"),
	{ locked = true, repeating = true }
)
hl.bind(
	"XF86MonBrightnessUp",
	hl.dsp.exec_cmd("brightnessctl -d " .. config.brightness.monitor .. " set +10%"),
	{ locked = true, repeating = true }
)
hl.bind(
	"XF86MonBrightnessDown",
	hl.dsp.exec_cmd("brightnessctl -d " .. config.brightness.monitor .. " set 10%-"),
	{ locked = true, repeating = true }
)
hl.bind(
	"XF86KbdBrightnessUp",
	hl.dsp.exec_cmd("brightnessctl -d " .. config.brightness.keyboard .. " set +1"),
	{ locked = true, repeating = true }
)
hl.bind(
	"XF86KbdBrightnessDown",
	hl.dsp.exec_cmd("brightnessctl -d " .. config.brightness.keyboard .. " set 1-"),
	{ locked = true, repeating = true }
)
