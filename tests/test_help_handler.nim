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

## Tests for help_handler.nim
## This module tests the Help Viewer mode command handler functionality.

import std/unittest

import ../src/moepkg/[key_bindings, help_viewer, types]
import ../src/moepkg/command_handlers/help_handler

const TestViewportHeight = 24

proc charKey(c: string, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a character key combo
  KeyCombo(isSpecial: false, char: c, modifiers: mods)

proc specialKey(sk: SpecialKey, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a special key combo
  KeyCombo(isSpecial: true, special: sk, fnNum: 0, modifiers: mods)

suite "help_handler: HelpViewerState key-sequence flags":
  test "fresh HelpViewerState has key-sequence flags reset":
    let helpState = newHelpViewerState()
    check helpState.waitingForG == false
    check helpState.lastKeyWasEscape == false

suite "help_handler: handleHelpViewerModeKey - Movement keys":
  test "j key moves down":
    let helpState = newHelpViewerState()
    check helpState.selectedIndex == 0

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("j"))

    check result.kind == hvrHandled
    check helpState.selectedIndex == 1

suite "help_handler: handleHelpViewerModeKey - Mode transitions":
  test ": enters command mode":
    let helpState = newHelpViewerState()

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey(":"))

    check result.kind == hvrEnterCommand

  test "/ enters search mode":
    let helpState = newHelpViewerState()

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("/"))

    check result.kind == hvrEnterSearch

  test "? enters backward search mode":
    let helpState = newHelpViewerState()

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("?"))

    check result.kind == hvrEnterSearchBackward

  test "q quits the viewer":
    let helpState = newHelpViewerState()

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("q"))

    check result.kind == hvrQuit

  test "C-q falls through to the router (no quit)":
    let helpState = newHelpViewerState()

    let result =
      handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("q", {kmCtrl}))

    check result.kind == hvrUnhandled

  test "Enter falls through so caller-level bindings can act on it":
    let helpState = newHelpViewerState()

    let result =
      handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEnter))

    check result.kind == hvrUnhandled

suite "help_handler: handleHelpViewerModeKey - Search navigation":
  test "n and N ask for the last search, N the other way":
    let helpState = newHelpViewerState()

    let n = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("n"))
    check n.kind == hvrRepeatSearch
    check not n.reverse

    let bigN = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("N"))
    check bigN.kind == hvrRepeatSearch
    check bigN.reverse

suite "help_handler: handleHelpViewerModeKey - Section navigation":
  test "} jumps to the next top-level section":
    let helpState = newHelpViewerState()
    check helpState.selectedIndex == 0

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("}"))

    check result.kind == hvrHandled
    check helpState.selectedIndex > 0
    check helpState.items[helpState.selectedIndex].text.len >= 2
    check helpState.items[helpState.selectedIndex].text[0 .. 1] == "# "

  test "{ jumps to the previous top-level section":
    let helpState = newHelpViewerState()
    helpState.moveToLast()
    let startIdx = helpState.selectedIndex

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("{"))

    check result.kind == hvrHandled
    check helpState.selectedIndex < startIdx
    check helpState.items[helpState.selectedIndex].text.len >= 2
    check helpState.items[helpState.selectedIndex].text[0 .. 1] == "# "

  test "} at last section stays on last section":
    let helpState = newHelpViewerState()

    # Find the last top-level "# " line.
    var lastSectionIdx = -1
    for i, line in helpState.items:
      if line.kind == hlkSection:
        lastSectionIdx = i
    check lastSectionIdx >= 0

    helpState.selectedIndex = lastSectionIdx
    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("}"))

    check result.kind == hvrHandled
    check helpState.selectedIndex == lastSectionIdx

  test "{ at first section stays on first section":
    let helpState = newHelpViewerState()
    helpState.selectedIndex = 0

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("{"))

    check result.kind == hvrHandled
    check helpState.selectedIndex == 0

suite "help_handler: handleHelpViewerModeKey - Keys after g":
  test "Escape after g cancels gg":
    let helpState = newHelpViewerState()
    helpState.selectedIndex = 3

    discard handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("g"))
    check helpState.waitingForG
    let result =
      handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEscape))
    check result.kind == hvrHandled
    check not helpState.waitingForG

    # A later g only arms again.
    discard handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("g"))
    check helpState.waitingForG
    check helpState.selectedIndex == 3

  test "help's own keys after g cancel gg and still act":
    let helpState = newHelpViewerState()
    helpState.selectedIndex = 3
    for (key, kind) in [
      ("/", hvrEnterSearch), ("?", hvrEnterSearchBackward), ("n", hvrRepeatSearch)
    ]:
      discard handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("g"))
      let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey(key))
      check result.kind == kind
      check not helpState.waitingForG
      check helpState.selectedIndex == 3

  test "} and { after g move by section as without g":
    for key in ["}", "{"]:
      let plain = newHelpViewerState()
      plain.selectedIndex = 3
      for _ in 0 ..< 2:
        discard handleHelpViewerModeKey(plain, TestViewportHeight, charKey("}"))
      discard handleHelpViewerModeKey(plain, TestViewportHeight, charKey(key))

      let afterG = newHelpViewerState()
      afterG.selectedIndex = 3
      for _ in 0 ..< 2:
        discard handleHelpViewerModeKey(afterG, TestViewportHeight, charKey("}"))
      discard handleHelpViewerModeKey(afterG, TestViewportHeight, charKey("g"))
      let result = handleHelpViewerModeKey(afterG, TestViewportHeight, charKey(key))

      check result.kind == hvrHandled
      check not afterG.waitingForG
      check afterG.selectedIndex == plain.selectedIndex
      check afterG.selectedIndex > 0

suite "help_handler: handleHelpViewerModeKey - Double-Escape clears search highlight":
  test "First Escape returns handled and marks lastKeyWasEscape":
    let helpState = newHelpViewerState()

    let result =
      handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEscape))

    check result.kind == hvrHandled
    check helpState.lastKeyWasEscape == true

  test "Second Escape returns clearSearchHighlight":
    let helpState = newHelpViewerState()

    # First Escape
    discard handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEscape))

    # Second Escape
    let result =
      handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEscape))

    check result.kind == hvrClearSearchHighlight
    check helpState.lastKeyWasEscape == false

  test "Escape followed by non-Escape resets lastKeyWasEscape":
    let helpState = newHelpViewerState()

    # First Escape
    discard handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEscape))
    check helpState.lastKeyWasEscape == true

    # Non-Escape key
    discard handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("j"))
    check helpState.lastKeyWasEscape == false

  test "Double-Escape without active search still returns clearSearchHighlight":
    let helpState = newHelpViewerState()

    # Double Escape
    discard handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEscape))
    let result =
      handleHelpViewerModeKey(helpState, TestViewportHeight, specialKey(skEscape))

    check result.kind == hvrClearSearchHighlight

suite "help_handler: handleHelpViewerModeKey - Unhandled keys":
  test "Unbound key returns unhandled":
    let helpState = newHelpViewerState()

    let result = handleHelpViewerModeKey(helpState, TestViewportHeight, charKey("z"))

    check result.kind == hvrUnhandled

  test "modified search and section keys fall through":
    let helpState = newHelpViewerState()
    for m in [{kmAlt}, {kmCtrl, kmAlt}]:
      for ch in ["/", "?", "n", "N", "{", "}"]:
        let result =
          handleHelpViewerModeKey(helpState, TestViewportHeight, charKey(ch, m))
        check result.kind == hvrUnhandled
