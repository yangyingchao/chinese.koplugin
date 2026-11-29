--- Chinese language support for KOReader.
-- Extends text selection to support multi-character Chinese word selection
-- using bidirectional maximum matching with prefix pruning.
-- Loads StarDict .ifo/.idx selected via menu; falls back to built-in words.lua.
--
-- @module koplugin.chinese
-- @alias Chinese

local LanguageSupport = require("languagesupport")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template

local Chinese = WidgetContainer:extend{
    name = "chinese",
    pretty_name = "Chinese",
}

local DEFAULT_MAX_FORWARD = 20
local DEFAULT_MAX_BACKWARD = 4
-- 2^26: packs (lo, hi) up to 67M entries into one exact 53-bit IEEE 754 integer.
local PREFIX_SHIFT = 67108864

-- Punctuation and special characters that terminate word expansion.
local CHINESE_PUNCTUATION = "，。、；：？！…-·～¨\226\128\152\226\128\153\226\128\156\226\128\157〃「」『』【】《》〈〉〔〕〖〗〘〙（）［］｛｝．· \n\r\t,.;:!?-()[]{}'\""

local PUNCT_SET = {}
for c in CHINESE_PUNCTUATION:gmatch(util.UTF8_CHAR_PATTERN) do
    PUNCT_SET[c] = true
end

--- Checks whether a string could be a Chinese word (all CJK, no punctuation).
local function isPossibleChineseWord(str)
    if str == nil or str == "" then
        return false
    end
    for c in str:gmatch(util.UTF8_CHAR_PATTERN) do
        if not util.isCJKChar(c) or PUNCT_SET[c] then
            return false
        end
    end
    return true
end

--- Fast check for a single fetched text chunk (usually 1 UTF-8 character).
local function isPossibleChineseChar(c)
    if c == nil or c == "" then
        return false
    end
    local len = #c
    if len < 3 then
        return false
    end
    local b1 = c:byte(1)
    if (len == 3 and b1 >= 224 and b1 < 240) or (len == 4 and b1 >= 240) then
        return util.isCJKChar(c) and not PUNCT_SET[c]
    end
    return isPossibleChineseWord(c)
end

--- Extract the first UTF-8 character from a string without pattern matching.
local function first_utf8_char(s)
    local b = s:byte(1)
    if not b then return nil end
    if b < 192 then
        return s:sub(1, 1)
    elseif b < 224 then
        return s:sub(1, 2)
    elseif b < 240 then
        return s:sub(1, 3)
    else
        return s:sub(1, 4)
    end
end

--- Binary search: find first index in [lo, hi] where arr[i] >= key.
local function lower_bound_range(arr, key, lo, hi)
    local l, r = lo, hi + 1
    while l < r do
        local mid = math.floor((l + r) / 2)
        if arr[mid] < key then
            l = mid + 1
        else
            r = mid
        end
    end
    return l
end

--- Fast check for whether `text` contains at least one CJK character.
local function has_cjk_char(text)
    local len = #text
    if len <= 4 then
        local b1 = text:byte(1)
        if not b1 or b1 < 128 then return false end
        if (len == 3 and b1 >= 224 and b1 < 240) or (len == 4 and b1 >= 240) then
            return util.isCJKChar(text)
        end
    end
    return util.hasCJKChar(text)
end

--- Build packed first-character index { char -> lo * PREFIX_SHIFT + hi } for a sorted array.
local function build_prefix_bounds(sorted)
    local bounds = {}
    local n = #sorted
    if n == 0 then return bounds end

    local byte = string.byte
    local s1 = sorted[1]
    local cur_fc = first_utf8_char(s1)
    local cur_len = cur_fc and #cur_fc or 0
    local cb1, cb2, cb3, cb4 = byte(s1, 1, cur_len)
    local start_i = 1

    for i = 2, n do
        local s = sorted[i]
        local same = false
        if cur_len == 3 then
            local b1, b2, b3 = byte(s, 1, 3)
            same = (b1 == cb1 and b2 == cb2 and b3 == cb3)
        elseif cur_len == 1 then
            same = (byte(s, 1) == cb1)
        elseif cur_len == 2 then
            local b1, b2 = byte(s, 1, 2)
            same = (b1 == cb1 and b2 == cb2)
        elseif cur_len == 4 then
            local b1, b2, b3, b4 = byte(s, 1, 4)
            same = (b1 == cb1 and b2 == cb2 and b3 == cb3 and b4 == cb4)
        end

        if not same then
            if cur_fc then
                bounds[cur_fc] = start_i * PREFIX_SHIFT + (i - 1)
            end
            cur_fc = first_utf8_char(s)
            cur_len = cur_fc and #cur_fc or 0
            if cur_len > 0 then
                cb1, cb2, cb3, cb4 = byte(s, 1, cur_len)
            end
            start_i = i
        end
    end
    if cur_fc then
        bounds[cur_fc] = start_i * PREFIX_SHIFT + n
    end
    return bounds
end

-- ===== StarDict .idx parsing (adapted from chinese.koplugin by liamsaliba) =====

local function parse_ifo(ifo_path)
    local fh = io.open(ifo_path, "rb")
    if not fh then return nil, "cannot open .ifo" end
    local content = fh:read("*a")
    fh:close()
    if not content then return nil, "empty .ifo" end
    if not content:match("^StarDict's dict ifo file") then
        return nil, "not a StarDict .ifo"
    end
    local bits = tonumber(content:match("idxoffsetbits=(%d+)")) or 32
    local bookname = content:match("bookname=([^\r\n]*)")
    if bookname then
        bookname = bookname:gsub("^%s+", ""):gsub("%s+$", "")
    end
    return { idxoffsetbits = bits, bookname = bookname }, nil
end

local function load_headwords_from_idx(idx_path, offset_bits)
    local fh = io.open(idx_path, "rb")
    if not fh then return nil, "cannot open .idx" end
    local data = fh:read("*a")
    fh:close()
    if not data then return nil, "cannot read .idx" end

    local words = {}
    local n = #data
    local trailer = (offset_bits == 64) and 12 or 8
    local pos = 1
    local find = string.find
    local sub = string.sub
    local prev_word = nil
    local is_sorted = true

    while pos <= n do
        local nul = find(data, "\0", pos, true)
        if not nul or nul + trailer > n then
            break
        end
        if nul > pos then
            local word = sub(data, pos, nul - 1)
            words[#words + 1] = word
            if is_sorted and prev_word and word < prev_word then
                is_sorted = false
            end
            prev_word = word
        end
        pos = nul + trailer + 1
    end

    if not is_sorted then
        table.sort(words)
    end
    return words
end

local function build_set(arr)
    local set = {}
    for i = 1, #arr do set[arr[i]] = true end
    return set
end

-- ===== Module-level cache (survives plugin reinit within same KOReader run) =====

local cache = {
    builtin = { sorted = nil, set = nil, prefix_bounds = nil, ready = false },
    stardict = { sorted = nil, set = nil, prefix_bounds = nil, ready = false, path = nil },
}

-- ===== Plugin lifecycle =====

function Chinese:init()
    self.max_forward = G_reader_settings:readSetting("language_chinese_max_forward") or DEFAULT_MAX_FORWARD
    self.max_backward = G_reader_settings:readSetting("language_chinese_max_backward") or DEFAULT_MAX_BACKWARD
    self.lexicon_source = "builtin"
    self:_load_lexicon()
    LanguageSupport:registerPlugin(self)
end

function Chinese:_load_lexicon()
    local dict_path = G_reader_settings:readSetting("language_chinese_dict_path")
    if dict_path then
        local base = dict_path:sub(1, -5) -- remove .ifo suffix
        if self:_load_stardict(base) then
            return
        end
        logger.warn("chinese.koplugin: saved dict path invalid, falling back to built-in:", dict_path)
    end
    self:_load_builtin()
end

function Chinese:_load_builtin()
    if cache.builtin.ready then
        self.word_sorted = cache.builtin.sorted
        self.word_set = cache.builtin.set
        self.prefix_bounds = cache.builtin.prefix_bounds
        self.lex_ready = true
        self.lexicon_source = "builtin"
        return
    end
    local data = require("words")
    local bounds = build_prefix_bounds(data.sorted)
    self.word_sorted = data.sorted
    self.word_set = data.set
    self.prefix_bounds = bounds
    self.lex_ready = true
    self.lexicon_source = "builtin"
    cache.builtin.sorted = data.sorted
    cache.builtin.set = data.set
    cache.builtin.prefix_bounds = bounds
    cache.builtin.ready = true
    logger.dbg("chinese.koplugin: built-in lexicon loaded:", #self.word_sorted, "words")
end

--- Load StarDict lexicon from .ifo/.idx pair at base path.
-- Returns true on success, false on failure (does NOT fall back to built-in).
function Chinese:_load_stardict(base)
    if cache.stardict.ready and cache.stardict.path == base then
        self.word_sorted = cache.stardict.sorted
        self.word_set = cache.stardict.set
        self.prefix_bounds = cache.stardict.prefix_bounds
        self.lex_ready = true
        self.lexicon_source = "stardict"
        self.stardict_bookname = cache.stardict.bookname
        logger.dbg("chinese.koplugin: reused cached StarDict lexicon:", #self.word_sorted, "words")
        return true
    end

    local info, err = parse_ifo(base .. ".ifo")
    if not info then
        logger.warn("chinese.koplugin: StarDict .ifo invalid:", err)
        return false
    end

    local words, err2 = load_headwords_from_idx(base .. ".idx", info.idxoffsetbits or 32)
    if not words then
        logger.warn("chinese.koplugin: StarDict .idx invalid:", err2)
        return false
    end

    local bounds = build_prefix_bounds(words)
    self.word_sorted = words
    self.word_set = build_set(words)
    self.prefix_bounds = bounds
    self.lex_ready = true
    self.lexicon_source = "stardict"
    self.stardict_bookname = (info.bookname and info.bookname ~= "") and info.bookname or "未知"

    cache.stardict.sorted = words
    cache.stardict.set = self.word_set
    cache.stardict.prefix_bounds = bounds
    cache.stardict.ready = true
    cache.stardict.path = base
    cache.stardict.bookname = self.stardict_bookname

    logger.info("chinese.koplugin: StarDict lexicon loaded:", #words, "headwords from", base)
    return true
end

--- Scan data/dict/ for StarDict .ifo files.
-- Returns array of { bookname = string, ifo_path = string }, sorted by bookname.
-- Returns empty table if directory not found.
function Chinese:_scan_dict_dir()
    local lfs = require("libs/libkoreader-lfs")
    local ffiutil = require("ffi/util")
    local dict_dir = ffiutil.realpath(self.path .. "/../../data/dict/")
    if not dict_dir then return {} end
    local result = {}
    for entry in lfs.dir(dict_dir) do
        if entry:sub(-4) == ".ifo" then
            local ifo_path = dict_dir .. "/" .. entry
            if lfs.attributes(ifo_path, "mode") == "file" then
                local info = parse_ifo(ifo_path)
                local bookname = (info and info.bookname and info.bookname ~= "")
                    and info.bookname or entry:sub(1, -5)
                table.insert(result, { bookname = bookname, ifo_path = ifo_path })
            end
        end
    end
    table.sort(result, function(a, b) return a.bookname < b.bookname end)
    return result
end

--- Select and load a StarDict dictionary from the given .ifo path.
-- Validates .ifo and .idx exist, shows loading indicator, persists path on success.
function Chinese:_select_dict(ifo_path, touchmenu_instance)
    local lfs = require("libs/libkoreader-lfs")
    local InfoMessage = require("ui/widget/infomessage")
    local base = ifo_path:sub(1, -5) -- remove .ifo suffix
    if lfs.attributes(base .. ".ifo", "mode") ~= "file"
       or lfs.attributes(base .. ".idx", "mode") ~= "file" then
        UIManager:show(InfoMessage:new{ text = _("Dictionary file not found.") })
        return
    end
    local msg = InfoMessage:new{ text = _("Loading dictionary...") }
    UIManager:show(msg)
    UIManager:forceRePaint()
    if self:_load_stardict(base) then
        G_reader_settings:saveSetting("language_chinese_dict_path", ifo_path)
    else
        UIManager:close(msg)
        UIManager:show(InfoMessage:new{ text = _("Failed to load dictionary.") })
        return
    end
    UIManager:close(msg)
    if touchmenu_instance then touchmenu_instance:updateItems() end
end

--- Switch to built-in words.lua lexicon.
function Chinese:_use_builtin(touchmenu_instance)
    G_reader_settings:delSetting("language_chinese_dict_path")
    cache.stardict = { sorted = nil, set = nil, prefix_bounds = nil, ready = false, path = nil, bookname = nil }
    self:_load_builtin()
    if touchmenu_instance then touchmenu_instance:updateItems() end
end

--- Build the dictionary selection submenu.
-- Dynamically scans data/dict/, adds Browse... and Use built-in options.
function Chinese:_build_dict_menu()
    local _ = require("gettext")
    local PathChooser = require("ui/widget/pathchooser")
    local Screen = require("device").screen
    local sub_items = {}

    local dicts = self:_scan_dict_dir()
    for _, dict in ipairs(dicts) do
        local bookname = dict.bookname
        local ifo_path = dict.ifo_path
        table.insert(sub_items, {
            text = bookname,
            checked_func = function()
                return self.lexicon_source == "stardict"
                    and self.stardict_bookname == bookname
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                self:_select_dict(ifo_path, touchmenu_instance)
            end,
        })
    end

    if #sub_items > 0 then
        table.insert(sub_items, {
            text = "─",
            enabled_func = function() return false end,
            separator = true,
        })
    end

    table.insert(sub_items, {
        text = _("Browse..."),
        keep_menu_open = false,
        callback = function(touchmenu_instance)
            UIManager:show(PathChooser:new{
                select_file = true,
                select_directory = false,
                height = Screen:getHeight(),
                file_filter = function(filename)
                    return filename:match("%.ifo$") ~= nil
                end,
                onConfirm = function(path)
                    self:_select_dict(path, touchmenu_instance)
                end,
            })
        end,
    })

    table.insert(sub_items, {
        text = _("Use built-in (default)"),
        checked_func = function()
            return self.lexicon_source == "builtin"
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            self:_use_builtin(touchmenu_instance)
        end,
    })

    return sub_items
end

function Chinese:wordCount()
    return self.word_sorted and #self.word_sorted or 0
end

--- Check if any word in the dictionary starts with the given prefix.
function Chinese:lex_has_prefix(prefix)
    if not self.lex_ready or not self.word_sorted or not prefix or prefix == "" then
        return false
    end
    local fc = first_utf8_char(prefix)
    local bounds = self.prefix_bounds and self.prefix_bounds[fc]
    if not bounds then
        return false
    end
    local plen = #prefix
    if plen == #fc then
        return true
    end
    local lo = math.floor(bounds / PREFIX_SHIFT)
    local hi = bounds - lo * PREFIX_SHIFT
    local i = lower_bound_range(self.word_sorted, prefix, lo, hi)
    if i <= hi then
        local w = self.word_sorted[i]
        return (#w >= plen) and (w:sub(1, plen) == prefix)
    end
    return false
end

function Chinese:supportsLanguage(language_code)
    return language_code == "zh"
        or language_code == "zh-CN"
        or language_code == "zh-TW"
        or language_code == "zh-Hans"
        or language_code == "zh-Hant"
        or language_code == "zho"
end

--- Extract a window of UTF-8 characters around a text-node XPointer without triggering Crengine selection updates.
-- Returns chars_table, node_prefix, base_offset, node_start_rel, node_end_rel on verified match, or nil.
local function extract_node_window(doc, pos0, text, max_backward, max_forward)
    local node_prefix, offset_str = pos0:match("^(.*/text%(%)[^%.]*%.)(%d+)$")
    if not node_prefix then
        return nil
    end
    local base_offset = tonumber(offset_str)
    if not base_offset then
        return nil
    end
    local node_text = doc:getTextFromXPointer(pos0)
    if not node_text or node_text == "" then
        return nil
    end

    local slice_start = base_offset - max_backward
    if slice_start < 0 then
        slice_start = 0
    end
    local slice_end = base_offset + max_forward

    local chars = {}
    local p = 1
    local nbytes = #node_text
    local char_idx = 0
    local byte = string.byte
    local sub = string.sub

    while p <= nbytes and char_idx < slice_end do
        local b = byte(node_text, p)
        local clen = b < 192 and 1 or (b < 224 and 2 or (b < 240 and 3 or 4))
        if char_idx >= slice_start then
            chars[char_idx - base_offset] = sub(node_text, p, p + clen - 1)
        end
        p = p + clen
        char_idx = char_idx + 1
    end

    local ch0 = chars[0]
    if not ch0 or text:sub(1, #ch0) ~= ch0 then
        return nil
    end

    return chars, node_prefix, base_offset, slice_start - base_offset, char_idx - base_offset
end

--- Fetch and validate the visible character immediately following pos[prev_idx].
local function fetch_forward_step(pos, chars, prev_idx, get_next_char_pos, get_text_in_range)
    local prev_p = pos[prev_idx]
    for _ = 1, 4 do
        local next_p = get_next_char_pos(prev_p)
        if not next_p then
            return nil
        end
        local ch = get_text_in_range(prev_p, next_p)
        if not ch then
            return nil
        end
        if ch ~= "" then
            if not isPossibleChineseChar(ch) then
                return nil
            end
            pos[prev_idx + 1] = next_p
            chars[prev_idx] = ch
            return ch
        end
        -- Crengine's nextVisibleChar moves from (nodeA, lenA) to (nodeB, 0) with empty text in between.
        prev_p = next_p
    end
    return nil
end

--- Ensure character up to `end_idx` is cached and valid, using the in-node slice when available.
local function advance_forward(pos, chars, end_idx, node_prefix, base_offset, node_end_rel, get_next_char_pos, get_text_in_range)
    if node_prefix and end_idx <= node_end_rel then
        local ch = chars[end_idx - 1]
        return ch ~= nil and ch ~= "" and isPossibleChineseChar(ch)
    end
    local prev_idx = end_idx - 1
    if not pos[prev_idx] and node_prefix then
        pos[prev_idx] = node_prefix .. (base_offset + prev_idx)
    end
    return fetch_forward_step(pos, chars, prev_idx, get_next_char_pos, get_text_in_range) ~= nil
end

--- Called from @{languagesupport.improveWordSelection} for Chinese text.
function Chinese:onWordSelection(args)
    local callbacks = args.callbacks
    local text = args.text

    if text == "" or not has_cjk_char(text) then
        return
    end

    if not self.lex_ready then
        return
    end

    local word_sorted = self.word_sorted
    local prefix_bounds = self.prefix_bounds
    if not word_sorted or not prefix_bounds or #word_sorted == 0 then
        return
    end

    local max_backward = self.max_backward
    local max_forward = self.max_forward
    local get_prev_char_pos = callbacks.get_prev_char_pos
    local get_next_char_pos = callbacks.get_next_char_pos
    local get_text_in_range = callbacks.get_text_in_range
    local floor = math.floor

    -- Fast path: read the current DOM text node directly via getTextFromXPointer,
    -- avoiding per-char getTextFromXPointers calls (which trigger selectRange/clearImageCache in Crengine).
    local doc = self.ui and self.ui.document
    local pos = { [0] = args.pos0 }
    local chars, node_prefix, base_offset, node_start_rel, node_end_rel
    if doc and doc.getTextFromXPointer then
        chars, node_prefix, base_offset, node_start_rel, node_end_rel =
            extract_node_window(doc, args.pos0, text, max_backward, max_forward)
    end
    if not chars then
        chars = {}
    end

    -- Scan backward, stopping at non-word boundaries; only invoke callbacks outside node_start_rel.
    local min_idx = 0
    for i = 1, max_backward do
        local idx = -i
        if node_prefix and idx >= node_start_rel then
            local ch = chars[idx]
            if not ch or ch == "" or not isPossibleChineseChar(ch) then
                break
            end
            min_idx = idx
        else
            local next_idx = idx + 1
            local cur = pos[next_idx]
            if not cur and node_prefix then
                cur = node_prefix .. (base_offset + next_idx)
                pos[next_idx] = cur
            end
            local prev = get_prev_char_pos(cur)
            if not prev then break end
            local ch = get_text_in_range(prev, cur)
            if not ch or ch == "" or not isPossibleChineseChar(ch) then
                break
            end
            pos[idx] = prev
            chars[idx] = ch
            min_idx = idx
        end
    end

    local max_fetched_end = 0
    local forward_eof = nil
    local best_len = #text
    local best_idx0, best_idx1

    -- Search from start_idx = 0 backward so equal-length ties prefer starts closer to args.pos0.
    for start_idx = 0, min_idx, -1 do
        local max_end = start_idx + max_forward
        if forward_eof and forward_eof < max_end then
            max_end = forward_eof
        end

        if max_end >= 1 and (max_end - start_idx) * 4 > best_len then
            local start_ok = true
            if start_idx == 0 and max_fetched_end == 0 then
                if advance_forward(pos, chars, 1, node_prefix, base_offset, node_end_rel, get_next_char_pos, get_text_in_range) then
                    max_fetched_end = 1
                else
                    forward_eof = 0
                    start_ok = false
                end
            end

            if start_ok then
                local ch1 = chars[start_idx]
                local bounds = prefix_bounds[ch1]
                if bounds then
                    local lo = floor(bounds / PREFIX_SHIFT)
                    local hi = bounds - lo * PREFIX_SHIFT
                    local candidate = ch1
                    local clen = #candidate
                    local exact_text = (chars[0] == text)

                    if start_idx + 1 >= 1 and clen > best_len
                       and word_sorted[lo] == candidate
                       and (exact_text or candidate:find(text, 1, true)) then
                        best_len = clen
                        best_idx0 = start_idx
                        best_idx1 = start_idx + 1
                    end

                    for end_idx = start_idx + 2, max_end do
                        if end_idx > max_fetched_end then
                            if (forward_eof and end_idx > forward_eof)
                               or not advance_forward(pos, chars, end_idx, node_prefix, base_offset, node_end_rel, get_next_char_pos, get_text_in_range) then
                                forward_eof = end_idx - 1
                                break
                            end
                            max_fetched_end = end_idx
                        end

                        local ch = chars[end_idx - 1]
                        candidate = candidate .. ch
                        clen = clen + #ch

                        local idx = lower_bound_range(word_sorted, candidate, lo, hi)
                        if idx > hi then break end
                        local w = word_sorted[idx]
                        local wlen = #w
                        if wlen < clen or w:sub(1, clen) ~= candidate then
                            break
                        end
                        -- All extensions of `candidate` are >= `candidate`, so `idx` is the new lower bound.
                        lo = idx

                        if wlen == clen and end_idx >= 1 and clen > best_len
                           and (exact_text or candidate:find(text, 1, true)) then
                            best_len = clen
                            best_idx0 = start_idx
                            best_idx1 = end_idx
                        end
                    end
                end
            end
        end
    end

    logger.dbg("chinese.koplugin: best match length for", text, "is", best_idx0 and best_len or 0)

    if best_idx0 and best_idx1 then
        local p0 = pos[best_idx0] or (node_prefix .. (base_offset + best_idx0))
        local p1 = pos[best_idx1] or (node_prefix .. (base_offset + best_idx1))
        return { p0, p1 }
    end
end

function Chinese:genMenuItem()
    local sub_item_table = {
        {
            text_func = function()
                return T(N_("Forward scan length: %1 character", "Forward scan length: %1 characters", self.max_forward), self.max_forward)
            end,
            help_text = _("Maximum number of characters to scan forward when expanding word selection."),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                local Screen = require("device").screen
                local items = SpinWidget:new{
                    title_text = _("Forward scan length"),
                    info_text = T(_([[
The maximum number of characters to scan forward when expanding word selection.

Default value: %1]]), DEFAULT_MAX_FORWARD),
                    width = math.floor(Screen:getWidth() * 0.75),
                    value = self.max_forward,
                    value_min = 1,
                    value_max = 100,
                    value_step = 1,
                    value_hold_step = 5,
                    ok_text = _("Set scan length"),
                    default_value = DEFAULT_MAX_FORWARD,
                    callback = function(spin)
                        self.max_forward = spin.value
                        G_reader_settings:saveSetting("language_chinese_max_forward", self.max_forward)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                }
                UIManager:show(items)
            end,
        },
        {
            text_func = function()
                return T(N_("Backward scan length: %1 character", "Backward scan length: %1 characters", self.max_backward), self.max_backward)
            end,
            help_text = _("Maximum number of characters to scan backward when finding the word start."),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                local Screen = require("device").screen
                local items = SpinWidget:new{
                    title_text = _("Backward scan length"),
                    info_text = T(_([[
The maximum number of characters to scan backward when finding the word start.

Default value: %1]]), DEFAULT_MAX_BACKWARD),
                    width = math.floor(Screen:getWidth() * 0.75),
                    value = self.max_backward,
                    value_min = 1,
                    value_max = 20,
                    value_step = 1,
                    value_hold_step = 5,
                    ok_text = _("Set scan length"),
                    default_value = DEFAULT_MAX_BACKWARD,
                    callback = function(spin)
                        self.max_backward = spin.value
                        G_reader_settings:saveSetting("language_chinese_max_backward", self.max_backward)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                }
                UIManager:show(items)
            end,
        },
        {
            text_func = function()
                if self.lex_ready and self.word_sorted then
                    local source = self.lexicon_source == "stardict"
                        and ("StarDict: " .. (self.stardict_bookname or "未知"))
                        or "built-in"
                    return _("Lexicon: ") .. #self.word_sorted .. _(" words (") .. source .. ")"
                else
                    return _("Lexicon: not loaded")
                end
            end,
            help_text = _([[Uses the StarDict headword list selected via "Select dictionary", or the built-in 30,000 word list if none selected.

Select "Select dictionary" below to choose a StarDict dictionary from data/dict/.]]),
            keep_menu_open = true,
            callback = function() end,
        },
        {
            text_func = function()
                if self.lexicon_source == "stardict" then
                    return _("Select dictionary: ") .. (self.stardict_bookname or "未知")
                else
                    return _("Select dictionary: built-in")
                end
            end,
            keep_menu_open = true,
            sub_item_table_func = function()
                return self:_build_dict_menu()
            end,
        },
    }

    return {
        text = _("Chinese"),
        sub_item_table = sub_item_table,
    }
end

return Chinese
