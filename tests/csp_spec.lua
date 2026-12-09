-- The page of a document is untrusted text rendered to HTML (raw HTML goes out verbatim), so the
-- served page carries a policy that lets only its own scripts run.

local template = require("lvim-preview.template")

describe("lvim-preview: the document page's Content-Security-Policy")

it("a nonce is fresh each time and plain hex", function()
    local a, b = template.nonce(), template.nonce()
    truthy(a:match("^%x+$") and #a == 32, a)
    truthy(a ~= b, "two pages share a nonce")
end)

it("the policy allows own scripts and the nonce, never inline or eval", function()
    local csp = template.csp("abc123")
    truthy(csp:find("script-src 'self' 'nonce-abc123'", 1, true), csp)
    truthy(not csp:find("unsafe-inline.-script") and not csp:find("script%-src[^;]*unsafe"), csp)
    truthy(csp:find("default-src 'none'", 1, true), csp)
    truthy(csp:find("object-src 'none'", 1, true), csp)
end)

it("the config block carries the nonce and nothing else inline does", function()
    local html = template.shell("markdown", "# hi\n<img src=x onerror=alert(1)>", "/a.md", "n0nce")
    truthy(html:find('<script nonce="n0nce">window.__lvimPreview', 1, true), "the config block has no nonce")
    -- every other <script> is a src= one or the typed JSON payload
    for tag in html:gmatch("<script([^>]*)>") do
        truthy(tag:find("nonce=", 1, true) or tag:find("src=", 1, true) or tag:find('type="application/json"', 1, true), tag)
    end
end)
