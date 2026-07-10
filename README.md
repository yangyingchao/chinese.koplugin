# Chinese Word Selection Plugin for KOReader

KOReader 中文选词插件。长按中文文本时，自动将选中范围从单个汉字扩展为完整的词语。

参考实现：[bubblegumisnice/chinese.koplugin](https://github.com/bubblegumisnice/chinese.koplugin)

## 安装

### 方式一：下载 Release 包（推荐）

1. 前往 [Releases 页面](https://github.com/yangyingchao/chinese.koplugin/releases)
2. 下载最新的 `chinese.koplugin.zip`
3. 解压到 KOReader 的 `plugins/` 目录：

   ```sh
   unzip chinese.koplugin.zip -d /path/to/koreader/plugins/
   ```

   解压后会生成 `plugins/chinese.koplugin/` 目录。
   关于各平台 KOReader 的安装路径，请参考 [KOReader 官方文档](https://github.com/koreader/koreader/wiki)。

### 方式二：从源码安装

```sh
git clone https://github.com/yangyingchao/chinese.koplugin.git
cp -r chinese.koplugin /path/to/koreader/plugins/
```

仅需 `main.lua`、`_meta.lua`、`words.lua` 三个文件即可运行。`README.md` 为说明文档，可选保留。

### 验证安装

重启 KOReader，在 设置 -> 文档 -> 语言支持插件 中应看到"中文"选项。

### StarDict 词典（可选）

Release zip 不包含 StarDict 词典文件。如需使用 StarDict 词典增强选词精度，请自行安装词典文件（`.ifo` + `.idx`），然后在 KOReader 设置 -> 文档 -> 语言支持插件 -> 中文 -> Select dictionary 中选择。

## 工作原理

采用**双向最大匹配**算法：

1. 从触摸位置向后扫描（默认最多 4 个字符），枚举候选起点
2. 从每个候选起点向前扫描（默认最多 20 个字符），用词典前缀剪枝加速
3. 返回匹配到的最长词语

内置词典约 3 万词，源自 [CC-CEDICT](https://cc-cedict.org)（CC BY-SA 3.0）。

## 使用方法

无需配置，安装即用。在 KOReader 中长按中文文本即可体验词语级选中。

### 可选设置

在 KOReader 设置 → 文档 → 语言支持插件 → 中文 中可调整：

- **Forward scan length**（默认 20）：向前扫描的最大字符数
- **Backward scan length**（默认 4）：向后扫描的最大字符数

增大前向值可匹配更长词语，增大后向值可应对更复杂的上下文。

### 使用 StarDict 词典

在 KOReader 设置 -> 文档 -> 语言支持插件 -> 中文 -> Select dictionary 中，可从 `data/dict/` 目录选择 StarDict 词典的 `.ifo`/`.idx` 对。选择后立即生效，重启后记住上次选择。未选择时使用内置词库。也可通过 "Browse..." 浏览选择任意位置的 `.ifo` 文件。

## 平台限制

此插件仅在 Kindle 平台的 KOReader 上测试过。其他平台（如 Windows）的 Lua 路径分隔符处理未经验证，可能存在兼容性问题。

## 构建词表

从 CC-CEDICT 重新生成：

```sh
lua build-chinese-words.lua < cedict_ts.u8 > words.lua
```

从 jieba 词典（按频率取前 3 万词）生成：

```sh
lua build-chinese-words-jieba.lua < dict.txt > words.lua
```

## 许可

- 代码：AGPLv3（与 KOReader 一致）
- 内置词典：CC-CEDICT，CC BY-SA 3.0
