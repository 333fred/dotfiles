-- Run with: nvim --headless -u NONE -l <path-to-this-file>
local plugin = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
package.path = plugin .. "/lua/?.lua;" .. plugin .. "/lua/?/init.lua;" .. package.path
local hotlist = require("git-review.hotlist")

local notifications_endpoint = "repos/{owner}/{repo}/notifications?all=true&per_page=100"
local base = "repos/example/repo"

local function connection(nodes, more)
    return { pageInfo = { hasNextPage = more or false }, nodes = nodes or {} }
end

local function fixture()
    local env = {
        responses = {}, requests = {}, graphql = {}, items = {}, errors = {}, refreshed = {},
        prs = {}, team = connection({ { login = "333fred" }, { login = "teammate" } }),
        ide = connection({ { login = "ide-member" } }), pending = 0,
    }
    env.ctx = {
        git_root = function() return "/checkout" end,
        async = { schedule = function(_, fn) return fn() end },
    }
    env.responses[notifications_endpoint] = { {} }
    package.loaded["snacks.util.spawn"] = {
        new = function(opts)
            assert(opts.cmd == "gh" and opts.cwd == "/checkout")
            local args, data = opts.args, nil
            env.pending = env.pending + 1
            if args[2] == "graphql" then
                local query = args[4]:sub(#"query=" + 1)
                assert(args[6] == "owner=example" and args[8] == "name=repo")
                assert(args[10] == (query:find("$viewer", 1, true) and "viewer=333fred" or nil))
                env.graphql[#env.graphql + 1] = { query = query, concurrent = env.pending }
                data = { data = { repository = {} } }
                for number in query:gmatch("pullRequest%(number: (%d+)%)") do
                    data.data.repository["pr" .. number] = env.prs[tonumber(number)] or vim.NIL
                end
                if query:find("roslyn-compiler", 1, true) then
                    data.data.organization = {
                        compiler = { members = env.team },
                        ide = env.ide and { members = env.ide } or vim.NIL,
                    }
                end
                data = not env.graphql_failure and data
            elseif args[2] == "user" then
                env.requests[#env.requests + 1] = "user"
                data = not env.user_failure and { login = "333Fred" }
            else
                local endpoint = args[2]
                env.requests[#env.requests + 1] = endpoint
                assert(args[3] == "--paginate" and args[4] == "--slurp")
                if args[5] then
                    assert(args[5] == "-H" and args[6] == "Accept: application/vnd.github.html+json")
                end
                data = env.responses[endpoint]
                assert(data ~= nil, "Unexpected request: " .. endpoint)
            end
            local proc = {}
            function proc:wait() env.pending = env.pending - 1 return self end
            function proc:failed() return data == false end
            function proc:json() return vim.deepcopy(data) end
            function proc:debug(o) env.errors[#env.errors + 1] = o end
            return proc
        end,
    }
    package.loaded["snacks.gh.item"] = {
        new = function(pr, opts)
            assert(opts.repo == "example/repo" and opts.type == "pr")
            return pr
        end,
    }
    package.loaded["snacks.gh.api"] = {
        refresh = function(item) env.refreshed[#env.refreshed + 1] = item end,
    }
    function env:add(number, time, state)
        local pages = self.responses[notifications_endpoint]
        pages[#pages + 1] = { {
            unread = true, updated_at = time, repository = { full_name = "example/repo" },
            subject = { type = "PullRequest", url = "https://api.github.com/" .. base .. "/pulls/" .. number },
        } }
        self.prs[number] = {
            number = number, state = state or "OPEN", title = "PR " .. number, isDraft = false,
            author = { login = "author" }, url = "https://github.com/example/repo/pull/" .. number,
            labels = connection({ { name = "Area-Compilers" } }),
            latestOpinionatedReviews = connection(), reviews = connection(), comments = connection(),
            viewerReviews = { totalCount = 0 }, viewerDecisionReviews = { totalCount = 0 },
            timelineItems = { nodes = {} },
        }
        return self.prs[number]
    end
    function env:run(filtered)
        hotlist.finder({}, self.ctx, filtered)(function(item) self.items[#self.items + 1] = item end)
        local numbers = {}
        for _, item in ipairs(self.items) do
            numbers[#numbers + 1] = item.number
        end
        return numbers
    end
    return env
end

local function review(user, state)
    return { author = user and { login = user } or vim.NIL, state = state }
end
local function comment(user)
    return { author = { login = user } }
end

local env = fixture()
env:add(1, "2026-01-03T00:00:00Z")
env:add(2, "2026-01-01T00:00:00Z")
env:add(3, "2026-01-02T00:00:00Z", "CLOSED")
env:add(4, "2026-01-01T00:00:00Z")
env:add(2, "2026-01-04T00:00:00Z")
env.responses[notifications_endpoint][1] = {
    { unread = true, updated_at = "2026-01-01T00:00:00Z", subject = { type = "Issue" } },
}
env.responses[notifications_endpoint][2][1].unread = false
assert(vim.deep_equal(env:run(false), { 2, 4, 1 }), "Open PRs must be deduplicated and sorted by notification time")
assert(#env.errors == 0 and #env.refreshed == 3 and #env.graphql == 1 and #env.requests == 1)
assert(env.items[1].notification_time == "2026-01-04T00:00:00Z")
assert(env.items[1].author.login == "author" and env.items[1].url == "https://github.com/example/repo/pull/2")
assert(env.items[1].labels[1].name == "Area-Compilers" and not env.items[1].isDraft)
assert(not env.graphql[1].query:find("reviews", 1, true) and not env.graphql[1].query:find("roslyn-compiler", 1, true),
    "Unfiltered notifications must not fetch team activity")

for _, filtered in ipairs({ true, false }) do
    env = fixture()
    local titles = {
        "Localized file check-in by OneLocBuild Task: Build definition ID 327: Build ID 3151958",
        "[release/dev16.11-vs-deps] Update dependencies from dotnet/arcade",
        "[main] Update dependencies from dotnet/arcade",
        "Fix localization test failures",
        "[main] Update dependencies from dotnet/runtime",
        "Fix arcade dependency update failures",
    }
    for number, title in ipairs(titles) do
        env:add(number, string.format("2026-01-%02dT00:00:00Z", number)).title = title
    end
    assert(vim.deep_equal(env:run(filtered), filtered and { 4, 5, 6 } or { 1, 2, 3, 4, 5, 6 }),
        "Filter automated localization and Arcade dependency updates from the hotlist only")
end

env = fixture()
env.team.nodes[#env.team.nodes + 1] = { login = "reviewer" }
for number = 1, 16 do
    env:add(number, string.format("2026-01-%02dT00:00:00Z", number))
end
local function rest(number, reviews, issue_comments, review_comments)
    env.responses[base .. "/pulls/" .. number .. "/reviews?per_page=100"] = reviews or { {} }
    env.responses[base .. "/issues/" .. number .. "/comments?per_page=100"] = issue_comments or { {} }
    env.responses[base .. "/pulls/" .. number .. "/comments?per_page=100"] = review_comments or { {} }
end
env.prs[1].latestOpinionatedReviews = connection({ review("outsider", "APPROVED") })
env.prs[1].comments = connection({ comment("outsider") })
env.prs[2].latestOpinionatedReviews = connection({ review("Teammate", "APPROVED") })
env.prs[2].reviews = connection({ review("teammate", "APPROVED"), review("reviewer", "COMMENTED") })
env.prs[3].latestOpinionatedReviews = connection({ review("teammate", "APPROVED"), review("reviewer", "APPROVED") })
env.prs[4].reviews = connection({ review("teammate", "COMMENTED") })
env.prs[5].latestOpinionatedReviews = connection({ review("teammate", "CHANGES_REQUESTED") })
env.prs[6].viewerReviews.totalCount = 1
env.prs[6].latestOpinionatedReviews = connection({ review("teammate", "APPROVED"), review("reviewer", "APPROVED") })
env.prs[7].latestOpinionatedReviews = connection({ review("teammate", "APPROVED"), review("reviewer", "CHANGES_REQUESTED") })
env.prs[8].reviews = connection({ review("teammate", "PENDING"), review(nil, "COMMENTED") })
env.prs[9].comments = connection({ comment("Teammate") })
env.prs[10].comments = connection({ comment("teammate"), comment("333FRED") })
env.prs[11].latestOpinionatedReviews = connection({ review("teammate", "APPROVED") }, true)
rest(11, { {
    { user = { login = "teammate" }, state = "APPROVED" }, { user = { login = "reviewer" }, state = "APPROVED" },
} })
env.prs[12].reviews = connection({ review("outsider", "COMMENTED") }, true)
rest(12, { {}, { { user = { login = "teammate" }, state = "COMMENTED" } } })
env.prs[13].comments = connection({ comment("outsider") }, true)
rest(13, nil, nil, { {}, { { user = { login = "outsider" } } } })
env.prs[14].comments = connection({ comment("teammate") }, true)
rest(14, { { { user = { login = "teammate" }, state = "COMMENTED" } } }, nil, { {}, { { user = { login = "333fred" } } } })
env.prs[15].comments = connection({}, true)
rest(15, { { { user = { login = "teammate" }, state = "COMMENTED" }, { user = { login = "333fred" }, state = "PENDING" } } })
env.prs[15].reviews = connection({ review("teammate", "COMMENTED") }, true)
env:add(17, "2026-01-17T00:00:00Z").reviews = connection({ review("teammate", "COMMENTED") }, true)
env.prs[16].latestOpinionatedReviews = connection({ review("teammate", "APPROVED") })
env.prs[16].reviews = connection({}, true)
assert(vim.deep_equal(env:run(true), { 1, 2, 6, 7, 8, 10, 13, 14, 15, 16 }),
    "Include PRs with viewer activity, no team activity, or exactly one current team approver")
assert(#env.errors == 0)
for _, request in ipairs(env.requests) do
    assert(request == notifications_endpoint or request == "user" or request:find("/1[1-5]/"),
        "Only undecided PRs with truncated activity may use REST: " .. request)
end

env = fixture()
for number = 1, 9 do
    env:add(number, string.format("2026-01-%02dT00:00:00Z", number))
end
local function mention(user)
    return '<a class="user-mention notranslate" href="https://github.com/' .. user .. '">@' .. user .. '</a>'
end
local function rest_comment(user, html, state)
    return { user = user and { login = user } or vim.NIL, body_html = html, state = state }
end
env.responses[notifications_endpoint][2][1].reason = "mention"
env.prs[1].author.login = "Teammate"
env.prs[1].bodyHTML = mention("333Fred")
env.responses[notifications_endpoint][3][1].reason = "mention"
env.prs[2].viewerReviews.totalCount = 1
env.prs[2].viewerDecisionReviews.totalCount = 1
env.responses[notifications_endpoint][4][1].reason = "review_requested"
env.responses[notifications_endpoint][5][1].reason = "mention"
env.ide = connection({}, true)
env.responses["orgs/dotnet/teams/roslyn-ide/members?per_page=100"] = { {}, { { login = "IDE-MEMBER" } } }
rest(3, nil, { {}, { rest_comment("ide-member", mention("333fred")) } })
rest(4, { { rest_comment("teammate", mention("333fred"), "PENDING") } },
    { { rest_comment("outsider", mention("333fred")) } }, { { rest_comment("teammate", mention("333fred")) } })
local duplicate = vim.deepcopy(env.responses[notifications_endpoint][4][1])
duplicate.reason = "mention"
duplicate.updated_at = "2026-01-05T00:00:00Z"
env.responses[notifications_endpoint][11] = { duplicate }
env.prs[4].viewerReviews.totalCount = 1
env.responses[notifications_endpoint][7][1].reason = "mention"
env.prs[6].viewerReviews.totalCount = 1
env.prs[6].reviews = connection({ review("333fred", "COMMENTED") })
rest(6, nil, { { rest_comment("teammate", mention("333fred")) } })
env.responses[notifications_endpoint][8][1].reason = "mention"
rest(7, nil, { { rest_comment("outsider", mention("333fred")) } })
env.responses[notifications_endpoint][9][1].reason = "mention"
rest(8, nil, { { rest_comment("teammate", '<code>@333fred</code> ' .. mention("333fred-other")) } })
env.responses[notifications_endpoint][10][1].reason = "mention"
rest(9, { { rest_comment("ide-member", mention("333fred"), "COMMENTED") } })
assert(vim.deep_equal(env:run(true), { 1, 2, 3, 4, 5, 6, 7, 8, 9 }))
assert(env.items[1].mentioned_unreviewed and not env.items[2].mentioned_unreviewed
    and env.items[3].mentioned_unreviewed and env.items[4].mentioned_unreviewed
    and not env.items[5].mentioned_unreviewed and env.items[6].mentioned_unreviewed
    and not env.items[7].mentioned_unreviewed and not env.items[8].mentioned_unreviewed
    and env.items[9].mentioned_unreviewed,
    "Star only mentions from either team without a review decision")
assert(env.graphql[1].query:find("states: [APPROVED, CHANGES_REQUESTED, DISMISSED]", 1, true))

env = fixture()
env:add(1, "2026-01-01T00:00:00Z")
env.responses[notifications_endpoint][2][1].reason = "mention"
env.responses[base .. "/issues/1/comments?per_page=100"] = false
assert(#env:run(true) == 0 and #env.errors == 1, "Mention lookup failures must be reported")

env = fixture()
env:add(1, "2026-01-01T00:00:00Z")
env.ide = false
local saved_notify = vim.notify
vim.notify = function(message, level)
    assert(message:find("roslyn-ide", 1, true) and level == vim.log.levels.ERROR)
    env.errors[#env.errors + 1] = message
end
assert(#env:run(true) == 0 and #env.errors == 1, "Missing team membership must be reported")
vim.notify = saved_notify

env = fixture()
for number = 1, 26 do
    env:add(number, string.format("2026-01-01T00:00:%02dZ", number))
end
assert(#env:run(true) == 26 and #env.graphql == 2 and env.graphql[2].concurrent == 2,
    "PRs must be fetched in concurrent batches")
assert(env.graphql[1].query:find("roslyn-compiler", 1, true) and not env.graphql[2].query:find("roslyn-compiler", 1, true))

env = fixture()
env:add(1, "2026-01-01T00:00:00Z").comments = connection({ comment("member") })
env.team = connection({ { login = "333fred" } }, true)
env.responses["orgs/dotnet/teams/roslyn-compiler/members?per_page=100"] = { { { login = "333fred" } }, { { login = "member" } } }
assert(#env:run(true) == 0 and #env.errors == 0, "Large teams must be fully paginated")

env = fixture()
local function event(user, time, kind)
    local who = user and { __typename = kind or "User", login = user } or vim.NIL
    return { author = who, createdAt = time }
end
for number = 1, 7 do
    local pr = env:add(number, string.format("2026-01-%02dT00:00:00Z", number))
    pr.viewerReviews.totalCount = 1
    env.responses[notifications_endpoint][number + 1][1].unread = number == 2
end
local tail = event("333Fred", "2026-01-02T00:00:00Z")
env.prs[1].timelineItems.nodes = { event("teammate", "2026-01-01T00:00:00Z"), tail }
env.prs[2].timelineItems.nodes = { tail }
env.prs[3].timelineItems.nodes = { tail, event("outsider", "2026-01-03T00:00:00Z") }
env.prs[4].timelineItems.nodes = { tail, event("azure-pipelines", "2026-01-03T00:00:00Z", "Bot") }
env.prs[5].timelineItems.nodes = {
    tail, { author = { __typename = "User", login = "333fred" }, state = "PENDING", createdAt = "2026-01-04T00:00:00Z" },
    { author = { __typename = "User", login = "teammate" }, state = "COMMENTED",
        createdAt = "2026-01-01T00:00:00Z", submittedAt = "2026-01-03T00:00:00Z" },
}
env.prs[6].timelineItems.nodes = { tail, { commit = { committedDate = "2026-01-03T00:00:00Z", author = { user = vim.NIL } } } }
env:add(7, "2026-01-08T00:00:00Z").viewerReviews.totalCount = 1
env.prs[7].timelineItems.nodes = { tail }
assert(vim.deep_equal(env:run(true), { 2, 3, 5, 6, 7 }),
    "Read notifications whose latest non-bot activity is the viewer's must be excluded")

for _, failure in ipairs({ notifications_endpoint, "user", "graphql", base .. "/pulls/1/reviews?per_page=100" }) do
    env = fixture()
    env:add(1, "2026-01-01T00:00:00Z").reviews = connection({}, true)
    env.responses[base .. "/pulls/1/reviews?per_page=100"] = { {} }
    env.responses[base .. "/issues/1/comments?per_page=100"] = { {} }
    env.responses[base .. "/pulls/1/comments?per_page=100"] = { {} }
    if failure == "graphql" then
        env.graphql_failure = true
    elseif failure == "user" then
        env.user_failure = true
    else
        env.responses[failure] = false
    end
    assert(#env:run(true) == 0 and #env.errors == 1, "Failed requests must report errors: " .. failure)
end

env = fixture()
assert(#env:run(true) == 0 and #env.errors == 0 and #env.graphql == 0, "An empty inbox needs no PR lookup")

env = fixture()
env.ctx.git_root = function() end
local notify = vim.notify
vim.notify = function(message, level)
    assert(message:find("Git repository", 1, true) and level == vim.log.levels.ERROR)
    env.errors[#env.errors + 1] = message
end
assert(#env:run(true) == 0 and #env.requests == 0 and #env.errors == 1)
vim.notify = notify

local opts
package.loaded["snacks.picker.source.gh"] = { format = function() return { { "PR" } } end }
Snacks = { picker = { gh_pr = function(value) opts = value end } }
for _, filtered in ipairs({ true, false }) do
    env = fixture()
    env:add(1, "2026-01-01T00:00:00Z").reviews = connection({ review("333fred", "COMMENTED") })
    hotlist.open(filtered)
    assert(not opts.live and opts.matcher.sort_empty)
    assert(vim.deep_equal(opts.sort.fields, { "mentioned_unreviewed", "notification_time:desc", "number" }))
    assert(vim.deep_equal(opts.format({ mentioned_unreviewed = true }), { { "* ", "DiagnosticWarn" }, { "PR" } }))
    assert(vim.deep_equal(opts.format({}), { { "PR" } }))
    opts.finder(opts, env.ctx)(function(item) env.items[#env.items + 1] = item end)
    assert(#env.items == (filtered and 0 or 1), "Picker must use the requested filter")
end

print("Hotlist tests passed")
