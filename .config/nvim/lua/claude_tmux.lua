-- claudecode.nvim terminal provider that runs Claude in a tmux pane beside Neovim's.
--
-- Built on claudecode's own pane framework (claudecode.terminal.pane), the same one
-- its rex and ghostty providers use, so toggle, focus, :ClaudeCodeSendText and
-- close-on-exit all work. Only this backend is tmux-specific:
--   hide  = break-pane into a detached window named "claude" (Claude keeps running)
--   show  = join-pane back beside Neovim's pane (or unzoom, if Neovim's pane is zoomed)
--   send  = load-buffer + paste-buffer (bracketed when Claude asks for it)
-- The pane carries @claudecode=<nvim pid>, so a plugin reload finds it again.
--
-- Must be required after claudecode.nvim is on the runtimepath (from its config()).

local pane = require("claudecode.terminal.pane")

local backend = { name = "tmux" }

local function tmux(args, input)
	local argv = { "tmux" }
	vim.list_extend(argv, args)
	return pane.run(argv, input)
end

local function trim(s)
	return (s:gsub("%s+$", ""))
end

local function gone(stderr)
	return stderr:find("can't find", 1, true) ~= nil
end

local function percent(width)
	return tostring(math.min(99, math.max(1, math.floor(width * 100 + 0.5)))) .. "%"
end

function backend.available()
	return (vim.env.TMUX or "") ~= "" and (vim.env.TMUX_PANE or "") ~= "" and vim.fn.executable("tmux") == 1
end

function backend.spawn(argv, opts)
	local args = {
		"split-window",
		"-h",
		"-t",
		vim.env.TMUX_PANE,
		"-l",
		percent(opts.width),
		"-c",
		opts.cwd,
		"-P",
		"-F",
		"#{pane_id}",
	}
	if opts.side == "left" then
		args[#args + 1] = "-b"
	end
	if not opts.focus then
		args[#args + 1] = "-d"
	end
	args[#args + 1] = "--"
	vim.list_extend(args, argv)

	local code, stdout, stderr = tmux(args)
	local id = trim(stdout)
	if code ~= 0 or not id:match("^%%%d+$") then
		return nil, stderr ~= "" and trim(stderr) or ("tmux split-window exited with " .. code)
	end
	tmux({ "set-option", "-p", "-t", id, "@claudecode", tostring(vim.fn.getpid()) })
	if opts.keep_open then
		tmux({ "set-option", "-p", "-t", id, "remain-on-exit", "on" })
	end
	return id
end

function backend.find()
	local code, stdout = tmux({ "list-panes", "-a", "-F", "#{pane_id} #{@claudecode}" })
	if code ~= 0 then
		return nil
	end
	local pid = tostring(vim.fn.getpid())
	for line in stdout:gmatch("[^\n]+") do
		local id, mark = line:match("^(%%%d+) (%S+)$")
		if id and mark == pid then
			return id
		end
	end
	return nil
end

-- Hidden: broken out into another window, or behind a zoom of Neovim's pane.
function backend.status(id)
	local code, stdout, stderr = tmux({
		"display-message",
		"-p",
		"-t",
		id,
		"#{window_id} #{window_zoomed_flag} #{pane_active}",
	})
	if code ~= 0 then
		return gone(stderr) and nil or "unknown"
	end
	local window, zoomed, active = trim(stdout):match("^(@%d+) (%d) (%d)$")
	local ncode, nvim_window = tmux({ "display-message", "-p", "-t", vim.env.TMUX_PANE, "#{window_id}" })
	if not window or ncode ~= 0 then
		return "unknown"
	end
	if window ~= trim(nvim_window) or (zoomed == "1" and active == "0") then
		return "hidden"
	end
	return "visible"
end

function backend.hide(id)
	return tmux({ "break-pane", "-d", "-s", id, "-n", "claude" }) == 0
end

function backend.show(id, placement)
	local _, window = tmux({ "display-message", "-p", "-t", id, "#{window_id}" })
	local _, nvim_window = tmux({ "display-message", "-p", "-t", vim.env.TMUX_PANE, "#{window_id}" })
	if trim(window) == trim(nvim_window) then
		-- Same window, so it was behind a zoom of Neovim's pane.
		return tmux({ "resize-pane", "-Z", "-t", vim.env.TMUX_PANE }) == 0
	end
	local args = { "join-pane", "-h", "-d", "-l", percent(placement.width), "-s", id, "-t", vim.env.TMUX_PANE }
	if placement.side == "left" then
		args[#args + 1] = "-b"
	end
	return tmux(args) == 0
end

function backend.focus(id)
	return tmux({ "select-window", "-t", id, ";", "select-pane", "-t", id }) == 0
end

function backend.close(id)
	local code, _, stderr = tmux({ "kill-pane", "-t", id })
	return code == 0 or gone(stderr)
end

function backend.send(id, text, submit)
	if tmux({ "load-buffer", "-b", "claudecode", "-" }, text) ~= 0 then
		return false
	end
	-- -p: bracketed paste when Claude enabled it, so line breaks don't submit early.
	-- -r: keep LF (tmux turns LF into CR by default).
	if tmux({ "paste-buffer", "-d", "-p", "-r", "-b", "claudecode", "-t", id }) ~= 0 then
		return false
	end
	return not submit or tmux({ "send-keys", "-t", id, "Enter" }) == 0
end

return pane.new(backend)
