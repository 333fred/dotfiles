local M = {}

-- Aborted Snacks tasks can still be unwinding after running() returns false.
local closing = {}

local function close(picker, callback)
    if closing[picker] then
        if callback then
            table.insert(closing[picker], callback)
        end
        return
    end

    local callbacks = callback and { callback } or {}
    closing[picker] = callbacks

    local function finish()
        if not picker.closed then
            picker:close()
        end
        closing[picker] = nil
        for _, fn in ipairs(callbacks) do
            vim.schedule(fn)
        end
    end

    local function abort_tasks()
        if picker.closed then
            finish()
            return
        end
        local tasks = {}
        for _, task in ipairs({ picker.finder.task, picker.matcher.task }) do
            if task:running() then
                tasks[#tasks + 1] = task
            end
        end
        if #tasks == 0 then
            finish()
            return
        end
        local remaining = #tasks
        for _, task in ipairs(tasks) do
            task:on("done", function()
                remaining = remaining - 1
                if remaining == 0 then
                    vim.schedule(abort_tasks)
                end
            end)
        end
        for _, task in ipairs(tasks) do
            task:abort()
        end
    end
    abort_tasks()
end

function M.close(pickers, callback)
    local remaining = #pickers
    if remaining == 0 then
        if callback then
            vim.schedule(callback)
        end
        return
    end
    for _, picker in ipairs(pickers) do
        close(picker, callback and function()
            remaining = remaining - 1
            if remaining == 0 then
                callback()
            end
        end or nil)
    end
end

return M
