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

## Reading the syntax of a regex as nim-regex reads it.

import std/[options, strutils]
from std/unicode import Rune, add, `==`

import pkg/regex
import pkg/regex/[parser, types, common]

import char_case, char_class, unicode_utils

proc toRegex*(
    pattern: string, flags: RegexFlags = {}
): Regex2 {.raises: [RegexError].} =
  ## `pattern` compiled. The regex raises a defect for some patterns it cannot
  ## read, as `a(*b)` and `a{5,2}`: those are a `RegexError` here like any other.
  try:
    re2(pattern, flags)
  except IndexDefect, AssertionDefect:
    raise newException(RegexError, "Invalid quantifier or character")

proc skipClass*(s: string, start: int): int =
  ## The index of the `]` closing the `[...]` class whose items start at
  ## `start`, `s.len` without one, as the regex reads it: a `]` first is an
  ## item, a backslash escapes the char after it and `[:name:]` is one item.
  var i = start
  if i < s.len and s[i] == '^':
    i.inc
  if i < s.len and s[i] == ']':
    i.inc
  while i < s.len and s[i] != ']':
    if s[i] == '\\':
      i += 2
    elif s.continuesWith("[:", i):
      let colon = s.find(':', i + 2)
      i =
        if colon >= 0 and s.continuesWith(":]", colon):
          colon + 2
        else:
          i + 1
    else:
      i.inc
  min(i, s.len)

proc skipPattern*(s: string, start: int): int =
  ## The index of the `/` ending the pattern (of :s or a `+/pat` argument) that
  ## starts at `start`, `s.len` without one. As Vim's skip_regexp, neither a
  ## `/` after a backslash nor one in a `[...]` class ends it, and a class left
  ## open runs to the end.
  var i = start
  while i < s.len and s[i] != '/':
    if s[i] == '\\':
      i += 2
    elif s[i] == '[':
      i = s.skipClass(i + 1) + 1
    else:
      i.inc
  min(i, s.len)

type PatternItem = object ## A piece of a pattern as the regex reads it.
  case isByte: bool
  of true:
    byte: char ## Not UTF-8, which the regex refuses: it stands for itself
  of false:
    node: Node

proc readPattern(pattern: string): Option[seq[PatternItem]] =
  ## `pattern` as the regex parses it. A byte that is not UTF-8 stands for
  ## itself, after a backslash too, and the pieces between such bytes are
  ## parsed each on its own. None when a piece does not parse, or when such a
  ## byte comes after a `(?x)`, as a comment may run over it.
  var
    items: seq[PatternItem]
    verbose = false
    start = 0
    i = 0
  while i <= pattern.len:
    let size = pattern.runeSizeAt(i)
    if i < pattern.len and not (size == 1 and pattern[i].uint8 >= 0x80'u8):
      i += size
      continue
    var piece = pattern[start ..< i]
    if i < pattern.len:
      var backslashes = 0
      while backslashes < piece.len and piece[piece.high - backslashes] == '\\':
        backslashes.inc
      if backslashes mod 2 == 1:
        piece.setLen(piece.len - 1)
    if piece.len > 0:
      let exp =
        try:
          parse(piece)
        except RegexError:
          return
      for n in exp.s:
        if n.kind == reFlags:
          for f in n.flags:
            if f == flagVerbose:
              verbose = true
            elif f == flagNotVerbose:
              verbose = false
        items.add PatternItem(isByte: false, node: n)
    if i < pattern.len:
      if verbose:
        return
      items.add PatternItem(isByte: true, byte: pattern[i])
    i.inc
    start = i
  some(items)

proc hasUpperLiteral*(pattern: string): bool =
  ## Whether regex `pattern` has an upper case letter it matches as it is, by
  ## its parse: a literal, a class item or a class range end (`[!-~]` has
  ## none). An escape that parses to a letter counts (`\Q`, `\x41`); one that
  ## parses to a class or a property (`\S`, `\p{Lu}`) does not, nor do group
  ## flags and names, `(?x)` comments or bytes that are not UTF-8. False when
  ## `pattern` does not parse, as then it matches nothing.
  let items = pattern.readPattern
  if items.isNone:
    return false
  for item in items.get:
    if item.isByte:
      continue
    let n = item.node
    case n.kind
    of reChar:
      if n.cp.utfIsUpper:
        return true
    of reInSet, reNotSet:
      for r in n.cps:
        if r.utfIsUpper:
          return true
      for range in n.ranges:
        if range.a.utfIsUpper or range.b.utfIsUpper:
          return true
    else:
      discard
  false

proc turnsOnVerbose*(pattern: string): bool =
  ## Whether regex `pattern` turns on verbose mode, as `(?x)` or `(?x:...)`,
  ## anywhere. False when it does not parse.
  let items = pattern.readPattern
  if items.isSome:
    for item in items.get:
      if not item.isByte and item.node.kind in {reFlags, reGroupStart} and
          flagVerbose in item.node.flags:
        return true
  false

type PlainText* = object ## What a regex that is plain text matches.
  text*: string ## Unescaped
  caseless*: Option[bool] ## As a leading `(?i)` or `(?-i)` sets it

proc plainText*(pattern: string): Option[PlainText] =
  ## What `pattern` matches when the regex parses it to characters only, as
  ## the regex itself reads it, after group flags only at the start. Of the
  ## flags only `i` changes what plain text matches, but `u` is not taken. A
  ## byte that is not UTF-8 stands for itself.
  let items = pattern.readPattern
  if items.isNone:
    return
  var p = PlainText()
  for item in items.get:
    if item.isByte:
      p.text.add item.byte
      continue
    let n = item.node
    case n.kind
    of reChar:
      p.text.add n.cp
    of reFlags:
      if p.text.len > 0:
        return
      for f in n.flags:
        case f
        of flagCaseInsensitive:
          p.caseless = some(true)
        of flagNotCaseInsensitive:
          p.caseless = some(false)
        of flagUnicode, flagNotUnicode:
          return
        else:
          discard
    else:
      return
  if p.text.len > 0:
    result = some(p)

proc requiredText*(pattern: string): string =
  ## The longest text every match of `pattern`, a regex that compiles, has in
  ## it as it is, when case counts: characters in a row outside any group,
  ## alternation and quantifier. Empty when there is none, or when `pattern`
  ## sets flags other than for one group, as `(?i)` and not `(?i:foo)`. U+FFFD
  ## is left out, as it also stands for a byte that is not UTF-8.
  let items = pattern.readPattern
  if items.isNone:
    return
  var
    run, longest: string
    lastLen = 0 # Bytes of the last character of `run`
    depth = 0

  template endRun() =
    if run.len > longest.len:
      longest = run
    run.setLen 0
    lastLen = 0

  for item in items.get:
    if item.isByte:
      endRun()
      continue
    let n = item.node
    case n.kind
    of reFlags:
      return
    of reGroupStart, reLookahead, reLookbehind, reNotLookahead, reNotLookbehind:
      endRun()
      depth.inc
    of reGroupEnd:
      depth.dec
    else:
      if depth > 0:
        continue
      if n.kind == reOr:
        return
      if n.kind == reChar and n.cp != Rune(0xFFFD):
        let before = run.len
        run.add n.cp
        lastLen = run.len - before
        continue
      if n.kind in {reZeroOrMore, reZeroOrOne, reRepRange}:
        run.setLen(run.len - lastLen)
      endRun()
  endRun()
  longest

type VimBounds* = object
  ## Where a pattern has Vim's `\<` and `\>`, which the regex reads as `<`
  ## and `>`.
  afterFlags*: int ## Where the group flags at its start, as `(?i)`, end
  at*: seq[int] ## The byte each `\<` and `\>` starts at

proc vimBounds*(pattern: string): VimBounds =
  ## The `\<` and `\>` of `pattern` out of a `[...]` class. A `(?x)` comment
  ## is not looked for: a pattern that turns on verbose mode takes no bound.
  var i = 0
  while pattern.continuesWith("(?", i):
    var j = i + 2
    while j < pattern.len and pattern[j] in {'a' .. 'z', 'A' .. 'Z', '-'}:
      j.inc
    if j >= pattern.len or pattern[j] != ')':
      break
    i = j + 1
  result.afterFlags = i
  while i < pattern.len:
    case pattern[i]
    of '\\':
      if i + 1 < pattern.len and pattern[i + 1] in {'<', '>'}:
        result.at.add i
      i += 2
    of '[':
      i = pattern.skipClass(i + 1) + 1
    else:
      i.inc

const RegexSpecial =
  {'\\', '.', '^', '$', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|'}

proc literalRegex*(text: string, bounded: bool): string =
  ## The pattern Vim's * (`bounded`) and g* make of `text`: a regex that is
  ## `text` as it is, special characters escaped, with `\<` before a word
  ## character at its start and `\>` after one at its end when `bounded`
  ## (`->` gets neither). `plainText` reads it back as `text`.
  let runes = text.toCharRunes
  if bounded and runes.len > 0 and mbClass(runes[0]) >= 2:
    result.add "\\<"
  for c in text:
    if c in RegexSpecial:
      result.add '\\'
    result.add c
  if bounded and runes.len > 0 and mbClass(runes[runes.baseColumn(runes.high)]) >= 2:
    result.add "\\>"
