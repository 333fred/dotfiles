-- Run with: nvim --headless -u NONE -i NONE -l tests/nvim/explorer.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
local config = root .. "/.chezmoitemplates/nvim"
vim.opt.rtp:prepend(config)
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
vim.opt.swapfile = false
vim.g.mapleader = ","

local function task(active)
    local ret = { active = active, aborted = false, listeners = {} }
    function ret:running()
        return self.active and not self.aborted
    end
    function ret:on(event, callback)
        assert(event == "done")
        self.listeners[#self.listeners + 1] = callback
    end
    function ret:abort()
        assert(self.active and not self.aborted)
        self.aborted = true
    end
    function ret:finish()
        assert(self.active and self.aborted)
        self.active = false
        for _, callback in ipairs(self.listeners) do
            callback()
        end
    end
    return ret
end

local function picker(finder, matcher)
    local ret = { finder = { task = finder }, matcher = { task = matcher }, closed = false, close_count = 0 }
    function ret:close()
        assert(not self.finder.task.active and not self.matcher.task.active, "picker closed before tasks finished")
        self.closed = true
        self.close_count = self.close_count + 1
    end
    return ret
end

local function mapping(lhs)
    local value = vim.fn.maparg(lhs, "n", false, true)
    assert(type(value.callback) == "function", "missing mapping for " .. lhs)
    return value
end

local finder, matcher = task(true), task(true)
local explorer = picker(finder, matcher)
local other_tab = picker(task(true), task(false))
local first_tab = vim.api.nvim_get_current_tabpage()
vim.cmd.tabnew()
local second_tab = vim.api.nvim_get_current_tabpage()
vim.api.nvim_set_current_tabpage(first_tab)
local reveals = 0
Snacks = {
    picker = {
        get = function(opts)
            assert(opts.source == "explorer" and opts.tab == nil)
            local current = vim.api.nvim_get_current_tabpage() == first_tab and explorer or other_tab
            return current.closed and {} or { current }
        end,
    },
    explorer = { reveal = function() reveals = reveals + 1 end },
}
dofile(config .. "/lua/config/keymaps.lua")
local toggle = mapping(",e").callback
local reveal = mapping(",E").callback

reveal()
assert(reveals == 1)
toggle()
assert(finder.aborted and matcher.aborted and not explorer.closed)
toggle()
local completions = 0
require("ui.pickers").close({ explorer }, function() completions = completions + 1 end)
assert(not explorer.closed and completions == 0, "repeated close must wait for aborted tasks")

local replacement = task(true)
explorer.finder.task = replacement
vim.api.nvim_set_current_tabpage(second_tab)
finder:finish()
matcher:finish()
assert(vim.wait(1000, function() return replacement.aborted end), "new finder was not aborted")
assert(not explorer.closed)
replacement:finish()
assert(vim.wait(1000, function() return explorer.closed and completions == 1 end), "explorer did not close")
assert(explorer.close_count == 1)
assert(not other_tab.finder.task.aborted and not other_tab.closed, "closed another tab's explorer")
vim.cmd.tabclose()
toggle()
reveal()
assert(reveals == 3, "closed explorer must open, and reveal must remain available")

local idle = picker(task(false), task(false))
local pending = task(true)
local busy = picker(pending, task(false))
Snacks.picker.get = function(opts)
    assert(opts.tab == false)
    local ret = {}
    for _, value in ipairs({ idle, busy }) do
        if not value.closed then
            ret[#ret + 1] = value
        end
    end
    return ret
end
local reloaded = false
package.loaded.persistence = {
    current = function() return config .. "/lua/config/keymaps.lua" end,
    load = function() reloaded = true end,
}
require("ui.sessions").reload()
assert(pending.aborted and not busy.closed and not reloaded)
pending:finish()
assert(vim.wait(1000, function() return reloaded end), "session did not reload after pickers closed")
assert(idle.closed and busy.closed)

Snacks = require("snacks")
local async = require("snacks.picker.util.async")
local step, errors = async.step, {}
async.step = function(...)
    local ok, err = pcall(step, ...)
    if not ok then
        errors[#errors + 1] = err
    end
end
Snacks.setup(require("plugins.snacks").opts)
vim.cmd.edit(vim.fn.fnameescape(config .. "/lua/config/keymaps.lua"))
local editor = vim.api.nvim_get_current_win()
local function explorers()
    return Snacks.picker.get({ source = "explorer" })
end
local function wait_for(count)
    assert(vim.wait(10000, function() return #explorers() == count end, 20),
        "expected " .. count .. " explorer(s), got " .. #explorers())
end
local function settle()
    vim.wait(100)
    assert(vim.wait(10000, function() return not explorers()[1]:is_active() end, 20),
        "explorer did not finish loading")
end

toggle()
wait_for(1)
reveal()
local real = explorers()[1]
assert(real.finder.task:running() or real.matcher.task:running(), "expected an active explorer task")
toggle()
toggle()
wait_for(0)
vim.wait(100)
assert(#errors == 0, table.concat(errors, "\n"))

toggle()
wait_for(1)
settle()
vim.api.nvim_set_current_win(editor)
local target = config .. "/lua/config/options.lua"
vim.cmd.edit(vim.fn.fnameescape(target))
reveal()
assert(vim.wait(10000, function()
    local current = explorers()[1]:current()
    return current and current.file == target
end, 20), "reveal did not select the current file")
settle()
real = explorers()[1]
vim.api.nvim_set_current_win(real.list.win.win)
assert(mapping(",e").desc == "Toggle file explorer", "toggle is shadowed in the explorer")
mapping(",e").callback()
wait_for(0)
vim.wait(100)
reveal()
wait_for(1)
settle()
toggle()
wait_for(0)
vim.wait(100)
assert(#errors == 0, table.concat(errors, "\n"))
print("Explorer toggle and picker shutdown scenarios passed")
