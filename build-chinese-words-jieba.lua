#!/usr/bin/env lua
-- Build compact Chinese word list from jieba dictionary (sorted by frequency)
-- Usage: lua build-chinese-words-jieba.lua < dict.txt > words.lua
--
-- jieba dict format: word freq pos
-- Only keeps pure CJK multi-char words (2-8 chars), top N by frequency.

local UTF8_CHAR_PATTERN = "[%z\1-\127\194-\253][\128-\191]*"

-- Decode first UTF-8 char to codepoint
local function utf8code(s)
    local b1 = s:byte(1)
    if not b1 then return nil end
    if b1 < 128 then return b1 end
    if b1 >= 0xF0 then
        return (b1 - 0xF0) * 262144 + (s:byte(2) - 0x80) * 4096 + (s:byte(3) - 0x80) * 64 + (s:byte(4) - 0x80)
    elseif b1 >= 0xE0 then
        return (b1 - 0xE0) * 4096 + (s:byte(2) - 0x80) * 64 + (s:byte(3) - 0x80)
    elseif b1 >= 0xC0 then
        return (b1 - 0xC0) * 64 + (s:byte(2) - 0x80)
    end
    return nil
end

-- Check if a character is a CJK ideograph (not punctuation)
local function isCJKIdeograph(c)
    local cp = utf8code(c)
    if not cp then return false end
    -- CJK Unified Ideographs: U+4E00-U+9FFF
    -- CJK Unified Ideographs Extension A: U+3400-U+4DBF
    -- CJK Compatibility Ideographs: U+F900-U+FAFF
    -- Extensions B-G are in supplementary planes (rare)
    return (cp >= 0x4E00 and cp <= 0x9FFF)
       or (cp >= 0x3400 and cp <= 0x4DBF)
       or (cp >= 0xF900 and cp <= 0xFAFF)
end

local MAX_WORDS = 30000

local entries = {}
for line in io.lines() do
    local word, freq = line:match("^(%S+)%s+(%d+)%s")
    if word and freq then
        freq = tonumber(freq)
        -- Count characters and check all are CJK ideographs
        local char_count = 0
        local all_cjk = true
        for c in word:gmatch(UTF8_CHAR_PATTERN) do
            char_count = char_count + 1
            if not isCJKIdeograph(c) then
                all_cjk = false
                break
            end
        end
        -- Only keep 2-8 char pure CJK words
        if all_cjk and char_count >= 2 and char_count <= 8 then
            table.insert(entries, { word = word, freq = freq })
        end
    end
end

-- Sort by frequency descending
table.sort(entries, function(a, b) return a.freq > b.freq end)

-- Keep top MAX_WORDS
local kept = {}
for i = 1, math.min(#entries, MAX_WORDS) do
    kept[entries[i].word] = true
end

-- Output: sorted array + hash set (dual structure for prefix pruning)
local sorted = {}
for w in pairs(kept) do
    table.insert(sorted, w)
end
table.sort(sorted)

io.write("return {\n")
io.write("    sorted = {\n")
for _, w in ipairs(sorted) do
    io.write(string.format("        \"%s\",\n", w))
end
io.write("    },\n")
io.write("    set = {\n")
for _, w in ipairs(sorted) do
    io.write(string.format("        [\"%s\"] = true,\n", w))
end
io.write("    },\n")
io.write("}\n")

io.stderr:write(string.format("Total entries: %d, kept: %d\n", #entries, #sorted))
