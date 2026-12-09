-- lvim-preview: the size of the elements of what the preview shows, per kind of file.
--
-- `config.sizes` is `{ [kind] = { [element] = size } }`: "markdown", "org" (the documents), "html"
-- (an authored page or an HTML artifact: opt-in, nothing by default, so an author's own styling is
-- left alone) and "pdf" (the viewer's start zoom); "*" is for every document kind and the kind's own
-- table wins over it. An ELEMENT is either
--   * one of the names below (h1 … h6, p, li, code, pre, math …), or
--   * ANY CSS selector of the user's own (`["blockquote p"] = "0.9em"`, `[".callout"] = "1.1em"`),
--     which is looked for inside the document only.
-- A SIZE is a number (em), a CSS length (`"18px"`, `"85%"`), or a table of CSS properties
-- (`{ ["font-size"] = "1.4em", ["line-height"] = 1.3 }`). Everything is validated: a value that is
-- not a plain length or a plain selector is skipped (and said in `:checkhealth`), never written.
--
---@module "lvim-preview.sizes"

local config = require("lvim-preview.config")

local M = {}

--- The elements that have a name: the selector inside the document, and the property a bare size sets.
---@type table<string, { sel: string, prop: string }>
M.ELEMENTS = {
    base = { sel = "", prop = "font-size" }, -- the whole document
    h1 = { sel = "h1", prop = "font-size" },
    h2 = { sel = "h2", prop = "font-size" },
    h3 = { sel = "h3", prop = "font-size" },
    h4 = { sel = "h4", prop = "font-size" },
    h5 = { sel = "h5", prop = "font-size" },
    h6 = { sel = "h6", prop = "font-size" },
    p = { sel = "p", prop = "font-size" },
    li = { sel = "li", prop = "font-size" },
    blockquote = { sel = "blockquote", prop = "font-size" },
    table = { sel = "table", prop = "font-size" },
    code = { sel = ":not(pre) > code", prop = "font-size" }, -- inline code
    pre = { sel = "pre", prop = "font-size" }, -- code blocks
    math = { sel = ".katex", prop = "font-size" }, -- formulas (KaTeX)
    math_display = { sel = ".katex-display > .katex", prop = "font-size" },
    mermaid = { sel = ".mermaid svg", prop = "zoom" }, -- a diagram: a factor, 1.5 = half again as big
}

-- The kinds whose elements live in the page's article (scoped by its kind class).
local DOCUMENT = { markdown = true, org = true }

--- A length: a number with a unit (or a bare number), nothing else.
---@param v any
---@return string?
local function length(v)
    if type(v) == "number" then
        return v > 0 and tostring(v) or nil
    end
    if type(v) ~= "string" then
        return nil
    end
    v = vim.trim(v)
    if v:match("^%d*%.?%d+$") or v:match("^%d*%.?%d+%s*[a-z%%]+$") then
        local unit = v:match("[a-z%%]+$")
        if unit == nil or vim.tbl_contains({ "em", "rem", "px", "pt", "ch", "ex", "vw", "vh", "%" }, unit) then
            return v
        end
    end
    return nil
end

--- A property value of a table size: letters, digits, and the few characters a length or a keyword has.
---@param v any
---@return string?
local function plain(v)
    if type(v) == "number" then
        return tostring(v)
    end
    if type(v) == "string" and v:match("^[%w%.%-%%%s#,]+$") and #v <= 64 then
        return v
    end
    return nil
end

--- A selector the user wrote: no braces, no semicolon, no comment, no angle bracket, no backslash.
---@param s string
---@return boolean
local function selector_ok(s)
    return s:match("^[%w%s%-_%.#>+~:,%*%[%]=\"'()|^$]+$") ~= nil and not s:find("/*", 1, true) and #s <= 200
end

--- A selector list's parts, split at the commas that are not inside parentheses or brackets
--- (`:is(a, b)` is one part). An empty selector is one empty part (the document itself).
---@param sel string
---@return string[]
local function split_list(sel)
    local parts, depth, cur = {}, 0, {}
    for c in sel:gmatch(".") do
        if c == "(" or c == "[" then
            depth = depth + 1
        elseif c == ")" or c == "]" then
            depth = math.max(0, depth - 1)
        end
        if c == "," and depth == 0 then
            parts[#parts + 1] = vim.trim(table.concat(cur))
            cur = {}
        else
            cur[#cur + 1] = c
        end
    end
    parts[#parts + 1] = vim.trim(table.concat(cur))
    return vim.tbl_filter(function(x)
        return x ~= "" or #parts == 1
    end, parts)
end

--- The declarations of one element's size, or nil with the reason.
---@param name string
---@param size any
---@param prop string
---@return string? decl, string? err
local function declarations(name, size, prop)
    if type(size) == "table" then
        local out = {}
        local keys = vim.tbl_keys(size)
        table.sort(keys)
        for _, k in ipairs(keys) do
            local v = plain(size[k])
            if type(k) ~= "string" or not k:match("^[%a%-]+$") or not v then
                return nil, ("%s: %s = %s is not a plain CSS property"):format(name, tostring(k), vim.inspect(size[k]))
            end
            out[#out + 1] = ("%s: %s"):format(k, v)
        end
        return table.concat(out, "; ")
    end
    local len = length(size)
    if not len then
        return nil, ("%s: %s is not a size (a number, or a length such as \"18px\" or \"85%%\")"):format(name, vim.inspect(size))
    end
    -- a bare number is `em` for a font size, a plain factor for `zoom`
    if prop == "font-size" and len:match("^%d*%.?%d+$") then
        len = len .. "em"
    end
    return ("%s: %s"):format(prop, len)
end

--- The elements configured for `kind`: "*" first, the kind's own over it.
---@param kind string
---@return table<string, any>
function M.of(kind)
    local all = type(config.sizes) == "table" and config.sizes or {}
    local out = {}
    if DOCUMENT[kind] and type(all["*"]) == "table" then
        for k, v in pairs(all["*"]) do
            out[k] = v
        end
    end
    if type(all[kind]) == "table" then
        for k, v in pairs(all[kind]) do
            out[k] = v
        end
    end
    return out
end

--- The CSS rules of `kind`'s configured elements, scoped by `scope` (a selector prefix), plus the
--- problems found (one line each).
---@param kind string
---@param scope string
---@return string[] rules, string[] problems
local function rules_of(kind, scope)
    local els = M.of(kind)
    local names = vim.tbl_keys(els)
    -- named elements first (in the order of the table above's keys), then the user's own, so a custom
    -- selector can refine a named one
    table.sort(names, function(a, b)
        local na, nb = M.ELEMENTS[a] ~= nil, M.ELEMENTS[b] ~= nil
        if na ~= nb then
            return na
        end
        return a < b
    end)
    local rules, problems = {}, {}
    for _, name in ipairs(names) do
        local spec = M.ELEMENTS[name]
        local sel, prop = nil, "font-size"
        if spec then
            sel, prop = spec.sel, spec.prop
        elseif type(name) == "string" and selector_ok(name) then
            sel = name
        else
            problems[#problems + 1] = ("%s: neither an element name nor a plain CSS selector"):format(tostring(name))
        end
        if sel then
            local decl, err = declarations(name, els[name], prop)
            if decl then
                -- a selector LIST of the user's own: every part scoped, none left to escape the scope
                local parts = {}
                for _, part in ipairs(split_list(sel)) do
                    parts[#parts + 1] = vim.trim(scope .. " " .. part)
                end
                rules[#rules + 1] = ("%s { %s; }"):format(table.concat(parts, ", "), decl)
            else
                problems[#problems + 1] = err
            end
        end
    end
    return rules, problems
end

--- The CSS of the document kinds (it rides in the page's theme block, so it is pushed live with it).
---@return string css
function M.css()
    local out = {}
    -- (a fixed order of kinds, and each kind's rules in their own order: a later rule wins at equal specificity)
    for _, kind in ipairs({ "markdown", "org" }) do
        vim.list_extend(out, (rules_of(kind, ".markdown-body.lp-kind-" .. kind)))
    end
    return table.concat(out, "\n")
end

--- The CSS for an authored HTML page / HTML artifact (`sizes.html`): only what the user asked for.
---@return string css
function M.html_css()
    local rules = rules_of("html", "body")
    return table.concat(rules, "\n")
end

--- The viewer's start zoom for a PDF artifact (`sizes.pdf.scale`), nil when unset or not sensible.
---@return number?
function M.pdf_scale()
    local all = type(config.sizes) == "table" and config.sizes or {}
    local s = type(all.pdf) == "table" and all.pdf.scale or nil
    if type(s) == "number" and s >= 0.25 and s <= 6 then
        return s
    end
    return nil
end

--- Every problem in the configured sizes (for :checkhealth).
---@return string[]
function M.problems()
    local out = {}
    for _, kind in ipairs({ "markdown", "org", "html" }) do
        local _, p = rules_of(kind, "x")
        vim.list_extend(out, vim.tbl_map(function(m)
            return kind .. " " .. m
        end, p))
    end
    local all = type(config.sizes) == "table" and config.sizes or {}
    if type(all.pdf) == "table" and all.pdf.scale ~= nil and not M.pdf_scale() then
        out[#out + 1] = "pdf scale must be a number from 0.25 to 6"
    end
    return out
end

return M
