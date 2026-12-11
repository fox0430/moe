#[###################### GNU General Public License 3.0 ######################]#
#                                                                              #
#  Copyright (C) 2017─2026 Shuhei Nogawa                                       #
#                                                                              #
#  This program is free software: you can redistribute it and/or modify        #
#  it under the terms of the GNU General Public License as published by        #
#  the Free Software Foundation, either version 3 of the License, or           #
#  (at your option) any later version.                                         #
#                                                                              #
#  This program is distributed in the hope that it will be useful,             #
#  but WITHOUT ANY WARRANTY; without even the implied warranty of              #
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the               #
#  GNU General Public License for more details.                                #
#                                                                              #
#  You should have received a copy of the GNU General Public License           #
#  along with this program.  If not, see <https://www.gnu.org/licenses/>.      #
#                                                                              #
#[############################################################################]#

## Vim's character classes and blanks, which split words for the word motions,
## the text objects and Insert mode's Ctrl-W.

import std/unicode

import unicode_utils

const EmojiAll = [
  # Vim's emoji_all, sorted non-overlapping ranges
  (0x203c'i32, 0x203c'i32),
  (0x2049'i32, 0x2049'i32),
  (0x2122'i32, 0x2122'i32),
  (0x2139'i32, 0x2139'i32),
  (0x2194'i32, 0x2199'i32),
  (0x21a9'i32, 0x21aa'i32),
  (0x231a'i32, 0x231b'i32),
  (0x2328'i32, 0x2328'i32),
  (0x23cf'i32, 0x23cf'i32),
  (0x23e9'i32, 0x23f3'i32),
  (0x23f8'i32, 0x23fa'i32),
  (0x24c2'i32, 0x24c2'i32),
  (0x25aa'i32, 0x25ab'i32),
  (0x25b6'i32, 0x25b6'i32),
  (0x25c0'i32, 0x25c0'i32),
  (0x25fb'i32, 0x25fe'i32),
  (0x2600'i32, 0x2604'i32),
  (0x260e'i32, 0x260e'i32),
  (0x2611'i32, 0x2611'i32),
  (0x2614'i32, 0x2615'i32),
  (0x2618'i32, 0x2618'i32),
  (0x261d'i32, 0x261d'i32),
  (0x2620'i32, 0x2620'i32),
  (0x2622'i32, 0x2623'i32),
  (0x2626'i32, 0x2626'i32),
  (0x262a'i32, 0x262a'i32),
  (0x262e'i32, 0x262f'i32),
  (0x2638'i32, 0x263a'i32),
  (0x2640'i32, 0x2640'i32),
  (0x2642'i32, 0x2642'i32),
  (0x2648'i32, 0x2653'i32),
  (0x265f'i32, 0x2660'i32),
  (0x2663'i32, 0x2663'i32),
  (0x2665'i32, 0x2666'i32),
  (0x2668'i32, 0x2668'i32),
  (0x267b'i32, 0x267b'i32),
  (0x267e'i32, 0x267f'i32),
  (0x2692'i32, 0x2697'i32),
  (0x2699'i32, 0x2699'i32),
  (0x269b'i32, 0x269c'i32),
  (0x26a0'i32, 0x26a1'i32),
  (0x26a7'i32, 0x26a7'i32),
  (0x26aa'i32, 0x26ab'i32),
  (0x26b0'i32, 0x26b1'i32),
  (0x26bd'i32, 0x26be'i32),
  (0x26c4'i32, 0x26c5'i32),
  (0x26c8'i32, 0x26c8'i32),
  (0x26ce'i32, 0x26cf'i32),
  (0x26d1'i32, 0x26d1'i32),
  (0x26d3'i32, 0x26d4'i32),
  (0x26e9'i32, 0x26ea'i32),
  (0x26f0'i32, 0x26f5'i32),
  (0x26f7'i32, 0x26fa'i32),
  (0x26fd'i32, 0x26fd'i32),
  (0x2702'i32, 0x2702'i32),
  (0x2705'i32, 0x2705'i32),
  (0x2708'i32, 0x270d'i32),
  (0x270f'i32, 0x270f'i32),
  (0x2712'i32, 0x2712'i32),
  (0x2714'i32, 0x2714'i32),
  (0x2716'i32, 0x2716'i32),
  (0x271d'i32, 0x271d'i32),
  (0x2721'i32, 0x2721'i32),
  (0x2728'i32, 0x2728'i32),
  (0x2733'i32, 0x2734'i32),
  (0x2744'i32, 0x2744'i32),
  (0x2747'i32, 0x2747'i32),
  (0x274c'i32, 0x274c'i32),
  (0x274e'i32, 0x274e'i32),
  (0x2753'i32, 0x2755'i32),
  (0x2757'i32, 0x2757'i32),
  (0x2763'i32, 0x2764'i32),
  (0x2795'i32, 0x2797'i32),
  (0x27a1'i32, 0x27a1'i32),
  (0x27b0'i32, 0x27b0'i32),
  (0x27bf'i32, 0x27bf'i32),
  (0x2934'i32, 0x2935'i32),
  (0x2b05'i32, 0x2b07'i32),
  (0x2b1b'i32, 0x2b1c'i32),
  (0x2b50'i32, 0x2b50'i32),
  (0x2b55'i32, 0x2b55'i32),
  (0x3030'i32, 0x3030'i32),
  (0x303d'i32, 0x303d'i32),
  (0x3297'i32, 0x3297'i32),
  (0x3299'i32, 0x3299'i32),
  (0x1f004'i32, 0x1f004'i32),
  (0x1f0cf'i32, 0x1f0cf'i32),
  (0x1f170'i32, 0x1f171'i32),
  (0x1f17e'i32, 0x1f17f'i32),
  (0x1f18e'i32, 0x1f18e'i32),
  (0x1f191'i32, 0x1f19a'i32),
  (0x1f1e6'i32, 0x1f1ff'i32),
  (0x1f201'i32, 0x1f202'i32),
  (0x1f21a'i32, 0x1f21a'i32),
  (0x1f22f'i32, 0x1f22f'i32),
  (0x1f232'i32, 0x1f23a'i32),
  (0x1f250'i32, 0x1f251'i32),
  (0x1f300'i32, 0x1f321'i32),
  (0x1f324'i32, 0x1f393'i32),
  (0x1f396'i32, 0x1f397'i32),
  (0x1f399'i32, 0x1f39b'i32),
  (0x1f39e'i32, 0x1f3f0'i32),
  (0x1f3f3'i32, 0x1f3f5'i32),
  (0x1f3f7'i32, 0x1f4fd'i32),
  (0x1f4ff'i32, 0x1f53d'i32),
  (0x1f549'i32, 0x1f54e'i32),
  (0x1f550'i32, 0x1f567'i32),
  (0x1f56f'i32, 0x1f570'i32),
  (0x1f573'i32, 0x1f57a'i32),
  (0x1f587'i32, 0x1f587'i32),
  (0x1f58a'i32, 0x1f58d'i32),
  (0x1f590'i32, 0x1f590'i32),
  (0x1f595'i32, 0x1f596'i32),
  (0x1f5a4'i32, 0x1f5a5'i32),
  (0x1f5a8'i32, 0x1f5a8'i32),
  (0x1f5b1'i32, 0x1f5b2'i32),
  (0x1f5bc'i32, 0x1f5bc'i32),
  (0x1f5c2'i32, 0x1f5c4'i32),
  (0x1f5d1'i32, 0x1f5d3'i32),
  (0x1f5dc'i32, 0x1f5de'i32),
  (0x1f5e1'i32, 0x1f5e1'i32),
  (0x1f5e3'i32, 0x1f5e3'i32),
  (0x1f5e8'i32, 0x1f5e8'i32),
  (0x1f5ef'i32, 0x1f5ef'i32),
  (0x1f5f3'i32, 0x1f5f3'i32),
  (0x1f5fa'i32, 0x1f64f'i32),
  (0x1f680'i32, 0x1f6c5'i32),
  (0x1f6cb'i32, 0x1f6d2'i32),
  (0x1f6d5'i32, 0x1f6d7'i32),
  (0x1f6dc'i32, 0x1f6e5'i32),
  (0x1f6e9'i32, 0x1f6e9'i32),
  (0x1f6eb'i32, 0x1f6ec'i32),
  (0x1f6f0'i32, 0x1f6f0'i32),
  (0x1f6f3'i32, 0x1f6fc'i32),
  (0x1f7e0'i32, 0x1f7eb'i32),
  (0x1f7f0'i32, 0x1f7f0'i32),
  (0x1f90c'i32, 0x1f93a'i32),
  (0x1f93c'i32, 0x1f945'i32),
  (0x1f947'i32, 0x1f9ff'i32),
  (0x1fa70'i32, 0x1fa7c'i32),
  (0x1fa80'i32, 0x1fa88'i32),
  (0x1fa90'i32, 0x1fabd'i32),
  (0x1fabf'i32, 0x1fac5'i32),
  (0x1face'i32, 0x1fadb'i32),
  (0x1fae0'i32, 0x1fae8'i32),
  (0x1faf0'i32, 0x1faf8'i32),
]

const UtfClasses = [
  # Vim's utf_class_buf() table: sorted non-overlapping (first, last, class)
  (0x037e'i32, 0x037e'i32, 1'i32), # Greek question mark
  (0x0387'i32, 0x0387'i32, 1'i32), # Greek ano teleia
  (0x055a'i32, 0x055f'i32, 1'i32), # Armenian punctuation
  (0x0589'i32, 0x0589'i32, 1'i32), # Armenian full stop
  (0x05be'i32, 0x05be'i32, 1'i32),
  (0x05c0'i32, 0x05c0'i32, 1'i32),
  (0x05c3'i32, 0x05c3'i32, 1'i32),
  (0x05f3'i32, 0x05f4'i32, 1'i32),
  (0x060c'i32, 0x060c'i32, 1'i32),
  (0x061b'i32, 0x061b'i32, 1'i32),
  (0x061f'i32, 0x061f'i32, 1'i32),
  (0x066a'i32, 0x066d'i32, 1'i32),
  (0x06d4'i32, 0x06d4'i32, 1'i32),
  (0x0700'i32, 0x070d'i32, 1'i32), # Syriac punctuation
  (0x0964'i32, 0x0965'i32, 1'i32),
  (0x0970'i32, 0x0970'i32, 1'i32),
  (0x0df4'i32, 0x0df4'i32, 1'i32),
  (0x0e4f'i32, 0x0e4f'i32, 1'i32),
  (0x0e5a'i32, 0x0e5b'i32, 1'i32),
  (0x0f04'i32, 0x0f12'i32, 1'i32),
  (0x0f3a'i32, 0x0f3d'i32, 1'i32),
  (0x0f85'i32, 0x0f85'i32, 1'i32),
  (0x104a'i32, 0x104f'i32, 1'i32), # Myanmar punctuation
  (0x10fb'i32, 0x10fb'i32, 1'i32), # Georgian punctuation
  (0x1361'i32, 0x1368'i32, 1'i32), # Ethiopic punctuation
  (0x166d'i32, 0x166e'i32, 1'i32), # Canadian Syl. punctuation
  (0x1680'i32, 0x1680'i32, 0'i32),
  (0x169b'i32, 0x169c'i32, 1'i32),
  (0x16eb'i32, 0x16ed'i32, 1'i32),
  (0x1735'i32, 0x1736'i32, 1'i32),
  (0x17d4'i32, 0x17dc'i32, 1'i32), # Khmer punctuation
  (0x1800'i32, 0x180a'i32, 1'i32), # Mongolian punctuation
  (0x2000'i32, 0x200b'i32, 0'i32), # spaces
  (0x200c'i32, 0x2027'i32, 1'i32), # punctuation and symbols
  (0x2028'i32, 0x2029'i32, 0'i32),
  (0x202a'i32, 0x202e'i32, 1'i32), # punctuation and symbols
  (0x202f'i32, 0x202f'i32, 0'i32),
  (0x2030'i32, 0x205e'i32, 1'i32), # punctuation and symbols
  (0x205f'i32, 0x205f'i32, 0'i32),
  (0x2060'i32, 0x206f'i32, 1'i32), # punctuation and symbols
  (0x2070'i32, 0x207f'i32, 0x2070'i32), # superscript
  (0x2080'i32, 0x2094'i32, 0x2080'i32), # subscript
  (0x20a0'i32, 0x27ff'i32, 1'i32), # all kinds of symbols
  (0x2800'i32, 0x28ff'i32, 0x2800'i32), # braille
  (0x2900'i32, 0x2998'i32, 1'i32), # arrows, brackets, etc.
  (0x29d8'i32, 0x29db'i32, 1'i32),
  (0x29fc'i32, 0x29fd'i32, 1'i32),
  (0x2e00'i32, 0x2e7f'i32, 1'i32), # supplemental punctuation
  (0x3000'i32, 0x3000'i32, 0'i32), # ideographic space
  (0x3001'i32, 0x3020'i32, 1'i32), # ideographic punctuation
  (0x3030'i32, 0x3030'i32, 1'i32),
  (0x303d'i32, 0x303d'i32, 1'i32),
  (0x3040'i32, 0x309f'i32, 0x3040'i32), # Hiragana
  (0x30a0'i32, 0x30ff'i32, 0x30a0'i32), # Katakana
  (0x3300'i32, 0x9fff'i32, 0x4e00'i32), # CJK Ideographs
  (0xac00'i32, 0xd7a3'i32, 0xac00'i32), # Hangul Syllables
  (0xf900'i32, 0xfaff'i32, 0x4e00'i32), # CJK Ideographs
  (0xfd3e'i32, 0xfd3f'i32, 1'i32),
  (0xfe30'i32, 0xfe6b'i32, 1'i32), # punctuation forms
  (0xff00'i32, 0xff0f'i32, 1'i32), # half/fullwidth ASCII
  (0xff1a'i32, 0xff20'i32, 1'i32), # half/fullwidth ASCII
  (0xff3b'i32, 0xff40'i32, 1'i32), # half/fullwidth ASCII
  (0xff5b'i32, 0xff65'i32, 1'i32), # half/fullwidth ASCII
  (0x1d000'i32, 0x1d24f'i32, 1'i32), # Musical notation
  (0x1d400'i32, 0x1d7ff'i32, 1'i32), # Mathematical Alphanumeric Symbols
  (0x1f000'i32, 0x1f2ff'i32, 1'i32), # Game pieces; enclosed characters
  (0x1f300'i32, 0x1f9ff'i32, 1'i32), # Many symbol blocks
  (0x20000'i32, 0x2a6df'i32, 0x4e00'i32), # CJK Ideographs
  (0x2a700'i32, 0x2b73f'i32, 0x4e00'i32), # CJK Ideographs
  (0x2b740'i32, 0x2b81f'i32, 0x4e00'i32), # CJK Ideographs
  (0x2f800'i32, 0x2fa1f'i32, 0x4e00'i32), # CJK Ideographs
]

const Combining = [
  # Vim's utf_iscomposing() table, sorted non-overlapping ranges
  (0x0300'i32, 0x036f'i32),
  (0x0483'i32, 0x0489'i32),
  (0x0591'i32, 0x05bd'i32),
  (0x05bf'i32, 0x05bf'i32),
  (0x05c1'i32, 0x05c2'i32),
  (0x05c4'i32, 0x05c5'i32),
  (0x05c7'i32, 0x05c7'i32),
  (0x0610'i32, 0x061a'i32),
  (0x064b'i32, 0x065f'i32),
  (0x0670'i32, 0x0670'i32),
  (0x06d6'i32, 0x06dc'i32),
  (0x06df'i32, 0x06e4'i32),
  (0x06e7'i32, 0x06e8'i32),
  (0x06ea'i32, 0x06ed'i32),
  (0x0711'i32, 0x0711'i32),
  (0x0730'i32, 0x074a'i32),
  (0x07a6'i32, 0x07b0'i32),
  (0x07eb'i32, 0x07f3'i32),
  (0x07fd'i32, 0x07fd'i32),
  (0x0816'i32, 0x0819'i32),
  (0x081b'i32, 0x0823'i32),
  (0x0825'i32, 0x0827'i32),
  (0x0829'i32, 0x082d'i32),
  (0x0859'i32, 0x085b'i32),
  (0x0897'i32, 0x089f'i32),
  (0x08ca'i32, 0x08e1'i32),
  (0x08e3'i32, 0x0902'i32),
  (0x093a'i32, 0x093a'i32),
  (0x093c'i32, 0x093c'i32),
  (0x0941'i32, 0x0948'i32),
  (0x094d'i32, 0x094d'i32),
  (0x0951'i32, 0x0957'i32),
  (0x0962'i32, 0x0963'i32),
  (0x0981'i32, 0x0981'i32),
  (0x09bc'i32, 0x09bc'i32),
  (0x09c1'i32, 0x09c4'i32),
  (0x09cd'i32, 0x09cd'i32),
  (0x09e2'i32, 0x09e3'i32),
  (0x09fe'i32, 0x09fe'i32),
  (0x0a01'i32, 0x0a02'i32),
  (0x0a3c'i32, 0x0a3c'i32),
  (0x0a41'i32, 0x0a42'i32),
  (0x0a47'i32, 0x0a48'i32),
  (0x0a4b'i32, 0x0a4d'i32),
  (0x0a51'i32, 0x0a51'i32),
  (0x0a70'i32, 0x0a71'i32),
  (0x0a75'i32, 0x0a75'i32),
  (0x0a81'i32, 0x0a82'i32),
  (0x0abc'i32, 0x0abc'i32),
  (0x0ac1'i32, 0x0ac5'i32),
  (0x0ac7'i32, 0x0ac8'i32),
  (0x0acd'i32, 0x0acd'i32),
  (0x0ae2'i32, 0x0ae3'i32),
  (0x0afa'i32, 0x0aff'i32),
  (0x0b01'i32, 0x0b01'i32),
  (0x0b3c'i32, 0x0b3c'i32),
  (0x0b3f'i32, 0x0b3f'i32),
  (0x0b41'i32, 0x0b44'i32),
  (0x0b4d'i32, 0x0b4d'i32),
  (0x0b55'i32, 0x0b56'i32),
  (0x0b62'i32, 0x0b63'i32),
  (0x0b82'i32, 0x0b82'i32),
  (0x0bc0'i32, 0x0bc0'i32),
  (0x0bcd'i32, 0x0bcd'i32),
  (0x0c00'i32, 0x0c00'i32),
  (0x0c04'i32, 0x0c04'i32),
  (0x0c3c'i32, 0x0c3c'i32),
  (0x0c3e'i32, 0x0c40'i32),
  (0x0c46'i32, 0x0c48'i32),
  (0x0c4a'i32, 0x0c4d'i32),
  (0x0c55'i32, 0x0c56'i32),
  (0x0c62'i32, 0x0c63'i32),
  (0x0c81'i32, 0x0c81'i32),
  (0x0cbc'i32, 0x0cbc'i32),
  (0x0cbf'i32, 0x0cbf'i32),
  (0x0cc6'i32, 0x0cc6'i32),
  (0x0ccc'i32, 0x0ccd'i32),
  (0x0ce2'i32, 0x0ce3'i32),
  (0x0d00'i32, 0x0d01'i32),
  (0x0d3b'i32, 0x0d3c'i32),
  (0x0d41'i32, 0x0d44'i32),
  (0x0d4d'i32, 0x0d4d'i32),
  (0x0d62'i32, 0x0d63'i32),
  (0x0d81'i32, 0x0d81'i32),
  (0x0dca'i32, 0x0dca'i32),
  (0x0dd2'i32, 0x0dd4'i32),
  (0x0dd6'i32, 0x0dd6'i32),
  (0x0e31'i32, 0x0e31'i32),
  (0x0e34'i32, 0x0e3a'i32),
  (0x0e47'i32, 0x0e4e'i32),
  (0x0eb1'i32, 0x0eb1'i32),
  (0x0eb4'i32, 0x0ebc'i32),
  (0x0ec8'i32, 0x0ece'i32),
  (0x0f18'i32, 0x0f19'i32),
  (0x0f35'i32, 0x0f35'i32),
  (0x0f37'i32, 0x0f37'i32),
  (0x0f39'i32, 0x0f39'i32),
  (0x0f71'i32, 0x0f7e'i32),
  (0x0f80'i32, 0x0f84'i32),
  (0x0f86'i32, 0x0f87'i32),
  (0x0f8d'i32, 0x0f97'i32),
  (0x0f99'i32, 0x0fbc'i32),
  (0x0fc6'i32, 0x0fc6'i32),
  (0x102d'i32, 0x1030'i32),
  (0x1032'i32, 0x1037'i32),
  (0x1039'i32, 0x103a'i32),
  (0x103d'i32, 0x103e'i32),
  (0x1058'i32, 0x1059'i32),
  (0x105e'i32, 0x1060'i32),
  (0x1071'i32, 0x1074'i32),
  (0x1082'i32, 0x1082'i32),
  (0x1085'i32, 0x1086'i32),
  (0x108d'i32, 0x108d'i32),
  (0x109d'i32, 0x109d'i32),
  (0x135d'i32, 0x135f'i32),
  (0x1712'i32, 0x1714'i32),
  (0x1732'i32, 0x1733'i32),
  (0x1752'i32, 0x1753'i32),
  (0x1772'i32, 0x1773'i32),
  (0x17b4'i32, 0x17b5'i32),
  (0x17b7'i32, 0x17bd'i32),
  (0x17c6'i32, 0x17c6'i32),
  (0x17c9'i32, 0x17d3'i32),
  (0x17dd'i32, 0x17dd'i32),
  (0x180b'i32, 0x180d'i32),
  (0x180f'i32, 0x180f'i32),
  (0x1885'i32, 0x1886'i32),
  (0x18a9'i32, 0x18a9'i32),
  (0x1920'i32, 0x1922'i32),
  (0x1927'i32, 0x1928'i32),
  (0x1932'i32, 0x1932'i32),
  (0x1939'i32, 0x193b'i32),
  (0x1a17'i32, 0x1a18'i32),
  (0x1a1b'i32, 0x1a1b'i32),
  (0x1a56'i32, 0x1a56'i32),
  (0x1a58'i32, 0x1a5e'i32),
  (0x1a60'i32, 0x1a60'i32),
  (0x1a62'i32, 0x1a62'i32),
  (0x1a65'i32, 0x1a6c'i32),
  (0x1a73'i32, 0x1a7c'i32),
  (0x1a7f'i32, 0x1a7f'i32),
  (0x1ab0'i32, 0x1ace'i32),
  (0x1b00'i32, 0x1b03'i32),
  (0x1b34'i32, 0x1b34'i32),
  (0x1b36'i32, 0x1b3a'i32),
  (0x1b3c'i32, 0x1b3c'i32),
  (0x1b42'i32, 0x1b42'i32),
  (0x1b6b'i32, 0x1b73'i32),
  (0x1b80'i32, 0x1b81'i32),
  (0x1ba2'i32, 0x1ba5'i32),
  (0x1ba8'i32, 0x1ba9'i32),
  (0x1bab'i32, 0x1bad'i32),
  (0x1be6'i32, 0x1be6'i32),
  (0x1be8'i32, 0x1be9'i32),
  (0x1bed'i32, 0x1bed'i32),
  (0x1bef'i32, 0x1bf1'i32),
  (0x1c2c'i32, 0x1c33'i32),
  (0x1c36'i32, 0x1c37'i32),
  (0x1cd0'i32, 0x1cd2'i32),
  (0x1cd4'i32, 0x1ce0'i32),
  (0x1ce2'i32, 0x1ce8'i32),
  (0x1ced'i32, 0x1ced'i32),
  (0x1cf4'i32, 0x1cf4'i32),
  (0x1cf8'i32, 0x1cf9'i32),
  (0x1dc0'i32, 0x1dff'i32),
  (0x20d0'i32, 0x20f0'i32),
  (0x2cef'i32, 0x2cf1'i32),
  (0x2d7f'i32, 0x2d7f'i32),
  (0x2de0'i32, 0x2dff'i32),
  (0x302a'i32, 0x302d'i32),
  (0x3099'i32, 0x309a'i32),
  (0xa66f'i32, 0xa672'i32),
  (0xa674'i32, 0xa67d'i32),
  (0xa69e'i32, 0xa69f'i32),
  (0xa6f0'i32, 0xa6f1'i32),
  (0xa802'i32, 0xa802'i32),
  (0xa806'i32, 0xa806'i32),
  (0xa80b'i32, 0xa80b'i32),
  (0xa825'i32, 0xa826'i32),
  (0xa82c'i32, 0xa82c'i32),
  (0xa8c4'i32, 0xa8c5'i32),
  (0xa8e0'i32, 0xa8f1'i32),
  (0xa8ff'i32, 0xa8ff'i32),
  (0xa926'i32, 0xa92d'i32),
  (0xa947'i32, 0xa951'i32),
  (0xa980'i32, 0xa982'i32),
  (0xa9b3'i32, 0xa9b3'i32),
  (0xa9b6'i32, 0xa9b9'i32),
  (0xa9bc'i32, 0xa9bd'i32),
  (0xa9e5'i32, 0xa9e5'i32),
  (0xaa29'i32, 0xaa2e'i32),
  (0xaa31'i32, 0xaa32'i32),
  (0xaa35'i32, 0xaa36'i32),
  (0xaa43'i32, 0xaa43'i32),
  (0xaa4c'i32, 0xaa4c'i32),
  (0xaa7c'i32, 0xaa7c'i32),
  (0xaab0'i32, 0xaab0'i32),
  (0xaab2'i32, 0xaab4'i32),
  (0xaab7'i32, 0xaab8'i32),
  (0xaabe'i32, 0xaabf'i32),
  (0xaac1'i32, 0xaac1'i32),
  (0xaaec'i32, 0xaaed'i32),
  (0xaaf6'i32, 0xaaf6'i32),
  (0xabe5'i32, 0xabe5'i32),
  (0xabe8'i32, 0xabe8'i32),
  (0xabed'i32, 0xabed'i32),
  (0xfb1e'i32, 0xfb1e'i32),
  (0xfe00'i32, 0xfe0f'i32),
  (0xfe20'i32, 0xfe2f'i32),
  (0x101fd'i32, 0x101fd'i32),
  (0x102e0'i32, 0x102e0'i32),
  (0x10376'i32, 0x1037a'i32),
  (0x10a01'i32, 0x10a03'i32),
  (0x10a05'i32, 0x10a06'i32),
  (0x10a0c'i32, 0x10a0f'i32),
  (0x10a38'i32, 0x10a3a'i32),
  (0x10a3f'i32, 0x10a3f'i32),
  (0x10ae5'i32, 0x10ae6'i32),
  (0x10d24'i32, 0x10d27'i32),
  (0x10d69'i32, 0x10d6d'i32),
  (0x10eab'i32, 0x10eac'i32),
  (0x10efc'i32, 0x10eff'i32),
  (0x10f46'i32, 0x10f50'i32),
  (0x10f82'i32, 0x10f85'i32),
  (0x11001'i32, 0x11001'i32),
  (0x11038'i32, 0x11046'i32),
  (0x11070'i32, 0x11070'i32),
  (0x11073'i32, 0x11074'i32),
  (0x1107f'i32, 0x11081'i32),
  (0x110b3'i32, 0x110b6'i32),
  (0x110b9'i32, 0x110ba'i32),
  (0x110c2'i32, 0x110c2'i32),
  (0x11100'i32, 0x11102'i32),
  (0x11127'i32, 0x1112b'i32),
  (0x1112d'i32, 0x11134'i32),
  (0x11173'i32, 0x11173'i32),
  (0x11180'i32, 0x11181'i32),
  (0x111b6'i32, 0x111be'i32),
  (0x111c9'i32, 0x111cc'i32),
  (0x111cf'i32, 0x111cf'i32),
  (0x1122f'i32, 0x11231'i32),
  (0x11234'i32, 0x11234'i32),
  (0x11236'i32, 0x11237'i32),
  (0x1123e'i32, 0x1123e'i32),
  (0x11241'i32, 0x11241'i32),
  (0x112df'i32, 0x112df'i32),
  (0x112e3'i32, 0x112ea'i32),
  (0x11300'i32, 0x11301'i32),
  (0x1133b'i32, 0x1133c'i32),
  (0x11340'i32, 0x11340'i32),
  (0x11366'i32, 0x1136c'i32),
  (0x11370'i32, 0x11374'i32),
  (0x113bb'i32, 0x113c0'i32),
  (0x113ce'i32, 0x113ce'i32),
  (0x113d0'i32, 0x113d0'i32),
  (0x113d2'i32, 0x113d2'i32),
  (0x113e1'i32, 0x113e2'i32),
  (0x11438'i32, 0x1143f'i32),
  (0x11442'i32, 0x11444'i32),
  (0x11446'i32, 0x11446'i32),
  (0x1145e'i32, 0x1145e'i32),
  (0x114b3'i32, 0x114b8'i32),
  (0x114ba'i32, 0x114ba'i32),
  (0x114bf'i32, 0x114c0'i32),
  (0x114c2'i32, 0x114c3'i32),
  (0x115b2'i32, 0x115b5'i32),
  (0x115bc'i32, 0x115bd'i32),
  (0x115bf'i32, 0x115c0'i32),
  (0x115dc'i32, 0x115dd'i32),
  (0x11633'i32, 0x1163a'i32),
  (0x1163d'i32, 0x1163d'i32),
  (0x1163f'i32, 0x11640'i32),
  (0x116ab'i32, 0x116ab'i32),
  (0x116ad'i32, 0x116ad'i32),
  (0x116b0'i32, 0x116b5'i32),
  (0x116b7'i32, 0x116b7'i32),
  (0x1171d'i32, 0x1171d'i32),
  (0x1171f'i32, 0x1171f'i32),
  (0x11722'i32, 0x11725'i32),
  (0x11727'i32, 0x1172b'i32),
  (0x1182f'i32, 0x11837'i32),
  (0x11839'i32, 0x1183a'i32),
  (0x1193b'i32, 0x1193c'i32),
  (0x1193e'i32, 0x1193e'i32),
  (0x11943'i32, 0x11943'i32),
  (0x119d4'i32, 0x119d7'i32),
  (0x119da'i32, 0x119db'i32),
  (0x119e0'i32, 0x119e0'i32),
  (0x11a01'i32, 0x11a0a'i32),
  (0x11a33'i32, 0x11a38'i32),
  (0x11a3b'i32, 0x11a3e'i32),
  (0x11a47'i32, 0x11a47'i32),
  (0x11a51'i32, 0x11a56'i32),
  (0x11a59'i32, 0x11a5b'i32),
  (0x11a8a'i32, 0x11a96'i32),
  (0x11a98'i32, 0x11a99'i32),
  (0x11c30'i32, 0x11c36'i32),
  (0x11c38'i32, 0x11c3d'i32),
  (0x11c3f'i32, 0x11c3f'i32),
  (0x11c92'i32, 0x11ca7'i32),
  (0x11caa'i32, 0x11cb0'i32),
  (0x11cb2'i32, 0x11cb3'i32),
  (0x11cb5'i32, 0x11cb6'i32),
  (0x11d31'i32, 0x11d36'i32),
  (0x11d3a'i32, 0x11d3a'i32),
  (0x11d3c'i32, 0x11d3d'i32),
  (0x11d3f'i32, 0x11d45'i32),
  (0x11d47'i32, 0x11d47'i32),
  (0x11d90'i32, 0x11d91'i32),
  (0x11d95'i32, 0x11d95'i32),
  (0x11d97'i32, 0x11d97'i32),
  (0x11ef3'i32, 0x11ef4'i32),
  (0x11f00'i32, 0x11f01'i32),
  (0x11f36'i32, 0x11f3a'i32),
  (0x11f40'i32, 0x11f40'i32),
  (0x11f42'i32, 0x11f42'i32),
  (0x11f5a'i32, 0x11f5a'i32),
  (0x13440'i32, 0x13440'i32),
  (0x13447'i32, 0x13455'i32),
  (0x1611e'i32, 0x16129'i32),
  (0x1612d'i32, 0x1612f'i32),
  (0x16af0'i32, 0x16af4'i32),
  (0x16b30'i32, 0x16b36'i32),
  (0x16f4f'i32, 0x16f4f'i32),
  (0x16f8f'i32, 0x16f92'i32),
  (0x16fe4'i32, 0x16fe4'i32),
  (0x1bc9d'i32, 0x1bc9e'i32),
  (0x1cf00'i32, 0x1cf2d'i32),
  (0x1cf30'i32, 0x1cf46'i32),
  (0x1d167'i32, 0x1d169'i32),
  (0x1d17b'i32, 0x1d182'i32),
  (0x1d185'i32, 0x1d18b'i32),
  (0x1d1aa'i32, 0x1d1ad'i32),
  (0x1d242'i32, 0x1d244'i32),
  (0x1da00'i32, 0x1da36'i32),
  (0x1da3b'i32, 0x1da6c'i32),
  (0x1da75'i32, 0x1da75'i32),
  (0x1da84'i32, 0x1da84'i32),
  (0x1da9b'i32, 0x1da9f'i32),
  (0x1daa1'i32, 0x1daaf'i32),
  (0x1e000'i32, 0x1e006'i32),
  (0x1e008'i32, 0x1e018'i32),
  (0x1e01b'i32, 0x1e021'i32),
  (0x1e023'i32, 0x1e024'i32),
  (0x1e026'i32, 0x1e02a'i32),
  (0x1e08f'i32, 0x1e08f'i32),
  (0x1e130'i32, 0x1e136'i32),
  (0x1e2ae'i32, 0x1e2ae'i32),
  (0x1e2ec'i32, 0x1e2ef'i32),
  (0x1e4ec'i32, 0x1e4ef'i32),
  (0x1e5ee'i32, 0x1e5ef'i32),
  (0x1e8d0'i32, 0x1e8d6'i32),
  (0x1e944'i32, 0x1e94a'i32),
  (0xe0100'i32, 0xe01ef'i32),
]

proc latin1Class(c: int): int =
  ## Vim's class below 0x100, by its default 'iskeyword' (`@,48-57,_,192-255`).
  ## A NUL in the text is punctuation, as Vim keeps it as a line feed.
  case c
  of 0x09, 0x20, 0xa0:
    0
  of '0'.ord .. '9'.ord,
      'A'.ord .. 'Z'.ord,
      '_'.ord,
      'a'.ord .. 'z'.ord,
      0xb5, # µ, the one letter of 0x80..0xbf with a case
      0xc0 .. 0xff:
    2
  else:
    1

proc rangeIndex[T](table: openArray[T], c: int32): int =
  ## The index of the range of the sorted `table` that holds `c`, or -1.
  var
    lo = 0
    hi = table.len - 1
  while lo <= hi:
    let mid = (lo + hi) div 2
    if table[mid][1] < c:
      lo = mid + 1
    elif table[mid][0] > c:
      hi = mid - 1
    else:
      return mid
  -1

proc utfClass*(r: Rune): int =
  ## Vim's utf_class(): 0 for a blank, 1 for punctuation and 2 or more for a
  ## class of word characters (3 for emoji, 0x4e00 for CJK ideographs,
  ## 0x3040 for Hiragana...). An undecodable byte is classed as the byte, as
  ## Vim reads it.
  if r.isInvalidByteRune:
    return latin1Class(r.invalidByteValue.int)
  let c = r.int32
  if c < 0x100:
    return latin1Class(c)
  if EmojiAll.rangeIndex(c) >= 0:
    return 3
  let i = UtfClasses.rangeIndex(c)
  if i >= 0:
    UtfClasses[i][2].int
  else:
    2 # Most other characters are word characters

proc mbClass*(r: Rune): int =
  ## Vim's mb_get_class(): utf_class(), but an undecodable byte that Vim reads
  ## alone goes by 'iskeyword', so 0xa0 is no blank there.
  if r.isInvalidByteRune and r.invalidByteValue == 0xa0:
    1
  else:
    utfClass(r)

proc isComposing*(r: Rune): bool =
  ## Vim's utf_iscomposing(): a character drawn over the one before it, which
  ## Vim takes as part of that one.
  r.int32 >= 0x300 and Combining.rangeIndex(r.int32) >= 0

proc continuesChar*(prev, r: Rune): bool =
  ## Whether `r` after `prev` is part of the same character: a composing
  ## character, unless after an undecodable byte, as in Vim's utfc_ptr2len().
  r.isComposing and not prev.isInvalidByteRune

proc baseColumn*(runes: openArray[Rune], column: int): int =
  ## The column of the character the one at `column` is part of: a composing
  ## character's is the one before it. One that starts the line stands alone.
  result = column
  while result > 0 and continuesChar(runes[result - 1], runes[result]):
    dec result

proc nextCharColumn*(runes: openArray[Rune], column: int): int =
  ## The column of the character after the one at `column`, past the composing
  ## characters that are part of it.
  result = column + 1
  while result < runes.len and continuesChar(runes[result - 1], runes[result]):
    inc result

proc baseCharStart*(text: string, bytePos: int): tuple[byte, back: int] =
  ## `baseColumn` on the bytes of `text`: the start of the character the one
  ## at `bytePos` is part of, and how many characters back it is.
  result = (bytePos, 0)
  if bytePos >= text.len:
    return
  var r = text.charAtByte(bytePos)[0]
  while result.byte > 0:
    let
      prev = text.prevCharStart(result.byte)
      before = text.charAtByte(prev)[0]
    if not continuesChar(before, r):
      break
    result = (prev, result.back + 1)
    r = before

proc nextCharStart*(text: string, bytePos: int): tuple[byte, ahead: int] =
  ## `nextCharColumn` on the bytes of `text`: the start of the character after
  ## the one at `bytePos` and its composing characters, and how many
  ## characters ahead it is.
  if bytePos >= text.len:
    return (bytePos, 1)
  var (prev, size) = text.charAtByte(bytePos)
  result = (bytePos + size, 1)
  while result.byte < text.len:
    let (r, n) = text.charAtByte(result.byte)
    if not continuesChar(prev, r):
      break
    prev = r
    result = (result.byte + n, result.ahead + 1)

proc nextCharColumn*(text: string, column: int): int =
  ## `nextCharColumn` on `text` without decoding all of it: the walk costs the
  ## characters up to `column`.
  let b = text.charToBytePos(column)
  column + text.nextCharStart(b).ahead

proc isVimWhite*(r: Rune): bool =
  ## Vim's VIM_ISWHITE: a space or a tab only.
  r == Rune(' ') or r == Rune('\t')

proc isVimSpace*(r: Rune): bool =
  ## Vim's vim_isspace(): a space or a character from tab to carriage return.
  ## A NUL in the text is one, as Vim keeps it as a line feed.
  r == Rune(' ') or r.int == 0 or (r.int >= 0x09 and r.int <= 0x0d)
