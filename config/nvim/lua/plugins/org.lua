-- orgmode
local todo_view = require("org-todo-view")

require("orgmode").setup(vim.tbl_extend("force", {
	org_agenda_files = "~/orgfiles/**/*.org",
	org_default_notes_file = "~/orgfiles/refile.org",

	mappings = {
		global = {
			org_agenda = "<leader>a",
			org_capture = "<leader>c",
		},
		-- move the refile *action* off <leader>r so that key opens refile.org
		org = {
			org_refile = "<leader>or",
		},
		agenda = {
			org_agenda_refile = "<leader>or",
		},
	},

	org_agenda_hide_empty_blocks = true,

	org_capture_templates = {
		t = {
			description = "Task",
			template = "* TODO %?\n  %u",
		},
		e = {
			description = "Event",
			template = "* %^{Event}\n  %^{Start}T--%^{End}t",
			properties = { empty_lines = { before = 1 } },
		},
	},

	org_todo_keywords = { "TODO", "WIP", "|", "DONE" },
	org_todo_keyword_faces = {
		WIP = ":foreground yellow :weight bold",
		DONE = ":foreground green",
	},
	win_split_mode = "horizontal",
}, todo_view.options))

vim.lsp.enable("org")

vim.api.nvim_create_user_command("Refile", function()
	vim.cmd.edit("~/orgfiles/refile.org")
end, { desc = "Open refile.org inbox as a regular buffer" })
vim.keymap.set("n", "<leader>r", "<cmd>Refile<cr>", { desc = "Open org inbox (refile.org)" })

-- `:Todo`, the "TODOs by section" view: deadlines and collapsible subtasks
todo_view.setup()
