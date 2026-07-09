local _ = require("gettext")
return {
    fullname = _("Chinese support"),
    description = _([[
Chinese language support for KOReader.

This plugin extends KOReader's text selection to support multi-character Chinese word selection. When you long-press a Chinese character, the selection is automatically expanded to the full word containing that character, based on a built-in dictionary (CC-CEDICT).

Word list source: CC-CEDICT (https://cc-cedict.org), licensed under CC BY-SA 3.0.]]),
}
