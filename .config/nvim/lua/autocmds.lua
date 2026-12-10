-- Autocommands
local function augroup(name)
	return vim.api.nvim_create_augroup("user_" .. name, { clear = true })
end

-- Truncate LSP log if it exceeds 10MB
local lsp_log = vim.fn.stdpath("state") .. "/lsp.log"
local max_log_size = 10 * 1024 * 1024
local stat = vim.uv.fs_stat(lsp_log)
if stat and stat.size > max_log_size then
	os.remove(lsp_log)
end

-- Makefile settings
vim.api.nvim_create_autocmd("FileType", {
	group = augroup("makefile"),
	pattern = "make",
	callback = function()
		vim.opt_local.expandtab = false
	end,
})

-- Fugitive buffer settings
vim.api.nvim_create_autocmd("BufReadPost", {
	group = augroup("fugitive"),
	pattern = "fugitive://*",
	callback = function()
		vim.opt_local.bufhidden = "delete"
	end,
})

-- Shell/Zsh folding
vim.api.nvim_create_autocmd("FileType", {
	group = augroup("shell_folding"),
	pattern = { "sh", "zsh" },
	callback = function()
		vim.opt_local.foldmethod = "marker"
		vim.opt_local.foldmarker = "#{{{,#}}}"
	end,
})

-- Remember folds (optimized to exclude certain filetypes for performance)
local fold_blacklist = {
	"dashboard",
	"lazy",
	"mason",
	"help",
	"alpha",
	"telescope",
	"trouble",
	"qf",
	"",
}

local function should_save_view()
	-- Skip the entire view-save chain during the FocusLost write-all (below): formatting
	-- and the whitespace passes are skipped there, so there are no fold changes to preserve.
	if vim.g.skip_heavy_on_save then
		return false
	end

	local ft = vim.bo.filetype
	local bufname = vim.api.nvim_buf_get_name(0)

	-- Skip if no filename or blacklisted filetype
	if bufname == "" or vim.tbl_contains(fold_blacklist, ft) then
		return false
	end

	-- Skip if buffer is temporary or special
	if vim.bo.buftype ~= "" or vim.wo.previewwindow then
		return false
	end

	-- Todo files compute their folds from tags (lua/todo/view.lua); a saved view would
	-- replay folds of an earlier scope.
	if vim.b.todo then
		return false
	end

	return true
end

vim.api.nvim_create_autocmd("BufWinLeave", {
	group = augroup("remember_folds"),
	pattern = "*",
	callback = function()
		if should_save_view() then
			vim.cmd("silent! mkview!")
		end
	end,
})

vim.api.nvim_create_autocmd("BufWinEnter", {
	group = augroup("remember_folds"),
	pattern = "*",
	callback = function()
		if should_save_view() then
			vim.cmd("silent! loadview")
		end
	end,
})

-- Terraform/OpenTofu filetypes. Neovim already detects *.tf (content heuristic),
-- *.tfvars -> terraform-vars and *.hcl; these are the extensions it has no rule for.
-- This replaces vim-terraform, whose ftdetect also forced *.tfvars to `terraform` and
-- so made terraform-ls treat variable files as ordinary config.
vim.filetype.add({
	extension = {
		tofu = "terraform",
		tfbackend = "hcl",
		tfstate = "json",
	},
	filename = {
		[".terraformrc"] = "hcl",
		["terraform.rc"] = "hcl",
	},
	pattern = {
		[".*%.tftest%.hcl"] = "terraform",
		[".*%.tofutest%.hcl"] = "terraform",
		[".*%.tfstate%.backup"] = "json",
		-- Terraform's JSON variable syntax stays JSON. Needs to outrank the rule below,
		-- which would otherwise claim it.
		[".*%.tfvars%.json"] = { "json", { priority = 10 } },
		-- Anything suffixed after .tfvars is still a variable file: terraform.tfvars.tpl,
		-- .example, .dist and friends. Patterns outrank extensions, which is the point --
		-- on the extension alone *.tfvars.tpl lands on `smarty`.
		[".*%.tfvars%.[^/]*"] = "terraform-vars",
	},
})

-- terraform-vars is the same HCL grammar, but Neovim ships no parser mapping for it.
-- Registered here rather than in the ftplugin so it is in place before the first
-- FileType fires: the treesitter indentexpr autocmd and the global foldexpr both
-- need get_parser() to succeed.
vim.treesitter.language.register("terraform", "terraform-vars")

-- Helm charts. Only files that belong to a chart (a Chart.yaml beside the values file,
-- or beside the templates/ dir) are claimed, so a CloudFormation or cookiecutter
-- templates/ dir stays plain yaml. Done in filetype detection rather than a BufRead
-- autocmd so the buffer never starts out as yaml: that attached yamlls and yamllint
-- to the template text first. Chart.yaml stays yaml (schemastore has its schema).
local function chart_file(dir, ft)
	return function()
		return vim.uv.fs_stat(dir .. "/Chart.yaml") and ft or nil
	end
end
local function helm_template(path)
	-- Greedy, so a subchart's charts/<name>/templates/ resolves to the subchart.
	local chart = path:match("^(.*)/templates/")
	return chart and chart_file(chart, "helm")() or nil
end
local function helm_values(path)
	-- yaml.helm-values: helm_ls attaches (value hover, references), and yamlls,
	-- yamllint and the yaml parser still apply through the yaml half.
	return chart_file(vim.fs.dirname(path), "yaml.helm-values")()
end
vim.filetype.add({
	pattern = {
		[".*/templates/.*%.ya?ml"] = helm_template,
		[".*/templates/.*%.tpl"] = helm_template,
		[".*/templates/NOTES%.txt"] = helm_template,
		[".*/values%.ya?ml"] = helm_values,
		[".*/values[%.%-][^/]*%.ya?ml"] = helm_values,
		[".*/[^/]*[%.%-]values%.ya?ml"] = helm_values,
	},
})

-- GitHub workflows: mark `uses:` pins that have a newer release (lua/gha.lua).
-- InsertLeave/TextChanged keep the marks on the right lines while editing; tags are
-- cached, so only the first pass per action touches the network.
vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost", "InsertLeave", "TextChanged" }, {
	group = augroup("gha_versions"),
	pattern = { "*/workflows/*.yml", "*/workflows/*.yaml" },
	callback = function(ev)
		require("gha").annotate(ev.buf)
	end,
})
vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile" }, {
	group = augroup("gha_bump"),
	pattern = { "*/workflows/*.yml", "*/workflows/*.yaml" },
	callback = function(ev)
		if require("gha").is_workflow(ev.buf) then
			vim.keymap.set("n", "<leader>cu", function()
				require("gha").bump(ev.buf)
			end, { buffer = ev.buf, desc = "Bump action pins to latest" })
		end
	end,
})

-- Preserve folds across save (formatters and substitutions trigger treesitter
-- fold recalculation; mkview/loadview restores the exact fold state)
vim.api.nvim_create_autocmd("BufWritePre", {
	group = augroup("preserve_folds_pre"),
	pattern = "*",
	callback = function()
		if should_save_view() then
			vim.cmd("silent! mkview!")
		end
	end,
})

vim.api.nvim_create_autocmd("BufWritePost", {
	group = augroup("preserve_folds_post"),
	pattern = "*",
	callback = function()
		if should_save_view() then
			vim.cmd("silent! loadview")
		end
	end,
})

-- Strip trailing whitespace and newlines on save (combined for performance)
local function clean_buffer_on_save()
	-- Skip the trailing-whitespace/newline passes during the FocusLost write-all.
	if vim.g.skip_heavy_on_save then
		return
	end

	-- Skip for certain filetypes or special buffers
	local ft = vim.bo.filetype
	if vim.tbl_contains({ "markdown", "text", "diff", "gitcommit" }, ft) or vim.bo.buftype ~= "" then
		return
	end

	local save_cursor = vim.fn.getpos(".")
	-- :s sets the last search pattern, so without this every save left `n`/`N`
	-- chasing trailing whitespace instead of whatever was last searched for.
	local save_search = vim.fn.getreg("/")

	-- Strip trailing whitespace
	vim.cmd([[%s/\s\+$//e]])

	-- Strip trailing newlines
	vim.cmd([[%s/\n\+\%$//e]])

	vim.fn.setreg("/", save_search)
	vim.fn.setpos(".", save_cursor)
end

vim.api.nvim_create_autocmd("BufWritePre", {
	group = augroup("clean_buffer"),
	pattern = "*",
	callback = clean_buffer_on_save,
})

-- Add newline for C files
vim.api.nvim_create_autocmd("BufWritePre", {
	group = augroup("c_newline"),
	pattern = "*.[ch]",
	callback = function()
		-- Same skip as clean_buffer_on_save: the FocusLost write-all stays off the
		-- heavy path. Restores the search pattern for the same reason as above.
		if vim.g.skip_heavy_on_save then
			return
		end
		local save_search = vim.fn.getreg("/")
		vim.cmd([[%s/\%$/\r/e]])
		vim.fn.setreg("/", save_search)
	end,
})

-- Save all files on focus lost — but WITHOUT formatting or the heavy view/clean chain.
-- tmux fires FocusLost on every pane switch; running conform + mkview/loadview + the two
-- :%s passes across all modified buffers here stalled each switch. skip_format_on_save is
-- honored by conform's format_on_save (see plugins/editor.lua); skip_heavy_on_save is
-- honored by should_save_view() and clean_buffer_on_save() above. Both writes are
-- synchronous, so set/clear around the :wa needs no async guard.
vim.api.nvim_create_autocmd("FocusLost", {
	group = augroup("save_on_focus_lost"),
	pattern = "*",
	callback = function()
		vim.g.skip_format_on_save = true
		vim.g.skip_heavy_on_save = true
		vim.cmd("silent! wa")
		vim.g.skip_heavy_on_save = false
		vim.g.skip_format_on_save = false
	end,
})

-- Cursor position memory fallback (in case mkview/loadview fails)
vim.api.nvim_create_autocmd("BufReadPost", {
	group = augroup("cursor_position"),
	pattern = "*",
	callback = function()
		local ft = vim.bo.filetype
		-- Skip for certain filetypes and special buffers
		if vim.tbl_contains(fold_blacklist, ft) or vim.bo.buftype ~= "" then
			return
		end

		local mark = vim.api.nvim_buf_get_mark(0, '"')
		local lcount = vim.api.nvim_buf_line_count(0)
		if mark[1] > 0 and mark[1] <= lcount then
			pcall(vim.api.nvim_win_set_cursor, 0, mark)
		end
	end,
})

-- Show diagnostics popup on hover. Off by default; <leader>uh toggles it.
vim.g.diagnostics_hover = false
vim.api.nvim_create_autocmd("CursorHold", {
	group = augroup("diagnostics_hover"),
	callback = function()
		if vim.g.diagnostics_hover then
			vim.diagnostic.open_float(nil, { focusable = false })
		end
	end,
})

-- Minimal LSP file change handling for better autocompletion
-- Only refresh when necessary to avoid breaking LSP functionality

-- Simple workspace refresh for configuration file changes
vim.api.nvim_create_autocmd("BufWritePost", {
	group = augroup("lsp_config_refresh"),
	pattern = {
		"package.json", -- Node.js dependencies
		"tsconfig.json", -- TypeScript config
		"go.mod", -- Go modules
		"Cargo.toml", -- Rust dependencies
		"pyproject.toml", -- Python project config
		"requirements.txt", -- Python requirements
	},
	callback = function()
		-- Only refresh workspace configuration for config files
		vim.schedule(function()
			local clients = vim.lsp.get_clients({ bufnr = 0 })
			for _, client in pairs(clients) do
				if client:supports_method("workspace/didChangeConfiguration") then
					client:notify("workspace/didChangeConfiguration", { settings = {} })
				end
			end
		end)
	end,
})

-- claudecode's native terminal only enters terminal mode when the plugin focuses it.
-- Restore entering it on any window switch (<C-w>l, mouse), as before the update.
local claudecode_insert = augroup("claudecode_insert")
vim.api.nvim_create_autocmd("FileType", {
	group = claudecode_insert,
	pattern = "claudecode",
	callback = function(ev)
		vim.api.nvim_clear_autocmds({ group = claudecode_insert, buffer = ev.buf, event = "BufEnter" })
		vim.api.nvim_create_autocmd("BufEnter", {
			group = claudecode_insert,
			buffer = ev.buf,
			command = "startinsert",
		})
	end,
})

-- Terminal buffer settings
vim.api.nvim_create_autocmd("TermOpen", {
	group = augroup("terminal_settings"),
	callback = function()
		vim.opt_local.scrolloff = 0
		vim.opt_local.number = false
		vim.opt_local.relativenumber = false
		vim.opt_local.signcolumn = "no"

		local buf = vim.api.nvim_get_current_buf()
		vim.bo[buf].buflisted = false
		if not vim.b[buf].snacks_terminal then
			vim.bo[buf].bufhidden = "wipe"
		end
		for _, mode in ipairs({ "n", "t" }) do
			vim.keymap.set(mode, "<ScrollWheelLeft>", "<Nop>", { buffer = buf })
			vim.keymap.set(mode, "<ScrollWheelRight>", "<Nop>", { buffer = buf })
		end
	end,
})

-- Auto-quit when closing the last non-terminal window
vim.api.nvim_create_autocmd("QuitPre", {
	group = augroup("auto_quit_terminals"),
	callback = function()
		if vim.bo.buftype == "terminal" then
			return
		end

		local current_win = vim.api.nvim_get_current_win()
		local terminal_bufs = {}

		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			if win ~= current_win and vim.api.nvim_win_get_config(win).relative == "" then
				local buf = vim.api.nvim_win_get_buf(win)
				if vim.bo[buf].buftype == "terminal" then
					table.insert(terminal_bufs, buf)
				else
					return
				end
			end
		end

		for _, buf in ipairs(terminal_bufs) do
			vim.api.nvim_buf_delete(buf, { force = true })
		end
	end,
})

-- Stop LSP clients on exit (safety net for abnormal shutdown).
-- NOTE: deliberately does NOT stop prettierd/eslint_d. Those daemons are meant to
-- persist between sessions; killing them on every exit made each :wq pay ~100-300ms
-- of synchronous node spawns AND guaranteed prettierd was cold on the next session's
-- first format-on-save (up to conform's full 1000ms timeout).
vim.api.nvim_create_autocmd("VimLeavePre", {
	group = augroup("cleanup"),
	callback = function()
		for _, client in ipairs(vim.lsp.get_clients()) do
			pcall(client.stop, client)
		end
	end,
})

-- Detect external file changes (complements autoread)
-- Only on FocusGained: external processes can only change files while nvim is unfocused.
-- BufEnter fired on every buffer/window switch and re-stat'd all loaded buffers — redundant
-- with autoread + the FileChangedShellPost handler below, and a needless navigation cost.
vim.api.nvim_create_autocmd("FocusGained", {
	group = augroup("checktime"),
	pattern = "*",
	callback = function()
		if vim.fn.getcmdwintype() == "" then
			vim.cmd("checktime")
		end
	end,
})

-- Handle external file changes
vim.api.nvim_create_autocmd("FileChangedShellPost", {
	group = augroup("lsp_external_changes"),
	pattern = "*",
	callback = function()
		-- Let LSP handle file changes naturally
		vim.cmd("checktime")
	end,
})
