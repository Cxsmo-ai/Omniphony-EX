-- Radiant Lyrics Native Port for mpv
-- Ported from https://github.com/meowarex/TidaLuna-Plugins/tree/main/plugins/radiant-lyrics-luna
-- Renders synced LRC / enhanced-LRC / NetEase YRC karaoke lyrics natively over animated cover art
-- via libass OSD overlays, with a full tabbed, mouse-clickable Settings GUI + persisted config.

local mp = require("mp")
local options = require("mp.options")
local utils = require("mp.utils")

-- ─── Settings (full parity with RadiantLyrics Settings.tsx) ─────────────────
local opts = {
    lyrics_enabled = true,
    lyrics_glow_enabled = true,
    text_glow = 30,
    lyrics_style = 2,            -- 0 = Line, 1 = Word, 2 = Syllable (Settings.tsx)
    lyrics_alignment = 0,        -- 0 = Radiant (Left), 1 = Classic (Center)
    lyrics_font_size = 100,      -- percentage (50..200)
    blur_inactive = true,
    context_aware_lyrics = true,
    bubbled_lyrics = true,
    romanize_lyrics = true,
    translate_lyrics = false,
    translate_language = "english",
    lyrics_api = true,
    allow_ai = true,
    radiant_ai = true,
    toast_level = 1,             -- 0 = none, 1 = errors, 2 = all
    syllable_look = "Standard",  -- "Standard" | "Legacy"
    show_instrumental_dots = true,
    rising_words = true,
    syllable_ease = false,
    karaoke_enabled = true,
    karaoke_estimated_fallback = true,
    karaoke_smooth_sweep = true,
    karaoke_max_estimated_line_secs = 8.0,
    karaoke_default_line_secs = 3.0,
    karaoke_min_word_secs = 0.06,
    karaoke_unsung_alpha = "77",
    karaoke_unsung_color = "&H9A9A9A&",
    lyrics_offset_ms = 0,
    hide_ui_enabled = false,
    player_bar_visible = false,
    quality_progress_color = true,
    integrated_seek_bar = false,
    floating_player_bar = true,
    progress_pill = true,
    one_handed_mode = false,
    player_bar_radius = 5,
    player_bar_spacing = 10,
    player_bar_blur = true,
    player_bar_blur_amount = 15,
    player_bar_tint_enabled = true,
    player_bar_tint = 5,
    player_bar_tint_color = "#000000",
    backdrop_enabled = true,
    animated_artwork = true,
    animated_artwork_fps = 25,
    cover_transitions = true,
    cover_transition_secs = 3,
    cover_follow_crossfade = true,
    backdrop_style = 0,          -- 0 = Kawarp, 1 = Aurora/Blur, 2 = Solid
    backdrop_playback_reactive = true,
    cover_everywhere = true,
    performance_mode = false,
    backdrop_opacity = 75,
    backdrop_warp = 100,
    backdrop_blur_passes = 6,
    backdrop_speed = 175,
    backdrop_contrast = 125,
    backdrop_saturation = 125,
    backdrop_dithering = 15,
    backdrop_scale = 100,
    backdrop_darken = 80,
    backdrop_tint_intensity = 15,
    schema_version = 2,
    lrc_url = "",
    font_name = "Segoe UI",
}

local DEFAULTS = {}
for k, v in pairs(opts) do DEFAULTS[k] = v end

options.read_options(opts, "radiant_lyrics")

-- ─── State ──────────────────────────────────────────────────────────────────
local osd_backdrop = mp.create_osd_overlay("ass-events")
local osd_lyrics   = mp.create_osd_overlay("ass-events")
local osd_bar      = mp.create_osd_overlay("ass-events")
local osd_menu     = mp.create_osd_overlay("ass-events")
osd_backdrop.z = 1
osd_lyrics.z   = 2
osd_bar.z      = 3
osd_menu.z     = 4

local lines = {}
local active_idx = 0
local last_line_change = 0
local track_loaded_wall = 0
local sync_pos = 0
local sync_wall = 0
local sync_paused = false
local sync_core_idle = false
local sync_speed = 1.0
local track_title = ""
local track_artist = ""
local track_quality = ""
local menu_open = false
local menu_tab = 1
local menu_idx = 1
local menu_scroll = 0
local audio_menu_open = false
local audio_menu_idx = 1
local audio_menu_scroll = 0
local audio_devices = {}
local last_mouse_wall = 0
local render_timer = nil
local art_timer = nil

-- ─── Helpers ────────────────────────────────────────────────────────────────
local function clamp(x, lo, hi)
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end

local function toast(msg, level)
    level = level or 2
    if opts.toast_level >= level then
        mp.osd_message("[Radiant Lyrics] " .. msg, 2.5)
    end
end

local function ass_escape(s)
    if not s then return "" end
    s = tostring(s)
    s = s:gsub("\\", "\\\\")
    s = s:gsub("{", "\\{")
    s = s:gsub("}", "\\}")
    s = s:gsub("\r", "")
    s = s:gsub("\n", "\\N")
    return s
end

local function hex_to_ass_bgr(hex)
    hex = tostring(hex or "#000000"):gsub("#", "")
    if #hex ~= 6 then return "000000" end
    return hex:sub(5, 6) .. hex:sub(3, 4) .. hex:sub(1, 2)
end

local function alpha_hex(opacity_0_to_100)
    local a = math.floor(clamp(100 - opacity_0_to_100, 0, 100) * 2.55 + 0.5)
    return string.format("%02X", a)
end

local function rounded_rect_path(x, y, w, h, r)
    r = math.min(r, w / 2, h / 2)
    local k = r * 0.55228475
    return string.format(
        "m %.1f %.1f l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f " ..
        "l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f " ..
        "l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f " ..
        "l %.1f %.1f b %.1f %.1f %.1f %.1f %.1f %.1f",
        x + r, y, x + w - r, y,
        x + w - r + k, y, x + w, y + r - k, x + w, y + r,
        x + w, y + h - r,
        x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h,
        x + r, y + h,
        x + r - k, y + h, x, y + h - r + k, x, y + h - r,
        x, y + r,
        x, y + r - k, x + r - k, y, x + r, y
    )
end

-- ─── LRC / Enhanced-LRC / NetEase YRC Parsers ───────────────────────────────
local function parse_timestamp(mm, ss, frac)
    return (tonumber(mm) or 0) * 60 + (tonumber(ss) or 0) + (tonumber("0." .. (frac or "0")) or 0)
end

local function parse_enhanced_words(text, offset_ms)
    local off_s = (offset_ms or 0) / 1000.0
    local words, has_tags, pos = {}, false, 1
    while pos <= #text do
        local s, e, mm, ss, frac = text:find("<(%d+):(%d+)[%.%:](%d+)>", pos)
        if not s then
            local rem = text:sub(pos)
            if has_tags and rem ~= "" then
                table.insert(words, { time = words[#words] and words[#words].time or 0, text = rem })
            end
            break
        end
        has_tags = true
        if s > pos then
            local pre = text:sub(pos, s - 1)
            if pre ~= "" then table.insert(words, { time = parse_timestamp(mm, ss, frac) - off_s, text = pre }) end
        end
        local ns = text:find("<(%d+):(%d+)[%.%:](%d+)>", e + 1)
        local chunk = ns and text:sub(e + 1, ns - 1) or text:sub(e + 1)
        table.insert(words, { time = parse_timestamp(mm, ss, frac) - off_s, text = chunk })
        pos = ns or (#text + 1)
    end
    return has_tags and words or nil
end

local function strip_word_tags(text)
    return (text:gsub("<%d+:%d+[%.%:]%d+>", ""))
end

local function extract_singer_tag(text)
    local singer, rest = text:match("^%s*(v%d+):%s*(.*)$")
    if singer then return singer, rest end
    local bg = text:match("^%s*%[bg%]%s*(.*)$") or text:match("^%s*bg:%s*(.*)$")
    if bg then return "bg", bg end
    return nil, text
end

local function parse_lrc(raw)
    if not raw or raw == "" then return {} end
    local parsed, offset_ms = {}, 0
    for raw_line in raw:gmatch("[^\r\n]+") do
        local off = raw_line:match("^%[offset:([+-]?%d+)%]")
        if off then
            offset_ms = tonumber(off) or 0
        else
            local tags, rest = {}, raw_line
            while true do
                local mm, ss, frac, tail = rest:match("^%[(%d+):(%d+)[%.%:](%d+)%](.*)$")
                if not mm then
                    mm, ss, tail = rest:match("^%[(%d+):(%d+)%](.*)$")
                    frac = "0"
                end
                if not mm then break end
                table.insert(tags, parse_timestamp(mm, ss, frac) - (offset_ms / 1000.0))
                rest = tail
            end
            if #tags > 0 then
                local clean_raw = strip_word_tags(rest):gsub("^%s+", ""):gsub("%s+$", "")
                local singer, clean = extract_singer_tag(clean_raw)
                local words = parse_enhanced_words(rest, offset_ms)
                for _, t in ipairs(tags) do
                    table.insert(parsed, { time = t, text = clean, singer = singer, words = words })
                end
            end
        end
    end
    table.sort(parsed, function(a, b) return a.time < b.time end)
    local merged = {}
    for _, item in ipairs(parsed) do
        local prev = merged[#merged]
        if prev and math.abs(prev.time - item.time) < 0.05 and item.text ~= "" then
            if not prev.trans then prev.trans = item.text elseif not prev.roma then prev.roma = item.text end
        else
            table.insert(merged, item)
        end
    end
    return merged
end

local function parse_yrc(raw)
    if not raw or raw == "" then return {} end
    local parsed = {}
    for raw_line in raw:gmatch("[^\r\n]+") do
        local ls, ld, rest = raw_line:match("^%[(%d+),(%d+)%](.*)$")
        if ls and rest then
            local words, full, pos = {}, {}, 1
            while pos <= #rest do
                local s, e, ws, wd = rest:find("%((%d+),(%d+),%d+%)", pos)
                local is_krc = false
                if not s then
                    s, e, ws, wd = rest:find("<(%d+),(%d+),%d+>", pos)
                    is_krc = true
                end
                if not s then break end
                local ns = is_krc and rest:find("<%d+,%d+,%d+>", e + 1) or rest:find("%(%d+,%d+,%d+%)", e + 1)
                local wtxt = ns and rest:sub(e + 1, ns - 1) or rest:sub(e + 1)
                local w_abs_ms = is_krc and (tonumber(ls) + tonumber(ws)) or tonumber(ws)
                table.insert(words, { time = w_abs_ms / 1000.0, dur = (tonumber(wd) or 0) / 1000.0, text = wtxt })
                table.insert(full, wtxt)
                pos = ns or (#rest + 1)
            end
            local raw_txt = table.concat(full):gsub("^%s+", ""):gsub("%s+$", "")
            local singer, text = extract_singer_tag(raw_txt)
            table.insert(parsed, { time = tonumber(ls) / 1000.0, dur = (tonumber(ld) or 0) / 1000.0, text = text, singer = singer, words = #words > 0 and words or nil })
        end
    end
    table.sort(parsed, function(a, b) return a.time < b.time end)
    return parsed
end

local function attach_sub_lrc(base_lines, sub_raw, field)
    if not sub_raw or sub_raw == "" or #base_lines == 0 then return end
    for _, s in ipairs(parse_lrc(sub_raw)) do
        if s.text ~= "" then
            local best_i, best_d = nil, 0.35
            for i, b in ipairs(base_lines) do
                local d = math.abs(b.time - s.time)
                if d < best_d then best_d = d; best_i = i end
            end
            if best_i then
                if not base_lines[best_i][field] then base_lines[best_i][field] = s.text end
                if field == "roma" and s.words then base_lines[best_i].roma_words = s.words end
            end
        end
    end
end

-- ─── Lyrics Loader ──────────────────────────────────────────────────────────
local function read_file_text(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    if content and content:sub(1, 3) == "\239\187\191" then content = content:sub(4) end
    return content
end

local function fetch_http_text(url)
    if not url or url == "" then return nil end
    local res = mp.command_native({
        name = "subprocess", playback_only = false, capture_stdout = true,
        args = { "curl.exe", "-sS", "-L", "--max-time", "8", url },
    })
    if res and res.status == 0 and res.stdout and res.stdout ~= "" then return res.stdout end
    return nil
end

-- ─── Word-by-Word Synthesis, Normalization & Smooth Sweep ──────────────────
local function utf8_chars(s)
    local out = {}
    for ch in tostring(s or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        out[#out + 1] = ch
    end
    return out
end

local function utf8_codepoint(ch)
    local a, b, c, d = ch:byte(1, 4)
    if not a then return 0
    elseif a < 128 then return a
    elseif a < 224 and b then return (a - 192) * 64 + b - 128
    elseif a < 240 and b and c then return (a - 224) * 4096 + (b - 128) * 64 + c - 128
    elseif d then return (a - 240) * 262144 + (b - 128) * 4096 + (c - 128) * 64 + d - 128
    end
    return 0
end

local function is_cjk_char(ch)
    local cp = utf8_codepoint(ch)
    return (cp >= 0x3400 and cp <= 0x9FFF) or (cp >= 0x20000 and cp <= 0x3134F) or (cp >= 0x3040 and cp <= 0x30FF)
end

local function tokenize_lyrics(text)
    local tokens, current = {}, ""
    local function flush()
        if current ~= "" then tokens[#tokens + 1] = current; current = "" end
    end
    for _, ch in ipairs(utf8_chars(text)) do
        if ch:match("%s") then
            if current ~= "" then
                current = current .. ch
                flush()
            elseif #tokens > 0 then
                tokens[#tokens] = tokens[#tokens] .. ch
            else
                current = current .. ch
            end
        elseif is_cjk_char(ch) then
            flush()
            tokens[#tokens + 1] = ch
        else
            current = current .. ch
        end
    end
    flush()
    return tokens
end

local function word_weight(text)
    local clean = text:gsub("%s", ""):gsub("%p", "")
    local chars = utf8_chars(clean)
    if #chars == 0 then return 0.15 end
    if #chars == 1 and is_cjk_char(chars[1]) then return 1.0 end
    local vowels = 0
    for _ in clean:lower():gmatch("[aeiouy]+") do vowels = vowels + 1 end
    return math.max(0.65, #chars * 0.30 + vowels * 0.70)
end

local function synthesize_words(text, start_t, end_t)
    local tokens = tokenize_lyrics(text)
    local words, weights = {}, {}
    local duration = math.max(0, end_t - start_t)
    if #tokens == 0 or duration <= 0 then return words end
    local min_dur = math.min(opts.karaoke_min_word_secs or 0.06, duration / #tokens)
    local remaining = duration - min_dur * #tokens
    local total_weight = 0
    for i, token in ipairs(tokens) do
        weights[i] = word_weight(token)
        total_weight = total_weight + weights[i]
    end
    local cursor = start_t
    for i, token in ipairs(tokens) do
        local dur = min_dur + (total_weight > 0 and (remaining * weights[i] / total_weight) or 0)
        if i == #tokens then dur = math.max(0, end_t - cursor) end
        words[#words + 1] = { text = token, time = cursor, dur = dur, estimated = true }
        cursor = cursor + dur
    end
    return words
end

local function next_distinct_time(items, index)
    local t = items[index].time
    for j = index + 1, #items do
        if items[j].time > t + 0.001 then return items[j].time end
    end
    return nil
end

local function normalize_singer_words(item)
    if not item.words or #item.words == 0 then return end
    local full = {}
    for _, w in ipairs(item.words) do full[#full + 1] = w.text end
    local raw = table.concat(full)
    local singer, clean = extract_singer_tag(raw)
    if not singer then return end
    item.singer = item.singer or singer
    item.text = clean
    local remove = #raw - #clean
    local filtered = {}
    for _, w in ipairs(item.words) do
        local wt = w.text
        if remove >= #wt then
            remove = remove - #wt
        else
            if remove > 0 then wt = wt:sub(remove + 1); remove = 0 end
            if wt ~= "" then
                filtered[#filtered + 1] = { text = wt, time = w.time, dur = w.dur, estimated = w.estimated }
            end
        end
    end
    item.words = filtered
end

local function finalize_karaoke(items, media_duration)
    local stats = { native = 0, estimated = 0, untimed = 0 }
    for i, item in ipairs(items) do
        normalize_singer_words(item)
        local start_t = item.time
        local next_t = next_distinct_time(items, i)
        local end_t
        if item.dur and item.dur > 0 then
            end_t = start_t + item.dur
        elseif next_t then
            end_t = math.min(next_t, start_t + (opts.karaoke_max_estimated_line_secs or 8.0))
        else
            end_t = start_t + (opts.karaoke_default_line_secs or 3.0)
        end
        if not item.dur and media_duration and media_duration > start_t then
            end_t = math.min(end_t, media_duration)
        end
        end_t = math.max(start_t, end_t)
        item.end_time = end_t

        if item.words and #item.words > 0 and item.timing_source ~= "estimated" then
            item.timing_source = item.timing_source or "native"
            for wi, w in ipairs(item.words) do
                local following = item.words[wi + 1]
                if not w.dur or w.dur <= 0 then
                    local w_end = following and following.time or end_t
                    w.dur = math.max(0, w_end - w.time)
                end
                item.end_time = math.max(item.end_time, w.time + w.dur)
            end
            stats.native = stats.native + 1
        elseif opts.karaoke_estimated_fallback and item.text and item.text:match("%S") and item.timing_source ~= "estimated" then
            item.words = synthesize_words(item.text, start_t, end_t)
            item.timing_source = "estimated"
            stats.estimated = stats.estimated + 1
        elseif item.timing_source == "estimated" then
            stats.estimated = stats.estimated + 1
        else
            stats.untimed = stats.untimed + 1
        end

        if item.roma and item.roma ~= item.text and not item.roma_words then
            item.roma_words = synthesize_words(item.roma, start_t, item.end_time)
            item.roma_timing_source = "estimated"
        end
    end
    mp.msg.info(string.format("KARAOKE_READY native=%d estimated=%d untimed=%d", stats.native, stats.estimated, stats.untimed))
    return items
end

local function word_progress(word, t)
    local dur = word.dur or 0
    if dur <= 0 then return (t >= word.time) and 1 or 0 end
    return clamp((t - word.time) / dur, 0, 1)
end

local function mix_number(a, b, p)
    return math.floor(a + (b - a) * p + 0.5)
end

local function mix_ass_color(from_c, to_c, p)
    local a = tonumber(tostring(from_c):match("&H(%x+)&"), 16) or 0x9A9A9A
    local b = tonumber(tostring(to_c):match("&H(%x+)&"), 16) or 0xFFFFFF
    local blue = mix_number(math.floor(a / 65536) % 256, math.floor(b / 65536) % 256, p)
    local green = mix_number(math.floor(a / 256) % 256, math.floor(b / 256) % 256, p)
    local red = mix_number(a % 256, b % 256, p)
    return string.format("&H%02X%02X%02X&", blue, green, red)
end

local function smoothstep01(p)
    p = clamp(p, 0, 1)
    return p * p * (3 - 2 * p)
end

local function effective_word_progress(word, t)
    local dur = word.dur or 0
    if dur <= 0 then return (t >= word.time) and 1 or 0 end
    local p = clamp((t - word.time) / dur, 0, 1)
    return opts.syllable_ease and smoothstep01(p) or p
end

local function karaoke_ass(words, t, sung_color)
    local parts = {}
    local dim_color = opts.karaoke_unsung_color or "&H9A9A9A&"
    local dim_alpha = tonumber(opts.karaoke_unsung_alpha or "77", 16) or 0x77
    local use_sweep = (opts.lyrics_style == 2) and opts.karaoke_smooth_sweep and (opts.syllable_look ~= "Legacy")
    local is_word_step = (opts.lyrics_style == 1) or (opts.syllable_look == "Legacy")
    for _, w in ipairs(words or {}) do
        local p = effective_word_progress(w, t)
        if p <= 0 or p >= 1 or not use_sweep then
            local active = p >= 1 or (p > 0 and (is_word_step or not use_sweep))
            parts[#parts + 1] = string.format("{\\1c%s\\1a&H%02X&}%s", active and sung_color or dim_color, active and 0 or dim_alpha, ass_escape(w.text))
        else
            local chars = utf8_chars(w.text)
            local count = #chars
            for ci, ch in ipairs(chars) do
                local cp = clamp(p * count - ci + 1, 0, 1)
                local col = mix_ass_color(dim_color, sung_color, cp)
                local alpha = mix_number(dim_alpha, 0, cp)
                parts[#parts + 1] = string.format("{\\1c%s\\1a&H%02X&}%s", col, alpha, ass_escape(ch))
            end
        end
    end
    return table.concat(parts)
end

local function glow_ass(words, t, sung_color, glow_opacity_pct)
    local parts = {}
    local sung_alpha = math.floor(clamp(100 - glow_opacity_pct, 0, 100) * 2.55 + 0.5)
    local use_sweep = (opts.lyrics_style == 2) and opts.karaoke_smooth_sweep and (opts.syllable_look ~= "Legacy")
    for _, w in ipairs(words or {}) do
        local p = effective_word_progress(w, t)
        if p <= 0 then
            parts[#parts + 1] = string.format("{\\1c%s\\1a&HFF&}%s", sung_color, ass_escape(w.text))
        elseif p >= 1 or not use_sweep then
            parts[#parts + 1] = string.format("{\\1c%s\\1a&H%02X&}%s", sung_color, sung_alpha, ass_escape(w.text))
        else
            local chars = utf8_chars(w.text)
            local count = #chars
            for ci, ch in ipairs(chars) do
                local cp = clamp(p * count - ci + 1, 0, 1)
                local alpha = mix_number(255, sung_alpha, cp)
                parts[#parts + 1] = string.format("{\\1c%s\\1a&H%02X&}%s", sung_color, alpha, ass_escape(ch))
            end
        end
    end
    return table.concat(parts)
end

local function load_lyrics_raw()
    lines = {}
    active_idx = 0
    local path = mp.get_property("path") or ""
    local meta = mp.get_property_native("metadata") or {}
    track_title = meta.title or meta.TITLE or mp.get_property("media-title") or ""
    if track_title:match("^[A-Za-z0-9%+/=_-]+$") and #track_title > 20 then track_title = "Now Playing" end
    track_artist = meta.artist or meta.ARTIST or meta.album_artist or ""
    local fmt = mp.get_property("audio-codec-name") or ""
    local sr = mp.get_property_number("audio-params/samplerate") or 0
    track_quality = fmt ~= "" and (fmt:upper() .. (sr > 0 and string.format(" %.1f kHz", sr / 1000) or "")) or ""

    if path ~= "" and not path:match("^https?://") then
        local stem = path:match("^(.*)%.[a-zA-Z0-9]+$") or path
        for _, spec in ipairs({
            { ext = ".yrc", parser = parse_yrc },
            { ext = ".krc", parser = parse_yrc },
            { ext = ".elrc", parser = parse_lrc },
            { ext = ".lrc", parser = parse_lrc },
            { ext = ".LRC", parser = parse_lrc },
        }) do
            local txt = read_file_text(stem .. spec.ext)
            if txt then
                lines = spec.parser(txt)
                if #lines > 0 then toast("Loaded sidecar " .. spec.ext, 2); return end
            end
        end
    end

    for _, key in ipairs({ "LYRICS", "lyrics", "SYNCEDLYRICS", "UNSYNCEDLYRICS", "TXXX:LYRICS" }) do
        local val = meta[key]
        if type(val) == "string" and val ~= "" then
            local parsed = parse_lrc(val)
            if #parsed > 0 then lines = parsed; toast("Loaded embedded synced lyrics", 2); return end
        end
    end

    local target_lrc_url = opts.lrc_url
    if target_lrc_url == "" and path:match("^https?://") then
        local base = path:match("^(https?://[^/]+)")
        local tid = path:match("[?&]s=(%d+)") or path:match("/play/(%d+)") or path:match("/stream/(%d+)")
        if base and tid then
            target_lrc_url = base .. "/lyric/" .. tid
        end
    end

    if target_lrc_url ~= "" then
        mp.msg.info("Fetching LRC URL: " .. target_lrc_url)
        local raw = fetch_http_text(target_lrc_url)
        if raw then
            if raw:sub(1, 1) == "{" then
                local ok, j = pcall(utils.parse_json, raw)
                if ok and type(j) == "table" then
                    if type(j.yrc) == "string" and j.yrc ~= "" then lines = parse_yrc(j.yrc) end
                    if #lines == 0 and type(j.lrc) == "string" and j.lrc ~= "" then lines = parse_lrc(j.lrc) end
                    if #lines > 0 then
                        if type(j.tlyric) == "string" and (opts.translate_language == "chinese" or not j.tlyric:find("[\228-\233]")) then attach_sub_lrc(lines, j.tlyric, "trans") end
                        if type(j.romalrc) == "string" then attach_sub_lrc(lines, j.romalrc, "roma") end
                        mp.msg.info(string.format("Loaded %d remote NetEase lyric lines (karaoke=%s)", #lines, tostring(j.yrc ~= nil and j.yrc ~= "")))
                        toast("Loaded remote NetEase lyrics" .. (j.yrc and j.yrc ~= "" and " (karaoke)" or ""), 2)
                        return
                    end
                end
            else
                lines = parse_lrc(raw)
                if #lines > 0 then toast("Loaded remote LRC", 2); return end
            end
        end
    end

    if opts.lyrics_api and track_title ~= "" and track_artist ~= "" then
        local q = string.format("https://lrclib.net/api/get?artist_name=%s&track_name=%s", track_artist:gsub(" ", "%%20"), track_title:gsub(" ", "%%20"))
        local raw = fetch_http_text(q)
        if raw and raw:sub(1, 1) == "{" then
            local ok, j = pcall(utils.parse_json, raw)
            if ok and type(j) == "table" and type(j.syncedLyrics) == "string" then
                lines = parse_lrc(j.syncedLyrics)
                if #lines > 0 then toast("Loaded lyrics from LRCLIB", 2); return end
            end
        end
    end
end

local function load_lyrics_for_current_track()
    load_lyrics_raw()
    lines = finalize_karaoke(lines, mp.get_property_number("duration"))
end

-- ─── Animated Cover Art Engine ──────────────────────────────────────────────
local function is_still_cover()
    local vid = mp.get_property_number("vid")
    if not vid then return false end
    local fps = mp.get_property_number("container-fps") or 0
    return fps <= 2
end

local function update_animated_artwork()
    if not is_still_cover() then return end
    if not opts.animated_artwork or opts.performance_mode then
        mp.set_property_number("video-zoom", opts.cover_everywhere and 0.12 or 0)
        mp.set_property_number("video-pan-x", 0)
        mp.set_property_number("video-pan-y", 0)
        return
    end
    local now_w = mp.get_time()
    local speed_mul = clamp(opts.backdrop_speed / 175.0, 0.2, 3.0)
    local base_zoom = opts.cover_everywhere and 0.22 or 0.06
    local trans_zoom = 0
    if opts.cover_transitions and track_loaded_wall > 0 then
        local elapsed = now_w - track_loaded_wall
        local dur = math.max(0.5, opts.cover_transition_secs)
        if elapsed < dur then
            local p = 1.0 - (elapsed / dur)
            trans_zoom = 0.14 * (p * p)
        end
    end
    local breath = (not sync_paused or not opts.backdrop_playback_reactive)
        and (0.045 * math.sin(now_w * 0.55 * speed_mul))
        or 0
    local pan_x = (not sync_paused) and (0.025 * math.sin(now_w * 0.35 * speed_mul)) or 0
    local pan_y = (not sync_paused) and (0.020 * math.cos(now_w * 0.28 * speed_mul)) or 0
    mp.set_property_number("video-zoom", base_zoom + trans_zoom + breath)
    mp.set_property_number("video-pan-x", pan_x)
    mp.set_property_number("video-pan-y", pan_y)
end

local function restart_art_timer()
    if art_timer then art_timer:kill(); art_timer = nil end
    local fps = clamp(opts.animated_artwork_fps or 25, 5, 60)
    art_timer = mp.add_periodic_timer(1.0 / fps, update_animated_artwork)
end

-- ─── Tabbed Settings GUI Definitions (All Radiant Lyrics Settings) ──────────
local TABS = {
    {
        name = "Lyrics",
        items = {
            { key = "lyrics_enabled",             label = "Lyrics Overlay",           kind = "bool" },
            { key = "lyrics_style",               label = "Lyrics Style",             kind = "enum", choices = { [0] = "Line", [1] = "Word", [2] = "Syllable" }, min = 0, max = 2 },
            { key = "lyrics_alignment",           label = "Lyrics Alignment",         kind = "enum", choices = { [0] = "Radiant (Left)", [1] = "Classic (Center)" }, min = 0, max = 1 },
            { key = "lyrics_font_size",           label = "Font Size (%)",            kind = "int",  step = 5,  min = 50,  max = 200 },
            { key = "lyrics_glow_enabled",        label = "Lyrics Glow Effect",       kind = "bool" },
            { key = "text_glow",                  label = "Text Glow",                kind = "int",  step = 5,  min = 0,   max = 100 },
            { key = "blur_inactive",              label = "Blur Inactive",            kind = "bool" },
            { key = "context_aware_lyrics",       label = "Context Aware Lyrics",     kind = "bool" },
            { key = "bubbled_lyrics",             label = "Bubbled Lyrics",           kind = "bool" },
            { key = "rising_words",               label = "Rising Words",             kind = "bool" },
            { key = "show_instrumental_dots",     label = "Instrumental Dots",        kind = "bool" },
            { key = "syllable_look",              label = "Syllable Look",            kind = "str_enum", choices = { "Standard", "Legacy" } },
            { key = "syllable_ease",              label = "Syllable Ease",            kind = "bool" },
            { key = "karaoke_smooth_sweep",       label = "Smooth Syllable Sweep",    kind = "bool" },
            { key = "karaoke_estimated_fallback", label = "Synthesize LRC Words",     kind = "bool" },
            { key = "lyrics_offset_ms",           label = "Lyrics Offset (ms)",       kind = "int",  step = 25, min = -5000, max = 5000 },
        },
    },
    {
        name = "Translation & API",
        items = {
            { key = "translate_lyrics",       label = "Translate Lyrics",         kind = "bool" },
            { key = "translate_language",     label = "Translate Language",       kind = "str_enum", choices = { "english", "spanish", "french", "german", "portuguese", "italian", "russian", "japanese", "korean", "chinese" } },
            { key = "romanize_lyrics",        label = "Romanize Lyrics",          kind = "bool" },
            { key = "lyrics_api",             label = "Lyrics API",               kind = "bool" },
            { key = "allow_ai",               label = "AI Features",              kind = "bool" },
            { key = "radiant_ai",             label = "Radiant AI",               kind = "bool" },
            { key = "toast_level",            label = "Toasts",                   kind = "enum", choices = { [0] = "None", [1] = "Errors", [2] = "All" }, min = 0, max = 2 },
        },
    },
    {
        name = "Cover & Kawarp",
        items = {
            { key = "backdrop_enabled",           label = "Custom Backdrop",          kind = "bool" },
            { key = "backdrop_style",             label = "Backdrop Style",           kind = "enum", choices = { [0] = "Kawarp", [1] = "Aurora", [2] = "Solid" }, min = 0, max = 2 },
            { key = "animated_artwork",           label = "Animated Artwork",         kind = "bool" },
            { key = "animated_artwork_fps",       label = "Animated Artwork FPS",     kind = "int",  step = 1,  min = 1,   max = 25 },
            { key = "cover_transitions",          label = "Cover Transitions",        kind = "bool" },
            { key = "cover_transition_secs",      label = "Transition Duration (s)",  kind = "int",  step = 1,  min = 1,   max = 15 },
            { key = "cover_follow_crossfade",     label = "Follow Crossfade",         kind = "bool" },
            { key = "cover_everywhere",           label = "Cover Everywhere",         kind = "bool" },
            { key = "backdrop_playback_reactive", label = "Playback Reactive",        kind = "bool" },
            { key = "backdrop_opacity",           label = "Backdrop Opacity (%)",     kind = "int",  step = 5,  min = 0,   max = 100 },
            { key = "backdrop_darken",            label = "Auto Darken Covers (%)",   kind = "int",  step = 5,  min = 0,   max = 100 },
            { key = "backdrop_warp",              label = "Warp Intensity (%)",       kind = "int",  step = 5,  min = 0,   max = 100 },
            { key = "backdrop_blur_passes",       label = "Blur Passes",              kind = "int",  step = 1,  min = 1,   max = 40 },
            { key = "backdrop_speed",             label = "Animation Speed (%)",      kind = "int",  step = 5,  min = 0,   max = 500 },
            { key = "backdrop_contrast",          label = "Contrast (%)",             kind = "int",  step = 5,  min = 0,   max = 300 },
            { key = "backdrop_saturation",        label = "Saturation (%)",           kind = "int",  step = 5,  min = 0,   max = 400 },
            { key = "backdrop_scale",             label = "Backdrop Scale (%)",       kind = "int",  step = 5,  min = 10,  max = 400 },
            { key = "backdrop_dithering",         label = "Dithering",                kind = "int",  step = 1,  min = 0,   max = 100 },
            { key = "backdrop_tint_intensity",    label = "Tint Intensity (%)",       kind = "int",  step = 5,  min = 0,   max = 100 },
        },
    },
    {
        name = "Player Bar & UI",
        items = {
            { key = "player_bar_visible",      label = "Player Bar Visible",       kind = "bool" },
            { key = "floating_player_bar",     label = "Floating Player Bar",      kind = "bool" },
            { key = "integrated_seek_bar",     label = "Integrated Seek Bar",      kind = "bool" },
            { key = "progress_pill",           label = "Progress Pill",            kind = "bool" },
            { key = "quality_progress_color",  label = "Quality Seeker Color",     kind = "bool" },
            { key = "one_handed_mode",         label = "One-Handed Controls",      kind = "bool" },
            { key = "player_bar_radius",       label = "Bar Corner Radius",        kind = "int",  step = 2,  min = 0,   max = 50 },
            { key = "player_bar_spacing",      label = "Bar Edge Spacing",         kind = "int",  step = 2,  min = 0,   max = 50 },
            { key = "player_bar_blur",         label = "Player Bar Blur",          kind = "bool" },
            { key = "player_bar_blur_amount",  label = "Bar Blur Amount",          kind = "int",  step = 5,  min = 0,   max = 100 },
            { key = "player_bar_tint_enabled", label = "Player Bar Tint",          kind = "bool" },
            { key = "player_bar_tint",         label = "Tint Opacity (0-10)",      kind = "int",  step = 1,  min = 0,   max = 10 },
            { key = "player_bar_tint_color",   label = "Bar Tint Color",           kind = "str_enum", choices = { "#000000", "#101018", "#1a1026", "#0a1a2a", "#1a0a14", "#1f2937" } },
            { key = "hide_ui_enabled",         label = "Hide UI Feature",          kind = "bool" },
            { key = "performance_mode",        label = "Performance Mode",         kind = "bool" },
        },
    },
}

local function save_settings()
    local cfg_dir = mp.command_native({ "expand-path", "~~/script-opts" })
    mp.command_native({ name = "subprocess", playback_only = false, args = { "cmd", "/c", "mkdir", cfg_dir } })
    local path = utils.join_path(cfg_dir, "radiant_lyrics.conf")
    local f = io.open(path, "wb")
    if not f then toast("Failed to save settings", 1); return end
    local keys = {}
    for k in pairs(opts) do table.insert(keys, k) end
    table.sort(keys)
    for _, k in ipairs(keys) do f:write(string.format("%s=%s\n", k, tostring(opts[k]))) end
    f:close()
    toast("Saved to radiant_lyrics.conf", 2)
end

-- ─── Sync Clock ─────────────────────────────────────────────────────────────
local function get_synced_time()
    local raw_pos = mp.get_property_number("time-pos")
    local now_wall = mp.get_time()
    if raw_pos ~= nil and (sync_wall == 0 or math.abs(raw_pos - sync_pos) > 0.001) then
        sync_pos = raw_pos
        sync_wall = now_wall
    elseif sync_wall == 0 then
        sync_pos = raw_pos or 0
        sync_wall = now_wall
    end
    local interp = sync_pos
    if not sync_paused and not sync_core_idle then
        interp = sync_pos + clamp(now_wall - sync_wall, 0, 0.25) * (sync_speed or 1.0)
    end
    return interp - (mp.get_property_number("audio-delay") or 0) + (opts.lyrics_offset_ms / 1000.0)
end

-- ─── GUI Hitboxes (in 1280x720 virtual coords) ──────────────────────────────
local MX, MY, MW, MH = 160, 32, 960, 610
local VISIBLE_ROWS = 11
local ROW_Y0, ROW_H = MY + 114, 38
local TAB_Y, TAB_H = MY + 62, 34
local BAR_H = 60
local AUD_BTN_X, AUD_BTN_Y, AUD_BTN_W, AUD_BTN_H = 858, 720 - BAR_H + 10, 148, 28
local LYR_BTN_X, LYR_BTN_Y, LYR_BTN_W, LYR_BTN_H = 1016, 720 - BAR_H + 10, 92, 28
local GEAR_X, GEAR_Y, GEAR_W, GEAR_H = 1118, 720 - BAR_H + 10, 142, 28

local function adjust_item(item, dir)
    if not item then return end
    if item.kind == "bool" then
        opts[item.key] = not opts[item.key]
    elseif item.kind == "int" then
        opts[item.key] = clamp((opts[item.key] or 0) + dir * item.step, item.min, item.max)
    elseif item.kind == "enum" then
        local v = (opts[item.key] or 0) + dir
        if v < item.min then v = item.max elseif v > item.max then v = item.min end
        opts[item.key] = v
    elseif item.kind == "str_enum" then
        local cur_i = 1
        for i, c in ipairs(item.choices) do if c == opts[item.key] then cur_i = i break end end
        opts[item.key] = item.choices[((cur_i - 1 + dir) % #item.choices) + 1]
    end
    if item.key == "animated_artwork_fps" then restart_art_timer() end
    if item.key == "backdrop_enabled" or item.key == "backdrop_style" then sync_kawarp_shader() end
    update_animated_artwork()
end

local function is_audio_only()
    local tracks = mp.get_property_native("track-list") or {}
    local has_audio = false
    for _, tr in ipairs(tracks) do
        if tr.type == "audio" then
            has_audio = true
        elseif tr.type == "video" and not tr.albumart and not tr.image then
            return false
        end
    end
    return has_audio
end

-- ─── Kawarp-AGSL GLSL Shader Lifecycle & 1.8s Playback-Reactive Ramp ────────
local KAWARP_SHADER_PATH = mp.command_native({ "expand-path", "~~/shaders/kawarp.glsl" })
local kawarp_active = false
local kw_phase, kw_last_w = 0, 0
local kw_vel_init, kw_vel_target, kw_ramp_start, kw_ramp_dur = 1.0, 1.0, 0.0, 1.8
local osd_cache = { sig = "", backdrop = nil, lyrics = nil, bar = nil }

local function hex_to_rgb01(hex)
    local h = tostring(hex or ""):gsub("^#", "")
    if #h ~= 6 then return 0.05, 0.05, 0.10 end
    local r = tonumber(h:sub(1, 2), 16) or 13
    local g = tonumber(h:sub(3, 4), 16) or 13
    local b = tonumber(h:sub(5, 6), 16) or 26
    return r / 255.0, g / 255.0, b / 255.0
end

local function kawarp_ramp_velocity(now_w)
    if kw_ramp_dur <= 0 then return kw_vel_target end
    local p = clamp((now_w - kw_ramp_start) / kw_ramp_dur, 0, 1)
    p = p * p * (3 - 2 * p)
    return kw_vel_init + (kw_vel_target - kw_vel_init) * p
end

local function sync_kawarp_shader()
    local want = opts.backdrop_enabled and (opts.backdrop_style == 0) and is_audio_only() and (mp.get_property("current-vo") == "gpu-next")
    local list = mp.get_property_native("glsl-shaders") or {}
    local idx = nil
    for i, s in ipairs(list) do
        if s == KAWARP_SHADER_PATH or s:lower():find("kawarp%.glsl$") then idx = i; break end
    end
    if want and not idx then
        list[#list + 1] = KAWARP_SHADER_PATH
        mp.set_property_native("glsl-shaders", list)
        kawarp_active = true
    elseif (not want) and idx then
        table.remove(list, idx)
        mp.set_property_native("glsl-shaders", list)
        kawarp_active = false
    else
        kawarp_active = want
    end
end

local function update_kawarp_uniforms(now_w, paused)
    if not kawarp_active then return end
    if kw_last_w == 0 then kw_last_w = now_w end
    local dt = clamp(now_w - kw_last_w, 0, 0.1)
    kw_last_w = now_w

    local target = (opts.backdrop_playback_reactive and paused) and 0.0 or 1.0
    if target ~= kw_vel_target then
        kw_vel_init = kawarp_ramp_velocity(now_w)
        kw_vel_target = target
        kw_ramp_start = now_w
    end
    local vel = kawarp_ramp_velocity(now_w)
    local spd = clamp((opts.backdrop_speed or 175) / 100.0, 0.0, 5.0)
    kw_phase = kw_phase + dt * vel * spd

    local dither = opts.performance_mode and 0.0 or clamp((opts.backdrop_dithering or 15) / 1000.0, 0.0, 0.1)
    local bright = clamp(1.0 - (opts.backdrop_darken or 80) * 0.0045, 0.2, 1.5)
    local kw_blur = opts.performance_mode and 0.0 or clamp((opts.backdrop_blur_passes or 6) / 12.0, 0.0, 1.0)
    local tr, tg, tb = hex_to_rgb01(opts.player_bar_tint_color)
    local tint_a = clamp((opts.backdrop_darken or 80) * ((opts.backdrop_opacity or 100) / 100.0), 0, 95) / 100.0
    local orb_a = (opts.backdrop_style <= 1 and not opts.performance_mode) and clamp((opts.backdrop_tint_intensity or 15) / 85.0, 0.05, 0.45) or 0.0
    local sig = string.format("%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f",
        kw_phase, opts.backdrop_warp or 100, opts.backdrop_scale or 100, opts.backdrop_saturation or 125,
        opts.backdrop_contrast or 125, bright, dither, kw_blur, tint_a, orb_a)
    if sig == osd_cache.sig then return end
    osd_cache.sig = sig

    local shader_opts = mp.get_property_native("glsl-shader-opts") or {}
    shader_opts["kawarp/kw_warp"]       = string.format("%.4f", clamp((opts.backdrop_warp or 100) / 100.0, 0.0, 2.0))
    shader_opts["kawarp/kw_time"]       = string.format("%.4f", kw_phase)
    shader_opts["kawarp/kw_scale"]      = string.format("%.4f", clamp((opts.backdrop_scale or 100) / 100.0, 0.1, 4.0))
    shader_opts["kawarp/kw_sat"]        = string.format("%.4f", clamp((opts.backdrop_saturation or 125) / 100.0, 0.0, 4.0))
    shader_opts["kawarp/kw_contrast"]   = string.format("%.4f", clamp((opts.backdrop_contrast or 125) / 100.0, 0.0, 3.0))
    shader_opts["kawarp/kw_bright"]     = string.format("%.4f", bright)
    shader_opts["kawarp/kw_dither"]     = string.format("%.4f", dither)
    shader_opts["kawarp/kw_blur"]       = string.format("%.4f", kw_blur)
    shader_opts["kawarp/kw_tint_r"]     = string.format("%.4f", tr)
    shader_opts["kawarp/kw_tint_g"]     = string.format("%.4f", tg)
    shader_opts["kawarp/kw_tint_b"]     = string.format("%.4f", tb)
    shader_opts["kawarp/kw_tint_alpha"] = string.format("%.4f", tint_a)
    shader_opts["kawarp/kw_orb_alpha"]  = string.format("%.4f", orb_a)
    mp.set_property_native("glsl-shader-opts", shader_opts)
end

-- ─── Rendering ──────────────────────────────────────────────────────────────
local function render_frame()
    if not is_audio_only() and not menu_open then
        osd_backdrop:remove()
        osd_lyrics:remove()
        osd_bar:remove()
        return
    end
    local W, H = 1280, 720
    local now = mp.get_property_number("time-pos") or sync_pos or 0
    local t = get_synced_time()
    local now_w = mp.get_time()

    if kawarp_active then update_kawarp_uniforms(now_w, sync_paused) end

    -- 1. Dynamic Ambient Backdrop (offloaded to GPU kawarp.glsl when active)
    if opts.lyrics_enabled and opts.backdrop_enabled and #lines > 0 and not kawarp_active then
        local dark_a = alpha_hex(clamp(opts.backdrop_darken * (opts.backdrop_opacity / 100), 0, 95))
        local tint_bgr = hex_to_ass_bgr(opts.player_bar_tint_color)
        local b_ass = string.format(
            "{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\1c&H%s&\\1a&H%s&}m 0 0 l %d 0 l %d %d l 0 %d{\\p0}",
            tint_bgr, dark_a, W, W, H, H
        )
        if opts.backdrop_style <= 1 and not opts.performance_mode then
            local spd = clamp(opts.backdrop_speed / 175.0, 0.0, 3.0)
            local warp = clamp(opts.backdrop_warp / 100.0, 0, 2.0)
            local blur_p = clamp((opts.backdrop_blur_passes or 6) * 4, 8, 32)
            local gx1 = 80 + math.floor(45 * warp * math.sin(now_w * 0.45 * spd))
            local gy1 = 150 + math.floor(35 * warp * math.cos(now_w * 0.35 * spd))
            local gx2 = 520 + math.floor(55 * warp * math.cos(now_w * 0.30 * spd))
            local gy2 = 200 + math.floor(40 * warp * math.sin(now_w * 0.40 * spd))
            local ga1 = alpha_hex(clamp(math.floor((opts.backdrop_tint_intensity or 15) * 1.4) + (opts.backdrop_playback_reactive and not sync_paused and 4 * math.sin(now * 2.1) or 0), 8, 45))
            local ga2 = alpha_hex(clamp(math.floor((opts.backdrop_tint_intensity or 15) * 1.1), 6, 38))
            b_ass = b_ass .. string.format(
                "\n{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\blur%d\\1c&HFF9966&\\1a&H%s&}%s{\\p0}" ..
                "\n{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\blur%d\\1c&HAA66FF&\\1a&H%s&}%s{\\p0}",
                blur_p, ga1, rounded_rect_path(gx1, gy1, 560, 360, 160),
                blur_p + 4, ga2, rounded_rect_path(gx2, gy2, 520, 340, 160)
            )
        end
        if b_ass ~= osd_cache.backdrop then
            osd_cache.backdrop = b_ass
            osd_backdrop.res_x, osd_backdrop.res_y = W, H
            osd_backdrop.data = b_ass
            osd_backdrop:update()
        end
    else
        if osd_cache.backdrop ~= nil then
            osd_cache.backdrop = nil
            osd_backdrop:remove()
        end
    end

    -- 2. Lyrics Overlay
    if not opts.lyrics_enabled or #lines == 0 then
        if osd_cache.lyrics ~= nil then
            osd_cache.lyrics = nil
            osd_lyrics:remove()
        end
    else
        local idx = 0
        for i, item in ipairs(lines) do if item.time <= t then idx = i else break end end
        if idx ~= active_idx then active_idx = idx; last_line_change = now_w end

        local scale_pct = clamp(opts.lyrics_font_size, 50, 200) / 100.0
        local base_fs = math.floor(42 * scale_pct + 0.5)
        local is_radiant = (opts.lyrics_alignment == 0)
        local align = is_radiant and 4 or 5
        local x_pos = is_radiant and 110 or (W / 2)
        local center_y = H * 0.46
        local line_gap = math.floor(66 * scale_pct + 0.5)
        local ass_lines = {}

        local cur, nxt = lines[active_idx], lines[active_idx + 1]
        if opts.show_instrumental_dots and active_idx == 0 and lines[1] and (lines[1].time - t) > 2.0 then
            local prog = clamp(t / math.max(1, lines[1].time), 0, 1)
            table.insert(ass_lines, string.format(
                "{\\an%d\\pos(%.0f,%.0f)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}• {\\alpha&H%s&}• {\\alpha&H%s&}•",
                align, x_pos, center_y, opts.font_name, base_fs, prog > 0.45 and "00" or "99", prog > 0.75 and "00" or "99"
            ))
        elseif opts.show_instrumental_dots and cur and nxt and (nxt.time - cur.time) > 3.2 and (t - cur.time) > 1.2 and cur.text == "" then
            local prog = clamp((t - cur.time) / (nxt.time - cur.time), 0, 1)
            table.insert(ass_lines, string.format(
                "{\\an%d\\pos(%.0f,%.0f)\\fn%s\\fs%d\\b1\\bord0\\shad0\\1c&HFFFFFF&}• {\\alpha&H%s&}• {\\alpha&H%s&}•",
                align, x_pos, center_y, opts.font_name, base_fs, prog > 0.45 and "00" or "99", prog > 0.75 and "00" or "99"
            ))
        else
            for i = math.max(1, active_idx - 3), math.min(#lines, active_idx + 4) do
                local item = lines[i]
                if item.text ~= "" then
                    local dist = i - active_idx
                    local y = center_y + dist * line_gap
                    local is_active = (dist == 0)
                    local lift = (is_active and opts.rising_words) and -math.floor(4 * clamp((now_w - last_line_change) / 0.25, 0, 1)) or 0
                    local alpha, blur, fs = "00", 0, base_fs
                    if not is_active then
                        local ad = math.abs(dist)
                        alpha = alpha_hex(opts.context_aware_lyrics and math.max(18, 65 - ad * 16) or 45)
                        if opts.blur_inactive and not opts.performance_mode then blur = math.min(2.5, ad * 0.9) end
                        fs = math.floor(base_fs * (is_radiant and 0.84 or 0.88))
                    else
                        fs = math.floor(base_fs * (is_radiant and 1.12 or 1.05))
                        if opts.lyrics_glow_enabled and not opts.performance_mode then blur = math.max(1, opts.text_glow / 18) end
                    end

                    local use_ctx = opts.context_aware_lyrics
                    local line_align = (use_ctx and item.singer == "v2") and 6 or align
                    local line_x = (use_ctx and item.singer == "v2") and (W - 110) or x_pos
                    local line_col = (use_ctx and item.singer == "v2") and "&HFFD6A5&" or "&HFFFFFF&"
                    local line_fs = (use_ctx and item.singer == "bg") and math.floor(fs * 0.80) or fs

                    if is_active and opts.bubbled_lyrics then
                        local bw = math.min(W - 180, math.max(260, #utf8_chars(item.text) * line_fs * 0.56 + 44))
                        local bh = line_fs + 22
                        local bx = (line_align == 6) and (line_x - bw + 18) or (is_radiant and (line_x - 18) or (line_x - bw / 2))
                        table.insert(ass_lines, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\1c&HFFFFFF&\\1a&HD8&}%s{\\p0}", rounded_rect_path(bx, y + lift - bh / 2, bw, bh, 14)))
                    end
                    local rendered_text = ass_escape(item.text)
                    local glow_text = ass_escape(item.text)
                    local has_words = is_active and opts.karaoke_enabled and (opts.lyrics_style >= 1) and item.words and #item.words > 0
                    if has_words then
                        rendered_text = karaoke_ass(item.words, t, line_col)
                        glow_text = glow_ass(item.words, t, line_col, clamp(opts.text_glow, 10, 75))
                    end
                    if is_active and opts.lyrics_glow_enabled and opts.text_glow > 0 and not opts.performance_mode then
                        table.insert(ass_lines, string.format(
                            "{\\an%d\\pos(%.0f,%.0f)\\fn%s\\fs%d\\b1\\bord0\\shad0\\blur%.1f\\1c%s\\1a&H%s&}%s",
                            line_align, line_x, y + lift, opts.font_name, line_fs, blur + 2.5, line_col,
                            has_words and "00" or alpha_hex(clamp(opts.text_glow, 10, 75)), glow_text
                        ))
                    end
                    table.insert(ass_lines, string.format(
                        "{\\an%d\\pos(%.0f,%.0f)\\fn%s\\fs%d\\b%d\\i%d\\bord0\\shad1\\blur%.1f\\1c%s\\1a&H%s&}%s",
                        line_align, line_x, y + lift, opts.font_name, line_fs, is_active and 1 or 0, (use_ctx and item.singer == "bg") and 1 or 0, is_active and 0 or blur, line_col, alpha, rendered_text
                    ))
                    local sub_y = y + lift + math.floor(line_fs * 0.72)
                    if is_active and opts.romanize_lyrics and item.roma then
                        local roma_rendered = ass_escape(item.roma)
                        if opts.karaoke_enabled and item.roma_words and #item.roma_words > 0 then
                            roma_rendered = karaoke_ass(item.roma_words, t, line_col)
                        end
                        table.insert(ass_lines, string.format("{\\an%d\\pos(%.0f,%.0f)\\fn%s\\fs%d\\bord0\\shad1\\1c&HE0E0E0&\\1a&H28&}%s", line_align, line_x, sub_y, opts.font_name, math.floor(line_fs * 0.56), roma_rendered))
                        sub_y = sub_y + math.floor(line_fs * 0.54)
                    end
                    if is_active and opts.translate_lyrics and item.trans then
                        table.insert(ass_lines, string.format("{\\an%d\\pos(%.0f,%.0f)\\fn%s\\fs%d\\bord0\\shad1\\1c&HC8DCE8&\\1a&H22&}%s", line_align, line_x, sub_y, opts.font_name, math.floor(line_fs * 0.54), ass_escape(item.trans)))
                    end
                end
            end
        end
        local l_ass = table.concat(ass_lines, "\n")
        if l_ass ~= osd_cache.lyrics then
            osd_cache.lyrics = l_ass
            osd_lyrics.res_x, osd_lyrics.res_y = W, H
            osd_lyrics.data = l_ass
            osd_lyrics:update()
        end
    end

    -- 3. Docked / Floating Player Bar (all buttons integrated)
    local bar_parts = {}
    local show_bar = opts.player_bar_visible or opts.integrated_seek_bar or menu_open
    if show_bar and opts.hide_ui_enabled and (not menu_open) and (not audio_menu_open) and ((now_w - last_mouse_wall) > 3.5) and (not opts.player_bar_visible) then
        show_bar = false
    end
    local bar_pad = opts.floating_player_bar and clamp(opts.player_bar_spacing or 10, 0, 50) or 0
    local bar_rad = opts.floating_player_bar and clamp(opts.player_bar_radius or 5, 0, 50) or 0
    local bx = bar_pad
    local bw = W - bar_pad * 2
    local bh = BAR_H
    local by = H - bh - (opts.floating_player_bar and math.floor(bar_pad * 0.5) or 0)
    local btn_y = by + 10
    local aud_x = opts.one_handed_mode and (bx + 18) or (bx + bw - 422)
    local lyr_x = opts.one_handed_mode and (bx + 174) or (bx + bw - 264)
    local gear_x = opts.one_handed_mode and (bx + 274) or (bx + bw - 162)
    AUD_BTN_X, AUD_BTN_Y = aud_x, btn_y
    LYR_BTN_X, LYR_BTN_Y = lyr_x, btn_y
    GEAR_X, GEAR_Y = gear_x, btn_y
    if show_bar then
        local tint_pct = opts.player_bar_tint_enabled and clamp(55 + (opts.player_bar_tint or 5) * 4, 40, 96) or 82
        local bar_a = alpha_hex(tint_pct)
        local dur = mp.get_property_number("duration") or 1
        local pct = clamp(now / math.max(1, dur), 0, 1)
        local prog_col = "FFFFFF"
        if opts.quality_progress_color then
            if track_quality:find("FLAC") then prog_col = "66D9FF"
            elseif track_quality:find("AV3A") or track_quality:find("EAC3") or track_quality:find("AC4") then prog_col = "FFAA55" end
        end
        local info_txt = track_title ~= "" and (track_title .. (track_artist ~= "" and (" — " .. track_artist) or "")) or "Playing"
        local seek_x0 = bx + 18
        local seek_w = bw - 36
        local seek_y = opts.integrated_seek_bar and (by + 2) or (by + bh - 14)
        local seek_h = opts.progress_pill and 6 or 4
        local fill_w = math.max(6, seek_w * pct)
        local bar_shape = (bar_rad > 0) and rounded_rect_path(bx, by, bw, bh, math.min(bar_rad, 28)) or string.format("m %d %d l %d %d l %d %d l %d %d", bx, by, bx + bw, by, bx + bw, by + bh, bx, by + bh)
        local seek_bg = opts.progress_pill and rounded_rect_path(seek_x0, seek_y, seek_w, seek_h, 3) or string.format("m %d %d l %d %d l %d %d l %d %d", seek_x0, seek_y, seek_x0 + seek_w, seek_y, seek_x0 + seek_w, seek_y + seek_h, seek_x0, seek_y + seek_h)
        local seek_fg = opts.progress_pill and rounded_rect_path(seek_x0, seek_y, fill_w, seek_h, 3) or string.format("m %d %d l %.1f %d l %.1f %d l %d %d", seek_x0, seek_y, seek_x0 + fill_w, seek_y, seek_x0 + fill_w, seek_y + seek_h, seek_x0, seek_y + seek_h)
        local blur_tag = (opts.player_bar_blur and not opts.performance_mode) and string.format("\\blur%.1f", clamp((opts.player_bar_blur_amount or 15) / 10.0, 0, 10)) or ""
        local title_x = opts.one_handed_mode and (bx + 432) or (bx + 20)
        local qual_x = opts.one_handed_mode and (bx + bw - 20) or (aud_x - 14)
        table.insert(bar_parts, string.format(
            "{\\an7\\pos(0,0)\\p1\\bord0\\shad0%s\\1c&H%s&\\1a&H%s&}%s{\\p0}\n" ..
            "{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\1c&H444455&\\1a&H40&}%s{\\p0}\n" ..
            "{\\an7\\pos(0,0)\\p1\\bord0\\shad0\\1c&H%s&\\1a&H00&}%s{\\p0}\n" ..
            "{\\an4\\pos(%d,%d)\\fn%s\\fs19\\b1\\bord0\\1c&HFFFFFF&}%s\n" ..
            "{\\an6\\pos(%d,%d)\\fn%s\\fs15\\bord0\\1c&HBBBBCC&}%s\n" ..
            "{\\an7\\pos(0,0)\\p1\\bord0\\1c&H%s&\\1a&H25&}%s{\\p0}\n" ..
            "{\\an5\\pos(%.0f,%.0f)\\fn%s\\fs14\\b1\\bord0\\1c&HFFFFFF&}🔊 Audio Out\n" ..
            "{\\an7\\pos(0,0)\\p1\\bord0\\1c&H%s&\\1a&H25&}%s{\\p0}\n" ..
            "{\\an5\\pos(%.0f,%.0f)\\fn%s\\fs14\\b1\\bord0\\1c&HFFFFFF&}Lyrics %s\n" ..
            "{\\an7\\pos(0,0)\\p1\\bord0\\1c&H%s&\\1a&H25&}%s{\\p0}\n" ..
            "{\\an5\\pos(%.0f,%.0f)\\fn%s\\fs14\\b1\\bord0\\1c&HFFFFFF&}⚙ Settings",
            blur_tag, hex_to_ass_bgr(opts.player_bar_tint_color), bar_a, bar_shape,
            seek_bg,
            prog_col, seek_fg,
            title_x, by + 24, opts.font_name, ass_escape(info_txt),
            qual_x, by + 24, opts.font_name, ass_escape(track_quality),
            audio_menu_open and "3A5F8A" or "252536", rounded_rect_path(AUD_BTN_X, AUD_BTN_Y, AUD_BTN_W, AUD_BTN_H, 6),
            AUD_BTN_X + AUD_BTN_W / 2, AUD_BTN_Y + AUD_BTN_H / 2, opts.font_name,
            opts.lyrics_enabled and "2A6F4E" or "333344", rounded_rect_path(LYR_BTN_X, LYR_BTN_Y, LYR_BTN_W, LYR_BTN_H, 6),
            LYR_BTN_X + LYR_BTN_W / 2, LYR_BTN_Y + LYR_BTN_H / 2, opts.font_name, opts.lyrics_enabled and "ON" or "OFF",
            menu_open and "3A5F8A" or "252536", rounded_rect_path(GEAR_X, GEAR_Y, GEAR_W, GEAR_H, 6),
            GEAR_X + GEAR_W / 2, GEAR_Y + GEAR_H / 2, opts.font_name
        ))
    end
    if #bar_parts > 0 then
        local bar_ass = table.concat(bar_parts, "\n")
        if bar_ass ~= osd_cache.bar then
            osd_cache.bar = bar_ass
            osd_bar.res_x, osd_bar.res_y = W, H
            osd_bar.data = bar_ass
            osd_bar:update()
        end
    else
        if osd_cache.bar ~= nil then
            osd_cache.bar = nil
            osd_bar:remove()
        end
    end

    -- 4. Tabbed, Clickable Settings Menu OR Audio Output Selection Menu
    if audio_menu_open then
        local ax, ay, aw, ah = 310, 110, 660, 520
        local cur_dev = mp.get_property("audio-device") or "auto"
        local max_rows = 10
        if audio_menu_idx > #audio_devices then audio_menu_idx = math.max(1, #audio_devices) end
        if audio_menu_idx - 1 < audio_menu_scroll then audio_menu_scroll = math.max(0, audio_menu_idx - 1) end
        if audio_menu_idx - audio_menu_scroll > max_rows then audio_menu_scroll = audio_menu_idx - max_rows end
        local a_ass = {
            string.format("{\\an7\\pos(0,0)\\p1\\bord1\\1c&H12121A&\\1a&H10&\\3c&H383850&}%s{\\p0}", rounded_rect_path(ax, ay, aw, ah, 16)),
            string.format("{\\an7\\pos(%d,%d)\\fn%s\\fs23\\b1\\bord0\\1c&HFFFFFF&}🔊 Audio Output Device", ax + 24, ay + 18, opts.font_name),
            string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H332228&\\1a&H20&}%s{\\p0}", rounded_rect_path(ax + aw - 52, ay + 16, 32, 28, 8)),
            string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs16\\b1\\bord0\\1c&HFF8899&}✕", ax + aw - 36, ay + 30, opts.font_name),
            string.format("{\\an7\\pos(%d,%d)\\fn%s\\fs14\\bord0\\1c&H99AABB&}Active: %s", ax + 24, ay + 50, opts.font_name, ass_escape(cur_dev)),
        }
        for row = 1, max_rows do
            local i = audio_menu_scroll + row
            local dev = audio_devices[i]
            if not dev then break end
            local ry = ay + 80 + (row - 1) * 38
            local sel = (i == audio_menu_idx)
            local active = (dev.name == cur_dev)
            if sel or active then
                table.insert(a_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H%s&\\1a&H%s&}%s{\\p0}", active and "2A6F4E" or "FFFFFF", active and "40" or "E0", rounded_rect_path(ax + 18, ry, aw - 36, 34, 8)))
            end
            local label = (dev.description and dev.description ~= "") and dev.description or dev.name
            if #label > 54 then label = label:sub(1, 51) .. "..." end
            table.insert(a_ass, string.format("{\\an4\\pos(%d,%d)\\fn%s\\fs16\\b%d\\bord0\\1c&H%s&}%s%s", ax + 30, ry + 17, opts.font_name, (active or sel) and 1 or 0, active and "88FFBB" or "EEEEF4", active and "✓ " or "", ass_escape(label)))
        end
        table.insert(a_ass, string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs13\\bord0\\1c&H888899&}Click a device or ↑↓ + Enter to switch immediately  |  Esc to close", ax + aw / 2, ay + ah - 22, opts.font_name))
        osd_menu.res_x, osd_menu.res_y = W, H
        osd_menu.data = table.concat(a_ass, "\n")
        osd_menu:update()
    elseif not menu_open then
        osd_menu:remove()
    else
        local tab = TABS[menu_tab]
        local items = tab.items
        if menu_idx > #items then menu_idx = #items end
        if menu_idx - 1 < menu_scroll then menu_scroll = menu_idx - 1 end
        if menu_idx - menu_scroll > VISIBLE_ROWS then menu_scroll = menu_idx - VISIBLE_ROWS end

        local m_ass = {
            string.format("{\\an7\\pos(0,0)\\p1\\bord1\\1c&H12121A&\\1a&H12&\\3c&H383850&}%s{\\p0}", rounded_rect_path(MX, MY, MW, MH, 16)),
            string.format("{\\an7\\pos(%d,%d)\\fn%s\\fs25\\b1\\bord0\\1c&HFFFFFF&}Radiant Lyrics Settings", MX + 28, MY + 18, opts.font_name),
            -- Close button [X]
            string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H332228&\\1a&H20&}%s{\\p0}", rounded_rect_path(MX + MW - 54, MY + 16, 34, 30, 8)),
            string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs18\\b1\\bord0\\1c&HFF8899&}✕", MX + MW - 37, MY + 31, opts.font_name),
        }

        -- Tabs
        local tab_w = (MW - 56 - (#TABS - 1) * 10) / #TABS
        for ti, tb in ipairs(TABS) do
            local tx = MX + 28 + (ti - 1) * (tab_w + 10)
            local active_t = (ti == menu_tab)
            table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H%s&\\1a&H%s&}%s{\\p0}", active_t and "66D9FF" or "252535", active_t and "B8" or "40", rounded_rect_path(tx, TAB_Y, tab_w, TAB_H, 8)))
            table.insert(m_ass, string.format("{\\an5\\pos(%.0f,%.0f)\\fn%s\\fs17\\b%d\\bord0\\1c&H%s&}%s", tx + tab_w / 2, TAB_Y + TAB_H / 2, opts.font_name, active_t and 1 or 0, active_t and "FFFFFF" or "BBBBCC", ass_escape(tb.name)))
        end

        -- Rows
        for row = 1, VISIBLE_ROWS do
            local i = menu_scroll + row
            local item = items[i]
            if not item then break end
            local ry = ROW_Y0 + (row - 1) * ROW_H
            local sel = (i == menu_idx)
            if sel then
                table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&HFFFFFF&\\1a&HE0&}%s{\\p0}", rounded_rect_path(MX + 22, ry, MW - 44, ROW_H - 4, 8)))
            end
            table.insert(m_ass, string.format("{\\an4\\pos(%d,%d)\\fn%s\\fs18\\b%d\\bord0\\1c&H%s&}%s", MX + 36, ry + (ROW_H - 4) / 2, opts.font_name, sel and 1 or 0, sel and "FFFFFF" or "CCCCDD", ass_escape(item.label)))
            local val = opts[item.key]
            local val_str = item.kind == "bool" and (val and "ON" or "OFF") or (item.kind == "enum" and (item.choices[val] or tostring(val)) or tostring(val))
            local pill_x, pill_w = MX + MW - 246, 206
            if item.kind == "bool" then
                local pill_col = val and "2A6F4E" or "262638"
                table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H%s&\\1a&H30&}%s{\\p0}", pill_col, rounded_rect_path(pill_x, ry + 4, pill_w, ROW_H - 12, 7)))
                table.insert(m_ass, string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs16\\b1\\bord0\\1c&H%s&}%s", pill_x + pill_w / 2, ry + (ROW_H - 4) / 2, opts.font_name, sel and "66D9FF" or "EEEEEE", ass_escape(val_str)))
            else
                -- Stepper pill: [-] [ value ] [+]
                table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H222233&\\1a&H20&}%s{\\p0}", rounded_rect_path(pill_x, ry + 4, 34, ROW_H - 12, 6)))
                table.insert(m_ass, string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs17\\b1\\bord0\\1c&HBBBBDD&}−", pill_x + 17, ry + (ROW_H - 4) / 2, opts.font_name))
                table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H262638&\\1a&H30&}%s{\\p0}", rounded_rect_path(pill_x + 38, ry + 4, pill_w - 76, ROW_H - 12, 6)))
                table.insert(m_ass, string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs15\\b1\\bord0\\1c&H%s&}%s", pill_x + pill_w / 2, ry + (ROW_H - 4) / 2, opts.font_name, sel and "66D9FF" or "EEEEEE", ass_escape(val_str)))
                table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H222233&\\1a&H20&}%s{\\p0}", rounded_rect_path(pill_x + pill_w - 34, ry + 4, 34, ROW_H - 12, 6)))
                table.insert(m_ass, string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs17\\b1\\bord0\\1c&HBBBBDD&}+", pill_x + pill_w - 17, ry + (ROW_H - 4) / 2, opts.font_name))
            end
        end
        if #items > VISIBLE_ROWS then
            local sb_x, sb_y, sb_h = MX + MW - 16, ROW_Y0, VISIBLE_ROWS * ROW_H - 4
            local thumb_h = math.max(24, sb_h * (VISIBLE_ROWS / #items))
            local thumb_y = sb_y + (sb_h - thumb_h) * (menu_scroll / math.max(1, #items - VISIBLE_ROWS))
            table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H222232&\\1a&H50&}%s{\\p0}", rounded_rect_path(sb_x, sb_y, 6, sb_h, 3)))
            table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H66D9FF&\\1a&H20&}%s{\\p0}", rounded_rect_path(sb_x, thumb_y, 6, thumb_h, 3)))
        end

        -- Footer buttons: Save / Reset / Scroll info
        local fy = MY + MH - 54
        table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H2A6F4E&\\1a&H20&}%s{\\p0}", rounded_rect_path(MX + 28, fy, 130, 34, 8)))
        table.insert(m_ass, string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs17\\b1\\bord0\\1c&HFFFFFF&}Save (S)", MX + 93, fy + 17, opts.font_name))
        table.insert(m_ass, string.format("{\\an7\\pos(0,0)\\p1\\bord0\\1c&H6A3232&\\1a&H20&}%s{\\p0}", rounded_rect_path(MX + 172, fy, 130, 34, 8)))
        table.insert(m_ass, string.format("{\\an5\\pos(%d,%d)\\fn%s\\fs17\\b1\\bord0\\1c&HFFFFFF&}Reset (R)", MX + 237, fy + 17, opts.font_name))
        table.insert(m_ass, string.format("{\\an6\\pos(%d,%d)\\fn%s\\fs14\\bord0\\1c&H9999AA&}Item %d/%d  |  Click or ↑↓←→ / Tab / Esc", MX + MW - 28, fy + 17, opts.font_name, menu_idx, #items))

        osd_menu.res_x, osd_menu.res_y = W, H
        osd_menu.data = table.concat(m_ass, "\n")
        osd_menu:update()
    end
end

-- ─── Mouse + Keyboard Menu Controls ─────────────────────────────────────────
local function screen_to_osd(mx, my)
    local ww, wh = mp.get_osd_size()
    if not ww or ww <= 0 or not wh or wh <= 0 then return mx, my end
    return mx * (1280 / ww), my * (720 / wh)
end

local toggle_menu
local toggle_audio_menu

local function select_audio_device(dev)
    if not dev or not dev.name then return end
    mp.set_property("audio-device", dev.name)
    toast("Audio Out: " .. (dev.description or dev.name), 2)
    render_frame()
end

local function on_mouse_click()
    local pos = mp.get_property_native("mouse-pos")
    if not pos then return end
    local x, y = screen_to_osd(pos.x, pos.y)

    -- Bottom bar buttons & seekbar (always active)
    if x >= AUD_BTN_X and x <= AUD_BTN_X + AUD_BTN_W and y >= AUD_BTN_Y and y <= AUD_BTN_Y + AUD_BTN_H then
        toggle_audio_menu(); return
    end
    if x >= GEAR_X and x <= GEAR_X + GEAR_W and y >= GEAR_Y and y <= GEAR_Y + GEAR_H then
        toggle_menu(); return
    end
    if x >= LYR_BTN_X and x <= LYR_BTN_X + LYR_BTN_W and y >= LYR_BTN_Y and y <= LYR_BTN_Y + LYR_BTN_H then
        opts.lyrics_enabled = not opts.lyrics_enabled
        toast("Lyrics " .. (opts.lyrics_enabled and "ON" or "OFF"), 2)
        render_frame(); return
    end
    if y >= 720 - 20 and x >= 18 and x <= 1280 - 18 then
        local dur = mp.get_property_number("duration")
        if dur and dur > 0 then
            mp.set_property_number("time-pos", clamp((x - 18) / (1280 - 36), 0, 1) * dur)
        end
        return
    end
    if audio_menu_open then
        local ax, ay, aw, ah = 310, 110, 660, 520
        if x >= ax + aw - 52 and x <= ax + aw - 20 and y >= ay + 16 and y <= ay + 44 then
            toggle_audio_menu(); return
        end
        for row = 1, 10 do
            local ry = ay + 80 + (row - 1) * 38
            if y >= ry and y <= ry + 34 and x >= ax + 18 and x <= ax + aw - 18 then
                local dev = audio_devices[audio_menu_scroll + row]
                if dev then select_audio_device(dev) end
                return
            end
        end
        return
    end
    if not menu_open then return end

    -- Close [X]
    if x >= MX + MW - 54 and x <= MX + MW - 20 and y >= MY + 16 and y <= MY + 46 then
        toggle_menu(); return
    end
    -- Save / Reset
    local fy = MY + MH - 54
    if y >= fy and y <= fy + 34 then
        if x >= MX + 28 and x <= MX + 158 then save_settings(); return end
        if x >= MX + 172 and x <= MX + 302 then
            for k, v in pairs(DEFAULTS) do opts[k] = v end
            restart_art_timer(); update_animated_artwork()
            toast("Settings reset", 2); render_frame(); return
        end
    end
    -- Tabs
    if y >= TAB_Y and y <= TAB_Y + TAB_H then
        local tab_w = (MW - 56 - (#TABS - 1) * 10) / #TABS
        for ti = 1, #TABS do
            local tx = MX + 28 + (ti - 1) * (tab_w + 10)
            if x >= tx and x <= tx + tab_w then
                menu_tab = ti; menu_idx = 1; menu_scroll = 0; render_frame(); return
            end
        end
    end
    -- Rows ([-] decrements, [+] or right side increments, bool toggles)
    for row = 1, VISIBLE_ROWS do
        local ry = ROW_Y0 + (row - 1) * ROW_H
        if y >= ry and y <= ry + ROW_H and x >= MX + 22 and x <= MX + MW - 22 then
            local i = menu_scroll + row
            local item = TABS[menu_tab].items[i]
            if item then
                menu_idx = i
                local pill_x, pill_w = MX + MW - 246, 206
                local dir = 1
                if item.kind ~= "bool" then
                    if x >= pill_x and x <= pill_x + 38 then
                        dir = -1
                    elseif x < pill_x and x < (MX + MW / 2) then
                        dir = -1
                    elseif x >= pill_x + 38 and x < pill_x + pill_w / 2 then
                        dir = -1
                    end
                end
                adjust_item(item, dir)
                render_frame()
            end
            return
        end
    end
end

toggle_audio_menu = function()
    if menu_open then toggle_menu() end
    audio_menu_open = not audio_menu_open
    if audio_menu_open then
        audio_devices = mp.get_property_native("audio-device-list") or {}
        local cur = mp.get_property("audio-device") or "auto"
        audio_menu_idx = 1
        for i, d in ipairs(audio_devices) do if d.name == cur then audio_menu_idx = i break end end
        audio_menu_scroll = 0
        mp.add_forced_key_binding("UP", "rl-aup", function() audio_menu_idx = math.max(1, audio_menu_idx - 1); render_frame() end, { repeatable = true })
        mp.add_forced_key_binding("DOWN", "rl-adown", function() audio_menu_idx = math.min(#audio_devices, audio_menu_idx + 1); render_frame() end, { repeatable = true })
        mp.add_forced_key_binding("ENTER", "rl-aenter", function() select_audio_device(audio_devices[audio_menu_idx]) end)
        mp.add_forced_key_binding("ESC", "rl-aesc", toggle_audio_menu)
        mp.add_forced_key_binding("WHEEL_UP", "rl-awup", function() audio_menu_idx = math.max(1, audio_menu_idx - 1); render_frame() end)
        mp.add_forced_key_binding("WHEEL_DOWN", "rl-awdown", function() audio_menu_idx = math.min(#audio_devices, audio_menu_idx + 1); render_frame() end)
    else
        for _, name in ipairs({ "rl-aup", "rl-adown", "rl-aenter", "rl-aesc", "rl-awup", "rl-awdown" }) do
            mp.remove_key_binding(name)
        end
    end
    render_frame()
end

toggle_menu = function()
    if audio_menu_open then toggle_audio_menu() end
    menu_open = not menu_open
    if menu_open then
        mp.add_forced_key_binding("UP", "rl-up", function() menu_idx = ((menu_idx - 2) % #TABS[menu_tab].items) + 1; render_frame() end, { repeatable = true })
        mp.add_forced_key_binding("DOWN", "rl-down", function() menu_idx = (menu_idx % #TABS[menu_tab].items) + 1; render_frame() end, { repeatable = true })
        mp.add_forced_key_binding("LEFT", "rl-left", function() adjust_item(TABS[menu_tab].items[menu_idx], -1); render_frame() end, { repeatable = true })
        mp.add_forced_key_binding("RIGHT", "rl-right", function() adjust_item(TABS[menu_tab].items[menu_idx], 1); render_frame() end, { repeatable = true })
        mp.add_forced_key_binding("TAB", "rl-tab", function() menu_tab = (menu_tab % #TABS) + 1; menu_idx = 1; menu_scroll = 0; render_frame() end)
        mp.add_forced_key_binding("ENTER", "rl-enter", function() adjust_item(TABS[menu_tab].items[menu_idx], 1); render_frame() end)
        mp.add_forced_key_binding("s", "rl-save", save_settings)
        mp.add_forced_key_binding("r", "rl-reset", function() for k, v in pairs(DEFAULTS) do opts[k] = v end; restart_art_timer(); update_animated_artwork(); toast("Settings reset", 2); render_frame() end)
        mp.add_forced_key_binding("ESC", "rl-esc", toggle_menu)
        mp.add_forced_key_binding("WHEEL_UP", "rl-wup", function() menu_idx = math.max(1, menu_idx - 1); render_frame() end)
        mp.add_forced_key_binding("WHEEL_DOWN", "rl-wdown", function() menu_idx = math.min(#TABS[menu_tab].items, menu_idx + 1); render_frame() end)
    else
        for _, name in ipairs({ "rl-up", "rl-down", "rl-left", "rl-right", "rl-tab", "rl-enter", "rl-save", "rl-reset", "rl-esc", "rl-wup", "rl-wdown" }) do
            mp.remove_key_binding(name)
        end
    end
    render_frame()
end

mp.add_key_binding("MBTN_LEFT", "rl-mouse-click", on_mouse_click)
mp.add_key_binding("l", "rl-toggle-lyrics", function() opts.lyrics_enabled = not opts.lyrics_enabled; toast("Lyrics " .. (opts.lyrics_enabled and "ON" or "OFF"), 2); render_frame() end)
mp.add_key_binding("Alt+l", "rl-toggle-menu", toggle_menu)
mp.add_key_binding(nil, "toggle-menu", toggle_menu)
mp.add_key_binding(nil, "toggle-lyrics", function()
    opts.lyrics_enabled = not opts.lyrics_enabled
    toast("Lyrics " .. (opts.lyrics_enabled and "ON" or "OFF"), 2)
    render_frame()
end)
mp.add_key_binding("Alt+a", "rl-toggle-audio-menu", toggle_audio_menu)
mp.register_script_message("radiant-settings", toggle_menu)
mp.register_script_message("audio-devices", toggle_audio_menu)
mp.add_key_binding("[", "rl-offset-minus", function() opts.lyrics_offset_ms = clamp(opts.lyrics_offset_ms - 25, -5000, 5000); toast("Offset: " .. opts.lyrics_offset_ms .. " ms", 2); render_frame() end, { repeatable = true })
mp.add_key_binding("]", "rl-offset-plus", function() opts.lyrics_offset_ms = clamp(opts.lyrics_offset_ms + 25, -5000, 5000); toast("Offset: " .. opts.lyrics_offset_ms .. " ms", 2); render_frame() end, { repeatable = true })

mp.observe_property("mouse-pos", "native", function() last_mouse_wall = mp.get_time() end)
mp.observe_property("time-pos", "number", function(_, val) if val ~= nil then sync_pos = val; sync_wall = mp.get_time() end end)
mp.observe_property("pause", "bool", function(_, val) sync_paused = (val == true); sync_wall = mp.get_time() end)
mp.observe_property("core-idle", "bool", function(_, val) sync_core_idle = (val == true); sync_wall = mp.get_time() end)
mp.observe_property("speed", "number", function(_, val) sync_speed = val or 1.0; sync_wall = mp.get_time() end)
mp.register_event("seek", function() local val = mp.get_property_number("time-pos"); if val ~= nil then sync_pos = val; sync_wall = mp.get_time() end; render_frame() end)

mp.register_event("file-loaded", function()
    track_loaded_wall = mp.get_time()
    sync_pos = mp.get_property_number("time-pos") or 0
    sync_wall = track_loaded_wall
    sync_paused = mp.get_property_bool("pause") or false
    sync_core_idle = mp.get_property_bool("core-idle") or false
    sync_speed = mp.get_property_number("speed") or 1.0
    load_lyrics_for_current_track()
    sync_kawarp_shader()
    if render_timer then render_timer:kill() end
    render_timer = mp.add_periodic_timer(opts.performance_mode and 0.06 or 0.016, render_frame)
    restart_art_timer()
    update_animated_artwork()
    render_frame()
end)

mp.register_event("end-file", function()
    if render_timer then render_timer:kill(); render_timer = nil end
    if art_timer then art_timer:kill(); art_timer = nil end
    if kawarp_active then
        local list = mp.get_property_native("glsl-shaders") or {}
        for i = #list, 1, -1 do
            if list[i] == KAWARP_SHADER_PATH or list[i]:lower():find("kawarp%.glsl$") then
                table.remove(list, i)
            end
        end
        mp.set_property_native("glsl-shaders", list)
        kawarp_active = false
    end
    osd_cache.backdrop, osd_cache.lyrics, osd_cache.bar, osd_cache.sig = nil, nil, nil, ""
    osd_backdrop:remove()
    osd_lyrics:remove()
    osd_bar:remove()
    osd_menu:remove()
end)
