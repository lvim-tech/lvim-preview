-- lvim-preview.health: :checkhealth lvim-preview. Reports the things that make a live preview
-- fail in ways the browser alone cannot explain: a Neovim too old for the uv/base64/system APIs
-- the server leans on, a missing LuaJIT `bit` (the WS handshake needs sha1), a missing
-- required plugin (lvim-utils, lvim-ui), the optional integrations (lvim-hud chip, lvim-icons),
-- a browser opener that is not resolvable, a config that is internally inconsistent, the
-- SECURITY posture of a non-loopback bind (LAN-exposed, no auth), and — the offline guarantee —
-- the integrity/presence of every vendored render asset. Read-only: it never mutates state.
--
---@module "lvim-preview.health"

local config = require("lvim-preview.config")
local state = require("lvim-preview.state")
local util = require("lvim-preview.util")

local M = {}

-- The plugin's static/ dir (resolved from this file's path — no runtime dependency).
local STATIC_DIR = (function()
    local this = debug.getinfo(1, "S").source:sub(2)
    return (vim.fs.normalize(this):gsub("/lua/lvim%-preview/health%.lua$", "/static"))
end)()

-- Every vendored asset the served page can load — the offline guarantee depends on all of them
-- being present. Grouped by feature so a partial vendor tree points at the exact gap.
local VENDOR = {
    { "vendor/katex/katex.min.js", "KaTeX" },
    { "vendor/katex/katex.min.css", "KaTeX css" },
    { "vendor/katex/contrib/auto-render.min.js", "KaTeX auto-render" },
    { "vendor/katex/fonts/KaTeX_Main-Regular.woff2", "KaTeX fonts" },
    { "vendor/katex/LICENSE", "KaTeX license" },
    { "vendor/mermaid/mermaid.min.js", "Mermaid" },
    { "vendor/mermaid/LICENSE", "Mermaid license" },
    { "vendor/highlight/highlight.min.js", "highlight.js" },
    { "vendor/highlight/github.min.css", "highlight.js light theme" },
    { "vendor/highlight/github-dark.min.css", "highlight.js dark theme" },
    { "vendor/highlight/LICENSE", "highlight.js license" },
    { "vendor/github-markdown-css/github-markdown.css", "github-markdown css" },
    { "vendor/github-markdown-css/LICENSE", "github-markdown-css license" },
    { "vendor/pdfjs/pdf.min.mjs", "PDF artifact viewer" },
    { "vendor/pdfjs/pdf.worker.min.mjs", "PDF artifact viewer worker" },
    { "vendor/pdfjs/standard_fonts/LiberationSans-Regular.ttf", "PDF standard fonts" },
    { "vendor/pdfjs/standard_fonts/LICENSE_LIBERATION", "PDF standard fonts license" },
    -- CJK character maps (loaded on demand for a CID-keyed CJK font) and the wasm image decoders
    -- (JPEG-2000 / JBIG2 + the ICC colour transform, loaded on demand). Each is one representative
    -- file from its directory: the whole set is served under the same prefix.
    { "vendor/pdfjs/cmaps/Adobe-Japan1-UCS2.bcmap", "PDF CJK cmaps" },
    { "vendor/pdfjs/wasm/openjpeg.wasm", "PDF JPEG-2000 (JPX) decoder" },
    { "vendor/pdfjs/wasm/LICENSE_OPENJPEG", "PDF JPEG-2000 decoder license" },
    { "vendor/pdfjs/LICENSE", "PDF viewer license" },
    { "client.js", "browser client" },
    { "style.css", "base stylesheet" },
    { "vendor/README", "vendor manifest" },
}

-- Assets loaded only when the feature that needs them is switched on.
local OPTIONAL_VENDOR = {
    {
        "vendor/katex/contrib/mhchem.min.js",
        "KaTeX mhchem contrib",
        function()
            return (config.features or {}).katex_mhchem == true
        end,
    },
}

--- Whether a path is a readable, non-empty file.
---@param path string
---@return boolean ok, integer size
local function present(path)
    local st = vim.uv.fs_stat(path)
    if not st or st.type ~= "file" then
        return false, 0
    end
    return st.size > 0, st.size
end

--- Neovim version + LuaJIT bit (the two hard runtime requirements).
---@param h table
local function check_runtime(h)
    -- vim.fs.root, vim.base64 and vim.system (all 0.10) are what the plugin itself needs; the floor checked is
    -- the set's, 0.12.
    if vim.fn.has("nvim-0.12") == 1 then
        h.ok("Neovim >= 0.12")
    else
        h.error("Neovim >= 0.12 is required (the lvim-tech set targets 0.12)")
    end
    local ok_bit = pcall(require, "bit")
    if ok_bit then
        h.ok("LuaJIT `bit` present (WebSocket handshake SHA-1)")
    else
        h.error("LuaJIT `bit` missing — the WebSocket handshake SHA-1 cannot run")
    end
end

--- Required plugins and optional ecosystem integrations.
---@param h table
local function check_integrations(h)
    local ok_colors, colors = pcall(require, "lvim-utils.colors")
    if ok_colors and type(colors.blend) == "function" then
        h.ok(
            'lvim-utils palette found (theme = "lvim" tracks the editor — base document from the '
                .. "palette, headings + code from the editor's tree-sitter highlight groups)"
        )
    else
        h.error("lvim-utils not found — required (palette theme, config merge); the plugin cannot load")
    end
    if pcall(require, "lvim-ui") then
        h.ok("lvim-ui found (:LvimPreview pick chooser + prompts)")
    else
        h.error("lvim-ui not found — required (chooser, prompts)")
    end
    for _, mod in ipairs({
        { "lvim-hud.chrome.parts", "themed `hud_segment()` serving marker", "the marker is plain text" },
        { "lvim-icons", "per-file icons in the chooser", "every row gets the same document glyph" },
    }) do
        if pcall(require, mod[1]) then
            h.ok(("%s found (%s)"):format(mod[1], mod[2]))
        else
            h.info(("%s not found (optional) — %s"):format(mod[1], mod[3]))
        end
    end
end

--- Browser opener resolvability.
---@param h table
local function check_browser(h)
    local browser = config.browser
    if browser and browser ~= "" then
        local cmd
        if type(browser) == "table" then
            cmd = browser[1]
        else
            cmd = vim.split(browser, "%s+", { trimempty = true })[1]
        end
        if cmd and vim.fn.executable(cmd) == 1 then
            h.ok(("browser opener: %s"):format(cmd))
        else
            h.warn(("configured browser `%s` is not executable on PATH"):format(tostring(cmd)))
        end
        return
    end
    -- System opener (vim.ui.open → xdg-open / open / start / wslview).
    local openers = { "xdg-open", "open", "start", "wslview" }
    for _, o in ipairs(openers) do
        if vim.fn.executable(o) == 1 then
            h.ok(("system browser opener available: %s"):format(o))
            return
        end
    end
    h.warn("no system opener (xdg-open/open/start/wslview) found — set config.browser or open the URL manually")
end

--- Config validity + the security posture of the bind address.
---@param h table
local function check_config(h)
    local problems = 0
    if type(config.port) ~= "number" or config.port < 1 or config.port > 65535 then
        h.error(("port must be 1..65535 (got %s)"):format(vim.inspect(config.port)))
        problems = problems + 1
    end
    local themes = { lvim = true, light = true, dark = true, auto = true }
    if not themes[config.theme] then
        h.error(('theme must be "lvim"|"light"|"dark"|"auto" (got %s)'):format(vim.inspect(config.theme)))
        problems = problems + 1
    end
    -- theme_lvim only matters when theme = "lvim". A malformed override there silently drops a
    -- colour, so validate the shapes the generator reads (headings/heading_groups/code + overrides).
    local tl = config.theme_lvim
    if type(tl) ~= "table" then
        h.error(("theme_lvim must be a table (got %s)"):format(vim.inspect(tl)))
        problems = problems + 1
    elseif config.theme == "lvim" then
        if type(tl.headings) ~= "table" or #tl.headings > 6 then
            h.error("theme_lvim.headings must be a list of up to 6 colour overrides (h1..h6)")
            problems = problems + 1
        end
        if type(tl.heading_groups) ~= "table" or #tl.heading_groups ~= 6 then
            h.error("theme_lvim.heading_groups must list 6 tree-sitter groups (one per heading level)")
            problems = problems + 1
        end
        if type(tl.code) ~= "table" then
            h.error("theme_lvim.code must be a table of hljs-class -> tree-sitter-group")
            problems = problems + 1
        else
            for k, v in pairs(tl.code) do
                if type(v) ~= "string" then
                    h.error(("theme_lvim.code.%s must be a highlight-group string (got %s)"):format(k, vim.inspect(v)))
                    problems = problems + 1
                    break
                end
            end
        end
    end
    if type(config.debounce) ~= "number" or config.debounce < 0 then
        h.error(("debounce must be a number >= 0 (got %s)"):format(vim.inspect(config.debounce)))
        problems = problems + 1
    end
    if problems == 0 then
        h.ok(
            ("config valid (port=%d, theme=%s, root=%s, debounce=%dms)"):format(
                config.port,
                config.theme,
                tostring(config.root),
                config.debounce
            )
        )
    end

    -- SECURITY: a non-loopback bind exposes the preview AND every file under the root to the LAN
    -- with NO authentication. This is opt-in by config only; surface it loudly.
    if util.is_loopback(config.address) then
        h.ok(("bind address %s is loopback-only"):format(config.address))
    else
        h.warn(
            ("bind address %s is NON-loopback — the preview and every file under the root are reachable by any host on the network, with NO authentication"):format(
                config.address
            )
        )
    end
    if config.serve_hidden then
        h.warn("serve_hidden is ON — dotfiles under the root (.env, .git/…) are servable")
    end

    -- The render kinds actually reachable. A typo here silently makes a format unpreviewable
    -- everywhere (picker + start + router all gate on it), so name the kinds it enables.
    local kinds, unknown = {}, {}
    local known = {}
    for _, kind in pairs(util.EXT_KIND) do
        known[kind] = true
    end
    for _, ft in ipairs(config.filetypes or {}) do
        if known[ft] then
            kinds[#kinds + 1] = ft
        else
            unknown[#unknown + 1] = ft
        end
    end
    if #unknown > 0 then
        h.warn(
            ("config.filetypes lists unrenderable kind(s): %s — valid kinds are markdown, org"):format(
                table.concat(unknown, ", ")
            )
        )
    end
    if #kinds > 0 then
        h.ok(("previewable kinds: %s"):format(table.concat(kinds, ", ")))
    else
        h.error("config.filetypes enables no renderable kind — nothing can be previewed")
    end

    -- The passive-viewer rule is a documented safety property; note EVERY relaxation of it.
    if config.artifact.allow_client_messages then
        h.warn(
            "artifact.allow_client_messages is ON — a viewer page may send messages to artifacts "
                .. "whose producer registered an on_message handler (inverse search). Ordinary "
                .. "previews stay passive."
        )
    end
    local back = config.sync_scroll_back or {}
    if back.enabled then
        -- The shipped default (window view, cursor untouched) is a note, not a warning — every fresh
        -- install would otherwise show a WARN for a documented default. Moving the CURSOR from a
        -- page scroll is the intrusive variant and stays a warning.
        local report = back.move == "cursor" and h.warn or h.info
        report(
            (
                "sync_scroll_back is ON — a previewed page may scroll the editor window showing its "
                .. "document (move = %s, place = %s, throttle = %sms, settle = %sms). Only the "
                .. "`scroll_source` message is accepted, only for a previewed markdown/org "
                .. "document, and only into a window that is already visible."
            ):format(
                tostring(back.move),
                tostring(back.place),
                tostring(back.throttle),
                tostring(back.settle)
            )
        )
    end
    if back.move ~= "view" and back.move ~= "cursor" then
        h.error(('sync_scroll_back.move must be "view"|"cursor" (got %s)'):format(vim.inspect(back.move)))
    end
    if back.place ~= "top" and back.place ~= "center" then
        h.error(('sync_scroll_back.place must be "top"|"center" (got %s)'):format(vim.inspect(back.place)))
    end
    for _, key in ipairs({ "throttle", "settle" }) do
        if type(back[key]) ~= "number" or back[key] < 0 then
            h.error(("sync_scroll_back.%s must be a number >= 0 (got %s)"):format(key, vim.inspect(back[key])))
        end
    end
    local pd = config.picker and config.picker.depth
    if type(pd) ~= "number" or pd < 1 then
        h.error(("picker.depth must be a number >= 1 (got %s)"):format(vim.inspect(pd)))
    end

    -- sizes: a value that is not a plain length / selector is skipped when the CSS is written, so say it here
    local size_problems = require("lvim-preview.sizes").problems()
    for _, m in ipairs(size_problems) do
        h.warn("sizes: " .. m)
    end
    if #size_problems == 0 then
        h.ok("sizes: every configured element is valid")
    end

    -- Static export (:LvimPreview export). embed decides conditional vs forced inlining; dir, when
    -- set, must be a directory the export can write into.
    local ex = config.export or {}
    if ex.embed ~= "auto" and ex.embed ~= "all" then
        h.error(('export.embed must be "auto"|"all" (got %s)'):format(vim.inspect(ex.embed)))
    end
    if ex.dir ~= nil then
        if type(ex.dir) ~= "string" then
            h.error(("export.dir must be a string path or nil (got %s)"):format(vim.inspect(ex.dir)))
        elseif vim.fn.isdirectory(vim.fn.expand(ex.dir)) == 0 then
            h.warn(("export.dir does not exist yet: %s (it will be created on first export)"):format(ex.dir))
        else
            h.ok(("export dir: %s (embed = %s)"):format(ex.dir, tostring(ex.embed)))
        end
    else
        h.ok(("export writes beside the source file (embed = %s)"):format(tostring(ex.embed)))
    end
end

--- Vendored-asset integrity — the offline / no-CDN guarantee.
---@param h table
local function check_vendor(h)
    local missing = {}
    local total = 0
    for _, entry in ipairs(VENDOR) do
        total = total + 1
        local ok = present(STATIC_DIR .. "/" .. entry[1])
        if not ok then
            missing[#missing + 1] = entry[1] .. " (" .. entry[2] .. ")"
        end
    end
    for _, entry in ipairs(OPTIONAL_VENDOR) do
        if entry[3]() then
            total = total + 1
            if not present(STATIC_DIR .. "/" .. entry[1]) then
                missing[#missing + 1] = entry[1] .. " (" .. entry[2] .. ", enabled by config)"
            end
        end
    end
    if #missing == 0 then
        h.ok(("all %d vendored render assets present (offline-safe, no CDN)"):format(total))
    else
        h.error(
            ("%d/%d vendored assets missing — re-vendor per static/vendor/README:\n  - %s"):format(
                #missing,
                total,
                table.concat(missing, "\n  - ")
            )
        )
    end
end

-- The two parsers that are OURS rather than vendored assets, each with a document that exercises
-- the constructs whose failure would be invisible: a heading, a list, a table and a fenced/src
-- block with a language.
local OWN_PARSERS = {
    {
        module = "lvim-preview.markdown",
        label = "markdown",
        -- Exercises a heading, list, table, language-tagged fence, a `:rocket:` emoji and a
        -- footnote reference+definition — the last two would otherwise fail invisibly.
        source = "# T :rocket:\n\n- a[^n]\n\n| x | y |\n|---|---|\n| 1 | 2 |\n\n```lua\nlocal a = 1\n```\n\n[^n]: note.\n",
        opts = { emoji = true, footnotes = true },
        extra = { "\240\159\154\128", 'class="footnotes"' }, -- 🚀 + the footnote section
    },
    {
        module = "lvim-preview.org",
        label = "org",
        source = "* T\n- a\n\n| x | y |\n|---+---|\n| 1 | 2 |\n\n#+BEGIN_SRC lua\nlocal a = 1\n#+END_SRC\n",
        extra = {},
    },
}

--- The markdown and org paths are ours, not vendored assets, so their health check is that they
--- LOAD and PARSE — the equivalent of "the render library is present" for every other kind. A
--- syntax error or a broken require in either parser would otherwise only surface as a blank page
--- in the browser.
---@param h table
local function check_own_parsers(h)
    for _, p in ipairs(OWN_PARSERS) do
        local loaded, mod = pcall(require, p.module)
        if not loaded then
            h.error(p.module .. " failed to load: " .. tostring(mod))
        else
            local rendered, result = pcall(mod.to_html, p.source, p.opts)
            local extra_ok = true
            if rendered and type(result) == "string" then
                for _, needle in ipairs(p.extra or {}) do
                    if not result:find(needle, 1, true) then
                        extra_ok = false
                        break
                    end
                end
            end
            if
                rendered
                and type(result) == "string"
                and result:find("<h1", 1, true)
                and result:find("<table", 1, true)
                and result:find("language-lua", 1, true)
                and extra_ok
            then
                h.ok(p.label .. " parser + HTML renderer working (in-plugin Lua, nothing vendored)")
            else
                h.error(p.label .. " parser self-test failed: " .. tostring(result))
            end
        end
    end
end

--- Live server status.
---@param h table
local function check_server(h)
    if state.running then
        local scope = util.is_loopback(state.host) and "loopback" or "LAN-EXPOSED"
        h.info(
            ("server running on http://%s:%d (%s), %d client(s), previewing %d file(s): %s"):format(
                state.host,
                state.port,
                scope,
                #state.clients,
                state.count(),
                (function()
                    local names = {}
                    for _, doc in ipairs(state.list()) do
                        names[#names + 1] = vim.fn.fnamemodify(doc.file, ":t")
                    end
                    return #names > 0 and table.concat(names, ", ") or "-"
                end)()
            )
        )
    else
        h.info("server not running (start with :LvimPreview start)")
    end
    -- Registered artifacts are served beside the documents and keep the server alive on their
    -- own, so an "idle" server with a live artifact is not a contradiction.
    local arts = state.artifact_list()
    if #arts > 0 then
        local rows = {}
        for _, art in ipairs(arts) do
            rows[#rows + 1] = ("  %s → %s (%s, gen %d, %s%s)"):format(
                art.id,
                art.url_path,
                art.viewer,
                art.generation,
                art.status.state,
                art.on_message and ", on_message" or ""
            )
        end
        h.info(("%d registered artifact(s):\n%s"):format(#arts, table.concat(rows, "\n")))
    end
end

--- Run the health report.
---@return nil
function M.check()
    local h = vim.health
    h.start("lvim-preview")
    check_runtime(h)
    check_integrations(h)
    check_browser(h)
    check_config(h)
    check_vendor(h)
    check_own_parsers(h)
    check_server(h)
end

return M
