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

## Matching paren/bracket/brace navigation (used by `%` and paren-highlight).

import std/options

import ../[primitives, unicode_utils]
import ./core

const
  openBrackets = ['(', '[', '{', '<']
  closeBrackets = [')', ']', '}', '>']
  insertBrackets = {'(', ')', '[', ']', '{', '}'}
    ## Vim's default 'matchpairs': in Insert, `<` and `>` are mostly operators.

proc scanForward*(
    line: string, fromByte: int, openChar, closeChar: char, depth: var int
): int =
  ## The byte in `line` at or after `fromByte` where `depth` drops to zero, or
  ## -1 when the line ends first.
  for i in fromByte ..< line.len:
    if line[i] == openChar:
      depth.inc
    elif line[i] == closeChar:
      depth.dec
      if depth == 0:
        return i
  -1

proc scanBackward*(
    line: string, fromByte: int, openChar, closeChar: char, depth: var int
): int =
  ## The byte in `line` at or before `fromByte` where `depth` drops to zero,
  ## or -1 when the line starts first.
  var i = min(fromByte, line.high)
  while i >= 0:
    if line[i] == closeChar:
      depth.inc
    elif line[i] == openChar:
      depth.dec
      if depth == 0:
        return i
    i.dec
  -1

type ParenPair* = object ## A bracket and the one it pairs with.
  origin*: BufferPosition
  match*: BufferPosition

proc findParenOrigin(
    cursor: BufferPosition, cursorLine: string, lookBefore: bool
): Option[tuple[byte: int, pos: BufferPosition]] =
  ## The bracket under the cursor, else with `lookBefore` the one just before
  ## it, as Vim's matchparen does in Insert and Replace. With `lookBefore`
  ## only `insertBrackets` count.
  template isBracket(c: char): bool =
    if lookBefore:
      c in insertBrackets
    else:
      c in openBrackets or c in closeBrackets

  let cursorByte = cursorLine.charToBytePos(cursor.column)
  if cursorByte < cursorLine.len and cursorLine[cursorByte].isBracket:
    return some((cursorByte, cursor))
  if not lookBefore or cursorByte == 0:
    return
  # An ASCII byte is a character of its own, so the byte before is the
  # character before when it is a bracket.
  let before = cursorByte - 1
  if not cursorLine[before].isBracket:
    return
  let column =
    if cursorByte < cursorLine.len:
      cursor.column - 1
    else:
      # A column past the line end maps to its end too.
      cursorLine.byteToCharPos(before)
  some((before, BufferPosition(line: cursor.line, column: column)))

proc findMatchingParenPair*(
    b: TextBuffer,
    cursor: BufferPosition,
    cursorLine: string,
    lookBefore = false,
    maxScanLines = 2000,
): Option[ParenPair] =
  ## Find the bracket under the cursor (or, with `lookBefore`, just before it,
  ## and then only `()[]{}`) and its matching bracket/paren/brace. Searches across multiple lines.
  ## Returns none if there is no such bracket or no matching bracket is found
  ## within `maxScanLines` lines of the cursor.
  ## The line limit keeps this bounded for paren-highlight callers running on
  ## every frame against huge files (e.g. 40k-line JSON wrapped in a root
  ## object); matches further than the viewport cannot be seen anyway.
  ##
  ## `cursorLine` is the text of the cursor's line, which a per-frame caller
  ## reads once and shares, so a line of megabytes is not copied again here.
  ##
  ## Brackets are ASCII and an ASCII byte is always a character of its own, so
  ## the lines are scanned as bytes and only a hit is turned into a column.

  if cursor.line < 0 or cursor.line >= b.len or cursor.column < 0:
    return none(ParenPair)

  let found = findParenOrigin(cursor, cursorLine, lookBefore)
  if found.isNone:
    return none(ParenPair)
  let
    (originByte, origin) = found.get
    charAtOrigin = cursorLine[originByte]

  var openChar, closeChar: char
  var searchForward = false
  if charAtOrigin in openBrackets:
    openChar = charAtOrigin
    closeChar = closeBrackets[openBrackets.find(charAtOrigin)]
    searchForward = true
  else:
    closeChar = charAtOrigin
    openChar = openBrackets[closeBrackets.find(charAtOrigin)]

  template pair(index: int, text: string, hit: int): Option[ParenPair] =
    some(
      ParenPair(
        origin: origin,
        match: BufferPosition(line: index, column: text.byteToCharPos(hit)),
      )
    )

  var depth = 1
  if searchForward:
    let hit = cursorLine.scanForward(originByte + 1, openChar, closeChar, depth)
    if hit >= 0:
      return pair(cursor.line, cursorLine, hit)
    for lineIndex in cursor.line + 1 .. min(b.len - 1, cursor.line + maxScanLines):
      let line = b.getLine(lineIndex)
      let hit = line.scanForward(0, openChar, closeChar, depth)
      if hit >= 0:
        return pair(lineIndex, line, hit)
  else:
    let hit = cursorLine.scanBackward(originByte - 1, openChar, closeChar, depth)
    if hit >= 0:
      return pair(cursor.line, cursorLine, hit)
    for lineIndex in countdown(cursor.line - 1, max(0, cursor.line - maxScanLines)):
      let line = b.getLine(lineIndex)
      let hit = line.scanBackward(line.high, openChar, closeChar, depth)
      if hit >= 0:
        return pair(lineIndex, line, hit)

  return none(ParenPair)

proc findMatchingParenPosition*(
    b: TextBuffer, cursor: BufferPosition, cursorLine: string, maxScanLines = 2000
): Option[BufferPosition] =
  ## The bracket matching the one under the cursor (see `findMatchingParenPair`).
  let pair = b.findMatchingParenPair(cursor, cursorLine, maxScanLines = maxScanLines)
  if pair.isSome:
    return some(pair.get.match)

proc findMatchingParenPosition*(
    b: TextBuffer, cursor: BufferPosition, maxScanLines = 2000
): Option[BufferPosition] =
  ## `findMatchingParenPosition` reading the cursor's line from `b`.
  if cursor.line < 0 or cursor.line >= b.len:
    return none(BufferPosition)
  b.findMatchingParenPosition(cursor, b.getLine(cursor.line), maxScanLines)
