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

## What a bracket or quote typed in Insert does with `autoCloseParen`, judged
## by the characters on either side of the cursor alone, as mini.pairs does.

import std/[unicode, strutils]

import unicode_utils, char_class
import syntax/tokenizer

type AutoPairAction* = enum
  apNone ## Not a character pairs are made of
  apInsert ## One of them, put in as typed
  apPair ## Put in with its closing character, the cursor between
  apStepOver ## The same character is after the cursor: step over it

proc isPairChar*(typed: string): bool =
  ## Whether `typed` is one of the characters pairs are made of.
  typed.len == 1 and (typed[0].isOpeningParen or typed[0].isClosingParen)

proc isEscaped(line: string, bytePos: int): bool =
  ## Whether an odd number of backslashes runs up to `bytePos`: the last one
  ## escapes what is typed there, while `\\` is a backslash escaped. A
  ## backslash is one byte no other character holds.
  var start = bytePos
  while start > 0 and line[start - 1] == '\\':
    dec start
  (bytePos - start) mod 2 == 1

proc asciiLower(r: Rune): char =
  ## The lowercase of an ASCII character, NUL for any other.
  if r.int < 0x80: r.char.toLowerAscii else: '\0'

proc isPythonStringPrefix(line: string, bytePos: int): bool =
  ## Whether the word that ends at `bytePos` is a whole string prefix of
  ## Python, in either case (`f`, `Rb`), and not a word ending in one (`if`).
  # A prefix is two characters at most, so a longer word stops at three.
  var
    start = bytePos
    chars = 0
  while start > 0 and chars < 3:
    let prev = line.prevCharStart(start)
    if utfClass(line.charAtByte(prev)[0]) < 2:
      break
    start = prev
    inc chars
  let (first, size) =
    if chars > 0:
      line.charAtByte(start)
    else:
      (Rune(0), 0)
  case chars
  of 1:
    first.asciiLower in {'r', 'u', 'f', 't', 'b'}
  of 2:
    # `r` with one of `f`, `t`, `b`, in either order
    {first.asciiLower, line.charAtByte(start + size)[0].asciiLower} in
      [{'r', 'f'}, {'r', 't'}, {'r', 'b'}]
  else:
    false

proc autoPairAction*(
    line: string, column: int, typed: string, language: SourceLanguage
): AutoPairAction =
  ## What typing `typed` at `column` of `line` does. After a backslash it goes
  ## in as typed, so `\"` can be typed in a string, but not after `\\`. A
  ## quote after a word character goes in as typed (`don't`), unless the word
  ## is a string prefix in Python (`f'`).
  if not typed.isPairChar:
    return apNone
  let c = typed[0]
  # Only the characters next to the cursor count, so the line is walked to
  # `column` as bytes rather than decoded whole.
  var
    b = 0
    col = 0
  while col < column and b < line.len:
    b += line.runeSizeAt(b)
    inc col
  let inLine = col >= column
  if inLine and line.isEscaped(b):
    return apInsert
  # A NUL stands for nothing on the left; it is no word character.
  let left =
    if column > 0 and inLine:
      line.charAtByte(line.baseCharStart(line.prevCharStart(b)).byte)[0]
    else:
      Rune(0)
  # The pair characters are ASCII, so a byte equal to one is that character.
  if c.isClosingParen and inLine and b < line.len and line[b] == c:
    return apStepOver
  if c.isOpeningParen:
    if c == '\'' and utfClass(left) >= 2 and
        not (language == langPython and line.isPythonStringPrefix(b)):
      return apInsert
    return apPair
  apInsert

proc insertedText*(action: AutoPairAction, typed: string): string =
  ## What goes in for `typed`: with its closing character for a pair.
  if action == apPair:
    typed & $getClosingChar(typed[0])
  else:
    typed

proc stepRight*(line: string, column: int): int =
  ## The column past the character at `column` and the composing characters
  ## on it, as Vim's <Right> goes.
  line.nextCharColumn(column)
