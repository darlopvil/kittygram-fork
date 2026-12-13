-- Token bootstrap for the optional web session (config.web_session).
-- Instagram's authenticated GraphQL calls need tokens bound to the session
-- (fb_dtsg, lsd, actor id...). They are read from an authenticated HTML page,
-- cached in Redis and refreshed when Instagram rejects them.
local config = require("lapis.config").get()
local get_redis = require("lapis.redis").get_redis
local http_request = require("lib.http")
local json = require("cjson")
local browser = require("lib.instagram.web.browser")

local CACHE_KEY = "kg:web_session:tokens"
-- Set when Instagram logs the session out. Shared with lib/helpers.lua, which
-- treats the session as unavailable while it is set.
local DOWN_KEY = "web_session:down"
local BOOTSTRAP_URL = "https://www.instagram.com/explore/"
local BOOTSTRAP_ROUTE = "comet.igweb.PolarisExploreRoute"

-- The page is ~2.5 MB, so values are extracted with regexes instead of a full HTML parse.
local PATTERNS = {
    fb_dtsg = [["DTSGInitialData",\[\],\{"token":"([^"]+)"]],
    lsd = [["LSD",\[\],\{"token":"([^"]+)"]],
    actor_id = [["actorID":"([1-9][0-9]*)"]],
    haste_session = [["haste_session":"([^"]+)"]],
    hsi = [["hsi":"([0-9]+)"]],
    revision = [["client_revision":([0-9]+)]],
    spin_r = [["__spin_r":([0-9]+)]],
    spin_b = [["__spin_b":"([^"]+)"]],
    spin_t = [["__spin_t":([0-9]+)]],
    comet_env = [["comet_env":([0-9]+)]],
    connection_class = [["connectionClass":"([^"]+)"]],
}
local REQUIRED = { "fb_dtsg", "lsd", "actor_id", "haste_session", "hsi", "revision", "spin_r", "spin_b", "spin_t" }

-- Instagram error codes returned when the session tokens are not accepted.
local REJECTION_CODES = { ["1357001"] = true, ["1357004"] = true, ["1357054"] = true }

local function settings()
    return config.web_session or {}
end

local function cookie_value(name)
    local cookies = settings().cookies
    if type(cookies) ~= "string" then
        return nil
    end
    return ("; " .. cookies):match("[;%s]" .. name .. "=([^;%s]+)")
end

-- jazoest is a checksum of fb_dtsg: "2" followed by the sum of its bytes.
local function jazoest(fb_dtsg)
    local sum = 0
    for i = 1, #fb_dtsg do
        sum = sum + fb_dtsg:byte(i)
    end
    return "2" .. sum
end

-- While the session is logged out, nothing is asked of Instagram with it:
-- one new attempt per web_session.down_retry seconds (6 hours by default),
-- or right away after a restart with new cookies.
local function down_reason()
    local web_state = ngx.shared.web_state
    return web_state and web_state:get(DOWN_KEY)
end

local function mark_down(reason)
    local retry = tonumber(settings().down_retry) or 6 * 3600
    local web_state = ngx.shared.web_state
    if web_state then
        web_state:set(DOWN_KEY, reason, retry)
    end
    ngx.log(ngx.WARN, "[web_session] Instagram logged the session out (", reason, "), not using it for ", retry, " s")
end

-- A 302 from the bootstrap page, or a page without an account, means the
-- cookies no longer hold a logged-in session.
local function is_logged_out(err)
    return err:find("returned HTTP 302", 1, true) ~= nil or err:find("bootstrap page: actor_id", 1, true) ~= nil
end

-- The web app sends the script nonce of the page it was loaded from
-- (Content-Security-Policy 'nonce-...') as x-fb-entry-nonce.
local function csp_nonce(headers)
    if type(headers) ~= "table" then
        return nil
    end
    local csp = headers["content-security-policy"] or headers["Content-Security-Policy"]
    if type(csp) == "table" then
        csp = table.concat(csp, " ")
    end
    if type(csp) ~= "string" then
        return nil
    end
    return csp:match("'nonce%-([%w_%-]+)'")
end

local function bootstrap()
    local cookies = settings().cookies
    if type(cookies) ~= "string" or cookies == "" then
        return nil, "web_session.cookies is not set"
    end

    local headers = browser.navigation_headers()
    table.insert(headers, { "cookie", cookies })
    local request, err = http_request(BOOTSTRAP_URL, {
        method = "GET",
        headers = headers,
    })

    if not request then
        return nil, "network error: " .. tostring(err)
    end
    if request.status ~= 200 then
        return nil, "bootstrap page returned HTTP " .. tostring(request.status)
    end

    local html = request.body or ""
    local tokens = {}
    for key, pattern in pairs(PATTERNS) do
        local match = ngx.re.match(html, pattern, "jo")
        if match then
            tokens[key] = match[1]
        end
    end

    for _, key in ipairs(REQUIRED) do
        if not tokens[key] then
            return nil, "token not found in bootstrap page: " .. key
        end
    end

    tokens.jazoest = jazoest(tokens.fb_dtsg)
    tokens.csrf_token = cookie_value("csrftoken")
    tokens.comet_env = tokens.comet_env or "7"
    tokens.connection_class = tokens.connection_class or "EXCELLENT"
    tokens.canonical_route_name = BOOTSTRAP_ROUTE
    tokens.entry_nonce = csp_nonce(request.headers)

    return tokens
end

local function get_tokens()
    local redis = get_redis()
    if redis then
        local cached = redis:get(CACHE_KEY)
        if cached and cached ~= ngx.null then
            local ok, tokens = pcall(json.decode, cached)
            if ok and type(tokens) == "table" then
                return tokens
            end
        end
    end

    local reason = down_reason()
    if reason then
        return nil, "logged out by Instagram: " .. reason, true
    end

    local tokens, err = bootstrap()
    if not tokens then
        ngx.log(ngx.WARN, "[web_session] bootstrap failed: ", err)
        if is_logged_out(err) then
            mark_down(err)
            return nil, "logged out by Instagram: " .. err, true
        end
        return nil, err
    end

    if redis then
        redis:set(CACHE_KEY, json.encode(tokens), "EX", settings().token_ttl or 3600)
    end
    return tokens
end

local function invalidate()
    local redis = get_redis()
    if redis then
        redis:del(CACHE_KEY)
    end
end

-- Whether Instagram refused the request because of the session tokens.
local function is_rejection(request)
    if request.status == 302 or request.status == 403 then
        return true
    end
    local body = request.body or ""
    if body:find('"require_login":true', 1, true) then
        return true
    end
    local code = body:match('^for %(;;%);{"__ar":1,"error":(%d+)')
    return code ~= nil and REJECTION_CODES[code] == true
end

-- Authenticated requests come from the page the tokens were read from: the
-- request body names its route (__crn), so the referer has to match it.
local function apply_headers(headers, tokens)
    for _, header in ipairs(headers) do
        if header[1] == "referer" then
            header[2] = BOOTSTRAP_URL
        end
    end
    if tokens and tokens.entry_nonce then
        table.insert(headers, { "x-fb-entry-nonce", tokens.entry_nonce })
    end
end

return {
    get_tokens = get_tokens,
    down_reason = down_reason,
    invalidate = invalidate,
    is_rejection = is_rejection,
    apply_headers = apply_headers,
}
