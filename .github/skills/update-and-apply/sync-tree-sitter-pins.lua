-- Usage: nvim --headless -u NONE -i NONE -l sync-tree-sitter-pins.lua <chezmoi-source>
-- Updates .chezmoidata/tree-sitter.toml to the parser revisions pinned by the
-- nvim-treesitter commit in lazy-lock.json, so the shared parsers match the
-- queries Neovim uses. Grammars that nvim-treesitter does not provide are left
-- unchanged.

local source = assert(arg[1], "usage: sync-tree-sitter-pins.lua <chezmoi-source>")
local toml_path = source .. "/.chezmoidata/tree-sitter.toml"
local lock_path = source .. "/.chezmoitemplates/nvim/lazy-lock.json"
local plugin = vim.fn.stdpath("data") .. "/lazy/nvim-treesitter"

local function fail(message)
    io.stderr:write(message .. "\n")
    os.exit(1)
end

local function run(cmd)
    local result = vim.system(cmd, { text = true }):wait()
    if result.code ~= 0 then
        fail(("%s failed: %s"):format(table.concat(cmd, " "), result.stderr))
    end
    return result.stdout
end

local locked = vim.json.decode(table.concat(vim.fn.readfile(lock_path), "\n"))["nvim-treesitter"].commit
local checked_out = vim.trim(run({ "git", "-C", plugin, "rev-parse", "HEAD" }))
if checked_out ~= locked then
    fail(("nvim-treesitter is at %s but lazy-lock.json pins %s; run :Lazy! restore first"):format(checked_out, locked))
end
local parsers = dofile(plugin .. "/lua/nvim-treesitter/parsers.lua")

local function resolve(url, revision)
    if revision:match("^%x+$") and #revision == 40 then
        return revision
    end
    local refs = {}
    for line in run({ "git", "ls-remote", url, "refs/tags/" .. revision .. "*" }):gmatch("[^\n]+") do
        local sha, ref = line:match("^(%x+)%s+(%S+)$")
        refs[ref] = sha
    end
    local sha = refs["refs/tags/" .. revision .. "^{}"] or refs["refs/tags/" .. revision]
    return sha or fail(("cannot resolve %s at %s"):format(url, revision))
end

local lines = vim.fn.readfile(toml_path)
local repo, revision_line
for i, line in ipairs(lines) do
    repo = line:match('^repo = "([^"]+)"') or repo
    if line:match("^revision = ") then
        revision_line = i
    end
    local entries = line:match("^parsers = {(.*)}")
    if entries then
        local url = "https://github.com/" .. repo
        local revision
        for name, location in entries:gmatch('([%w_]+) = "([^"]*)"') do
            local info = parsers[name] and parsers[name].install_info
            if info then
                if info.url ~= url or (info.location or ".") ~= location then
                    fail(("%s moved to %s (%s); update tree-sitter.toml by hand"):format(
                        name, info.url, info.location or "."))
                end
                if revision and revision ~= info.revision then
                    fail(("%s pins differing revisions for its parsers"):format(repo))
                end
                revision = info.revision
            end
        end
        if revision then
            lines[revision_line] = ('revision = "%s"'):format(resolve(url, revision))
        else
            print(("%s is not provided by nvim-treesitter; review its pin by hand"):format(repo))
        end
        repo, revision_line = nil, nil
    end
end

vim.fn.writefile(lines, toml_path)
