-- One headless nvim update step, for brewup. Waits for the work to finish and
-- exits 1 when any of it failed: on its own `nvim --headless … +qa` exits 0
-- whatever happened, and kills async jobs that are still running.
--
--   NVIM_UPDATE=plugins nvim --headless -c "luafile nvim-update.lua"
--     plugins   Lazy sync (install missing + clean removed + update)
--     parsers   rebuild treesitter parsers that are off nvim-treesitter's pins
--               (its `:TSUpdate` build is async, so the sync alone loses them)
--     mason     upgrade every installed Mason package, then write their versions
--               to the file in $MASON_LOCK
--
-- Each step needs its own nvim: parsers must load the plugin code just synced.

local MINUTE = 60 * 1000

local function say(msg)
  io.stdout:write(msg .. "\n")
end

local steps = {}

function steps.plugins()
  vim.cmd("Lazy! sync")
  local has_errors = require("lazy.core.plugin").has_errors
  local failed = {}
  for name, plugin in pairs(require("lazy.core.config").plugins) do
    if has_errors(plugin) then
      failed[#failed + 1] = name
    end
  end
  table.sort(failed)
  assert(#failed == 0, "plugins failed: " .. table.concat(failed, ", "))
end

function steps.parsers()
  assert(require("nvim-treesitter").update():wait(10 * MINUTE), "some treesitter parsers failed to build")
end

-- One package per line, sorted, so a git diff reads as a list of upgrades.
-- `source` is the package URL without its version: where the triage finds the
-- release notes.
local function write_mason_lock(path, packages)
  local lines = {}
  for _, pkg in ipairs(packages) do
    local source = pkg.spec.source.id:gsub("@[^@/]*$", "")
    lines[#lines + 1] = ("  %s: { \"version\": %s, \"source\": %s }"):format(
      vim.json.encode(pkg.name),
      vim.json.encode(pkg:get_installed_version() or "unknown"),
      (vim.json.encode(source):gsub("\\/", "/"))
    )
  end
  table.sort(lines)
  local file = assert(io.open(path .. ".tmp", "w"))
  assert(file:write("{\n" .. table.concat(lines, ",\n") .. "\n}\n"))
  assert(file:close())
  assert(vim.uv.fs_rename(path .. ".tmp", path))
end

function steps.mason()
  local path = assert(vim.env.MASON_LOCK, "MASON_LOCK is not set")
  require("lazy").load({ plugins = { "mason.nvim" } })
  local registry = require("mason-registry")

  -- update, not refresh: refresh trusts a registry up to a day old.
  local updated, update_error
  registry.update(function(ok, err)
    updated, update_error = ok, err
  end)
  vim.wait(2 * MINUTE, function()
    return updated ~= nil
  end, 100)
  assert(updated, "Mason registry update failed: " .. tostring(update_error or "timed out"))

  local pending, failed = {}, {}
  for _, pkg in ipairs(registry.get_installed_packages()) do
    local have, want = pkg:get_installed_version(), pkg:get_latest_version()
    if have ~= want then
      pending[pkg.name] = true
      pkg:install({ version = want }, function(ok, err)
        pending[pkg.name] = nil
        if ok then
          say(("%s %s → %s"):format(pkg.name, have, want))
        else
          failed[#failed + 1] = pkg.name
          say(("%s %s → %s FAILED: %s"):format(pkg.name, have, want, tostring(err)))
        end
      end)
    end
  end
  vim.wait(15 * MINUTE, function()
    return next(pending) == nil
  end, 200)
  for name in pairs(pending) do
    failed[#failed + 1] = name .. " (timed out)"
  end

  -- Written on failure too: a failed package keeps its old version.
  write_mason_lock(path, registry.get_installed_packages())
  table.sort(failed)
  assert(#failed == 0, "Mason packages failed: " .. table.concat(failed, ", "))
end

local ok, err = pcall(function()
  local name = vim.env.NVIM_UPDATE or ""
  assert(steps[name], "unknown NVIM_UPDATE step: " .. name)()
end)
if not ok then
  io.stderr:write("\nnvim-update: " .. tostring(err) .. "\n")
  vim.cmd("cquit 1")
end
vim.cmd("qall!")
