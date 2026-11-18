-- The "TODOs by section" agenda view (`:Todo`): a custom orgmode agenda command
-- listing unfinished tasks per section of ~/orgfiles/tasks.org, plus two things
-- orgmode does not do out of the box:
--
--  * deadlines, rendered as right-aligned virtual text,
--  * collapsible subtasks: orgmode renders every headline of a view as a flat
--    list, so a parent and all its subtasks show up as siblings. Entries are
--    reordered depth-first, the ones below a collapsed parent are dropped,
--    survivors are indented and parents get a "▸N" marker. Parents are
--    collapsed by default, `za`/`zo`/`zc`/`zM`/`zR` work like on folds.
--
-- All of it hooks plugin internals, so it may need fixing when the plugin is
-- updated.

local M = {}

-- Merged into the orgmode setup options by plugins/org.lua. One block per
-- :CATEGORY: defined as a top-level heading in ~/orgfiles/tasks.org, plus the
-- refile.org inbox: add a block here when adding a section.
M.options = {
	org_agenda_custom_commands = {
		g = {
			description = "TODOs by section",
			types = {
				{
					type = "tags_todo",
					org_agenda_overriding_header = "School",
					org_agenda_category_filter_preset = "School",
				},
				{
					type = "tags_todo",
					org_agenda_overriding_header = "TB",
					org_agenda_category_filter_preset = "TB",
				},
				{
					type = "tags_todo",
					org_agenda_overriding_header = "Personal",
					org_agenda_category_filter_preset = "Personal",
				},
				{
					type = "tags_todo",
					org_agenda_overriding_header = "Computers",
					org_agenda_category_filter_preset = "Computers",
				},
				{
					type = "tags_todo",
					org_agenda_overriding_header = "Refile",
					org_agenda_category_filter_preset = "refile",
				},
			},
		},
	},
}

-- Custom agenda commands (by shortcut) that get collapsible subtasks.
local collapsible_commands = { g = true }

-- Plugin internals, resolved in setup() so that they are loaded once the
-- orgmode config is applied: some of them capture config values at load time.
local Date, Token, TodosType, AgendaDayType
local orig_get_headlines, orig_build_line

---@type table<string, boolean> headline key -> true when its subtasks are visible
local expanded = {}

---@param headline OrgHeadline
---@return string | nil
local function headline_key(headline)
	local node = headline:node()
	if not node then
		return
	end
	return ("%s:%d"):format(headline.file.filename, node:start() + 1)
end

---@param headline OrgHeadline
---@return string[] keys of the ancestors, closest first
local function ancestor_keys(headline)
	local keys = {}
	local node = headline:node()
	local section = node and node:parent()
	local parent_section = section and section:parent()
	while parent_section do
		local stars = parent_section:field("headline")
		if not stars or not stars[1] then
			break
		end
		table.insert(keys, ("%s:%d"):format(headline.file.filename, stars[1]:start() + 1))
		parent_section = parent_section:parent()
	end
	return keys
end

---@param headline OrgHeadline
---@return string[] key of the headline followed by the keys of its ancestors
local function key_chain(headline)
	local keys = {}
	local key = headline_key(headline)
	if key then
		table.insert(keys, key)
	end
	return vim.list_extend(keys, ancestor_keys(headline))
end

---@param view OrgAgendaViewType
---@return boolean
local function is_collapsible(view)
	return view.id ~= nil and collapsible_commands[view.id:match("^(.-)_") or ""] or false
end

---@param self OrgAgendaTodosType
---@return OrgHeadline[], number
local function get_headlines(self)
	local items, category_length = orig_get_headlines(self)
	self._todo_depth = nil
	self._todo_child_count = nil
	self._todo_hidden_deadlines = nil
	if not is_collapsible(self) then
		return items, category_length
	end

	local by_key = {}
	for _, headline in ipairs(items) do
		by_key[headline_key(headline) or ""] = headline
	end

	-- link each entry to its closest ancestor that is listed as well
	local parent, children, roots = {}, {}, {}
	for _, headline in ipairs(items) do
		local key = headline_key(headline)
		if key then
			for _, ancestor_key in ipairs(ancestor_keys(headline)) do
				if by_key[ancestor_key] then
					parent[key] = ancestor_key
					break
				end
			end
			if parent[key] then
				children[parent[key]] = children[parent[key]] or {}
				table.insert(children[parent[key]], headline)
			else
				table.insert(roots, headline)
			end
		end
	end

	-- depth first order, keeping the sorting strategy order within siblings
	local ordered = {}
	local function walk(headline)
		table.insert(ordered, headline)
		for _, child in ipairs(children[headline_key(headline)] or {}) do
			walk(child)
		end
	end
	for _, root in ipairs(roots) do
		walk(root)
	end

	-- hide everything below a collapsed entry
	local visible, hider, depth, counts = {}, {}, {}, {}
	for _, headline in ipairs(ordered) do
		local key = headline_key(headline)
		if key then
			local parent_key = parent[key]
			if not parent_key then
				visible[key] = true
				depth[key] = 0
			elseif hider[parent_key] then
				hider[key] = hider[parent_key]
			elseif expanded[parent_key] then
				visible[key] = true
				depth[key] = depth[parent_key] + 1
			else
				hider[key] = parent_key
			end
			counts[key] = #(children[key] or {})
		end
	end

	-- most urgent deadline of the subtasks hidden below each collapsed entry
	local hidden_deadlines = {}
	for _, headline in ipairs(ordered) do
		local key = headline_key(headline)
		local hidden_under = key and hider[key]
		if hidden_under then
			local deadline = headline:get_deadline_date()
			local current = hidden_deadlines[hidden_under]
			if deadline and (not current or deadline:is_before(current, "day")) then
				hidden_deadlines[hidden_under] = deadline
			end
		end
	end

	local out = {}
	for _, headline in ipairs(ordered) do
		if visible[headline_key(headline)] then
			table.insert(out, headline)
		end
	end

	self._todo_depth = depth
	self._todo_child_count = counts
	self._todo_hidden_deadlines = hidden_deadlines

	return out, category_length
end

---@param self OrgAgendaTodosType
---@param headline OrgHeadline
---@param metadata table
---@return OrgAgendaLine
local function build_line(self, headline, metadata)
	local line = orig_build_line(self, headline, metadata)
	local key = headline_key(headline)
	local depth = (self._todo_depth or {})[key] or 0
	local count = (self._todo_child_count or {})[key] or 0
	if depth == 0 and count == 0 then
		return line
	end

	-- token ranges are computed on insert, so re-add them all after a change
	local function reflow()
		local tokens = line.tokens
		line.tokens = {}
		line.col_counter = 1
		for _, token in ipairs(tokens) do
			line:add_token(token)
		end
	end

	if depth > 0 then
		line.tokens[1].content = ("  "):rep(depth) .. line.tokens[1].content
		reflow()
	end
	if count > 0 then
		table.insert(
			line.tokens,
			Token:new({
				content = expanded[key] and "▾" or ("▸%d"):format(count),
				hl_group = "Comment",
			})
		)
		reflow()
	end
	return line
end

---@return OrgAgenda | nil
local function agenda()
	return require("orgmode").agenda
end

---@param key string
---@return number | nil
local function find_line(key)
	local current = agenda()
	for _, view in ipairs(current and current.views or {}) do
		for _, line in ipairs(view:get_lines() or {}) do
			if line.headline and headline_key(line.headline) == key then
				return line.line_nr
			end
		end
	end
end

-- Re-render the agenda buffer and put the cursor back on the first visible key
-- of the chain, so collapsing a parent keeps the cursor on it.
---@param keys string[] headline keys, closest first
local function rerender(keys)
	local current = agenda()
	if not current then
		return
	end
	local save = vim.fn.winsaveview()
	-- otherwise the renderer resizes the window on every expand/collapse
	vim.w.org_window_pos = nil
	current:render()
	vim.fn.winrestview(save)
	for _, key in ipairs(keys) do
		local line_nr = find_line(key)
		if line_nr then
			vim.api.nvim_win_set_cursor(0, { line_nr, 0 })
			return
		end
	end
end

---@param key string
---@return number
local function child_count(key)
	for _, view in ipairs(agenda().views or {}) do
		local count = (view._todo_child_count or {})[key]
		if count then
			return count
		end
	end
	return 0
end

---@param headline OrgHeadline | nil
---@param open boolean | nil nil toggles
local function toggle_subtasks(headline, open)
	if not headline then
		return
	end
	local key = headline_key(headline)
	if not key or child_count(key) == 0 then
		return
	end
	local collapse = (open == nil and expanded[key] == true) or open == false
	if collapse then
		expanded[key] = nil
	else
		expanded[key] = true
	end
	rerender(key_chain(headline))
end

---@param headline OrgHeadline | nil
local function expand_all(headline)
	for _, view in ipairs(agenda().views or {}) do
		for key, count in pairs(view._todo_child_count or {}) do
			if count > 0 then
				expanded[key] = true
			end
		end
	end
	rerender(headline and key_chain(headline) or {})
end

---@param headline OrgHeadline | nil
local function collapse_all(headline)
	expanded = {}
	rerender(headline and key_chain(headline) or {})
end

---@param deadline OrgDate
---@param inherited boolean true when the deadline comes from hidden subtasks
---@return string
local function deadline_text(deadline, inherited)
	local diff = deadline:diff(Date.today(), "day")
	local rel
	if diff == 0 then
		rel = "today"
	elseif diff == 1 then
		rel = "tomorrow"
	elseif diff == -1 then
		rel = "yesterday"
	elseif diff > 0 then
		rel = ("in %d days"):format(diff)
	else
		rel = ("%d days ago"):format(-diff)
	end
	-- the arrow marks deadlines coming from collapsed subtasks
	return ("%sDL: %s (%s)"):format(inherited and "⇣ " or "", deadline:format("%b %d"), rel)
end

local deadline_ns = vim.api.nvim_create_namespace("todo-deadlines")

local function add_deadline_extmarks()
	local marks = {}
	local bufnr
	for _, view in ipairs(agenda().views) do
		if getmetatable(view) ~= AgendaDayType then
			bufnr = view.bufnr and view.bufnr > 0 and view.bufnr or vim.api.nvim_get_current_buf()
			for _, line in ipairs(view:get_lines()) do
				local headline = line.headline
				if headline and not headline:is_done() then
					local deadline = headline:get_deadline_date()
					local inherited = deadline == nil
					if inherited then
						local hidden = view._todo_hidden_deadlines
						deadline = hidden and hidden[headline_key(headline)]
					end
					if deadline then
						table.insert(marks, { line.line_nr - 1, deadline, inherited })
					end
				end
			end
		end
	end
	if not bufnr then
		return
	end
	vim.api.nvim_buf_clear_namespace(bufnr, deadline_ns, 0, -1)
	for _, mark in ipairs(marks) do
		local row, deadline, inherited = mark[1], mark[2], mark[3]
		vim.api.nvim_buf_set_extmark(bufnr, deadline_ns, row, 0, {
			virt_text = {
				{
					deadline_text(deadline, inherited),
					deadline:is_before(Date.today(), "day") and "@org.agenda.scheduled_past" or "@org.agenda.deadline",
				},
			},
			virt_text_pos = "right_align",
		})
	end
end

---@param obj table
---@param method string
local function hook_render(obj, method)
	local orig = obj[method]
	obj[method] = function(self, ...)
		local res = orig(self, ...)
		vim.schedule(add_deadline_extmarks)
		return res
	end
end

function M.setup()
	Date = require("orgmode.objects.date")
	Token = require("orgmode.agenda.view.token")
	TodosType = require("orgmode.agenda.types.todo")
	AgendaDayType = require("orgmode.agenda.types.agenda")

	if not TodosType._todo_view_hooks then
		TodosType._todo_view_hooks = true
		orig_get_headlines = TodosType._get_headlines
		orig_build_line = TodosType._build_line
		TodosType._get_headlines = get_headlines
		TodosType._build_line = build_line
		hook_render(agenda(), "render")
		hook_render(TodosType, "rerender_agenda_line")
	end

	-- agenda views other than the day/week agenda show the scheduled face as
	-- plain text
	vim.api.nvim_set_hl(0, "@org.agenda.scheduled", { link = "Normal" })

	vim.api.nvim_create_user_command("Todo", function()
		vim.api.nvim_create_autocmd("FileType", {
			pattern = "orgagenda",
			once = true,
			callback = function()
				vim.schedule(function()
					vim.cmd("only")
				end)
			end,
		})
		vim.cmd("Org agenda g")
	end, { desc = "Open local org TODO list by section, full window" })

	vim.api.nvim_create_autocmd("FileType", {
		pattern = "orgagenda",
		group = vim.api.nvim_create_augroup("OrgTodoView", { clear = true }),
		callback = function(event)
			---@param lhs string
			---@param fn fun(headline: OrgHeadline | nil)
			---@param desc string
			local function map(lhs, fn, desc)
				vim.keymap.set("n", lhs, function()
					fn(agenda():get_headline_at_cursor())
				end, { buffer = event.buf, desc = desc, nowait = true })
			end
			map("za", toggle_subtasks, "Agenda: toggle subtasks")
			map("zo", function(headline)
				toggle_subtasks(headline, true)
			end, "Agenda: show subtasks")
			map("zc", function(headline)
				toggle_subtasks(headline, false)
			end, "Agenda: hide subtasks")
			map("zR", expand_all, "Agenda: show all subtasks")
			map("zM", collapse_all, "Agenda: hide all subtasks")
			map("<leader>r", function()
				vim.cmd.edit("~/orgfiles/refile.org")
			end, "Agenda: open refile.org inbox")
		end,
	})
end

return M
