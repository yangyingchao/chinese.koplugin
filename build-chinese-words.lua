#!/usr/bin/env lua
-- Build Chinese word list from CC-CEDICT
-- Usage: lua build-chinese-words.lua < cedict_ts.u8 > words.lua

-- UTF-8 character pattern (compatible with Lua 5.1/LuaJIT)
local UTF8_CHAR_PATTERN = "[%z\1-\127\194-\253][\128-\191]*"

-- Punctuation that should not appear in a word.
-- Uses decimal escapes for curly quotes to avoid encoding issues.
local PUNCTUATION = "，。、；：？！…-·～¨\226\128\152\226\128\153\226\128\156\226\128\157〃「」『』【】《》〈〉〔〕〖〗〘〙（）［］｛｝． \n\r\t,.;:!?()[]{}'\"/\\@#$%^&*_+=|~<>`"

local function isPureCJKWord(word)
    local char_count = 0
    for c in word:gmatch(UTF8_CHAR_PATTERN) do
        char_count = char_count + 1
        -- Check for punctuation
        if PUNCTUATION:find(c, 1, true) then
            return false
        end
        -- Check for ASCII letters/digits (skip mixed entries)
        local b = c:byte(1)
        if b < 128 then
            return false
        end
    end
    -- Only keep 2-8 character words
    return char_count >= 2 and char_count <= 8
end

local words = {}
local total = 0
local kept = 0

for line in io.lines() do
    if not line:match("^#") then
        total = total + 1
        -- CC-CEDICT format: Traditional Simplified [pinyin] /definition/
        local trad, simp = line:match("^(%S+)%s+(%S+)%s+%[")
        if trad and simp then
            if isPureCJKWord(simp) and not words[simp] then
                words[simp] = true
                kept = kept + 1
            end
        end
    end
end

-- Output as Lua table (sorted for deterministic output)
local sorted = {}
for w in pairs(words) do
    table.insert(sorted, w)
end
table.sort(sorted)

io.write("return {\n")
for _, w in ipairs(sorted) do
    io.write(string.format("    [\"%s\"] = true,\n", w))
end
io.write("}\n")

io.stderr:write(string.format("Total lines: %d, kept words: %d\n", total, kept))
