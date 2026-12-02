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

## Word Dictionary for auto-completion
##
## This module provides a CritBitTree-based word dictionary for efficient
## prefix-based word lookup. It collects words from buffers and language
## keywords, tracking usage frequency to prioritize commonly used words.

import std/[algorithm, critbits, sequtils, unicode]

import pkg/unicodedb/properties

import unicode_utils

import
  syntax/[
    tokenizer, syntax_c, syntax_cpp, syntax_csharp, syntax_fish, syntax_go,
    syntax_haskell, syntax_java, syntax_javascript, syntax_lisp, syntax_lua, syntax_nim,
    syntax_python, syntax_rust, syntax_shell, syntax_typescript, syntax_vim, syntax_zsh,
  ]

type WordDictionary* = CritBitTree[int]
  ## Word dictionary using CritBitTree for efficient prefix-based lookup.
  ## The value is the number of times the word has been used in completions,
  ## allowing prioritization of frequently used words.

const
  ## Characters that can appear in words (Unicode categories)
  LetterCharacter = ctgLu + ctgLl + ctgLt + ctgLm + ctgLo + ctgNl
  CombiningCharacter = ctgMn + ctgMc
  DecimalDigitCharacter = ctgNd
  ConnectingCharacter = ctgPc
  FormattingCharacter = ctgCf

  SucceedingCharacter* =
    LetterCharacter + CombiningCharacter + DecimalDigitCharacter + ConnectingCharacter +
    FormattingCharacter

proc contains*(wordDictionary: WordDictionary, word: string): bool {.inline.} =
  ## Returns true if `word` is in the dictionary.
  critbits.contains(wordDictionary, word)

proc add*(d: var WordDictionary, word: string) {.inline.} =
  ## Add a word to the dictionary if it doesn't already exist.
  if not d.contains(word):
    d[word] = 0

proc incUsage*(d: var WordDictionary, word: string) {.inline.} =
  ## Increment the usage count for a word.
  critbits.inc(d, word)

proc collect*(wordDictionary: WordDictionary, prefix: string): seq[string] =
  ## Collect words matching the prefix, sorted by usage count (descending).

  wordDictionary.pairsWithPrefix(prefix).toSeq.sortedByIt(it.val).reversed.mapIt(it.key)

# Language keyword getters

proc getCKeywords(): seq[string] {.compileTime.} =
  for s in cKeywords:
    result.add s

proc getCppKeywords(): seq[string] {.compileTime.} =
  for s in cppKeywords:
    result.add s

proc getCsharpKeywords(): seq[string] {.compileTime.} =
  for s in csharpKeywords:
    result.add s

proc getHaskellKeywords(): seq[string] {.compileTime.} =
  for s in haskellKeywords:
    result.add s

proc getGoKeywords(): seq[string] {.compileTime.} =
  for s in goKeywords:
    result.add s
  for s in goBooleans:
    result.add s
  for s in goBuiltins:
    result.add s
  for s in goSpecialVars:
    result.add s

proc getLispKeywords(): seq[string] {.compileTime.} =
  for s in lispKeywords:
    result.add s

proc getLuaKeywords(): seq[string] {.compileTime.} =
  for s in luaKeywords:
    result.add s
  for s in luaBooleans:
    result.add s
  for s in luaBuiltins:
    result.add s
  for s in luaSpecialVars:
    result.add s

proc getVimKeywords(): seq[string] {.compileTime.} =
  for s in vimCommands:
    # A one-letter command (`:k`, `:t`) has nothing left to complete.
    if s.len > 1:
      result.add s
  for s in vimBuiltins:
    result.add s
  for s in vimBooleans:
    result.add s
  for s in vimSpecialVars:
    result.add s
  for s in vimTypes:
    result.add s
  # Commands share names with builtins: `call`, `map`, `sort`
  result = result.deduplicate

proc getJavaKeywords(): seq[string] {.compileTime.} =
  for s in javaKeywords:
    result.add s
  for s in javaBooleans:
    result.add s
  for s in javaBuiltinTypes:
    result.add s

const
  # Words worth completing that no JS/TS word table holds.
  jsCompletionOnlyWords = ["constructor", "fetch"]

proc getJavaScriptKeywords(): seq[string] {.compileTime.} =
  for s in javaScriptkeywords:
    result.add s
  for s in javaScriptBooleans:
    result.add s
  for s in javaScriptBuiltins:
    result.add s
  for s in javaScriptBuiltinTypes:
    result.add s
  for s in javaScriptSpecialVars:
    result.add s
  for s in jsCompletionOnlyWords:
    result.add s

proc getNimKeywords(): seq[string] {.compileTime.} =
  for s in NimKeywords:
    result.add s
  for s in NimBooleans:
    result.add s
  for s in NimSpecialVars:
    result.add s
  for s in NimPragmas:
    result.add s
  for s in NimBuiltins:
    result.add s
  for s in NimStdLibs:
    result.add s

proc getPythonKeywords(): seq[string] {.compileTime.} =
  for s in pythonKeywords:
    result.add s
  for s in pythonBooleans:
    result.add s

proc getRustKeywords(): seq[string] {.compileTime.} =
  for s in rustKeywords:
    result.add s
  for s in rustBuiltins:
    result.add s

proc getShellKeywords(): seq[string] {.compileTime.} =
  for s in shellKeywords:
    result.add s

proc getZshKeywords(): seq[string] {.compileTime.} =
  for s in zshKeywords:
    result.add s

proc getFishKeywords(): seq[string] {.compileTime.} =
  for s in fishKeywords:
    result.add s

proc getTypeScriptKeywords(): seq[string] {.compileTime.} =
  for s in typescriptKeywords:
    result.add s
  for s in typescriptBooleans:
    result.add s
  for s in typescriptBuiltins:
    result.add s
  for s in typescriptBuiltinTypes:
    result.add s
  for s in typescriptSpecialVars:
    result.add s
  for s in jsCompletionOnlyWords:
    result.add s
  # `global` and `module` are both keywords and special variables.
  result = result.deduplicate

# Pre-computed keyword tables for efficiency
const
  CKeywordList = getCKeywords()
  CppKeywordList = getCppKeywords()
  CsharpKeywordList = getCsharpKeywords()
  GoKeywordList = getGoKeywords()
  HaskellKeywordList = getHaskellKeywords()
  LispKeywordList = getLispKeywords()
  LuaKeywordList = getLuaKeywords()
  VimKeywordList = getVimKeywords()
  JavaKeywordList = getJavaKeywords()
  JavaScriptKeywordList = getJavaScriptKeywords()
  NimKeywordList = getNimKeywords()
  PythonKeywordList = getPythonKeywords()
  RustKeywordList = getRustKeywords()
  ShellKeywordList = getShellKeywords()
  ZshKeywordList = getZshKeywords()
  FishKeywordList = getFishKeywords()
  TypeScriptKeywordList = getTypeScriptKeywords()

proc getLanguageKeywords*(lang: SourceLanguage): seq[string] =
  ## Get the keywords for a specific language.
  ## Returns pre-computed keyword lists for efficiency.
  case lang
  of langC:
    @CKeywordList
  of langCpp:
    @CppKeywordList
  of langCsharp:
    @CsharpKeywordList
  of langGo:
    @GoKeywordList
  of langHaskell:
    @HaskellKeywordList
  of langLisp:
    @LispKeywordList
  of langLua:
    @LuaKeywordList
  of langJava:
    @JavaKeywordList
  of langJavaScript, langJsx:
    @JavaScriptKeywordList
  of langPython:
    @PythonKeywordList
  of langNim:
    @NimKeywordList
  of langRust:
    @RustKeywordList
  of langBash:
    @ShellKeywordList
  of langZsh:
    @ZshKeywordList
  of langFish:
    @FishKeywordList
  of langTypeScript, langTsx:
    @TypeScriptKeywordList
  of langVim:
    @VimKeywordList
  else:
    @[]

iterator enumerateWords*(text: string): string =
  ## Enumerate words from text.
  ## Words are sequences of characters that can appear in identifiers.
  ## Single-character words are filtered out.
  var word = ""
  var inWord = false

  for (rune, _) in text.chars:
    let cat = rune.unicodeCategory
    if cat in SucceedingCharacter:
      if not inWord:
        # Start of a new word - must begin with a letter
        if cat in LetterCharacter:
          inWord = true
          word = $rune
      else:
        word.add($rune)
    else:
      if inWord and word.len >= 2:
        yield word
      word = ""
      inWord = false

  # Don't forget the last word
  if inWord and word.len >= 2:
    yield word

proc update*(
    d: var WordDictionary,
    text: string,
    exclude: string = "",
    lang: SourceLanguage = langNone,
) =
  ## Update word dictionary from text.
  ## Optionally excludes a specific word (e.g., the word being typed).
  ## Optionally adds language keywords.
  for word in text.enumerateWords:
    if word != exclude and not d.contains(word):
      d.add(word)

  # Add language keywords
  for word in getLanguageKeywords(lang):
    if word != exclude and not d.contains(word):
      d.add(word)

proc update*(
    d: var WordDictionary,
    buffers: seq[string],
    exclude: string = "",
    lang: SourceLanguage = langNone,
) =
  ## Update word dictionary from multiple buffers.
  var combined = ""
  for b in buffers:
    combined.add(b)
    combined.add(" ")

  d.update(combined, exclude, lang)

proc clear*(d: var WordDictionary) =
  ## Clear all entries from the dictionary.
  d = WordDictionary()

proc len*(d: WordDictionary): int {.inline.} =
  ## Return the number of entries in the dictionary.
  critbits.len(d)
