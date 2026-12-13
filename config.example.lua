local config = require("lapis.config")

local cache = require("conf.cache")
local proxies = require("conf.proxies")
local themes = require("conf.themes")

-- more configurations in the /conf directory.

config({ "development", "production", "docker" }, {
    server = "nginx",
    default_theme = "auto",
    ipv6 = "off", -- change this to "on" to allow requests over ipv6. Will default to ipv4 otherwise.
    resolver = "8.8.8.8", -- DNS resolver, currently set to google's DNS server.
    trusted_certificate = "/etc/ssl/certs/ca-certificates.crt", -- a path to a file containing trusted CA certs. See: https://github.com/openresty/lua-nginx-module#lua_ssl_trusted_certificate
    themes = themes, -- see: conf/themes.lua
    proxies = proxies, -- see: conf/proxies.lua
    cache = cache, -- see: conf/cache.lua
    enable_atom = false, -- Whether to create Atom (better rss; supported by basically everything rss supports) feeds for users. Disabled by default due to the concerns mentioned here: https://cadence.moe/blog/2022-09-01-discontinuing-bibliogram
    base_atom_path = "http://localhost:8081/", -- Base path to use for generating links in atom feeds. Requires the trailing slash.
    post_fetch_mode = "graphql", -- The method used to fetch posts. Can also be `web` (currently broken), to fetch posts through html pages (this can break easily).
    about_message = "<p>The operator of this instance has not written a message yet.</p>", -- The about message to display on the homepage of your instance. Can contain any HTML.
    -- The browser Kittygram presents itself as to Instagram, on every request.
    -- With a web session, use the exact values of the browser the cookies were taken from.
    browser = {
        user_agent = "Mozilla/5.0 (X11; Linux x86_64; rv:162.0) Gecko/20100101 Firefox/162.0",
        accept_language = "en-US,en;q=0.5",
        -- Firefox sends no client hints. With a Chrome user agent, copy the sec-ch-* headers
        -- that browser sends, e.g. client_hints = { ["sec-ch-ua-mobile"] = "?0", ... }
        client_hints = false,
    },
    web_session = { -- **Really** basic session/auth support. Do not expect an account used here to survive.
        cookies = false, -- Replace with session cookies. Set browser.user_agent to the browser they were taken from.
        token_ttl = 3600, -- Seconds to cache the session tokens (fb_dtsg, lsd...) read from Instagram.
        -- When Instagram logs the session out (the bootstrap page answers 302), the
        -- session is not used for this many seconds, then tried once again.
        -- Restarting the instance with new cookies tries it right away.
        down_retry = 6 * 3600,
        -- Specify which endpoints to use auth for.
        -- currently, user_info and posts don't actually accept cookies.
        use_for = {
            search = true,
            posts = false, -- ONLY works is `post_fetch_mode` is not set to web.
            comments = false,
            user_posts = false, -- List/tile views and full-media Atom feeds. Off: grid only, Atom from grid data.
            user_info = false, -- Post count on profiles (Instagram hides it from anonymous visitors).
            stories = false, -- Stories and highlights. Stories are never marked as seen.
            tagged = false, -- Tagged tab on profiles (posts other accounts tagged the profile in).
        },
    },
    include_debug_headers = false, -- Whether to include debug headers (mentions whether cache was hit; which endpoints were accessed.)
    -- Override GraphQL doc_ids / query names when Instagram rotates them, without rebuilding.
    -- Keys are the query names in lib/instagram/web/graphql.lua (search, user_info, anon_initial_grid...).
    -- graphql_overrides = { search = { doc_id = "27706427925724183", query_name = "PolarisSearchBoxRefetchableQuery" } },
    show_error_details = false, -- Render raw Instagram responses on error pages and API errors. Keep off on public instances: with a web session they can expose the account. When enabled they are also written to the server log.
    ratelimits = {
        cooldown_on_ratelimit = true, -- If set to true, your instance will block requests until a ratelimit is over.
        window_length = 11 * 60, -- Instagram ratelimits based on an 11 minute sliding window. Here, you can set a custom window length.
        request_limit = 194, -- The number of requests to allow per-window.
        -- Longest pause after Instagram redirects anonymous profile pages to its login
        -- page. Pauses start at one window and double while the redirect continues.
        login_wall_max_cooldown = 2 * 3600,
    },
    secret = "CHANGE_THIS!", -- The secret used to sign tokens. Change this.
    require_api_token = true, -- Whether to require a token to use the api. Does not apply to the status or info endpoints.
    api_token_expire_length = 365 * 86400, -- How long an api token should last for before expiring, in seconds.
    sqlite = {
        database = "kittygram.sqlite",
    },
    redis = {
        host = "127.0.0.1",
        port = 6379,
    },
    http_sidecar = {
        enabled = false,
        url = "http://127.0.0.1:35358/fetch",
        proxy = false, -- This can be a SOCKS or HTTP proxy. Per-endpoint proxies will override this.
    },
})

config("development", {
    port = "8081",
    code_cache = "off",
    num_workers = "1",
    allow_json = true, -- allows json responses if the `json` get param is set to true. Useful for debugging.
})

config("production", {
    port = "80",
    code_cache = "on",
    num_workers = "4",
    allow_json = false,
})

-- configurations specific to docker.
-- this environment also checks for environment variables.
config("docker", {
    port = os.getenv("PORT") or "80",
    secret = os.getenv("SECRET") or "CHANGE_THIS!!",
    default_theme = os.getenv("DEFAULT_THEME") or "auto",
    code_cache = os.getenv("CODE_CACHE") or "on",
    num_workers = os.getenv("NUM_WORKERS") or "4",
    allow_json = os.getenv("ALLOW_JSON") == "true" or false,
    enable_atom = os.getenv("ENABLE_ATOM") == "true" or false,
    logging = os.getenv("DISABLE_LOGGING") == "true" and false or { server = true, queries = os.getenv("LOG_QUERIES") == "true", requests = true },
    base_atom_path = os.getenv("BASE_ATOM_PATH") or "http://localhost/", -- The base path for generating links in atom feeds. Requires the trailing slash.
    resolver = os.getenv("RESOLVER") or "127.0.0.11",
    ratelimits = {
        cooldown_on_ratelimit = os.getenv("COOLDOWN_ON_RATELIMIT") == "true" or true,
        window_length = tonumber(os.getenv("RATELIMIT_WINDOW_SIZE")) or 11 * 60,
        request_limit = tonumber(os.getenv("RATELIMIT_REQUEST_LIMIT")) or 194,
        login_wall_max_cooldown = tonumber(os.getenv("LOGIN_WALL_MAX_COOLDOWN")) or 2 * 3600,
    },
    about_message = os.getenv("ABOUT_MESSAGE") or "<p>The operator of this message has not written an about message yet.",
    require_api_token = os.getenv("REQUIRE_API_TOKEN") ~= "false",
    api_token_expire_length = tonumber(os.getenv("API_TOKEN_EXPIRE_LENGTH")) or 365 * 86400,
    http_sidecar = {
        enabled = os.getenv("USE_HTTP_SIDECAR") == "true" or false,
        url = os.getenv("HTTP_SIDECAR_URL") or "http://127.0.0.1:35358/fetch",
        proxy = os.getenv("HTTP_SIDECAR_PROXY") or false,
    },
    sqlite = {
        database = os.getenv("SQLITE_DATABASE") or "data/kittygram.sqlite", -- keep it in the mounted data/ volume
    },
    redis = {
        host = os.getenv("REDIS_HOST") or "redis",
        port = tonumber(os.getenv("REDIS_PORT")) or 6379,
    },
})
