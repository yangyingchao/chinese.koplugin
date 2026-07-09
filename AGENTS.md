# AGENTS.md — chinese.koplugin

## What this is

KOReader plugin for Chinese word selection. Uses bidirectional maximum matching with prefix pruning against a lexicon.

## Architecture

- `main.lua` — plugin entrypoint (`WidgetContainer:extend`), word selection algorithm, StarDict .idx parser
- `words.lua` — built-in lexicon (~30K words, CC-CEDICT-derived), dual structure: `sorted` (array for binary search/prefix pruning) + `set` (hash for O(1) lookup)
- `_meta.lua` — plugin metadata (name, description)
- `build-chinese-words.lua` — regenerate `words.lua` from CC-CEDICT (`cedict_ts.u8`)
- `build-chinese-words-jieba.lua` — regenerate from jieba `dict.txt` (top 30K by frequency)
- `han.ifo` / `han.idx` — optional StarDict dictionary (auto-detected, overrides built-in)

## Key behaviors

- **Lexicon loading** (`main.lua:159`): auto-detects StarDict `.ifo`/`.idx` in plugin directory. If found, loads headwords from `.idx`; otherwise falls back to `words.lua`.
- **Module-level cache** (`main.lua:144`): caches both built-in and StarDict lexicons across plugin reinit within same KOReader session.
- **Settings** (persisted via `G_reader_settings`):
  - `language_chinese_max_forward` (default: 20)
  - `language_chinese_max_backward` (default: 4)
- **Language support**: `zh`, `zh-CN`, `zh-TW`, `zh-Hans`, `zh-Hant`, `zho`

## Commands

```sh
# Build word list from CC-CEDICT
lua build-chinese-words.lua < cedict_ts.u8 > words.lua

# Build word list from jieba dict (top 30K by frequency)
lua build-chinese-words-jieba.lua < dict.txt > words.lua

# Lint (from koreader root)
make static-check

# Run tests (from koreader root)
# No plugin-specific tests exist yet.
# busted spec/unit/ runs all unit tests.
```

## Testing

No test files exist for this plugin. Tests live in `koreader/spec/unit/` using busted. To add tests, follow patterns in existing `*_spec.lua` files.

## Gotchas

- `words.lua` must export both `sorted` (array) and `set` (hash) — the dual structure is required by the algorithm.
- StarDict `.ifo`/`.idx` files override the built-in lexicon silently. Remove them to revert.
- `.idx` files are binary; StarDict format uses big-endian integers.
- This repo is standalone (not a submodule of koreader). No remote configured, no commits yet.
- No `.gitignore` — binary `han.idx` is tracked.
