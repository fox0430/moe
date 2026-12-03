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

## Tests for diff_viewer_handler.nim
## This module tests the Diff Viewer mode command handler functionality.

import std/[unittest]

import ../src/moepkg/[key_bindings, diff_viewer]
import ../src/moepkg/command_handlers/diff_viewer_handler

const TestViewportHeight = 24

proc charKey(c: string, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a character key combo
  KeyCombo(isSpecial: false, char: c, modifiers: mods)

proc specialKey(sk: SpecialKey, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a special key combo
  KeyCombo(isSpecial: true, special: sk, fnNum: 0, modifiers: mods)

proc newTestDiffViewerState(lineCount: int = 10): DiffViewerState =
  ## Create a test DiffViewerState with mock diff lines
  result = newDiffViewerState()
  for i in 0 ..< lineCount:
    let kind =
      if i == 0:
        dlkMeta
      elif i == 1:
        dlkHeader
      elif i mod 3 == 0:
        dlkAdded
      elif i mod 3 == 1:
        dlkDeleted
      else:
        dlkNormal
    result.items.add(DiffLine(text: "line " & $i, kind: kind))

suite "diff_viewer_handler: DiffViewerState construction":
  test "fresh DiffViewerState has waitingForG reset":
    let dvState = newTestDiffViewerState(5)
    check dvState.waitingForG == false

suite "diff_viewer_handler: handleDiffViewerModeKey - Basic movement keys":
  test "j key moves down":
    let dvState = newTestDiffViewerState(5)
    check dvState.selectedIndex == 0

    let result = handleDiffViewerModeKey(dvState, TestViewportHeight, charKey("j"))

    check result.kind == dvrHandled
    check dvState.selectedIndex == 1

suite "diff_viewer_handler: handleDiffViewerModeKey - Mode transitions":
  test ": enters command mode":
    let dvState = newTestDiffViewerState(5)

    let result = handleDiffViewerModeKey(dvState, TestViewportHeight, charKey(":"))

    check result.kind == dvrEnterCommand

  test "q quits diff viewer":
    let dvState = newTestDiffViewerState(5)

    let result = handleDiffViewerModeKey(dvState, TestViewportHeight, charKey("q"))

    check result.kind == dvrQuit

  test "Escape quits diff viewer":
    let dvState = newTestDiffViewerState(5)

    let result =
      handleDiffViewerModeKey(dvState, TestViewportHeight, specialKey(skEscape))

    check result.kind == dvrQuit

suite "diff_viewer_handler: handleDiffViewerModeKey - Keys after g":
  test "s and w after g cancel gg and still toggle":
    let dvState = newTestDiffViewerState(5)
    dvState.selectedIndex = 3

    discard handleDiffViewerModeKey(dvState, TestViewportHeight, charKey("g"))
    let view = handleDiffViewerModeKey(dvState, TestViewportHeight, charKey("s"))
    check not dvState.waitingForG
    check view.kind == dvrToggleView

    discard handleDiffViewerModeKey(dvState, TestViewportHeight, charKey("g"))
    let word = handleDiffViewerModeKey(dvState, TestViewportHeight, charKey("w"))
    check not dvState.waitingForG
    check word.kind == dvrToggleWord
    check dvState.selectedIndex == 3

suite "diff_viewer_handler: handleDiffViewerModeKey - Unhandled keys":
  test "Unbound key returns unhandled":
    let dvState = newTestDiffViewerState(5)

    let result = handleDiffViewerModeKey(dvState, TestViewportHeight, charKey("z"))

    check result.kind == dvrUnhandled

suite "diff_viewer_handler: DiffViewerResult kinds":
  test "dvrHandled result":
    let result = DiffViewerResult(kind: dvrHandled)
    check result.kind == dvrHandled

  test "dvrEnterCommand result":
    let result = DiffViewerResult(kind: dvrEnterCommand)
    check result.kind == dvrEnterCommand

  test "dvrQuit result":
    let result = DiffViewerResult(kind: dvrQuit)
    check result.kind == dvrQuit

  test "dvrUnhandled result":
    let result = DiffViewerResult(kind: dvrUnhandled)
    check result.kind == dvrUnhandled

  test "dvrError result with message":
    let result = DiffViewerResult(kind: dvrError, errorMessage: "test error")
    check result.kind == dvrError
    check result.errorMessage == "test error"
