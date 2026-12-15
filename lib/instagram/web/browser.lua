-- The browser Kittygram presents itself as to Instagram.
-- Every request (pages, REST API and GraphQL, with or without the web session)
-- uses the same identity, so the session never shows up from two browsers.
-- Header sets follow what Firefox sends to instagram.com (measured December 2026).
local config = require("lapis.config").get()

local DEFAULT_USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:162.0) Gecko/20100101 Firefox/162.0"
-- Firefox's default for English. Use the value of the browser the cookies were taken from.
local DEFAULT_ACCEPT_LANGUAGE = "en-US,en;q=0.5"
local DEFAULT_ASBD_ID = "359341"
local ORIGIN = "https://www.instagram.com"

local function settings()
    return config.browser or {}
end

-- lua-resty-http doesn't decompress responses: only ask for compression
-- when the HTTP sidecar (curl) does the requests and decodes them.
local function accept_encoding(headers)
    if config.http_sidecar and config.http_sidecar.enabled then
        table.insert(headers, { "accept-encoding", "gzip, deflate, br, zstd" })
    end
    return headers
end

local function session_settings()
    return config.web_session or {}
end

local function user_agent()
    -- web_session.user_agent is the setting from before config.browser existed.
    return settings().user_agent or session_settings().user_agent or DEFAULT_USER_AGENT
end

local function accept_language()
    return settings().accept_language or DEFAULT_ACCEPT_LANGUAGE
end

local function asbd_id()
    return settings().asbd_id or session_settings().asbd_id or DEFAULT_ASBD_ID
end

-- Firefox sends no client hints. With a Chrome user agent, set
-- browser.client_hints to the sec-ch-* headers that browser sends,
-- copied from its requests: they are not guessed here.
local function add_client_hints(headers)
    local hints = settings().client_hints
    if type(hints) ~= "table" then
        return headers
    end
    for name, value in pairs(hints) do
        table.insert(headers, { name:lower(), value })
    end
    return headers
end

-- The Instagram page equivalent to the Kittygram page being served.
-- Kittygram's routes mirror Instagram's, so the path is reused as is.
local function page_url()
    local ok, uri = pcall(function()
        return ngx.var.uri
    end)
    if not ok or type(uri) ~= "string" or uri == "" then
        return ORIGIN .. "/"
    end

    uri = uri:gsub("/atom%.xml$", "/"):gsub("/embed/captioned/?$", "/"):gsub("/embed/?$", "/")
    -- Kittygram-only pages have no Instagram equivalent.
    if uri:find("^/api/") or uri:find("^/search") or uri:find("^/mediaproxy") then
        uri = "/"
    end
    if uri:sub(-1) ~= "/" then
        uri = uri .. "/"
    end
    return ORIGIN .. uri
end

-- Headers of a page load typed into the address bar.
local function navigation_headers()
    local headers = accept_encoding {
        { "user-agent", user_agent() },
        { "accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8" },
        { "accept-language", accept_language() },
    }
    for _, header in ipairs {
        { "upgrade-insecure-requests", "1" },
        { "sec-fetch-dest", "document" },
        { "sec-fetch-mode", "navigate" },
        { "sec-fetch-site", "none" },
        { "sec-fetch-user", "?1" },
    } do
        table.insert(headers, header)
    end
    return add_client_hints(headers)
end

-- Headers of a request made by the Instagram web app from one of its pages.
-- The origin header is only sent with POST, as browsers do.
local function fetch_headers(method)
    local headers = accept_encoding {
        { "user-agent", user_agent() },
        { "accept", "*/*" },
        { "accept-language", accept_language() },
    }
    for _, header in ipairs {
        { "referer", page_url() },
        { "sec-fetch-dest", "empty" },
        { "sec-fetch-mode", "cors" },
        { "sec-fetch-site", "same-origin" },
        { "te", "trailers" },
    } do
        table.insert(headers, header)
    end
    if method == "POST" then
        table.insert(headers, { "origin", ORIGIN })
    end
    return add_client_hints(headers)
end

return {
    user_agent = user_agent,
    accept_language = accept_language,
    asbd_id = asbd_id,
    page_url = page_url,
    navigation_headers = navigation_headers,
    fetch_headers = fetch_headers,
}
