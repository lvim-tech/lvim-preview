-- The sizes of the elements, per kind: the named ones, the user's own selectors, and what is refused.

local config = require("lvim-preview.config")
local sizes = require("lvim-preview.sizes")

local function with(tbl, fn)
    local saved = config.sizes
    config.sizes = tbl
    local ok, err = pcall(fn)
    config.sizes = saved
    assert(ok, err)
end

describe("lvim-preview: sizes")

it("the headings are there by default, scoped to the kind", function()
    local css = sizes.css()
    for i = 1, 6 do
        truthy(css:find(".markdown-body.lp-kind-markdown h" .. i .. " { font-size:", 1, true), "h" .. i)
        truthy(css:find(".markdown-body.lp-kind-org h" .. i .. " { font-size:", 1, true), "org h" .. i)
    end
end)

it("a number is em, a length stays, the kind's own beats the star", function()
    with({ ["*"] = { h1 = 2, h2 = "18px" }, markdown = { h1 = "3em" } }, function()
        local css = sizes.css()
        truthy(css:find("lp-kind-markdown h1 { font-size: 3em; }", 1, true), css)
        truthy(css:find("lp-kind-org h1 { font-size: 2em; }", 1, true), css)
        truthy(css:find("lp-kind-org h2 { font-size: 18px; }", 1, true), css)
    end)
end)

it("the user's own elements are read: a selector, a list, a table of properties", function()
    with({
        markdown = {
            ["blockquote p"] = "0.9em",
            [".a, :is(.b, .c)"] = "1.1em",
            h1 = { ["font-size"] = "1.4em", ["line-height"] = 1.3 },
        },
    }, function()
        local css = sizes.css()
        local s = ".markdown-body.lp-kind-markdown"
        truthy(css:find(s .. " blockquote p { font-size: 0.9em; }", 1, true), css)
        truthy(css:find(s .. " .a, " .. s .. " :is(.b, .c) { font-size: 1.1em; }", 1, true), css)
        truthy(css:find(s .. " h1 { font-size: 1.4em; line-height: 1.3; }", 1, true), css)
    end)
end)

it("a value or a selector that is not plain is refused, and said", function()
    with({
        markdown = {
            h1 = "2em; } body { display: none",
            ["x { color: red"] = "1em",
            h2 = "url(javascript:1)",
            h3 = { ["font-size"] = "1em", ["color"] = "red;}" },
        },
    }, function()
        local css = sizes.css()
        truthy(not css:find("display", 1, true) and not css:find("javascript", 1, true) and not css:find("red", 1, true), css)
        truthy(#sizes.problems() >= 4, vim.inspect(sizes.problems()))
    end)
end)

it("html is empty by default; the viewer's zoom is a number in range", function()
    eq("", sizes.html_css())
    eq(1.25, sizes.pdf_scale())
    with({ pdf = { scale = 99 } }, function()
        eq(nil, sizes.pdf_scale())
    end)
    with({ html = { h1 = "2em" } }, function()
        eq("body h1 { font-size: 2em; }", sizes.html_css())
    end)
end)
