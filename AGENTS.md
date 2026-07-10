# AGENTS.md - chinese.koplugin

## 项目概述

KOReader 中文选词插件。使用基于词典的双向最大匹配算法（带前缀剪枝）实现中文词语级选中。

## 架构

- `main.lua` - 插件入口（`WidgetContainer:extend`），选词算法，StarDict .idx 解析器
- `words.lua` - 内置词典（约 3 万词，CC-CEDICT 衍生），双结构：`sorted`（数组，用于二分查找/前缀剪枝）+ `set`（哈希，用于 O(1) 查找）
- `_meta.lua` - 插件元数据（名称、描述）
- `build-chinese-words.lua` - 从 CC-CEDICT（`cedict_ts.u8`）重新生成 `words.lua`
- `build-chinese-words-jieba.lua` - 从 jieba `dict.txt` 重新生成（按频率取前 3 万词）
- `.github/workflows/release.yml` - CI（语法检查 + 结构验证）+ Release（打包 zip + draft release）

## 关键行为

- **词典加载**（`main.lua:145`）：读取用户设置的 StarDict 词典路径。若已设置且有效，从 `.idx` 加载词条；否则回退到 `words.lua`。
- **模块级缓存**（`main.lua:130`）：在同一次 KOReader 运行中缓存内置词典和 StarDict 词典，插件重新初始化时复用。
- **设置**（通过 `G_reader_settings` 持久化）：
  - `language_chinese_max_forward`（默认 20）
  - `language_chinese_max_backward`（默认 4）
  - `language_chinese_dict_path`（StarDict 词典 `.ifo` 路径）
- **语言支持**：`zh`、`zh-CN`、`zh-TW`、`zh-Hans`、`zh-Hant`、`zho`

## 命令

```sh
# 从 CC-CEDICT 构建词表
lua build-chinese-words.lua < cedict_ts.u8 > words.lua

# 从 jieba 词典构建（按频率取前 3 万词）
lua build-chinese-words-jieba.lua < dict.txt > words.lua

# Lint（在 koreader 根目录执行）
make static-check

# 运行测试（在 koreader 根目录执行）
# 本插件暂无测试文件。
# busted spec/unit/ 运行所有单元测试。
```

## 测试

本插件暂无测试文件。测试位于 `koreader/spec/unit/`，使用 busted 框架。添加测试时，参考现有 `*_spec.lua` 文件的模式。

## 注意事项

- `words.lua` 必须同时导出 `sorted`（数组）和 `set`（哈希）—— 双结构是算法所需的。
- StarDict 词典通过菜单选择，路径持久化在设置中。删除设置可回退到内置词典。
- `.idx` 文件为二进制格式；StarDict 使用大端序整数。
- 本仓库独立于 koreader（非子模块）。远程仓库：`github.com:yangyingchao/chinese.koplugin.git`。
- Release 由 GitHub Action 自动构建：push `v[0-9]*` 格式的 tag 触发，产出 `chinese.koplugin.zip`（含 `chinese.koplugin/` 目录），发布为 draft release。
