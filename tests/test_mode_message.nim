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

## The mode's name on the command line, as Vim's showmode shows it.

import std/unittest

import ../src/moepkg/[celina_backend, editor, editor_display, types]
import ../src/moepkg/editor_render_views
import ../src/moepkg/handler {.all.}
import ../src/moepkg/command_handlers/result_processor
import vim_like_test_helper

proc editorAfter(keys: string, mapping = ""): Editor =
  result = newVimLikeEditor(@["abc abc", "def"], 0, 0)
  if mapping.len > 0:
    discard result.executeCommandOverlay(":nnoremap Q " & mapping)
  for key in keysOf(keys):
    check result.handleKeyCombo(key)

proc modeAfter(keys: string, mapping = ""): string =
  editorAfter(keys, mapping).modeMessage

proc commandLine(e: Editor, width = 80): string =
  ## The bottom row as drawn.
  var buffer = newBuffer(rect(0, 0, width, 24))
  e.advanceLayoutForFrame(buffer)
  e.renderBottomLines(buffer)
  for x in 0 ..< width:
    result.add buffer[x, 23].symbol
  result = result.strip

suite "Mode message":
  test "entering a mode shows its name":
    check modeAfter("i") == "-- INSERT --"
    check modeAfter("v") == "-- VISUAL --"
    check modeAfter("V") == "-- VISUAL LINE --"
    check modeAfter("<C-v>") == "-- VISUAL BLOCK --"
    check modeAfter("R") == "-- REPLACE --"
    check modeAfter("vl<Esc>gv") == "-- VISUAL --"

  test "it stays while the cursor moves and text is typed":
    check editorAfter("vlj").commandLine == "-- VISUAL --"
    check editorAfter("Vj").commandLine == "-- VISUAL LINE --"
    check editorAfter("<C-v>jl").commandLine == "-- VISUAL BLOCK --"
    check editorAfter("ix<Left>y").commandLine == "-- INSERT --"
    check editorAfter("Rx<Left>y").commandLine == "-- REPLACE --"

  test "leaving the mode hides it":
    for keys in ["i<Esc>", "v<Esc>", "V<Esc>", "<C-v><Esc>", "R<Esc>", "vly", "vd"]:
      checkpoint keys
      check editorAfter(keys).commandLine == ""

  test "a mapping that leaves the mode hides it":
    check modeAfter("Q", "v<Esc>") == ""
    check modeAfter("Q", "R<Esc>") == ""

  test "Ctrl-o shows the mode it returns to":
    check modeAfter("i<C-o>") == "-- (insert) --"
    check modeAfter("i<C-o>v") == "-- (insert) VISUAL --"
    check modeAfter("i<C-o>l") == "-- INSERT --"

  test "a message covers it until the next key":
    let e = editorAfter("v/zzz<Enter>")
    check e.commandLine == "Pattern not found: zzz"
    for key in keysOf("l"):
      check e.handleKeyCombo(key)
    check e.commandLine == "-- VISUAL --"

  test "entering a mode replaces a message shown before it in a mapping":
    # Vim 9.2 with `nnoremap Q :w<CR>i`, and the same for the others.
    check editorAfter("Q", ":pwd<CR>").commandLine.len > 0
    for (key, message) in {
      "i": "-- INSERT --",
      "o": "-- INSERT --",
      "cw": "-- INSERT --",
      "v": "-- VISUAL --",
      "V": "-- VISUAL LINE --",
      "R": "-- REPLACE --",
    }:
      checkpoint key
      check editorAfter("Q", ":pwd<CR>" & key).commandLine == message

  test "a drag replaces a message that came after the press":
    let e = editorAfter("")
    e.config.standard.mouse = true
    e.state.showTabLine = false
    let vp = e.activeWindow.viewport
    require e.handlePointerInput(initPointerInput(vp.y, vp.x + 6))
    e.state.statusMessage = "hey"
    check e.handlePointerInput(initPointerInput(vp.y, vp.x + 9, action = paDrag))
    check e.commandLine == "-- VISUAL --"

  test "a prompt takes its place":
    check modeAfter("v:") == ""
    check editorAfter("v:").commandLine == ":'<,'>"

  test "it shares the row with the recording label when there is no status line":
    let e = editorAfter("qaix")
    check e.commandLine == "-- INSERT --"
    e.state.showStatusLine = false
    check e.commandLine == "-- INSERT -- recording @a"

  test "the recording label is clipped after it on a narrow screen":
    let e = editorAfter("qa<C-v>l")
    e.state.showStatusLine = false
    check e.commandLine(width = 30) == "-- VISUAL BLOCK -- recording @"
