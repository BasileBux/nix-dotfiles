local f_str = function(s, tab)
	return (s:gsub("($%b{})", function(w)
		return tab[w:sub(3, -2)] or w
	end))
end

hl.window_rule({
  match = {
    class = ".*"
  },
  suppress_event = "maximize"
});

-- Chromium follows the fullscreen HDR preference even for SDR pages; opt in per window.
hl.window_rule({
	name = "helium-sdr-default",
	match = { class = "helium", tag = "negative:hdr-enabled" },
	no_auto_hdr = true,
})

hl.window_rule({
	name = "pip-float",
	match = { title = "Picture.in.[Pp]icture" }, -- regex: matches "Picture-in-Picture" (chrome/firefox) and "Picture in picture" (helium)
	float = true,
	no_dim = true,
	no_anim = true,
})

hl.window_rule({
	name = "quickshell-float",
	match = { class = "org.quickshell", title = "Authentication Required" },
	float = true,
})

-- Blur behind the command palette layer surface (its background is translucent).
hl.layer_rule({
	name = "palette-blur",
	match = { namespace = "^quickshell:palette$" },
	blur = true,
	ignore_alpha = 0.5,
})

hl.layer_rule({
	name = "volume-osd-blur",
	match = { namespace = "^shell:volume-osd$" },
	blur = true,
	ignore_alpha = 0.5,
})

hl.window_rule({
	name = "remote-ssh",
	match = { class = "org.quickshell", title = "Remote ssh" },
	float = true,
	center = true,
})

hl.window_rule({
	name = "emulator-float",
	match = { class = "Emulator" },
	float = true,
})

local settings = require("lua.settings")
for _, fe in pairs(settings.file_explorers) do
	hl.window_rule({
		name = fe.class .. "-float",
		match = { class = fe.class },
		float = true,
	})
end

hl.window_rule({
	name = "calculator-float",
	match = { class = "org.gnome.Calculator" },
	float = true,
})

local center = function(width)
	return (1 - width) / 2
end

local calcpopup_width = 0.6
hl.window_rule({
	name = "calcpopup",
	match = { title = "calcpopup" },
	float = true,
	size = f_str("(monitor_w*${width}) (monitor_h*${height})", { width = calcpopup_width, height = 0.3 }),
	move = f_str("(monitor_w*${x_off}) (monitor_h*${y_off})", { x_off = center(calcpopup_width), y_off = 0.02 }),
})

local popup_width = 0.8
local popup_height = 0.8
local popups = { "scratch", "todo", "quick-ai", "notes" }

for _, popup in ipairs(popups) do
	hl.window_rule({
		name = popup,
		match = { title = popup },
		float = true,
		size = f_str("(monitor_w*${width}) (monitor_h*${height})", { width = popup_width, height = popup_height }),
		move = f_str(
			"(monitor_w*${x_off}) (monitor_h*${y_off})",
			{ x_off = center(popup_width), y_off = center(popup_height) }
		),
	})
end

-- ----------------
-- WORKSPACE RULES
-- ----------------

local editor = "nvim"

local special_ws_commands = {
	["special:calcpopup"] = "kitty --title='calcpopup' -e nu -c 'qalc'",
	["special:scratch"] = "kitty --title='scratch' -e nu -c '" .. editor .. " ~/scratch.md'",
	["special:todo"] = "kitty --title='todo' -e nu -c '" .. editor .. " +Todo'",
	["special:quick-ai"] = "kitty --title='quick-ai' -d ~/tmp/quick-ai -e nu -c 'VISUAL=" .. editor .. " pi'",
	["special:notes"] = "kitty --title='notes' -e nu -c '" .. editor .. " +Notes'",
}

hl.on("workspace.created", function(ws)
	local cmd = special_ws_commands[ws.name]
	if ws.is_empty and cmd then
		hl.exec_cmd(cmd)
	end
end)
