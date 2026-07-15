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

-- Punctuation and special characters that terminate word expansion.
local CHINESE_PUNCTUATION = "，。、；：？！…-·～¨\226\128\152\226\128\153\226\128\156\226\128\157〃「」『』【】《》〈〉〔〕〖〗〘〙（）［］｛｝．· \n\r\t,.;:!?-()[]{}'\""

--- Checks whether a string could be a Chinese word (all CJK, no punctuation).
local function isPossibleChineseWord(str)
    if str == nil or str == "" then
        return false
    end
    for c in str:gmatch(util.UTF8_CHAR_PATTERN) do
        if not util.isCJKChar(c) or CHINESE_PUNCTUATION:find(c, 1, true) ~= nil then
            return false
        end
    end
    return true
end

--- Binary search: find first index where arr[i] >= key.
local function lower_bound(arr, key)
    local lo, hi = 1, #arr + 1
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if arr[mid] < key then
            lo = mid + 1
        else
            hi = mid
        end
    end
    return lo
end

-- ===== StarDict .idx parsing (adapted from chinese.koplugin by liamsaliba) =====

local function read_u32(fh)
    local b1, b2, b3, b4 = fh:read(1), fh:read(1), fh:read(1), fh:read(1)
    if not b4 then return nil end
    return string.byte(b1) * 16777216 + string.byte(b2) * 65536 + string.byte(b3) * 256 + string.byte(b4)
end

local function read_u64(fh)
    local s = fh:read(8)
    if not s or #s ~= 8 then return nil end
    local t = { string.byte(s, 1, 8) }
    local hi = t[1] * 16777216 + t[2] * 65536 + t[3] * 256 + t[4]
    local lo = t[5] * 16777216 + t[6] * 65536 + t[7] * 256 + t[8]
    return hi * 4294967296.0 + lo
end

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
    local words = {}
    while true do
        local buf = {}
        while true do
            local ch = fh:read(1)
            if not ch then
                fh:close()
                table.sort(words)
                return words
            end
            if ch == "\0" then break end
            buf[#buf + 1] = ch
        end
        local word = table.concat(buf)
        if offset_bits == 64 then
            if read_u64(fh) == nil then break end
        else
            if read_u32(fh) == nil then break end
        end
        if read_u32(fh) == nil then break end
        if #word > 0 then
            words[#words + 1] = word
        end
    end
    fh:close()
    table.sort(words)
    return words
end

local function build_set(arr)
    local set = {}
    for i = 1, #arr do set[arr[i]] = true end
    return set
end

-- ===== Module-level cache (survives plugin reinit within same KOReader run) =====

local cache = {
    builtin = { sorted = nil, set = nil, ready = false },
    stardict = { sorted = nil, set = nil, ready = false, path = nil },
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
        self.lex_ready = true
        return
    end
    local data = require("words")
    self.word_sorted = data.sorted
    self.word_set = data.set
    self.lex_ready = true
    self.lexicon_source = "builtin"
    cache.builtin.sorted = data.sorted
    cache.builtin.set = data.set
    cache.builtin.ready = true
    logger.dbg("chinese.koplugin: built-in lexicon loaded:", #self.word_sorted, "words")
end

--- Load StarDict lexicon from .ifo/.idx pair at base path.
-- Returns true on success, false on failure (does NOT fall back to built-in).
function Chinese:_load_stardict(base)
    if cache.stardict.ready and cache.stardict.path == base then
        self.word_sorted = cache.stardict.sorted
        self.word_set = cache.stardict.set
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

    self.word_sorted = words
    self.word_set = build_set(words)
    self.lex_ready = true
    self.lexicon_source = "stardict"
    self.stardict_bookname = (info.bookname and info.bookname ~= "") and info.bookname or "未知"

    cache.stardict.sorted = words
    cache.stardict.set = self.word_set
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
    cache.stardict = { sorted = nil, set = nil, ready = false, path = nil, bookname = nil }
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
    if not self.lex_ready or not self.word_sorted then return false end
    local i = lower_bound(self.word_sorted, prefix)
    if i <= #self.word_sorted then
        local w = self.word_sorted[i]
        return (#w >= #prefix) and (w:sub(1, #prefix) == prefix)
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

--- Called from @{languagesupport.improveWordSelection} for Chinese text.
function Chinese:onWordSelection(args)
    local callbacks = args.callbacks
    local text = args.text

    if text == "" or not util.hasCJKChar(text) then
        return
    end

    if not self.lex_ready then
        return
    end

    -- Build list of candidate start positions by scanning backward.
    local start_positions = { args.pos0 }
    local prev = args.pos0
    for i = 1, self.max_backward do
        prev = callbacks.get_prev_char_pos(prev)
        if not prev then break end
        table.insert(start_positions, 1, prev)
    end

    -- For each start position, scan forward with prefix pruning.
    local best_word
    for _, start in ipairs(start_positions) do
        local current = start
        for j = 1, self.max_forward do
            current = callbacks.get_next_char_pos(current)
            if not current then break end

            local candidate = callbacks.get_text_in_range(start, current)
            if not candidate then break end
            if not isPossibleChineseWord(candidate) then break end

            -- Prefix gate: if no words start with this, stop expanding
            if not self:lex_has_prefix(candidate) then break end

            if self.word_set[candidate] and candidate:find(text, 1, true) then
                if not best_word
                    or #candidate > #best_word.text
                    or (#candidate == #best_word.text and start > best_word.pos0) then
                    best_word = { pos0 = start, pos1 = current, text = candidate }
                end
            end
        end
    end

    logger.dbg("chinese.koplugin: best match for", text, "is", best_word and best_word.text or "nil")

    if best_word and #best_word.text > #text then
        return { best_word.pos0, best_word.pos1 }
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
