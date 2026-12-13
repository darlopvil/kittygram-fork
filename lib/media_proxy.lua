local lapis = require("lapis")
local app = lapis.Application()

local http = require("resty.http")
local browser = require("lib.instagram.web.browser")
local util = require("lapis.util")

local DOWNLOAD_EXTENSIONS = {
    ["image/jpeg"] = ".jpg",
    ["image/png"] = ".png",
    ["image/webp"] = ".webp",
    ["image/heic"] = ".heic",
    ["image/avif"] = ".avif",
    ["video/mp4"] = ".mp4",
}

local WHITELIST = {
    "cdninstagram.com",
    "fbcdn.net",
    "fbsbx.com",
}

local MAX_REDIRECTS = 3
local REDIRECT_STATUSES = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }

local function allowed_host(host)
    for _, domain in ipairs(WHITELIST) do
        if host == domain or ngx.re.find(host, [[\.]] .. domain .. "$", "jo") then
            return true
        end
    end
    return false
end

-- Connects to the media URL and sends the request.
-- Returns the response and the connection, or nil, a status code and a message.
local function open(uri, range)
    local httpc = http.new()
    local parsed_uri = httpc:parse_uri(uri)
    if not parsed_uri then
        return nil, 400, "Invalid URL"
    end

    local scheme, host, _, path = unpack(parsed_uri)
    if not allowed_host(host) then
        return nil, 403, "Domain Not Allowed"
    end

    local _, err = httpc:connect {
        scheme = scheme,
        host = host,
        port = 443,
    }
    if err then
        ngx.log(ngx.ERR, "[mediaproxy] Connecting failed: ", err)
        return nil, 502, "Request Failed"
    end

    local res
    res, err = httpc:request {
        path = path,
        headers = {
            ["Host"] = host,
            ["Range"] = range,
            ["User-Agent"] = browser.user_agent(),
            ["Accept"] = "*/*",
            ["Accept-Language"] = browser.accept_language(),
        },
    }
    if not res then
        ngx.log(ngx.ERR, "[mediaproxy] Request Failed: ", err)
        return nil, 502, "Request Failed"
    end
    return res, httpc
end

app:get("/mediaproxy", function(self)
    local uri = util.unescape(self.params.url)
    local range = self.req.headers["Range"]

    -- The CDN sends browsers to another host for some videos (e.g. video.xx.fbcdn.net).
    -- Browsers follow the redirect, so the proxy does too, if the new host is allowed.
    local res, httpc_or_status, message
    for _ = 0, MAX_REDIRECTS do
        res, httpc_or_status, message = open(uri, range)
        if not res then
            return { status = httpc_or_status, message, layout = false, content_type = "text/plain" }
        end
        local location = res.headers["Location"]
        if not (REDIRECT_STATUSES[res.status] and type(location) == "string") then
            break
        end
        httpc_or_status:close()
        uri = location
    end

    ngx.status = res.status
    ngx.header.content_type = res.headers["Content-Type"]
    ngx.header.content_length = res.headers["Content-Length"]
    ngx.header.content_range = res.headers["Content-Range"]

    -- ?download=<name>: save the file instead of displaying it.
    local download = self.params.download
    if type(download) == "string" and download ~= "" then
        local stem = download:gsub("[^%w%._-]", "_"):sub(1, 100)
        local content_type = (res.headers["Content-Type"] or ""):match("^[^;%s]+") or ""
        local extension = DOWNLOAD_EXTENSIONS[content_type:lower()] or ""
        ngx.header["Content-Disposition"] = 'attachment; filename="' .. stem .. extension .. '"'
    end

    repeat
        local buffer, err = res.body_reader(8192)
        if err then
            ngx.log(ngx.ERR, err)
            break
        end

        if buffer then
            ngx.print(buffer)
        end
    until not buffer

    return {
        skip_render = true,
    }
end)

return app
