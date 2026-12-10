-- Run with: nvim --headless -u NONE -l <path-to-this-file>
local plugin = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
package.path = plugin .. "/lua/?.lua;" .. plugin .. "/lua/?/init.lua;" .. package.path

local clipboard = {}
vim.g.clipboard = {
    name = "Workflow test clipboard",
    copy = {
        ["+"] = function(lines) clipboard = lines end,
        ["*"] = function(lines) clipboard = lines end,
    },
    paste = {
        ["+"] = function() return { clipboard, "v" } end,
        ["*"] = function() return { clipboard, "v" } end,
    },
}

local cases = 0
local function fixture(off_pr_branch)
    cases = cases + 1
    package.loaded["git-review"] = nil
    package.loaded["git-review.workflow"] = nil
    local env = {
        root = vim.fn.getcwd(), branch = "feature", head = string.rep("a", 40),
        notices = {}, actions = {}, requests = {}, commands = {}, confirmations = {},
    }
    env.pr = {
        number = 1, url = "https://github.com/example/repo/pull/1",
        headRefOid = env.head, baseRefOid = string.rep("b", 40), headRefName = env.branch,
    }
    if off_pr_branch then
        env.pr.headRefOid = string.rep("c", 40)
        env.pr.headRefName = "another-feature"
    end
    vim.cmd.tabnew()
    env.buf = vim.api.nvim_get_current_buf()
    env.file = env.root .. "/review-workflow-test-" .. cases .. ".lua"
    vim.api.nvim_buf_set_name(env.buf, env.file)
    env.file = vim.api.nvim_buf_get_name(env.buf)
    vim.api.nvim_buf_set_lines(env.buf, 0, -1, false, { "one", "two", "three", "four", "five" })
    vim.bo.modified = false
    vim.notify = function(message) env.notices[#env.notices + 1] = message end
    vim.ui.select = function(items, opts, callback)
        if opts.format_item then
            env.picker = { items = items, opts = opts, callback = callback }
        else
            env.confirmations[#env.confirmations + 1] = { prompt = opts.prompt, callback = callback }
        end
    end
    vim.system = function(command)
        local result = { code = 0, stdout = "", stderr = "" }
        local text = table.concat(command, " ")
        if command[1] == "git" then
            if command[2] == "rev-parse" then
                result.stdout = env.root .. "\n" .. env.branch .. "\n"
            elseif command[4] == "rev-parse" then
                result.stdout = env.head .. "\n" .. env.branch .. "\n"
            elseif command[4] == "show" then
                result.stdout = "one\ntwo\nthree\nfour\nfive\n"
            elseif command[4] == "diff" then
                result.code = env.dirty and 1 or 0
            else
                error("Unexpected Git command: " .. text)
            end
        elseif command[1] == "gh" then
            env.requests[#env.requests + 1] = command
            if command[2] == "pr" then
                if env.missing_pr then
                    result.code, result.stderr = 1, "no pull requests found"
                else
                    result.stdout = vim.json.encode(env.pr)
                end
            elseif command[2] == "repo" then
                result.stdout = "https://github.com/example/repo\n"
            elseif command[3] == "graphql" then
                if text:find("files(first:", 1, true) then
                    if env.files_error then
                        result.code, result.stderr = 1, "files unavailable"
                    else
                        local pages = {}
                        for _, nodes in ipairs(env.file_pages or { {} }) do
                            pages[#pages + 1] = {
                                data = { repository = { pullRequest = { files = { nodes = nodes } } } },
                            }
                        end
                        result.stdout = vim.json.encode(pages)
                    end
                else
                    result.stdout = vim.json.encode({ {
                        data = { repository = { pullRequest = { latestOpinionatedReviews = { nodes = {} } } } },
                    } })
                end
            else
                error("Unexpected GitHub command: " .. text)
            end
        else
            error("Unexpected external command: " .. text)
        end
        return { wait = function() return result end }
    end
    package.loaded["async"] = {
        await = function(_, fn, ...) return fn(...):wait() end,
    }
    package.loaded["ghlite.task"] = {
        run = function(callback) return callback() end,
    }
    package.loaded["ghlite.ui"] = {
        schedule = function()
            if env.on_schedule then
                local callback = env.on_schedule
                env.on_schedule = nil
                callback()
            end
        end,
    }
    package.loaded["ghlite.system"] = {
        run_result = function(command)
            assert(command[1] == "git" and command[4] == "cat-file")
            return { code = 0 }
        end,
    }
    package.loaded["git-review.description"] = { view = function() end }
    env.load_snapshot = function(buf)
        local function finish()
            if not vim.api.nvim_buf_is_valid(buf) then
                return
            end
            vim.bo[buf].modifiable = true
            vim.bo[buf].readonly = false
            vim.api.nvim_buf_set_lines(buf, 0, -1, false,
                env.snapshot_lines or { "one", "two", "three", "four", "five" })
            vim.bo[buf].modified = false
            vim.bo[buf].modifiable = false
            vim.bo[buf].readonly = true
            vim.api.nvim_exec_autocmds("User", {
                pattern = "CodeDiffVirtualFileLoaded", data = { buf = buf },
            })
        end
        if env.hold_snapshots then
            env.finish_snapshot = finish
        else
            vim.schedule(finish)
        end
    end
    package.loaded["codediff.core.virtual_file"] = {
        parse_url = function() end,
        create_url = function(root, revision, path)
            return "codediff://" .. root .. "/" .. revision .. "/" .. path
        end,
        refresh_buffer = function(buf) env.load_snapshot(buf) end,
    }
    vim.api.nvim_create_autocmd("BufReadCmd", {
        group = vim.api.nvim_create_augroup("ReviewWorkflowTestSnapshots", { clear = true }),
        pattern = "codediff://*",
        callback = function(args)
            vim.bo[args.buf].buftype = "nowrite"
            vim.bo[args.buf].bufhidden = "wipe"
            env.load_snapshot(args.buf)
        end,
    })
    package.loaded["ghlite.config"] = { s = {} }
    package.loaded["ghlite.gh"] = {}
    local state = { comments_list = {} }
    package.loaded["ghlite.state"] = state
    package.loaded["ghlite.utils"] = {
        get_comment = function(_, _, _, _, _, send)
            vim.cmd.new()
            vim.bo.buftype = "nofile"
            env.send = send
        end,
    }
    local comments = {
        load_comments_only = function(number)
            state.comments_pr_number = number
            if env.no_comments then
                state.comments_list = {}
                return
            end
            state.comments_list = {
                [vim.fs.normalize(env.file)] = env.threads or { {
                    line = 3, content = "Review this line",
                    comments = { { user = "reviewer", body = "Review this line" } },
                } },
            }
        end,
        load_comments_on_buffer = function() end,
        get_conversations = function(filename, line)
            return vim.tbl_filter(function(thread) return thread.line == line end,
                state.comments_list[filename] or {})
        end,
        load_comments_on_visible_buffers = function()
            require("ghlite.comments").load_comments_on_buffer(env.buf)
        end,
    }
    for _, action in ipairs({ "comment_on_line", "update_comment", "delete_comment", "resolve_comment", "unresolve_comment" }) do
        comments[action] = function()
            env.actions[#env.actions + 1] = action
            env.action_buf = vim.api.nvim_get_current_buf()
            env.action_line = vim.api.nvim_win_get_cursor(0)[1]
            if action == "comment_on_line" or action == "update_comment" then
                require("ghlite.utils").get_comment(nil, nil, nil, nil, nil, function(input)
                    env.posted = input
                end)
            end
        end
    end
    package.loaded["ghlite.comments"] = comments
    for _, command in ipairs({ "GHLitePRStartReview", "GHLitePRSubmitReview", "GHLitePRApprove", "GHLitePRDiscardReview" }) do
        vim.api.nvim_create_user_command(command, function()
            env.commands[#env.commands + 1] = command
        end, { force = true })
    end
    env.workflow = require("git-review.workflow")
    env.workflow.setup()
    env.review = require("git-review")
    env.review.setup_ghlite()
    return env
end

local function check_notice(env, text)
    assert(env.notices[#env.notices] and env.notices[#env.notices]:find(text, 1, true),
        vim.inspect(env.notices))
end

local files_env = fixture()
files_env.file_pages = {
    { { path = "first.lua", additions = 3, deletions = 1 } },
    { { path = "second.lua", additions = 0, deletions = 4 } },
}
package.loaded["git-review.description"].open = function(pr) files_env.opened_pr = pr end
files_env.review.select_pr(files_env.pr.url)
assert(vim.deep_equal(files_env.opened_pr.files, { files_env.file_pages[1][1], files_env.file_pages[2][1] }))
local files_request = files_env.requests[#files_env.requests]
assert(vim.tbl_contains(files_request, "--paginate") and vim.tbl_contains(files_request, "--slurp"))

files_env = fixture()
files_env.files_error = true
package.loaded["git-review.description"].open = function(pr) files_env.opened_pr = pr end
files_env.review.select_pr(files_env.pr.url)
assert(files_env.opened_pr and files_env.opened_pr.files == nil)
check_notice(files_env, "Could not load PR files: files unavailable")

local env = fixture()
env.workflow.comment("toggle")
assert(env.workflow.target().implicit and env.workflow.valid(env.workflow.target()))
assert(env.workflow.target().root == vim.fs.normalize(env.root),
    "Review roots must match CodeDiff's normalized repository paths")
vim.wait(10)
assert(#vim.diagnostic.get(env.buf) == 1, "Standalone toggle must render comments")
assert(#require("ghlite.comments").get_conversations(env.file, 3) == 1,
    "Native buffer paths must match normalized GitHub comment paths")
vim.api.nvim_win_set_cursor(0, { 3, 0 })
env.workflow.comment("open")
assert(vim.api.nvim_get_current_buf() ~= env.buf, "Standalone open must display the comment")
vim.cmd.close()
local requests = #env.requests
env.workflow.comment("toggle")
check_notice(env, "PR comments hidden")
assert(#env.requests == requests, "Hiding annotations must not require a GitHub request")

for _, resolved in ipairs({ false, true }) do
    env = fixture()
    env.threads = { {
        start_line = 2, line = 3, resolved = resolved, content = "Thread content",
        comments = {
            { user = "reviewer", updated_at = "2026-11-04T20:00:00Z", body = "First line\r\nSecond line" },
            { user = "author", updated_at = "2026-11-04T20:01:00Z", body = "@reviewer is body text", pending = true },
        },
    } }
    env.workflow.comment("toggle")
    vim.wait(10)
    local namespaces = vim.api.nvim_get_namespaces()
    local signs = vim.api.nvim_buf_get_extmarks(env.buf, namespaces["nvim.GHLiteNamespace.diagnostic.signs"],
        0, -1, { details = true })
    local previews = vim.api.nvim_buf_get_extmarks(env.buf, namespaces["nvim.GHLiteNamespace.diagnostic.virtual_text"],
        0, -1, { details = true })
    assert(#signs == 1 and signs[1][4].sign_text:match("^C"), "Every thread must retain its gutter sign")
    assert(#previews == (resolved and 0 or 1), "Only unresolved threads should have inline previews")
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    env.workflow.comment("open")
    local popup = vim.api.nvim_get_current_buf()
    local lines = vim.api.nvim_buf_get_lines(popup, 0, -1, false)
    local text = table.concat(lines, "\n")
    assert(text:find("First line\nSecond line", 1, true), "Comment bodies must retain their line breaks")
    assert(text:find("@author [pending]  2026-11-04T20:01:00Z", 1, true))
    assert(text:find("Lines 2-3", 1, true), "Multi-line thread ranges must remain visible")
    local marks = vim.api.nvim_buf_get_extmarks(popup, vim.api.nvim_get_namespaces()["git-review.comments"],
        0, -1, { details = true })
    local authors, metadata, status = 0, 0, false
    for _, mark in ipairs(marks) do
        local row, col, details = mark[2], mark[3], mark[4]
        if details.hl_group == "GitReviewCommentAuthor" then
            authors = authors + 1
            assert(lines[row + 1]:sub(col + 1, details.end_col) == (authors == 1 and "@reviewer" or "@author"))
        elseif details.hl_group == "GitReviewCommentMeta" then
            metadata = metadata + 1
        elseif details.hl_group == (resolved and "GitReviewCommentResolved" or "GitReviewCommentOpen") then
            status = true
        end
        assert(lines[row + 1] ~= "@reviewer is body text",
            "Body text must not be mistaken for metadata: " .. vim.inspect({ lines = lines, mark = mark }))
    end
    assert(authors == 2 and metadata == 3 and status, "Authors, metadata, and thread status must have distinct highlights")
    assert(vim.wo.winhighlight:find("Normal:GitReviewCommentBody", 1, true))
    vim.cmd.close()
end

env = fixture()
env.threads = {
    { line = 3, content = "Resolved thread", resolved = true,
        comments = { { user = "reviewer", body = "Resolved thread" } } },
    { line = 3, content = "Open thread",
        comments = { { user = "reviewer", body = "Open thread" } } },
}
env.workflow.comment("toggle")
vim.wait(10)
local virtual_ns = vim.api.nvim_get_namespaces()["nvim.GHLiteNamespace.diagnostic.virtual_text"]
local function inline_text()
    return vim.inspect(vim.api.nvim_buf_get_extmarks(env.buf, virtual_ns, 0, -1, { details = true }))
end
assert(inline_text():find("Open thread", 1, true) and not inline_text():find("Resolved thread", 1, true))
env.threads[1].resolved = false
require("ghlite.comments").load_comments_on_buffer(env.buf)
vim.wait(10)
local _, count = inline_text():gsub('"C", "DiagnosticVirtualTextInfo"', "")
assert(count == 2, "Reviews sharing a line must both contribute to the inline preview")
env.threads[2].resolved = true
require("ghlite.comments").load_comments_on_buffer(env.buf)
vim.wait(10)
assert(inline_text():find("Resolved thread", 1, true) and not inline_text():find("Open thread", 1, true),
    "Resolving a thread must hide its preview without hiding reopened threads")

env = fixture()
env.workflow.comment("toggle")
vim.wait(10)
vim.api.nvim_win_set_cursor(0, { 3, 0 })
env.workflow.comment("open")
local reply = vim.fn.maparg("\\ca", "n", false, true).callback
assert(reply, "The comment popup must offer the reply mapping")
vim.api.nvim_win_set_cursor(0, { 1, 0 })
reply()
assert(env.actions[1] == "comment_on_line" and env.action_buf == env.buf and env.action_line == 3,
    "Reply must use the source line rather than the popup cursor")
assert(env.send, "Reply must open a draft")

env = fixture()
env.workflow.comment("toggle")
vim.wait(10)
vim.api.nvim_win_set_cursor(0, { 3, 0 })
env.workflow.comment("open")
reply = vim.fn.maparg("\\ca", "n", false, true).callback
vim.api.nvim_buf_set_lines(env.buf, 0, 0, false, { "changed" })
reply()
assert(#env.actions == 0, "Reply must not use a changed source")
check_notice(env, "Comment source changed")
vim.cmd.close()
vim.bo[env.buf].modified = false

env = fixture()
vim.fn.setqflist({}, " ", { title = "Unrelated list", items = {} })
env.workflow.comment("toggle")
local source_win = vim.api.nvim_get_current_win()
env.workflow.comment("list")
assert(#env.picker.items == 1 and env.picker.items[1].lnum == 3)
local label = env.picker.opts.format_item(env.picker.items[1])
assert(label:find("review%-workflow%-test") and label:find("Review this line", 1, true))
assert(vim.fn.getqflist({ title = 0 }).title == "Unrelated list", "Picker must not replace quickfix")
vim.api.nvim_buf_set_lines(env.buf, 0, 0, false, { "inserted locally" })
local picker_win = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
    relative = "editor", row = 1, col = 1, width = 20, height = 1,
})
env.picker.callback(env.picker.items[1])
assert(vim.api.nvim_get_current_win() == source_win, "Picker must jump in the window that opened it")
vim.api.nvim_win_close(picker_win, true)
assert(vim.api.nvim_get_current_buf() == env.buf and vim.bo.modifiable and vim.bo.modified,
    "Picker must reuse the editable buffer without losing unsaved changes")
assert(vim.api.nvim_win_get_cursor(0)[1] == 4, "Picker must map anchors against current buffer contents")
env.workflow.comment("list_window")
assert(vim.fn.getqflist({ title = 0 }).title == "PR review comments")
local item = vim.fn.getqflist()[1]
assert(item.bufnr == env.buf and item.lnum == 4, "Persistent list must also use the mapped working file")
local list_win = vim.fn.getqflist({ winid = 0 }).winid
vim.cmd.wincmd("p")
assert(vim.api.nvim_win_is_valid(list_win), "Persistent list must stay open when focus leaves it")
vim.cmd.cclose()
env.workflow.comment("yank")
assert(vim.fn.getreg("+"):find("Review this line", 1, true))
vim.api.nvim_win_set_cursor(0, { 1, 0 })
env.workflow.comment("next")
assert(vim.api.nvim_win_get_cursor(0)[1] == 4)
vim.api.nvim_win_set_cursor(0, { 6, 0 })
env.workflow.comment("prev")
assert(vim.api.nvim_win_get_cursor(0)[1] == 4)
vim.bo[env.buf].modified = false

env = fixture()
env.threads = { {
    start_line = 2, line = 3, content = "Review this range",
    comments = { { user = "reviewer", body = "Review this range" } },
} }
vim.api.nvim_buf_set_lines(env.buf, 1, 2, false, { "edited locally" })
env.workflow.comment("list")
env.picker.callback(env.picker.items[1])
assert(vim.api.nvim_get_current_buf() == env.buf and vim.api.nvim_win_get_cursor(0)[1] == 3,
    "An edited range must use its nearest working-file anchor")
check_notice(env, "anchor is approximate")
env.workflow.comment("list_window")
item = vim.fn.getqflist()[1]
assert(item.bufnr == env.buf and item.lnum == 3 and item.text:find("approximate local anchor", 1, true))
vim.cmd.cclose()
vim.bo[env.buf].modified = false

env = fixture(true)
env.hold_snapshots = true
env.workflow.comment("list")
env.picker.callback(env.picker.items[1])
assert(vim.api.nvim_buf_get_name(0) == env.picker.items[1].filename,
    "A different checkout must use the PR snapshot even when the file contents match")
assert(vim.api.nvim_buf_line_count(0) == 1)
vim.api.nvim_exec_autocmds("User", {
    pattern = "CodeDiffVirtualFileLoaded", data = { buf = env.buf },
})
assert(vim.api.nvim_win_get_cursor(0)[1] == 1)
env.finish_snapshot()
assert(vim.api.nvim_win_get_cursor(0)[1] == 3)
assert(vim.bo.readonly and not vim.bo.modifiable)
assert(#vim.api.nvim_get_autocmds({ group = "GitReviewCommentJump" }) == 0)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
env.workflow.comment("list")
env.picker.callback(env.picker.items[1])
assert(vim.api.nvim_win_get_cursor(0)[1] == 1)
env.finish_snapshot()
assert(vim.api.nvim_win_get_cursor(0)[1] == 3, "Already-loaded snapshots must still jump correctly")

env = fixture(true)
env.hold_snapshots = true
env.workflow.comment("list")
env.picker.callback(env.picker.items[1])
vim.api.nvim_set_current_buf(env.buf)
env.finish_snapshot()
assert(vim.api.nvim_get_current_buf() == env.buf and vim.api.nvim_win_get_cursor(0)[1] == 1)
assert(#vim.api.nvim_get_autocmds({ group = "GitReviewCommentJump" }) == 0)

env = fixture(true)
env.hold_snapshots = true
env.workflow.comment("list")
env.picker.callback(env.picker.items[1])
env.branch = "another-branch"
env.finish_snapshot()
assert(vim.api.nvim_win_get_cursor(0)[1] == 1)
check_notice(env, "Checkout or PR changed; reopen the comment picker")

env = fixture(true)
env.snapshot_lines = { "" }
env.workflow.comment("list")
env.picker.callback(env.picker.items[1])
assert(vim.wait(1000, function() return #env.notices > 0 end))
check_notice(env, "PR snapshot has no line 3")
assert(#vim.api.nvim_get_autocmds({ group = "GitReviewCommentJump" }) == 0)

env = fixture()
env.workflow.comment("list")
env.branch = "another-branch"
env.picker.callback(env.picker.items[1])
assert(vim.api.nvim_get_current_buf() == env.buf)
check_notice(env, "Checkout or PR changed; reopen the comment picker")

env = fixture()
env.workflow.comment("list")
env.picker.callback(nil)
assert(vim.api.nvim_get_current_buf() == env.buf)

env = fixture()
env.no_comments = true
env.workflow.comment("list")
assert(not env.picker)
check_notice(env, "No PR comments")
env.workflow.comment("list_window")
check_notice(env, "No PR comments")

for _, action in ipairs({ "add", "edit" }) do
    env = fixture()
    env.workflow.comment(action)
    assert(env.send and env.workflow.valid(env.workflow.target()))
    env.send("Draft without an open review")
    assert(env.posted == "Draft without an open review", "Standalone drafts must have a valid PR target")
    env.branch = "another-branch"
    env.send("Retain this draft")
    assert(env.posted == "Draft without an open review")
    check_notice(env, "Not sent")
    assert(vim.api.nvim_get_current_line() == "Retain this draft")
end

for _, action in ipairs({ "delete", "resolve", "unresolve" }) do
    env = fixture()
    env.workflow.comment(action)
    if action == "delete" then
        assert(#env.actions == 0 and #env.confirmations == 1)
        env.confirmations[1].callback("Confirm")
    end
    assert(#env.actions == 1)
end

for _, action in ipairs({ "start", "submit", "approve", "discard" }) do
    env = fixture()
    env.workflow.review(action)
    if action == "discard" then
        assert(#env.commands == 0 and #env.confirmations == 1)
        env.confirmations[1].callback("Confirm")
    end
    assert(#env.commands == 1 and env.workflow.valid(env.workflow.target()))
end

env = fixture()
env.workflow.comment("delete")
env.branch = "another-branch"
env.confirmations[1].callback("Confirm")
assert(#env.actions == 0)
check_notice(env, "Review or active pane changed")

env = fixture()
env.workflow.comment("delete")
env.dirty = true
env.confirmations[1].callback("Confirm")
assert(#env.actions == 0)
check_notice(env, "PR comments require no tracked changes")

env = fixture()
env.workflow.review("discard")
env.head = string.rep("c", 40)
env.confirmations[1].callback("Confirm")
assert(#env.commands == 0)
check_notice(env, "Checkout or PR changed")

env = fixture()
env.workflow.comment("delete")
env.confirmations[1].callback("Cancel")
assert(#env.actions == 0)

env = fixture()
env.workflow.set_target("pr", env.root, env.pr.url)
env.workflow.comment("toggle")
assert(not env.workflow.target().implicit)
assert(env.requests[1][4] == env.pr.url, "Explicit PR selections must be preserved")

env = fixture()
env.workflow.comment("toggle")
env.branch, env.pr.headRefName = "another-branch", "another-branch"
env.pr.number, env.pr.url = 2, "https://github.com/example/repo/pull/2"
env.workflow.comment("toggle")
assert(env.workflow.target().url == env.pr.url and env.workflow.target().branch == env.branch)
check_notice(env, "PR comments enabled")
assert(env.requests[4][4] == "--json", "Implicit targets must rediscover the checked-out branch's PR")

env = fixture()
env.missing_pr = true
env.workflow.comment("toggle")
assert(not env.workflow.target())
check_notice(env, "Could not resolve the current branch's PR")

env = fixture()
env.dirty = true
env.workflow.comment("add")
assert(not env.send)
check_notice(env, "PR comments require no tracked changes")
env.workflow.comment("toggle")
assert(env.workflow.target(), "Read-only comment actions must still work with local changes")

env = fixture()
env.on_schedule = function() env.branch = "another-branch" end
env.workflow.comment("toggle")
assert(not env.workflow.target())
check_notice(env, "active pane or checkout changed")

env = fixture()
env.on_schedule = function() env.workflow.set_target("local", env.root) end
env.workflow.comment("toggle")
assert(env.workflow.target().kind == "local")
check_notice(env, "Review target changed")

env = fixture()
package.loaded["lazy"] = { load = function() end }
local renders = 0
package.loaded["review.marks"] = {
    clear_all = function() end, refresh = function() end,
    render_plain_buffer = function() renders = renders + 1 end,
}
package.loaded["review.store"] = {
    reset = function() end, load = function() end, get_all = function() return {} end,
}
package.loaded["review.reviewed"] = { reset = function() end }
package.loaded["review.comments"] = {}
package.loaded["codediff.ui.lifecycle"] = { get_session = function() end }
env.workflow.set_target("local", env.root)
env.workflow.comment("list")
assert(#env.requests == 0)
check_notice(env, "No local comments")
env.workflow.comment("toggle")
env.workflow.comment("toggle")
assert(renders == 1 and #env.requests == 0)
env.workflow.review("start")
check_notice(env, "Local feedback round ready")
assert(#env.requests == 0)
local local_comments = {
    { file = vim.fs.relpath(env.root, env.file), line = 3, side = "old", text = "Local line comment", resolved = true },
    { file = vim.fs.relpath(env.root, env.file), line = 0, text = "File comment" },
}
package.loaded["review.store"].get_all = function() return local_comments end
package.loaded["review.store"].get_at_line = function() return local_comments[1] end
package.loaded["review.hooks"] = { get_cursor_position = function() return local_comments[1].file, 3, "old" end }
env.workflow.comment("open")
assert(vim.api.nvim_get_current_line():find("[Resolved]", 1, true), "Resolved local comments must still open")
vim.cmd.close()
env.workflow.comment("list")
assert(#env.picker.items == 2 and env.picker.opts.format_item(local_comments[1]):find("Resolved", 1, true))
env.picker.callback(local_comments[1])
assert(vim.api.nvim_get_current_line():find("[Resolved]", 1, true))
vim.cmd.close()
env.workflow.comment("list_window")
local local_list = vim.fn.getqflist()
assert(vim.fn.getqflist({ title = 0 }).title == "Local review comments")
assert(#local_list == 2 and local_list[1].lnum == 1 and local_list[2].lnum == 3)
assert(local_list[2].text:find("~3", 1, true) and local_list[2].text:find("Local line comment", 1, true))
assert(vim.api.nvim_buf_get_name(local_list[2].bufnr) == env.file)
vim.cmd.cclose()
assert(#env.requests == 0)
env.branch = "another-branch"
env.workflow.comment("toggle")
assert(#env.requests == 0)
check_notice(env, "Repository or branch changed")

env = fixture()
package.loaded["review.store"].get_at_line = function() end
package.loaded["review.store"].get_file_comment = function() end
package.loaded["review.hooks"].get_cursor_position = function()
    return vim.fs.relpath(env.root, env.file), vim.api.nvim_win_get_cursor(0)[1], "new"
end
env.workflow.comment("toggle")
vim.api.nvim_buf_set_lines(env.buf, 2, 3, false, { "edited locally" })
require("ghlite.comments").load_comments_on_buffer_by_filename(env.buf, env.file)
vim.wait(10)
vim.api.nvim_win_set_cursor(0, { 3, 0 })
local diagnostic = vim.diagnostic.get(env.buf)[1]
assert(diagnostic and diagnostic.user_data.approximate, "Edited line must display an approximate PR anchor")
env.workflow.set_target("local", env.root)
local local_target = vim.deepcopy(env.workflow.target())
requests = #env.requests
env.workflow.comment("open")
assert(vim.api.nvim_get_current_buf() ~= env.buf, "Local review must open visible PR threads on edited lines")
local popup = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
assert(popup:find("Review this line", 1, true) and popup:find("Approximate display anchor", 1, true))
assert(#env.requests == requests and #env.actions == 0, "Opening a visible PR thread must not fetch or post")
assert(vim.deep_equal(local_target, env.workflow.target()), "Reading PR comments must preserve the local review target")
assert(vim.fn.maparg("\\ca", "n", false, true).buffer ~= 1,
    "A PR thread opened during local review must not expose the PR reply mapping")
vim.fn.maparg("<Esc>", "n", false, true).callback()
assert(vim.api.nvim_get_current_buf() == env.buf)
package.loaded["review.store"].get_at_line = function() return local_comments[1] end
env.workflow.comment("open")
assert(vim.api.nvim_get_current_line():find("[Resolved]", 1, true), "Local comments must take precedence")
vim.cmd.close()
package.loaded["review.store"].get_at_line = function() end
vim.api.nvim_win_set_cursor(0, { 1, 0 })
env.workflow.comment("open")
assert(vim.api.nvim_get_current_buf() == env.buf)
check_notice(env, "No comment at cursor")
vim.api.nvim_win_set_cursor(0, { 3, 0 })
env.review.toggle_comments()
env.workflow.comment("open")
assert(vim.api.nvim_get_current_buf() == env.buf, "Hidden PR comments must not be opened")
check_notice(env, "No comment at cursor")
vim.bo[env.buf].modified = false

env = fixture()
local gh_mock, graphql_calls, rest_calls = package.loaded["ghlite.gh"], {}, {}
gh_mock.update_comment = function(id, body)
    rest_calls[#rest_calls + 1] = { "update", id, body }
    return id == 404 and { message = "Not Found" } or { body = body }
end
gh_mock.delete_comment = function(id)
    rest_calls[#rest_calls + 1] = { "delete", id }
    return id == 404 and '{"message":"Not Found"}' or ""
end
local pending_review
package.loaded["ghlite.pr_utils"] = { active_pending_review = function() return pending_review end }
package.loaded["ghlite.system"].run_result = function(command)
    local query = command[5]:sub(#"query=" + 1)
    graphql_calls[#graphql_calls + 1] = command
    local data
    if query:find("node(id: $id)", 1, true) then
        assert(command[7] == "id=REVIEW")
        data = { node = { comments = { nodes = { { id = "PRRC_7", databaseId = 7 } } } } }
    elseif query:find("updatePullRequestReviewComment", 1, true) then
        data = { updatePullRequestReviewComment = {
            pullRequestReviewComment = { body = "edited", updatedAt = "2026-01-01T00:00:00Z" } } }
    else
        assert(query:find("deletePullRequestReviewComment", 1, true))
        data = { deletePullRequestReviewComment = {} }
    end
    return { code = 0, stdout = vim.json.encode({ data = data }) }
end
env.review.setup_ghlite()
require("ghlite.state").selected_PR = { number = 42 }
assert(gh_mock.update_comment(7, "edited").body == "edited" and rest_calls[1][2] == 7,
    "Without a pending review, comments use REST")
rest_calls = {}
pending_review = { node_id = "REVIEW" }
local updated = gh_mock.update_comment(7, "edited")
assert(updated.body == "edited" and updated.updated_at == "2026-01-01T00:00:00Z" and #rest_calls == 0,
    "Pending comments must be updated through GraphQL")
local mutation = graphql_calls[#graphql_calls]
assert(vim.tbl_contains(mutation, "id=PRRC_7") and vim.tbl_contains(mutation, "body=edited"))
gh_mock.delete_comment(7)
assert(#rest_calls == 0 and graphql_calls[#graphql_calls][5]:find("deletePullRequestReviewComment", 1, true))
assert(gh_mock.update_comment(8, "published").body == "published" and rest_calls[1][2] == 8,
    "Published comments use REST")
assert(gh_mock.update_comment(404, "x").errors, "REST failures must be reported as errors")
assert(not pcall(gh_mock.delete_comment, 404), "REST delete failures must raise")
package.loaded["ghlite.system"].run_result = function() return { code = 1, stdout = "", stderr = "boom" } end
assert(not pcall(gh_mock.update_comment, 7, "x"), "GraphQL failures must raise")

print("Passed " .. cases .. " standalone PR workflow scenarios")
