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

## Normal mode on a picker's query, for going through the list without Ctrl:
## the keys that move through it, which the picker runs, and a few that move
## in the query and edit it. Vim's motions, operators and counts are not
## here; the query is edited in Insert, as the command line is.

import std/unicode

import ../[types, key_bindings, unicode_utils, char_class, prompt_line]

type PickerNormalKey* = enum
  pnkWait ## A `d`, `c` or `g` waiting for the next key
  pnkBeep
  pnkStay ## Done on the query; Normal goes on
  pnkInsert ## Done on the query; Insert takes over at the cursor
  pnkClose
  pnkDown
  pnkUp
  pnkHalfPageDown
  pnkHalfPageUp
  pnkPageDown
  pnkPageUp
  pnkTop
  pnkBottom

proc lastChar(runes: seq[Rune]): int =
  if runes.len == 0:
    0
  else:
    runes.baseColumn(runes.len - 1)

proc next(runes: seq[Rune], col: int): int =
  if col < runes.len:
    runes.nextCharColumn(col)
  else:
    col

proc prev(runes: seq[Rune], col: int): int =
  if col > 0:
    runes.baseColumn(col - 1)
  else:
    0

proc firstNonBlank(runes: seq[Rune]): int =
  while result < runes.len and runes[result].isVimWhite:
    result = runes.next(result)

proc clampToChar*(line: var PromptLine) =
  ## Normal mode's cursor is on a character, never after the last.
  let runes = line.text.toCharRunes
  line.cursor = runes.baseColumn(min(line.cursor, runes.lastChar))

proc leaveInsert*(line: var PromptLine) =
  ## Esc in Insert: the cursor goes back onto the character it was after, as
  ## in Vim.
  line.cursor = line.text.toCharRunes.prev(line.cursor)
  line.clampToChar

proc pasteInNormal*(line: var PromptLine, text: string): bool =
  ## A paste in Normal mode goes in after the character under the cursor, at
  ## the first column before it, and leaves the cursor on the last character
  ## pasted, as Vim's. Returns whether anything went in.
  let
    start = line.cursor
    runes = line.text.toCharRunes
  if start > 0:
    line.cursor = runes.next(start)
  result = line.insertPasted(text)
  if result:
    line.leaveInsert
  else:
    line.cursor = start

proc deleteChars(line: var PromptLine, first, last: int) =
  ## Delete the characters from `first` up to, not with, `last`.
  line.text =
    line.text[0 ..< charToBytePos(line.text, first)] &
    line.text[charToBytePos(line.text, last) ..^ 1]
  line.cursor = first

proc keyName(key: KeyCombo): string =
  ## `key` as the Normal mode key it stands for, or "" for none.
  if key.isSpecial:
    if key.modifiers != {}:
      return ""
    case key.special
    of skLeft, skBackspace: "h"
    of skRight: "l"
    of skHome: "0"
    of skEnd: "$"
    of skDelete: "x"
    else: ""
  elif key.isCtrlH:
    "h"
  elif key.isCtrl('j') or key.char == "\n":
    "j"
  elif key.isCtrl('d'):
    "<C-d>"
  elif key.isCtrl('u'):
    "<C-u>"
  elif key.isCtrl('f'):
    "<C-f>"
  elif key.isCtrl('b'):
    "<C-b>"
  elif key.modifiers - {kmShift} == {}:
    if key.char == " ": "l" else: key.char
  else:
    ""

proc moveTo(line: var PromptLine, col: int): PickerNormalKey =
  ## Put the cursor on `col`; where it is already, beep, as Vim's `h` and
  ## `l` do.
  if col == line.cursor:
    return pnkBeep
  line.cursor = col
  pnkStay

proc pickerNormalKey*(
    line: var PromptLine, pending: var string, key: KeyCombo
): PickerNormalKey =
  ## Run `key` on the query in Normal mode, after the `d`, `c` or `g` that
  ## `pending` holds, if any.
  let
    name = key.keyName
    op = pending
    runes = line.text.toCharRunes
  pending = ""

  case op
  of "g":
    return if name == "g": pnkTop else: pnkBeep
  of "d", "c":
    if name != op:
      return pnkBeep
    line.text = ""
    line.cursor = 0
    return if op == "c": pnkInsert else: pnkStay
  else:
    discard

  case name
  of "g", "d", "c":
    pending = name
    pnkWait
  of "h":
    line.moveTo(runes.prev(line.cursor))
  of "l":
    line.moveTo(min(runes.next(line.cursor), runes.lastChar))
  of "0":
    line.cursor = 0
    pnkStay
  of "$":
    line.cursor = runes.lastChar
    pnkStay
  of "j":
    pnkDown
  of "k":
    pnkUp
  of "G":
    pnkBottom
  of "<C-d>":
    pnkHalfPageDown
  of "<C-u>":
    pnkHalfPageUp
  of "<C-f>":
    pnkPageDown
  of "<C-b>":
    pnkPageUp
  of "q":
    pnkClose
  of "i":
    pnkInsert
  of "a":
    line.cursor = runes.next(line.cursor)
    pnkInsert
  of "I":
    line.cursor = runes.firstNonBlank
    pnkInsert
  of "A":
    line.cursor = runes.len
    pnkInsert
  of "x":
    # Nothing to delete is no error, as Vim's `x` without 'cpoptions' E.
    if line.cursor >= runes.len:
      return pnkStay
    line.deleteChars(line.cursor, runes.next(line.cursor))
    line.clampToChar
    pnkStay
  of "S":
    line.text = ""
    line.cursor = 0
    pnkInsert
  else:
    pnkBeep
