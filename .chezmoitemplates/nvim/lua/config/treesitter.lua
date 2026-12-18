local M = {}

function M.setup()
    local windows = vim.fn.has("win32") == 1
    local home = vim.uv.os_homedir()
    local cache = windows and (vim.env.LOCALAPPDATA or home .. "/AppData/Local")
        or (vim.env.XDG_CACHE_HOME or home .. "/.cache")
    local lib = vim.env.TREE_SITTER_LIBDIR or cache .. "/tree-sitter/lib"
    local extension = windows and "dll" or "so"
    local shared = {}

    -- Register before any buffers open so injections also use the shared libraries.
    if vim.uv.fs_stat(lib) then
        for file in vim.fs.dir(lib) do
            local lang = file:match("^([%w_]+)%." .. extension .. "$")
            if lang then
                local ok, loaded, err = pcall(vim.treesitter.language.add, lang, { path = lib .. "/" .. file })
                if ok and loaded then
                    shared[lang] = true
                else
                    vim.notify(
                        ("Cannot load shared Tree-sitter parser %s: %s"):format(lang, ok and err or loaded),
                        vim.log.levels.WARN
                    )
                end
            end
        end
    end

    vim.treesitter.language.register("vbnet", "vb")
    vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("SharedTreeSitter", { clear = true }),
        callback = function(event)
            local lang = vim.treesitter.language.get_lang(event.match)
            if shared[lang] and vim.treesitter.query.get(lang, "highlights") then
                vim.treesitter.start(event.buf, lang)
            end
        end,
    })
end

return M
