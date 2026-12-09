local config = require("lapis.config").get()
local lapis = require("lapis")
local app = lapis.Application()
local date = require("date")
local helpers = require("lib.helpers")
local version = require("version")

local locales = require("i18n.languages")

app:enable("etlua")
app.layout = require("views.layout")
local api = require("lib.api")
local atom = require("lib.atom")
local media_proxy = require("lib.media_proxy")

app:include(media_proxy)
app:include(atom)
app:include(api)

local instagram = require("lib.instagram")
local stories = require("lib.instagram.web.stories")
local tagged = require("lib.instagram.web.user.tagged")
local missing = require("lib.instagram.web.user.missing")

math.randomseed(os.time())

-- generate the "view on instagram" link and set the theme.
app:before_filter(function(self)
    self.version = version -- set the version number
    self.view_on_instagram_link = "https://www.instagram.com" .. self.req.parsed_url.path
    if self.session.theme and config.themes[self.session.theme] then
        local theme = config.themes[self.session.theme]
        self.css_url = theme.url

        if theme.uses_base_theme then
            self.uses_base_theme = true
        end
    else
        local theme = config.themes[config.default_theme]
        self.css_url = theme.url

        if theme.uses_base_theme then
            self.uses_base_theme = true
        end
    end
end)

-- Set the language.
-- TODO: Accept-Language header support (currently only reads preferences)
app:before_filter(function(self)
    local language_code = self.session.language or "en"
    if not locales[language_code] then
        language_code = "en"
    end
    self.strings = locales[language_code].strings
end)

-- set cookie attributes. This code sets cookies to last for 7300 days.
app.cookie_attributes = function(self)
    local expires = date(true):adddays(7300):fmt("${http}")
    return "Expires=" .. expires .. "; Path=/; HttpOnly"
end

-- Error type and message only: raw Instagram responses (blob) stay out of logs.
local function describe_error(error)
    if type(error) ~= "table" then
        return tostring(error)
    end
    local info = type(error.error_info) == "table" and error.error_info or {}
    return tostring(error.error_type) .. ": " .. tostring(info.message or info.error_message)
end

-- HTTP status and page title for each error type.
local ERROR_STATUS = {
    not_found = { 404, "Not Found" },
    route_not_defined = { 404, "Not Found" },
    ratelimited = { 503, "Ratelimited" },
    null_content = { 410, "Unavailable" },
    network_error = { 500, "Error" },
    blocked = { 502, "Blocked" },
    session_unavailable = { 503, "Unavailable" },
}

local function error_status(error)
    local entry = ERROR_STATUS[error.error_type] or { 500, "Error" }
    return entry[1], entry[2]
end

local function render_error(self, error)
    -- Raw Instagram responses can contain the session account's data and
    -- tokens: keep them out of pages and logs unless explicitly enabled.
    self.show_error_details = config.show_error_details == true
    local info = error.error_info or {}
    local message = tostring(info.message or info.error_message)
    local blob = info.blob
    if self.show_error_details and blob and blob ~= "null" then
        ngx.log(ngx.WARN, "[error] ", tostring(error.error_type), ": ", message, " | blob: ", string.sub(tostring(blob), 1, 2000))
    else
        ngx.log(ngx.WARN, "[error] ", tostring(error.error_type), ": ", message)
    end
    self.error = error

    local status, title = error_status(error)
    self.page_title = title .. " | Kittygram"
    return { status = status, render = "error" }
end

app:get("/", function(self)
    self.about_message = config.about_message
    self.page_title = "kittygram"
    return { render = "index" }
end)

local function show_post(self)
    local post, comments = instagram.get_post(self.params.shortcode, self.params.cursor)

    if post.has_errors then
        return render_error(self, post)
    else
        self.post = post
        self.comments = comments

        if self.params.json == "true" and config.allow_json then
            return { json = { post, comments } }
        end
        self.page_title = "A post by " .. post.user.username
        return { render = "post" }
    end
end

app:get("/p/:shortcode(/)", show_post)
app:get("/:username/p/:shortcode(/)", show_post)
app:get("/reel/:shortcode(/)", show_post)
app:get("/:username/reel/:shortcode(/)", show_post)
app:get("/reels/:shortcode(/)", show_post)
app:get("/:username/reels/:shortcode(/)", show_post)
-- Compact view for iframes, on Instagram's own embed paths: only the post,
-- without navbar, layout or JavaScript, and without comments (one request to
-- Instagram less). /captioned adds the caption, as on Instagram.
-- ?theme=dark gives the dark variant.
local function show_embed(self, captioned)
    self.embed_theme = self.params.theme == "dark" and "dark" or "light"
    self.captioned = captioned
    self.shortcode = self.params.shortcode
    local post = instagram.get_post(self.params.shortcode, nil, true)
    if type(post) ~= "table" or post.has_errors then
        ngx.log(ngx.WARN, "[error] embed: ", describe_error(post))
        self.page_title = "Kittygram"
        local status = type(post) == "table" and error_status(post) or 500
        return { status = status, render = "embed", layout = false }
    end
    self.post = post
    self.page_title = "A post by " .. post.user.username .. " | Kittygram"
    return { render = "embed", layout = false }
end

local function show_embed_plain(self)
    return show_embed(self, false)
end

local function show_embed_captioned(self)
    return show_embed(self, true)
end

app:get("/p/:shortcode/embed(/)", show_embed_plain)
app:get("/reel/:shortcode/embed(/)", show_embed_plain)
app:get("/p/:shortcode/embed/captioned(/)", show_embed_captioned)
app:get("/reel/:shortcode/embed/captioned(/)", show_embed_captioned)

-- Active stories of a profile, needs the web session (use_for.stories).
local function show_stories(self)
    if not helpers.session_enabled_for("stories") then
        if helpers.session_configured_for("stories") then
            return render_error(self, helpers.create_error.session_unavailable())
        end
        return render_error(self, helpers.create_error.feature_not_supported())
    end
    local reel = stories.get_stories(self.params.id)
    if reel.has_errors then
        return render_error(self, reel)
    end
    self.reel = reel
    self.username = self.params.id
    self.page_title = "Stories by @" .. self.params.id .. " | Kittygram"
    return { render = "stories" }
end

-- A profile that Instagram reports as not found gets an explanation (renamed,
-- gone, or unknown) instead of the generic not found page.
local function explain_missing(self, error)
    if type(error) == "table" and error.error_type == "not_found" then
        return missing.explain(self.params.username, error)
    end
    return error
end

-- Posts a profile is tagged in (web session, use_for.tagged). The profile info
-- and user id come from the profile grid page, cached with the profile.
local function show_tagged(self)
    if not helpers.session_enabled_for("tagged") then
        if helpers.session_configured_for("tagged") then
            return render_error(self, helpers.create_error.session_unavailable())
        end
        return render_error(self, helpers.create_error.route_not_defined())
    end

    local user = instagram.get_user(self.params.username, nil, "all", "grid")
    if user.has_errors then
        return render_error(self, explain_missing(self, user))
    elseif type(user.info) ~= "table" or user.info.has_errors or not user.info.id then
        return render_error(self, type(user.info) == "table" and user.info.has_errors and user.info
            or helpers.create_error.unknown { message = "Could not read the profile." })
    end

    self.user = { info = user.info }
    if not user.info.is_private then
        local posts = tagged.get_tagged(user.info.id, self.params.after)
        if posts.has_errors then
            return render_error(self, posts)
        end
        self.user.grid = posts
    end

    self.selectors = { selected_feed = "tagged" }
    self.is_grid_only = true
    self.username = user.info.username or self.params.username
    if config.enable_atom then
        self.atom_link = "/" .. self.username .. "/atom.xml"
        self.atom_title = "Posts by @" .. self.username
    end
    self.page_title = "Posts tagging @" .. self.username .. " | kittygram"
    return { render = "user" }
end

app:get("/:username(/:path)(/)", function(self)
    -- /stories/<user> matches this route before the stories one.
    if self.params.username == "stories" and self.params.path then
        self.params.id = self.params.path
        return show_stories(self)
    end
    if self.params.path == "tagged" then
        return show_tagged(self)
    end

    self.selectors = {}

    local feed_type
    if self.params.path == "reels" then
        feed_type = "reels"
        self.selectors.selected_feed = "reels"
    elseif self.params.path then
        return render_error(self, helpers.create_error.route_not_defined())
    else
        feed_type = "all"
        self.selectors.selected_feed = "all"
    end

    -- Anonymously, Instagram only serves profile posts as a grid (thumbnails).
    -- List and tile views need full media, which needs the web session; the
    -- reels tab is always a grid. Unavailable views fall back to the grid.
    local timeline_views = helpers.session_enabled_for("user_posts") and feed_type ~= "reels"
    self.is_grid_only = not timeline_views

    local view_type
    if timeline_views and (self.params.view == "timeline" or self.params.view == "tile") then
        view_type = self.params.view
    else
        view_type = "grid"
    end
    self.selectors.selected_view = view_type

    local user = instagram.get_user(self.params.username, self.params.after, feed_type, view_type)

    if user.has_errors then
        return render_error(self, explain_missing(self, user))
    elseif user.grid and user.grid.has_errors then
        return render_error(self, explain_missing(self, user.grid))
    elseif user.timeline and user.timeline.has_errors then
        return render_error(self, explain_missing(self, user.timeline))
    else
        if config.enable_atom then
            self.atom_link = "/" .. self.params.username .. "/atom.xml"
            self.atom_title = "Posts by @" .. self.params.username
        end

        self.user = user

        if self.params.json == "true" and config.allow_json then
            return { json = user }
        end
        if not user.info.has_errors then
            self.username = user.info.username
        else
            -- fall back to the param if the username isn't available
            self.username = self.params.username
        end
        -- Stories and highlights need the web session. A profile page without
        -- its highlights tray is logged with the reason, since the page itself
        -- still loads.
        if helpers.session_enabled_for("stories") and feed_type == "all" then
            local info = user.info
            if type(info) ~= "table" or info.has_errors or not info.id then
                local reason = type(info) == "table" and info.has_errors and describe_error(info) or "no user id"
                ngx.log(ngx.WARN, "[highlights] no tray for @", tostring(self.username), ": profile info unavailable (", reason, ")")
            elseif not info.is_private then
                self.stories_enabled = true
                local tray = stories.get_highlights_tray(info.id)
                if type(tray) == "table" and not tray.has_errors then
                    self.highlights = tray.items
                else
                    ngx.log(ngx.WARN, "[highlights] no tray for @", tostring(self.username), ": ", describe_error(tray))
                end
            end
        end

        self.page_title = "@" .. self.username .. " | kittygram"

        return { render = "user" }
    end
end)

-- Stories and highlights need the web session (use_for.stories).
app:get("/stories/highlights/:id(/)", function(self)
    if not helpers.session_enabled_for("stories") then
        if helpers.session_configured_for("stories") then
            return render_error(self, helpers.create_error.session_unavailable())
        end
        return render_error(self, helpers.create_error.feature_not_supported())
    end
    local reel = stories.get_highlight(self.params.id)
    if reel.has_errors then
        return render_error(self, reel)
    end
    self.reel = reel
    self.username = reel.user and reel.user.username
    self.page_title = (reel.title or "Highlight") .. " | Kittygram"
    return { render = "stories" }
end)

app:get("/stories/:id(/:media_id)(/)", show_stories)

app:get("/search(/)", function(self)
    local instagram_url_regex = [[^(?:https?://)?(?:www\.)?instagram\.com/(?:p|reel|[^/]+/(?:p|reel))/([A-Za-z0-9_-]+)/?(?:\?.*)?$]]
    if self.params.q then
        -- check if a url leads to an instagram post, if so, redirect to that post.
        local url_match = ngx.re.match(self.params.q, instagram_url_regex, "jo")
        if url_match and url_match[1] then
            return { redirect_to = "/p/" .. tostring(url_match[1]) }
        end

        local search_results = instagram.search.search(self.params.q)
        if search_results.has_errors then
            return render_error(self, search_results)
        end
        self.page_title = 'Search for "' .. self.params.q .. '" | kittygram'
        self.search_query = self.params.q
        self.search_results = search_results

        return { render = "search_results" }
    else
        self.page_title = "Search | kittygram"
        return { render = "search" }
    end
end)

app:get("/popular(/)", function(self)
    local popular_page = instagram.search.popular_page()
    if popular_page.has_errors then
        return render_error(self, popular_page)
    end
    self.popular = popular_page
    self.page_title = "Popular | Kittygram"

    return { render = "popular" }
end)

app:get("/popular/:query(/)", function(self)
    local explore_results = instagram.search.explore(self.params.query, self.params.after)
    if explore_results.has_errors then
        return render_error(self, explore_results)
    end
    self.results = explore_results
    self.explore_query = self.params.query
    self.page_title = "Explore " .. self.params.query .. " | Kittygram"
    return { render = "explore" }
end)

-- RIP to instagram user "settings".
app:get("/settings(/)", function(self)
    self.languages = locales
    self.themes = config.themes
    if self.session.language then
        self.selected_language = self.session.language
    else
        self.selected_language = "en"
    end
    if self.session.theme then
        self.selected_theme = self.session.theme
    else
        self.selected_theme = config.default_theme
    end
    if self.session.disable_video_proxying == "on" then
        self.disable_video_proxying = true
    end
    if self.session.sticky_navbar ~= "off" then
        self.sticky_navbar = true
    end

    self.page_title = "Settings | Kittygram"
    return { render = "settings" }
end)

app:post("/settings/save(/)", function(self)
    self.session.language = self.params.language
    self.session.theme = self.params.theme
    self.session.disable_video_proxying = self.params.disable_video_proxying
    if self.params.sticky_navbar == "on" then
        self.session.sticky_navbar = "on"
    else
        self.session.sticky_navbar = "off"
    end

    return { redirect_to = "/" }
end)

app:post("/settings/reset(/)", function(self)
    self.session.language = nil
    self.session.theme = nil
    self.session.disable_video_proxying = nil
    self.session.sticky_navbar = "on"
    return { redirect_to = "/" }
end)

app:get("/*", function(self)
    return render_error(self, helpers.create_error.route_not_defined())
end)

return app
