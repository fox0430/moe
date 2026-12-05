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

import std/unittest

import ../src/moepkg/types
import ../src/moepkg/command_handlers/picker_normal
from vim_like_test_helper import keysOf

proc run(text: string, cursor: int, keys: string): (PromptLine, PickerNormalKey) =
  ## Run `keys` on `text` with the cursor on `cursor`; the last key's result.
  var
    line = PromptLine(text: text, cursor: cursor)
    pending = ""
    last = pnkStay
  for k in keysOf(keys):
    last = line.pickerNormalKey(pending, k)
  (line, last)

proc after(text: string, cursor: int, keys: string): (string, int) =
  let (line, _) = run(text, cursor, keys)
  (line.text, line.cursor)

suite "picker Normal mode: leaving Insert":
  test "The cursor goes back onto the character it was after":
    var line = PromptLine(text: "abc", cursor: 3)
    line.leaveInsert
    check line.cursor == 2

  test "At the start it stays":
    var line = PromptLine(text: "abc", cursor: 0)
    line.leaveInsert
    check line.cursor == 0

  test "On an empty query it stays at 0":
    var line = PromptLine(text: "", cursor: 0)
    line.leaveInsert
    check line.cursor == 0

suite "picker Normal mode: moving the cursor":
  test "h and l stop at the first and the last character, beeping there":
    check run("abc", 0, "h") == (PromptLine(text: "abc", cursor: 0), pnkBeep)
    check run("abc", 2, "l") == (PromptLine(text: "abc", cursor: 2), pnkBeep)
    check after("abc", 1, "l") == ("abc", 2)
    check after("abc", 1, "<Left>") == ("abc", 0)
    check after("abc", 1, "<Space>") == ("abc", 2)

  test "0 and $, which do not beep where the cursor is already":
    check after("  abc", 4, "0") == ("  abc", 0)
    check after("  abc", 0, "$") == ("  abc", 4)
    check run("abc", 2, "$") == (PromptLine(text: "abc", cursor: 2), pnkStay)
    check run("abc", 0, "0") == (PromptLine(text: "abc", cursor: 0), pnkStay)
    check run("", 0, "$") == (PromptLine(text: "", cursor: 0), pnkStay)
    check run("", 0, "<Home>") == (PromptLine(text: "", cursor: 0), pnkStay)

  test "A composing character moves with the one it is on":
    let text = "ae\u0301b"
    check after(text, 0, "l") == (text, 1)
    check after(text, 1, "l") == (text, 3)
    check after(text, 3, "h") == (text, 1)

  test "Vim's other motions and counts are not here":
    for keys in ["w", "b", "e", "^", "3"]:
      check run("foo bar", 0, keys) == (PromptLine(text: "foo bar", cursor: 0), pnkBeep)

suite "picker Normal mode: editing":
  test "x deletes the character under the cursor, the last one too":
    check after("abc", 1, "x") == ("ac", 1)
    check after("abc", 2, "x") == ("ab", 1)
    check after("abc", 1, "<Delete>") == ("ac", 1)
    check run("", 0, "x") == (PromptLine(text: "", cursor: 0), pnkStay)
    check run("", 0, "<Delete>") == (PromptLine(text: "", cursor: 0), pnkStay)

  test "dd empties the query, and cc and S then type":
    check run("foo bar", 4, "dd") == (PromptLine(text: "", cursor: 0), pnkStay)
    check run("foo bar", 4, "cc") == (PromptLine(text: "", cursor: 0), pnkInsert)
    check run("foo bar", 4, "S") == (PromptLine(text: "", cursor: 0), pnkInsert)

  test "d and c with another key beep":
    check run("foo", 0, "dw") == (PromptLine(text: "foo", cursor: 0), pnkBeep)
    check run("foo", 0, "cd") == (PromptLine(text: "foo", cursor: 0), pnkBeep)

  test "i, a, I and A":
    check run("abc", 1, "i") == (PromptLine(text: "abc", cursor: 1), pnkInsert)
    check run("abc", 1, "a") == (PromptLine(text: "abc", cursor: 2), pnkInsert)
    check run("abc", 2, "a") == (PromptLine(text: "abc", cursor: 3), pnkInsert)
    check run("abc", 1, "I") == (PromptLine(text: "abc", cursor: 0), pnkInsert)
    check run("  abc", 4, "I") == (PromptLine(text: "  abc", cursor: 2), pnkInsert)
    check run("abc", 1, "A") == (PromptLine(text: "abc", cursor: 3), pnkInsert)
    check run("", 0, "a") == (PromptLine(text: "", cursor: 0), pnkInsert)

suite "picker Normal mode: the list":
  test "The keys that move through the list":
    check run("", 0, "j")[1] == pnkDown
    check run("", 0, "<C-j>")[1] == pnkDown
    check run("", 0, "k")[1] == pnkUp
    check run("", 0, "gg")[1] == pnkTop
    check run("", 0, "G")[1] == pnkBottom
    check run("", 0, "<C-d>")[1] == pnkHalfPageDown
    check run("", 0, "<C-u>")[1] == pnkHalfPageUp
    check run("", 0, "<C-f>")[1] == pnkPageDown
    check run("", 0, "<C-b>")[1] == pnkPageUp
    check run("", 0, "q")[1] == pnkClose

  test "g, d and c wait for the next key":
    var
      line = PromptLine(text: "abc", cursor: 0)
      pending = ""
    for k in ["g", "d", "c"]:
      check line.pickerNormalKey(pending, keysOf(k)[0]) == pnkWait
      check pending == k
      pending = ""

  test "g with another key beeps and waits no more":
    var
      line = PromptLine(text: "abc", cursor: 0)
      pending = "g"
    check line.pickerNormalKey(pending, keysOf("j")[0]) == pnkBeep
    check pending == ""

  test "A key it does not know beeps":
    check run("abc", 0, "z")[1] == pnkBeep
    check run("abc", 0, "<C-a>")[1] == pnkBeep

suite "picker Normal mode: pasting":
  proc paste(text: string, cursor: int, pasted: string): (string, int, bool) =
    var line = PromptLine(text: text, cursor: cursor)
    let went = line.pasteInNormal(pasted)
    (line.text, line.cursor, went)

  test "It goes after the character under the cursor, the cursor on its last":
    check paste("foo", 2, "bar") == ("foobar", 5, true)
    check paste("foo", 1, "bar") == ("fobaro", 4, true)

  test "At the first column it goes before":
    check paste("foo", 0, "bar") == ("barfoo", 2, true)
    check paste("", 0, "bar") == ("bar", 2, true)

  test "After a character with a composing one":
    check paste("ae\u0301", 1, "x") == ("ae\u0301x", 3, true)

  test "Nothing pasted leaves the cursor where it was":
    check paste("foo", 1, "") == ("foo", 1, false)
    check paste("foo", 1, "\nbar") == ("foo", 1, false)
