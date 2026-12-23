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

## An Ex command that fails ends the mapping that ran it, as a Vim error does.

import std/[unittest, os, strutils]

import ../src/moepkg/[editor, types, buffer]
import ../src/moepkg/handler {.all.}
import ../src/moepkg/command_handlers/result_processor
import vim_like_test_helper

const Missing = "/nosuch-moe-dir/x"

proc threeLines(): Editor =
  result = newVimLikeEditor(@["a", "b", "c"], 0, 0)
  result.addBuffer(result.activeBuffer)
  result.activeBuffer.markUnrecordedChange()

proc runsOn(e: Editor, command: string): bool =
  ## Whether the `dd` a mapping has after `command` runs.
  let buffer = e.activeBuffer
  let lines = buffer.len
  discard e.executeCommandOverlay(":nnoremap Q :" & command & "<CR>dd")
  for key in keysOf("Q"):
    doAssert e.handleKeyCombo(key)
  buffer.len < lines

suite "A failed Ex command ends its mapping":
  test "Commands that succeed let the mapping go on":
    check threeLines().runsOn("pwd")
    check threeLines().runsOn("nohlsearch")

  test "A write that fails":
    let e = threeLines()
    check not e.runsOn("w " & Missing)
    check e.state.statusMessage.startsWith("Error: ")

  test "A failed write keeps the changes a :bd! after it would drop":
    let e = threeLines()
    let id = e.activeBuffer.id
    discard e.executeCommandOverlay(":nnoremap Q :w " & Missing & "<CR>:bd!<CR>")
    for key in keysOf("Q"):
      check e.handleKeyCombo(key)
    check e.activeBuffer.id == id
    check e.activeBuffer.len == 3

  test ":wa with a buffer it cannot write":
    # Changed, with no file name.
    check not threeLines().runsOn("wa")

  test ":wa with nothing to write is no failure":
    let e = threeLines()
    e.activeBuffer.markSaved()
    check e.runsOn("wa")
    check e.state.statusMessage.len > 0

  test ":wqa that stays":
    let e = threeLines()
    check not e.runsOn("wqa")

  test ":cd":
    let dir = getCurrentDir()
    check not threeLines().runsOn("cd " & Missing)
    check not threeLines().runsOn("cd -")
    check getCurrentDir() == dir

  test ":theme":
    let e = threeLines()
    check not e.runsOn("theme nosuch-moe-theme")
    check e.state.statusMessage == "Theme not found: nosuch-moe-theme"

  test ":build of a buffer with no file":
    check not threeLines().runsOn("build")

  test "A conflict jump with no conflict":
    check not threeLines().runsOn("conflictnext")
    check not threeLines().runsOn("conflictprev")

  test "Splits with no room":
    let e = threeLines()
    var failed = false
    for _ in 0 ..< 40:
      discard e.executeCommandOverlay(":split")
      if e.state.statusMessage.startsWith("Error: "):
        failed = true
        break
    check failed
    check not e.runsOn("split")
    check not e.runsOn("new")
