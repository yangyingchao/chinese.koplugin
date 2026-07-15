# Chinese Word Selection Plugin for KOReader

> [中文文档](README_zh.md)

A KOReader plugin for Chinese word selection. When long-pressing Chinese text, automatically expands the selection from a single character to the full word.

Reference implementation: [bubblegumisnice/chinese.koplugin](https://github.com/bubblegumisnice/chinese.koplugin)

## Installation

### Option 1: Download Release Package (Recommended)

1. Go to the [Releases page](https://github.com/yangyingchao/chinese.koplugin/releases)
2. Download the latest `chinese.koplugin.zip`
3. Extract it into KOReader's `plugins/` directory:

   ```sh
   unzip chinese.koplugin.zip -d /path/to/koreader/plugins/
   ```

   This creates a `plugins/chinese.koplugin/` directory.
   For KOReader installation paths on each platform, see the [KOReader official documentation](https://github.com/koreader/koreader/wiki).

### Option 2: Install from Source

```sh
git clone https://github.com/yangyingchao/chinese.koplugin.git
cp -r chinese.koplugin /path/to/koreader/plugins/
```

Only `main.lua`, `_meta.lua`, and `words.lua` are required to run. `README.md` is documentation and optional.

### Verify Installation

Restart KOReader. In Settings -> Document -> Language support plugins, you should see a "Chinese" option.

### StarDict Dictionary (Optional)

The release zip does not include StarDict dictionary files. To enhance word selection accuracy with a StarDict dictionary, install the dictionary files (`.ifo` + `.idx`) yourself, then select them in KOReader under Settings -> Document -> Language support plugins -> Chinese -> Select dictionary.

## How It Works

Uses a **bidirectional maximum matching** algorithm:

1. Scans backward from the touch position (default up to 4 characters) to enumerate candidate start positions
2. From each candidate start, scans forward (default up to 20 characters) with dictionary prefix pruning for acceleration
3. Returns the longest matched word

The built-in dictionary contains about 30,000 words, derived from [CC-CEDICT](https://cc-cedict.org) (CC BY-SA 3.0).

## Usage

No configuration needed - install and use. Long-press Chinese text in KOReader to experience word-level selection.

### Optional Settings

Under KOReader Settings -> Document -> Language support plugins -> Chinese, you can adjust:

- **Forward scan length** (default 20): maximum characters to scan forward
- **Backward scan length** (default 4): maximum characters to scan backward

Increasing the forward value matches longer words; increasing the backward value handles more complex contexts.

### Using StarDict Dictionary

Under KOReader Settings -> Document -> Language support plugins -> Chinese -> Select dictionary, you can choose a StarDict dictionary's `.ifo`/`.idx` pair from the `data/dict/` directory. Takes effect immediately; remembered after restart. If none selected, the built-in dictionary is used. You can also browse for an `.ifo` file anywhere via "Browse...".

## Platform Limitations

This plugin has only been tested on KOReader for Kindle. Lua path separator handling on other platforms (e.g., Windows) is unverified and may have compatibility issues.

## Building the Word List

Regenerate from CC-CEDICT:

```sh
lua build-chinese-words.lua < cedict_ts.u8 > words.lua
```

Generate from jieba dictionary (top 30,000 words by frequency):

```sh
lua build-chinese-words-jieba.lua < dict.txt > words.lua
```

## License

- Code: AGPLv3 (same as KOReader)
- Built-in dictionary: CC-CEDICT, CC BY-SA 3.0
