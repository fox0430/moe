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

## The mode's name on the status row, on entering and leaving Visual and Replace.

import std/unittest

import ../src/moepkg/[editor, types]
import ../src/moepkg/handler {.all.}
import ../src/moepkg/command_handlers/result_processor
import vim_like_test_helper

proc messageAfter(keys: string, mapping = ""): string =
  let e = newVimLikeEditor(@["abc abc", "def"], 0, 0)
  if mapping.len > 0:
    discard e.executeCommandOverlay(":nnoremap Q " & mapping)
  for key in keysOf(keys):
    check e.handleKeyCombo(key)
  e.state.statusMessage

suite "Mode message":
  test "entering Visual and Replace shows the mode's name":
    check messageAfter("v") == "-- VISUAL --"
    check messageAfter("V") == "-- VISUAL LINE --"
    check messageAfter("<C-v>") == "-- VISUAL BLOCK --"
    check messageAfter("R") == "-- REPLACE --"
    check messageAfter("vl<Esc>gv") == "-- VISUAL --"

  test "leaving Visual and Replace hides the mode's name":
    check messageAfter("v<Esc>") == ""
    check messageAfter("V<Esc>") == ""
    check messageAfter("<C-v><Esc>") == ""
    check messageAfter("R<Esc>") == ""

  test "a mapping that leaves the mode clears it":
    check messageAfter("Q", "v<Esc>") == ""
    check messageAfter("Q", "R<Esc>") == ""

  test "a search from Visual keeps its result":
    check messageAfter("v/zzz<Enter>") == "Pattern not found: zzz"
