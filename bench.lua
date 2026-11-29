#!/usr/bin/env luajit
-- Correctness checks and performance benchmark for chinese.koplugin.
-- Usage: luajit bench.lua [iterations]

local ITERS = tonumber(arg and arg[1]) or 2000

-- ===== Minimal KOReader environment stubs =====

local function utf8charcode(c)
    if not c or #c == 0 then return nil end
    local b1 = c:byte(1)
    if b1 < 128 then return b1 end
    if b1 >= 0xF0 and #c >= 4 then
        return (b1 - 0xF0) * 262144 + (c:byte(2) - 0x80) * 4096 + (c:byte(3) - 0x80) * 64 + (c:byte(4) - 0x80)
    elseif b1 >= 0xE0 and #c >= 3 then
        return (b1 - 0xE0) * 4096 + (c:byte(2) - 0x80) * 64 + (c:byte(3) - 0x80)
    elseif b1 >= 0xC0 and #c >= 2 then
        return (b1 - 0xC0) * 64 + (c:byte(2) - 0x80)
    end
    return nil
end

local UTF8_CHAR_PATTERN = "[%z\1-\127\194-\253][\128-\191]*"

local util_stub = {
    UTF8_CHAR_PATTERN = UTF8_CHAR_PATTERN,
}

function util_stub.isCJKChar(c)
    if not c or #c < 3 then return false end
    local code = utf8charcode(c)
    if not code then return false end
    return code >= 0x1100 and (code <= 0x11FF
        or (code >= 0x2E80 and code <= 0x9FFF)
        or (code >= 0xA960 and code <= 0xA97F)
        or (code >= 0xAC00 and code <= 0xD7AF)
        or (code >= 0xD7B0 and code <= 0xD7FF)
        or (code >= 0xF900 and code <= 0xFAFF)
        or (code >= 0xFE30 and code <= 0xFE4F)
        or (code >= 0xFF00 and code <= 0xFFEF)
        or (code >= 0x20000 and code <= 0x2A6DF)
        or (code >= 0x2A700 and code <= 0x2B73F)
        or (code >= 0x2B740 and code <= 0x2B81F)
        or (code >= 0x2B820 and code <= 0x2CEAF))
end

function util_stub.hasCJKChar(str)
    for c in str:gmatch(UTF8_CHAR_PATTERN) do
        if util_stub.isCJKChar(c) then
            return true
        end
    end
    return false
end

local registered_plugin = nil
package.preload["languagesupport"] = function()
    return {
        registerPlugin = function(_, p) registered_plugin = p end,
    }
end
package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, forceRePaint = function() end }
end
package.preload["ui/widget/container/widgetcontainer"] = function()
    local WC = {}
    function WC:extend(o)
        o = o or {}
        setmetatable(o, { __index = self })
        o.__index = o
        return o
    end
    function WC:new(o)
        o = o or {}
        setmetatable(o, self)
        self.__index = self
        return o
    end
    return WC
end
package.preload["logger"] = function()
    return { dbg = function() end, info = function() end, warn = function() end, err = function() end }
end
package.preload["util"] = function() return util_stub end
package.preload["gettext"] = function()
    local function _(s) return s end
    local M = setmetatable({ ngettext = function(s, p, n) return n == 1 and s or p end }, {
        __call = function(_, s) return s end,
    })
    return M
end
package.preload["ffi/util"] = function()
    return {
        template = function(s, ...) return s end,
        realpath = function(p) return p end,
    }
end

local settings = {}
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    delSetting = function(_, k) settings[k] = nil end,
}

-- ===== Mock document / Crengine callbacks with call counters =====

local function split_chars(str)
    local chars = {}
    for c in str:gmatch(UTF8_CHAR_PATTERN) do
        chars[#chars + 1] = c
    end
    return chars
end

-- XPointers are formatted similarly to Crengine: "/body/DocFragment[1]/body/p[1]/text().<offset>"
local function make_doc(text, counter)
    local chars = split_chars(text)
    local n = #chars
    local xps = {}
    local xp_to_idx = {}
    for i = 1, n + 1 do
        local xp = "/body/DocFragment[1]/body/p[1]/text()." .. (i - 1)
        xps[i] = xp
        xp_to_idx[xp] = i
    end
    local callbacks = {
        get_prev_char_pos = function(xp)
            counter.prev = counter.prev + 1
            local idx = xp_to_idx[xp]
            if not idx or idx <= 1 then return nil end
            return xps[idx - 1]
        end,
        get_next_char_pos = function(xp)
            counter.next = counter.next + 1
            local idx = xp_to_idx[xp]
            if not idx or idx > n then return nil end
            return xps[idx + 1]
        end,
        get_text_in_range = function(p0, p1)
            counter.range = counter.range + 1
            local i0 = xp_to_idx[p0]
            local i1 = xp_to_idx[p1]
            if not i0 or not i1 or i1 <= i0 then return "" end
            return table.concat(chars, "", i0, i1 - 1)
        end,
    }
    local function tap(char_index)
        return {
            pos0 = xps[char_index],
            pos1 = xps[char_index + 1],
            text = chars[char_index],
            callbacks = callbacks,
        }
    end
    local mock_cre_doc = {
        getTextFromXPointer = function(_, xp)
            counter.node_text = (counter.node_text or 0) + 1
            return text
        end,
    }
    return tap, mock_cre_doc, xp_to_idx, chars
end

-- Multi-node DOM mock modeling Crengine end-of-node XPointers (with empty "" range hops)
local function make_split_doc(segments, counter)
    local chars = {}
    local seq_xps = {}
    local xp_to_seq = {}
    local xp_to_char_idx = {}
    local xp_to_node_text = {}
    local char_xps = {}

    local char_idx = 1
    for seg_i, seg_text in ipairs(segments) do
        local seg_chars = split_chars(seg_text)
        local prefix = string.format("/body/DocFragment[1]/body/p[1]/node[%d]/text().", seg_i)
        for j = 1, #seg_chars do
            local xp = prefix .. (j - 1)
            chars[char_idx] = seg_chars[j]
            char_xps[char_idx] = xp
            seq_xps[#seq_xps + 1] = xp
            xp_to_seq[xp] = #seq_xps
            xp_to_char_idx[xp] = char_idx
            xp_to_node_text[xp] = seg_text
            char_idx = char_idx + 1
        end
        -- Separate end-of-node XPointer at the same character boundary as next node offset 0.
        local end_xp = prefix .. #seg_chars
        seq_xps[#seq_xps + 1] = end_xp
        xp_to_seq[end_xp] = #seq_xps
        xp_to_char_idx[end_xp] = char_idx
        xp_to_node_text[end_xp] = seg_text
    end

    local callbacks = {
        get_prev_char_pos = function(xp)
            counter.prev = counter.prev + 1
            local s = xp_to_seq[xp]
            if not s or s <= 1 then return nil end
            return seq_xps[s - 1]
        end,
        get_next_char_pos = function(xp)
            counter.next = counter.next + 1
            local s = xp_to_seq[xp]
            if not s or s >= #seq_xps then return nil end
            return seq_xps[s + 1]
        end,
        get_text_in_range = function(p0, p1)
            counter.range = counter.range + 1
            local i0 = xp_to_char_idx[p0]
            local i1 = xp_to_char_idx[p1]
            if not i0 or not i1 or i1 <= i0 then return "" end
            return table.concat(chars, "", i0, i1 - 1)
        end,
    }
    local function tap(index)
        return {
            pos0 = char_xps[index],
            pos1 = char_xps[index + 1] or seq_xps[#seq_xps],
            text = chars[index],
            callbacks = callbacks,
        }
    end
    local mock_cre_doc = {
        getTextFromXPointer = function(_, xp)
            counter.node_text = (counter.node_text or 0) + 1
            return xp_to_node_text[xp]
        end,
    }
    return tap, mock_cre_doc
end

-- ===== Measure initialization & built-in lexicon load =====

local t0 = os.clock()
local Chinese = require("main")
local plugin = Chinese:new()
plugin:init()
local t_init = os.clock() - t0

assert(plugin.lex_ready, "lexicon should be ready")
assert(plugin:wordCount() > 0, "wordCount should be > 0")

-- ===== Correctness test cases (both callbacks fallback and CreDocument fast path) =====

local dummy_counter = { prev = 0, next = 0, range = 0, node_text = 0 }
local cases = {
    -- { sentence, tap_char_index (1-based), expected_word_or_nil, description }
    { "我们在中华人民共和国生活。", 4, "中华人民共和国", "long compound word (tap 中)" },
    { "我们在中华人民共和国生活。", 7, "中华人民共和国", "long compound word (tap 和)" },
    { "我在学习中文。", 3, "学习", "simple 2-char word (tap 学)" },
    { "我在学习中文。", 4, "学习", "simple 2-char word (tap 习)" },
    { "今天天气真不错，我们去公园散步吧。", 13, "公园", "after comma punctuation" },
    { "今天天气真不错，我们去公园散步吧。", 15, "散步", "near end before 吧" },
    { "苹果，苹果手机很好用。", 5, "苹果", "same word before and after comma (tap 2nd 苹)" },
    { "hello world", 1, nil, "non-CJK text returns nil" },
    { "这是一个一丝不苟的人。", 5, "一丝不苟", "4-char idiom (tap 一)" },
    { "这是一个一丝不苟的人。", 7, "一丝不苟", "4-char idiom (tap 不)" },
    { "在人工智能领域取得突破。", 4, "人工智能", "4-char noun (tap 能)" },
    { "他是一个大学生。", 5, "大学生", "3-char compound (tap 学)" },
    -- True equal-length overlap tie-break: "光环" & "环绕" are both in words.lua, "光环绕" is not.
    -- Tap "环" at index 11 (XPointer offset 10) vs "光" at index 10 (offset 9): must pick right-aligned "环绕".
    { "前面十个字凑数用光环绕。", 11, "环绕", "true equal-length tie-break across offset 9/10 (tap 环)" },
}

for _, mode in ipairs({ "fallback", "fastpath" }) do
    for _, c in ipairs(cases) do
        local tap, cre_doc = make_doc(c[1], dummy_counter)
        plugin.ui = (mode == "fastpath") and { document = cre_doc } or nil
        local args = tap(c[2])
        local res = plugin:onWordSelection(args)
        local got = nil
        if res then
            got = args.callbacks.get_text_in_range(res[1], res[2])
        end
        assert(got == c[3], string.format(
            "FAIL (%s) [%s]: expected %s, got %s",
            mode, c[4], tostring(c[3]), tostring(got)
        ))
    end
end

-- Test split DOM nodes crossing <span> boundaries (both directions with empty "" hops)
for _, mode in ipairs({ "fallback", "fastpath" }) do
    local tap, cre_doc = make_split_doc({ "我们在", "中华", "人民共和国", "生活。" }, dummy_counter)
    plugin.ui = (mode == "fastpath") and { document = cre_doc } or nil
    for _, idx in ipairs({ 4, 5, 6, 8 }) do
        local args = tap(idx)
        local res = plugin:onWordSelection(args)
        local got = res and args.callbacks.get_text_in_range(res[1], res[2]) or nil
        assert(got == "中华人民共和国", string.format("FAIL split DOM (%s) at idx=%d: got %s", mode, idx, tostring(got)))
    end
end
plugin.ui = nil

-- Verify 4-byte mixed ASCII+CJK text ("A股") delegates to util.hasCJKChar instead of returning false early
do
    local orig_has_cjk = util_stub.hasCJKChar
    local called = false
    util_stub.hasCJKChar = function(s)
        called = true
        return orig_has_cjk(s)
    end
    local tap = make_doc("今天A股大涨。", dummy_counter)
    local args = tap(3)
    args.text = "A股"
    plugin:onWordSelection(args)
    util_stub.hasCJKChar = orig_has_cjk
    assert(called, "has_cjk_char should fall back to util.hasCJKChar for 4-byte mixed ASCII+CJK")
end

-- Verify lex_has_prefix behavior
assert(plugin:lex_has_prefix("中") == true, "prefix 中")
assert(plugin:lex_has_prefix("中华人民") == true, "prefix 中华人民")
assert(plugin:lex_has_prefix("zzzzzz") == false, "prefix zzzzzz")

-- ===== Selection benchmark =====

local corpus = {
    { "我们在中华人民共和国生活，这里有很多历史悠久的城市。", { 2, 4, 6, 9, 13, 18, 22 } },
    { "今天天气真不错，我们一起去公园散步，顺便买了一些水果。", { 1, 3, 5, 9, 13, 15, 22, 24 } },
    { "人工智能和机器学习正在深刻地改变现代科学研究的方法。", { 1, 3, 6, 8, 12, 16, 19, 23 } },
    { "他做事向来一丝不苟，对待每一个细节都非常认真负责。", { 2, 5, 7, 13, 16, 20, 22 } },
    { "在计算机科学中，算法的时间复杂度和空间复杂度同样重要。", { 2, 4, 6, 9, 13, 18, 23 } },
}

local heavy_corpus = {
    { "中华人民共和国万岁，人民大会堂庄严雄伟，一丝不苟地完成了任务。", { 1, 3, 5, 7, 11, 13, 21, 23 } },
    { "一不小心一下子一个多月过去了，一切都一如既往地顺利。", { 1, 3, 5, 8, 10, 16, 20 } },
}

local function run_bench(target_corpus, max_backward, max_forward, iters, use_fastpath)
    plugin.max_backward = max_backward
    plugin.max_forward = max_forward

    local counter = { prev = 0, next = 0, range = 0, node_text = 0 }
    local workload = {}
    for _, entry in ipairs(target_corpus) do
        local tap, cre_doc = make_doc(entry[1], counter)
        for _, idx in ipairs(entry[2]) do
            workload[#workload + 1] = { args = tap(idx), doc = cre_doc }
        end
    end

    local function run_one(item)
        plugin.ui = use_fastpath and { document = item.doc } or nil
        plugin:onWordSelection(item.args)
    end

    -- Warmup
    for i = 1, #workload do
        run_one(workload[i])
    end
    counter.prev, counter.next, counter.range, counter.node_text = 0, 0, 0, 0

    local t_start = os.clock()
    for _ = 1, iters do
        for i = 1, #workload do
            run_one(workload[i])
        end
    end
    local elapsed = os.clock() - t_start
    plugin.ui = nil
    local total_selections = iters * #workload
    return {
        elapsed = elapsed,
        total_selections = total_selections,
        us_per_sel = (elapsed / total_selections) * 1e6,
        prev_per_sel = counter.prev / total_selections,
        next_per_sel = counter.next / total_selections,
        range_per_sel = counter.range / total_selections,
        node_text_per_sel = counter.node_text / total_selections,
        total_callbacks_per_sel = (counter.prev + counter.next + counter.range + counter.node_text) / total_selections,
    }
end

local r_fast_default = run_bench(corpus, 4, 20, ITERS, true)
local r_fast_heavy = run_bench(heavy_corpus, 4, 20, ITERS, true)
local r_default = run_bench(corpus, 4, 20, ITERS, false)
local r_large = run_bench(corpus, 10, 50, math.max(100, math.floor(ITERS / 4)), false)
local r_heavy = run_bench(heavy_corpus, 4, 20, ITERS, false)

-- ===== StarDict .idx parsing benchmark (synthetic 60,000 headwords) =====

local function write_u32_be(n)
    local b4 = n % 256; n = math.floor(n / 256)
    local b3 = n % 256; n = math.floor(n / 256)
    local b2 = n % 256; n = math.floor(n / 256)
    local b1 = n % 256
    return string.char(b1, b2, b3, b4)
end

local tmp_base = os.tmpname()
local ifo_path = tmp_base .. ".ifo"
local idx_path = tmp_base .. ".idx"
do
    local words = require("words").sorted
    local fh_ifo = assert(io.open(ifo_path, "wb"))
    fh_ifo:write("StarDict's dict ifo file\nversion=2.4.2\nwordcount=60000\nidxfilesize=0\nbookname=BenchDict\n")
    fh_ifo:close()

    local fh_idx = assert(io.open(idx_path, "wb"))
    local chunks = {}
    local n_words = #words
    for _ = 1, 2 do
        for i = 1, n_words do
            chunks[#chunks + 1] = words[i] .. "\0" .. write_u32_be(i * 10) .. write_u32_be(20)
        end
    end
    fh_idx:write(table.concat(chunks))
    fh_idx:close()
end

local t_sd0 = os.clock()
local ok_sd = plugin:_load_stardict(tmp_base)
local t_stardict = os.clock() - t_sd0
assert(ok_sd, "StarDict synthetic load failed")
plugin:_use_builtin()
assert(plugin.lexicon_source == "builtin", "lexicon_source should be builtin after _use_builtin")
os.remove(tmp_base)
os.remove(ifo_path)
os.remove(idx_path)

print(string.format("Runtime: %s", jit and jit.version or _VERSION))
print(string.format("Init + built-in words.lua (30k): %.2f ms", t_init * 1000))
print(string.format("StarDict .idx load (60k headwords): %.2f ms", t_stardict * 1000))
print(string.format(
    "Selection [CreDocument fastpath, back=4, fwd=20] (%d ops): %.3f s | %.2f us/sel | calls/sel: node_text=%.2f prev=%.2f next=%.2f range=%.2f (total=%.2f)",
    r_fast_default.total_selections, r_fast_default.elapsed, r_fast_default.us_per_sel,
    r_fast_default.node_text_per_sel, r_fast_default.prev_per_sel, r_fast_default.next_per_sel, r_fast_default.range_per_sel, r_fast_default.total_callbacks_per_sel
))
print(string.format(
    "Selection [CreDocument fastpath, heavy-prefix] (%d ops): %.3f s | %.2f us/sel | calls/sel: node_text=%.2f prev=%.2f next=%.2f range=%.2f (total=%.2f)",
    r_fast_heavy.total_selections, r_fast_heavy.elapsed, r_fast_heavy.us_per_sel,
    r_fast_heavy.node_text_per_sel, r_fast_heavy.prev_per_sel, r_fast_heavy.next_per_sel, r_fast_heavy.range_per_sel, r_fast_heavy.total_callbacks_per_sel
))
print(string.format(
    "Selection [callbacks fallback, back=4, fwd=20] (%d ops): %.3f s | %.2f us/sel | calls/sel: prev=%.2f next=%.2f range=%.2f (total=%.2f)",
    r_default.total_selections, r_default.elapsed, r_default.us_per_sel,
    r_default.prev_per_sel, r_default.next_per_sel, r_default.range_per_sel, r_default.total_callbacks_per_sel
))
print(string.format(
    "Selection [callbacks fallback, back=10, fwd=50] (%d ops): %.3f s | %.2f us/sel | calls/sel: prev=%.2f next=%.2f range=%.2f (total=%.2f)",
    r_large.total_selections, r_large.elapsed, r_large.us_per_sel,
    r_large.prev_per_sel, r_large.next_per_sel, r_large.range_per_sel, r_large.total_callbacks_per_sel
))
print(string.format(
    "Selection [callbacks fallback, heavy-prefix] (%d ops): %.3f s | %.2f us/sel | calls/sel: prev=%.2f next=%.2f range=%.2f (total=%.2f)",
    r_heavy.total_selections, r_heavy.elapsed, r_heavy.us_per_sel,
    r_heavy.prev_per_sel, r_heavy.next_per_sel, r_heavy.range_per_sel, r_heavy.total_callbacks_per_sel
))
